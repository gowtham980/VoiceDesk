import AVFoundation
import ServiceManagement
import SwiftUI

struct Actions<Content: View>: View {
  @ViewBuilder let content: () -> Content
  var body: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 10, content: content).fixedSize()
      VStack(alignment: .trailing, spacing: 10, content: content)
    }
  }
}
struct Controls: View {
  @ObservedObject var d: Desk
  var body: some View {
    switch d.phase {
    case .copy:
      Button("Copy") { d.copy() }.buttonStyle(.borderedProminent)
      Button("Discard", role: .destructive) { d.end() }
    case .dictating:
      Button("Finish") { d.finish() }.buttonStyle(.borderedProminent)
      Button("Cancel") { d.end() }
    case .lost:
      Button("Reconnect") { d.start(reconnect: true) }
      Button("End") { d.end() }
    case .expired:
      Button("Open Settings") { d.settings(.conversation) }
      Button("End") { d.end() }
    case .live:
      Button("End", role: .destructive) { d.end() }.buttonStyle(.borderedProminent).tint(.red)
    case .test: Button("Stop") { d.end() }
    case .idle: EmptyView()
    case .retry:
      Button("Try Again") { d.retryDictation() }.buttonStyle(.borderedProminent)
      Button("Dismiss") { d.end() }
    case .notice: Button("Dismiss") { d.interrupt() }
    default: Button("Cancel") { d.end() }
    }
  }
}
struct HUD: View {
  @ObservedObject var d: Desk
  @Environment(\.accessibilityReduceMotion) var reduce
  @Environment(\.accessibilityReduceTransparency) var opaque
  @Environment(\.colorSchemeContrast) var contrast
  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 12) {
        Image(systemName: d.phase.cloud ? "bubble.left.and.bubble.right" : "waveform")
          .font(.title2).foregroundStyle(Color.accentColor).accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 4) {
          Text(d.phase == .live ? "Conversation" : d.title).font(.headline)
            .accessibilityAddTraits(.isHeader).fixedSize(horizontal: false, vertical: true)
          if d.phase == .live {
            Text(d.title).fixedSize(horizontal: false, vertical: true)
          }
          if !d.detail.isEmpty {
            Text(d.detail).monospacedDigit()
              .fixedSize(horizontal: false, vertical: true)
          }
        }
        Spacer(minLength: 0)
        if d.audio != nil && !reduce {
          HStack(spacing: 3) {
            ForEach(0..<5) { i in
              Capsule().fill(Color.accentColor).frame(
                width: 3, height: 4 + CGFloat(d.level) * [10, 18, 26, 16, 8][i])
            }
          }.frame(height: 30).accessibilityHidden(true)
        }
      }
      if !d.feedback.isEmpty {
        Text(d.feedback).fixedSize(horizontal: false, vertical: true)
      }
      Actions { Controls(d: d) }.controlSize(.extraLarge)
        .frame(maxWidth: .infinity, alignment: .trailing)
    }.padding(16).frame(minWidth: 300, idealWidth: 400, maxWidth: 420)
      .fixedSize(horizontal: false, vertical: true)
      .background {
        if opaque {
          Color(nsColor: .windowBackgroundColor)
        } else {
          Rectangle().fill(.regularMaterial)
        }
      }
      .clipShape(RoundedRectangle(cornerRadius: 14))
      .overlay(
        RoundedRectangle(cornerRadius: 14).stroke(
          .primary.opacity(contrast == .increased ? 1 : 0.22)))
  }
}
struct Preferences: View {
  @ObservedObject var d: Desk
  @State private var address = ""
  @State private var removing = false
  @State private var confirm = false
  @State private var login = SMAppService.mainApp.status == .enabled
  @State private var loginError = ""

  func open(_ name: String) {
    NSWorkspace.shared.open(
      URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_" + name)!)
  }
  @ViewBuilder var connection: some View {
    Section("Gemini Live · Duplex") {
      Picker("Connection", selection: Binding(get: { d.method }, set: d.select)) {
        ForEach(Method.allCases, id: \.self) { Text($0.rawValue).tag($0) }
      }.disabled(!d.mutable)
      if d.method == .personal {
        personal
      } else {
        backend
      }
    }.onAppear { d.inspectKey() }.onDisappear { d.discardDrafts() }
    Section {
      Button("Open VoiceDesk") { d.presentConversation() }
    }
  }

  @ViewBuilder var personal: some View {
    switch d.keyState {
    case .unknown: Text("Checking Keychain…")
    case .unavailable(let issue):
      Text("Keychain unavailable")
      Text(issue.rawValue)
      Button("Retry") { d.inspectKey() }.disabled(!d.mutable)
    case .empty, .saved:
      Text(
        d.saved
          ? (d.keyMessage.isEmpty ? "Saved · Not checked" : "Saved in Keychain") : "No key saved")
      SecureField("Gemini API key", text: $d.draft).disabled(!d.mutable)
      Actions {
        Button(d.saved ? "Replace Key" : "Save Key") { d.saveKey() }.disabled(d.draft.isEmpty)
        if d.saved {
          Button("Remove Key", role: .destructive) { removing = true }
            .confirmationDialog(
              "Remove the Gemini API key from this Mac?", isPresented: $removing,
              titleVisibility: .visible
            ) {
              Button("Remove Key", role: .destructive) { d.removeKey() }
            } message: {
              Text("This won’t revoke the key at Google.")
            }
        }
      }.disabled(!d.mutable)
      if !d.keyMessage.isEmpty { Text(d.keyMessage) }
      Text(
        "Stored in this Mac’s Keychain. Sent only to Google. Live access is checked when you start, not when you save."
      ).font(.callout)
    }
  }

  @ViewBuilder var backend: some View {
    if d.origin.isEmpty {
      TextField("HTTPS backend origin", text: $address).disabled(!d.mutable)
      SecureField("VoiceDesk access credential", text: $d.backendDraft).disabled(!d.mutable)
      Text(
        "Use only a trusted backend credential, never a Gemini API key. Checking starts no audio session."
      )
      Button("Connect VoiceDesk") { d.pair(address) }.disabled(!d.mutable || d.backendDraft.isEmpty)
    } else {
      Text(d.origin)
      Button("Disconnect", role: .destructive) { confirm = true }.disabled(!d.mutable)
        .confirmationDialog("Remove backend access?", isPresented: $confirm) {
          Button("Disconnect", role: .destructive) { d.disconnect() }
        }
    }
    Text(
      d.backendStatus.isEmpty
        ? (d.origin.isEmpty ? "Not configured" : "Access saved in Keychain") : d.backendStatus)
  }

  var navigation: some View {
    Picker("Settings", selection: $d.page) {
      ForEach(Page.allCases.dropFirst(), id: \.self) { Text($0.rawValue).tag($0) }
    }
  }
  var permission: String {
    switch d.mic {
    case .authorized: return "Allowed"
    case .denied: return "Denied"
    case .restricted: return "Restricted"
    default: return "Not requested"
    }
  }
  var microphone: some View {
    Section("Microphone · " + permission) {
      if d.mic != .authorized {
        Text(
          "VoiceDesk needs your microphone to hear you while you dictate or have a conversation. Allowing access won’t start recording."
        )
        Actions {
          if d.mic == .notDetermined {
            Button("Allow Microphone") {
              Task {
                _ = await AVCaptureDevice.requestAccess(for: .audio)
                d.refresh()
              }
            }
          } else {
            Button("Open System Settings") { open("Microphone") }
          }
          Button("Check Again") { d.refresh() }
        }
      }
    }
  }
  var access: some View {
    Section(d.trusted ? "Accessibility · Allowed" : "Accessibility · Not granted") {
      Text(
        "Allow Accessibility access so VoiceDesk can check the focused field and insert your dictation. Without it, use Copy Only."
      )
      Button("Open Accessibility Settings") { open("Accessibility") }
      Button("Check Again") { d.refresh() }
    }
  }
  var body: some View {
    VStack(spacing: 0) {
      if d.page == .welcome {
        ScrollView {
          VStack(alignment: .leading, spacing: 22) {
            Image(systemName: "waveform").font(.system(size: 44)).foregroundStyle(Color.accentColor)
            Text("Your voice, two ways.").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
            Label("Dictate   ⌃⇧" + d.bindings[0] + "   ·   Hold to write", systemImage: "mic").font(
              .headline)
            Text("Apple Speech on this Mac. Release to insert or choose Copy.")
            Label(
              "Converse   ⌃⇧" + d.bindings[1] + "   ·   Talk with Gemini Live",
              systemImage: "bubble.left.and.bubble.right"
            ).font(.headline)
            Text("Google cloud audio · Billing includes connected silence.")
            Actions {
              Button("Set Up Dictation") { d.page = .dictation }.buttonStyle(.borderedProminent)
              Button("Set Up Conversation") { d.page = .conversation }
              Button("Later") { NSApp.keyWindow?.close() }
            }
          }.padding(32)
        }
      } else {
        ViewThatFits(in: .horizontal) {
          navigation.pickerStyle(.segmented).labelsHidden().fixedSize()
          navigation.pickerStyle(.menu)
        }.padding()
        Form {
          switch d.page {
          case .general:
            Toggle("Launch at login", isOn: $login).onChange(of: login) { _, on in
              Task {
                do {
                  if on {
                    try SMAppService.mainApp.register()
                  } else {
                    try await SMAppService.mainApp.unregister()
                  }
                  loginError = ""
                } catch { loginError = "Check Login Items in System Settings." }
              }
            }
            if !loginError.isEmpty { Text(loginError) }
            Text("Microphone · System Default")
            if d.phase == .test {
              Button("Stop Test") { d.end() }
            } else {
              Button("Start Input Test") { d.test() }.disabled(!d.phase.free)
            }
            microphone
          case .dictation:
            microphone
            Section("On-device · Apple Speech") {
              Picker("Language", selection: $d.locale) {
                ForEach(Array(Set(d.locales + [d.locale])).sorted(), id: \.self) {
                  Text(Locale.current.localizedString(forIdentifier: $0) ?? $0).tag($0)
                }
              }.task(id: d.locale) { await d.checkAssets() }
              Text(d.asset)
              if d.downloading {
                ProgressView()
              } else if !d.asset.hasPrefix("Ready") {
                Button("Download Language") { Task { await d.download() } }
              }
              Toggle("Automatic insertion", isOn: $d.automatic).disabled(!d.trusted)
              Button("Use Copy Only") { d.automatic = false }
              Text(
                "Hold ⌃⇧" + d.bindings[0] + " or choose Dictate in the menu bar. Limit: 2 minutes.")
            }.disabled(!d.phase.free || d.downloading)
            access
          case .conversation:
            microphone
            connection
          case .shortcuts:
            ForEach(0..<2) { i in
              Picker(
                (i == 0 ? "Dictate" : "Converse") + "   ⌃⇧",
                selection: Binding(get: { d.bindings[i] }, set: { d.rebind(i, $0) })
              ) {
                ForEach(Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ").map(String.init), id: \.self) {
                  Text($0).tag($0)
                }
              }
            }.disabled(!d.phase.free)
            Button("Restore Defaults") { d.restore() }.disabled(!d.phase.free)
            Text(d.shortcutIssue)
            Text(
              "Dictate: hold or use Dictate → Finish in the menu. Converse: confirm the first connection; then toggle on/off."
            )
          case .privacy:
            microphone
            access
            Text(
              "Dictation stays on this Mac. Copy replaces clipboard contents. Conversation sends audio to Google, not your text fields. No VoiceDesk history. Provider retention policies may apply."
            )
          default: EmptyView()
          }
        }.formStyle(.grouped)
      }
    }.frame(
      minWidth: 420, idealWidth: 560, maxWidth: .infinity, minHeight: 340, idealHeight: 620,
      maxHeight: .infinity
    ).background(Color(nsColor: .windowBackgroundColor)).onAppear {
      d.refresh()
    }
  }
}
