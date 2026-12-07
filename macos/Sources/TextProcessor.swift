import Foundation

/// 把转写文本按用户自定义的正则规则做替换
enum TextProcessor {
    struct Rule {
        let pattern: String
        let replacement: String
    }

    /// 解析规则文本，每行一条「匹配 => 替换」，# 开头为注释
    static func parseRules(_ raw: String) -> (rules: [Rule], invalidLines: [Int]) {
        var rules: [Rule] = []
        var invalid: [Int] = []

        for (index, line) in raw.components(separatedBy: .newlines).enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { continue }
            guard let separator = trimmed.range(of: "=>") else {
                invalid.append(index + 1)
                continue
            }
            let pattern = String(trimmed[..<separator.lowerBound])
                .trimmingCharacters(in: .whitespaces)
            let replacement = String(trimmed[separator.upperBound...])
                .trimmingCharacters(in: .whitespaces)
            guard !pattern.isEmpty, (try? NSRegularExpression(pattern: pattern)) != nil else {
                invalid.append(index + 1)
                continue
            }
            rules.append(Rule(pattern: pattern, replacement: replacement))
        }
        return (rules, invalid)
    }

    /// 应用当前设置中的规则；开关关闭或没有有效规则时原样返回
    static func apply(_ text: String) -> String {
        guard Settings.shared.regexReplaceEnabled else { return text }
        let parsed = parseRules(Settings.shared.regexRules)
        guard !parsed.rules.isEmpty else { return text }

        var result = text
        for rule in parsed.rules {
            guard let regex = try? NSRegularExpression(pattern: rule.pattern) else { continue }
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            result = regex.stringByReplacingMatches(in: result,
                                                    range: range,
                                                    withTemplate: rule.replacement)
        }
        return result
    }
}
