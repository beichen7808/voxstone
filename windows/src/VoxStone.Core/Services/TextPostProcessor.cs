using System.Text.RegularExpressions;

namespace VoxStone.Core.Services;

/// <summary>清理 Whisper 输出中的静音标记、括号注释等幻听内容。</summary>
public static partial class TextPostProcessor
{
    private static readonly string[] Artifacts =
    {
        "[BLANK_AUDIO]",
        "[blank_audio]",
        "[SILENCE]",
        "[silence]",
        "[ Silence ]",
        "(音乐)",
        "（音乐）",
        "(music)",
        "(Music)",
        "♪",
    };

    /// <summary>Whisper 在安静片段最常吐出的固定句子，整条命中才丢弃。</summary>
    private static readonly string[] Hallucinations =
    {
        "谢谢观看",
        "感谢观看",
        "谢谢收看",
        "谢谢大家观看",
        "请不吝点赞订阅转发打赏支持明镜与点点栏目",
        "字幕由Amara社区提供",
        "字幕组",
        "中文字幕",
        "订阅频道",
    };

    public static string Clean(string? text)
    {
        if (string.IsNullOrWhiteSpace(text))
        {
            return string.Empty;
        }

        var value = text;
        foreach (var artifact in Artifacts)
        {
            value = value.Replace(artifact, string.Empty, StringComparison.OrdinalIgnoreCase);
        }

        value = SpecialToken().Replace(value, string.Empty);
        value = BracketOnlyLine().Replace(value, string.Empty);
        value = BlankLines().Replace(value, "\n");
        value = HorizontalWhitespace().Replace(value, " ");
        return value.Trim();
    }

    /// <summary>
    /// 判断一段识别结果是否属于幻听：整条命中固定句、全是同一个字符、短句连续重复、
    /// 或语速明显超过正常口述（模型在静音里编出来的整段）。
    /// 只用于实时预览等场景，整段结果仍以模型输出为准。
    /// </summary>
    public static bool LooksLikeHallucination(string? text, double speechSeconds = 0)
    {
        var value = text?.Trim();
        if (string.IsNullOrEmpty(value))
        {
            return true;
        }

        foreach (var phrase in Hallucinations)
        {
            if (string.Equals(value, phrase, StringComparison.OrdinalIgnoreCase))
            {
                return true;
            }
        }

        // Whisper 的固定模板（与 Mac 版保持同一份）
        if (KnownHallucination().IsMatch(value))
        {
            return true;
        }

        var compact = new string(value.Where(c => char.IsLetterOrDigit(c)).ToArray());
        if (compact.Length >= 4)
        {
            if (compact.Distinct().Count() == 1)
            {
                return true;
            }

            // 同一个字连续 3 次以上
            var run = 1;
            for (var i = 1; i < compact.Length; i++)
            {
                run = compact[i] == compact[i - 1] ? run + 1 : 1;
                if (run >= 3)
                {
                    return true;
                }
            }
        }

        // 语速上限：正常中文口述每秒约 4~6 字，远超这个密度基本是模型在编
        if (speechSeconds > 0 && compact.Length > (int)(speechSeconds * 12) + 12)
        {
            return true;
        }

        // 不到 1 秒的音频只识别出一个字，多半是环境噪音
        if (speechSeconds > 0 && compact.Length <= 1 && speechSeconds < 1.0)
        {
            return true;
        }

        // 同一段短句连续重复 3 次以上，例如“好 好 好 好”“谢谢 谢谢 谢谢”
        for (var unit = 1; unit <= Math.Min(6, value.Length / 3); unit++)
        {
            var chunk = value[..unit];
            var repeats = value.Length / unit;
            if (repeats >= 3 && value.StartsWith(string.Concat(Enumerable.Repeat(chunk, repeats)), StringComparison.Ordinal))
            {
                return true;
            }
        }

        return false;
    }

    /// <summary>Whisper 的固定模板，命中任意一处即视为幻听。</summary>
    [GeneratedRegex(
        @"请不吝点赞|明镜与点点栏目|字幕由\s*amara|amara\.org|thank you for watching|thanks for watching|subscribe to|ご視聴|チャンネル登録|ありがとうございました|以下是普通话|字幕由.{0,4}提供",
        RegexOptions.IgnoreCase)]
    private static partial Regex KnownHallucination();

    [GeneratedRegex(@"^\s*[\[\(【（][^\]\)】）]{0,30}[\]\)】）]\s*$", RegexOptions.Multiline)]
    private static partial Regex BracketOnlyLine();

    /// <summary>Whisper 的特殊标记，例如 &lt;unk&gt;、&lt;|startoftranscript|&gt;。</summary>
    [GeneratedRegex(@"<unk>|<\|[^|>]*\|>", RegexOptions.IgnoreCase)]
    private static partial Regex SpecialToken();

    [GeneratedRegex(@"(?:\r?\n){2,}")]
    private static partial Regex BlankLines();

    [GeneratedRegex(@"[ \t]+")]
    private static partial Regex HorizontalWhitespace();
}
