using System.Diagnostics;
using VoxStone.Core.Models;
using VoxStone.Core.Native;
using VoxStone.Core.Services;

namespace VoxStone.App.Services;

public enum RecordingState
{
    Idle,
    Recording,
    Transcribing,
}

/// <summary>录音 → Whisper → 上屏 的核心编排。按一次开始，再按一次结束。</summary>
public sealed class RecordingController
{
    private readonly AudioCaptureService _audio;
    private readonly WhisperService _whisper;
    private readonly WhisperService? _previewWhisper;
    private readonly bool _previewDedicated;
    private readonly TextInjector _injector;
    private readonly AppSettings _settings;
    private readonly UsageStatsStore _stats;
    private readonly SemaphoreSlim _gate = new(1, 1);
    private IntPtr _targetWindow;
    private CancellationTokenSource? _previewCts;
    private Task? _previewTask;

    public RecordingController(
        AudioCaptureService audio,
        WhisperService whisper,
        TextInjector injector,
        AppSettings settings,
        UsageStatsStore stats,
        WhisperService? previewWhisper = null)
    {
        _audio = audio;
        _whisper = whisper;
        _previewWhisper = previewWhisper;
        _previewDedicated = previewWhisper is not null && !ReferenceEquals(previewWhisper, whisper);
        _injector = injector;
        _settings = settings;
        _stats = stats;

        _audio.LevelChanged += (_, level) =>
        {
            if (State == RecordingState.Recording)
            {
                LevelChanged?.Invoke(level);
            }
        };
    }

    public event Action<RecordingState>? StateChanged;

    public event Action<float>? LevelChanged;

    public event Action<string>? Message;

    /// <summary>录音中的实时识别文字，用于悬浮条预览。</summary>
    public event Action<string>? PartialText;

    /// <summary>用量统计发生变化。</summary>
    public event Action? StatsChanged;

    public RecordingState State { get; private set; } = RecordingState.Idle;

    public async Task ToggleAsync()
    {
        if (!await _gate.WaitAsync(0).ConfigureAwait(true))
        {
            return;
        }

        try
        {
            if (State == RecordingState.Recording)
            {
                await StopAndTranscribeAsync().ConfigureAwait(true);
            }
            else if (State == RecordingState.Idle)
            {
                Start();
            }
        }
        finally
        {
            _gate.Release();
        }
    }

    private void Start()
    {
        if (!_whisper.IsModelAvailable(_settings.ModelName))
        {
            AppLog.Warn($"模型未下载，取消录音：{_settings.ModelName}");
            Message?.Invoke("模型还没下载完成，请先打开设置下载模型");
            return;
        }

        try
        {
            _targetWindow = Win32.GetForegroundWindow();
            AppLog.Info($"开始录音：设备={_settings.InputDeviceNumber}，目标窗口=0x{_targetWindow.ToInt64():X}");
            _audio.Start(_settings.InputDeviceNumber);
            SetState(RecordingState.Recording);
            StartPreview();
            AppLog.Info("录音已开始");
        }
        catch (Exception ex)
        {
            AppLog.Error("开始录音失败", ex);
            Message?.Invoke("无法开始录音：" + ex.Message);
            SetState(RecordingState.Idle);
        }
    }

    private async Task StopAndTranscribeAsync()
    {
        SetState(RecordingState.Transcribing);
        await StopPreviewAsync().ConfigureAwait(true);

        byte[] wav;
        try
        {
            wav = await _audio.StopAsync().ConfigureAwait(true);
        }
        catch (Exception ex)
        {
            AppLog.Error("结束录音失败", ex);
            Message?.Invoke("结束录音失败：" + ex.Message);
            SetState(RecordingState.Idle);
            return;
        }

        AppLog.Info($"录音结束：WAV {wav.Length} 字节，约 {wav.Length / 32000.0:F1} 秒");

        if (wav.Length == 0)
        {
            AppLog.Warn("录音为空，跳过识别");
            SetState(RecordingState.Idle);
            return;
        }

        try
        {
            if (!_whisper.IsModelLoadedFor(_settings.ModelName))
            {
                AppLog.Info($"加载模型：{_settings.ModelName}，语言={_settings.Language}");
                var loadWatch = Stopwatch.StartNew();
                await _whisper.LoadAsync(_settings.ModelName, _settings.Language).ConfigureAwait(true);
                AppLog.Info($"模型加载完成：{loadWatch.ElapsedMilliseconds} ms");
            }

            var watch = Stopwatch.StartNew();
            AppLog.Info($"开始整段识别：{wav.Length} 字节，模型={_settings.ModelName}");
            var raw = await _whisper.TranscribeAsync(wav).ConfigureAwait(true);
            var text = TextPostProcessor.Clean(raw);
            AppLog.Info($"识别完成：原始 {raw.Length} 字符，清理后 {text.Length} 字符，耗时 {watch.ElapsedMilliseconds} ms");

            // 中文 Whisper 经常不带标点，交给独立的标点模型补；模型缺失时原样返回
            var punctWatch = Stopwatch.StartNew();
            text = PunctuationService.TryRestore(text);
            AppLog.Info($"标点补全：{text.Length} 字符，耗时 {punctWatch.ElapsedMilliseconds} ms");
            if (text.Length > 0)
            {
                AppLog.Info($"识别文本：{Summarize(text)}");
            }

            if (string.IsNullOrWhiteSpace(text))
            {
                AppLog.Warn("识别结果为空");
                Message?.Invoke("没有识别到语音");
                return;
            }

            var injected = await _injector
                .InjectAsync(text, _targetWindow, _settings.UseClipboardPaste)
                .ConfigureAwait(true);

            AppLog.Info($"文本上屏：{text.Length} 字符，方式={(_settings.UseClipboardPaste ? "clipboard" : "sendinput")}，结果={injected}");

            if (!injected)
            {
                Message?.Invoke("文本上屏失败");
                return;
            }

            _stats.Record(text.Length);
            StatsChanged?.Invoke();

            if (_settings.AutoSend)
            {
                await Task.Delay(120).ConfigureAwait(true);
                var sent = _injector.SendEnter();
                AppLog.Info($"自动发送回车：{sent}");
                if (!sent)
                {
                    Message?.Invoke("自动发送失败");
                }
            }
        }
        catch (Exception ex)
        {
            AppLog.Error("识别或上屏失败", ex);
            Message?.Invoke("识别失败：" + ex.Message);
        }
        finally
        {
            SetState(RecordingState.Idle);
        }
    }

    private void StartPreview()
    {
        _previewCts = new CancellationTokenSource();
        var token = _previewCts.Token;
        _previewTask = Task.Run(() => PreviewLoopAsync(token), token);
    }

    /// <summary>
    /// 录音中每隔一段时间取最近几秒音频做一次增量识别，结果只用于悬浮条预览；
    /// 松手后仍以整段转写结果为准。
    /// </summary>
    private async Task PreviewLoopAsync(CancellationToken cancellationToken)
    {
        try
        {
            while (!cancellationToken.IsCancellationRequested)
            {
                await Task.Delay(1400, cancellationToken).ConfigureAwait(false);

                if (cancellationToken.IsCancellationRequested || State != RecordingState.Recording)
                {
                    break;
                }

                var preview = _previewWhisper;
                if (preview is null || !preview.IsLoaded)
                {
                    continue;
                }

                var pcm = _audio.GetRecentPcm(8);
                if (pcm.Length < 16000 * 2)
                {
                    continue;
                }

                var rms = Rms(pcm);
                if (rms < 0.0015f)
                {
                    // 几乎没人说话，直接跳过：tiny 模型在纯噪声里最容易“造句”
                    AppLog.Info($"预览跳过：音量过低 {rms:F4}");
                    continue;
                }

                // 剪掉首尾静音：说话中间的停顿会被 tiny 当成“有内容的空白”，从而编出整句
                var speech = AudioPreprocessor.TrimSilence(pcm);
                var speechSeconds = speech.Length / 32000.0;
                if (speechSeconds < 0.4)
                {
                    AppLog.Info($"预览跳过：有效语音过短 {speechSeconds:F1}s");
                    continue;
                }

                try
                {
                    // 预览使用独立的小模型上下文；即使解码未结束，也不会影响整段转写
                    var previewWatch = Stopwatch.StartNew();
                    var result = await preview
                        .TranscribeDetailedAsync(WavWriter.FromPcm16(speech))
                        .ConfigureAwait(false);
                    var raw = result.Text;
                    if (previewWatch.ElapsedMilliseconds > 900)
                    {
                        AppLog.Info($"预览解码耗时 {previewWatch.ElapsedMilliseconds} ms");
                    }

                    if (result.NoSpeechProbability >= 0.6f)
                    {
                        AppLog.Info(
                            $"预览丢弃：无语音概率 {result.NoSpeechProbability:F2}，文本={Summarize(TextPostProcessor.Clean(raw))}");
                        continue;
                    }

                    if (cancellationToken.IsCancellationRequested || State != RecordingState.Recording)
                    {
                        break;
                    }

                    var text = TextPostProcessor.Clean(raw);
                    if (string.IsNullOrWhiteSpace(text))
                    {
                        AppLog.Info("预览结果为空，跳过");
                    }
                    else if (TextPostProcessor.LooksLikeHallucination(text, speechSeconds))
                    {
                        AppLog.Info($"预览结果疑似幻听，已丢弃：{Summarize(text)}");
                    }
                    else
                    {
                        // 预览也补标点，让胶囊和最终上屏看起来一致
                        var punctWatch = Stopwatch.StartNew();
                        var punctuated = PunctuationService.TryRestore(text);
                        if (punctWatch.ElapsedMilliseconds > 150)
                        {
                            AppLog.Info($"预览标点耗时 {punctWatch.ElapsedMilliseconds} ms");
                        }

                        AppLog.Info($"预览文本：{Summarize(punctuated)}");
                        PartialText?.Invoke(punctuated);
                    }
                }
                catch (Exception ex)
                {
                    AppLog.Warn($"实时预览失败：{ex.Message}");
                }
            }
        }
        catch (OperationCanceledException)
        {
            // 正常停止。
        }
    }

    private async Task StopPreviewAsync()
    {
        var cts = _previewCts;
        var task = _previewTask;
        _previewCts = null;
        _previewTask = null;

        if (cts is null)
        {
            return;
        }

        cts.Cancel();

        if (task is not null)
        {
            if (_previewDedicated)
            {
                // 独立预览上下文：结果直接丢弃，最多等 300ms，避免拖慢整段识别
                try
                {
                    await task.WaitAsync(TimeSpan.FromMilliseconds(300)).ConfigureAwait(true);
                }
                catch
                {
                    // 预览还在解码时直接放行。
                }

                _ = task.ContinueWith(_ => cts.Dispose(), TaskScheduler.Default);
                return;
            }

            var watch = Stopwatch.StartNew();
            try
            {
                // 与整段转写共用同一个原生上下文时，必须等预览解码彻底结束
                await task.ConfigureAwait(true);
            }
            catch (OperationCanceledException)
            {
                // 正常停止。
            }
            catch (Exception ex)
            {
                AppLog.Warn($"等待预览线程结束失败：{ex.Message}");
            }

            if (watch.ElapsedMilliseconds > 500)
            {
                AppLog.Info($"预览线程结束耗时 {watch.ElapsedMilliseconds} ms");
            }
        }

        cts.Dispose();
    }

    private void SetState(RecordingState state)
    {
        State = state;
        StateChanged?.Invoke(state);
    }

    /// <summary>日志里只保留前若干字符，避免整段正文写进日志。</summary>
    private static string Summarize(string text, int limit = 40) =>
        text.Length <= limit ? text : text[..limit] + "…";

    /// <summary>PCM16 音量均方根（0~1），用于判断这段音频到底有没有人说话。</summary>
    private static float Rms(byte[] pcm)
    {
        var samples = pcm.Length / 2;
        if (samples == 0)
        {
            return 0;
        }

        long sum = 0;
        for (var i = 0; i + 1 < pcm.Length; i += 2)
        {
            var sample = (short)(pcm[i] | (pcm[i + 1] << 8));
            sum += (long)sample * sample;
        }

        return (float)Math.Sqrt(sum / (double)samples) / 32768f;
    }
}
