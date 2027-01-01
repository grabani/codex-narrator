import AppKit
import SwiftUI

struct NarratorMenu: View {
    @ObservedObject var narrator: NarratorModel

    var body: some View {
        ScrollView(.vertical) {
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
                    Picker("Chat to narrate", selection: $narrator.selectedChatID) {
                        Text("Latest active chat (automatic)").tag("")
                        ForEach(narrator.chatChoices) { chat in
                            Text(chat.title).tag(chat.id)
                        }
                    }
                    if let title = narrator.followedChatTitle {
                        Text("\(narrator.selectedChatID.isEmpty ? "Following" : "Pinned to"): \(title)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text("Every readout starts with its chat title. Select a chat to keep following its progress and final answers.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                VStack(alignment: .leading, spacing: 7) {
                    Toggle("Progress commentary", isOn: $narrator.speakCommentary)
                    Picker("Progress narration", selection: $narrator.commentaryStyle) {
                        ForEach(NarrationStyle.allCases) { style in Text(style.title).tag(style) }
                    }
                    .pickerStyle(.segmented)
                    .disabled(!narrator.speakCommentary)
                    Toggle("Final answers", isOn: $narrator.speakFinalAnswers)
                    Picker("Final answer narration", selection: $narrator.finalAnswerStyle) {
                        ForEach(NarrationStyle.allCases) { style in Text(style.title).tag(style) }
                    }
                    .pickerStyle(.segmented)
                    .disabled(!narrator.speakFinalAnswers)
                }
                .padding(.leading, 20)

                Text("Monitors local Codex task logs. Accessibility permission is not required.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Divider()

                ChatGPTSettingsView(connection: narrator.chatGPT, beforeConnectionChange: narrator.connectionDidChange)
                Toggle("Read original if AI narration fails", isOn: $narrator.fallbackToOriginal)
                    .font(.caption)
                if let notice = narrator.rewriteError {
                    Text(notice).font(.caption).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Dismiss notice") { narrator.clearNarrationNotice() }
                        .font(.caption)
                }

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
                    .disabled(!narrator.isSpeaking && !narrator.isRewriting)
                    Spacer()
                }

                if !narrator.recentMessages.isEmpty {
                    Menu("Recent messages") {
                        ForEach(narrator.recentMessages) { message in
                            Menu(message.title) {
                                Button("Read original") { narrator.replay(message, style: .original) }
                                Button("Read simplified") { narrator.replay(message, style: .simplified) }
                                    .disabled(!narrator.chatGPT.canRewrite)
                                Button("Read summary") { narrator.replay(message, style: .summary) }
                                    .disabled(!narrator.chatGPT.canRewrite)
                            }
                        }
                    }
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
        }
        // A menu-bar window needs a concrete size; a flexible scroll view can
        // otherwise collapse to its minimum height during window measurement.
        .frame(width: 390, height: 620)
    }
}
