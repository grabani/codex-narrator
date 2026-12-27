import AVFoundation
import Foundation

@main struct SpeechSmoke {
    @MainActor static func main() async throws {
        let controller = SpeechController()
        var errors: [String] = []
        var transitions: [Bool] = []
        controller.onSpeakingChanged = { transitions.append($0); print("speaking=\($0)") }
        controller.onError = { if let error = $0 { errors.append(error); print("error=\(error)") } }
        let siri = VoiceCatalog.systemVoiceIdentifier
        let daniel = "com.apple.voice.compact.en-GB.Daniel"
        controller.speak("System voice test.", voiceIdentifier: siri, rate: 0.5)
        controller.speak("Individual voice test.", voiceIdentifier: daniel, rate: 0.5)
        controller.speak("System voice queue complete.", voiceIdentifier: siri, rate: 0.5)
        try await waitForIdle(controller)
        precondition(errors.isEmpty && transitions == [true, false], "Mixed queue failed")
        print("PASS: mixed voice queue completed")
        controller.speak(String(repeating: "Stop test. ", count: 30), voiceIdentifier: siri, rate: 0.5)
        controller.speak("Queued item.", voiceIdentifier: siri, rate: 0.5)
        try await Task.sleep(for: .milliseconds(300))
        controller.stop()
        precondition(!controller.isSpeaking)
        controller.speak("Restart after stop successful.", voiceIdentifier: siri, rate: 0.5)
        try await waitForIdle(controller)
        precondition(errors.isEmpty, "Stop or restart failed")
        let transitionCount = transitions.count
        try await Task.sleep(for: .milliseconds(300))
        precondition(!controller.isSpeaking && transitions.count == transitionCount)
        print("PASS: stop cleared queue and restart completed")
    }

    @MainActor static func waitForIdle(_ controller: SpeechController) async throws {
        let deadline = Date().addingTimeInterval(20)
        while controller.isSpeaking && Date() < deadline {
            try await Task.sleep(for: .milliseconds(100))
        }
        precondition(!controller.isSpeaking, "Speech did not complete")
    }
}
