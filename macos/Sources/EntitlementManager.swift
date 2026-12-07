import Foundation

enum Tier: String {
    case free
    case founder
    case pro
}

/// 版本与 AI 额度管理
final class EntitlementManager {
    static let shared = EntitlementManager()

    private let d = UserDefaults.standard

    var tier: Tier {
        if ActivationManager.shared.isFounderVIP { return .founder }
        return d.string(forKey: "entitlement.tier").flatMap(Tier.init) ?? .free
    }

    /// 每月 AI 润色额度（字数）；-1 表示无限
    var monthlyQuota: Int {
        switch tier {
        case .founder: return -1
        case .free: return 0
        case .pro: return d.object(forKey: "entitlement.quota") as? Int ?? 200_000
        }
    }

    private var monthKey: String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM"
        return f.string(from: Date())
    }

    /// 本月已用字数（跨月自动重置）
    var usedThisMonth: Int {
        get {
            if d.string(forKey: "entitlement.month") != monthKey {
                d.set(monthKey, forKey: "entitlement.month")
                d.set(0, forKey: "entitlement.used")
            }
            return d.integer(forKey: "entitlement.used")
        }
        set { d.set(newValue, forKey: "entitlement.used") }
    }

    /// 剩余额度；-1 表示无限
    var remaining: Int {
        if monthlyQuota < 0 { return -1 }
        return max(0, monthlyQuota - usedThisMonth)
    }

    func canUseAI(for chars: Int) -> Bool {
        if tier == .free { return false }
        if monthlyQuota < 0 { return true }
        return usedThisMonth + chars <= monthlyQuota
    }

    func recordUsage(_ chars: Int) {
        guard monthlyQuota >= 0 else { return }
        usedThisMonth += chars
    }

    var tierName: String {
        switch tier {
        case .founder: return "创始用户"
        case .pro: return "Pro"
        case .free: return "免费版"
        }
    }

    /// 订阅页使用的档位名称
    var planTitle: String {
        switch tier {
        case .founder: return "终身买断"
        case .pro: return "Pro 订阅"
        case .free: return "免费版"
        }
    }

    // MARK: - Whisper 体验额度

    /// 免费版每月可体验 Whisper 的次数；-1 表示不限
    var whisperMonthlyLimit: Int {
        switch tier {
        case .founder, .pro: return -1
        case .free: return 20
        }
    }

    var canUseWhisper: Bool {
        whisperMonthlyLimit < 0 || whisperUsedThisMonth < whisperMonthlyLimit
    }

    var whisperRemaining: Int {
        if whisperMonthlyLimit < 0 { return -1 }
        return max(0, whisperMonthlyLimit - whisperUsedThisMonth)
    }

    private var whisperMonthKey: String {
        monthKey
    }

    /// 本月已用的 Whisper 次数（跨月自动重置）
    var whisperUsedThisMonth: Int {
        get {
            if d.string(forKey: "whisper.month") != whisperMonthKey {
                d.set(whisperMonthKey, forKey: "whisper.month")
                d.set(0, forKey: "whisper.used")
            }
            return d.integer(forKey: "whisper.used")
        }
        set { d.set(newValue, forKey: "whisper.used") }
    }

    func recordWhisperUsage() {
        guard whisperMonthlyLimit >= 0 else { return }
        whisperUsedThisMonth += 1
    }
}
