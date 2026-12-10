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
    /// 判断一段识别结果是否属于幻听：整条命中固定句、全是同一个字符、或短句连续重复。
    /// 只用于实时预览等对准确度要求低的场景，整段结果仍以模型输出为准。
    /// </summary>
    public static bool LooksLikeHallucination(string? text)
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

        if (value.Length >= 2 && value.Distinct().Count() == 1)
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
