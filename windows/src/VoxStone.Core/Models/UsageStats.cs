namespace VoxStone.Core.Models;

/// <summary>某一天的识别用量。</summary>
public sealed class UsageDay
{
    public string Date { get; set; } = string.Empty;

    public int Count { get; set; }

    public long Chars { get; set; }
}

/// <summary>本地累计用量，用于统计看板。默认按每分钟 40 字估算节省的打字时间。</summary>
public sealed class UsageStats
{
    public const int DefaultTypingCharsPerMinute = 40;

    public int TotalCount { get; set; }

    public long TotalChars { get; set; }

    public List<UsageDay> Days { get; set; } = new();

    public void Record(DateTime localNow, int chars)
    {
        if (chars <= 0)
        {
            return;
        }

        var date = localNow.ToString("yyyy-MM-dd");
        var day = Days.FirstOrDefault(item => item.Date == date);
        if (day is null)
        {
            day = new UsageDay { Date = date };
            Days.Add(day);
        }

        day.Count++;
        day.Chars += chars;
        TotalCount++;
        TotalChars += chars;

        Days.Sort((left, right) => string.CompareOrdinal(left.Date, right.Date));
        if (Days.Count > 366)
        {
            Days.RemoveRange(0, Days.Count - 366);
        }
    }

    public UsageDay? Day(DateTime localNow)
    {
        var date = localNow.ToString("yyyy-MM-dd");
        return Days.FirstOrDefault(item => item.Date == date);
    }

    public static double SavedSeconds(long chars, int charsPerMinute = DefaultTypingCharsPerMinute)
    {
        if (chars <= 0 || charsPerMinute <= 0)
        {
            return 0;
        }

        return chars / (double)charsPerMinute * 60;
    }
}
