import DictationKit
import Foundation

/// What a transcription is given.
struct EngineOptions: Sendable, Equatable {
    /// Words I use often: a hint for the model.
    var vocabulary: [String]
    /// The GPU may be used: the app is on screen (iOS allows no GPU work in the background). Decided by `EngineHost`
    /// at the moment of each call.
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
    /// The model's files ship inside the app (English, live: this iOS has Apple's dictation model).
    func isInstalled(_ model: SpeechModelInfo) -> Bool
    /// Throws `SpeechEngineError.cancelled` when the task is cancelled or an `unload()` comes first.
    func load(_ model: SpeechModelInfo, allowGPU: Bool) async throws
    /// The loaded model runs on the GPU (a Hindi + English model, on an iPhone, set up with the GPU).
    func loadedModelUsesGPU() async -> Bool
    func unload() async
    /// 16 kHz mono samples to raw text (empty when nothing was said), with the loaded model; a model loaded for the GPU
    /// is loaded again for the CPU first when `options.allowGPU` is false. Cancelling the task stops it.
    func transcribe(_ samples: [Float], options: EngineOptions) async throws -> String
    func makeStream(options: EngineOptions) async throws -> SpeechStreaming
    /// The engine's one-time setup in this process, which decides whether the process ever uses the GPU: with
    /// `allowGPU` (only while the app is on screen) it sets up Metal; without, Metal is never touched and every model
    /// runs on the CPU. Only the first call (or load) counts.
    func warmUp(allowGPU: Bool) async
    var isWarmedUp: Bool { get }
    /// Set up with the GPU (never in the Simulator).
    var isGPUAvailable: Bool { get }
    /// The engines' licence notices, for the Acknowledgements screen.
    var notices: String { get }
    /// The engines' names and versions ("whisper.cpp": "1.9.5").
    var versions: [String: String] { get }
}

extension SpeechEngine {
    func loadedModelUsesGPU() async -> Bool { false }
    func warmUp(allowGPU: Bool) async {}
    var isWarmedUp: Bool { true }
    var isGPUAvailable: Bool { false }
    var notices: String { "" }
    var versions: [String: String] { [:] }
}

enum SpeechEngineError: LocalizedError, Equatable {
    case modelMissing(String)
    case failed(String)
    case tooLong
    case cancelled

    var errorDescription: String? {
        switch self {
        case .modelMissing(let name): return "The \(name) model isn't in this build."
        case .failed(let message):
            // The engine's own words ("The speech model was closed."), inside the app's.
            let detail = message.trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "."))
            return detail.isEmpty
                ? "The speech engine failed. Try again." : "The speech engine failed: \(detail). Try again."
        case .tooLong: return "The recording is longer than the limit."
        case .cancelled: return "Cancelled."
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
