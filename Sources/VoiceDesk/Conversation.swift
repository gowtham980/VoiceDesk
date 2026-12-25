import SwiftUI

extension Color {
  fileprivate init(hex: Int) {
    self.init(
      .sRGB, red: Double(hex >> 16) / 255, green: Double(hex >> 8 & 255) / 255,
      blue: Double(hex & 255) / 255)
  }
  fileprivate static let ink = Color(hex: 0xF3F4F6), hint = Color(hex: 0xB7BEC9)
  fileprivate static let base = Color(hex: 0x17191D), sheet = Color(hex: 0x1F2228)
  fileprivate static let sky = Color(hex: 0xA8C7FA), coral = Color(hex: 0xFFB4AB)
}

struct Conversation: View {
  @ObservedObject var d: Desk
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.colorSchemeContrast) private var contrast
  @ScaledMetric var scale: CGFloat = 1
  var stress: CGFloat = 1
  var reducedFixture = false
  var captionsSupported = true
  private var zoom: CGFloat { max(1, scale, stress) }
  private var secondary: Color { contrast == .increased || reducedFixture ? .white : .hint }
  private var rule: some View {
    (contrast == .increased || reducedFixture ? Color.white : Color(hex: 0x424854)).frame(height: 1)
  }
  private var starting: Bool { d.phase == .authorizing || d.phase == .connecting }
  private var status: String {
    if d.phase.cloud { return d.title }
    if !d.outcome.isEmpty && !d.blocked && d.readiness.page == nil {
      return d.outcome.hasPrefix("Conversation ") ? d.outcome : "Conversation stopped"
    }
    return d.readiness.status
  }
  private var action: String {
    switch d.phase {
    case .live: return "End conversation"
    case .authorizing, .connecting: return "Cancel"
    case .lost: return "Reconnect"
    case .expired: return "Open Settings"
    default: return d.readiness.action
    }
  }
  private func perform() {
    switch d.phase {
    case .live, .authorizing, .connecting: d.end()
    case .lost: d.start(reconnect: true)
    case .expired: d.settings(.conversation)
    default:
      if d.disclosure {
        d.disclosure = false
        d.start()
      } else {
        d.requestStart()
      }
    }
  }
  var body: some View {
    GeometryReader { geo in
      let pad: CGFloat = geo.size.width < 560 ? 20 : 28
      let large = zoom > 1.35
      Group {
        if large {
          ScrollView {
            VStack(spacing: 0) {
              header.padding(.horizontal, pad)
              document(pad).frame(height: max(350, geo.size.height * 0.65))
              footer(pad, compact: true)
            }
          }
        } else {
          VStack(spacing: 0) {
            header.padding(.horizontal, pad)
            document(pad).frame(maxHeight: .infinity)
            footer(pad, compact: geo.size.width < 560)
          }
        }
      }.frame(width: geo.size.width, height: geo.size.height)
    }
    .background(Color.base).foregroundStyle(Color.ink).preferredColorScheme(.dark)

  }
  private var header: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack {
        Text("Conversation").font(.system(size: 20 * zoom, weight: .semibold))
          .accessibilityAddTraits(.isHeader)
        Spacer()
        Button {
          d.settings(.conversation)
        } label: {
          Image(systemName: "gearshape").font(.system(size: 17)).frame(width: 34, height: 34)
            .background(Color(hex: 0x272B32), in: Circle()).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel("Settings").help("Settings (⌘,)")
      }.frame(minHeight: 60)
      HStack(spacing: 8) {
        Image(
          systemName: d.phase == .live
            ? "waveform"
            : d.phase == .lost || d.phase == .expired
              ? "exclamationmark.triangle" : status == "Ready" ? "checkmark.circle" : "info.circle"
        )
        .accessibilityHidden(true)
        Text(status).fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 0)
        if d.phase == .live { Text(d.meter.time(d.now)).monospacedDigit() }
      }.font(.system(size: 14 * zoom, weight: .medium)).foregroundStyle(Color.sky).padding(
        .bottom, 16)
    }.fixedSize(horizontal: false, vertical: true)
  }
  private var hasText: Bool { d.captions.turns.contains { !$0.text.isEmpty } }
  private var error: Bool {
    !d.outcome.isEmpty && !["Conversation stopped", "Conversation ended"].contains(d.outcome)
  }
  @ViewBuilder private func document(_ pad: CGFloat) -> some View {
    VStack(spacing: 0) {
      rule
      if d.disclosure {
        invitation(
          "Before you start",
          (d.method == .personal
            ? "Google receives your microphone audio and bills your project, including connected silence. Retention depends on your Google plan."
            : "Google receives your microphone audio. Connected silence may be billed. Provider retention policies apply.")
            + "\n\nVoiceDesk doesn’t save conversations. English works best. After Start, ⌃⇧"
            + d.bindings[1] + " toggles calls until quit.")
      } else if hasText || d.captions.cleared {
        Transcript(captions: d.captions, zoom: zoom, pad: pad, live: d.phase == .live)
      } else if d.phase == .live {
        if captionsSupported {
          invitation("Your conversation will appear here.", "Captions may be incomplete.")
        } else {
          invitation(
            "Live transcript unavailable",
            "Audio conversation is active. This connection doesn’t provide captions.")
        }
      } else if starting {
        invitation(d.title, "Your microphone stays off until the connection is ready.")
      } else if d.phase == .lost {
        invitation(
          "Connection lost.", "Reconnecting starts a fresh interaction. Context may reset.")
      } else if d.phase == .expired {
        invitation("Conversation access expired.", "Open Settings to review your connection.")
      } else if error {
        invitation("Conversation stopped", d.outcome)
      } else if !d.outcome.isEmpty {
        invitation(d.outcome, d.lastDuration)
      } else {
        invitation(
          "A little space to talk.",
          "Start a conversation with Gemini. Your microphone stays off until you start.")
      }
      rule
    }.background(Color.sheet)
  }
  private func invitation(_ heading: String, _ message: String) -> some View {
    GeometryReader { g in
      ScrollView {
        VStack(spacing: 12) {
          if g.size.height > 180 || (!error && !d.disclosure) {
            Image(systemName: "bubble.left.and.bubble.right").font(.system(size: 32))
              .foregroundStyle(
                Color.sky
              ).accessibilityHidden(true)
          }
          Text(heading).font(.system(size: 24 * zoom, weight: .semibold)).accessibilityAddTraits(
            .isHeader)
          Text(message).font(.system(size: 15 * zoom)).foregroundStyle(secondary).lineSpacing(4)
        }.multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
          .frame(maxWidth: d.disclosure ? 460 : 360).padding(.horizontal, 20)
          .frame(maxWidth: .infinity).padding(
            .top, d.disclosure ? 20 : max(16, (g.size.height - 150) * 0.4)
          ).padding(.bottom, 16)
      }
    }
  }
  private var note: String {
    if d.phase == .lost { return "Reconnecting starts a fresh interaction. Context may reset." }
    if d.phase.cloud || d.disclosure { return d.billing }
    if hasText { return d.lastDuration }
    if d.saved && d.method == .personal {
      return "Key saved on this Mac · Access checked when you start."
    }
    return d.method == .personal
      ? "Set up your Gemini API key in Settings."
      : "VoiceDesk backend · Connected silence may be billed."
  }
  private func footer(_ pad: CGFloat, compact: Bool) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      if error && !d.disclosure && !d.blocked {
        Button("Dismiss error") {
          d.outcome = ""
          d.lastDuration = ""
        }.controlSize(.extraLarge).help("Dismiss error")
      }
      if d.phase.cloud && !d.feedback.isEmpty { Text(d.feedback) }
      if error && hasText && !d.disclosure {
        ScrollView { Text(d.outcome).foregroundStyle(Color.coral) }.frame(height: 52)
      }
      HStack(spacing: 10) {
        if d.phase == .live && (d.audio != nil || Desk.fixture) {
          if !reduceMotion && !reducedFixture {
            HStack(spacing: 3) {
              ForEach(0..<5) { i in
                Capsule().fill(Color.sky).frame(
                  width: 3, height: 3 + CGFloat(min(1, max(0, d.level))) * [8, 16, 21, 14, 7][i])
              }
            }.accessibilityHidden(true)
          }
          Text("Microphone on")
        } else if d.phase == .test || [.dictating, .preparing, .finishing].contains(d.phase) {
          Text(d.title)
        } else {
          Image(systemName: "mic.slash").accessibilityHidden(true)
          Text("Microphone off")
        }
        Spacer(minLength: 0)
        if hasText || d.phase == .live {
          Text("Not saved · Clears when this window closes").multilineTextAlignment(.trailing)
        }
      }.frame(minHeight: 32)
      (compact
        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
        : AnyLayout(HStackLayout(spacing: 20))) {
          Text(note).lineSpacing(2).fixedSize(horizontal: false, vertical: true).frame(
            maxWidth: .infinity, alignment: .leading)
          Actions {
            if d.disclosure {
              Button("Cancel") { d.disclosure = false }.controlSize(.extraLarge).help(
                "Cancel without starting")
            }
            if d.phase == .lost || d.phase == .expired {
              Button {
                d.end()
              } label: {
                Text("End conversation").padding(.horizontal, 16).frame(minHeight: 44)
                  .background(Color(hex: 0x272B32), in: Capsule())
                  .overlay(Capsule().stroke(secondary))
                  .contentShape(Rectangle())
              }.buttonStyle(.plain).help("End conversation")
            }
            Button(action: perform) {
              Label(
                action,
                systemImage: d.phase == .live || starting
                  ? "stop.fill"
                  : !d.phase.cloud && d.readiness.page != nil ? "gearshape" : "mic.fill"
              )
              .font(.system(size: 15 * zoom, weight: .semibold)).padding(.horizontal, 18).frame(
                minHeight: 44
              )
              .frame(maxWidth: compact ? .infinity : nil)
              .foregroundStyle(Color(hex: 0x101C30))
              .background(d.phase == .live ? Color.coral : Color.sky, in: Capsule())
            }.buttonStyle(.plain).disabled(d.blocked).accessibilityLabel(action).help(action)
          }
        }
    }.font(.system(size: 13 * zoom)).foregroundStyle(secondary)
      .padding(.horizontal, pad).padding(.top, 12).padding(.bottom, 20).fixedSize(
        horizontal: false, vertical: true)
  }
}

private struct Transcript: View {
  var captions: Captions
  var zoom: CGFloat
  var pad: CGFloat
  var live: Bool
  private struct Viewport: Equatable {
    var y, end: CGFloat
    var bottom: Bool
  }
  @State private var position = ScrollPosition()
  @State private var following = true
  @State private var selections = Set<UUID>()
  @State private var unseen = Set<UUID>()
  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 24) {
        Text("Transcript").font(.headline).accessibilityAddTraits(.isHeader)
        if captions.cleared { Text("Earlier text cleared") }
        ForEach(captions.turns) { turn in
          if !turn.text.isEmpty {
            if let role = turn.speaker {
              VStack(alignment: .leading, spacing: 8) {
                Text(
                  role.label
                    + (turn.closed && turn.partial.isEmpty
                      ? ""
                      : live && !turn.incomplete && !turn.closed
                        ? " · In progress" : " · Incomplete")
                )
                .font(.system(size: 12 * zoom, weight: .semibold)).foregroundStyle(Color.sky)
                Selectable(text: turn.text, zoom: zoom) { selected in
                  if selected { selections.insert(turn.id) } else { selections.remove(turn.id) }
                }.onDisappear { selections.remove(turn.id) }
              }.accessibilityElement(children: .ignore).accessibilityLabel(
                role.label + ": " + turn.text
                  + (turn.closed && turn.partial.isEmpty
                    ? ""
                    : live && !turn.incomplete && !turn.closed ? ", In progress" : ", Incomplete")
              )
            } else {
              Text(turn.text).foregroundStyle(Color.hint)
            }
          }
        }
      }.frame(maxWidth: 680, alignment: .leading).padding(.vertical, 20).padding(.horizontal, pad)
        .frame(maxWidth: .infinity)

    }.scrollPosition($position).defaultScrollAnchor(.bottom, for: .initialOffset)
      .onScrollGeometryChange(for: Viewport.self) { g in
        Viewport(
          y: g.visibleRect.minY, end: max(0, g.contentSize.height - g.containerSize.height),
          bottom: g.visibleRect.maxY >= g.contentSize.height - 12)
      } action: { old, new in
        if old.end != new.end {
          let target = following && selections.isEmpty ? new.end : min(old.y, new.end)
          if abs(new.y - target) > 1 { position.scrollTo(y: target) }
        } else {
          following = new.bottom
          if new.bottom && selections.isEmpty { unseen.removeAll() }
        }
      }.onChange(of: captions) { old, new in
        if !following || !selections.isEmpty {
          unseen.formIntersection(new.turns.map(\.id))
          for t in new.turns where !t.text.isEmpty && !old.turns.contains(t) { unseen.insert(t.id) }
        }
      }.onChange(of: selections) { _, latest in
        if latest.isEmpty && following { unseen.removeAll() }
      }.overlay(alignment: .bottom) {
        if !unseen.isEmpty {
          Button("Jump to latest · \(unseen.count)") {
            following = true
            unseen.removeAll()
            position.scrollTo(edge: .bottom)
          }.padding(8)
        }
      }
  }
}

// Non-editable, selectable text; never route captions to the dictation delivery path.
private struct Selectable: NSViewRepresentable {
  var text: String
  var zoom: CGFloat
  var selected: (Bool) -> Void
  class Coordinator: NSObject, NSTextViewDelegate {
    var notify: (Bool) -> Void
    init(_ notify: @escaping (Bool) -> Void) { self.notify = notify }
    func textViewDidChangeSelection(_ notification: Notification) {
      guard let view = notification.object as? NSTextView else { return }
      let value = view.selectedRange().length > 0
      DispatchQueue.main.async { self.notify(value) }
    }
  }
  func makeCoordinator() -> Coordinator { Coordinator(selected) }
  func makeNSView(context: Context) -> NSTextView {
    let view = NSTextView()
    view.isEditable = false
    view.isSelectable = true
    view.drawsBackground = false
    view.textContainer?.lineFragmentPadding = 0
    view.delegate = context.coordinator
    return view
  }
  func updateNSView(_ view: NSTextView, context: Context) {
    guard view.string != text || view.font?.pointSize != 16 * zoom else { return }
    let selection = view.selectedRange()
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineSpacing = 4 * zoom
    view.textStorage?.setAttributedString(
      NSAttributedString(
        string: text,
        attributes: [
          .font: NSFont.systemFont(ofSize: 16 * zoom), .foregroundColor: NSColor.white,
          .paragraphStyle: paragraph,
        ]))
    if selection.length > 0 && NSMaxRange(selection) <= text.utf16.count {
      view.setSelectedRange(selection)
    }
  }
  func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSTextView, context: Context) -> CGSize? {
    guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
    let rect = nsView.attributedString().boundingRect(
      with: NSSize(width: width, height: .greatestFiniteMagnitude),
      options: [.usesLineFragmentOrigin, .usesFontLeading])
    return CGSize(width: width, height: ceil(rect.height) + 4)
  }
}
