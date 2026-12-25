import AVFoundation
import Speech

struct Finals {
  var text = ""
  mutating func add(_ chunk: String, final: Bool) { if final { text += chunk } }
}
@MainActor final class LocalSpeech {
  let module: SpeechTranscriber
  let analyzer: SpeechAnalyzer
  let inputs = AsyncStream.makeStream(of: AnalyzerInput.self, bufferingPolicy: .bufferingOldest(32))
  var results: Task<String, Error>?
  init(_ locale: Locale) {
    module = SpeechTranscriber(locale: locale, preset: .transcription)
    analyzer = SpeechAnalyzer(modules: [module])
  }
  static func installed(_ locale: Locale) async -> Bool {
    await SpeechTranscriber.installedLocales.contains { $0.identifier == locale.identifier }
  }
  func prepare(failure: @escaping () -> Void) async throws -> AVAudioFormat {
    guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module])
    else { throw Failure.assets }
    try Task.checkCancellation()
    results = Task { [module] in
      var transcript = Finals()
      do {
        for try await result in module.results {
          try Task.checkCancellation()
          transcript.add(String(result.text.characters), final: result.isFinal)
        }
        return transcript.text.trimmingCharacters(in: .whitespacesAndNewlines)
      } catch {
        if !Task.isCancelled { failure() }
        throw error
      }
    }
    try await analyzer.start(inputSequence: inputs.stream)
    return format
  }
  func push(_ b: AVAudioPCMBuffer) throws {
    guard case .enqueued = inputs.continuation.yield(AnalyzerInput(buffer: b)) else {
      throw Failure.audio
    }
  }
  func finish() async throws -> String {
    inputs.continuation.finish()
    try await analyzer.finalizeAndFinishThroughEndOfInput()
    return try await results?.value ?? ""
  }
  func cancel() {
    inputs.continuation.finish()
    results?.cancel()
    Task { [analyzer] in await analyzer.cancelAndFinishNow() }
  }
}
