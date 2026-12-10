using System.Linq;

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

    /// <summary>
    /// 找最后一个足够长的静音段，返回它的中点（相对 pcm 起点的字节偏移）；
    /// 没找到返回 -1。录音中靠它把“说完一句的停顿”当成提早点，
    /// 这样松手时只剩最后一句要算。
    /// </summary>
    public static int FindLastSilenceCut(
        byte[] pcm,
        int sampleRate = 16000,
        float threshold = 0.012f,
        int frameMs = 20,
        int minSilenceMs = 250)
    {
        var frameSamples = sampleRate * frameMs / 1000;
        var frameBytes = frameSamples * 2;
        var frames = pcm.Length / frameBytes;
        if (frames == 0)
        {
            return -1;
        }

        var minFrames = Math.Max(1, minSilenceMs / frameMs);
        var run = 0;
        var bestCut = -1;

        for (var frame = 0; frame < frames; frame++)
        {
            var offset = frame * frameBytes;
            double sum = 0;
            for (var i = 0; i < frameSamples; i++)
            {
                var sample = (short)(pcm[offset + i * 2] | (pcm[offset + i * 2 + 1] << 8));
                sum += (double)sample * sample;
            }

            if (Math.Sqrt(sum / frameSamples) / 32768.0 < threshold)
            {
                run++;
                if (run >= minFrames)
                {
                    // 切在静音段中间，两边都留一点余量
                    bestCut = (frame - run / 2 + 1) * frameBytes;
                }
            }
            else
            {
                run = 0;
            }
        }

        return bestCut > 0 ? bestCut : -1;
    }

    /// <summary>
    /// 在 [start+length-searchBytes, start+length] 里找音量最低的一帧，返回从 start 起算的切点长度。
    /// 长录音按 30 秒切窗时用它在停顿处下刀，避免把一句话劈成两半。
    /// </summary>
    public static int QuietCutLength(
        byte[] pcm,
        int start,
        int length,
        int sampleRate = 16000,
        int frameMs = 20,
        int searchMs = 1000)
    {
        var frameSamples = sampleRate * frameMs / 1000;
        var frameBytes = frameSamples * 2;
        var end = Math.Min(start + length, pcm.Length);
        var searchBytes = Math.Min(length, Math.Max(frameBytes, searchMs * sampleRate * 2 / 1000));
        var searchStart = Math.Max(start, end - searchBytes);

        var bestEnd = end;
        var bestRms = double.MaxValue;
        for (var offset = searchStart; offset + frameBytes <= end; offset += frameBytes)
        {
            double sum = 0;
            for (var i = 0; i < frameSamples; i++)
            {
                var sample = (short)(pcm[offset + i * 2] | (pcm[offset + i * 2 + 1] << 8));
                sum += (double)sample * sample;
            }

            var rms = Math.Sqrt(sum / frameSamples) / 32768.0;
            if (rms < bestRms)
            {
                bestRms = rms;
                bestEnd = offset;
            }
        }

        return Math.Max(frameBytes, bestEnd - start);
    }

    /// <summary>
    /// 按音量把音频切成若干段“确实有声音”的区间，段内停顿不足 300ms 的会合并。
    /// 预览识别只喂这些区间，说话中间的长停顿就不会被 tiny 模型编成句子。
    /// </summary>
    public static List<byte[]> SpeechSegments(
        byte[] pcm,
        int sampleRate = 16000,
        float threshold = 0.012f,
        int frameMs = 20,
        int minSpeechMs = 300,
        int padMs = 150,
        int mergeGapMs = 300,
        int maxSegments = 3)
    {
        var frameSamples = sampleRate * frameMs / 1000;
        var frameBytes = frameSamples * 2;
        var frames = pcm.Length / frameBytes;
        if (frames == 0)
        {
            return new List<byte[]>();
        }

        var speech = new bool[frames];
        for (var frame = 0; frame < frames; frame++)
        {
            var offset = frame * frameBytes;
            double sum = 0;
            for (var i = 0; i < frameSamples; i++)
            {
                var sample = (short)(pcm[offset + i * 2] | (pcm[offset + i * 2 + 1] << 8));
                sum += (double)sample * sample;
            }

            speech[frame] = Math.Sqrt(sum / frameSamples) / 32768.0 >= threshold;
        }

        var pad = Math.Max(0, padMs / frameMs);
        var mergeGap = Math.Max(0, mergeGapMs / frameMs);
        var ranges = new List<(int Start, int End)>();
        var index = 0;
        while (index < frames)
        {
            if (!speech[index])
            {
                index++;
                continue;
            }

            var start = Math.Max(0, index - pad);
            var end = index;
            while (end + 1 < frames && speech[end + 1])
            {
                end++;
            }

            end = Math.Min(frames - 1, end + pad);
            if (ranges.Count > 0 && start - ranges[^1].End <= mergeGap)
            {
                ranges[^1] = (ranges[^1].Start, end);
            }
            else
            {
                ranges.Add((start, end));
            }

            index = end + 1;
        }

        var minFrames = Math.Max(1, minSpeechMs / frameMs);
        var result = ranges
            .Where(r => r.End - r.Start + 1 >= minFrames)
            .TakeLast(Math.Max(1, maxSegments))
            .Select(r =>
            {
                var from = r.Start * frameBytes;
                var length = (r.End - r.Start + 1) * frameBytes;
                var buffer = new byte[length];
                Buffer.BlockCopy(pcm, from, buffer, 0, length);
                return buffer;
            })
            .ToList();

        return result;
    }
}
