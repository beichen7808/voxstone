using System.Security.Cryptography;
using System.Text;
using Whisper.net;
using VoxStone.Core.Models;

namespace VoxStone.Core.Services;

/// <summary>
/// 本地 Whisper 模型管理：下载、SHA256 校验、加载与转写。
/// 模型默认放在 %LOCALAPPDATA%\VoxStone\models。
/// </summary>
public sealed class WhisperService : IDisposable
{
    private static readonly HttpClient Http = new()
    {
        Timeout = Timeout.InfiniteTimeSpan,
    };

    /// <summary>国内镜像优先，失败再回退官方源</summary>
    private static readonly string[] DownloadHosts =
    {
        "https://hf-mirror.com",
        "https://huggingface.co"
    };

    private readonly SemaphoreSlim _gate = new(1, 1);
    private WhisperFactory? _factory;
    private WhisperProcessor? _processor;
    private string? _loadedPath;

    /// <summary>
    /// 进程内所有 Whisper 实例共用：原生 whisper_init 在 Vulkan 后端上并发调用会崩，
    /// 主模型和预览模型必须一个一个建。
    /// </summary>
    private static readonly SemaphoreSlim NativeInitGate = new(1, 1);

    public WhisperService(string? modelDirectory = null)
    {
        ModelDirectory = modelDirectory ?? Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
            "VoxStone",
            "models");
    }

    public string ModelDirectory { get; }

    /// <summary>强制走 CPU 后端：排查 Vulkan 问题、跑自测时用。</summary>
    public static bool ForceCpuBackend { get; set; }

    public bool IsLoaded => _processor is not null;

    public bool IsModelLoadedFor(string fileName) =>
        _processor is not null &&
        string.Equals(_loadedPath, GetModelPath(fileName), StringComparison.OrdinalIgnoreCase);

    public string? LoadedModelPath => _loadedPath;

    public string? LastError { get; private set; }

    public string GetModelPath(string fileName) => Path.Combine(ModelDirectory, fileName);

    public bool IsModelAvailable(string fileName)
    {
        var path = GetModelPath(fileName);
        return File.Exists(path) && new FileInfo(path).Length > 1024 * 1024;
    }

    public async Task DownloadModelAsync(
        WhisperModelInfo model,
        IProgress<double>? progress,
        CancellationToken cancellationToken)
    {
        Directory.CreateDirectory(ModelDirectory);

        var target = GetModelPath(model.FileName);
        if (IsModelAvailable(model.FileName))
        {
            AppLog.Info($"模型已存在，跳过下载：{target}");
            progress?.Report(1);
            return;
        }

        Exception? lastError = null;
        foreach (var host in DownloadHosts)
        {
            var url = $"{host}/ggerganov/whisper.cpp/resolve/main/{model.FileName}";
            try
            {
                AppLog.Info($"开始下载模型：{model.FileName} <- {url}");
                var received = await DownloadFromAsync(url, target, model, progress, cancellationToken)
                    .ConfigureAwait(false);
                AppLog.Info($"模型下载完成：{target}，{received} 字节");
                progress?.Report(1);
                return;
            }
            catch (OperationCanceledException)
            {
                throw;
            }
            catch (Exception ex)
            {
                lastError = ex;
                AppLog.Warn($"从 {host} 下载模型失败：{ex.Message}");
                TryDelete(target + ".download");
            }
        }

        throw new IOException("模型下载失败，请检查网络后重试（已尝试国内镜像与官方源）。", lastError);
    }

    private async Task<long> DownloadFromAsync(
        string url,
        string target,
        WhisperModelInfo model,
        IProgress<double>? progress,
        CancellationToken cancellationToken)
    {
        var temp = target + ".download";
        using var response = await Http
            .GetAsync(url, HttpCompletionOption.ResponseHeadersRead, cancellationToken)
            .ConfigureAwait(false);
        response.EnsureSuccessStatusCode();

        var total = response.Content.Headers.ContentLength ?? model.ApproxBytes;
        long received = 0;

        await using (var source = await response.Content.ReadAsStreamAsync(cancellationToken).ConfigureAwait(false))
        await using (var destination = new FileStream(
            temp, FileMode.Create, FileAccess.Write, FileShare.None, 81920, useAsync: true))
        {
            var buffer = new byte[81920];
            int read;
            while ((read = await source.ReadAsync(buffer, cancellationToken).ConfigureAwait(false)) > 0)
            {
                await destination.WriteAsync(buffer.AsMemory(0, read), cancellationToken).ConfigureAwait(false);
                received += read;
                if (total > 0)
                {
                    progress?.Report(Math.Clamp((double)received / total, 0, 1));
                }
            }
        }

        if (received < 1024 * 1024)
        {
            TryDelete(temp);
            throw new IOException("模型下载不完整，请重试。");
        }

        File.Move(temp, target, overwrite: true);
        await WriteHashAsync(target, cancellationToken).ConfigureAwait(false);
        return received;
    }

    private static void TryDelete(string path)
    {
        try
        {
            if (File.Exists(path))
            {
                File.Delete(path);
            }
        }
        catch
        {
            // 清理失败不影响后续重试
        }

    }

    public async Task LoadAsync(
        string fileName,
        string language = "zh",
        int threads = 0,
        CancellationToken cancellationToken = default)
    {
        var path = GetModelPath(fileName);
        if (!File.Exists(path))
        {
            throw new FileNotFoundException("模型文件不存在，请先在设置中下载模型。", path);
        }

        await VerifyHashIfPresentAsync(path, cancellationToken).ConfigureAwait(false);

        if (threads <= 0)
        {
            // 留两个核给界面和预览，剩下的都给识别；i5-13420H 这类 12 线程机器能拿满 8
            threads = Math.Clamp(Environment.ProcessorCount - 2, 4, 8);
        }

        var languageToUse = string.IsNullOrWhiteSpace(language) ? "zh" : language;
        AppLog.Info($"加载 Whisper 模型：{path}，语言={languageToUse}，线程={threads}");

        await _gate.WaitAsync(cancellationToken).ConfigureAwait(false);
        try
        {
            await Task.Run(() =>
            {
                _processor?.Dispose();
                _processor = null;
                _factory?.Dispose();
                _factory = null;

                // ggml 的 Vulkan 设备初始化不是线程安全的：主模型和预览模型同时
                // whisper_init_from_file 时，第二个会直接踩空内存（0xC0000005 崩溃）。
                // 模型越小读文件越快，这个窗口越容易撞上，所以必须全局串行。
                NativeInitGate.Wait();
                try
                {
                    // Vulkan 包：原生库在 runtimes\vulkan\win-x64，默认加载器只找 win-x64，
                    // 必须显式指定顺序，否则永远走 CPU。
                    var vulkanDll = Path.Combine(
                        AppContext.BaseDirectory, "runtimes", "vulkan", "win-x64", "ggml-vulkan-whisper.dll");
                    if (!ForceCpuBackend && File.Exists(vulkanDll))
                    {
                        Whisper.net.LibraryLoader.RuntimeOptions.RuntimeLibraryOrder =
                            new List<Whisper.net.LibraryLoader.RuntimeLibrary>
                            {
                                Whisper.net.LibraryLoader.RuntimeLibrary.Vulkan,
                                Whisper.net.LibraryLoader.RuntimeLibrary.Cpu,
                            };
                    }

                    var factory = WhisperFactory.FromPath(path);
                    try
                    {
                        var builder = factory.CreateBuilder()
                            .WithLanguage(languageToUse)
                            .WithThreads(threads)
                            // 关闭温度回退：回退容易在静音段进入“复读/编造”的死循环
                            .WithTemperature(0)
                            .WithTemperatureInc(0f)
                            .WithNoSpeechThreshold(0.6f);

                        if (languageToUse.StartsWith("zh", StringComparison.OrdinalIgnoreCase))
                        {
                            // 提示词能明显减少繁体输出；个别静音段会把它整句吐出来，已在幻听过滤里处理
                            builder = builder.WithPrompt("以下是普通话的句子。");
                        }

                        var processor = builder.Build();

                        _factory = factory;
                        _processor = processor;
                        _loadedPath = path;
                        LastError = null;

                        AppLog.Info(
                            $"Whisper 计算后端：{Whisper.net.LibraryLoader.RuntimeOptions.LoadedLibrary}" +
                            $"（Vulkan 库{(File.Exists(vulkanDll) ? "存在" : "不存在")}）");
                    }
                    catch
                    {
                        factory.Dispose();
                        throw;
                    }
                }
                finally
                {
                    NativeInitGate.Release();
                }
            }, cancellationToken).ConfigureAwait(false);
        }
        catch (Exception ex)
        {
            LastError = ex.Message;
            AppLog.Error($"加载 Whisper 模型失败：{path}", ex);
            throw;
        }
        finally
        {
            _gate.Release();
        }
    }

    /// <summary>
    /// 预热一次转写：Vulkan 第一次跑某个模型要编译着色器，实测能吃掉好几秒。
    /// 在启动阶段先跑 1 秒静音把它摊掉，用户第一次按热键就不会莫名卡住。
    /// </summary>
    public async Task WarmupAsync(CancellationToken cancellationToken = default)
    {
        if (_processor is null)
        {
            return;
        }

        var watch = System.Diagnostics.Stopwatch.StartNew();
        try
        {
            // 1 秒静音：编码器照跑，解码器也会走一步，图里的节点基本都被编译一遍
            await TranscribeAsync(WavWriter.FromPcm16(new byte[32000]), cancellationToken)
                .ConfigureAwait(false);
            AppLog.Info($"Whisper 预热完成：{watch.ElapsedMilliseconds} ms");
        }
        catch (Exception ex)
        {
            AppLog.Warn($"Whisper 预热失败：{ex.Message}");
        }
    }

    public Task<string> TranscribePcmAsync(byte[] pcm, CancellationToken cancellationToken = default)
    {
        if (pcm.Length == 0)
        {
            return Task.FromResult(string.Empty);
        }

        return TranscribeAsync(WavWriter.FromPcm16(pcm), cancellationToken);
    }

    public async Task<string> TranscribeAsync(byte[] wav, CancellationToken cancellationToken = default)
    {
        var result = await TranscribeDetailedAsync(wav, cancellationToken).ConfigureAwait(false);
        return result.Text;
    }

    /// <summary>
    /// 转写并返回置信度：NoSpeechProbability 表示这段音频“没有人说话”的概率，
    /// 用来过滤静音段里的幻听（例如“谢谢观看”“请订阅频道”）。
    /// </summary>
    public async Task<TranscriptionResult> TranscribeDetailedAsync(
        byte[] wav,
        CancellationToken cancellationToken = default)
    {
        if (wav.Length == 0)
        {
            return new TranscriptionResult(string.Empty, 1f, 0f);
        }

        await _gate.WaitAsync(cancellationToken).ConfigureAwait(false);
        try
        {
            var processor = _processor ?? throw new InvalidOperationException("Whisper 模型尚未加载。");

            return await Task.Run(async () =>
            {
                var builder = new StringBuilder();
                var segments = 0;
                var noSpeech = 0f;
                var probability = 1f;
                AppLog.Info($"Whisper 原生转写开始：{wav.Length} 字节，模型={_loadedPath}");
                await using var stream = new MemoryStream(wav, writable: false);

                await foreach (var segment in processor
                    .ProcessAsync(stream, cancellationToken)
                    .ConfigureAwait(false))
                {
                    cancellationToken.ThrowIfCancellationRequested();
                    builder.Append(segment.Text);
                    segments++;
                    noSpeech = Math.Max(noSpeech, segment.NoSpeechProbability);
                    probability = Math.Min(probability, segment.Probability);
                }

                AppLog.Info(
                    $"Whisper 原生转写完成：{segments} 段，{builder.Length} 字符，" +
                    $"无语音概率={noSpeech:F2}，置信度={probability:F2}");
                return new TranscriptionResult(builder.ToString(), noSpeech, probability);
            }, cancellationToken).ConfigureAwait(false);
        }
        finally
        {
            _gate.Release();
        }
    }

    public readonly record struct TranscriptionResult(string Text, float NoSpeechProbability, float Probability);

    public void Unload()
    {
        // 如果正在加载/转写，跳过本次卸载；下一次 LoadAsync 会在门内安全释放旧模型。
        if (!_gate.Wait(0))
        {
            return;
        }

        try
        {
            _processor?.Dispose();
            _processor = null;
            _factory?.Dispose();
            _factory = null;
            _loadedPath = null;
        }
        finally
        {
            _gate.Release();
        }
    }

    public void Dispose()
    {
        _processor?.Dispose();
        _processor = null;
        _factory?.Dispose();
        _factory = null;
        _loadedPath = null;
    }

    private static async Task WriteHashAsync(string path, CancellationToken cancellationToken)
    {
        var hash = await ComputeHashAsync(path, cancellationToken).ConfigureAwait(false);
        await File.WriteAllTextAsync(path + ".sha256", hash, cancellationToken).ConfigureAwait(false);
    }

    private static async Task VerifyHashIfPresentAsync(string path, CancellationToken cancellationToken)
    {
        var hashPath = path + ".sha256";
        if (!File.Exists(hashPath))
        {
            return;
        }

        var expected = (await File.ReadAllTextAsync(hashPath, cancellationToken).ConfigureAwait(false)).Trim();
        var actual = await ComputeHashAsync(path, cancellationToken).ConfigureAwait(false);
        if (!string.Equals(expected, actual, StringComparison.OrdinalIgnoreCase))
        {
            AppLog.Error($"模型 SHA256 校验失败：{path}，期望 {expected}，实际 {actual}");
            throw new InvalidDataException("模型文件校验失败，请删除后重新下载。");
        }
    }

    private static async Task<string> ComputeHashAsync(string path, CancellationToken cancellationToken)
    {
        await using var stream = File.OpenRead(path);
        var hash = await SHA256.HashDataAsync(stream, cancellationToken).ConfigureAwait(false);
        return Convert.ToHexString(hash).ToLowerInvariant();
    }
}
