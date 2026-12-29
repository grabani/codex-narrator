# Codex Narrator

Codex Narrator is a local-only macOS menu-bar app that speaks new user-facing Codex progress commentary and final answers while excluding tool calls, commands, private reasoning records, and user messages.

## Run

Build from source using the instructions below, then:

1. Open `Codex Narrator.app` from the `outputs` folder.
2. Select its speaker icon in the menu bar.
3. Keep **Narrate new Codex updates** enabled.
4. Optionally choose which phases to speak, a macOS voice, and its speed.

The app does not need Accessibility permission or an OpenAI API key. It reads completed assistant messages from the local JSONL task logs under `~/.codex/sessions` and sends nothing over the network. Speech uses voices installed in macOS.

Existing messages are used as a baseline when the app starts and are not replayed. It monitors every local Codex task log, so concurrent tasks can be narrated while Codex is foregrounded or backgrounded.

## Controls

- Toggle all narration on or off.
- Independently toggle progress commentary and final answers.
- Choose any installed macOS voice and adjust its speed.
- Stop queued/current speech.
- Re-baseline task logs after switching modes if needed.
- Copy local monitoring diagnostics.

## Important limitations

- The app speaks user-facing `commentary` and `final_answer` messages only. It deliberately does not expose private hidden model reasoning.
- It depends on Codex's locally persisted session-log format. If that format changes in a future Codex release, the parser may need an update.
- The app discovers new messages after Codex commits them to the session log, normally within a second of their appearance.

## Build from source

Requires macOS 14 or newer and Xcode with Swift 6.2 or newer:

```sh
./build_app.sh
```

This runs the tests, signs the app bundle with a stable local designated requirement, and writes the app bundle and ZIP archive to the repository’s `outputs` directory. It also installs the verified app at `/Applications/Codex Narrator.app`, replacing the previous installed copy so the existing login LaunchAgent starts the latest build. After installation succeeds, it stops any running Codex Narrator copy for the current user and opens the installed app in the background so the latest build runs immediately. The script requires write access to `/Applications`.

## Siri and the macOS system voice (version 1.2)

Select **macOS system voice (includes Siri)** in Narrator. Choose the actual voice in **System Settings → Accessibility → Read & Speak → System voice**. For example, select a downloaded Siri voice in your preferred language or accent.

Siri voices do not appear in the AVFoundation voice list used by earlier Narrator versions. The new option uses AppKit's native system-default speech route, which was verified to load Apple's Siri speech engine on macOS 26.6.2. This route uses the public `NSSpeechSynthesizer` API; Apple has deprecated it, so compatibility should be checked after major macOS upgrades. Individual voices still use AVFoundation.

The app follows the system voice rather than pinning a hidden Siri identifier. Changing the macOS system voice also changes Narrator's voice. Speech stays local. The speed slider works for both routes, but identical settings do not guarantee identical cadence across voices. Stop clears the current speech and queued messages. Existing narration toggles are preserved.

## Development checks

Run `swift test` for the automated tests. The test records are synthetic and contain no real conversations.

To run the optional speech check (it plays audio using the current system voice and the installed Daniel voice):

```sh
mkdir -p .build
xcrun swiftc -parse-as-library \
  Sources/CodexNarrator/SpeechController.swift \
  Sources/CodexNarrator/VoiceCatalog.swift \
  Scripts/SpeechSmoke.swift -o .build/speech-smoke
.build/speech-smoke
```

The repository contains source code and synthetic tests. Session logs, local preferences, diagnostics, screenshots, recordings, build products, and personal configuration are excluded.
