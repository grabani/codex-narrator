import SwiftUI

@main
struct CodexNarratorApp: App {
    @StateObject private var narrator = NarratorModel()

    var body: some Scene {
        MenuBarExtra {
            NarratorMenu(narrator: narrator)
        } label: {
            Image(systemName: narrator.menuBarSymbol)
                .accessibilityLabel("Codex Narrator")
        }
        .menuBarExtraStyle(.window)
    }
}
