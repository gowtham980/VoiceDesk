import Testing

@testable import VoiceDesk

@Test func changedFocus() {
  for focus: Focus<Int> in [.unknown, .field(2), .secure] {
    var gate = Delivery(original: 1)
    var writes = 0
    var board = "newer copy"
    let ok = gate.observe(focus)
    _ = gate.finish("final", focus: .field(1)) { _, _ in
      writes += 1
      return .inserted
    }
    #expect(writes == 0)
    #expect(board == "newer copy")
    let copied = gate.copy(focus: .field(1)) {
      board = $0
      return true
    }
    #expect(copied == ok)
    #expect(board == (ok ? "final" : "newer copy"))
  }
}
@Test func once() {
  for success in [true, false] {
    var gate = Delivery(original: 1)
    var writes = 0
    for _ in 0..<2 {
      _ = gate.finish("final", focus: .field(1)) { _, _ in
        writes += 1
        return success ? .inserted : .uncertain
      }
    }
    #expect(writes == 1)
    #expect((gate.pending == nil) == success)
    #expect(!gate.copy(focus: .secure) { _ in true } == true)
    #expect(gate.pending == nil)
  }
}
@Test func finalOnly() {
  var f = Finals()
  f.add("partial", final: false)
  #expect(f.text.isEmpty)
  f.add("Hello", final: true)
  f.add(" world", final: true)
  #expect(f.text == "Hello world")
}
