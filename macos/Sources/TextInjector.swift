import AppKit
import ApplicationServices

/// 简易文件日志，方便排查运行时问题
func vlog(_ message: String) {
    let line = "[\(Date())] \(message)\n"
    let path = "/tmp/voiceinput.log"
    guard let data = line.data(using: .utf8) else { return }
    if let fh = FileHandle(forWritingAtPath: path) {
        fh.seekToEndOfFile()
        fh.write(data)
        fh.closeFile()
    } else {
        FileManager.default.createFile(atPath: path, contents: data)
    }
}

/// 把文字送到当前焦点输入框：写剪贴板 + 模拟 ⌘V；可选模拟回车发送
enum TextInjector {
    static var hasAccessibilityPermission: Bool {
        AXIsProcessTrusted()
    }

    static func requestAccessibilityPermission() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        AXIsProcessTrustedWithOptions(options)
        vlog("已发起辅助功能授权引导")
    }

    static func copyToClipboard(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        vlog("剪贴板已写入: \(text.count) 字")
    }

    static func paste(_ text: String) {
        copyToClipboard(text)
        vlog("准备粘贴: 字数=\(text.count) 辅助功能=\(AXIsProcessTrusted())")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            sendKey(0x09, flags: .maskCommand) // ⌘V
        }
    }

    static func testPaste() {
        paste("语音输入测试 " + String(Int.random(in: 1000...9999)))
    }

    static func pressEnter() {
        sendKey(0x24, flags: []) // Return
    }

    private static func sendKey(_ virtualKey: CGKeyCode, flags: CGEventFlags) {
        guard let source = CGEventSource(stateID: .combinedSessionState) else {
            vlog("事件源创建失败")
            return
        }
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: virtualKey, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: virtualKey, keyDown: false) else {
            vlog("按键事件创建失败")
            return
        }
        down.flags = flags
        up.flags = flags
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        vlog("已发送按键 keyCode=\(virtualKey) flags=\(flags.rawValue)")
    }
}
