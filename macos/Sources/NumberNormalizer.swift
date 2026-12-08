import Foundation

/// 把中文口语数字转成阿拉伯数字，例如「零八零九」→「0809」、「二零二六年」→「2026年」
enum NumberNormalizer {
    private static let digitMap: [Character: String] = [
        "零": "0", "〇": "0", "一": "1", "幺": "1", "二": "2", "两": "2", "三": "3",
        "四": "4", "五": "5", "六": "6", "七": "7", "八": "8", "九": "9"
    ]
    private static let unitMap: [Character: Int] = [
        "十": 10, "百": 100, "千": 1_000, "万": 10_000, "亿": 100_000_000
    ]
    private static let numeralChars: Set<Character> =
        Set(digitMap.keys).union(unitMap.keys).union(["点"])

    /// 单个数字后面跟这些量词时才转换，避免「一下」「一会儿」被误转
    private static let suffixUnits: Set<Character> = [
        "个", "人", "次", "年", "月", "日", "号", "时", "分", "秒",
        "块", "元", "角", "毛", "米", "克", "斤", "升", "度", "岁",
        "天", "周", "层", "楼", "页", "篇", "本", "台", "辆", "只",
        "件", "条", "张", "位", "名", "倍", "%", "％", "℃"
    ]

    static func normalize(_ text: String) -> String {
        let chars = Array(text)
        var out = ""
        var i = 0

        while i < chars.count {
            let c = chars[i]

            // 百分之三十 → 30%，千分之五 → 5‰
            if (c == "百" || c == "千"), i + 2 < chars.count,
               chars[i + 1] == "分", chars[i + 2] == "之" {
                var j = i + 3
                var run = ""
                var dotSeen = false
                while j < chars.count, numeralChars.contains(chars[j]) {
                    if chars[j] == "点" {
                        if dotSeen { break }
                        dotSeen = true
                    }
                    run.append(chars[j])
                    j += 1
                }
                if let value = valueOrSequence(run) {
                    out += value + (c == "百" ? "%" : "‰")
                    i = j
                } else {
                    out.append(c)
                    i += 1
                }
                continue
            }

            guard numeralChars.contains(c) else {
                out.append(c)
                i += 1
                continue
            }

            let start = i
            var run = ""
            var dotSeen = false
            while i < chars.count {
                let ch = chars[i]
                guard numeralChars.contains(ch) else { break }
                if ch == "点" {
                    if dotSeen { break }
                    dotSeen = true
                }
                run.append(ch)
                i += 1
            }

            if let converted = convert(run: run, chars: chars, start: start, end: i) {
                out += converted
            } else {
                out += run
            }
        }
        return out
    }

    private static func convert(run: String, chars: [Character], start: Int, end: Int) -> String? {
        guard !run.isEmpty else { return nil }

        if run.contains("点") {
            // 一点半 / 三点钟
            if run.hasSuffix("点") {
                if end < chars.count, chars[end] == "半" || chars[end] == "钟",
                   let value = valueOrSequence(String(run.dropLast())) {
                    return value + "点"
                }
                return nil
            }
            let parts = run.split(separator: "点", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty,
                  let left = valueOrSequence(String(parts[0])),
                  let right = digitSequence(String(parts[1])) else { return nil }
            return "\(left).\(right)"
        }

        if let value = parseValue(run) {
            return String(value)
        }

        guard let seq = digitSequence(run) else { return nil }
        if run.count >= 2 {
            // 两个字都是数字时，若前后都是汉字且后面不是量词，多半是成语（乱七八糟），不转
            if run.count == 2 {
                let prev = start > 0 ? chars[start - 1] : nil
                let next = end < chars.count ? chars[end] : nil
                if let prev, let next, isHan(prev), isHan(next), !suffixUnits.contains(next) {
                    return nil
                }
            }
            return seq
        }

        // 单个数字：后面是量词，或前面是「第」，或「点钟/点半」时才转
        let next = end < chars.count ? chars[end] : nil
        let next2 = end + 1 < chars.count ? chars[end + 1] : nil
        if let next, suffixUnits.contains(next) { return seq }
        if next == "点", next2 == "半" || next2 == "钟" { return seq }
        if start > 0, chars[start - 1] == "第" { return seq }
        return nil
    }

    /// 纯数字串，保留前导零（零八零九 → 0809）
    private static func digitSequence(_ run: String) -> String? {
        var result = ""
        for ch in run {
            guard let digit = digitMap[ch] else { return nil }
            result += digit
        }
        return result
    }

    private static func valueOrSequence(_ run: String) -> String? {
        if let value = parseValue(run) {
            return String(value)
        }
        return digitSequence(run)
    }

    /// 含十/百/千/万/亿的中文数字转数值
    private static func isHan(_ ch: Character) -> Bool {
        guard let scalar = ch.unicodeScalars.first else { return false }
        return (0x4E00...0x9FFF).contains(scalar.value)
    }

    private static func parseValue(_ run: String) -> Int? {
        guard run.contains(where: { unitMap[$0] != nil }) else { return nil }

        var total = 0
        var section = 0
        var number = 0

        for ch in run {
            if let digit = digitMap[ch] {
                number = Int(digit) ?? 0
            } else if let unit = unitMap[ch] {
                if unit >= 10_000 {
                    total += (section + number) * unit
                    section = 0
                } else {
                    section += (number == 0 ? 1 : number) * unit
                }
                number = 0
            } else {
                return nil
            }
        }
        return total + section + number
    }
}
