import Foundation

struct HistoryItem: Codable, Identifiable {
    let id: UUID
    let date: Date
    let text: String
    var chars: Int { text.count }
}

/// 历史记录：保存每次识别出的文字，最多 500 条
final class HistoryStore {
    static let shared = HistoryStore()

    private(set) var items: [HistoryItem] = []
    private let fileURL: URL
    private let maxItems = 500

    private init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("VoiceInput", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        fileURL = dir.appendingPathComponent("history.json")
        load()
    }

    func add(_ text: String) {
        guard !text.isEmpty else { return }
        items.insert(HistoryItem(id: UUID(), date: Date(), text: text), at: 0)
        if items.count > maxItems {
            items = Array(items.prefix(maxItems))
        }
        save()
    }

    func delete(id: UUID) {
        items.removeAll { $0.id == id }
        save()
    }

    func clear() {
        items.removeAll()
        save()
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let list = try? JSONDecoder().decode([HistoryItem].self, from: data) else {
            return
        }
        items = list
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(items) else { return }
        try? data.write(to: fileURL)
    }
}
