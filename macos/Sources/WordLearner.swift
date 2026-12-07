import Foundation

/// 自动学习：从识别文本中统计反复出现的中文片段，作为候选词供用户确认
final class WordLearner {
    static let shared = WordLearner()
    private let d = UserDefaults.standard

    var enabled: Bool {
        get { d.object(forKey: "wordLearnEnabled") as? Bool ?? true }
        set { d.set(newValue, forKey: "wordLearnEnabled") }
    }

    var candidates: [String] {
        get { d.stringArray(forKey: "wordCandidates") ?? [] }
        set { d.set(Array(newValue.prefix(40)), forKey: "wordCandidates") }
    }

    private let stopWords: Set<String> = [
        "我们", "你们", "他们", "这个", "那个", "就是", "然后", "可以", "什么", "怎么",
        "因为", "所以", "但是", "如果", "现在", "今天", "明天", "昨天", "一个", "没有",
        "知道", "觉得", "应该", "需要", "可能", "已经", "还是", "这样", "那样", "时候",
        "东西", "问题", "地方", "感觉", "比较", "特别", "真的", "其实", "或者", "不是",
        "不会", "不能", "一下", "一点", "一些", "这些", "那些", "自己", "大家", "里面",
        "上面", "下面", "前面", "后面", "事情", "工作", "时间", "手机", "电脑", "软件"
    ]

    func observe(_ text: String) {
        guard enabled else { return }
        let dictWords = Set(Settings.shared.customWords)

        // 只保留中文字符，避免标点把词切断
        let chars = text.filter { ch in
            ch.unicodeScalars.allSatisfy { $0.value >= 0x4E00 && $0.value <= 0x9FA5 }
        }.map { $0 }
        guard chars.count >= 2 else { return }

        var freq = d.dictionary(forKey: "wordFreq") as? [String: Int] ?? [:]
        for n in 2...4 {
            guard chars.count >= n else { continue }
            for i in 0...(chars.count - n) {
                let w = String(chars[i..<(i + n)])
                if stopWords.contains(w) || dictWords.contains(w) { continue }
                freq[w, default: 0] += 1
            }
        }

        // 至少出现 3 次才算候选，过滤掉偶发片段
        let top = freq.filter { $0.value >= 3 }
            .sorted { $0.value > $1.value }
            .prefix(20)

        var list = candidates
        for (w, _) in top where !list.contains(w) && !dictWords.contains(w) {
            list.append(w)
        }
        candidates = list
        d.set(freq, forKey: "wordFreq")
    }

    func accept(_ word: String) {
        var words = Settings.shared.customWords
        if !words.contains(word) { words.append(word) }
        Settings.shared.customWords = words
        remove(word)
    }

    func ignore(_ word: String) {
        remove(word)
    }

    private func remove(_ word: String) {
        var list = candidates
        list.removeAll { $0 == word }
        candidates = list
    }
}
