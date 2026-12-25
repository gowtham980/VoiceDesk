import Foundation
import Security
import Testing

@testable import VoiceDesk

// One instance per test. No shared state or parallel writes.
private final class MemoryKey: PersonalStore, @unchecked Sendable {
  var value: String?
  var blocked = false
  var reads = 0
  init(_ value: String? = nil) { self.value = value }
  var lookupError: PersonalError?
  func containsKey() throws -> Bool {
    if let lookupError { throw lookupError }
    return value != nil
  }
  func read() throws -> String {
    reads += 1
    guard let value else { throw PersonalError.keychain }
    return value
  }
  func save(_ key: String) throws {
    guard !blocked else { throw PersonalError.keychain }
    value = key
  }
  func remove() throws {
    guard !blocked else { throw PersonalError.keychain }
    value = nil
  }
}

private func reply(_ request: URLRequest, _ body: String, _ status: Int = 200) -> (
  Data, URLResponse
) {
  (
    Data(body.utf8),
    HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
  )
}

@Test func directExchange() async throws {
  var calls = [URLRequest]()
  let issuer = GoogleIssuer(store: MemoryKey("synthetic-only")) { request in
    calls.append(request)
    return reply(
      request,
      calls.count == 1
        ? #"{"id":"abc-123_4"}"#
        : #"{"auth_token":"short+/=","expires_at":"2099-01-01T00:00:00.000Z"}"#)
  }
  let ticket = try await issuer.issue()
  #expect(ticket.id == "abc-123_4")
  #expect(try ticket.url().absoluteString.hasSuffix("?auth_token=short%2B%2F%3D"))
  let base = "https://generativelanguage.googleapis.com/v1beta/interactions"
  #expect(calls.map { $0.url!.absoluteString } == [base, base + "/abc-123_4/auth_tokens"])
  for request in calls {
    #expect(request.httpMethod == "POST")
    #expect(request.value(forHTTPHeaderField: "x-goog-api-key") == "synthetic-only")
    #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
    #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
  }
  #expect(
    calls.map { String(decoding: $0.httpBody!, as: UTF8.self) } == [
      #"{"model":"gemini-live-duplex-1","store":false}"#, "{}",
    ])
}

@Test func invalidExchange() async {
  for invalid in ["{}", #"{"id":"../unsafe"}"#, #"{"id":""}"#, "raw"] {
    var count = 0
    let issuer = GoogleIssuer(store: MemoryKey("synthetic")) { request in
      count += 1
      return reply(request, invalid)
    }
    await #expect(throws: PersonalError.service) { try await issuer.issue() }
    #expect(count == 1)
  }
  for invalid in [
    "{}", #"{"auth_token":"token","expires_at":"2000-01-01T00:00:00Z"}"#,
    #"{"auth_token":"","expires_at":"2099-01-01T00:00:00Z"}"#,
    #"{"auth_token":"synthetic","expires_at":"2099-01-01T00:00:00Z"}"#,
  ] {
    let issuer = GoogleIssuer(store: MemoryKey("synthetic")) { request in
      reply(request, request.url!.lastPathComponent == "interactions" ? #"{"id":"abc"}"# : invalid)
    }
    await #expect(throws: PersonalError.service) { try await issuer.issue() }
  }
}

@Test func sanitizedFailureNoRetry() async {
  for (code, issue) in [
    302: PersonalError.service, 401: .rejected, 403: .access, 429: .quota, 503: .service,
  ] {
    var count = 0
    let issuer = GoogleIssuer(store: MemoryKey("synthetic")) { request in
      count += 1
      return reply(request, "private response", code)
    }
    await #expect(throws: issue) { try await issuer.issue() }
    #expect(count == 1)
  }
  let offline = GoogleIssuer(store: MemoryKey("synthetic")) { _ in
    throw URLError(.notConnectedToInternet)
  }
  await #expect(throws: PersonalError.network) { try await offline.issue() }
}

@Test func cancellationBetweenRequests() async {
  let task = Task {
    let issuer = GoogleIssuer(store: MemoryKey("synthetic")) { request in
      #expect(request.url?.lastPathComponent == "interactions")
      withUnsafeCurrentTask { $0?.cancel() }
      return reply(request, #"{"id":"abc"}"#)
    }
    return try await issuer.issue()
  }
  await #expect(throws: CancellationError.self) { try await task.value }
}

@MainActor @Test func personalLifecycle() throws {
  let name = UUID().uuidString
  let prefs = UserDefaults(suiteName: name)!
  defer { prefs.removePersistentDomain(forName: name) }
  let store = MemoryKey()
  let d = Desk(store: store, preferences: prefs)
  #expect(d.method == .personal)
  d.inspectKey()
  for invalid in [" ", "a b", "a\tb", "a\nb", "a\u{0}b"] {
    d.draft = invalid
    d.saveKey()
    #expect(!d.saved && store.value == nil)
  }
  d.draft = " arbitrary-format \n"
  d.saveKey()
  #expect(d.saved && d.draft.isEmpty && store.value == "arbitrary-format")
  #expect(d.job == nil && d.audio == nil && d.live == nil && store.reads == 0)
  #expect(!d.timed.contains("$") && !d.summary.contains("$"))
  d.draft = "replacement"
  store.blocked = true
  d.saveKey()
  d.removeKey()
  #expect(d.saved && store.value == "arbitrary-format")
  store.blocked = false
  for phase in [Phase.authorizing, .connecting, .live, .lost] {
    d.phase = phase
    d.saveKey()
    d.removeKey()
    d.select(.backend)
    #expect(d.method == .personal && store.value == "arbitrary-format")
  }
  d.phase = .idle
  d.saveKey()
  #expect(store.value == "replacement")
  d.draft = "discard"
  d.discardDrafts()
  #expect(d.draft.isEmpty)
  d.select(.backend)
  d.removeKey()
  #expect(store.value == "replacement")
  d.select(.personal)
  d.removeKey()
  #expect(!d.saved && store.value == nil)
  #expect(Method.initial(nil, origin: "https://example.org") == .backend)
  #expect(Method.initial(Method.personal.rawValue, origin: "https://example.org") == .personal)
}

@Test func protectedKeychainPolicy() throws {
  let group = "TESTTEAM01.local.voicedesk.agent"
  #expect(throws: PersonalError.signing) {
    try PersonalKeychain.authorizedGroup(team: nil, app: nil, groups: nil)
  }
  for groups in [[], ["other"], [group, "shared"]] {
    #expect(throws: PersonalError.signing) {
      try PersonalKeychain.authorizedGroup(team: "TESTTEAM01", app: group, groups: groups)
    }
  }
  #expect(throws: PersonalError.signing) {
    try PersonalKeychain.authorizedGroup(team: "OTHER", app: group, groups: [group])
  }
  let validated = try PersonalKeychain.authorizedGroup(
    team: "TESTTEAM01", app: group, groups: [group])
  let attrs = PersonalKeychain.attributes(group: validated)
  #expect(attrs[kSecUseDataProtectionKeychain as String] as? Bool == true)
  #expect(attrs[kSecAttrAccessGroup as String] as? String == group)
  #expect(attrs[kSecAttrSynchronizable as String] as? Bool == false)
  #expect(
    attrs[kSecAttrAccessible as String] as? String == kSecAttrAccessibleWhenUnlockedThisDeviceOnly
      as String)
  #expect(attrs[kSecAttrService as String] as? String == "local.voicedesk.agent.gemini")
  #expect(attrs[kSecAttrAccount as String] as? String == "personal")
}

@Test func personalStorageIsABuildChoice() {
  #if LOCAL_LOGIN_KEYCHAIN
    #expect(PersonalStorage.configured is LoginKeychain)
  #else
    #expect(PersonalStorage.configured is PersonalKeychain)
  #endif
}

@MainActor @Test func lookupMustSucceedBeforeEditing() {
  let name = UUID().uuidString
  let prefs = UserDefaults(suiteName: name)!
  defer { prefs.removePersistentDomain(forName: name) }
  let store = MemoryKey("old")
  let d = Desk(store: store, preferences: prefs)
  #expect(d.keyState == .unknown && !d.canEditKey)
  d.draft = "unexpected"
  d.saveKey()
  #expect(store.value == "old")
  for error in [PersonalError.signing, .keychain] {
    store.lookupError = error
    d.inspectKey()
    #expect(d.keyState == .unavailable(error))
    #expect(!d.canEditKey && !d.configured && !d.shortcutReady)
    d.draft = "unexpected"
    d.saveKey()
    d.removeKey()
    d.start()
    #expect(store.value == "old" && store.reads == 0 && d.job == nil)
    store.lookupError = nil
    d.inspectKey()
    #expect(d.saved && d.canEditKey)
  }
  store.value = nil
  d.inspectKey()
  #expect(d.keyState == .empty && d.canEditKey)
}

@MainActor @Test func googleCredentialsNeverEnterBackendPairing() throws {
  let name = UUID().uuidString
  let prefs = UserDefaults(suiteName: name)!
  defer { prefs.removePersistentDomain(forName: name) }
  let d = Desk(store: MemoryKey(), preferences: prefs)
  d.select(.backend)
  for invalid in [
    "AIza-fixture", "AQ.synthetic", "KEY=AQ.synthetic", "aizaExample", "ya29.fixture",
    "GOCSPX-fake", " AQ.fixture ", "token\n",
  ] {
    #expect(!Backend.accepts(invalid))
    d.backendDraft = invalid
    d.pair("not-an-origin")
    #expect(d.backendDraft.isEmpty && !d.checking)
    #expect(d.backendStatus.contains("Nothing was sent"))
  }
  #expect(Backend.accepts("voicedesk-example_123"))
  #expect(try PersonalKeychain.normalize("AQ.synthetic") == "AQ.synthetic")
}

@MainActor @Test func readinessDoesNotStart() {
  let name = UUID().uuidString
  let prefs = UserDefaults(suiteName: name)!
  defer { prefs.removePersistentDomain(forName: name) }
  let store = MemoryKey()
  let d = Desk(store: store, preferences: prefs)
  #expect(d.readiness.status == "Checking Keychain…")
  d.inspectKey()
  #expect(d.readiness.action == "Set up conversation")
  d.draft = "fake"
  d.saveKey()
  d.mic = .notDetermined
  #expect(d.readiness.page == .general)
  d.mic = .denied
  #expect(d.readiness.status == "Microphone unavailable")
  d.mic = .authorized
  #expect(d.readiness.status == "Ready")
  #expect(d.job == nil && !d.disclosure)
  d.requestStart()
  #expect(d.disclosure && d.audio == nil && d.live == nil && store.reads == 0)
  d.closeConversation()
  for phase in [Phase.copy, .retry, .finishing, .dictating, .test] {
    d.phase = phase
    d.requestStart()
    #expect(d.blocked && !d.disclosure && d.job == nil && d.audio == nil)
  }
}
