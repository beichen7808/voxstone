using VoxStone.Core.Models;
using VoxStone.Core.Services;
using Xunit;

namespace VoxStone.Core.Tests;

public sealed class UsageStatsTests
{
    [Fact]
    public void RecordAccumulatesTotalsAndToday()
    {
        var stats = new UsageStats();
        var now = new DateTime(2026, 12, 7, 10, 0, 0);

        stats.Record(now, 12);
        stats.Record(now, 8);
        stats.Record(now.AddDays(-1), 5);

        Assert.Equal(3, stats.TotalCount);
        Assert.Equal(25, stats.TotalChars);
        Assert.Equal(2, stats.Day(now)!.Count);
        Assert.Equal(20, stats.Day(now)!.Chars);
        Assert.Equal(1, stats.Day(now.AddDays(-1))!.Count);
    }

    [Fact]
    public void IgnoresEmptyResults()
    {
        var stats = new UsageStats();

        stats.Record(DateTime.Now, 0);

        Assert.Equal(0, stats.TotalCount);
        Assert.Empty(stats.Days);
    }

    [Fact]
    public void SavedSecondsUsesTypingSpeed()
    {
        Assert.Equal(60, UsageStats.SavedSeconds(40), 3);
        Assert.Equal(0, UsageStats.SavedSeconds(0), 3);
    }

    [Fact]
    public void StorePersistsAcrossInstances()
    {
        var directory = Path.Combine(Path.GetTempPath(), "voxstone-stats-" + Guid.NewGuid().ToString("N"));

        try
        {
            var store = new UsageStatsStore(directory);
            store.Record(10);

            var reloaded = new UsageStatsStore(directory).Load();

            Assert.Equal(1, reloaded.TotalCount);
            Assert.Equal(10, reloaded.TotalChars);
            Assert.True(File.Exists(Path.Combine(directory, "usage.json")));
        }
        finally
        {
            if (Directory.Exists(directory))
            {
                Directory.Delete(directory, recursive: true);
            }
        }
    }
}
