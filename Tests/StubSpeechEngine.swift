import DictationKit
import Foundation
@testable import SpeechToTextLocal

/// Stands in for the offline engine in the tests: it "hears" only how much was said (the energy detector's speech) and
/// writes a fixed sentence of about that length.
final class StubSpeechEngine: SpeechEngine, @unchecked Sendable {
    let name = "Stub engine"
    private let lock = NSLock()
    private var loaded: SpeechModelInfo?

    static let englishWords = "testing the flow keyboard with the stub engine while the offline models are on their way"
        .split(separator: " ").map(String.init)
    static let hindiEnglishWords = "yeh stub engine hai offline models jaldi aa rahe hain tab tak yeh text aayega"
        .split(separator: " ").map(String.init)

    var models: [SpeechModelInfo] { SpeechModelInfo.placeholderCatalog }

    func isInstalled(_ model: SpeechModelInfo) -> Bool { false }

    func load(_ model: SpeechModelInfo, allowGPU: Bool) async throws {
        try await Task.sleep(nanoseconds: 300_000_000)
        lock.withLock { loaded = model }
    }

    func unload() async {
        lock.withLock { loaded = nil }
    }

    func transcribe(_ samples: [Float], options: EngineOptions) async throws -> String {
        guard let model = lock.withLock({ loaded }) else { throw SpeechEngineError.failed("no model loaded") }
        if Double(samples.count) / 16_000 > options.maxSeconds {
            throw SpeechEngineError.tooLong
        }

        try await Task.sleep(nanoseconds: 50_000_000)
        return Self.text(for: samples, language: model.language)
    }

    func makeStream(options: EngineOptions) async throws -> SpeechStreaming {
        guard let model = lock.withLock({ loaded }) else { throw SpeechEngineError.failed("no model loaded") }
        return StubStream(language: model.language)
    }

    /// About 2.5 words per second of speech, from a fixed sentence; nothing for silence.
    static func text(for samples: [Float], language: SpeechLanguage) -> String {
        let speech = EnergyVAD().detect(samples).reduce(0) { $0 + $1.end - $1.start }
        guard speech > 0 else { return "" }
        let words = language == .english ? englishWords : hindiEnglishWords
        let count = max(1, min(words.count, Int((speech * 2.5).rounded())))
        return words.prefix(count).joined(separator: " ")
    }
}

private final class StubStream: SpeechStreaming, @unchecked Sendable {
    private let language: SpeechLanguage
    private let lock = NSLock()
    private var samples: [Float] = []

    init(language: SpeechLanguage) {
        self.language = language
    }

    func accept(_ samples: [Float]) {
        lock.withLock { self.samples += samples }
    }

    var partialText: String { StubSpeechEngine.text(for: lock.withLock { samples }, language: language) }

    func finish() async throws -> String { partialText }

    func cancel() {}
}
