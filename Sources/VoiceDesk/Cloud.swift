import AVFoundation
import Foundation
import Security

struct Meter {
  var total = 0.0, start: Double?
  mutating func connect(_ now: Double) { if start == nil { start = now } }
  func seconds(_ now: Double) -> Double { total + (start.map { max(0, now - $0) } ?? 0) }
  mutating func stop(_ now: Double) {
    total = seconds(now)
    start = nil
  }
  func time(_ now: Double) -> String {
    let n = Int(seconds(now))
    return n < 3600
      ? String(format: "%02d:%02d", n / 60, n % 60)
      : String(format: "%d:%02d:%02d", n / 3600, n / 60 % 60, n % 60)
  }
}
struct Ticket: Decodable {
  let id, auth_token, expires_at: String
  func url() throws -> URL {
    let date = try? Date(expires_at, strategy: .iso8601)
    let fractional = try? Date(
      expires_at, strategy: .iso8601.time(includingFractionalSeconds: true))
    guard !id.isEmpty, !auth_token.isEmpty, (date ?? fractional ?? .distantPast) > Date(),
      let escaped = auth_token.addingPercentEncoding(withAllowedCharacters: .alphanumerics),
      let url = URL(
        string: "wss://generativelanguage.googleapis.com/v1beta/interactions/live?auth_token="
          + escaped)
    else { throw Failure.auth }
    return url
  }
}
protocol Issuer { func issue() async throws -> Ticket }
final class NoRedirect: NSObject, URLSessionTaskDelegate {
  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) { completionHandler(nil) }
  static func session() -> URLSession {
    let c = URLSessionConfiguration.ephemeral
    c.urlCache = nil
    c.httpCookieStorage = nil
    c.urlCredentialStorage = nil
    c.timeoutIntervalForRequest = 15
    return URLSession(configuration: c, delegate: NoRedirect(), delegateQueue: nil)
  }
}
struct Backend: Issuer {
  let origin: String
  init(_ address: String) throws {
    guard !address.contains("%"), let c = URLComponents(string: address),
      (1...65535).contains(c.port ?? 443), c.scheme == "https", let host = c.host,
      !host.isEmpty, c.user == nil, c.password == nil,
      c.query == nil, c.fragment == nil, c.path == "" || c.path == "/", let url = c.url,
      !url.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")).hasSuffix(":")
    else { throw Failure.auth }
    origin = url.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
  }
  private var query: [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: "local.voicedesk.agent.backend", kSecAttrAccount as String: origin,
    ]
  }
  func forget() throws {
    let status = SecItemDelete(query as CFDictionary)
    guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure.auth }
  }
  static func accepts(_ credential: String) -> Bool {
    guard !credential.isEmpty, credential.utf8.allSatisfy({ $0 > 32 && $0 < 127 }) else {
      return false
    }
    // Block legacy Google keys and newer authorization keys, even inside pasted assignments.
    return !["AIza", "AQ.", "ya29.", "GOCSPX-"].contains {
      credential.localizedCaseInsensitiveContains($0)
    }
  }

  @MainActor func pair(_ credential: String) async throws {
    guard Self.accepts(credential) else { throw Failure.auth }
    _ = try await request("access", credential)
    try Task.checkCancellation()
    var item = query
    item[kSecValueData as String] = Data(credential.utf8)
    item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
    let result = SecItemAdd(item as CFDictionary, nil)
    if result == errSecDuplicateItem {
      guard
        SecItemUpdate(
          query as CFDictionary, [kSecValueData as String: Data(credential.utf8)] as CFDictionary)
          == errSecSuccess
      else { throw Failure.auth }
    } else if result != errSecSuccess {
      throw Failure.auth
    }
  }
  private func request(_ path: String, _ credential: String) async throws -> Data {
    guard Self.accepts(credential) else { throw Failure.auth }
    let session = NoRedirect.session()
    defer { session.invalidateAndCancel() }
    var r = URLRequest(url: URL(string: origin + "/v1/" + path)!)
    r.setValue("Bearer " + credential, forHTTPHeaderField: "Authorization")
    if path == "sessions" {
      r.httpMethod = "POST"
      r.httpBody = Data("{}".utf8)
      r.setValue("application/json", forHTTPHeaderField: "Content-Type")
    }
    let (data, response) = try await session.data(for: r)
    guard let http = response as? HTTPURLResponse, http.statusCode == (path == "access" ? 204 : 200)
    else { throw Failure.auth }
    return data
  }
  func issue() async throws -> Ticket {
    try Task.checkCancellation()
    var q = query
    q[kSecReturnData as String] = true
    var raw: CFTypeRef?
    guard SecItemCopyMatching(q as CFDictionary, &raw) == errSecSuccess, let data = raw as? Data,
      let key = String(data: data, encoding: .utf8)
    else { throw Failure.auth }
    try Task.checkCancellation()
    return try JSONDecoder().decode(Ticket.self, from: await request("sessions", key))
  }
}
struct Wire {
  enum Event: Equatable {
    case connected
    case audio(Data)
    case caption(CaptionEvent)
    case end, skip
  }
  private(set) var connected = false
  private var sequence = 0
  static func connect(_ id: String) -> [String: String] {
    ["event_type": "interaction.connect", "id": id]
  }
  static func audio(_ data: Data) -> [String: String] {
    ["event_type": "input.audio.append", "data": data.base64EncodedString()]
  }
  mutating func accept(_ data: Data) throws -> Event {
    guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
      let name = json["event_type"] as? String
    else { throw Failure.wire }
    switch name {
    case "interaction.connected":
      guard !connected else { throw Failure.wire }
      connected = true
      return .connected
    case "interaction.complete", "interaction.cancel", "interaction.completed",
      "interaction.cancelled":
      return .end
    case "output.transcript.start", "output.transcript.delta", "output.transcript.stop":
      sequence += 1
      guard connected, let event = CaptionEvent(name, json, sequence: sequence) else {
        return .skip
      }
      return .caption(event)
    case "output.audio.append":
      guard connected, let encoded = json["data"] as? String,
        let pcm = Data(base64Encoded: encoded), !pcm.isEmpty, pcm.count % 2 == 0
      else { throw Failure.wire }
      return .audio(pcm)
    case "error", "interaction.error", "interaction.failed":
      let info = json["error"] as? [String: Any]
      if ["401", "403", "UNAUTHENTICATED", "PERMISSION_DENIED"].contains(
        String(describing: info?["code"] ?? ""))
      {
        throw Failure.auth
      }
      throw Failure.wire
    default: return .skip
    }
  }
}
@MainActor final class Live {
  let session = NoRedirect.session()
  var socket: URLSessionWebSocketTask?
  var wire = Wire(), packets = Packets()
  var sends: AsyncStream<Data>.Continuation?
  var sender: Task<Void, Never>?, ping: Task<Void, Never>?
  var waiting = false
  func open(_ ticket: Ticket, onFailure: @escaping () -> Void) async throws {
    let ws = session.webSocketTask(with: try ticket.url())
    socket = ws
    ws.maximumMessageSize = 256 * 1024
    ws.resume()
    do {
      try await send(Wire.connect(ticket.id))
    } catch {
      if let http = ws.response as? HTTPURLResponse, [401, 403].contains(http.statusCode) {
        throw Failure.auth
      }
      throw error
    }
    try Task.checkCancellation()
    let (stream, c) = AsyncStream.makeStream(of: Data.self, bufferingPolicy: .bufferingOldest(3))
    sends = c
    sender = Task { [weak self] in
      do {
        for await data in stream {
          try Task.checkCancellation()
          try await self?.send(Wire.audio(data))
        }
      } catch { if !Task.isCancelled { onFailure() } }
    }
    ping = Task { [weak self] in
      while !Task.isCancelled {
        do { try await Task.sleep(for: .seconds(4)) } catch { return }
        guard let self else { return }
        if self.waiting {
          onFailure()
          return
        }
        self.waiting = true
        ws.sendPing { [weak self] error in
          Task { @MainActor in
            guard let self, self.socket === ws else { return }
            self.waiting = false
            if error != nil { onFailure() }
          }
        }
      }
    }
  }
  private func send(_ fields: [String: String]) async throws {
    let text = String(decoding: try JSONEncoder().encode(fields), as: UTF8.self)
    guard let socket else { throw Failure.wire }
    try await socket.send(.string(text))
  }
  func next() async throws -> Wire.Event {
    guard let socket else { throw Failure.wire }
    do {
      let msg = try await socket.receive()
      try Task.checkCancellation()
      switch msg {
      case .data(let data): return try wire.accept(data)
      case .string(let s): return try wire.accept(Data(s.utf8))
      @unknown default: throw Failure.wire
      }
    } catch {
      if let http = socket.response as? HTTPURLResponse, [401, 403].contains(http.statusCode) {
        throw Failure.auth
      }
      throw error
    }
  }
  func push(_ b: AVAudioPCMBuffer) throws {
    for data in packets.append(b) {
      guard case .enqueued = sends?.yield(data) else { throw Failure.wire }
    }
  }
  func close() {
    ping?.cancel()
    sender?.cancel()
    sends?.finish()
    socket?.cancel(with: .normalClosure, reason: nil)
    socket = nil
    session.invalidateAndCancel()
  }
}
