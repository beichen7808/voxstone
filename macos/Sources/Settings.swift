import Foundation
import Carbon.HIToolbox

extension Notification.Name {
    /// 识别引擎被程序自动切换（例如 Whisper 失败回退）
    static let recognitionEngineChanged = Notification.Name("recognitionEngineChanged")
    /// 外观主题变化
    static let appearanceChanged = Notification.Name("appearanceChanged")
    /// Dock 图标显示状态变化
    static let dockIconChanged = Notification.Name("dockIconChanged")
}

/// 统一管理用户设置（快捷键、自动发送等），持久化到 UserDefaults
final class Settings {
    static let shared = Settings()

    private let defaults = UserDefaults.standard

    private enum Key {
        static let hotKeyCode = "hotKeyCode"
        static let hotKeyModifiers = "hotKeyModifiers"
        static let autoSend = "autoSend"
    }

    /// 默认快捷键：⌃⌥K
    private let defaultKeyCode: UInt32 = UInt32(kVK_ANSI_K)
    private let defaultModifiers: UInt32 = UInt32(controlKey | optionKey)

    var hotKeyCode: UInt32 {
        get {
            if let v = defaults.object(forKey: Key.hotKeyCode) as? Int { return UInt32(v) }
            return defaultKeyCode
        }
        set { defaults.set(Int(newValue), forKey: Key.hotKeyCode) }
    }

    var hotKeyModifiers: UInt32 {
        get {
            if let v = defaults.object(forKey: Key.hotKeyModifiers) as? Int { return UInt32(v) }
            return defaultModifiers
        }
        set { defaults.set(Int(newValue), forKey: Key.hotKeyModifiers) }
    }

    var autoSend: Bool {
        get { defaults.object(forKey: Key.autoSend) as? Bool ?? false }
        set { defaults.set(newValue, forKey: Key.autoSend) }
    }

    /// 自定义词典（VIP）：人名、产品名等，注入识别提升准确率
    var customWords: [String] {
        get { defaults.stringArray(forKey: "customWords") ?? [] }
        set { defaults.set(newValue, forKey: "customWords") }
    }

    // MARK: - 音频

    /// 选中的输入设备 id；-1 表示系统默认
    var microphoneDeviceID: Int {
        get { defaults.object(forKey: "microphoneDeviceID") as? Int ?? -1 }
        set { defaults.set(newValue, forKey: "microphoneDeviceID") }
    }

    var muteSpeakerDuringRecording: Bool {
        get { defaults.bool(forKey: "muteSpeakerDuringRecording") }
        set { defaults.set(newValue, forKey: "muteSpeakerDuringRecording") }
    }

    // MARK: - 识别引擎

    /// "system" = macOS 系统识别；"whisper" = WhisperKit 离线高精度
    var recognitionEngine: String {
        get { defaults.string(forKey: "recognitionEngine") ?? "system" }
        set { defaults.set(newValue, forKey: "recognitionEngine") }
    }

    var usesWhisper: Bool { recognitionEngine == "whisper" }

    var whisperModel: String {
        get {
            defaults.string(forKey: "whisperModel")
                ?? "openai_whisper-large-v3-v20240930_turbo_632MB"
        }
        set { defaults.set(newValue, forKey: "whisperModel") }
    }

    /// 使用本地标点模型为连续语音补全逗号、句号
    var autoPunctuate: Bool {
        get { defaults.object(forKey: "autoPunctuate") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "autoPunctuate") }
    }

    // MARK: - 外观与启动

    /// "system" / "light" / "dark"
    var appearanceTheme: String {
        get { defaults.string(forKey: "appearanceTheme") ?? "system" }
        set { defaults.set(newValue, forKey: "appearanceTheme") }
    }

    var silentLaunch: Bool {
        get { defaults.object(forKey: "silentLaunch") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "silentLaunch") }
    }

    var showDockIcon: Bool {
        get { defaults.bool(forKey: "showDockIcon") }
        set { defaults.set(newValue, forKey: "showDockIcon") }
    }

    // MARK: - AI 润色

    var aiEnabled: Bool {
        get { defaults.bool(forKey: "aiEnabled") }
        set { defaults.set(newValue, forKey: "aiEnabled") }
    }

    var aiBaseURL: String {
        get { defaults.string(forKey: "aiBaseURL") ?? "https://api.deepseek.com/v1" }
        set { defaults.set(newValue, forKey: "aiBaseURL") }
    }

    var aiAPIKey: String {
        get { defaults.string(forKey: "aiAPIKey") ?? "" }
        set {
            defaults.set(newValue, forKey: "aiAPIKey")
            vlog("aiAPIKey 已保存，长度=\(newValue.count)")
        }
    }

    var aiModel: String {
        get { defaults.string(forKey: "aiModel") ?? "deepseek-chat" }
        set { defaults.set(newValue, forKey: "aiModel") }
    }

    var aiStyle: String {
        get { defaults.string(forKey: "aiStyle") ?? "轻度整理" }
        set { defaults.set(newValue, forKey: "aiStyle") }
    }

    // MARK: - 代理模式

    var aiUseProxy: Bool {
        get { defaults.bool(forKey: "aiUseProxy") }
        set { defaults.set(newValue, forKey: "aiUseProxy") }
    }

    var aiProxyURL: String {
        get { defaults.string(forKey: "aiProxyURL") ?? "" }
        set { defaults.set(newValue, forKey: "aiProxyURL") }
    }

    var aiProxyToken: String {
        get { defaults.string(forKey: "aiProxyToken") ?? "" }
        set { defaults.set(newValue, forKey: "aiProxyToken") }
    }

    // MARK: - 实验室

    /// 录音开始 / 结束时播放提示音
    var recordingSoundEnabled: Bool {
        get { defaults.bool(forKey: "recordingSoundEnabled") }
        set { defaults.set(newValue, forKey: "recordingSoundEnabled") }
    }

    /// 转写文本按正则规则替换
    var regexReplaceEnabled: Bool {
        get { defaults.bool(forKey: "regexReplaceEnabled") }
        set { defaults.set(newValue, forKey: "regexReplaceEnabled") }
    }

    /// 每行一条规则：匹配内容 => 替换内容（# 开头为注释）
    var regexRules: String {
        get { defaults.string(forKey: "regexRules") ?? "" }
        set { defaults.set(newValue, forKey: "regexRules") }
    }

    // MARK: - 更新与内测

    /// GitHub Release API 地址；留空表示未配置更新源
    var updateFeedURL: String {
        get { defaults.string(forKey: "updateFeedURL") ?? AppConfig.defaultUpdateFeed }
        set { defaults.set(newValue, forKey: "updateFeedURL") }
    }

    /// 内测申请时填写的邮箱
    var betaAppliedEmail: String {
        get { defaults.string(forKey: "betaAppliedEmail") ?? "" }
        set { defaults.set(newValue, forKey: "betaAppliedEmail") }
    }

    /// 提交内测申请的时间
    var betaAppliedAt: Date? {
        get { defaults.object(forKey: "betaAppliedAt") as? Date }
        set { defaults.set(newValue, forKey: "betaAppliedAt") }
    }

    /// 把修饰键转成符号，例如 ⌃⌥⇧⌘
    static func modifiersSymbol(_ modifiers: UInt32) -> String {
        var s = ""
        if modifiers & UInt32(controlKey) != 0 { s += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { s += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { s += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { s += "⌘" }
        return s
    }

    /// 把按键码转成可读名字
    static func keyName(_ keyCode: UInt32) -> String {
        let map: [Int: String] = [
            kVK_ANSI_A: "A", kVK_ANSI_B: "B", kVK_ANSI_C: "C", kVK_ANSI_D: "D",
            kVK_ANSI_E: "E", kVK_ANSI_F: "F", kVK_ANSI_G: "G", kVK_ANSI_H: "H",
            kVK_ANSI_I: "I", kVK_ANSI_J: "J", kVK_ANSI_K: "K", kVK_ANSI_L: "L",
            kVK_ANSI_M: "M", kVK_ANSI_N: "N", kVK_ANSI_O: "O", kVK_ANSI_P: "P",
            kVK_ANSI_Q: "Q", kVK_ANSI_R: "R", kVK_ANSI_S: "S", kVK_ANSI_T: "T",
            kVK_ANSI_U: "U", kVK_ANSI_V: "V", kVK_ANSI_W: "W", kVK_ANSI_X: "X",
            kVK_ANSI_Y: "Y", kVK_ANSI_Z: "Z",
            kVK_ANSI_0: "0", kVK_ANSI_1: "1", kVK_ANSI_2: "2", kVK_ANSI_3: "3",
            kVK_ANSI_4: "4", kVK_ANSI_5: "5", kVK_ANSI_6: "6", kVK_ANSI_7: "7",
            kVK_ANSI_8: "8", kVK_ANSI_9: "9",
            kVK_Space: "空格", kVK_Return: "回车", kVK_Tab: "Tab", kVK_Escape: "Esc",
            kVK_ANSI_Comma: "，", kVK_ANSI_Period: "。", kVK_ANSI_Slash: "/",
            kVK_ANSI_Semicolon: ";", kVK_ANSI_Quote: "'", kVK_ANSI_Backslash: "\\",
            kVK_ANSI_LeftBracket: "[", kVK_ANSI_RightBracket: "]",
            kVK_ANSI_Minus: "-", kVK_ANSI_Equal: "=", kVK_ANSI_Grave: "`",
            kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5",
            kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10",
            kVK_F11: "F11", kVK_F12: "F12"
        ]
        return map[Int(keyCode)] ?? "键\(keyCode)"
    }

    /// 当前快捷键的展示文本，例如 ⌃⌥K
    var hotKeyDisplay: String {
        Settings.modifiersSymbol(hotKeyModifiers) + Settings.keyName(hotKeyCode)
    }
}
