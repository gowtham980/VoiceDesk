import Carbon
import SwiftUI

struct Keys {
  static let codes: [UInt32] = [
    0, 11, 8, 2, 14, 3, 5, 4, 34, 38, 40, 37, 46, 45, 31, 35, 12, 15, 1, 17, 32, 9, 13, 7, 16, 6,
  ]
  var down = Set<Int>()
  mutating func accept(_ key: Int, pressed: Bool) -> Bool {
    if pressed { return down.insert(key).inserted }
    return down.remove(key) != nil
  }
}
final class ConversationWindow: NSWindow {
  weak var desk: Desk?
  override func sendEvent(_ event: NSEvent) {
    if event.type == .keyDown, event.keyCode == 53,
      event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
      attachedSheet == nil, let desk
    {
      if desk.disclosure {
        desk.disclosure = false
        return
      }
      if desk.phase == .authorizing || desk.phase == .connecting {
        desk.end()
        return
      }
    }
    super.sendEvent(event)
  }
}
final class Overlay: NSPanel {
  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }
}
struct Announcements {
  private var previous: String?
  @MainActor mutating func next(_ d: Desk) -> String? {
    let message: String
    switch d.phase {
    case .idle:
      previous = nil
      return nil
    case _ where !d.feedback.isEmpty: message = d.feedback
    case .live: message = "Conversation connected"
    case .copy: message = d.title + " " + d.detail
    default: message = d.title
    }
    guard message != previous else { return nil }
    previous = message
    return message
  }
}
@main @MainActor
final class Agent: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
  static let shared = Agent()
  static func main() {
    #if LOCAL_LOGIN_KEYCHAIN
      if CommandLine.arguments.contains("--check-local-keychain") {
        do {
          try LoginKeychain.check()
          print("Login Keychain: scoped ACL and disposable CRUD passed.")
          return
        } catch {
          print("Login Keychain check failed: \(error)")
          exit(1)
        }
      }
    #endif
    if CommandLine.arguments.contains("--check-protected-signing") {
      do {
        _ = try PersonalKeychain.signedGroup()
        print("Protected signing gate passed; no Keychain item operations performed.")
        return
      } catch {
        print("Protected signing gate failed; personal keys disabled.")
        exit(1)
      }
    }
    let app = NSApplication.shared
    if CommandLine.arguments.contains("--render-fixtures") {
      shared.render()
      return
    }
    app.setActivationPolicy(.accessory)
    app.delegate = shared
    app.run()
  }
  let d = Desk()
  var item: NSStatusItem!
  var keys = Keys()
  var announcements = Announcements()
  var refs = [EventHotKeyRef?](repeating: nil, count: 2)
  var conversation: NSWindow?
  var window: NSWindow?
  var anchor: NSScreen?
  lazy var hud = Overlay(
    contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
    defer: false)
  lazy var content = NSHostingView(rootView: HUD(d: d))
  func applicationDidFinishLaunching(_ notification: Notification) {
    hud.hidesOnDeactivate = false
    hud.isFloatingPanel = true
    hud.level = .floating
    hud.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
    hud.isOpaque = false
    hud.backgroundColor = .clear
    hud.hasShadow = true
    hud.contentView = content
    item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    let menu = NSMenu()
    menu.delegate = self
    item.menu = menu
    installMenu()
    d.display = { self.update() }
    d.presentConversation = { self.openConversation() }
    d.settings = { self.open($0) }
    d.rebind = { self.bind($0, $1) }
    d.restore = { self.defaults() }
    update()
    let center = NSWorkspace.shared.notificationCenter
    for name in [
      NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
      NSWorkspace.sessionDidResignActiveNotification,
    ] {
      center.addObserver(self, selector: #selector(suspend), name: name, object: nil)
    }
    DistributedNotificationCenter.default().addObserver(
      self, selector: #selector(suspend), name: Notification.Name("com.apple.screenIsLocked"),
      object: nil)
    let timer = Timer(timeInterval: 0.1, repeats: true) { _ in
      MainActor.assumeIsolated { Agent.shared.d.tick() }
    }
    RunLoop.main.add(timer, forMode: .common)
    var events = [kEventHotKeyPressed, kEventHotKeyReleased].map {
      EventTypeSpec(eventClass: UInt32(kEventClassKeyboard), eventKind: UInt32($0))
    }
    let status = InstallEventHandler(
      GetApplicationEventTarget(),
      { _, event, _ in
        guard let event else { return OSStatus(eventNotHandledErr) }
        var id = EventHotKeyID()
        guard
          GetEventParameter(
            event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
            MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr, id.signature == 0x5644_534b
        else { return OSStatus(eventNotHandledErr) }
        MainActor.assumeIsolated {
          Agent.shared.key(Int(id.id), GetEventKind(event) == UInt32(kEventHotKeyPressed))
        }
        return noErr
      }, 2, &events, nil, nil)
    if status == noErr {
      let saved = UserDefaults.standard.stringArray(forKey: "bindings")
      if let saved, saved.count == 2 { d.bindings = saved }
      for i in 0..<2 { bind(i, d.bindings[i]) }
    } else {
      d.shortcutIssue = "Shortcuts unavailable. Use the menu."
    }
    d.inspectKey()
    update()
    openConversation()
  }
  func installMenu() {
    let edit = NSMenu()
    for (i, name) in ["Cut", "Copy", "Paste", "Select All"].enumerated() {
      edit.addItem(
        withTitle: name,
        action: [
          #selector(NSText.cut(_:)), #selector(NSText.copy(_:)), #selector(NSText.paste(_:)),
          #selector(NSText.selectAll(_:)),
        ][i], keyEquivalent: ["x", "c", "v", "a"][i])
    }
    let bar = NSMenu()
    let appMenu = NSMenu()
    appMenu.addItem(withTitle: "Settings…", action: #selector(settings), keyEquivalent: ",")
      .target = self
    appMenu.addItem(
      withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
    appMenu.addItem(withTitle: "Quit VoiceDesk", action: #selector(quit), keyEquivalent: "q")
      .target = self
    bar.addItem(withTitle: "VoiceDesk", action: nil, keyEquivalent: "").submenu = appMenu
    bar.addItem(withTitle: "Edit", action: nil, keyEquivalent: "").submenu = edit
    NSApp.mainMenu = bar
  }
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows _: Bool) -> Bool {
    openConversation()
    return false
  }
  func makeConversation() -> NSWindow {
    let w = ConversationWindow(
      contentRect: NSRect(x: 0, y: 0, width: 680, height: 720),
      styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false
    )
    w.desk = d
    w.title = "VoiceDesk"
    w.appearance = NSAppearance(named: .darkAqua)
    w.isReleasedWhenClosed = false
    let host = NSHostingView(rootView: Conversation(d: d))
    host.sizingOptions = []
    w.contentView = host
    w.delegate = self
    w.contentMinSize = NSSize(width: 440, height: 420)
    if !Desk.fixture {
      if !w.setFrameUsingName("VoiceDeskConversation") { w.center() }
      w.setFrameAutosaveName("VoiceDeskConversation")
      clamp(w)
    }
    return w
  }
  private func clamp(_ w: NSWindow) {
    guard !w.isMiniaturized, !w.styleMask.contains(.fullScreen),
      let area = (w.screen ?? NSScreen.main)?.visibleFrame
    else { return }
    var f = w.frame
    f.size.width = min(f.width, area.width)
    f.size.height = min(f.height, area.height)
    f.origin.x = min(max(area.minX, f.minX), area.maxX - f.width)
    f.origin.y = min(max(area.minY, f.minY), area.maxY - f.height)
    if f != w.frame { w.setFrame(f, display: true) }
  }
  @objc func openConversation() {
    guard !d.phase.local else { return }
    if conversation == nil { conversation = makeConversation() }
    if let conversation { showSettingsWindow(conversation) }
  }
  func defaults() {
    // Move a swapped binding via a free slot without removing a working shortcut first.
    if d.bindings == ["C", "D"] {
      for l in "ABEFGHIJKLMNOPQRSTUVWXYZ" {
        bind(0, String(l))
        if d.bindings[0] != "C" { break }
      }
    }
    if d.bindings[1] == "D" { bind(1, "C") }
    bind(0, "D")
    bind(1, "C")
  }
  func bind(_ i: Int, _ letter: String) {
    if letter == d.bindings[i], refs[i] != nil { return }
    guard let index = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ").map(String.init).firstIndex(of: letter),
      letter != d.bindings[1 - i]
    else {
      d.shortcutIssue = "Choose a different shortcut."
      return
    }
    var ref: EventHotKeyRef?
    guard
      RegisterEventHotKey(
        Keys.codes[index], UInt32(controlKey | shiftKey),
        EventHotKeyID(signature: 0x5644_534b, id: UInt32(i)), GetApplicationEventTarget(), 0, &ref)
        == noErr
    else {
      d.shortcutIssue = "⌃⇧" + letter + " is already in use. Choose another shortcut."
      return
    }
    if let old = refs[i] { UnregisterEventHotKey(old) }
    refs[i] = ref
    d.bindings[i] = letter
    keys.down.remove(i)
    UserDefaults.standard.set(d.bindings, forKey: "bindings")
    if !refs.contains(where: { $0 == nil }) { d.shortcutIssue = "" }
  }
  func key(_ i: Int, _ down: Bool) {
    guard keys.accept(i, pressed: down) else { return }
    if i == 0 {
      if down { d.dictate(hold: true) } else { d.release() }
    } else if down {
      d.converse()
    }
  }
  @objc func suspend() {
    keys.down.removeAll()
    d.interrupt()
  }
  func applicationWillTerminate(_ notification: Notification) { d.interrupt() }
  func applicationDidBecomeActive(_ notification: Notification) { d.refresh() }
  func applicationDidChangeScreenParameters(_ notification: Notification) {
    anchor = nil
    if let conversation { clamp(conversation) }
    update()
  }
  func windowWillClose(_ notification: Notification) {
    if notification.object as? NSWindow === conversation {
      d.closeConversation()
    } else {
      d.discardDrafts()
      window = nil
    }
  }
  func open(_ page: Page) {
    d.disclosure = false
    d.page = page
    d.refresh()
    if window == nil {
      let w = NSWindow(contentViewController: NSHostingController(rootView: Preferences(d: d)))
      w.title = "VoiceDesk Settings"
      w.styleMask = [.titled, .closable, .miniaturizable, .resizable]
      w.setContentSize(NSSize(width: 560, height: 620))
      w.isReleasedWhenClosed = false
      w.delegate = self
      w.center()
      window = w
    }
    if let window { showSettingsWindow(window) }
  }
  private func showSettingsWindow(_ window: NSWindow) {
    if !Desk.fixture { NSApp.activate(ignoringOtherApps: true) }
    if window.isMiniaturized { window.deminiaturize(nil) }
    window.makeKeyAndOrderFront(nil)
  }
  func update() {
    let active = d.phase != .idle
    let announcement = announcements.next(d)
    let label =
      "VoiceDesk, "
      + (d.phase == .live ? "conversation connected" : active ? d.title : d.readiness.status)
    let icon = NSImage(size: NSSize(width: 20, height: 18), flipped: false) {
      [
        live = d.phase.cloud,
        capture = d.phase == .live || d.phase == .dictating || d.phase == .test
      ] _ in
      NSColor.black.setFill()
      for (i, h) in (live ? [10, 6, 12] : [7, 15, 10]).enumerated() {
        NSBezierPath(
          roundedRect: NSRect(x: 2 + i * 5, y: (18 - h) / 2, width: 3, height: h), xRadius: 1.5,
          yRadius: 1.5
        ).fill()
      }
      if capture { NSBezierPath(ovalIn: NSRect(x: 15, y: 13, width: 4, height: 4)).fill() }
      return true
    }
    icon.isTemplate = true
    item.button?.image = icon
    item.button?.setAccessibilityLabel(label)
    item.button?.toolTip = label
    if d.phase.cloud || d.conversationNotice {
      hud.orderOut(nil)
      anchor = nil
      if let announcement, let target = conversation ?? item.button?.window {
        NSAccessibility.post(
          element: target, notification: .announcementRequested,
          userInfo: [
            .announcement: announcement, .priority: NSAccessibilityPriorityLevel.medium.rawValue,
          ])
      }
      return
    }
    guard active else {
      hud.orderOut(nil)
      anchor = nil
      return
    }
    if anchor == nil, let window = d.delivery.original?.window { anchor = Target.screen(window) }
    if anchor == nil {
      anchor = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
    }
    if let f = anchor?.visibleFrame {
      content.layoutSubtreeIfNeeded()
      let size = content.fittingSize
      hud.setFrame(
        NSRect(x: f.midX - size.width / 2, y: f.minY + 32, width: size.width, height: size.height),
        display: true)
      hud.orderFrontRegardless()
    }
    guard let announcement else { return }
    NSAccessibility.post(
      element: hud, notification: .announcementRequested,
      userInfo: [
        .announcement: announcement, .priority: NSAccessibilityPriorityLevel.medium.rawValue,
      ])
  }
  func menuNeedsUpdate(_ menu: NSMenu) {
    menu.removeAllItems()
    menu.autoenablesItems = false
    func add(_ title: String, _ action: Selector? = nil, _ key: String = "") {
      let m = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
      m.target = self
      m.isEnabled = action != nil
    }
    add("Open VoiceDesk", d.phase.local ? nil : #selector(openConversation))
    add(d.phase == .idle ? "VoiceDesk — " + d.readiness.status : d.title)
    if !d.feedback.isEmpty { add(d.feedback) }
    if d.phase == .retry {
      add("Try Again", #selector(retry))
      add("Dismiss", #selector(stop))
    }
    if !d.shortcutIssue.isEmpty { add(d.shortcutIssue) }
    menu.addItem(.separator())
    if d.phase == .copy {
      add("Copy", #selector(copyText))
      add("Discard", #selector(stop))
    } else if d.phase.local {
      if d.phase == .dictating { add("Finish Dictation", #selector(finish)) }
      add("Cancel Dictation", #selector(stop))
    } else {
      add("Dictate     Hold ⌃⇧" + d.bindings[0], d.phase.free ? #selector(dictate) : nil)
    }
    if d.phase.cloud {
      if d.phase == .lost { add("Reconnect", #selector(reconnect)) }
      add("End Conversation — " + d.timed, #selector(stop))
    } else {
      add("Start Conversation…     ⌃⇧" + d.bindings[1], !d.blocked ? #selector(talk) : nil)
    }
    if d.phase == .test { add("Stop Test", #selector(stop)) }
    menu.addItem(.separator())
    add("Settings…", #selector(settings), ",")
    add("Quit VoiceDesk", #selector(quit), "q")
  }
  @objc func settings() { open(.general) }
  @objc func quit() { NSApp.terminate(nil) }
  @objc func stop() { d.end() }
  @objc func finish() { d.finish() }
  @objc func copyText() { d.copy() }
  @objc func retry() { d.retryDictation() }
  @objc func dictate() { d.dictate(hold: false) }
  @objc func talk() { d.converse() }
  @objc func reconnect() { d.start(reconnect: true) }
  func render() {
    print(
      "HUD key=\(hud.canBecomeKey) main=\(hud.canBecomeMain) nonactivating=\(hud.styleMask.contains(.nonactivatingPanel))"
    )
    func roles(_ element: Any, depth: Int = 0) {
      guard depth < 10, let ax = element as? NSAccessibilityProtocol else { return }
      if let role = ax.accessibilityRole() {
        print(role.rawValue, ax.accessibilityLabel() ?? ax.accessibilityTitle() ?? "")
      }
      for child in ax.accessibilityChildren() ?? [] { roles(child, depth: depth + 1) }
    }
    func save<V: View>(_ view: V, _ name: String, dark: Bool = false) {
      let host = NSHostingView(rootView: view.environment(\.colorScheme, dark ? .dark : .light))
      host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
      let w = NSWindow(
        contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: .borderless,
        backing: .buffered, defer: false)
      w.contentView = host
      host.layoutSubtreeIfNeeded()
      print(name, host.bounds.size)
      guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
      host.cacheDisplay(in: host.bounds, to: rep)
      roles(w)
      roles(host)
      try? rep.representation(using: .png, properties: [:])?.write(
        to: URL(filePath: "docs/design/evidence/" + name + ".png"))
    }
    if CommandLine.arguments.contains("--conversation") {
      renderConversation()
      return
    }
    save(Preferences(d: d), "welcome")
    d.page = .conversation
    do {
      _ = try PersonalKeychain.signedGroup()
      print("Protected Keychain signing gate: passed")
    } catch {
      print("Protected Keychain signing gate: unavailable (no item operations)")
    }
    d.fixtureKey(.unavailable(.signing))
    save(Preferences(d: d), "personal-unsigned")
    d.fixtureKey(.unavailable(.keychain))
    save(Preferences(d: d), "personal-unavailable", dark: true)
    d.fixtureKey(.empty)
    save(Preferences(d: d), "connection")
    d.draft = "fixture"
    d.saveKey()
    save(Preferences(d: d), "personal-saved", dark: true)
    d.keyMessage = PersonalError.quota.rawValue
    save(Preferences(d: d), "personal-error")
    d.select(.backend)
    save(Preferences(d: d), "backend")
    d.select(.personal)
    d.show(.copy, "Your text is ready.", "Copy replaces the clipboard.")
    save(HUD(d: d), "copy")
    d.show(.live, "Listening · Speak anytime", "02:14 · " + d.billing)
    save(HUD(d: d), "live")
    save(HUD(d: d), "live-dark", dark: true)
    d.report("End conversation before dictating.")
    save(HUD(d: d).font(.title2), "live-busy", dark: true)
    d.meter.total = 134
    d.end()
    save(HUD(d: d), "personal-ended")
    d.dictationFailed("Couldn’t finish dictation. Check your microphone and try again.")
    save(HUD(d: d).font(.title), "retry-large")
    d.show(
      .copy, "Your text is ready.",
      "Insertion couldn’t be confirmed. Check the field before copying.")
    d.report("Couldn’t copy. Try again.")
    save(HUD(d: d).font(.title), "copy-large", dark: true)
    save(Preferences(d: d).frame(width: 440, height: 400), "connection-small", dark: true)
  }
}
