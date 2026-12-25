import AVFoundation
import Testing

@testable import VoiceDesk

private struct FixtureIssuer: Issuer {
  func issue() async throws -> Ticket {
    Ticket(id: "example", auth_token: "a+b&/=?", expires_at: "2099-02-01T12:00:00Z")
  }
}
@Test func mockHandshake() async throws {
  let ticket = try await FixtureIssuer().issue()
  let url = try ticket.url()
  #expect(
    url.absoluteString
      == "wss://generativelanguage.googleapis.com/v1beta/interactions/live?auth_token=a%2Bb%26%2F%3D%3F"
  )
  #expect(Wire.connect(ticket.id) == ["event_type": "interaction.connect", "id": "example"])
  var wire = Wire()
  func event(_ type: String) throws -> Wire.Event {
    try wire.accept(JSONEncoder().encode(["event_type": type, "data": "AQI="]))
  }
  #expect(throws: Failure.self) { try event("output.audio.append") }
  #expect(try event("interaction.connected") == .connected)
  #expect(try event("output.audio.append") == .audio(Data([1, 2])))
  #expect(try event("output.audio.start") == .skip)
  #expect(try event("interaction.complete") == .end)
  #expect(try event("interaction.cancel") == .end)
  #expect(Wire.audio(Data([1, 2])) == ["event_type": "input.audio.append", "data": "AQI="])
}
@Test func rejectUnsafeBackend() {
  for value in [
    "https://example.org:99999", "https://example.org:", "https://example.org:0",
    "https://example.org%40other", "https://example.org%00.other", "https://ex%2fample.org",
    "http://example.org", "https://user@example.org", "https://example.org?x=1",
    "https://example.org/#a", "https://example.org/path",
  ] {
    #expect(throws: Failure.self) { try Backend(value) }
  }
  #expect(throws: Failure.self) {
    try Ticket(id: "a", auth_token: "b", expires_at: "2020-01-01T00:00:00Z").url()
  }
}
@Test func validOrigin() throws {
  #expect(try Backend("https://example.org:8443/").origin == "https://example.org:8443")
}
@Test func stalledInputFailsClosed() throws {
  var watch = InputWatchdog(start: 0)
  try watch.check(now: 2, receivedFrames: true)
  try watch.check(now: 4, receivedFrames: false)
  #expect(throws: Failure.audio) { try watch.check(now: 5, receivedFrames: false) }
}
@Test func elapsed() {
  var m = Meter()
  #expect(m.seconds(10) == 0)
  m.connect(10)
  m.connect(20)
  #expect(m.time(70) == "01:00")
  #expect(m.seconds(70) == 60)
  m.stop(70)
  m.stop(170)
  #expect(m.seconds(200) == 60)
  m.connect(210)
  #expect(m.time(3750) == "1:00:00")
}
@Test @MainActor func silenceAndLimits() throws {
  var packets = Packets()
  let b = AVAudioPCMBuffer(pcmFormat: Audio.input, frameCapacity: 960)!
  b.frameLength = 960
  b.int16ChannelData![0].initialize(repeating: 0, count: 960)
  #expect(packets.append(b).isEmpty)
  #expect(packets.append(b) == [Data(count: 3840)])
  var budget = PlaybackBudget()
  #expect(budget.admit(6000) == true)
  #expect(!budget.admit(1) == true)
  budget.played(1200)
  #expect(budget.admit(1200) == true)
  #expect(budget.overruns == 1 && budget.peak == 6000)
}
@Test func boundedRing() throws {
  let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!
  let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024)!
  b.frameLength = 1024
  b.floatChannelData![0][0] = 0.25
  let r = Ring(format)
  r.push(b)
  b.floatChannelData![0][0] = 0
  var result: Float = 0
  try r.drain { result = $0.floatChannelData![0][0] }
  #expect(result == 0.25)
  for _ in 0...12 { r.push(b) }
  #expect(throws: Failure.self) { try r.drain { _ in } }
}
@Test func keyCycle() {
  var k = Keys()
  #expect(k.accept(0, pressed: true) == true)
  #expect(!k.accept(0, pressed: true) == true)
  #expect(k.accept(0, pressed: false) == true)
  #expect(!k.accept(0, pressed: false) == true)
  #expect(k.accept(0, pressed: true) == true)
}
@Test @MainActor func mutualExclusionAndCancellation() {
  let d = Desk()
  d.phase = .preparing
  d.held = true
  d.converse()
  #expect(d.phase == .preparing)
  d.release()
  #expect(d.phase == .idle)
  d.phase = .live
  d.dictate(hold: true)
  #expect(d.phase == .live)
  d.interrupt()
  #expect(d.phase == .idle)
}
