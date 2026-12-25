import Foundation
import Testing

@testable import VoiceDesk

@MainActor @Test func meaningfulAnnouncements() {
  let d = Desk()
  var gate = Announcements()
  d.show(.live, "Listening", "00:00")
  #expect(gate.next(d) == "Conversation connected")
  d.title = "Speaking"
  d.detail = "00:01"
  #expect(gate.next(d) == nil)
  d.lost()
  #expect(gate.next(d) == d.title)
  #expect(gate.next(d) == nil)
  d.show(.copy, "Your text is ready.", "Check the field before copying.")
  #expect(gate.next(d)?.contains("Check the field") == true)
  var displays = 0
  d.display = { displays += 1 }
  d.report("Couldn’t copy. Try again.")
  #expect(displays == 1)
  #expect(gate.next(d) == d.feedback)
  #expect(gate.next(d) == nil)
  d.end()
  #expect(gate.next(d) == nil)
  #expect(d.feedback.isEmpty)
}

@MainActor @Test func busyKeepsOwner() {
  let d = Desk()
  d.show(.dictating, "Dictating", "Release to finish", limit: 120)
  d.held = true
  let deadline = d.deadline
  d.converse()
  d.start()
  #expect(d.phase == .dictating && d.held && d.epoch == 0)
  #expect(d.deadline == deadline && d.detail == "Release to finish")
  #expect(d.feedback == "Finish dictation before starting a conversation.")
  d.reset()
  d.show(.live, "Listening", "02:14")
  d.dictate(hold: true)
  d.release()
  #expect(d.phase == .live && d.epoch == 1 && !d.held)
  #expect(d.feedback == "End conversation before dictating.")
  #expect(d.detail == "02:14")
}

@MainActor @Test func persistentFreshRetry() {
  let d = Desk()
  d.show(.finishing, "Finishing")
  d.dictationFailed("Couldn’t finish dictation.")
  d.tick()
  #expect(d.phase == .retry && d.deadline.isInfinite)
  #expect(d.job == nil && d.audio == nil && d.delivery.pending == nil)
  d.downloading = true
  d.retryDictation()  // regular dictation guards still apply
  #expect(d.phase == .retry && d.epoch == 1)
  d.end()
  #expect(d.phase == .idle)
  d.show(.copy, "Pending")
  d.retryDictation()
  #expect(d.phase == .copy)
}

@Test func boundedPlaybackBursts() throws {
  var b = PlaybackBudget()
  let a = Data(repeating: 1, count: 14400)
  let second = Data(repeating: 2, count: 9600)
  try b.enqueue(a)
  var output = Data()
  while let part = b.nextBuffer() {
    #expect(part.count <= 2400)
    output.append(part)
  }
  #expect(b.frames == 6000)
  try b.enqueue(second)
  #expect(throws: Failure.audio) { try b.enqueue(Data([0, 0])) }
  for _ in 0..<10 {
    b.played(1200)
    if let part = b.nextBuffer() { output.append(part) }
  }
  #expect(output == a + second)
  #expect(b.frames == 0 && b.peak == 6000 && b.overruns == 1)
}
