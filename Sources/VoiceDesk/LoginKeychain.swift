#if LOCAL_LOGIN_KEYCHAIN
import Foundation
import Security

// Explicitly file-based macOS login Keychain. Never selected by a failed protected query.
struct LoginKeychain: PersonalStore {
  private let service: String
  private let account = PersonalKeychain.account
  private static let lock = NSLock()

  init() { service = PersonalKeychain.service }
  private init(probe: UUID) { service = PersonalKeychain.service + ".probe." + probe.uuidString }

  private func withLogin<T>(_ action: (SecKeychain) throws -> T) throws -> T {
    var code: SecCode?
    var requirement: SecRequirement?
    let rule = #"anchor apple generic and identifier "local.voicedesk.agent" and certificate leaf[field.1.2.840.113635.100.6.1.12] exists"#
    guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
      SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess,
      let requirement, SecCodeCheckValidity(code, [], requirement) == errSecSuccess
    else { throw PersonalError.signing }

    // The legacy interaction flag affects this process, not the user's Keychain settings.
    Self.lock.lock()
    defer { Self.lock.unlock() }
    var allowed = DarwinBoolean(false)
    guard SecKeychainGetUserInteractionAllowed(&allowed) == errSecSuccess,
      SecKeychainSetUserInteractionAllowed(false) == errSecSuccess
    else { throw PersonalError.keychain }
    defer { SecKeychainSetUserInteractionAllowed(allowed.boolValue) }

    let path = FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("Library/Keychains/login.keychain-db").path
    var login: SecKeychain?
    var status: SecKeychainStatus = 0
    guard FileManager.default.fileExists(atPath: path),
      SecKeychainOpen(path, &login) == errSecSuccess, let login,
      SecKeychainGetStatus(login, &status) == errSecSuccess, status & kSecUnlockStateStatus != 0
    else { throw PersonalError.keychain }
    return try action(login)
  }

  private func lookup(_ login: SecKeychain) throws -> SecKeychainItem? {
    var item: SecKeychainItem?
    let result = SecKeychainFindGenericPassword(login, UInt32(service.utf8.count), service,
      UInt32(account.utf8.count), account, nil, nil, &item)
    if result == errSecItemNotFound { return nil }
    guard result == errSecSuccess, let item else { throw PersonalError.keychain }
    try verifyACL(item)
    return item
  }

  private func verifyACL(_ item: SecKeychainItem) throws {
    var access: SecAccess?
    var apps: CFArray?
    var label: CFString?
    var selector: SecKeychainPromptSelector = []
    var current: SecTrustedApplication?
    var expected: CFData?
    var actual: CFData?
    guard SecKeychainItemCopyAccess(item, &access) == errSecSuccess, let access,
      let entries = SecAccessCopyMatchingACLList(access, kSecACLAuthorizationDecrypt) as? [SecACL],
      entries.count == 1,
      SecACLCopyContents(entries[0], &apps, &label, &selector) == errSecSuccess,
      let trusted = apps as? [SecTrustedApplication], trusted.count == 1,
      SecTrustedApplicationCreateFromPath(nil, &current) == errSecSuccess, let current,
      SecTrustedApplicationCopyData(current, &expected) == errSecSuccess, let expected,
      SecTrustedApplicationCopyData(trusted[0], &actual) == errSecSuccess, let actual,
      CFEqual(expected, actual)
    else { throw PersonalError.keychain }
  }

  func containsKey() throws -> Bool { try withLogin { try lookup($0) != nil } }

  func read() throws -> String {
    try withLogin { login in
      var length: UInt32 = 0
      var bytes: UnsafeMutableRawPointer?
      guard let item = try lookup(login),
        SecKeychainItemCopyContent(item, nil, nil, &length, &bytes) == errSecSuccess, let bytes
      else { throw PersonalError.keychain }
      defer { SecKeychainItemFreeContent(nil, bytes) }
      guard let key = String(bytes: UnsafeRawBufferPointer(start: bytes, count: Int(length)),
        encoding: .utf8) else { throw PersonalError.keychain }
      return try PersonalKeychain.normalize(key)
    }
  }

  func save(_ key: String) throws {
    let data = Data(try PersonalKeychain.normalize(key).utf8)
    try withLogin { login in
      if let item = try lookup(login) {
        let result = data.withUnsafeBytes {
          SecKeychainItemModifyAttributesAndData(item, nil, UInt32($0.count), $0.baseAddress)
        }
        guard result == errSecSuccess else { throw PersonalError.keychain }
      } else {
        var access: SecAccess?
        // nil trustedlist means only the creating application (SecAccess.h).
        guard SecAccessCreate("VoiceDesk Gemini" as CFString, nil, &access) == errSecSuccess,
          let access else { throw PersonalError.keychain }
        let add: [String: Any] = [
          kSecUseKeychain as String: login, kSecAttrAccess as String: access,
          kSecClass as String: kSecClassGenericPassword,
          kSecAttrService as String: service, kSecAttrAccount as String: account,
          kSecValueData as String: data,
        ]
        guard SecItemAdd(add as CFDictionary, nil) == errSecSuccess else { throw PersonalError.keychain }
      }
    }
  }

  func remove() throws {
    try withLogin { login in
      guard let item = try lookup(login) else { return }
      guard SecKeychainItemDelete(item) == errSecSuccess else { throw PersonalError.keychain }
    }
  }

  static func check() throws {
    let store = LoginKeychain(probe: UUID())
    let first = UUID().uuidString
    let second = UUID().uuidString
    guard try !store.containsKey() else { throw PersonalError.keychain }
    try store.save(first)
    defer { try? store.remove() }
    guard try store.containsKey(), try store.read() == first else { throw PersonalError.keychain }
    try store.save(second)
    guard try store.read() == second else { throw PersonalError.keychain }
    try store.remove()
    guard try !store.containsKey() else { throw PersonalError.keychain }
  }
}
#endif
