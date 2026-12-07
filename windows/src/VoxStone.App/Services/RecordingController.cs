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
    private readonly TextInjector _injector;
    private readonly AppSettings _settings;
    private readonly SemaphoreSlim _gate = new(1, 1);
    private IntPtr _targetWindow;

    public RecordingController(
        AudioCaptureService audio,
        WhisperService whisper,
        TextInjector injector,
        AppSettings settings)
    {
        _audio = audio;
        _whisper = whisper;
        _injector = injector;
        _settings = settings;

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
        try
        {
            _targetWindow = Win32.GetForegroundWindow();
            AppLog.Info($"开始录音：设备={_settings.InputDeviceNumber}，目标窗口=0x{_targetWindow.ToInt64():X}");
            _audio.Start(_settings.InputDeviceNumber);
            SetState(RecordingState.Recording);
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

        SetState(RecordingState.Transcribing);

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
            var raw = await _whisper.TranscribeAsync(wav).ConfigureAwait(true);
            var text = TextPostProcessor.Clean(raw);
            AppLog.Info($"识别完成：原始 {raw.Length} 字符，清理后 {text.Length} 字符，耗时 {watch.ElapsedMilliseconds} ms");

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

    private void SetState(RecordingState state)
    {
        State = state;
        StateChanged?.Invoke(state);
    }
}
