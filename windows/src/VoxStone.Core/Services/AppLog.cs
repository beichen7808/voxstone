using System.Text;

namespace VoxStone.Core.Services;

/// <summary>
/// 轻量文件日志，便于内测用户回传问题现场。
/// 位置：%APPDATA%\VoxStone\logs\app-yyyyMMdd.log，自动保留最近 14 天。
/// </summary>
public static class AppLog
{
    private static readonly object Sync = new();
    private static bool _cleanupDone;

    public static string DirectoryPath => Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData),
        "VoxStone",
        "logs");

    public static string CurrentFilePath =>
        Path.Combine(DirectoryPath, $"app-{DateTime.Now:yyyyMMdd}.log");

    public static void Info(string message) => Write("INFO", message);

    public static void Warn(string message) => Write("WARN", message);

    public static void Error(string message, Exception? exception = null) =>
        Write("ERROR", exception is null ? message : $"{message}{Environment.NewLine}{exception}");

    private static void Write(string level, string message)
    {
        try
        {
            lock (Sync)
            {
                Directory.CreateDirectory(DirectoryPath);
                CleanupOldLogs();

                var line = $"{DateTime.Now:yyyy-MM-dd HH:mm:ss.fff} [{level}] [T{Environment.CurrentManagedThreadId}] {message}{Environment.NewLine}";
                File.AppendAllText(CurrentFilePath, line, Encoding.UTF8);
            }
        }
        catch
        {
            // 日志写入失败不能影响主流程。
        }
    }

    private static void CleanupOldLogs()
    {
        if (_cleanupDone)
        {
            return;
        }

        _cleanupDone = true;

        try
        {
            var cutoff = DateTime.Now.AddDays(-14);
            foreach (var file in Directory.EnumerateFiles(DirectoryPath, "app-*.log"))
            {
                if (File.GetLastWriteTime(file) < cutoff)
                {
                    File.Delete(file);
                }
            }
        }
        catch
        {
            // 清理失败忽略。
        }
    }
}
