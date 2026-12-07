using System.Text.Json;
using VoxStone.Core.Models;

namespace VoxStone.Core.Services;

/// <summary>settings.json 的读写，写入使用临时文件 + 原子替换，避免半截文件。</summary>
public sealed class SettingsStore
{
    private static readonly JsonSerializerOptions JsonOptions = new(JsonSerializerDefaults.Web)
    {
        WriteIndented = true,
        ReadCommentHandling = JsonCommentHandling.Skip,
        AllowTrailingCommas = true,
    };

    private readonly object _sync = new();

    public SettingsStore(string? baseDirectory = null)
    {
        DirectoryPath = baseDirectory ?? Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData),
            "VoxStone");
        FilePath = Path.Combine(DirectoryPath, "settings.json");
    }

    public string DirectoryPath { get; }

    public string FilePath { get; }

    public AppSettings Load()
    {
        lock (_sync)
        {
            Directory.CreateDirectory(DirectoryPath);

            if (!File.Exists(FilePath))
            {
                AppLog.Info($"设置文件不存在，写入默认值：{FilePath}");
                var defaults = new AppSettings();
                SaveCore(defaults);
                return defaults;
            }

            AppLog.Info($"读取设置：{FilePath}");

            try
            {
                var json = File.ReadAllText(FilePath);
                return JsonSerializer.Deserialize<AppSettings>(json, JsonOptions) ?? new AppSettings();
            }
            catch (JsonException)
            {
                var backup = FilePath + ".corrupt-" + DateTime.Now.ToString("yyyyMMddHHmmss");
                File.Move(FilePath, backup, overwrite: true);
                AppLog.Error($"设置文件损坏，已备份到 {backup}，并恢复默认值");

                var defaults = new AppSettings();
                SaveCore(defaults);
                return defaults;
            }
        }
    }

    public void Save(AppSettings settings)
    {
        ArgumentNullException.ThrowIfNull(settings);
        lock (_sync)
        {
            try
            {
                SaveCore(settings);
            }
            catch (Exception ex)
            {
                AppLog.Error($"保存设置失败：{FilePath}", ex);
                throw;
            }
        }
    }

    private void SaveCore(AppSettings settings)
    {
        Directory.CreateDirectory(DirectoryPath);

        var temp = FilePath + ".tmp";
        File.WriteAllText(temp, JsonSerializer.Serialize(settings, JsonOptions));
        File.Move(temp, FilePath, overwrite: true);
    }
}
