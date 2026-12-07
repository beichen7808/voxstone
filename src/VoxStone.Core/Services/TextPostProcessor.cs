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

        value = BracketOnlyLine().Replace(value, string.Empty);
        value = BlankLines().Replace(value, "\n");
        value = HorizontalWhitespace().Replace(value, " ");
        return value.Trim();
    }

    [GeneratedRegex(@"^\s*[\[\(【（][^\]\)】）]{0,30}[\]\)】）]\s*$", RegexOptions.Multiline)]
    private static partial Regex BracketOnlyLine();

    [GeneratedRegex(@"(?:\r?\n){2,}")]
    private static partial Regex BlankLines();

    [GeneratedRegex(@"[ \t]+")]
    private static partial Regex HorizontalWhitespace();
}
