using System.Text.Json;
using VoxStone.Core.Models;

namespace VoxStone.Core.Services;

/// <summary>usage.json 的读写，和设置文件放在同一目录。</summary>
public sealed class UsageStatsStore
{
    private static readonly JsonSerializerOptions JsonOptions = new(JsonSerializerDefaults.Web)
    {
        WriteIndented = true,
        ReadCommentHandling = JsonCommentHandling.Skip,
        AllowTrailingCommas = true,
    };

    private readonly object _sync = new();
    private UsageStats? _stats;

    public UsageStatsStore(string? baseDirectory = null)
    {
        DirectoryPath = baseDirectory ?? Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData),
            "VoxStone");
        FilePath = Path.Combine(DirectoryPath, "usage.json");
    }

    public string DirectoryPath { get; }

    public string FilePath { get; }

    public UsageStats Load()
    {
        lock (_sync)
        {
            _stats ??= LoadCore();
            return _stats;
        }
    }

    public UsageStats Record(int chars)
    {
        lock (_sync)
        {
            var stats = _stats ??= LoadCore();
            stats.Record(DateTime.Now, chars);

            try
            {
                SaveCore(stats);
            }
            catch (Exception ex)
            {
                AppLog.Error($"保存用量统计失败：{FilePath}", ex);
            }

            return stats;
        }
    }

    private UsageStats LoadCore()
    {
        Directory.CreateDirectory(DirectoryPath);

        if (!File.Exists(FilePath))
        {
            return new UsageStats();
        }

        try
        {
            var json = File.ReadAllText(FilePath);
            return JsonSerializer.Deserialize<UsageStats>(json, JsonOptions) ?? new UsageStats();
        }
        catch (JsonException)
        {
            var backup = FilePath + ".corrupt-" + DateTime.Now.ToString("yyyyMMddHHmmss");
            File.Move(FilePath, backup, overwrite: true);
            AppLog.Error($"用量统计文件损坏，已备份到 {backup}，并重新开始统计");
            return new UsageStats();
        }
        catch (Exception ex)
        {
            AppLog.Error($"读取用量统计失败：{FilePath}", ex);
            return new UsageStats();
        }
    }

    private void SaveCore(UsageStats stats)
    {
        Directory.CreateDirectory(DirectoryPath);

        var temp = FilePath + ".tmp";
        File.WriteAllText(temp, JsonSerializer.Serialize(stats, JsonOptions));
        File.Move(temp, FilePath, overwrite: true);
    }
}
