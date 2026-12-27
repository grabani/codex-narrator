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
        didSet { UserDefaults.standard.set(speakCommentary, forKey: Keys.speakCommentary) }
    }

    @Published var speakFinalAnswers: Bool {
        didSet { UserDefaults.standard.set(speakFinalAnswers, forKey: Keys.speakFinalAnswers) }
    }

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

    private enum Keys {
        static let monitoring = "monitoringEnabled"
        static let speakCommentary = "speakCommentary"
        static let speakFinalAnswers = "speakFinalAnswers"
        static let voiceIdentifier = "voiceIdentifier"
        static let speechRate = "speechRate"
    }

    init() {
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

        speechController.onSpeakingChanged = { [weak self] speaking in
            self?.isSpeaking = speaking
        }
        speechController.onError = { [weak self] error in
            self?.lastSpeechError = error
        }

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

    var menuBarSymbol: String {
        if !isMonitoring { return "speaker.slash.fill" }
        if lastError != nil || lastSpeechError != nil { return "exclamationmark.triangle.fill" }
        if isSpeaking { return "waveform.circle.fill" }
        return "speaker.wave.2.circle.fill"
    }

    var statusText: String {
        if !isMonitoring { return "Narration paused" }
        if let lastError { return lastError }
        if let lastSpeechError { return lastSpeechError }
        if isSpeaking { return "Speaking" }
        if watchedSessionCount == 0 { return "Waiting for Codex sessions" }
        return "Listening to \(watchedSessionCount) Codex task log\(watchedSessionCount == 1 ? "" : "s")"
    }

    var statusColor: Color {
        if lastError != nil || lastSpeechError != nil { return .orange }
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
        speechController.stop()
    }

    func rebaseline() {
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
        Last spoken: \(lastSpoken ?? "none")
        Speak commentary: \(speakCommentary)
        Speak final answers: \(speakFinalAnswers)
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

        guard shouldNarrate else { return }

        for event in result.events where spokenEventIDs.insert(event.id).inserted {
            guard isEnabled(event.phase) else { continue }
            let speechText = SpeechTextCleaner.clean(event.text)
            guard !speechText.isEmpty else { continue }

            lastSpoken = speechText
            speechController.speak(
                speechText,
                voiceIdentifier: selectedVoiceIdentifier,
                rate: Float(speechRate)
            )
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
