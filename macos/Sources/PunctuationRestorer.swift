import Foundation
import CVozPunct

/// 基于本地 onnx 模型的离线标点补全
final class PunctuationRestorer {
    static let shared = PunctuationRestorer()

    private var modelPath: String?
    private var failed = false
    private let queue = DispatchQueue(label: "com.voxstone.punctuation")

    private init() {
        if let url = Bundle.main.url(forResource: "model.int8", withExtension: "onnx", subdirectory: "punct") {
            modelPath = url.path
            vlog("标点模型已就绪: \(url.lastPathComponent)")
        } else {
            vlog("标点模型未找到")
        }
    }

    var isAvailable: Bool { modelPath != nil && !failed }

    /// 后台预热，避免第一次上屏时等待模型加载
    func prewarm() {
        guard Settings.shared.autoPunctuate, isAvailable else { return }
        queue.async { [weak self] in
            guard let self else { return }
            if self.run("你好我们今天测试一下这个功能") != nil {
                vlog("标点模型预热完成")
            } else {
                vlog("标点模型预热失败: \(String(cString: voz_punct_error()))")
            }
        }
    }

    /// 补标点；失败或未启用时原样返回
    func restore(_ text: String, log: Bool = true) -> String {
        guard Settings.shared.autoPunctuate, isAvailable else { return text }
        let cleaned = Self.stripPunctuation(text)
        guard cleaned.count >= 4 else { return text }

        let start = Date()
        var output: String?
        queue.sync { output = run(cleaned) }
        guard let out = output, out.count >= cleaned.count / 2 else {
            if log { vlog("标点补全失败: \(String(cString: voz_punct_error()))") }
            return text
        }
        if log {
            let cost = String(format: "%.0f", Date().timeIntervalSince(start) * 1000)
            vlog("标点补全(\(cost)ms): 【\(out)】")
        }
        return out
    }

    func shutdown() {
        queue.sync { voz_punct_shutdown() }
    }

    private func run(_ text: String) -> String? {
        guard let path = modelPath else { return nil }
        return text.withCString { c in
            guard let p = voz_punct_add(path, c) else {
                failed = true
                return nil
            }
            defer { voz_punct_free(p) }
            return String(cString: p)
        }
    }

    /// 模型只接受无标点文本，先清掉已有标点；保留数字中的小数点
    private static func stripPunctuation(_ text: String) -> String {
        var s = text
        s = s.replacingOccurrences(of: #"[，。？！、；：,?!;:]"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?<!\d)\.|\.(?!\d)"#, with: "", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
