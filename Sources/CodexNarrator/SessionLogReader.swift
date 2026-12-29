import Foundation

enum NarrationPhase: String, Sendable {
    case commentary
    case finalAnswer = "final_answer"
}

struct NarrationEvent: Sendable, Equatable {
    let id: String
    let timestamp: String
    let phase: NarrationPhase
    let text: String
    let sourceFile: URL
    let chatTitle: String

    var chatID: String { NarrationChat.id(for: sourceFile) }
    var identity: String { "\(chatID):\(id)" }
}

struct SessionScanResult: Sendable {
    let events: [NarrationEvent]
    let watchedFileCount: Int
    let changedFileCount: Int
    let errorMessage: String?
    var chats: [NarrationChat] = []
}

@MainActor
final class SessionLogReader {
    let sessionsDirectory: URL

    private let fileManager: FileManager
    private var offsets: [URL: UInt64] = [:]
    private var partialLines: [URL: Data] = [:]
    private var hasBaselined = false
    private let titleCache: ChatTitleCache

    init(fileManager: FileManager = .default, sessionsDirectory: URL? = nil, titleIndexURL: URL? = nil) {
        self.fileManager = fileManager
        self.sessionsDirectory = sessionsDirectory
            ?? fileManager.homeDirectoryForCurrentUser
                .appendingPathComponent(".codex", isDirectory: true)
                .appendingPathComponent("sessions", isDirectory: true)
        titleCache = ChatTitleCache(indexURL: titleIndexURL
            ?? self.sessionsDirectory.deletingLastPathComponent().appendingPathComponent("session_index.jsonl"))
    }

    func rebaseline() -> SessionScanResult {
        offsets.removeAll()
        partialLines.removeAll()
        hasBaselined = false
        return scan()
    }

    func scan() -> SessionScanResult {
        guard fileManager.fileExists(atPath: sessionsDirectory.path) else {
            return SessionScanResult(
                events: [], watchedFileCount: 0, changedFileCount: 0,
                errorMessage: "Codex session folder was not found."
            )
        }

        let files: [URL]
        do {
            files = try sessionFiles()
        } catch {
            return SessionScanResult(
                events: [], watchedFileCount: 0, changedFileCount: 0,
                errorMessage: "Could not scan Codex sessions: \(error.localizedDescription)"
            )
        }

        titleCache.refresh()
        let chats = files.map { file in
            let id = NarrationChat.id(for: file)
            return NarrationChat(
                id: id, title: titleCache.title(for: id),
                updatedAt: (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            )
        }.sorted {
            if $0.updatedAt == $1.updatedAt { return $0.id < $1.id }
            return $0.updatedAt > $1.updatedAt
        }

        guard hasBaselined else {
            for file in files { offsets[file] = fileSize(file) }
            hasBaselined = true
            return SessionScanResult(
                events: [], watchedFileCount: files.count, changedFileCount: 0,
                errorMessage: nil, chats: chats
            )
        }

        var events: [NarrationEvent] = []
        var changedFiles = 0
        var scanErrors: [String] = []
        let currentFiles = Set(files)

        offsets = offsets.filter { currentFiles.contains($0.key) }
        partialLines = partialLines.filter { currentFiles.contains($0.key) }

        for file in files {
            let size = fileSize(file)
            let previousOffset = offsets[file] ?? 0
            let startOffset = size >= previousOffset ? previousOffset : 0
            guard size > startOffset else { continue }

            changedFiles += 1
            do {
                events.append(contentsOf: try readEvents(from: file, startingAt: startOffset))
                offsets[file] = size
            } catch {
                scanErrors.append("\(file.lastPathComponent): \(error.localizedDescription)")
            }
        }

        events.sort {
            if $0.timestamp == $1.timestamp { return $0.identity < $1.identity }
            return $0.timestamp < $1.timestamp
        }

        return SessionScanResult(
            events: events,
            watchedFileCount: files.count,
            changedFileCount: changedFiles,
            errorMessage: scanErrors.isEmpty ? nil : scanErrors.joined(separator: "; "),
            chats: chats
        )
    }

    private func sessionFiles() throws -> [URL] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey]
        guard let enumerator = fileManager.enumerator(
            at: sessionsDirectory,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return [] }

        var files: [URL] = []
        for case let url as URL in enumerator where url.pathExtension == "jsonl" {
            let values = try? url.resourceValues(forKeys: Set(keys))
            if values?.isRegularFile == true { files.append(url) }
        }
        return files
    }

    private func fileSize(_ url: URL) -> UInt64 {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey])
        return UInt64(values?.fileSize ?? 0)
    }

    private func readEvents(from file: URL, startingAt offset: UInt64) throws -> [NarrationEvent] {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        try handle.seek(toOffset: offset)

        var buffer = partialLines[file] ?? Data()
        if let data = try handle.readToEnd() { buffer.append(data) }

        var events: [NarrationEvent] = []
        while let newlineIndex = buffer.firstIndex(of: 0x0A) {
            let line = buffer[..<newlineIndex]
            buffer.removeSubrange(...newlineIndex)
            guard !line.isEmpty else { continue }
            if let event = Self.parseEvent(Data(line), sourceFile: file, chatTitle: titleCache.title(for: NarrationChat.id(for: file))) {
                events.append(event)
            }
        }
        partialLines[file] = buffer
        return events
    }

    nonisolated static func parseEvent(_ data: Data, sourceFile: URL, chatTitle: String? = nil) -> NarrationEvent? {
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let record = object as? [String: Any],
              record["type"] as? String == "response_item",
              let payload = record["payload"] as? [String: Any],
              payload["type"] as? String == "message",
              payload["role"] as? String == "assistant",
              let phaseValue = payload["phase"] as? String,
              let phase = NarrationPhase(rawValue: phaseValue),
              let content = payload["content"] as? [[String: Any]] else { return nil }

        let text = content
            .filter { $0["type"] as? String == "output_text" }
            .compactMap { $0["text"] as? String }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

        let id = payload["id"] as? String
            ?? "\(sourceFile.lastPathComponent):\(record["timestamp"] as? String ?? text)"

        return NarrationEvent(
            id: id,
            timestamp: record["timestamp"] as? String ?? "",
            phase: phase,
            text: text,
            sourceFile: sourceFile,
            chatTitle: chatTitle ?? NarrationChat.fallbackTitle(for: NarrationChat.id(for: sourceFile))
        )
    }
}
