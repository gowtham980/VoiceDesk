# VoiceDesk — engineering preview

Native SwiftUI/AppKit menu-bar app, macOS 26+, local Swift package with no external dependencies. Build on a Mac with Xcode supporting Swift tools 6.2 and macOS 26 Speech. This preview is not distribution-signed, notarized, or live-validated. Launch opens the resizable conversation window. Use the status menu → Open VoiceDesk to return to it; Settings (⌘,) is separate.

    swift test
    make bundle

Output: `.build/VoiceDesk.app`. Launch the bundle (not swift run) for the privacy declaration and agent identity. Rebuilding with ad-hoc signing may invalidate OS trust. Grant microphone access only via Allow Microphone, then start separately. Accessibility is optional. No launch-at-login registration by default.

**Dictate:** Choose an Apple Speech language and download assets explicitly if needed. Hold Control-Shift-D or select Dictate and Finish in the menu. Copy Only is the default. Optional automatic insertion uses direct AX selected-text replacement, never paste simulation. Use Cancel to discard. Dictation warns at 1:50 and finishes at two minutes. If delivery is uncertain, check the field before copying. Copy intentionally replaces the clipboard.

**Personal keys:** Users need no Apple developer account or signing setup. For local use the builder runs `make local IDENTITY="Apple Development: …"` to produce `.build/local/VoiceDesk.app` with the login Keychain and a disposable self-test. For an update without the disposable CRUD check use `make local-sign IDENTITY="Apple Development: …"` and verify the designated requirement matches before replacement. The ad-hoc preview still disables personal keys. For distribution use the [protected build](docs/backend.md) with the proper identity, profile and entitlements. The two builds never fall back to each other or migrate keys; re-enter the key when switching stores.

**Converse (local or protected build):** Open Settings → Conversation → Personal API key. Enter your Gemini API key and choose Save Key. No backend is needed. Saving only updates this Mac’s Keychain; it does not verify Live access, start a session or record audio. Replace Key updates the saved item; Remove Key requires confirmation and does not revoke at Google. Closing Settings discards unsaved input.

Return to VoiceDesk and choose Start talking. Review the first-start disclosure and explicitly choose Start talking again. Google receives microphone audio and bills your project, including connected silence. Retention depends on your plan; check Google usage for actual charges. Control-Shift-C opens setup or disclosure until the first explicit start, then toggles sessions for this process. Changing method or key resets approval. End or closing the main window closes the stream. Minimizing does not end it. Live Interactions captions are shown when supplied, may be incomplete and are not saved. End keeps the current text in memory; a fresh start, close, method switch, lock, sleep or quit clears it. Manual reconnect creates a fresh interaction and can lose context.

Existing configured [backend](docs/backend.md) users keep that method unless they switch. Its credential is separate. Never enter a Google key in the backend field. There is no automatic fallback.

[Design and deviations](docs/design/README.md) · [Iris contract](docs/design/Iris.md)

Native QA artifacts, screenshots, and local signing files are not included in this source tree.
