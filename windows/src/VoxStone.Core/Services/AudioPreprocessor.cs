namespace VoxStone.Core.Services;

/// <summary>
/// 轻量音频预处理：按 20ms 帧计算音量，裁掉首尾静音。
/// Whisper 在没有语音的片段里最容易“造句”，先把静音剪掉能显著减少幻听。
/// </summary>
public static class AudioPreprocessor
{
    /// <summary>返回语音区间（前后各留 200ms），整段都是静音时返回空数组。</summary>
    public static byte[] TrimSilence(
        byte[] pcm,
        int sampleRate = 16000,
        float threshold = 0.012f,
        int frameMs = 20)
    {
        var frameSamples = sampleRate * frameMs / 1000;
        var frameBytes = frameSamples * 2;
        var frames = pcm.Length / frameBytes;
        if (frames == 0)
        {
            return Array.Empty<byte>();
        }

        var first = -1;
        var last = -1;
        for (var frame = 0; frame < frames; frame++)
        {
            var offset = frame * frameBytes;
            double sum = 0;
            for (var i = 0; i < frameSamples; i++)
            {
                var sample = (short)(pcm[offset + i * 2] | (pcm[offset + i * 2 + 1] << 8));
                sum += (double)sample * sample;
            }

            var rms = Math.Sqrt(sum / frameSamples) / 32768.0;
            if (rms >= threshold)
            {
                if (first < 0)
                {
                    first = frame;
                }

                last = frame;
            }
        }

        if (first < 0)
        {
            return Array.Empty<byte>();
        }

        var start = Math.Max(0, first - 10) * frameBytes;
        var end = Math.Min(frames, last + 11) * frameBytes;
        var result = new byte[end - start];
        Buffer.BlockCopy(pcm, start, result, 0, result.Length);
        return result;
    }
}
