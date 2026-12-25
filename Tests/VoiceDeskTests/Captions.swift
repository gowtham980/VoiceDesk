import Foundation
import Testing

@testable import VoiceDesk

private func packet(
  _ kind: String, id: String = "1", source: String = "user", text: String = "",
  interim: Bool = false
) throws -> Data {
  try JSONSerialization.data(withJSONObject: [
    "event_type": "output.transcript." + kind, "transcript_id": id, "source": source, "text": text,
    "transcription_type": interim ? "interim" : "final",
  ])
}
@Test @MainActor func realWireSchemaOffline() throws {
  var w = Wire()
  let d = Desk()
  #expect(try w.accept(packet("start")) == .skip)
  _ = try w.accept(Data(#"{"event_type":"interaction.connected"}"#.utf8))
  #expect(try w.accept(packet("start", source: "unknown")) == .skip)
  #expect(try w.accept(packet("other")) == .skip)
  d.phase = .live
  func event(_ data: Data) throws -> CaptionEvent {
    guard case .caption(let e) = try w.accept(data) else { throw Failure.wire }
    d.receive(e, epoch: 0)
    return e
  }
  _ = try event(packet("start"))
  _ = try event(packet("delta", text: "o", interim: true))
  _ = try event(packet("delta", text: "one?", interim: true))
  #expect(d.captions.turns.first?.text == "one?")
  let a = try event(packet("delta", text: "one "))
  d.receive(a, epoch: 0)
  _ = try event(packet("delta", text: "two"))
  _ = try event(packet("stop"))
  _ = try event(packet("delta", text: "late"))
  #expect(d.captions.turns.count == 1 && d.captions.turns[0].text == "one two")
  #expect(d.captions.turns[0].closed && d.captions.turns[0].speaker == .user)
  let b = try event(packet("start", id: "2", source: "model"))
  #expect(d.captions.turns.last?.speaker == .model)
  d.lost()
  d.captions.reconnect()
  d.phase = .live
  d.receive(b, epoch: 0)
  #expect(d.captions.turns.count == 3)
  d.receive(b, epoch: d.epoch)
  #expect(d.captions.turns.count == 4)
  d.end()
  #expect(d.outcome == "Conversation ended" && !d.captions.turns.isEmpty)
  d.closeConversation()
  #expect(d.captions.turns.isEmpty)
  d.phase = .live
  d.receive(b, epoch: d.epoch)
  d.interrupt()
  #expect(d.phase == .idle && d.captions.turns.isEmpty && d.outcome == "Conversation stopped")
  d.phase = .connecting
  d.closeConversation()
  #expect(!d.phase.cloud && d.job == nil)
}
@Test func captionBounds() {
  var c = Captions()
  var sequence = 0
  func send(_ kind: String, _ id: Int, _ text: String = "", interim: Bool = false) {
    sequence += 1
    c.accept(
      CaptionEvent(
        "output.transcript." + kind,
        [
          "transcript_id": String(id), "source": "model", "text": text,
          "transcription_type": interim ? "interim" : "final",
        ], sequence: sequence)!)
  }
  for i in 1...205 {
    send("start", i)
    send("delta", i, "partial", interim: true)
  }
  let ids = c.turns.map(\.id)
  #expect(ids.count == 205 && !c.cleared)
  send("delta", 1, String(repeating: "🌍", count: 30_000), interim: true)
  send("delta", 205, String(repeating: "界", count: 40_000), interim: true)
  #expect(c.cleared && c.turns.map(\.id) == ids)
  #expect(c.turns.reduce(0) { $0 + $1.text.utf8.count } <= 100_000)
  #expect(c.turns.allSatisfy { !$0.partial.isEmpty && !$0.text.contains("�") })
  #expect(c.turns[1].partial == "partial")
  for i in 1...205 { send("delta", i, "final \(i)") }
  #expect(c.turns.map(\.id) == ids)
  for i in 1...205 {
    #expect(c.turns.first { $0.key == String(i) }?.text == "final \(i)")
    send("stop", i)
  }
  #expect(c.turns.count == 200 && c.turns.allSatisfy(\.closed))
  c = Captions()
  for i in 1...257 { send("start", i) }
  #expect(c.turns.count == 256 && c.cleared)
  send("delta", 1, "kept", interim: true)
  send("delta", 256, String(repeating: "x", count: 100_001))
  #expect(c.turns.first?.partial == "kept" && c.turns.last?.text.utf8.count == 99_996)
}

@Test func overlappingSpeakersAndRepeatedFragments() {
  var c = Captions()
  func apply(_ type: String, _ id: String, _ role: String, _ text: String, _ sequence: Int) {
    c.accept(
      CaptionEvent(
        "output.transcript." + type, ["transcript_id": id, "source": role, "text": text],
        sequence: sequence)!)
  }
  apply("start", "a", "model", "", 1)
  apply("delta", "a", "model", "go ", 2)
  apply("start", "b", "user", "", 3)
  apply("delta", "b", "user", "yes", 4)
  apply("delta", "a", "model", "go ", 5)
  apply("stop", "b", "user", "", 6)
  c.reconnect()
  #expect(c.turns[0].text == "go go " && c.turns[0].incomplete)
  #expect(c.turns[1].text == "yes" && c.turns[1].closed)
  #expect(c.turns[2].speaker == nil)
}
