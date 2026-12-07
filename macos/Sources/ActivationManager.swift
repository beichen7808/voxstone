import Foundation
import CryptoKit

/// 内测包开关：编译时注入 BETA_UNLOCK 后默认已激活并解锁全部功能。
enum BetaMode {
    static var isEnabled: Bool {
#if BETA_UNLOCK
        return true
#else
        return false
#endif
    }
}

/// 邀请码激活：本地 HMAC 校验，无需服务器
/// 邀请码格式：HZ + 4 位编号 + "-" + 8 位签名，例如 HZ0001-AB12CD34
final class ActivationManager {
    static let shared = ActivationManager()

    private let d = UserDefaults.standard
    private let secret = "VoiceInput-Seed-2026-7f3a9c"
    private let prefix = "HZ"

    var isActivated: Bool { BetaMode.isEnabled || d.bool(forKey: "activation.activated") }
    var isFounderVIP: Bool { BetaMode.isEnabled || d.bool(forKey: "activation.founder") }
    var currentCode: String { d.string(forKey: "activation.code") ?? "" }

    /// 生成指定编号的邀请码
    func makeCode(index: Int) -> String {
        let serial = String(format: "%04d", index)
        let payload = prefix + serial
        let sig = Self.hmac(payload).prefix(8).uppercased()
        return "\(payload)-\(sig)"
    }

    /// 校验并激活
    func activate(code input: String) -> Bool {
        let code = input.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let parts = code.split(separator: "-")
        guard parts.count == 2 else { return false }
        let payload = String(parts[0])
        let sig = String(parts[1])
        guard payload.hasPrefix(prefix),
              payload.count == prefix.count + 4,
              sig.count == 8 else { return false }

        let expected = String(Self.hmac(payload).prefix(8).uppercased())
        guard sig == expected else { return false }

        d.set(true, forKey: "activation.activated")
        d.set(true, forKey: "activation.founder")
        d.set(code, forKey: "activation.code")
        return true
    }

    private static func hmac(_ text: String) -> String {
        let key = SymmetricKey(data: Data("VoiceInput-Seed-2026-7f3a9c".utf8))
        let mac = HMAC<SHA256>.authenticationCode(for: Data(text.utf8), using: key)
        return mac.map { String(format: "%02x", $0) }.joined()
    }
}
