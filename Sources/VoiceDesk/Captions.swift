import Foundation

// Live Interactions: transcript_id is scoped to one WebSocket. The documented
// stream is ordered; identical final fragments may be intentional repetitions.
struct CaptionEvent: Equatable {
  enum Speaker: String {
    case user, model
    var label: String { self == .user ? "You" : "Gemini" }
  }
  enum Update: Equatable {
    case start(Speaker)
    case interim(String)
    case append(String)
    case stop
  }
  let id: String
  let sequence: Int
  let update: Update
  init?(_ name: String, _ json: [String: Any], sequence: Int) {
    guard let id = json["transcript_id"] as? String, !id.isEmpty, id.utf8.count <= 512 else {
      return nil
    }
    self.id = id
    self.sequence = sequence
    switch name {
    case "output.transcript.start":
      guard let role = Speaker(rawValue: json["source"] as? String ?? "") else { return nil }
      update = .start(role)
    case "output.transcript.delta":
      guard let text = json["text"] as? String else { return nil }
      switch json["transcription_type"] as? String {
      case "interim": update = .interim(text)
      case "final", nil: update = .append(text)
      default: return nil
      }
    case "output.transcript.stop": update = .stop
    default: return nil
    }
  }
}

struct Captions: Equatable {
  struct Turn: Equatable, Identifiable {
    let id = UUID()
    let key: String
    let speaker: CaptionEvent.Speaker?
    var confirmed = "", partial = ""
    var closed = false
    var incomplete = false
    var text: String { confirmed + partial }
  }
  private(set) var turns = [Turn]()
  private(set) var cleared = false
  private var first = 0, last = 0
  mutating func seal() {
    for i in first..<turns.count where !turns[i].closed { turns[i].incomplete = true }
    first = turns.count
    trim()
    last = 0
  }
  mutating func reconnect() {
    seal()
    turns.append(
      Turn(key: "", speaker: nil, confirmed: "Reconnected · New interaction", closed: true))
    trim()
    seal()
  }
  mutating func accept(_ event: CaptionEvent) {
    guard event.sequence > last else { return }
    last = event.sequence
    let index = turns[first...].firstIndex { $0.key == event.id }
    if case .start(let role) = event.update {
      guard index == nil else { return }
      // Allow temporary overlap above the history limit, but bound a broken
      // peer sending starts without stops. Never displace an accepted stream.
      guard turns.count < 256 else {
        cleared = true
        return
      }
      turns.append(Turn(key: event.id, speaker: role))
    } else {
      guard let i = index, !turns[i].closed else { return }
      switch event.update {
      case .interim(let value): turns[i].partial = value
      case .append(let value):
        turns[i].partial = ""
        turns[i].confirmed += value
      case .stop: turns[i].closed = true
      case .start: break
      }
    }
    trim()
  }
  private mutating func trim() {
    var bytes = turns.reduce(0) { $0 + $1.confirmed.utf8.count + $1.partial.utf8.count }
    while turns.count > 200 || bytes > 100_000 {
      guard let i = turns.indices.first(where: { $0 < first || turns[$0].closed }) else { break }
      cleared = true
      let old = turns.remove(at: i)
      bytes -= old.confirmed.utf8.count + old.partial.utf8.count
      if i < first { first -= 1 }
    }
    guard bytes > 100_000 else { return }
    cleared = true
    // Only open streams remain. Reserve room for interim text first;
    // fit small fragments intact and share the balance among larger ones.
    var remaining = 100_000
    for field in [\Turn.partial, \Turn.confirmed] {
      let order = turns.indices.sorted {
        turns[$0][keyPath: field].utf8.count < turns[$1][keyPath: field].utf8.count
      }
      for (offset, i) in order.enumerated() {
        let limit = remaining / (order.count - offset)
        let value = turns[i][keyPath: field]
        if value.utf8.count > limit {
          let suffix = value.utf8.suffix(limit).drop { $0 & 0xc0 == 0x80 }
          turns[i][keyPath: field] = String(decoding: suffix, as: UTF8.self)
        }
        remaining -= turns[i][keyPath: field].utf8.count
      }
    }
  }
}
