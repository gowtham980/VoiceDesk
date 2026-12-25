import Foundation
import Security

enum Method: String, CaseIterable {
  case personal = "Personal API key"
  case backend = "VoiceDesk backend"

  static func initial(_ saved: String?, origin: String) -> Self {
    saved.flatMap(Self.init(rawValue:)) ?? (origin.isEmpty ? .personal : .backend)
  }
}

enum PersonalError: String, Error {
  case invalid = "Enter a Gemini API key without spaces or control characters."
  case signing = "Personal keys require a VoiceDesk build signed for protected Keychain access."
  case keychain = "Couldn’t access Keychain. Unlock your Mac and try again."
  case rejected = "Google rejected the API key. Replace it in Conversation settings."
  case access = "Check your project’s Gemini Live access, restrictions and billing."
  case quota = "Google quota or rate limit reached. Check your project usage."
  case network = "Couldn’t reach Google. Check your connection."
  case service = "Gemini Live is unavailable. Try again later."

  static func status(_ code: Int) -> Self {
    switch code {
    case 400, 401: return .rejected
    case 403, 404: return .access
    case 429: return .quota
    default: return .service
    }
  }
}

protocol PersonalStore: Sendable {
  func containsKey() throws -> Bool
  func read() throws -> String
  func save(_ key: String) throws
  func remove() throws
}

enum PersonalStorage {
  static var configured: any PersonalStore {
    #if LOCAL_LOGIN_KEYCHAIN
      LoginKeychain()
    #else
      PersonalKeychain()
    #endif
  }
}

struct PersonalKeychain: PersonalStore {
  static let service = "local.voicedesk.agent.gemini"
  static let account = "personal"
  static func authorizedGroup(team: String?, app: String?, groups: [String]?) throws -> String {
    guard let team, !team.isEmpty, let app, app == team + ".local.voicedesk.agent",
      groups == [app]
    else { throw PersonalError.signing }
    return app
  }

  static func signedGroup() throws -> String {
    var code: SecCode?
    var requirement: SecRequirement?
    guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
      SecRequirementCreateWithString(
        #"anchor apple generic and identifier "local.voicedesk.agent""# as CFString, [],
        &requirement) == errSecSuccess,
      let requirement, SecCodeCheckValidity(code, [], requirement) == errSecSuccess,
      let task = SecTaskCreateFromSelf(nil)
    else { throw PersonalError.signing }
    func value(_ name: String) -> Any? {
      SecTaskCopyValueForEntitlement(task, name as CFString, nil)
    }
    return try authorizedGroup(
      team: value("com.apple.developer.team-identifier") as? String,
      app: value("com.apple.application-identifier") as? String,
      groups: value("keychain-access-groups") as? [String])
  }

  static func attributes(group: String) -> [String: Any] {
    [
      kSecUseDataProtectionKeychain as String: true,
      kSecAttrAccessGroup as String: group,
      kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account,
      kSecAttrSynchronizable as String: false,
    ]
  }

  private func query() throws -> [String: Any] { Self.attributes(group: try Self.signedGroup()) }

  static func normalize(_ input: String) throws -> String {
    let key = input.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !key.isEmpty,
      key.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil
    else { throw PersonalError.invalid }
    return key
  }

  func containsKey() throws -> Bool {
    let query = try query()
    switch SecItemCopyMatching(query as CFDictionary, nil) {
    case errSecSuccess: return true
    case errSecItemNotFound: return false
    default: throw PersonalError.keychain
    }
  }

  func read() throws -> String {
    var q = try query()
    q[kSecReturnData as String] = true
    var value: CFTypeRef?
    guard SecItemCopyMatching(q as CFDictionary, &value) == errSecSuccess,
      let data = value as? Data, let key = String(data: data, encoding: .utf8)
    else { throw PersonalError.keychain }
    return try Self.normalize(key)
  }

  func save(_ key: String) throws {
    let query = try query()
    let attrs: [String: Any] = [
      kSecValueData as String: Data(try Self.normalize(key).utf8),
      kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
    ]
    let item = query.merging(attrs) { _, new in new }
    let result = SecItemAdd(item as CFDictionary, nil)
    if result == errSecDuplicateItem {
      guard SecItemUpdate(query as CFDictionary, attrs as CFDictionary) == errSecSuccess
      else { throw PersonalError.keychain }
    } else if result != errSecSuccess {
      throw PersonalError.keychain
    }
  }

  func remove() throws {
    let query = try query()
    let result = SecItemDelete(query as CFDictionary)
    guard result == errSecSuccess || result == errSecItemNotFound else {
      throw PersonalError.keychain
    }
  }
}

struct GoogleIssuer: Issuer {
  let store: any PersonalStore
  var send: (URLRequest) async throws -> (Data, URLResponse) = { request in
    let session = NoRedirect.session()
    defer { session.invalidateAndCancel() }
    return try await session.data(for: request)
  }

  private struct Interaction: Decodable { let id: String }
  private struct Token: Decodable { let auth_token, expires_at: String }

  private func post<T: Decodable>(_ path: String, body: String, key: String) async throws -> T {
    try Task.checkCancellation()
    guard
      let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/interactions" + path)
    else { throw PersonalError.service }
    var request = URLRequest(url: url)
    request.httpMethod = "POST"
    request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = Data(body.utf8)
    let (data, response) = try await send(request)
    try Task.checkCancellation()
    guard let http = response as? HTTPURLResponse else { throw PersonalError.service }
    guard (200..<300).contains(http.statusCode) else { throw PersonalError.status(http.statusCode) }
    return try JSONDecoder().decode(T.self, from: data)
  }

  func issue() async throws -> Ticket {
    do {
      try Task.checkCancellation()
      let key = try store.read()
      let interaction: Interaction = try await post(
        "", body: #"{"model":"gemini-live-duplex-1","store":false}"#, key: key)
      let id = interaction.id
      guard !id.isEmpty,
        id.utf8.allSatisfy({
          (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45
            || $0 == 95
        })
      else { throw PersonalError.service }
      let token: Token = try await post("/" + id + "/auth_tokens", body: "{}", key: key)
      guard token.auth_token != key,
        token.auth_token.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters))
          == nil
      else { throw PersonalError.service }
      let ticket = Ticket(id: id, auth_token: token.auth_token, expires_at: token.expires_at)
      _ = try ticket.url()
      try Task.checkCancellation()
      return ticket
    } catch is CancellationError { throw CancellationError() } catch let error as PersonalError {
      throw error
    } catch is URLError { throw PersonalError.network } catch { throw PersonalError.service }
  }
}
