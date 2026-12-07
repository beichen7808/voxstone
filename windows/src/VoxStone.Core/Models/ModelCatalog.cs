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
        new WhisperModelInfo("ggml-medium-q5_1.bin", "Medium · 高精度（约 540 MB）", 540L * 1024 * 1024),
    };

    public static WhisperModelInfo Default => All.First(m => m.FileName == "ggml-small-q5_1.bin");

    public static WhisperModelInfo? Find(string? fileName) =>
        string.IsNullOrWhiteSpace(fileName) ? null : All.FirstOrDefault(m => m.FileName == fileName);
}
