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
            _audio.Start(_settings.InputDeviceNumber);
            SetState(RecordingState.Recording);
        }
        catch (Exception ex)
        {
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
            Message?.Invoke("结束录音失败：" + ex.Message);
            SetState(RecordingState.Idle);
            return;
        }

        if (wav.Length == 0)
        {
            SetState(RecordingState.Idle);
            return;
        }

        SetState(RecordingState.Transcribing);

        try
        {
            if (!_whisper.IsModelLoadedFor(_settings.ModelName))
            {
                await _whisper.LoadAsync(_settings.ModelName, _settings.Language).ConfigureAwait(true);
            }

            var raw = await _whisper.TranscribeAsync(wav).ConfigureAwait(true);
            var text = TextPostProcessor.Clean(raw);

            if (string.IsNullOrWhiteSpace(text))
            {
                Message?.Invoke("没有识别到语音");
                return;
            }

            var injected = await _injector
                .InjectAsync(text, _targetWindow, _settings.UseClipboardPaste)
                .ConfigureAwait(true);

            if (!injected)
            {
                Message?.Invoke("文本上屏失败");
            }
        }
        catch (Exception ex)
        {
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
