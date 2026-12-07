using VoxStone.Core.Services;
using Xunit;

namespace VoxStone.Core.Tests;

public sealed class SettingsStoreTests : IDisposable
{
    private readonly string _directory = Path.Combine(
        Path.GetTempPath(),
        "VoxStoneTests",
        Guid.NewGuid().ToString("N"));

    public void Dispose()
    {
        try
        {
            Directory.Delete(_directory, recursive: true);
        }
        catch
        {
            // 测试清理失败不影响结果。
        }
    }

    [Fact]
    public void LoadCreatesDefaultSettingsFile()
    {
        var store = new SettingsStore(_directory);

        var settings = store.Load();

        Assert.True(File.Exists(store.FilePath));
        Assert.Equal("Ctrl+Alt+K", settings.Hotkey);
        Assert.Equal("zh", settings.Language);
        Assert.Equal(-1, settings.InputDeviceNumber);
    }

    [Fact]
    public void SaveAndReloadRoundTrips()
    {
        var store = new SettingsStore(_directory);
        var settings = store.Load();
        settings.Hotkey = "Ctrl+Shift+Space";
        settings.UseClipboardPaste = true;
        settings.InputDeviceNumber = 2;

        store.Save(settings);
        var reloaded = new SettingsStore(_directory).Load();

        Assert.Equal("Ctrl+Shift+Space", reloaded.Hotkey);
        Assert.True(reloaded.UseClipboardPaste);
        Assert.Equal(2, reloaded.InputDeviceNumber);
    }

    [Fact]
    public void CorruptFileIsBackedUpAndReplacedWithDefaults()
    {
        Directory.CreateDirectory(_directory);
        var store = new SettingsStore(_directory);
        File.WriteAllText(store.FilePath, "{ this is not json");

        var settings = store.Load();

        Assert.Equal("Ctrl+Alt+K", settings.Hotkey);
        Assert.Single(Directory.GetFiles(_directory, "settings.json.corrupt-*"));
    }
}
