import AVFoundation
import Carbon
import Speech
import SwiftUI

enum Page: String, CaseIterable {
  case welcome = "Welcome"
  case general = "General"
  case dictation = "Dictation"
  case conversation = "Conversation"
  case shortcuts = "Shortcuts"
  case privacy = "Privacy"
}
enum Phase: Equatable {
  case idle, preparing, dictating, finishing, copy, authorizing, connecting, live, lost, expired,
    test, notice, retry
  var cloud: Bool { [.authorizing, .connecting, .live, .lost, .expired].contains(self) }
  var local: Bool { [.preparing, .dictating, .finishing, .copy].contains(self) }
  var free: Bool { self == .idle || self == .notice || self == .retry }
}
@MainActor final class Desk: ObservableObject {
  @Published var captions = Captions()
  @Published var disclosure = false
  @Published var outcome = ""
  @Published var lastDuration = ""
  var presentConversation: () -> Void = {}
  var conversationNotice: Bool { phase == .notice && !outcome.isEmpty && outcome == title }
  var blocked: Bool { phase.local || phase == .retry || phase == .test || checking }
  var readiness: (status: String, action: String, page: Page?) {
    if blocked {
      return (
        phase == .test
          ? "Stop the microphone test before starting a conversation."
          : checking ? "Checking connection…" : "Finish dictation before starting a conversation.",
        "Start talking", nil
      )
    }
    if method == .personal {
      switch keyState {
      case .unknown: return ("Checking Keychain…", "Open Settings", .conversation)
      case .unavailable: return ("Keychain unavailable", "Open Settings", .conversation)
      default: break
      }
    }
    if !configured { return ("Setup needed", "Set up conversation", .conversation) }
    if !draft.isEmpty { return ("Unsaved key in Settings", "Open Settings", .conversation) }
    if mic == .notDetermined { return ("Microphone access needed", "Set up microphone", .general) }
    if mic != .authorized { return ("Microphone unavailable", "Open Settings", .general) }
    return ("Ready", "Start talking", nil)
  }
  func requestStart() {
    guard !blocked, !phase.cloud else { return }
    if let page = readiness.page {
      settings(page)
    } else if shortcutReady {
      start()
    } else {
      disclosure = true
    }
  }
  func receive(_ event: CaptionEvent, epoch token: Int) {
    guard phase == .live, epoch == token else { return }
    captions.accept(event)
  }
  func closeConversation() {
    if phase.cloud { end() }
    disclosure = false
    captions = Captions()
  }
  @Published var phase = Phase.idle
  @Published var page = Page.welcome
  @Published var title = ""
  @Published private(set) var feedback = ""
  @Published var detail = ""
  @Published var shortcutIssue = ""
  @Published var level: Float = 0
  @Published var locale =
    UserDefaults.standard.string(forKey: "locale") ?? Locale.current.identifier
  { didSet { UserDefaults.standard.set(locale, forKey: "locale") } }
  @Published var locales = [String]()
  @Published var asset = "Checking…"
  @Published var downloading = false
  @Published var automatic = UserDefaults.standard.bool(forKey: "automatic") {
    didSet { UserDefaults.standard.set(automatic, forKey: "automatic") }
  }
  static let fixture = CommandLine.arguments.contains("--render-fixtures")
  @Published var origin: String {
    didSet { preferences.set(origin, forKey: "origin") }
  }
  @Published var backendStatus = ""
  @Published var checking = false
  @Published var mic: AVAuthorizationStatus =
    Desk.fixture ? .authorized : AVCaptureDevice.authorizationStatus(for: .audio)
  @Published var trusted = AXIsProcessTrusted()
  @Published var bindings = ["D", "C"]
  var restore: () -> Void = {}
  private let preferences: UserDefaults
  private let store: any PersonalStore
  @Published private(set) var method: Method
  enum KeyState: Equatable {
    case unknown
    case unavailable(PersonalError)
    case empty, saved
  }
  @Published private(set) var keyState = KeyState.unknown
  var saved: Bool { keyState == .saved }
  var canEditKey: Bool { mutable && method == .personal && (saved || keyState == .empty) }
  @Published var keyMessage = ""
  @Published var draft = ""
  @Published var backendDraft = ""
  private var pairing: Task<Void, Never>?
  private var approved: Method?
  var mutable: Bool { phase.free && !checking }
  var configured: Bool { method == .personal ? saved : !origin.isEmpty }
  var shortcutReady: Bool { approved == method && configured && draft.isEmpty }

  init(store: any PersonalStore = PersonalStorage.configured, preferences: UserDefaults = .standard)
  {
    self.store = store
    self.preferences = preferences
    origin = Self.fixture ? "" : (preferences.string(forKey: "origin") ?? "")
    method =
      Self.fixture
      ? .personal
      : Method.initial(
        preferences.string(forKey: "method"), origin: preferences.string(forKey: "origin") ?? "")
  }

  func inspectKey() {
    guard method == .personal, !Self.fixture else { return }
    do {
      let present = try store.containsKey()
      if !present {
        approved = nil
        disclosure = false
      }
      if present != saved || !present { keyMessage = "" }
      keyState = present ? .saved : .empty
    } catch {
      approved = nil
      disclosure = false
      draft = ""
      keyMessage = ""
      keyState = .unavailable(error as? PersonalError ?? .keychain)
    }
  }

  func fixtureKey(_ state: KeyState) {
    guard Self.fixture else { return }
    keyState = state
  }

  func discardDrafts() {
    draft = ""
    backendDraft = ""
    pairing?.cancel()
    pairing = nil
    if checking { backendStatus = "" }
    checking = false
  }

  func select(_ next: Method) {
    guard mutable, next != method else { return }
    disclosure = false
    outcome = ""
    lastDuration = ""
    captions = Captions()
    discardDrafts()
    approved = nil
    method = next
    if !Self.fixture { preferences.set(next.rawValue, forKey: "method") }
    keyMessage = ""
    inspectKey()
  }

  func saveKey() {
    guard canEditKey else { return }
    do {
      let key = try PersonalKeychain.normalize(draft)
      if !Self.fixture { try store.save(key) }
      outcome = ""
      lastDuration = ""
      keyState = .saved
      draft = ""
      approved = nil
      keyMessage = ""
    } catch { keyMessage = (error as? PersonalError ?? .keychain).rawValue }
  }

  func removeKey() {
    guard canEditKey, saved else { return }
    do {
      if !Self.fixture { try store.remove() }
      outcome = ""
      lastDuration = ""
      keyState = .empty
      draft = ""
      approved = nil
      keyMessage = ""
    } catch { keyMessage = PersonalError.keychain.rawValue }
  }
  var rebind: (Int, String) -> Void = { _, _ in }
  var display: () -> Void = {}, settings: (Page) -> Void = { _ in }
  var job: Task<Void, Never>?, audio: Audio?, speech: LocalSpeech?, live: Live?
  var delivery = Delivery<Target>()
  var meter = Meter()
  var epoch = 0, held = false, started = 0.0, deadline = Double.infinity
  var now: Double { ProcessInfo.processInfo.systemUptime }
  var billing: String {
    method == .personal
      ? "Billed by Google · Includes connected silence" : "Includes connected silence"
  }
  var timed: String { meter.time(now) + " · " + billing }
  var summary: String {
    meter.time(now) + (method == .personal ? " · Check Google usage for charges" : " connected")
  }
  func show(_ phase: Phase, _ title: String, _ detail: String = "", limit: Double = .infinity) {
    feedback = ""
    self.phase = phase
    self.title = title
    self.detail = detail
    deadline = now + limit
    display()
  }
  func report(_ message: String) {
    feedback = message
    display()
  }
  private func canStartConversation() -> Bool {
    if phase.local { report("Finish dictation before starting a conversation.") }
    return phase.free && phase != .retry
  }
  func reset() {
    disclosure = false
    captions.seal()
    epoch += 1
    held = false
    meter.stop(now)
    audio?.stop()
    audio = nil
    level = 0
    job?.cancel()
    job = nil
    speech?.cancel()
    speech = nil
    live?.close()
    live = nil
    delivery = Delivery()
  }
  func dictationFailed(_ message: String) {
    reset()
    show(.retry, message, "Try Again starts a new recording.")
  }
  func end(_ message: String = "") {
    let cloud = phase.cloud
    reset()
    if cloud {
      outcome = message.isEmpty ? "Conversation ended" : message
      lastDuration = summary
    }
    if !message.isEmpty {
      show(.notice, message, cloud ? summary : "", limit: 4)
    } else if cloud {
      show(.notice, "Conversation ended", summary, limit: 3)
    } else {
      show(.idle, "")
    }
  }
  func interrupt() {
    if phase.cloud { outcome = "Conversation stopped" }
    captions = Captions()
    lastDuration = ""
    reset()
    show(.idle, "")
  }
  func refresh() {
    guard !Self.fixture else { return }
    mic = AVCaptureDevice.authorizationStatus(for: .audio)
    trusted = AXIsProcessTrusted()
  }
  func checkAssets() async {
    guard !downloading else { return }
    let list = await SpeechTranscriber.supportedLocales.map { $0.identifier }.sorted()
    locales = list
    let selected = locale
    guard SpeechTranscriber.isAvailable,
      let l = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: selected))
    else {
      asset = "Unsupported • Choose another language"
      return
    }
    let ready = await LocalSpeech.installed(l)
    if selected == locale && !downloading {
      asset = ready ? "Ready · " + l.identifier : "Download required"
    }
  }
  func download() async {
    guard !downloading, phase.free else { return }
    downloading = true
    asset = "Downloading…"
    defer { downloading = false }
    do {
      guard
        let l = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: locale))
      else { throw Failure.assets }
      let module = SpeechTranscriber(locale: l, preset: .transcription)
      if let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
        try await request.downloadAndInstall()
      }
      asset = await LocalSpeech.installed(l) ? "Ready · " + l.identifier : "Retry download"
    } catch { asset = "Retry download" }
  }
  func pair(_ address: String) {
    guard mutable, method == .backend, origin.isEmpty, !Self.fixture else { return }
    let key = backendDraft
    backendDraft = ""
    guard Backend.accepts(key) else {
      backendStatus = "Use a VoiceDesk credential only. Nothing was sent."
      return
    }
    checking = true
    backendStatus = "Checking…"
    pairing = Task {
      defer {
        if !Task.isCancelled {
          checking = false
          pairing = nil
        }
      }
      do {
        let backend = try Backend(address)
        try await backend.pair(key)
        origin = backend.origin
        backendStatus = "Connected"
      } catch {
        if !Task.isCancelled {
          backendStatus = "Couldn’t connect. Check your access and try again."
        }
      }
    }
  }
  func disconnect() {
    guard mutable, method == .backend, !Self.fixture else { return }
    do {
      try Backend(origin).forget()
      approved = nil
      origin = ""
      backendStatus = ""
    } catch { backendStatus = "Couldn’t remove Keychain item. Try again." }
  }
  func permitted(_ destination: Page) -> Bool {
    refresh()
    if mic != .authorized {
      settings(destination)
      return false
    }
    return true
  }
  func tick() {
    guard phase != .idle else { return }
    if phase == .retry { return }
    if phase == .notice {
      if now >= deadline { show(.idle, "") }
      return
    }
    if phase != .copy && AVCaptureDevice.authorizationStatus(for: .audio) != .authorized {
      refresh()
      if phase.local {
        dictationFailed("Microphone unavailable")
      } else {
        end("Microphone unavailable")
      }
      return
    }
    if phase.local {
      let hadTarget = delivery.original != nil
      if !delivery.observe(Target.current(full: delivery.original != nil)) {
        end("Dictation is unavailable in secure fields.")
        return
      }
      if hadTarget && !AXIsProcessTrusted() {
        dictationFailed("Accessibility access revoked")
        return
      }
      if held
        && !CGEventSource.flagsState(.combinedSessionState).isSuperset(of: [
          .maskControl, .maskShift,
        ])
      {
        release()
        return
      }
    }
    if now >= deadline {
      switch phase {
      case .dictating: finish()
      case .connecting, .authorizing: lost()
      case .test: end()
      case .preparing, .finishing: dictationFailed("Operation timed out")
      default: end("Operation timed out")
      }
      return
    }
    if let audio { level = audio.level }
    let previousTitle = title
    let previousLength = detail.count
    if phase == .dictating {
      detail =
        now - started >= 110
        ? "Finishing at 2:00 · " + String(Int(ceil(deadline - now))) + "s"
        : (held ? "Release" : "Finish") + (delivery.original == nil ? " to review" : " to insert")
    }
    if phase == .live {
      title =
        (audio?.budget.frames ?? 0) > 0
        ? "Gemini is speaking · You can interrupt" : "Listening · Speak anytime"
      detail = timed
    }
    // Refit for wrapping changes, not every meter sample or monospaced tick.
    if title != previousTitle || detail.count != previousLength { display() }
  }
  func test() {
    guard phase.free, permitted(.general) else { return }
    reset()
    show(.test, "Testing microphone", "Stops after 15 seconds", limit: 15)
    let engine = Audio()
    audio = engine
    do {
      try engine.start(
        format: Audio.input, live: false, consume: { _ in },
        fail: { [weak self] in self?.end("Audio stopped") })
    } catch { end("Microphone unavailable") }
  }
  func retryDictation() {
    guard phase == .retry else { return }
    dictate(hold: false)
  }
  func dictate(hold: Bool) {
    if phase.cloud {
      report("End conversation before dictating.")
      return
    }
    guard phase.free, !downloading, permitted(.dictation) else { return }
    reset()
    let focus = Target.current(full: automatic)
    if case .secure = focus {
      end("Dictation is unavailable in secure fields.")
      return
    }
    if case .field(let t) = focus { delivery.original = t }
    held = hold
    show(.preparing, "Preparing microphone…", limit: 15)
    let token = epoch
    job = Task { [self] in
      do {
        guard SpeechTranscriber.isAvailable,
          let l = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: locale)),
          await LocalSpeech.installed(l)
        else { throw Failure.assets }
        try Task.checkCancellation()
        let local = LocalSpeech(l)
        speech = local
        let fail = { [weak self] in
          if let self, self.epoch == token { self.dictationFailed("Couldn’t finish dictation.") }
        }
        let format = try await local.prepare(failure: fail)
        try Task.checkCancellation()
        guard delivery.observe(Target.current(full: delivery.original != nil)) else {
          end("Dictation is unavailable in secure fields.")
          return
        }
        let engine = Audio()
        audio = engine
        try engine.start(format: format, live: false, consume: local.push, fail: fail)
        started = now
        show(.dictating, "Dictating", hold ? "Release to finish" : "Choose Finish", limit: 120)
      } catch {
        guard epoch == token else { return }
        if case Failure.assets = error {
          dictationFailed("Check language and speech assets")
          settings(.dictation)
        } else {
          dictationFailed("Couldn’t start dictation.")
        }
      }
    }
  }
  func release() {
    if held {
      held = false
      if phase == .preparing { end() } else { finish() }
    }
  }
  func finish() {
    guard phase == .dictating, let speech else { return }
    held = false
    do { try audio?.drain?() } catch {
      dictationFailed("Audio stopped")
      return
    }
    audio?.stop()
    audio = nil
    level = 0
    show(.finishing, "Finishing dictation…", limit: 15)
    let token = epoch
    job = Task {
      do {
        let text = try await speech.finish()
        guard epoch == token, phase == .finishing else { return }
        self.speech = nil
        job = nil
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
          dictationFailed("Microphone unavailable")
          return
        }
        let result = delivery.finish(text, focus: Target.current(full: delivery.original != nil)) {
          t, s in t.insert(s)
        }
        switch result {
        case .inserted:
          reset()
          show(.notice, "Inserted", limit: 1.2)
        case .empty:
          reset()
          show(.notice, "No speech detected.", limit: 2)
        case .discard: end("Dictation is unavailable in secure fields.")
        case .ready, .uncertain:
          guard delivery.observe(Target.current(full: false)) else {
            end("Dictation is unavailable in secure fields.")
            return
          }
          show(
            .copy, "Your text is ready.",
            result == .uncertain
              ? "Insertion couldn’t be confirmed. Check the field before copying."
              : "Copy replaces the clipboard.")
        case .ignored: end()
        }
      } catch { if epoch == token { dictationFailed("Couldn’t finish dictation.") } }
    }
  }
  func copy() {
    guard phase == .copy else { return }
    let didCopy = delivery.copy(focus: Target.current(full: false)) { text in
      let board = NSPasteboard.general
      board.clearContents()
      return board.setString(text, forType: .string)
    }
    if didCopy {
      reset()
      show(.notice, "Copied", limit: 1.2)
    } else if delivery.pending == nil {
      end("Dictation is unavailable in secure fields.")
    } else {
      report("Couldn’t copy. Try again.")
    }
  }
  func converse() {
    if phase.cloud {
      end()
      return
    }
    guard canStartConversation() else { return }
    presentConversation()
    requestStart()
  }
  func start(reconnect: Bool = false) {
    guard reconnect ? phase == .lost : canStartConversation(), !checking, configured,
      draft.isEmpty, !Self.fixture, permitted(.conversation)
    else { return }
    let provider: any Issuer
    switch method {
    case .personal:
      provider = GoogleIssuer(store: store)
      keyMessage = ""
    case .backend:
      guard let backend = try? Backend(origin) else { return }
      provider = backend
    }
    reset()
    outcome = ""
    lastDuration = ""
    if !reconnect {
      captions = Captions()
      meter = Meter()
      approved = method
    }
    show(.authorizing, "Getting secure access…", billing, limit: 20)
    let token = epoch
    job = Task { [self] in
      do {
        let ticket = try await provider.issue()
        try Task.checkCancellation()
        let stream = Live()
        live = stream
        show(.connecting, "Connecting…", billing, limit: 15)
        let fail = { [weak self] in if let self, self.epoch == token { self.lost() } }
        try await stream.open(ticket, onFailure: fail)
        while !Task.isCancelled {
          let event = try await stream.next()
          try Task.checkCancellation()
          switch event {
          case .connected:
            if method == .personal { keyMessage = "Connected successfully this launch." }
            meter.connect(now)
            let engine = Audio()
            audio = engine
            try engine.start(format: Audio.input, live: true, consume: stream.push, fail: fail)
            if reconnect { captions.reconnect() }
            show(.live, "Listening · Speak anytime", timed)
          case .caption(let event): receive(event, epoch: token)
          case .audio(let data): try audio?.play(data)
          case .end:
            end()
            return
          case .skip: break
          }
        }
      } catch {
        guard token == epoch else { return }
        if let issue = error as? PersonalError {
          personalFailure(issue)
        } else if case Failure.auth = error, method == .personal {
          personalFailure(.access)
        } else if case Failure.auth = error {
          reset()
          show(.expired, "Conversation access expired.", summary)
        } else if case Failure.audio = error {
          end("Audio stopped. Check your device.")
        } else {
          lost()
        }
      }
    }
  }
  private func personalFailure(_ issue: PersonalError) {
    reset()
    approved = nil
    outcome = issue.rawValue
    lastDuration = meter.total > 0 ? summary : ""
    keyMessage = issue.rawValue
    show(.notice, issue.rawValue, meter.total > 0 ? summary : "", limit: 7)
  }
  func lost() {
    reset()
    show(.lost, "Connection lost. Audio stopped.", summary + " · Context may reset")
  }
}
