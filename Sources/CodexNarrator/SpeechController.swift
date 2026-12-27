@preconcurrency import AppKit
@preconcurrency import AVFoundation
import Foundation

@MainActor
final class SpeechController: NSObject {
    private struct Request {
        let text: String
        let voiceIdentifier: String
        let rate: Float
    }

    private let synthesizer = AVSpeechSynthesizer()
    // AppKit's default-voice route can use Siri even though the voice is
    // omitted from AVSpeechSynthesisVoice.speechVoices().
    private var systemSynthesizer: NSSpeechSynthesizer?
    private var currentUtterance: AVSpeechUtterance?
    private var pending: [Request] = []
    private(set) var isSpeaking = false
    var onSpeakingChanged: ((Bool) -> Void)?
    var onError: ((String?) -> Void)?

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func speak(_ text: String, voiceIdentifier: String, rate: Float) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        pending.append(Request(text: text, voiceIdentifier: voiceIdentifier, rate: rate))
        startNext()
    }

    func stop() {
        pending.removeAll()
        currentUtterance = nil
        let previousSystemSynthesizer = systemSynthesizer
        systemSynthesizer = nil
        previousSystemSynthesizer?.delegate = nil
        previousSystemSynthesizer?.stopSpeaking(at: .immediateBoundary)
        synthesizer.stopSpeaking(at: .immediate)
        updateSpeaking(false)
    }

    private func startNext() {
        guard currentUtterance == nil, systemSynthesizer == nil else { return }
        guard !pending.isEmpty else {
            updateSpeaking(false)
            return
        }
        let request = pending.removeFirst()
        onError?(nil)

        if request.voiceIdentifier == VoiceCatalog.systemVoiceIdentifier {
            // Recreate for each request to pick up changes in System Settings.
            guard let speaker = NSSpeechSynthesizer(voice: nil) else {
                onError?("The macOS system voice could not be opened.")
                startNext()
                return
            }
            systemSynthesizer = speaker
            speaker.delegate = self
            speaker.rate *= request.rate / AVSpeechUtteranceDefaultSpeechRate
            updateSpeaking(true)
            if !speaker.startSpeaking(request.text) {
                systemSynthesizer = nil
                onError?("The macOS system voice could not start speaking.")
                startNext()
            }
        } else {
            guard let voice = AVSpeechSynthesisVoice(identifier: request.voiceIdentifier) else {
                onError?("The selected voice is unavailable. Choose another voice.")
                startNext()
                return
            }
            let utterance = AVSpeechUtterance(string: request.text)
            utterance.voice = voice
            utterance.rate = request.rate
            utterance.preUtteranceDelay = 0.05
            utterance.postUtteranceDelay = 0.12
            currentUtterance = utterance
            updateSpeaking(true)
            synthesizer.speak(utterance)
        }
    }

    fileprivate func finished(_ utterance: AVSpeechUtterance) {
        guard currentUtterance === utterance else { return }
        currentUtterance = nil
        startNext()
    }

    fileprivate func finished(_ speaker: NSSpeechSynthesizer, success: Bool) {
        guard systemSynthesizer === speaker else { return }
        systemSynthesizer = nil
        if !success { onError?("macOS could not finish speaking with the system voice.") }
        startNext()
    }

    private func updateSpeaking(_ value: Bool) {
        guard isSpeaking != value else { return }
        isSpeaking = value
        onSpeakingChanged?(value)
    }
}

extension SpeechController: @preconcurrency AVSpeechSynthesizerDelegate {
    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        finished(utterance)
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        finished(utterance)
    }
}

extension SpeechController: NSSpeechSynthesizerDelegate {
    func speechSynthesizer(_ sender: NSSpeechSynthesizer, didFinishSpeaking finishedSpeaking: Bool) {
        finished(sender, success: finishedSpeaking)
    }
}
