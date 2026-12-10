namespace VoxStone.Core.Models;

public sealed record WhisperModelInfo(string FileName, string DisplayName, long ApproxBytes)
{
    public string DownloadUrl => "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/" + FileName;
}

/// <summary>可选的本地 Whisper 模型（ggml，来自 whisper.cpp）。</summary>
public static class ModelCatalog
{
    public static IReadOnlyList<WhisperModelInfo> All { get; } = new[]
    {
        new WhisperModelInfo("ggml-tiny-q5_1.bin", "Tiny · 极速（约 32 MB）", 32L * 1024 * 1024),
        new WhisperModelInfo("ggml-base-q5_1.bin", "Base · 轻量（约 60 MB）", 60L * 1024 * 1024),
        new WhisperModelInfo("ggml-small-q5_1.bin", "Small · 推荐（约 190 MB）", 190L * 1024 * 1024),

        // 高精度档统一走量化权重：同样的准确率，显存 / 内存带宽只要三分之一左右，
        // Vulkan 上直接体现为更快的出字。fp16 的 1.5 GB medium 在核显上既慢又容易爆显存。
        new WhisperModelInfo("ggml-medium-q5_0.bin", "Medium · 高精度（约 540 MB）", 540L * 1024 * 1024),
        new WhisperModelInfo(
            "ggml-large-v3-turbo-q5_0.bin",
            "Large v3 Turbo · 最高精度（约 580 MB）",
            580L * 1024 * 1024),
    };

    public static WhisperModelInfo Default => All.First(m => m.FileName == "ggml-small-q5_1.bin");

    public static WhisperModelInfo? Find(string? fileName) =>
        string.IsNullOrWhiteSpace(fileName) ? null : All.FirstOrDefault(m => m.FileName == fileName);

    /// <summary>旧版本用过的文件名 → 现在对应的文件，用于升级时平滑迁移。</summary>
    private static readonly Dictionary<string, string> LegacyNames = new(StringComparer.OrdinalIgnoreCase)
    {
        ["ggml-medium.bin"] = "ggml-medium-q5_0.bin",
    };

    /// <summary>把设置里的旧模型名迁移到当前目录，认识的名字原样返回。</summary>
    public static string Migrate(string? fileName)
    {
        if (string.IsNullOrWhiteSpace(fileName))
        {
            return Default.FileName;
        }

        if (Find(fileName) is not null)
        {
            return fileName;
        }

        return LegacyNames.TryGetValue(fileName, out var replacement)
            ? replacement
            : Default.FileName;
    }
}
