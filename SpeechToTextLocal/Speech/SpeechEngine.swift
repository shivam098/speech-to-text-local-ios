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

/// The app's side of the offline speech engine (`OfflineSpeech.DictationEngine`, in `OfflineSpeechEngine`), which the
/// tests replace with a stand-in. Formatting isn't asked of the engine: the keyboard formats with the text box as
/// context.
protocol SpeechEngine: AnyObject, Sendable {
    /// Shown in the app ("Offline models").
    var name: String { get }
    var models: [SpeechModelInfo] { get }
    /// The model's files ship inside the app.
    func isInstalled(_ model: SpeechModelInfo) -> Bool
    func load(_ model: SpeechModelInfo, allowGPU: Bool) async throws
    func unload() async
    /// 16 kHz mono samples to raw text (empty when nothing was said).
    func transcribe(_ samples: [Float], options: EngineOptions) async throws -> String
    func makeStream(options: EngineOptions) async throws -> SpeechStreaming
    /// One-time setup before the first load, with the app in the foreground (it sets up Metal).
    func warmUp() async
    /// The engines' licence notices, for the Acknowledgements screen.
    var notices: String { get }
    /// The engines' names and versions ("whisper.cpp": "1.9.5").
    var versions: [String: String] { get }
}

extension SpeechEngine {
    func warmUp() async {}
    var notices: String { "" }
    var versions: [String: String] { [:] }
}

enum SpeechEngineError: LocalizedError, Equatable {
    case modelMissing(String)
    case failed(String)
    case tooLong
    case cancelled
    /// The engine hasn't started since the app was launched, and it starts only with the app on screen.
    case needsForeground

    var errorDescription: String? {
        switch self {
        case .modelMissing(let name): return "The \(name) model isn't in this build."
        case .failed(let message): return "Speech recognition failed: \(message)"
        case .tooLong: return "The recording is longer than the limit."
        case .cancelled: return "Cancelled."
        case .needsForeground: return "Open Speech To Text Local once to start its speech engine, then try again."
        }
    }
}

enum SpeechEngines {
    /// The offline models bundled in the app.
    static func make() -> SpeechEngine {
        OfflineSpeechEngine()
    }

    /// The model the settings pick for a language.
    static func model(_ engine: SpeechEngine, language: SpeechLanguage, tier: SpeechTier) -> SpeechModelInfo? {
        let models = engine.models.filter { $0.language == language }
        return models.first { $0.tier == tier } ?? models.first { $0.tier == .fast } ?? models.first
    }
}
