import AppKit
import AVFoundation
import Combine
import SwiftUI

@MainActor
final class NarratorModel: ObservableObject {
    @Published var isMonitoring: Bool {
        didSet {
            UserDefaults.standard.set(isMonitoring, forKey: Keys.monitoring)
            if isMonitoring {
                rebaseline()
                startMonitoring()
            } else {
                stopMonitoring()
            }
        }
    }

    @Published var speakCommentary: Bool {
        didSet { UserDefaults.standard.set(speakCommentary, forKey: Keys.speakCommentary); stopSpeaking() }
    }

    @Published var speakFinalAnswers: Bool {
        didSet { UserDefaults.standard.set(speakFinalAnswers, forKey: Keys.speakFinalAnswers); stopSpeaking() }
    }

    @Published var commentaryStyle: NarrationStyle {
        didSet { UserDefaults.standard.set(commentaryStyle.rawValue, forKey: "commentaryStyle"); stopSpeaking() }
    }
    @Published var finalAnswerStyle: NarrationStyle {
        didSet { UserDefaults.standard.set(finalAnswerStyle.rawValue, forKey: "finalAnswerStyle"); stopSpeaking() }
    }
    @Published var fallbackToOriginal: Bool {
        didSet { UserDefaults.standard.set(fallbackToOriginal, forKey: "fallbackToOriginal") }
    }
    @Published private(set) var isSimplifying = false
    @Published private(set) var simplificationError: String?
    @Published private(set) var recentMessages: [RecentNarrationMessage] = []
    /// Empty means follow the latest active chat automatically.
    @Published var selectedChatID: String {
        didSet {
            UserDefaults.standard.set(selectedChatID, forKey: Keys.selectedChat)
            focus.select(selectedChatID)
            stopSpeaking()
            updateFollowedChat()
        }
    }
    @Published private(set) var availableChats: [NarrationChat] = []
    @Published private(set) var followedChatTitle: String?
    let chatGPT = ChatGPTConnection()
    private let pipeline = NarrationPipeline()
    private var connectionChanges: AnyCancellable?

    @Published var selectedVoiceIdentifier: String {
        didSet { UserDefaults.standard.set(selectedVoiceIdentifier, forKey: Keys.voiceIdentifier) }
    }

    @Published var speechRate: Double {
        didSet { UserDefaults.standard.set(speechRate, forKey: Keys.speechRate) }
    }

    @Published private(set) var isSpeaking = false
    @Published private(set) var lastSpoken: String?
    @Published private(set) var lastError: String?
    @Published private(set) var lastSpeechError: String?
    @Published private(set) var watchedSessionCount = 0

    let availableVoices: [VoiceOption]

    private let sessionReader = SessionLogReader()
    private let speechController = SpeechController()
    private var monitoringTask: Task<Void, Never>?
    private var spokenEventIDs = Set<String>()
    private var lastChangedFileCount = 0
    private var lastScanDate: Date?
    private var focus = NarrationFocus()

    private enum Keys {
        static let monitoring = "monitoringEnabled"
        static let speakCommentary = "speakCommentary"
        static let speakFinalAnswers = "speakFinalAnswers"
        static let voiceIdentifier = "voiceIdentifier"
        static let speechRate = "speechRate"
        static let selectedChat = "selectedNarrationChatID"
    }

    init() {
        selectedChatID = UserDefaults.standard.string(forKey: Keys.selectedChat) ?? ""
        commentaryStyle = NarrationStyle(rawValue: UserDefaults.standard.string(forKey: "commentaryStyle") ?? "") ?? .original
        finalAnswerStyle = NarrationStyle(rawValue: UserDefaults.standard.string(forKey: "finalAnswerStyle") ?? "") ?? .original
        fallbackToOriginal = UserDefaults.standard.object(forKey: "fallbackToOriginal") == nil
            ? true : UserDefaults.standard.bool(forKey: "fallbackToOriginal")
        let voices = VoiceCatalog.availableVoices()
        availableVoices = voices

        let savedVoice = UserDefaults.standard.string(forKey: Keys.voiceIdentifier)
        selectedVoiceIdentifier = savedVoice.flatMap { id in
            voices.contains(where: { $0.id == id }) ? id : nil
        } ?? VoiceCatalog.defaultIdentifier(from: voices)

        let savedRate = UserDefaults.standard.object(forKey: Keys.speechRate) as? Double
        speechRate = savedRate ?? Double(AVSpeechUtteranceDefaultSpeechRate)

        speakCommentary = UserDefaults.standard.object(forKey: Keys.speakCommentary) == nil
            ? true
            : UserDefaults.standard.bool(forKey: Keys.speakCommentary)
        speakFinalAnswers = UserDefaults.standard.object(forKey: Keys.speakFinalAnswers) == nil
            ? true
            : UserDefaults.standard.bool(forKey: Keys.speakFinalAnswers)
        isMonitoring = UserDefaults.standard.object(forKey: Keys.monitoring) == nil
            ? true
            : UserDefaults.standard.bool(forKey: Keys.monitoring)
        focus.select(selectedChatID)

        speechController.onSpeakingChanged = { [weak self] speaking in
            self?.isSpeaking = speaking
        }
        speechController.onError = { [weak self] error in
            self?.lastSpeechError = error
        }

        chatGPT.onConfigurationChange = { [weak self] in self?.connectionDidChange() }
        pipeline.rewrite = { [weak self] text in
            guard let self else { throw CancellationError() }
            return try await self.chatGPT.simplify(text)
        }
        pipeline.speak = { [weak self] text in
            guard let self else { return }
            self.lastSpoken = text
            self.speechController.speak(text, voiceIdentifier: self.selectedVoiceIdentifier, rate: Float(self.speechRate))
        }
        pipeline.onError = { [weak self] message in self?.simplificationError = message }
        pipeline.onBusyChanged = { [weak self] busy in self?.isSimplifying = busy }
        connectionChanges = chatGPT.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        chatGPT.restoreModels()

        if isMonitoring {
            rebaseline()
            startMonitoring()
        }
    }

    deinit {
        monitoringTask?.cancel()
    }

    var rateLabel: String {
        String(format: "%.1fx", speechRate / Double(AVSpeechUtteranceDefaultSpeechRate))
    }

    var chatChoices: [NarrationChat] {
        var chats = Array(availableChats.prefix(50))
        if !selectedChatID.isEmpty, !chats.contains(where: { $0.id == selectedChatID }) {
            chats.append(availableChats.first(where: { $0.id == selectedChatID })
                ?? NarrationChat(id: selectedChatID, title: NarrationChat.fallbackTitle(for: selectedChatID), updatedAt: .distantPast))
        }
        return chats
    }

    private func updateFollowedChat() {
        followedChatTitle = focus.activeChatID.map { id in
            availableChats.first(where: { $0.id == id })?.title ?? NarrationChat.fallbackTitle(for: id)
        }
    }

    var menuBarSymbol: String {
        if !isMonitoring { return "speaker.slash.fill" }
        if lastError != nil || lastSpeechError != nil || simplificationError != nil || chatGPT.errorMessage != nil { return "exclamationmark.triangle.fill" }
        if isSpeaking { return "waveform.circle.fill" }
        return "speaker.wave.2.circle.fill"
    }

    var statusText: String {
        if !isMonitoring { return "Narration paused" }
        if let lastError { return lastError }
        if let lastSpeechError { return lastSpeechError }
        if isSimplifying { return "Simplifying with ChatGPT" }
        if isSpeaking { return "Speaking" }
        if watchedSessionCount == 0 { return "Waiting for Codex sessions" }
        return "Listening to \(watchedSessionCount) Codex task log\(watchedSessionCount == 1 ? "" : "s")"
    }

    var statusColor: Color {
        if lastError != nil || lastSpeechError != nil || simplificationError != nil || chatGPT.errorMessage != nil { return .orange }
        if !isMonitoring { return .secondary }
        return .green
    }

    func speakTest() {
        speechController.speak(
            "Codex Narrator is ready.",
            voiceIdentifier: selectedVoiceIdentifier,
            rate: Float(speechRate)
        )
    }

    func stopSpeaking() {
        pipeline.cancel()
        speechController.stop()
    }

    func connectionDidChange() {
        pipeline.cancel(clearCache: true)
        speechController.stop()
        simplificationError = nil
    }

    func replay(_ message: RecentNarrationMessage, style: NarrationStyle) {
        let title = availableChats.first(where: { $0.id == message.chatID })?.title ?? message.chatTitle
        enqueue(message.text, chatTitle: title, style: style)
    }

    func clearNarrationNotice() { simplificationError = nil }

    private func enqueue(_ text: String, chatTitle: String, style: NarrationStyle) {
        pipeline.enqueue(.init(
            text: text, style: style,
            cacheScope: "\(chatGPT.activeID ?? "disconnected"):\(chatGPT.selectedModelID):\(chatGPT.reasoningEffort.rawValue)",
            fallback: fallbackToOriginal,
            chatTitle: chatTitle
        ))
    }

    func rebaseline() {
        stopSpeaking()
        spokenEventIDs.removeAll()
        apply(sessionReader.rebaseline(), shouldNarrate: false)
    }

    func copyDiagnosticSnapshot() {
        let formatter = ISO8601DateFormatter()
        let report = """
        Codex Narrator session-log diagnostic
        Monitoring: \(isMonitoring)
        Session directory: \(sessionReader.sessionsDirectory.path)
        Watched logs: \(watchedSessionCount)
        Changed logs in last scan: \(lastChangedFileCount)
        Last scan: \(lastScanDate.map(formatter.string(from:)) ?? "never")
        Last error: \(lastError ?? "none")
        Speech error: \(lastSpeechError ?? "none")
        Voice: \(selectedVoiceIdentifier)
        Speak commentary: \(speakCommentary)
        Speak final answers: \(speakFinalAnswers)
        Chat selection: \(selectedChatID.isEmpty ? "latest active chat" : "pinned chat")
        """

        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(report, forType: .string)
    }

    private func startMonitoring() {
        guard monitoringTask == nil else { return }
        monitoringTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                self?.scan()
                try? await Task.sleep(for: .milliseconds(650))
            }
        }
    }

    private func stopMonitoring() {
        stopSpeaking()
        monitoringTask?.cancel()
        monitoringTask = nil
    }

    private func scan() {
        apply(sessionReader.scan(), shouldNarrate: true)
    }

    private func apply(_ result: SessionScanResult, shouldNarrate: Bool) {
        watchedSessionCount = result.watchedFileCount
        lastChangedFileCount = result.changedFileCount
        lastError = result.errorMessage
        lastScanDate = Date()
        availableChats = result.chats
        focus.baseline(chats: result.chats)

        guard shouldNarrate else { updateFollowedChat(); return }

        let newEvents = result.events.filter { spokenEventIDs.insert($0.identity).inserted }
        let previousChatID = focus.activeChatID
        let focusedEvents = focus.updates(from: newEvents)
        if previousChatID != focus.activeChatID { stopSpeaking() }
        updateFollowedChat()

        for event in newEvents {
            let recent = RecentNarrationMessage(
                id: event.identity, phase: event.phase, text: event.text,
                chatID: event.chatID, chatTitle: event.chatTitle
            )
            recentMessages.insert(recent, at: 0)
            if recentMessages.count > 20 { recentMessages.removeLast() }
        }

        for event in focusedEvents {
            guard isEnabled(event.phase) else { continue }
            enqueue(event.text, chatTitle: event.chatTitle, style: event.phase == .commentary ? commentaryStyle : finalAnswerStyle)
        }

        if spokenEventIDs.count > 4_000 {
            spokenEventIDs = Set(spokenEventIDs.prefix(2_500))
        }
    }

    private func isEnabled(_ phase: NarrationPhase) -> Bool {
        switch phase {
        case .commentary: speakCommentary
        case .finalAnswer: speakFinalAnswers
        }
    }
}
