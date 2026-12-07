using VoxStone.Core.Services;
using Xunit;

namespace VoxStone.Core.Tests;

public sealed class TextPostProcessorTests
{
    [Fact]
    public void RemovesBlankAudioArtifact()
    {
        Assert.Equal("你好世界", TextPostProcessor.Clean("  [BLANK_AUDIO] 你好世界 "));
    }

    [Fact]
    public void RemovesBracketOnlyLines()
    {
        Assert.Equal("第一句话\n第二句话", TextPostProcessor.Clean("第一句话\n(音乐)\n第二句话"));
    }

    [Fact]
    public void KeepsNormalTextUntouched()
    {
        Assert.Equal("帮我把这段文字整理一下。", TextPostProcessor.Clean("帮我把这段文字整理一下。"));
    }

    [Fact]
    public void ReturnsEmptyForWhitespace()
    {
        Assert.Equal(string.Empty, TextPostProcessor.Clean("   "));
        Assert.Equal(string.Empty, TextPostProcessor.Clean(null));
    }
}
