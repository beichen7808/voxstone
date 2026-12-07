using VoxStone.Core.Native;
using VoxStone.Core.Services;
using Xunit;

namespace VoxStone.Core.Tests;

public sealed class HotkeyGestureTests
{
    [Fact]
    public void ParsesDefaultGesture()
    {
        Assert.True(HotkeyGesture.TryParse("Ctrl+Alt+K", out var gesture));
        Assert.Equal(Win32.MOD_CONTROL | Win32.MOD_ALT, gesture.Modifiers);
        Assert.Equal(0x4Bu, gesture.VirtualKey);
    }

    [Fact]
    public void ParsesCaseInsensitivelyAndRoundTrips()
    {
        Assert.True(HotkeyGesture.TryParse(" ctrl + shift + f1 ", out var gesture));
        Assert.Equal("Ctrl+Shift+F1", gesture.ToString());
    }

    [Theory]
    [InlineData("K")]
    [InlineData("Ctrl+Alt")]
    [InlineData("Ctrl+Alt+NotAKey")]
    [InlineData("")]
    [InlineData(null)]
    public void RejectsInvalidGestures(string? text)
    {
        Assert.False(HotkeyGesture.TryParse(text, out _));
    }
}
