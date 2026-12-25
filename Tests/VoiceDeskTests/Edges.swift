import AVFoundation
import Testing

@testable import VoiceDesk

@Test func ringRejectsRouteChange() {
  let ring = Ring(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!)
  let b = AVAudioPCMBuffer(
    pcmFormat: AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!, frameCapacity: 1024
  )!
  b.frameLength = 1024
  ring.push(b)
  #expect(throws: Failure.self) { try ring.drain { _ in } }
}
@Test func noFallbackOnSecure() {
  var gate = Delivery(original: 1)
  let outcome = gate.finish("final", focus: .secure) { _, _ in
    Issue.record("wrote secure field")
    return .inserted
  }
  #expect(outcome == .discard)
  #expect(gate.pending == nil)
}
@Test func failedCopyCanBeDiscarded() {
  var gate = Delivery<Int>()
  let outcome = gate.finish("final", focus: .unknown) { _, _ in
    Issue.record("wrote unknown field")
    return .inserted
  }
  #expect(outcome == .ready)
  let copied = gate.copy(focus: .unknown) { _ in false }
  #expect(!copied && gate.pending == "final")
  _ = gate.observe(.secure)
  #expect(gate.pending == nil)
}
@Test func lateValidationCannotLeakSecureText() {
  var gate = Delivery(original: 1)
  let result = gate.finish("final", focus: .field(1)) { _, _ in .secure }
  #expect(result == .discard)
  #expect(gate.pending == nil)
  let copied = gate.copy(focus: .unknown) { _ in
    Issue.record("late secure detection allowed copy")
    return true
  }
  #expect(!copied)
}
@Test func lateTargetChangeDoesNotClaimWrite() {
  var gate = Delivery(original: 1)
  let result = gate.finish("final", focus: .field(1)) { _, _ in .changed }
  #expect(result == .ready)
  #expect(gate.pending == "final")
}
@Test func malformedAudioRejected() throws {
  var wire = Wire()
  _ = try wire.accept(Data(#"{"event_type":"interaction.connected"}"#.utf8))
  for b in ["!", "AA==", ""] {
    let json = try JSONEncoder().encode(["event_type": "output.audio.append", "data": b])
    #expect(throws: Failure.self) { try wire.accept(json) }
  }
}
