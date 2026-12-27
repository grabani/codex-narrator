import AVFoundation
import Foundation

struct VoiceOption: Identifiable, Hashable {
    let id: String
    let name: String
    let language: String

    var displayName: String {
        if id == VoiceCatalog.systemVoiceIdentifier {
            return "macOS system voice (includes Siri)"
        }
        return "\(name) (\(language))"
    }
}

enum VoiceCatalog {
    static let systemVoiceIdentifier = "codex-narrator.system-voice"

    static func availableVoices() -> [VoiceOption] {
        let installedVoices = AVSpeechSynthesisVoice.speechVoices()
            .map { VoiceOption(id: $0.identifier, name: $0.name, language: $0.language) }
            .sorted {
                if $0.language == $1.language {
                    return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
                }
                return $0.language.localizedCaseInsensitiveCompare($1.language) == .orderedAscending
            }
        return [VoiceOption(id: systemVoiceIdentifier, name: "macOS system voice", language: "")]
            + installedVoices
    }

    static func defaultIdentifier(from voices: [VoiceOption]) -> String {
        if voices.contains(where: { $0.id == systemVoiceIdentifier }) {
            return systemVoiceIdentifier
        }
        let preferredLanguage = Locale.current.language.languageCode?.identifier ?? "en"
        return voices.first(where: { $0.language.hasPrefix(preferredLanguage) })?.id
            ?? voices.first?.id
            ?? ""
    }
}
