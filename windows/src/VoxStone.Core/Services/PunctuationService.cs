namespace VoxStone.Core.Services;

/// <summary>
/// 标点模型的生命周期管理：按需下载、懒加载、失败降级。
/// 模型与 Mac 版是同一份 CT-Transformer ONNX（约 72MB），放在
/// %LOCALAPPDATA%\VoxStone\models\punct 下。
/// </summary>
public static class PunctuationService
{
    private const long MinimumSize = 10L * 1024 * 1024;

    private static readonly HttpClient Http = new()
    {
        Timeout = Timeout.InfiniteTimeSpan,
    };

    /// <summary>镜像优先，失败回退 GitHub 直连。</summary>
    private static readonly string[] DownloadHosts =
    {
        "https://ghproxy.net/https://github.com/beichen7808/voxstone-releases/releases/download/punct-model-v1/model.int8.onnx",
        "https://github.com/beichen7808/voxstone-releases/releases/download/punct-model-v1/model.int8.onnx",
    };

    private static readonly object Gate = new();
    private static PunctuationRestorer? _restorer;
    private static bool _loadFailed;

    public static string ModelDirectory => Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
        "VoxStone",
        "models",
        "punct");

    public static string ModelPath => Path.Combine(ModelDirectory, "model.int8.onnx");

    public static bool IsModelAvailable()
    {
        var path = ModelPath;
        return File.Exists(path) && new FileInfo(path).Length >= MinimumSize;
    }

    /// <summary>给文本补标点；模型缺失或出错时原样返回。</summary>
    public static string TryRestore(string text)
    {
        if (string.IsNullOrWhiteSpace(text) || _loadFailed || !IsModelAvailable())
        {
            return text;
        }

        lock (Gate)
        {
            if (_loadFailed)
            {
                return text;
            }

            try
            {
                _restorer ??= new PunctuationRestorer(ModelPath);
                return _restorer.Restore(text);
            }
            catch (Exception ex)
            {
                _loadFailed = true;
                AppLog.Warn($"标点模型不可用，本次跳过：{ex.Message}");
                return text;
            }
        }
    }

    /// <summary>提前把 ONNX 会话建好，避免第一次出字时现场加载占掉半秒。</summary>
    public static void Warmup()
    {
        if (!IsModelAvailable())
        {
            return;
        }

        var watch = System.Diagnostics.Stopwatch.StartNew();
        TryRestore("语砚预热");
        AppLog.Info($"标点模型预热完成：{watch.ElapsedMilliseconds} ms");
    }

    /// <summary>首次使用时后台下载标点模型。</summary>
    public static async Task<bool> EnsureModelAsync(
        IProgress<double>? progress = null,
        CancellationToken cancellationToken = default)
    {
        if (IsModelAvailable())
        {
            return true;
        }

        Directory.CreateDirectory(ModelDirectory);
        var target = ModelPath;

        foreach (var url in DownloadHosts)
        {
            var temp = target + ".download";
            try
            {
                AppLog.Info($"开始下载标点模型：{url}");
                using var response = await Http
                    .GetAsync(url, HttpCompletionOption.ResponseHeadersRead, cancellationToken)
                    .ConfigureAwait(false);
                response.EnsureSuccessStatusCode();

                var total = response.Content.Headers.ContentLength ?? 0;
                long received = 0;

                await using (var source = await response.Content
                    .ReadAsStreamAsync(cancellationToken)
                    .ConfigureAwait(false))
                await using (var destination = new FileStream(
                    temp, FileMode.Create, FileAccess.Write, FileShare.None, 81920, useAsync: true))
                {
                    var buffer = new byte[81920];
                    int read;
                    while ((read = await source.ReadAsync(buffer, cancellationToken).ConfigureAwait(false)) > 0)
                    {
                        await destination.WriteAsync(buffer.AsMemory(0, read), cancellationToken)
                            .ConfigureAwait(false);
                        received += read;
                        if (total > 0)
                        {
                            progress?.Report(Math.Clamp((double)received / total, 0, 1));
                        }
                    }
                }

                if (received < MinimumSize)
                {
                    File.Delete(temp);
                    continue;
                }

                File.Move(temp, target, overwrite: true);
                AppLog.Info($"标点模型下载完成：{target}，{received} 字节");
                return true;
            }
            catch (OperationCanceledException)
            {
                throw;
            }
            catch (Exception ex)
            {
                AppLog.Warn($"标点模型下载失败：{ex.Message}");
                try
                {
                    if (File.Exists(temp))
                    {
                        File.Delete(temp);
                    }
                }
                catch
                {
                    // 清理失败不影响后续重试
                }
            }
        }

        return false;
    }
}
