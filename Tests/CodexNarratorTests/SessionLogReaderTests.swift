import Foundation
import Testing
@testable import CodexNarrator

struct SessionLogReaderTests {
    @Test func parsesCommentaryMessage() throws {
        let data = try #require(sampleRecord(phase: "commentary", role: "assistant"))
        let event = SessionLogReader.parseEvent(data, sourceFile: URL(fileURLWithPath: "/tmp/task.jsonl"))
        #expect(event?.id == "msg_123")
        #expect(event?.phase == .commentary)
        #expect(event?.text == "I’m checking the implementation now.")
    }

    @Test func parsesFinalAnswer() throws {
        let data = try #require(sampleRecord(phase: "final_answer", role: "assistant"))
        let event = SessionLogReader.parseEvent(data, sourceFile: URL(fileURLWithPath: "/tmp/task.jsonl"))
        #expect(event?.phase == .finalAnswer)
    }

    @Test func rejectsUserMessages() throws {
        let data = try #require(sampleRecord(phase: nil, role: "user"))
        #expect(SessionLogReader.parseEvent(data, sourceFile: URL(fileURLWithPath: "/tmp/task.jsonl")) == nil)
    }

    @Test func rejectsToolItems() throws {
        let json = #"{"timestamp":"2026-09-06T10:00:00Z","type":"response_item","payload":{"type":"custom_tool_call","id":"tool_1"}}"#
        let data = try #require(json.data(using: .utf8))
        #expect(SessionLogReader.parseEvent(data, sourceFile: URL(fileURLWithPath: "/tmp/task.jsonl")) == nil)
    }

    @Test func cleansMarkdownForSpeech() {
        let source = """
        ## Complete

        - Open [the app](</tmp/Codex Narrator.app>).
        - Run `swift test` and **verify** it.
        """
        #expect(SpeechTextCleaner.clean(source) == "Complete Open the app. Run swift test and verify it.")
    }

    @Test @MainActor func baselinesExistingLogThenReadsAnAppend() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CodexNarratorTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let log = directory.appendingPathComponent("rollout-test.jsonl")
        let existing = try #require(sampleRecord(phase: "commentary", role: "assistant"))
        try (existing + Data([0x0A])).write(to: log)

        let reader = SessionLogReader(sessionsDirectory: directory)
        #expect(reader.scan().events.isEmpty)

        let appended = try #require(sampleRecord(
            phase: "final_answer",
            role: "assistant",
            id: "msg_456",
            text: "The task is complete."
        ))
        let handle = try FileHandle(forWritingTo: log)
        try handle.seekToEnd()
        try handle.write(contentsOf: appended + Data([0x0A]))
        try handle.close()

        let result = reader.scan()
        #expect(result.events.count == 1)
        #expect(result.events.first?.id == "msg_456")
        #expect(result.events.first?.text == "The task is complete.")
    }

    private func sampleRecord(
        phase: String?,
        role: String,
        id: String = "msg_123",
        text: String = "I’m checking the implementation now."
    ) -> Data? {
        var payload: [String: Any] = [
            "type": "message", "role": role, "id": id,
            "content": [["type": "output_text", "text": text]]
        ]
        payload["phase"] = phase
        let record: [String: Any] = [
            "timestamp": "2026-09-06T10:00:00Z", "type": "response_item", "payload": payload
        ]
        return try? JSONSerialization.data(withJSONObject: record)
    }
}
