using System.Text;
using VoxStone.Core.Services;
using Xunit;

namespace VoxStone.Core.Tests;

public sealed class WavWriterTests
{
    [Fact]
    public void WrapsPcmInValidWavHeader()
    {
        var pcm = new byte[320];

        var wav = WavWriter.FromPcm16(pcm);

        Assert.Equal(44 + pcm.Length, wav.Length);
        Assert.Equal("RIFF", Encoding.ASCII.GetString(wav, 0, 4));
        Assert.Equal("WAVE", Encoding.ASCII.GetString(wav, 8, 4));
        Assert.Equal("fmt ", Encoding.ASCII.GetString(wav, 12, 4));
        Assert.Equal(1, BitConverter.ToInt16(wav, 20));
        Assert.Equal(1, BitConverter.ToInt16(wav, 22));
        Assert.Equal(16000, BitConverter.ToInt32(wav, 24));
        Assert.Equal(16, BitConverter.ToInt16(wav, 34));
        Assert.Equal("data", Encoding.ASCII.GetString(wav, 36, 4));
        Assert.Equal(pcm.Length, BitConverter.ToInt32(wav, 40));
    }

    [Fact]
    public void EmptyPcmProducesEmptyArray()
    {
        Assert.Empty(WavWriter.FromPcm16(Array.Empty<byte>()));
    }
}
