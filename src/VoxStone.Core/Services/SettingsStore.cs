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
                var defaults = new AppSettings();
                SaveCore(defaults);
                return defaults;
            }

            try
            {
                var json = File.ReadAllText(FilePath);
                return JsonSerializer.Deserialize<AppSettings>(json, JsonOptions) ?? new AppSettings();
            }
            catch (JsonException)
            {
                var backup = FilePath + ".corrupt-" + DateTime.Now.ToString("yyyyMMddHHmmss");
                File.Move(FilePath, backup, overwrite: true);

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
            SaveCore(settings);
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
