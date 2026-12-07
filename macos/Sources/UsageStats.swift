import Foundation

/// 记录使用次数、输出字数、口述时长，以及按日期/应用维度的统计
final class UsageStats {
    static let shared = UsageStats()

    struct DayRecord: Codable {
        var chars = 0
        var count = 0
        var seconds: Double = 0
    }

    struct AppRecord: Codable {
        var count = 0
        var chars = 0
    }

    struct DayPoint: Identifiable {
        let id = UUID()
        let date: Date
        let chars: Int
        let count: Int
        let seconds: Double
    }

    struct AppRow: Identifiable {
        let id = UUID()
        let name: String
        let count: Int
        let chars: Int
    }

    /// 普通打字速度估算（字/分钟）
    static let typingCharsPerMinute: Double = 40

    private let d = UserDefaults.standard
    private let dateKey = "usage.today.date"
    private let todayCountKey = "usage.today.count"
    private let todayCharsKey = "usage.today.chars"
    private let todaySecondsKey = "usage.today.seconds"
    private let totalCountKey = "usage.total.count"
    private let totalCharsKey = "usage.total.chars"
    private let totalSecondsKey = "usage.total.seconds"
    private let totalSpeechCharsKey = "usage.total.speechChars"
    private let dailyKey = "usage.daily.v2"
    private let appsKey = "usage.apps.v2"

    private var calendar: Calendar { Calendar.current }

    private var todayString: String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date())
    }

    private func rolloverIfNeeded() {
        let today = todayString
        if d.string(forKey: dateKey) != today {
            d.set(today, forKey: dateKey)
            d.set(0, forKey: todayCountKey)
            d.set(0, forKey: todayCharsKey)
            d.set(0, forKey: todaySecondsKey)
        }
    }

    // MARK: - 今日 / 累计

    var todayCount: Int {
        rolloverIfNeeded()
        return d.integer(forKey: todayCountKey)
    }

    var todayChars: Int {
        rolloverIfNeeded()
        return d.integer(forKey: todayCharsKey)
    }

    var todaySeconds: Double {
        rolloverIfNeeded()
        return d.double(forKey: todaySecondsKey)
    }

    var totalCount: Int { d.integer(forKey: totalCountKey) }
    var totalChars: Int { d.integer(forKey: totalCharsKey) }
    var totalSeconds: Double { d.double(forKey: totalSecondsKey) }

    /// 按打字 40 字/分钟估算，口述节省的时间（秒）
    var savedSeconds: Double {
        max(0, Double(totalChars) / Self.typingCharsPerMinute * 60 - totalSeconds)
    }

    /// 平均口述速度（字/分钟），只统计带时长的记录
    var averageSpeed: Double {
        totalSeconds > 0 ? Double(d.integer(forKey: totalSpeechCharsKey)) / (totalSeconds / 60) : 0
    }

    // MARK: - 记录

    func record(chars: Int, seconds: Double, app: String?) {
        guard chars > 0 else { return }
        rolloverIfNeeded()
        let seconds = max(0, min(seconds, 600))

        d.set(todayCount + 1, forKey: todayCountKey)
        d.set(todayChars + chars, forKey: todayCharsKey)
        d.set(todaySeconds + seconds, forKey: todaySecondsKey)
        d.set(totalCount + 1, forKey: totalCountKey)
        d.set(totalChars + chars, forKey: totalCharsKey)
        d.set(totalSeconds + seconds, forKey: totalSecondsKey)
        if seconds > 0 {
            d.set(d.integer(forKey: totalSpeechCharsKey) + chars, forKey: totalSpeechCharsKey)
        }

        // 按天
        var dayMap = daily
        var day = dayMap[todayString] ?? DayRecord()
        day.chars += chars
        day.count += 1
        day.seconds += seconds
        dayMap[todayString] = day
        daily = dayMap

        // 按应用
        if let app, !app.isEmpty {
            var appMap = apps
            var item = appMap[app] ?? AppRecord()
            item.count += 1
            item.chars += chars
            appMap[app] = item
            apps = appMap
        }
    }

    func record(chars: Int) {
        record(chars: chars, seconds: 0, app: nil)
    }

    // MARK: - 图表数据

    /// 最近 N 天（含今天）的每日数据
    func dailyPoints(days: Int = 7) -> [DayPoint] {
        let map = daily
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        var result: [DayPoint] = []
        for offset in stride(from: days - 1, through: 0, by: -1) {
            guard let date = calendar.date(byAdding: .day, value: -offset, to: Date()) else { continue }
            let key = f.string(from: date)
            let record: DayRecord
            if let saved = map[key] {
                record = saved
            } else if offset == 0 {
                // 兼容旧版本：今天的历史还没写入时，用今日累计值兜底
                record = DayRecord(chars: todayChars, count: todayCount, seconds: todaySeconds)
            } else {
                record = DayRecord()
            }
            result.append(DayPoint(date: date, chars: record.chars, count: record.count, seconds: record.seconds))
        }
        return result
    }

    func appRows() -> [AppRow] {
        apps.map { AppRow(name: $0.key, count: $0.value.count, chars: $0.value.chars) }
            .sorted { $0.count > $1.count }
    }

    // MARK: - 存储

    private var daily: [String: DayRecord] {
        get {
            guard let data = d.data(forKey: dailyKey),
                  let map = try? JSONDecoder().decode([String: DayRecord].self, from: data) else {
                return [:]
            }
            return map
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) {
                d.set(data, forKey: dailyKey)
            }
        }
    }

    private var apps: [String: AppRecord] {
        get {
            guard let data = d.data(forKey: appsKey),
                  let map = try? JSONDecoder().decode([String: AppRecord].self, from: data) else {
                return [:]
            }
            return map
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) {
                d.set(data, forKey: appsKey)
            }
        }
    }
}
