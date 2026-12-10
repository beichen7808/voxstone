using NAudio.Wave;

namespace VoxStone.Core.Services;

public sealed record AudioDeviceInfo(int Number, string Name);

/// <summary>
/// 16 kHz / 单声道 / 16-bit 录音。NAudio 的 WaveInEvent 直接在 Windows 上采集，
/// 停止后返回 Whisper 可直接消费的 WAV 字节。
/// </summary>
public sealed class AudioCaptureService : IDisposable
{
    private readonly object _sync = new();
    private WaveInEvent? _waveIn;
    private MemoryStream? _pcm;
    private TaskCompletionSource<bool>? _stopped;
    private long _lastLevelTick;
    private bool _capturing;

    public event EventHandler<float>? LevelChanged;

    public IReadOnlyList<AudioDeviceInfo> GetDevices()
    {
        if (!OperatingSystem.IsWindows())
        {
            return Array.Empty<AudioDeviceInfo>();
        }

        var devices = new List<AudioDeviceInfo>();
        var count = WaveInEvent.DeviceCount;
        for (var i = 0; i < count; i++)
        {
            try
            {
                devices.Add(new AudioDeviceInfo(i, WaveInEvent.GetCapabilities(i).ProductName));
            }
            catch
            {
                // 某些虚拟设备在枚举时会抛异常，直接跳过。
            }
        }

        return devices;
    }

    public void Start(int deviceNumber)
    {
        if (!OperatingSystem.IsWindows())
        {
            throw new PlatformNotSupportedException("录音仅在 Windows 上可用。");
        }

        lock (_sync)
        {
            if (_capturing)
            {
                return;
            }

            _pcm = new MemoryStream();
            _stopped = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);

            var waveIn = new WaveInEvent
            {
                DeviceNumber = deviceNumber,
                WaveFormat = new WaveFormat(16000, 16, 1),
                BufferMilliseconds = 50,
                NumberOfBuffers = 3,
            };

            waveIn.DataAvailable += OnDataAvailable;
            waveIn.RecordingStopped += OnRecordingStopped;
            _waveIn = waveIn;
            _capturing = true;
            AppLog.Info($"开始采集音频：设备={deviceNumber}，16kHz/16bit/单声道");

            try
            {
                waveIn.StartRecording();
                AppLog.Info("音频采集已启动");
            }
            catch (Exception ex)
            {
                AppLog.Error($"启动音频采集失败：设备={deviceNumber}", ex);
                _capturing = false;
                _waveIn = null;
                waveIn.Dispose();
                throw;
            }
        }
    }

    private void OnDataAvailable(object? sender, WaveInEventArgs e)
    {
        if (e.BytesRecorded <= 0)
        {
            return;
        }

        lock (_sync)
        {
            _pcm?.Write(e.Buffer, 0, e.BytesRecorded);
        }

        var now = Environment.TickCount64;
        if (now - Interlocked.Read(ref _lastLevelTick) < 60)
        {
            return;
        }

        Interlocked.Exchange(ref _lastLevelTick, now);

        var peak = 0f;
        for (var i = 0; i + 1 < e.BytesRecorded; i += 2)
        {
            var sample = (short)(e.Buffer[i] | (e.Buffer[i + 1] << 8));
            var value = Math.Abs(sample / 32768f);
            if (value > peak)
            {
                peak = value;
            }
        }

        LevelChanged?.Invoke(this, Math.Min(1f, peak * 3f));
    }

    private void OnRecordingStopped(object? sender, StoppedEventArgs e)
    {
        if (e.Exception is not null)
        {
            AppLog.Error("音频采集停止异常", e.Exception);
        }

        _stopped?.TrySetResult(true);
    }

    /// <summary>已经录到的 PCM 字节数（不含 WAV 头）。</summary>
    public int RecordedBytes
    {
        get
        {
            lock (_sync)
            {
                return (int)(_pcm?.Length ?? 0);
            }
        }
    }

    /// <summary>
    /// 取从 offset 开始的一段 PCM，用于把长录音按 30 秒窗口切给主模型。
    /// maxBytes 传 0 表示取到当前录音末尾。
    /// </summary>
    public byte[] GetPcmFrom(int offset, int maxBytes = 0)
    {
        lock (_sync)
        {
            if (_pcm is null || _pcm.Length <= 0 || offset < 0 || offset >= _pcm.Length)
            {
                return Array.Empty<byte>();
            }

            var available = (int)_pcm.Length - offset;
            var length = maxBytes <= 0 ? available : Math.Min(maxBytes, available);
            if (length <= 0)
            {
                return Array.Empty<byte>();
            }

            var buffer = new byte[length];
            // 不能动 _pcm.Position：写入线程一直用 Position 追加数据
            Buffer.BlockCopy(_pcm.GetBuffer(), offset, buffer, 0, length);
            return buffer;
        }
    }

    /// <summary>获取最近 seconds 秒的 PCM 数据副本，用于录音中的实时预览。</summary>
    public byte[] GetRecentPcm(int seconds)
    {
        if (seconds <= 0)
        {
            return Array.Empty<byte>();
        }

        lock (_sync)
        {
            if (_pcm is null || _pcm.Length == 0)
            {
                return Array.Empty<byte>();
            }

            var data = _pcm.ToArray();
            var max = seconds * 16000 * 2;
            if (data.Length <= max)
            {
                return data;
            }

            var slice = new byte[max];
            Buffer.BlockCopy(data, data.Length - max, slice, 0, max);
            return slice;
        }
    }

    public async Task<byte[]> StopAsync()
    {
        WaveInEvent? waveIn;
        TaskCompletionSource<bool>? stopped;

        lock (_sync)
        {
            if (!_capturing)
            {
                return Array.Empty<byte>();
            }

            _capturing = false;
            waveIn = _waveIn;
            _waveIn = null;
            stopped = _stopped;
            _stopped = null;
        }

        if (waveIn is null)
        {
            return Array.Empty<byte>();
        }

        try
        {
            waveIn.StopRecording();
        }
        catch
        {
            // 设备被拔出等场景：忽略停止异常，尽量返回已录到的数据。
        }

        if (stopped is not null)
        {
            try
            {
                await stopped.Task.WaitAsync(TimeSpan.FromSeconds(2)).ConfigureAwait(false);
            }
            catch (TimeoutException)
            {
                // 设备没有回调 RecordingStopped 时不再等待。
            }
        }

        byte[] pcm;
        lock (_sync)
        {
            pcm = _pcm?.ToArray() ?? Array.Empty<byte>();
            _pcm?.Dispose();
            _pcm = null;
        }

        waveIn.DataAvailable -= OnDataAvailable;
        waveIn.RecordingStopped -= OnRecordingStopped;
        waveIn.Dispose();

        AppLog.Info($"音频采集结束：PCM {pcm.Length} 字节");

        return pcm.Length == 0 ? Array.Empty<byte>() : WavWriter.FromPcm16(pcm);
    }

    public void Dispose()
    {
        lock (_sync)
        {
            _capturing = false;
            _pcm?.Dispose();
            _pcm = null;
            _waveIn?.Dispose();
            _waveIn = null;
        }
    }
}
