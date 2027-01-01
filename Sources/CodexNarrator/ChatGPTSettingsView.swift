import SwiftUI

struct ChatGPTSettingsView: View {
    @ObservedObject var connection: ChatGPTConnection
    let beforeConnectionChange: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("ChatGPT").font(.headline)

            if !connection.profiles.isEmpty {
                Picker("Account", selection: Binding(
                    get: { connection.activeID ?? "" },
                    set: { beforeConnectionChange(); connection.selectProfile($0) }
                )) {
                    if connection.activeID == nil { Text("Choose account").tag("") }
                    ForEach(connection.profiles) { profile in
                        Text("\(profile.email ?? "ChatGPT") · \(profile.label)").tag(profile.id)
                    }
                }
                .disabled(connection.isBusy || connection.isRefreshing)
            }

            if connection.activeProfile?.canUsePlan == true {
                Text("Using ChatGPT plan for Simplified and Summary")
                    .font(.caption).foregroundStyle(.secondary)
                Picker("Model", selection: $connection.selectedModelID) {
                    Text(connection.models.isEmpty ? "No models loaded" : "Choose a model").tag("")
                    ForEach(connection.models) { model in
                        Text(model.displayName).tag(model.id)
                    }
                }
                .disabled(connection.isBusy || connection.isRefreshing || connection.models.isEmpty)
                Picker("Reasoning", selection: $connection.reasoningEffort) {
                    ForEach(NarrationEffort.allCases, id: \.self) { effort in
                        Text(effort.title).tag(effort)
                    }
                }
                .pickerStyle(.segmented)
                .disabled(connection.isBusy || connection.isRefreshing || connection.selectedModelID.isEmpty)
                .help("Default lets the model choose. Higher effort may take longer and use more of your plan.")
                HStack {
                    Button("Refresh models") { connection.refreshModels() }
                        .disabled(connection.isBusy || connection.isRefreshing)
                    Link("Manage usage", destination: URL(string: "https://chatgpt.com/settings/usage")!)
                }
                .font(.caption)
            }

            if connection.isSigningIn {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Complete sign-in in your browser").font(.caption)
                    Button("Cancel") { connection.cancelSignIn() }
                }
            } else {
                HStack {
                    Button(connection.activeProfile?.accessToken == nil ? "Continue with ChatGPT" : "Reconnect") {
                        beforeConnectionChange()
                        connection.connect()
                    }
                    .disabled(connection.isBusy || connection.isRefreshing)
                    if !connection.profiles.isEmpty {
                        Menu("Account actions") {
                            Button("Add ChatGPT account") {
                                beforeConnectionChange()
                                connection.connect(newAccount: true)
                            }
                            Button("Sign out") {
                                beforeConnectionChange()
                                connection.signOut()
                            }
                            .disabled(connection.activeProfile?.accessToken == nil)
                        }
                        .disabled(connection.isBusy || connection.isRefreshing)
                    }
                    if connection.isBusy || connection.isRefreshing { ProgressView().controlSize(.small) }
                }
            }

            if let error = connection.errorMessage {
                Text(error).font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if connection.requestsPaused {
                Button("Resume AI requests") { connection.resumeRequests() }
                    .disabled(connection.isBusy || connection.isRefreshing)
            }

            Text("Simplified and Summary send the selected message to OpenAI and use your shared plan allowance. Original narration and speech stay on your Mac.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
