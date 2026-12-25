import SwiftUI

extension Agent {
  func renderConversation() {
    guard Desk.fixture else { return }
    NSApp.setActivationPolicy(.accessory)
    NSApp.finishLaunching()
    installMenu()
    let w = makeConversation()
    w.title = "VoiceDesk — Offline fixture"
    w.makeKeyAndOrderFront(nil)
    conversation = w
    let path = "docs/design/evidence/v2-final/"
    try! FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
    func views(_ root: NSView) -> [NSView] {
      [root] + root.subviews.flatMap { views($0) }
    }
    var jump: AXUIElement?
    func snapshot(_ name: String) {
      let host = w.contentView!
      RunLoop.main.run(until: Date().addingTimeInterval(0.12))
      host.layoutSubtreeIfNeeded()
      let bounds = host.bounds
      print(name, w.frame, bounds)
      jump = nil
      if let text = views(host).compactMap({ $0 as? NSTextView }).first {
        print("text x/width", text.convert(text.bounds, to: host).minX, text.bounds.width)
      }
      guard let rep = host.bitmapImageRepForCachingDisplay(in: bounds) else { return }
      host.cacheDisplay(in: bounds, to: rep)
      try! rep.representation(using: .png, properties: [:])!.write(
        to: URL(filePath: path + name + ".png"))
      func read(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        var result: CFTypeRef?
        AXUIElementCopyAttributeValue(element, key as CFString, &result)
        return result
      }
      func roles(_ element: AXUIElement, depth: Int = 0) {
        guard depth < 14 else { return }
        if let role = read(element, kAXRoleAttribute) as? String,
          role == "AXGroup" || role == "AXButton" || role == "AXStaticText" || role == "AXHeading"
            || role == "AXTextArea"
        {
          let title =
            read(element, kAXTitleAttribute) as? String ?? read(element, kAXDescriptionAttribute)
            as? String ?? ""
          if role == "AXButton", title.hasPrefix("Jump to latest") { jump = element }
          var size = CGSize.zero
          if let value = read(element, kAXSizeAttribute) {
            AXValueGetValue(value as! AXValue, .cgSize, &size)
          }
          if role == "AXStaticText" || role == "AXGroup" {
            let label = title.isEmpty ? (read(element, kAXValueAttribute) as? String ?? "") : title
            if label.hasPrefix("You:") || label.hasPrefix("Gemini:") {
              print(role, label.prefix(7), "caption label present")
            }
          } else if !title.isEmpty || role == "AXTextArea" {
            print(
              role, title.prefix(40), size, read(element, kAXEnabledAttribute) as? Bool ?? false)
          }
        }
        for child in read(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
          roles(child, depth: depth + 1)
        }
      }
      let app = AXUIElementCreateApplication(getpid())
      for window in read(app, kAXWindowsAttribute) as? [AXUIElement] ?? [] { roles(window) }
    }
    d.fixtureKey(.empty)
    snapshot("setup")
    d.fixtureKey(.saved)
    snapshot("ready")
    let frame = w.frame
    d.requestStart()
    snapshot("disclosure")
    func key(_ text: String, code: UInt16, flags: NSEvent.ModifierFlags = []) -> NSEvent {
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
        windowNumber: w.windowNumber, context: nil, characters: text,
        charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)!
    }
    w.sendEvent(key("\u{1B}", code: 53))
    RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    print("Escape cancelled disclosure", !d.disclosure)
    d.disclosure = false
    d.show(.authorizing, "Getting secure access…")
    snapshot("authorizing")
    d.show(.connecting, "Connecting…")
    snapshot("connecting")
    w.sendEvent(key("\u{1B}", code: 53))
    print("Escape cancelled connecting", !d.phase.cloud)
    d.outcome = ""
    d.lastDuration = ""
    d.level = 0.48
    d.meter.total = 134
    d.show(.live, "Listening · Speak anytime")
    snapshot("waiting")
    w.sendEvent(key("\u{1B}", code: 53))
    print("Escape preserved live", d.phase == .live)
    var wire = Wire()
    _ = try! wire.accept(Data(#"{"event_type":"interaction.connected"}"#.utf8))
    func part(_ id: String, _ source: String, _ text: String, partial: Bool = false) {
      for kind in partial ? ["start", "delta"] : ["start", "delta", "stop"] {
        let data = try! JSONSerialization.data(withJSONObject: [
          "event_type": "output.transcript." + kind, "source": source, "transcript_id": id,
          "text": text, "transcription_type": partial ? "interim" : "final",
        ])
        if case .caption(let event) = try! wire.accept(data) { d.receive(event, epoch: d.epoch) }
      }
    }
    part("1", "user", "Synthetic caption • offline layout check")
    part(
      "2", "model",
      "Synthetic response • testing line wrapping, selection and speaker labels without a live connection.",
      partial: true)
    d.title = "Gemini is speaking · You can interrupt"
    snapshot("live")
    d.lost()
    snapshot("lost")
    d.show(.expired, "Conversation access expired.")
    snapshot("expired")
    d.captions.reconnect()
    d.show(.live, "Listening · Speak anytime")
    snapshot("reconnected")
    d.end()
    snapshot("ended")
    precondition(w.frame == frame)
    let handled = NSApp.mainMenu?.performKeyEquivalent(with: key(",", code: 43, flags: .command))
    print("Command-comma", handled == true, window?.isVisible == true)
    window?.close()
    precondition(w.frame == frame)
    print("Settings layout/close stable", frame)
    w.close()
    precondition(d.captions.turns.isEmpty && w.frame == frame)
    openConversation()
    print("Reopen stable", w.isVisible && w.frame == frame && w === conversation)
    d.outcome = String(repeating: PersonalError.access.rawValue + " ", count: 5)
    snapshot("long-error")
    precondition(w.frame == frame)
    d.outcome = ""
    d.show(.idle, "")
    w.setContentSize(NSSize(width: 440, height: 420))
    snapshot("compact")
    d.outcome = String(repeating: PersonalError.access.rawValue + " ", count: 5)
    snapshot("error")
    print("Long error frame", w.frame)
    d.outcome = ""
    d.show(.live, "Listening · Speak anytime")
    d.level = 0.42
    func replace<V: View>(_ view: V) {
      let host = NSHostingView(rootView: view)
      host.sizingOptions = []
      w.contentView = host
    }
    replace(Conversation(d: d, captionsSupported: false))
    snapshot("unavailable")
    w.setContentSize(NSSize(width: 1000, height: 800))
    replace(Conversation(d: d))
    for i in 3...10 {
      part(
        String(i), i % 2 == 0 ? "model" : "user",
        String(repeating: "Synthetic text for layout. ", count: 10))
    }
    snapshot("wide")
    func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.25)) }
    func bottom(_ scroll: NSScrollView) {
      scroll.contentView.scroll(
        to: NSPoint(
          x: 0,
          y: max(
            0,
            (scroll.documentView?.frame.height ?? 0) - scroll.contentSize.height)))
      scroll.reflectScrolledClipView(scroll.contentView)
      settle()
    }
    if let text = views(w.contentView!).compactMap({ $0 as? NSTextView }).first,
      let scroll = text.enclosingScrollView
    {
      func measure(_ name: String) {
        print(
          name, "y", scroll.documentVisibleRect.minY,
          "bottom gap", (scroll.documentView?.frame.height ?? 0) - scroll.documentVisibleRect.maxY,
          "selection", text.selectedRange(), "first responder", w.firstResponder === text)
      }
      measure("initial")
      part("11", "model", "Synthetic incoming caption.")
      settle()
      measure("following")
      scroll.contentView.scroll(to: NSPoint(x: 0, y: 80))
      scroll.reflectScrolledClipView(scroll.contentView)
      settle()
      w.makeFirstResponder(text)
      text.setSelectedRange(NSRange(location: 0, length: 9))
      settle()
      measure("before append")
      part("12", "user", "Another synthetic caption.")
      snapshot("selected")
      measure("after append")
      if let jump {
        print("Jump press", AXUIElementPerformAction(jump, kAXPressAction as CFString).rawValue)
        settle()
        measure("after jump")
        snapshot("jumped")
        text.setSelectedRange(NSRange(location: 0, length: 0))
        settle()
        part("13", "model", "Synthetic resumed follow.")
        settle()
        measure("resumed")
      }
    }
    w.setContentSize(NSSize(width: 440, height: 420))
    snapshot("compact-live")
    d.show(.lost, "Connection lost. Audio stopped.")
    snapshot("compact-lost")
    d.show(.expired, "Conversation access expired.")
    snapshot("compact-expired")
    d.show(.live, "Listening · Speak anytime")
    replace(Conversation(d: d, stress: 2))
    snapshot("compact-stress")
    if let outer = views(w.contentView!).compactMap({ $0 as? NSScrollView }).first {
      bottom(outer)
      snapshot("compact-stress-footer")
    }
    w.setContentSize(NSSize(width: 1000, height: 800))
    replace(Conversation(d: d, reducedFixture: true))
    snapshot("reduced")
    replace(Conversation(d: d, stress: 2))
    snapshot("stress")
  }
}
