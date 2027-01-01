# Codex Narrator

Codex Narrator is a macOS menu-bar app that speaks new user-facing Codex progress commentary and final answers while excluding tool calls, commands, private reasoning records, and user messages.

## Run

Build from source using the instructions below, then:

1. Open `Codex Narrator.app` from the `outputs` folder.
2. Select its speaker icon in the menu bar.
3. Keep **Narrate new Codex updates** enabled.
4. Optionally choose which phases to speak, a macOS voice, and its speed.

Original narration does not need Accessibility permission, an OpenAI API key, or an internet connection. It reads completed assistant messages from the local JSONL task logs under `~/.codex/sessions`. Optional Simplified and Summary narration send the selected message directly to OpenAI using your authorised ChatGPT plan. Speech uses voices installed in macOS in all modes.

Existing messages are used as a baseline when the app starts and are not replayed. It monitors local Codex task logs while Codex is foregrounded or backgrounded. Every progress update, final answer, and recent-message replay begins with **“Chat: [chat title]”**.

**Chat to narrate** defaults to **Latest active chat (automatic)**: the newest public assistant update determines which chat is followed. When several chats update in one scan, only updates from the chat with the newest message are narrated. Selecting a chat pins narration to that chat's future progress and final answers, even while other chats are active; the selection is remembered across restarts. The picker lists the 50 most recently updated local chats plus any pinned chat. Changing the followed chat stops previous speech and pending rewrites so another chat's backlog does not keep playing. Switching chats does not replay old messages; use **Recent messages** for that.

Chat titles are cached locally from `~/.codex/session_index.jsonl`, refreshed only when that index changes, and attached after rewriting. Titles consume no AI tokens, are never sent for rewriting, and do not invalidate cached message rewrites when a chat is renamed. If Codex has not supplied a title yet, a distinct **Untitled chat [short ID]** label is spoken until a title becomes available.

## Controls

- Toggle all narration on or off.
- Independently toggle progress commentary and final answers, and choose Original, Simplified, or Summary for each.
- Follow the latest active chat automatically, or pin a specific chat.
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


## Simplified and Summary narration

1. Open the menu and select **Continue with ChatGPT**. Complete browser sign-in and explicitly approve ChatGPT plan usage. An eligible account/workspace is required; signing in alone does not grant inference permission.
2. Select a **Model** from the live catalog for that connection. **Refresh models** reloads the choices. Your selection is remembered per connection; if it becomes unavailable, you must explicitly choose another model. No model is selected automatically on first connection.
3. Choose **Original**, **Simplified**, or **Summary** independently beneath **Progress commentary** and **Final answers**. Both default to Original to preserve existing behaviour.
4. Use **Recent messages** to replay one of the last 20 newly detected messages in any of the three styles, including messages whose phase was disabled. Messages from before startup are not replayed or uploaded.
5. **Manage usage** opens ChatGPT's usage settings. These requests use the same plan allowance as your other participating apps; they do not create another allowance. No separately billed API-key fallback is used.

Simplification prioritises everyday language, preserves significant findings, results, warnings and next steps, and removes only modest repetition/detail. It is not intended to produce a short headline summary. **Summary** instead condenses the original progress update or final answer into a few short, plain-language sentences, retaining the main point, important results, warnings, and required next steps. Summary uses one model request with its own prompt applied directly to the original message; it does not simplify first and then summarize. Already brief updates stay brief. The two styles have separate cache entries and share your selected model and reasoning effort. AI rewrites can still make mistakes; refer to the original Codex message for exact technical instructions.

**Read original if AI narration fails** is enabled by default. Disable it to skip messages that cannot be simplified or summarized. Network failures do not block subsequent original messages. Usage-limit, eligibility, permission and expired-session errors pause new AI requests until you resolve the cause and choose **Resume AI requests**. There is no automatic paid fallback, model substitution after an inference failure, or unbounded retry. A model appearing in the catalog does not by itself prove a request will succeed.

Messages for the followed chat are processed in timestamp order. **Stop**, pausing narration, re-baselining, changing chats, or changing narration styles cancels queued rewrites and speech. Changing accounts/models also clears the memory-only rewrite cache. Stop does not disable future new messages. Recent messages and cached rewrites are not written to disk. The queue holds up to 100 waiting messages and the cache at most 100 rewrites / 2 MB; queue overflow is reported. Other chats' newly detected messages remain available in **Recent messages**, with their titles, without combining their content.

### Accounts and privacy

Use **Account actions → Add ChatGPT account** to add another account/workspace and the **Account** picker to switch between saved connections. Reconnect reuses that registration. Sign out attempts to revoke the renewable session, clears its local tokens, and retains the registration and installation ID for later sign-in. If remote revocation cannot be confirmed, the menu explains how to disconnect the app in ChatGPT settings.

Access, refresh and ID tokens, verified account identities and installation IDs are kept in the macOS login Keychain. The system browser handles authentication; Narrator does not collect your password or read Codex's credentials. ID tokens are signature-verified against OpenAI's published keys and checked for issuer, audience, expiry, nonce and account identity. The callback listens only on `127.0.0.1`, checks state, and closes after completion, cancellation or a ten-minute timeout. Tokens and message contents are excluded from monitoring diagnostics.

Only eligible assistant commentary/final message text enters the rewrite pipeline. Private reasoning records, user messages and tool calls remain excluded by the existing parser. A selected user-facing message can itself contain code or other sensitive information: enabling Simplified or Summary authorises sending that message to OpenAI. Nothing in this integration grants Narrator access to your ChatGPT chat history.

The app uses the documented [Sign in with ChatGPT local-client flow](https://developers.openai.com/siwc/token-sharing-open-source/sign-in), account-specific `GET /v1/models`, and streaming `POST /v1/responses` with `store: false`. `store: false` controls Responses storage and is not a claim of zero provider retention. Speech remains local. See [preview limitations](https://developers.openai.com/siwc/token-sharing-open-source/preview-limitations) for the evolving service contract.

### Verification

`swift test` includes synthetic checks for session filtering, safe callback parsing, identity claims, response completion/failure, direct single-pass summary requests, separate style caches, ordered playback, fallback, chat attribution and cancellation. The included GitHub Actions workflow builds and tests on macOS when pushed to an authorised repository; no real credentials or conversations are used. Live sign-in, plan inference, Keychain prompts and audible Siri/voice playback require a local Mac acceptance check:

- Build using `./build_app.sh`, open the app, sign in and approve plan usage.
- Confirm the model list loads; choose a model and replay a synthetic message with Simplified and Summary. Confirm Summary is concise and uses everyday language, and both progress and final-answer pickers offer all three styles.
- Verify order with mixed progress/final modes; press Stop during a rewrite and ensure no delayed speech follows.
- Disconnect the network and verify both fallback choices. Switch accounts/models and check that pending speech is cleared.
- Sign out, confirm the connection no longer sends requests, then reconnect and verify the saved registration is reused.
