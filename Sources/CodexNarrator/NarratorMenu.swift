import AppKit
import SwiftUI

struct NarratorMenu: View {
    @ObservedObject var narrator: NarratorModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: narrator.menuBarSymbol)
                    .font(.title2)
                    .foregroundStyle(narrator.statusColor)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Codex Narrator")
                        .font(.headline)
                    Text(narrator.statusText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()
            }

            Toggle("Narrate new Codex updates", isOn: $narrator.isMonitoring)

            VStack(alignment: .leading, spacing: 7) {
                Toggle("Progress commentary", isOn: $narrator.speakCommentary)
                Toggle("Final answers", isOn: $narrator.speakFinalAnswers)
            }
            .padding(.leading, 20)

            Text("Monitors local Codex task logs. Accessibility permission is not required.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Text("Voice")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Picker("Voice", selection: $narrator.selectedVoiceIdentifier) {
                    ForEach(narrator.availableVoices) { voice in
                        Text(voice.displayName).tag(voice.id)
                    }
                }
                .labelsHidden()

                if narrator.selectedVoiceIdentifier == VoiceCatalog.systemVoiceIdentifier {
                    Text("Uses the voice in System Settings → Accessibility → Read & Speak, including Siri. Speed is approximate across voices.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack {
                    Text("Speed")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Slider(value: $narrator.speechRate, in: 0.35...0.62)
                    Text(narrator.rateLabel)
                        .font(.caption.monospacedDigit())
                        .frame(width: 36, alignment: .trailing)
                }
            }

            HStack {
                Button("Test Voice") {
                    narrator.speakTest()
                }
                Button("Stop") {
                    narrator.stopSpeaking()
                }
                .disabled(!narrator.isSpeaking)
                Spacer()
            }

            if let lastSpoken = narrator.lastSpoken, !lastSpoken.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Last spoken")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(lastSpoken)
                        .font(.caption)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            }

            Divider()

            HStack {
                Menu("Diagnostics") {
                    Button("Copy monitoring status") {
                        narrator.copyDiagnosticSnapshot()
                    }
                    Button("Re-baseline task logs") {
                        narrator.rebaseline()
                    }
                }

                Spacer()

                Button("Quit") {
                    NSApplication.shared.terminate(nil)
                }
            }
        }
        .padding(16)
        .frame(width: 340)
    }
}
