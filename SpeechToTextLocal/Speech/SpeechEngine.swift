import DictationKit
import Foundation

/// What a transcription is given.
struct EngineOptions: Sendable, Equatable {
    /// Words I use often: a hint for the model.
    var vocabulary: [String]
    /// False while the app may be in the background, where iOS doesn't allow GPU work.
    var allowGPU: Bool
    var maxSeconds: Double
}

/// A streaming recognition: audio in, words out as it goes.
protocol SpeechStreaming: AnyObject, Sendable {
    /// 16 kHz mono samples.
    func accept(_ samples: [Float])
    var partialText: String { get }
    func finish() async throws -> String
    func cancel()
}

/// The app's side of the offline speech engine (`OfflineSpeech.DictationEngine`), so the app runs on a stub until the
/// engine is built in. Formatting isn't asked of the engine: the keyboard formats with the text box as context.
protocol SpeechEngine: AnyObject, Sendable {
    /// Shown in the app ("Offline models").
    var name: String { get }
    /// No real recognition: the stub.
    var isStub: Bool { get }
    var models: [SpeechModelInfo] { get }
    /// The model's files ship inside the app.
    func isInstalled(_ model: SpeechModelInfo) -> Bool
    func load(_ model: SpeechModelInfo, allowGPU: Bool) async throws
    func unload() async
    /// 16 kHz mono samples to raw text (empty when nothing was said).
    func transcribe(_ samples: [Float], options: EngineOptions) async throws -> String
    func makeStream(options: EngineOptions) async throws -> SpeechStreaming
}

enum SpeechEngineError: LocalizedError, Equatable {
    case modelMissing(String)
    case failed(String)
    case tooLong
    case cancelled

    var errorDescription: String? {
        switch self {
        case .modelMissing(let name): return "The \(name) model isn't in this build."
        case .failed(let message): return "Speech recognition failed: \(message)"
        case .tooLong: return "The recording is longer than the limit."
        case .cancelled: return "Cancelled."
        }
    }
}

enum SpeechEngines {
    /// The offline models when the engine is built in, else the stub.
    static func make() -> SpeechEngine {
        #if canImport(OfflineSpeech)
        return OfflineSpeechEngine()
        #else
        return StubSpeechEngine()
        #endif
    }

    /// The model the settings pick for a language.
    static func model(_ engine: SpeechEngine, language: SpeechLanguage, tier: SpeechTier) -> SpeechModelInfo? {
        let models = engine.models.filter { $0.language == language }
        return models.first { $0.tier == tier } ?? models.first { $0.tier == .fast } ?? models.first
    }
}

/// Stands in for the offline engine until it's built in, so the session, keyboard and History can be used and tested:
/// it "hears" only how much was said (the energy detector's speech) and writes a fixed sentence of about that length.
final class StubSpeechEngine: SpeechEngine, @unchecked Sendable {
    let name = "Stub engine (no models yet)"
    let isStub = true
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
