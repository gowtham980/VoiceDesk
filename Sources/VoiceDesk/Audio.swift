import AVFoundation
import Synchronization

enum Failure: Error { case audio, auth, wire, assets }

// Single tap producer, single main-thread consumer. Publish only after copying.
final class Ring: @unchecked Sendable {
  let slots: [AVAudioPCMBuffer]
  let head = Atomic<Int>(0), tail = Atomic<Int>(0), failed = Atomic<Bool>(false)
  init(_ format: AVAudioFormat) {
    slots = (0..<12).compactMap { _ in AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8192) }
  }
  func push(_ b: AVAudioPCMBuffer) {
    let i = head.load(ordering: .relaxed)
    guard i - tail.load(ordering: .acquiring) < slots.count, b.frameLength <= 8192,
      b.format == slots[0].format, !b.format.isInterleaved, let from = b.floatChannelData
    else {
      failed.store(true, ordering: .releasing)
      return
    }
    let dst = slots[i % slots.count]
    dst.frameLength = b.frameLength
    for c in 0..<Int(b.format.channelCount) {
      dst.floatChannelData![c].update(from: from[c], count: Int(b.frameLength))
    }
    head.store(i + 1, ordering: .releasing)
  }
  func drain(_ consume: (AVAudioPCMBuffer) throws -> Void) throws {
    if failed.load(ordering: .acquiring) { throw Failure.audio }
    var i = tail.load(ordering: .relaxed)
    let end = head.load(ordering: .acquiring)
    while i < end {
      try consume(slots[i % slots.count])
      i += 1
      tail.store(i, ordering: .releasing)
    }
  }
}
// Silence still supplies buffers. A missing tap must not leave a paid session running.
struct InputWatchdog {
  private var last: Double
  init(start: Double) { last = start }
  mutating func check(now: Double, receivedFrames: Bool) throws {
    guard now - last < 3 else { throw Failure.audio }
    if receivedFrames { last = now }
  }
}
struct PlaybackBudget {
  private(set) var frames = 0, peak = 0, overruns = 0
  // Split network bursts into <=50 ms buffers, retaining at most 500 ms
  // total (including <=250 ms already scheduled). Never block socket reads.
  private var pending = Data()
  mutating func enqueue(_ data: Data) throws {
    guard !data.isEmpty, data.count.isMultiple(of: 2),
      data.count <= 24000 - 2 * frames - pending.count
    else {
      overruns += 1
      throw Failure.audio
    }
    pending.append(data)
  }
  mutating func nextBuffer() -> Data? {
    let n = min(1200, 6000 - frames, pending.count / 2)
    guard n > 0, admit(n) else { return nil }
    defer { pending.removeFirst(n * 2) }
    return pending.prefix(n * 2)
  }
  mutating func admit(_ n: Int) -> Bool {
    guard n > 0, n <= 6000 - frames else {
      overruns += 1
      return false
    }
    frames += n
    peak = max(frames, peak)
    return true
  }
  mutating func played(_ n: Int) { frames = max(0, frames - n) }
}
struct Packets {
  var bytes = Data()
  mutating func append(_ b: AVAudioPCMBuffer) -> [Data] {
    bytes.append(
      UnsafeRawPointer(b.int16ChannelData![0]).assumingMemoryBound(to: UInt8.self),
      count: Int(b.frameLength) * 2)
    var result = [Data]()
    while bytes.count >= 3840 {
      result.append(Data(bytes.prefix(3840)))
      bytes.removeFirst(3840)
    }
    return result
  }
}
@MainActor final class Audio {
  let engine = AVAudioEngine(), player = AVAudioPlayerNode()
  let output = AVAudioFormat(standardFormatWithSampleRate: 24000, channels: 1)!
  var budget = PlaybackBudget()
  var timer: Timer?, observer: NSObjectProtocol?
  var running = false
  var drain: (() throws -> Void)?
  var level: Float = 0
  static var input: AVAudioFormat {
    AVAudioFormat(
      commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: false)!
  }
  func start(
    format: AVAudioFormat, live: Bool, consume: @escaping (AVAudioPCMBuffer) throws -> Void,
    fail: @escaping () -> Void
  ) throws {
    guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
      throw Failure.audio
    }
    let node = engine.inputNode
    if live {
      try node.setVoiceProcessingEnabled(true)
      guard node.isVoiceProcessingEnabled else { throw Failure.audio }
      engine.attach(player)
      engine.connect(player, to: engine.mainMixerNode, format: output)
    }
    let src = node.outputFormat(forBus: 0)
    guard src.channelCount > 0, src.sampleRate > 0, src.commonFormat == .pcmFormatFloat32,
      !src.isInterleaved,
      let converter = AVAudioConverter(from: src, to: format)
    else { throw Failure.audio }
    let ring = Ring(src)
    node.installTap(onBus: 0, bufferSize: 1024, format: src, block: Self.tap(ring))
    running = true
    do { try engine.start() } catch {
      stop()
      throw error
    }
    if live { player.play() }
    var watchdog = InputWatchdog(start: ProcessInfo.processInfo.systemUptime)
    drain = { [weak self] in
      var received = false
      try ring.drain { b in
        let count = Int(b.frameLength)
        guard count > 0 else { return }
        received = true
        self?.level = min(
          1,
          (UnsafeBufferPointer(start: b.floatChannelData![0], count: count).map { abs($0) }.max()
            ?? 0) * 4)
        let capacity = UInt32(ceil(Double(count) * format.sampleRate / src.sampleRate)) + 64
        guard let dest = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else {
          throw Failure.audio
        }
        var error: NSError?
        let status = converter.convert(to: dest, error: &error, withInputFrom: Self.feed(b))
        guard status != .error else { throw Failure.audio }
        if dest.frameLength > 0 { try consume(dest) }
      }
      try watchdog.check(now: ProcessInfo.processInfo.systemUptime, receivedFrames: received)
    }
    let tick = Timer(timeInterval: 0.02, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self, self.running else { return }
        do {
          try self.drain?()
          if live { try self.pump() }
        } catch { fail() }
      }
    }
    timer = tick
    RunLoop.main.add(tick, forMode: .common)
    observer = NotificationCenter.default.addObserver(
      forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
    ) { [weak self] _ in
      // Never synchronously stop the engine from its configuration notification.
      Task { @MainActor [weak self] in if self?.running == true { fail() } }
    }
  }
  nonisolated static func tap(_ ring: Ring) -> AVAudioNodeTapBlock { { b, _ in ring.push(b) } }
  nonisolated static func feed(_ b: AVAudioPCMBuffer) -> AVAudioConverterInputBlock {
    let sent = Atomic<Bool>(false)
    return { _, s in
      if sent.exchange(true, ordering: .relaxed) {
        s.pointee = .noDataNow
        return nil
      }
      s.pointee = .haveData
      return b
    }
  }
  func play(_ data: Data) throws {
    guard running else { throw Failure.audio }
    try budget.enqueue(data)
    try pump()
  }
  private func pump() throws {
    while let data = budget.nextBuffer() {
      let n = data.count / 2
      guard let b = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: UInt32(n))
      else { throw Failure.audio }
      b.frameLength = UInt32(n)
      data.withUnsafeBytes { raw in
        for i in 0..<n {
          b.floatChannelData![0][i] =
            Float(raw.loadUnaligned(fromByteOffset: i * 2, as: Int16.self)) / 32768
        }
      }
      player.scheduleBuffer(b, completionCallbackType: .dataPlayedBack) { [weak self] _ in
        Task { @MainActor in self?.budget.played(n) }
      }
    }
  }
  func stop() {
    guard running else { return }
    running = false
    budget = PlaybackBudget()
    timer?.invalidate()
    timer = nil
    drain = nil
    if let observer { NotificationCenter.default.removeObserver(observer) }
    engine.inputNode.removeTap(onBus: 0)
    if player.engine != nil { player.stop() }
    engine.stop()
  }
}
