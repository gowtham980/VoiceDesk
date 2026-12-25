# VoiceDesk — macOS MVP UX contract v1.0

**Project directory:** `<checkout-root>/`
**Platform:** Native SwiftUI/AppKit, macOS 26+ recommended for the first build.

## 1. Product contract

VoiceDesk is a menu-bar utility with two deliberately separate tasks:

| | Dictate | Converse |
|---|---|---|
| Intent | Turn my speech into text here | Talk with an assistant |
| Interaction | Hold → speak → release | Start → talk naturally → end |
| Provider | Apple SpeechTranscriber, on-device where supported | Gemini Live Duplex, cloud |
| Output | Insert into validated target or offer Copy | Spoken response only |
| Duration | While holding | Until explicitly ended or interrupted by failure |
| Cost indication | On-device | Connected time, including silence |

**Invariant:** Only one mode owns the microphone. Never insert assistant replies, conversational captions or partial transcripts into another application.

Exclude history, meetings, annotation, screen capture, tools, file context, wake words and persistent conversation threads. No saved audio or transcripts by default.

## 2. Application structure

Use a menu-bar agent with no persistent Dock window. Settings and onboarding are normal, activating windows; the recording HUD is not.

**Menu-bar icon:** Original three vertical rounded strokes of differing heights, monochrome template rendering. Add a recording dot while capturing, with a distinct conversation symbol while connected. Provide an accessible status description.

**Menu, idle:**

```text
VoiceDesk                         Ready
─────────────────────────────────────
Dictate                  Hold ⌃⇧D
Start Conversation            ⌃⇧C
─────────────────────────────────────
Settings…                       ⌘,
Quit VoiceDesk                  ⌘Q
```

Selecting **Dictate** from the menu starts an accessible click-to-start variant with explicit **Finish** and **Cancel**. Capture the previous application's target before presenting any activating UI. If no trustworthy target exists, use Copy only.

During capture, replace the active mode's entry with **Finish Dictation** or **End Conversation — 02:14**. Disable the other mode and explain why. Keep cancellation/end reachable regardless of connection state.

## 3. First run and permissions

A compact, single-column onboarding window, approximately 500 × 420 pt, vertically expandable.

1. **“Your voice, two ways.”**  
   Explain both modes with their shortcuts and provider labels.  
   Primary: **Set Up Dictation** · Secondary: **Set Up Conversation** · **Later**.
2. **Microphone**, requested only when setting up or first invoking a voice feature.  
   “VoiceDesk needs your microphone to hear you while you dictate or have a conversation.”  
   **Allow Microphone**. Denial → **Open System Settings** and **Check Again**; no repeated prompts. Never start recording automatically after permission is granted.
3. **Dictation** — choose supported system locale; show **On-device · Apple Speech**. If assets are absent, offer **Download Language** with progress and retry. If unavailable: “On-device dictation isn't available for this language. Choose another language.” No silent cloud fallback. Request any additional recognition authorization only if required by the chosen API.
4. **Automatic insertion**, optional, separate from microphone permission.  
   “Allow Accessibility access so VoiceDesk can check the focused field and insert your dictation. Without it, you can still copy your text.”  
   **Open Accessibility Settings** · **Use Copy Only**. Recheck trust on return; do not require Accessibility for Converse.
5. **Conversation setup** — explain cloud audio, English optimization, pricing and retention before first connection. Choose Personal API key or an optional backend as below. Require explicit **Start Conversation** after setup.

Closing onboarding returns to the menu bar without starting capture. Resume incomplete setup from the relevant menu entry.

## 4. Shortcuts and input rules

| Action | Default |
|---|---|
| Hold to dictate | `⌃⇧D` |
| Start/end conversation | `⌃⇧C` |
| Cancel dictation / end conversation | `Esc` while active, where safely supported |
| Settings | `⌘,` in VoiceDesk |

- Register system-wide shortcuts without requiring broad keystroke monitoring where feasible. Avoid Fn/Globe and system dictation shortcuts.
- Dictation starts on initial key-down; release of the primary key **or required modifier** finishes once. Ignore repeats. A very short accidental press with no speech produces no insertion.
- Conversation toggles once per key-down cycle. Holding must not immediately end a session.
- Conflicts: “This shortcut is already in use. Record another shortcut.” Keep the last successful binding. Reject duplicates, reserved combinations and unmodified printable keys. Provide **Restore Defaults**.
- If capture of global Escape is unavailable or would consume unrelated input, rely on the registered mode shortcut, HUD and menu controls. Do not request additional invasive permission solely for Escape.
- Never switch modes implicitly. Attempt while busy → “End conversation before dictating.” / “Finish dictation before starting a conversation.”
- Lost shortcut state, screen lock, sleep, device disconnect or permission revocation must fail closed. Stop capture; do not auto-resume. Add a 2-minute dictation safety limit with a warning at 1:50 and automatic finish at 2:00.

## 5. Nonactivating HUD

Use a floating, nonactivating `NSPanel`, absent from the Dock and app switcher. It must not steal key focus, select text, move the caret or change Spaces. Support full-screen applications where macOS permits.

**Placement:** bottom center of the display containing the target window, otherwise pointer display; 32 pt inside the visible work area. Reposition on display removal. Do not chase the pointer during capture.

**Layout:** 300–420 pt wide, content-driven height; 14 pt corner radius, 14–16 pt padding, 8–12 pt gaps. Allow a second line or stacked actions at larger text sizes. Recording HUD remains visible throughout capture and connection.

```text
 [mic]  Dictating                    [Cancel]
        ▂ ▅ ▇ ▃ ▆ ▂      Release to insert
```

```text
 [voice] Conversation · 02:14          [End]
         Listening · Speak anytime
         Billed by Google · Includes connected silence
```

- Use native HUD material with an opaque system-background fallback. SF Pro system typography: title 15 semibold, body 13 regular, secondary 12 regular; timer uses monospaced digits.
- Semantic colors: system label/secondaryLabel, systemBlue for live activity, systemOrange for caution, systemRed for destructive/end controls. Never depend on color alone.
- Original waveform driven by real input level, not simulated speech. SF Symbols for microphone, speaker, stop, checkmark and warning with plain text fallbacks.
- 120–160 ms ease-out visibility transitions. Interrupt immediately on state changes. Reduce Motion removes scale/pulse and replaces continuous waveform motion with a simple level/status indicator.
- No transcript preview over other applications by default. Never show confidential field contents or provider credentials.

## 6. Dictate state machine

| State | Visible feedback | Transition |
|---|---|---|
| Preparing | “Preparing microphone…” | Ready → capture; release before ready → cancel |
| Listening | “Dictating” · “Release to insert” or “Release to review” | Release/Finish → finalize; Cancel → discard |
| Finalizing | “Finishing dictation…” · Cancel | Final ASR result only → validate target |
| Inserting | “Inserting text…” | One validated insertion attempt |
| Success | “Inserted” | Dismiss after 1.2 s |
| Empty | “No speech detected.” | Dismiss after 2 s; no clipboard change |
| Copy fallback | “Your text is ready.” · **Copy** · **Discard** | Explicit Copy overwrites clipboard intentionally; no auto-paste |
| Error | “Couldn't finish dictation.” · **Try Again** · **Dismiss** | Retry requires fresh capture |

**Target safety is mandatory.** At capture start, snapshot the frontmost process, focused window, editable accessibility element and selection/caret where reliably available. Immediately before insertion, confirm the same live target, expected selection, editability and permission. A changed target, ambiguous element, revoked trust or insecure validation means **no automatic insertion**. Never reactivate an old application to force insertion.

For a detected secure/password field, refuse capture/insertion: “Dictation is unavailable in secure fields.” Never offer a password-field clipboard bypass. If focus becomes secure during capture, cancel and discard.

**Clipboard policy:**

1. Prefer safe direct insertion preserving surrounding text and selection semantics.
2. If simulated paste is necessary, use it only for a validated target and a clipboard whose existing contents can be captured and restored safely.
3. Restore previous clipboard representations after the receiving application has consumed the paste, **only if VoiceDesk still owns the clipboard change**. Never overwrite a newer user copy. Unsupported clipboard types or uncertain safety → manual Copy.
4. Never retry a potentially completed paste. If delivery cannot be confirmed, show “Insertion couldn't be confirmed. Check the field before copying.” Offer Copy/Discard.
5. Keep fallback text only in volatile memory until Copy, Discard, replacement with explicit confirmation, or quit. Cancel before insertion discards it; after successful insertion, normal target-app Undo applies.

## 7. Converse state machine

First-use disclosure:

> **Talk with Gemini Live**  
> Your microphone audio is sent to Google during the conversation. English works best. Google bills your project, including connected silence. Retention depends on your plan. VoiceDesk doesn't save conversations. Provider retention policies may still apply.

**Start Conversation** · **Cancel**. Subsequent starts may use the configured shortcut directly.

| State | HUD / behavior |
|---|---|
| Authorizing | “Getting secure access…” · Cancel; microphone off |
| Connecting | “Connecting…” · Cancel; no premature billable timer |
| Connected | “Listening · Speak anytime” · elapsed timer · End |
| Assistant speaking | “Speaking · You can interrupt” · timer · End; microphone remains active |
| User overlaps | “Listening” or “Talking together”; no artificial turn lock |
| Network lost | “Connection lost. Audio stopped.” · **Reconnect** · **End** |
| Authentication failure | “Conversation access expired.” · **Open Settings** · **End** |
| Ended | “Conversation ended · 02:14” · Check Google usage for charges; dismiss after 3 s |

**Duplex behavior:** Capture and playback run concurrently. Use echo cancellation; prefer WebRTC. If using native raw WebSocket audio, provide native AEC, 16 kHz PCM input, 24 kHz output and a shallow playback queue near 250 ms. Do not implement an artificial press-to-interrupt or turn-taking state machine. Follow actual stream yielding; do not depend on an `output.interrupted` event. Avoid stale audio after interruption, cancellation or reconnection.

**Session and cost:**

- Start elapsed time when connected, not at button press; increment through silence and assistant playback. Use a monotonic clock, display `mm:ss`, then `h:mm:ss`.
- Keep **End**, elapsed time and billing disclosure visible. End with “Check Google usage for charges” rather than a dollar estimate.
- A dropped connection stops input/playback immediately. No background retry or automatic additional spending. **Reconnect** establishes a fresh connection with fresh authorization; retain cumulative connected duration for this HUD session and indicate that conversation context may reset.
- End closes transport, terminates microphone capture, flushes queued audio and invalidates outstanding callbacks. Lock, sleep, quit and unrecoverable audio failure end the session. Never reconnect on wake.
- No proposed mute/pause control in v1: a connected-but-silent session still incurs cost.

## 8. Settings

Standard macOS settings window, approximately 560 × 450 pt, with native toolbar sections:

| Section | Controls |
|---|---|
| General | Launch at login (off); microphone: System Default; input test with explicit Start/Stop |
| Dictation | Apple Speech provider label; locale and asset status; automatic insertion toggle; Accessibility status; Copy Only |
| Conversation | Gemini Live Duplex provider label; English optimization; connection method; key or backend status; pricing and privacy disclosure |
| Shortcuts | Two shortcut recorders; conflict feedback; Restore Defaults |
| Privacy | Microphone and Accessibility statuses; System Settings links; data-handling explanation |

**Credential setup:** Require a provisioned app and explicit macOS data-protection Keychain. Unknown/unavailable is not empty: offer Retry after lookup failure and block edits and Start until resolved. Reject recognizable Google keys before backend transport. Personal API key by default for new installs; retain existing paired backend settings. Use SecureField, Save Key, atomic Replace Key and confirmed Remove Key. Store separately in device-local unlocked-only Keychain. Save is local only; show Saved · Not checked and verify Live access at explicit Start. Never show key identifiers. Discard drafts on close. No fallback, automatic retries, or credential/method changes during connection or calls.

States: **Not configured → Checking… → Connected** or **Couldn't connect. Check your access and try again.** Disconnect clears local credentials and ends any active conversation after explicit confirmation. Set `store:false` server-side where supported; do not describe this as zero retention.

Apply ordinary preferences immediately. Disable provider/device changes that would invalidate an active session until it ends. Shortcut recording supports Escape to revert.

## 9. Accessibility and acceptance

**Native semantics:** Use real buttons, headings and menu items. Expose the menu icon as “VoiceDesk, ready,” “VoiceDesk, dictating,” or “VoiceDesk, conversation connected.” Announce capture start, final result, failure, connection loss and end using appropriate macOS accessibility notifications. Do not announce waveform changes or each timer tick. Make current time and cost discoverable on demand.

Support complete keyboard operation through menus and settings, including non-hold dictation. Maintain visible focus, logical traversal, native button sizes with approximately 32 pt or larger HUD hit areas, and clear destructive labels. Verify 4.5:1 normal text and 3:1 large text/control contrast. Respect Increase Contrast, Reduce Transparency, Reduce Motion and larger text. Do not make the HUD take focus merely to announce a change.

**Acceptance checklist:**

- [ ] First run, denied/revoked permissions, Copy Only, unsupported locale and missing speech assets recover without unwanted recording.
- [ ] Dictation succeeds in TextEdit, browser text fields and a representative third-party editor; preserves surrounding content and never inserts partial text.
- [ ] Switching app/window/field/caret, secure fields, clipboard changes and uncertain paste delivery cannot cause wrong-target insertion, duplicate insertion or clipboard loss.
- [ ] Shortcut conflicts, repeat, early release, cancellation, lost key-up and concurrent mode requests tested.
- [ ] HUD does not steal focus in regular or full-screen apps; tested across multiple displays, Spaces, light/dark themes and accessibility settings.
- [ ] Real authenticated duplex session demonstrates natural overlap, audible interruption/yielding, speaker echo handling and immediate audio termination.
- [ ] Timer includes silence, excludes disconnected intervals, survives explicit reconnect correctly and stops on End.
- [ ] Network loss, expired credentials, audio route changes, sleep, lock and quit stop capture safely.
- [ ] VoiceOver and keyboard-only walkthroughs completed; Accessibility Inspector findings recorded.
- [ ] No raw provider keys, retained audio/transcripts or sensitive content in application logs. No conversational output inserted into any application.

**Evidence requested:** a local-only evidence directory (not included in source control) with build/OS identifiers, screenshots, focus and clipboard test results, VoiceOver findings and authenticated duplex recording or redacted test notes.

**Evidence boundary:** Provider behavior and pricing are based on [Gemini Live Duplex documentation](https://ai.google.dev/gemini-api/docs/models/gemini-live-duplex-1), not independently tested here. No implementation, authenticated session, native accessibility test or visual acceptance has been performed. This is a design handoff, not release approval.