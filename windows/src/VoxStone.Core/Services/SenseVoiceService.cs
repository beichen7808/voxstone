using SherpaOnnx;

namespace VoxStone.Core.Services;

/// <summary>
/// SenseVoice 离线识别（sherpa-onnx）：非自回归 CTC，中文准确率明显高于同体积 Whisper，
/// 自带标点与数字规整，int8 模型在 8 核 CPU 上约 0.1× 实时，是 Windows 端的主引擎。
/// Whisper 保留为模型缺失时的兜底。
/// </summary>
public sealed class SenseVoiceService : IDisposable
{
    /// <summary>官方模型仓库（国内镜像优先，失败回退官方源）。</summary>
    private static readonly string[] ModelHosts =
    {
        "https://hf-mirror.com/csukuangfj/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17/resolve/main",
        "https://huggingface.co/csukuangfj/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17/resolve/main",
    };

    private static readonly HttpClient Http = new()
    {
        Timeout = Timeout.InfiniteTimeSpan,
    };

    private const string ModelFileName = "model.int8.onnx";
    private const string TokensFileName = "tokens.txt";

    /// <summary>官网模型 239 MB，小于 100 MB 一律当作没下完。</summary>
    private const long ModelMinimumBytes = 100L * 1024 * 1024;

    private const long ModelApproxBytes = 239_233_841;
    private const long TokensApproxBytes = 315_894;

    private readonly SemaphoreSlim _loadGate = new(1, 1);
    private readonly SemaphoreSlim _decodeGate = new(1, 1);
    private OfflineRecognizer? _recognizer;

    public SenseVoiceService(string? modelDirectory = null)
    {
        ModelDirectory = PickDirectory(modelDirectory ?? Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
            "VoxStone",
            "models",
            "sensevoice"));
    }

    /// <summary>
    /// sherpa-onnx 的 C 接口用 ANSI 字符串传文件路径，用户名带中文时（C:\Users\糖豆的小本本\…）
    /// 模型打不开，表现为加载 50ms 就“成功”、随后解码空引用。
    /// 这里一旦发现路径含非 ASCII，就换到 C:\Users\Public 下的 ASCII 目录。
    /// </summary>
    private static string PickDirectory(string preferred)
    {
        if (IsAscii(preferred))
        {
            return preferred;
        }

        var publicRoot = Path.GetDirectoryName(
            Environment.GetFolderPath(Environment.SpecialFolder.CommonDocuments));
        if (string.IsNullOrEmpty(publicRoot))
        {
            publicRoot = @"C:\Users\Public";
        }

        var fallback = Path.Combine(publicRoot, "VoxStone", "models", "sensevoice");
        AppLog.Warn($"模型路径含中文，SenseVoice 目录改用 {fallback}");
        return fallback;
    }

    private static bool IsAscii(string path) => path.All(c => c < 128);

    /// <summary>模型目录：model.int8.onnx + tokens.txt。</summary>
    public string ModelDirectory { get; }

    public string ModelPath => Path.Combine(ModelDirectory, ModelFileName);

    public string TokensPath => Path.Combine(ModelDirectory, TokensFileName);

    public bool IsLoaded => _recognizer is not null;

    /// <summary>
    /// 识别语种。必须固定成用户设置的语言：auto 模式遇到呼吸声、键盘声时
    /// 会把它当成韩文/日文吐出来（用户实测有幻听且乱蹦韩文）。
    /// </summary>
    public string SpeechLanguage { get; set; } = "zh";

    private static string NormalizeLanguage(string? language) =>
        (language ?? string.Empty).ToLowerInvariant() switch
        {
            "en" or "en-us" or "en-gb" => "en",
            "ja" or "jp" => "ja",
            "ko" or "kr" => "ko",
            "yue" or "cantonese" => "yue",
            _ => "zh",
        };

    public string? LastError { get; private set; }

    public bool IsModelAvailable()
    {
        if (!File.Exists(TokensPath))
        {
            return false;
        }

        var path = ModelPath;
        return File.Exists(path) && new FileInfo(path).Length >= ModelMinimumBytes;
    }

    /// <summary>提前下载模型（首次安装时为 239 MB，放进后台线程跑）。</summary>
    public async Task<bool> EnsureModelAsync(
        IProgress<double>? progress = null,
        CancellationToken cancellationToken = default)
    {
        if (IsModelAvailable())
        {
            progress?.Report(1);
            return true;
        }

        Directory.CreateDirectory(ModelDirectory);

        // 两个文件按体积加权成一条进度条：tokens 只有 300 KB，几乎不占时间
        var totalBytes = ModelApproxBytes + TokensApproxBytes;
        foreach (var host in ModelHosts)
        {
            try
            {
                var tokensDone = await DownloadFileAsync(
                    $"{host}/{TokensFileName}",
                    TokensPath,
                    TokensApproxBytes,
                    received => progress?.Report(
                        Math.Clamp(received / (double)totalBytes, 0, 0.99)),
                    cancellationToken).ConfigureAwait(false);

                if (tokensDone <= 0)
                {
                    continue;
                }

                var modelDone = await DownloadFileAsync(
                    $"{host}/{ModelFileName}",
                    ModelPath,
                    ModelApproxBytes,
                    received => progress?.Report(Math.Clamp(
                        (TokensApproxBytes + received) / (double)totalBytes, 0, 1)),
                    cancellationToken).ConfigureAwait(false);

                if (modelDone >= ModelMinimumBytes)
                {
                    AppLog.Info($"SenseVoice 模型下载完成：{ModelPath}，{modelDone} 字节");
                    progress?.Report(1);
                    return true;
                }
            }
            catch (OperationCanceledException)
            {
                throw;
            }
            catch (Exception ex)
            {
                AppLog.Warn($"从 {host} 下载 SenseVoice 模型失败：{ex.Message}");
            }
        }

        AppLog.Warn("SenseVoice 模型下载失败，继续使用 Whisper");
        return false;
    }

    /// <summary>下载单个文件，已存在且大小达标时直接跳过；返回最终字节数。</summary>
    private static async Task<long> DownloadFileAsync(
        string url,
        string target,
        long approxBytes,
        Action<long> onProgress,
        CancellationToken cancellationToken)
    {
        if (File.Exists(target) && new FileInfo(target).Length >= approxBytes * 0.999)
        {
            onProgress(new FileInfo(target).Length);
            return new FileInfo(target).Length;
        }

        var temp = target + ".download";
        AppLog.Info($"下载 {target} <- {url}");

        // 239MB 在国内链路上经常几十兆就断，断点续传能省下一次重来
        var existing = File.Exists(temp) ? new FileInfo(temp).Length : 0;
        using var request = new HttpRequestMessage(HttpMethod.Get, url);
        if (existing > 0)
        {
            request.Headers.Range = new System.Net.Http.Headers.RangeHeaderValue(existing, null);
        }

        using var response = await Http
            .SendAsync(request, HttpCompletionOption.ResponseHeadersRead, cancellationToken)
            .ConfigureAwait(false);

        if (existing > 0 && response.StatusCode != System.Net.HttpStatusCode.PartialContent)
        {
            // 服务器不认 Range，只能从头下
            existing = 0;
        }

        response.EnsureSuccessStatusCode();

        long received = existing;
        await using (var source = await response.Content
            .ReadAsStreamAsync(cancellationToken)
            .ConfigureAwait(false))
        await using (var destination = new FileStream(
            temp,
            existing > 0 ? FileMode.Append : FileMode.Create,
            FileAccess.Write,
            FileShare.None,
            81920,
            useAsync: true))
        {
            var buffer = new byte[81920];
            int read;
            while ((read = await source.ReadAsync(buffer, cancellationToken).ConfigureAwait(false)) > 0)
            {
                await destination.WriteAsync(buffer.AsMemory(0, read), cancellationToken)
                    .ConfigureAwait(false);
                received += read;
                onProgress(received);
            }
        }

        if (received <= 0)
        {
            return 0;
        }

        File.Move(temp, target, overwrite: true);
        return received;
    }

    /// <summary>加载模型：int8 模型读盘约 1 秒，放在后台线程做，别占 UI。</summary>
    public async Task LoadAsync(int threads = 0, CancellationToken cancellationToken = default)
    {
        if (!IsModelAvailable())
        {
            throw new FileNotFoundException("SenseVoice 模型不存在，请先下载。", ModelPath);
        }

        if (_recognizer is not null)
        {
            return;
        }

        if (threads <= 0)
        {
            // 实测（i5-13420H，4P+4E，12 线程）同一段 9.07 秒音频：
            //   ～2 线程 1275ms、3 线程 944ms、4 线程 832ms、5 线程 790ms、
            //   6 线程 922ms、8 线程 2030ms、12 线程 4174ms
            // 超过物理大核数量后线程互相抢核，慢一倍以上。按逻辑核数的三分之一估大核，
            // 再夹在 3~5，避免又回到“线程越多越慢”。
            threads = Math.Clamp(Environment.ProcessorCount / 3, 3, 5);
        }

        await _loadGate.WaitAsync(cancellationToken).ConfigureAwait(false);
        try
        {
            if (_recognizer is not null)
            {
                return;
            }

            var modelPath = ModelPath;
            var tokensPath = TokensPath;
            var threadCount = threads;
            AppLog.Info($"加载 SenseVoice：{modelPath}，线程={threadCount}");

            var recognizer = await Task.Run(() =>
            {
                var config = new OfflineRecognizerConfig();
                config.FeatConfig.SampleRate = 16000;
                config.FeatConfig.FeatureDim = 80;
                config.DecodingMethod = "greedy_search";
                config.ModelConfig.Tokens = tokensPath;
                config.ModelConfig.NumThreads = threadCount;
                config.ModelConfig.Debug = 0;
                config.ModelConfig.Provider = "cpu";
                config.ModelConfig.SenseVoice = new OfflineSenseVoiceModelConfig
                {
                    Model = modelPath,
                    Language = NormalizeLanguage(SpeechLanguage),
                    // 把「一百二十三」改成「123」，和 Mac 版的输出习惯一致
                    UseInverseTextNormalization = 1,
                };

                return new OfflineRecognizer(config);
            }, cancellationToken).ConfigureAwait(false);

            _recognizer = recognizer;
            LastError = null;
            AppLog.Info("SenseVoice 已就绪");
        }
        catch (Exception ex)
        {
            LastError = ex.Message;
            AppLog.Error("加载 SenseVoice 失败", ex);
            throw;
        }
        finally
        {
            _loadGate.Release();
        }
    }

    /// <summary>空跑一次，把模型页表和线程池都热起来。</summary>
    public Task WarmupAsync(CancellationToken cancellationToken = default)
    {
        if (_recognizer is null)
        {
            return Task.CompletedTask;
        }

        return Task.Run(() =>
        {
            var watch = System.Diagnostics.Stopwatch.StartNew();
            try
            {
                TranscribePcm(new byte[32000]);
                AppLog.Info($"SenseVoice 预热完成：{watch.ElapsedMilliseconds} ms");
            }
            catch (Exception ex)
            {
                AppLog.Warn($"SenseVoice 预热失败：{ex.Message}");
            }
        }, cancellationToken);
    }

    /// <summary>转写 WAV（跳过 44 字节文件头）。</summary>
    public async Task<string> TranscribeWavAsync(byte[] wav, CancellationToken cancellationToken = default)
    {
        const int headerBytes = 44;
        if (wav.Length <= headerBytes)
        {
            return string.Empty;
        }

        var pcm = new byte[wav.Length - headerBytes];
        Buffer.BlockCopy(wav, headerBytes, pcm, 0, pcm.Length);
        return await TranscribePcmAsync(pcm, cancellationToken).ConfigureAwait(false);
    }

    /// <summary>转写 16 kHz / 16-bit / 单声道 PCM。</summary>
    public Task<string> TranscribePcmAsync(byte[] pcm, CancellationToken cancellationToken = default) =>
        Task.Run(() => TranscribePcm(pcm), cancellationToken);

    /// <summary>
    /// 同步转写。解码串行化：预览和整段识别共用同一个原生上下文，
    /// 同时喂进去会互相踩内存。
    /// </summary>
    public string TranscribePcm(byte[] pcm)
    {
        var recognizer = _recognizer
            ?? throw new InvalidOperationException("SenseVoice 模型尚未加载。");

        if (pcm.Length < 3200)
        {
            return string.Empty;
        }

        var samples = new float[pcm.Length / 2];
        double energy = 0;
        for (var i = 0; i < samples.Length; i++)
        {
            var sample = (short)(pcm[i * 2] | (pcm[i * 2 + 1] << 8));
            samples[i] = sample / 32768f;
            energy += (double)samples[i] * samples[i];
        }

        // 近乎静音的片段直接当没人说话：CTC 在纯噪声上会“编”出一整句外语，
        // 这是幻听的主要来源，比事后过滤更省事。
        var rms = Math.Sqrt(energy / samples.Length);
        if (rms < 0.004)
        {
            return string.Empty;
        }

        _decodeGate.Wait();
        try
        {
            using var stream = recognizer.CreateStream();
            stream.AcceptWaveform(16000, samples);
            recognizer.Decode(stream);
            var text = stream.Result.Text ?? string.Empty;
            return IsWrongLanguage(text) ? string.Empty : text;
        }
        finally
        {
            _decodeGate.Release();
        }
    }

    /// <summary>
    /// 中文模式下吐出一整句韩文/日文必然是幻听（模型把噪声当成了别的语言），
    /// 整句丢弃比上屏一堆乱码好。
    /// </summary>
    private bool IsWrongLanguage(string text)
    {
        if (!NormalizeLanguage(SpeechLanguage).Equals("zh", StringComparison.Ordinal))
        {
            return false;
        }

        var foreign = 0;
        var chinese = 0;
        foreach (var c in text)
        {
            if ((c >= 0xAC00 && c <= 0xD7AF) || (c >= 0x1100 && c <= 0x11FF) ||
                (c >= 0x3040 && c <= 0x30FF))
            {
                foreign++;
            }
            else if (c >= 0x4E00 && c <= 0x9FFF)
            {
                chinese++;
            }
        }

        return foreign > 0 && chinese == 0;
    }

    public void Unload()
    {
        _decodeGate.Wait();
        try
        {
            _recognizer?.Dispose();
            _recognizer = null;
        }
        finally
        {
            _decodeGate.Release();
        }
    }

    public void Dispose()
    {
        Unload();
        _loadGate.Dispose();
        _decodeGate.Dispose();
    }
}
