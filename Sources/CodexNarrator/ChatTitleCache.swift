import Foundation

struct NarrationChat: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let updatedAt: Date

    static func id(for sourceFile: URL) -> String {
        let name = sourceFile.deletingPathExtension().lastPathComponent
        let suffix = String(name.suffix(36))
        return UUID(uuidString: suffix) == nil ? name : suffix
    }

    static func fallbackTitle(for id: String) -> String {
        "Untitled chat \(id.suffix(8))"
    }
}

/// Codex's title index stays local. Refresh only when it changes, and never
/// include titles in AI rewrite requests or their cache keys.
@MainActor
final class ChatTitleCache {
    private struct Entry: Decodable {
        let id: String
        let thread_name: String
        let updated_at: String
    }

    let indexURL: URL
    private var modificationDate: Date?
    private var size: Int?
    private var titles: [String: String] = [:]

    init(indexURL: URL) {
        self.indexURL = indexURL
    }

    func refresh() {
        // URL resource values can remain cached on the stored URL after the
        // file changes. Read fresh attributes so renames are detected promptly.
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: indexURL.path) else { return }
        let currentDate = attributes[.modificationDate] as? Date
        let currentSize = attributes[.size] as? Int
        guard modificationDate != currentDate || size != currentSize,
              let data = try? Data(contentsOf: indexURL) else { return }

        let decoder = JSONDecoder()
        var entries: [String: Entry] = [:]
        // Ignore an incomplete last line while Codex is writing the index.
        for line in data.split(separator: 0x0A) {
            guard let entry = try? decoder.decode(Entry.self, from: Data(line)),
                  !entry.thread_name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  entry.updated_at >= (entries[entry.id]?.updated_at ?? "") else { continue }
            entries[entry.id] = entry
        }
        for entry in entries.values { titles[entry.id] = entry.thread_name }
        modificationDate = currentDate
        size = currentSize
    }

    func title(for id: String) -> String {
        titles[id] ?? NarrationChat.fallbackTitle(for: id)
    }
}
