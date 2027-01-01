import Foundation
import Testing
@testable import CodexNarrator

struct ChatNarrationTests {
    @Test @MainActor func titlesRefreshWithoutReplayingExistingMessages() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let id = "00000000-0000-0000-0000-000000000001"
        let log = directory.appendingPathComponent("rollout-2026-12-29-\(id).jsonl")
        let index = directory.appendingPathComponent("session_index.fixture")
        try titleRecord(id, "Build the app").write(to: index)
        try record("old", timestamp: "01", phase: "commentary").write(to: log)
        let reader = SessionLogReader(sessionsDirectory: directory, titleIndexURL: index)
        let baseline = reader.scan()
        #expect(baseline.events.isEmpty)
        #expect(baseline.chats.first?.id == id)
        #expect(baseline.chats.first?.title == "Build the app")

        try append(record("progress", timestamp: "02", phase: "commentary"), to: log)
        #expect(reader.scan().events.first?.chatTitle == "Build the app")

        try append(titleRecord(id, "Renamed app chat", updatedAt: "2026-12-29T12:00:00Z"), to: index)
        #expect(reader.scan().events.isEmpty)
        try append(record("final", timestamp: "03", phase: "final_answer"), to: log)
        let event = try #require(reader.scan().events.first)
        #expect(event.chatTitle == "Renamed app chat")
        #expect(event.phase == .finalAnswer)
    }

    @Test @MainActor func titleCacheHandlesMissingPartialAndOutOfOrderIndexEntries() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let index = directory.appendingPathComponent("index.jsonl")
        let cache = ChatTitleCache(indexURL: index)
        cache.refresh()
        #expect(cache.title(for: "chat-12345678") == "Untitled chat 12345678")

        var data = try titleRecord("one", "Current title", updatedAt: "2026-12-29T12:00:00Z")
        data.append(try titleRecord("one", "Stale title", updatedAt: "2026-12-28T12:00:00Z"))
        data.append(try titleRecord("two", "Other chat"))
        data.append(Data(#"{"id":"unfinished""#.utf8))
        try data.write(to: index)
        cache.refresh()
        #expect(cache.title(for: "one") == "Current title")
        #expect(cache.title(for: "two") == "Other chat")
        try FileManager.default.removeItem(at: index)
        cache.refresh()
        #expect(cache.title(for: "one") == "Current title")
    }

    @Test func automaticFocusFollowsNewestChatAndPinSurvivesOtherUpdates() {
        var focus = NarrationFocus()
        focus.baseline(chats: [NarrationChat(id: "a", title: "A", updatedAt: .now)])
        #expect(focus.activeChatID == "a")
        let a = event("a", timestamp: "01", phase: .commentary)
        let b = event("b", timestamp: "02", phase: .commentary)
        #expect(focus.updates(from: [a, b]) == [b])
        #expect(focus.activeChatID == "b")
        focus.select("a")
        let final = event("a", timestamp: "03", phase: .finalAnswer)
        let other = event("b", timestamp: "04", phase: .finalAnswer)
        #expect(focus.updates(from: [final, other]) == [final])
        #expect(focus.activeChatID == "a")
        focus.select("")
        #expect(focus.activeChatID == "b")
        #expect(focus.updates(from: [a]).isEmpty)
        #expect(focus.updates(from: []).isEmpty)
        #expect(focus.activeChatID == "b")
    }

    @Test func simultaneousChatsHaveSeparateIdentitiesAndReplayTitles() {
        let a = event("a", timestamp: "01", phase: .commentary)
        let b = event("b", timestamp: "01", phase: .finalAnswer)
        #expect(a.id == b.id)
        #expect(a.identity != b.identity)
        let replay = RecentNarrationMessage(id: b.identity, phase: b.phase, text: b.text, chatID: b.chatID, chatTitle: b.chatTitle)
        #expect(replay.title.hasPrefix("Title b — Final: "))
    }

    @Test(arguments: [NarrationStyle.simplified, .summary])
    @MainActor func titlesAreSpokenOnCacheHitsWithoutSendingOrInvalidatingThem(style: NarrationStyle) async throws {
        let pipeline = NarrationPipeline()
        var rewritten: [String] = []
        var spoken: [String] = []
        pipeline.rewrite = { text, _ in rewritten.append(text); return "Plain words." }
        pipeline.speak = { spoken.append($0) }
        for title in ["First chat", "Second chat", "Renamed chat"] {
            pipeline.enqueue(.init(text: "Same message", style: style, cacheScope: "model", fallback: true, chatTitle: title))
        }
        pipeline.enqueue(.init(text: "Original words.", style: .original, cacheScope: "model", fallback: true, chatTitle: "**Original chat**"))
        try await waitUntil { spoken.count == 4 }
        #expect(rewritten == ["Same message"])
        #expect(spoken == [
            "Chat: First chat. Plain words.", "Chat: Second chat. Plain words.",
            "Chat: Renamed chat. Plain words.", "Chat: Original chat. Original words."
        ])
    }

    @Test(arguments: [NarrationStyle.simplified, .summary])
    @MainActor func fallbackRetainsTitleAndChangingChatsDiscardsLateRewrite(style: NarrationStyle) async throws {
        let pipeline = NarrationPipeline()
        var spoken: [String] = []
        pipeline.speak = { spoken.append($0) }
        pipeline.rewrite = { _, _ in throw ChatGPTError.usageLimit }
        pipeline.enqueue(.init(text: "Fallback words.", style: style, cacheScope: "m", fallback: true, chatTitle: "Fallback chat"))
        try await waitUntil { spoken.count == 1 }
        #expect(spoken == ["Chat: Fallback chat. Fallback words."])

        var release: CheckedContinuation<String, Never>?
        pipeline.rewrite = { _, _ in await withCheckedContinuation { release = $0 } }
        pipeline.enqueue(.init(text: "Old message", style: style, cacheScope: "m", fallback: true, chatTitle: "Old chat"))
        try await waitUntil { release != nil }
        pipeline.cancel()
        pipeline.enqueue(.init(text: "New message", style: .original, cacheScope: "m", fallback: true, chatTitle: "New chat"))
        release?.resume(returning: "Late rewrite")
        try await waitUntil { spoken.count == 2 }
        #expect(spoken.last == "Chat: New chat. New message")
    }

    private func event(_ chat: String, timestamp: String, phase: NarrationPhase) -> NarrationEvent {
        NarrationEvent(id: "same-message-id", timestamp: timestamp, phase: phase, text: "Message body",
                       sourceFile: URL(fileURLWithPath: "/tmp/\(chat).jsonl"), chatTitle: "Title \(chat)")
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ChatNarrationTests-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func titleRecord(_ id: String, _ title: String, updatedAt: String = "2026-12-29T10:00:00Z") throws -> Data {
        try JSONSerialization.data(withJSONObject: ["id": id, "thread_name": title, "updated_at": updatedAt]) + Data([0x0A])
    }

    private func record(_ id: String, timestamp: String, phase: String) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "timestamp": timestamp, "type": "response_item",
            "payload": ["id": id, "type": "message", "role": "assistant", "phase": phase,
                        "content": [["type": "output_text", "text": "Synthetic message"]]]
        ]) + Data([0x0A])
    }

    private func append(_ data: Data, to url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: data)
    }

    @MainActor private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(2)) }
        #expect(condition())
    }
}
