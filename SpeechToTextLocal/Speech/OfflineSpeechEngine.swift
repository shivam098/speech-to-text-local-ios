import DictationKit
import Foundation
import OfflineSpeech

/// The offline models (`OfflineSpeech`): bundled in the app, except English, live (Apple's dictation model, part of
/// iOS). The only file that imports the engine: it re-ports some of ThumbFree's text types, so it must not meet
/// ThumbFreeCore in one file.
final class OfflineSpeechEngine: SpeechEngine, @unchecked Sendable {
    let name = "Offline models"
    private let engine = DictationEngine()

    var models: [SpeechModelInfo] { SpeechModelCatalog.all.compactMap(Self.info) }

    func isInstalled(_ model: SpeechModelInfo) -> Bool {
        guard let spec = Self.spec(model), let folder = SpeechModelCatalog.bundledModelsDirectory else { return false }
        return SpeechModelCatalog.isInstalled(spec, in: folder)
    }

    func load(_ model: SpeechModelInfo, allowGPU: Bool) async throws {
        guard let spec = Self.spec(model) else { throw SpeechEngineError.modelMissing(model.label) }
        do {
            try await engine.load(spec, allowGPU: allowGPU)
        } catch {
            throw Self.mapped(error)
        }
    }

    func loadedModelUsesGPU() async -> Bool {
        await engine.loadedModelUsesGPU
    }

    func unload() async {
        await engine.unload()
    }

    func transcribe(_ samples: [Float], options: EngineOptions) async throws -> String {
        do {
            return try await engine.transcribe(samples: samples, sampleRate: 16_000, options: Self.options(options))
        } catch {
            throw Self.mapped(error)
        }
    }

    func makeStream(options: EngineOptions) async throws -> SpeechStreaming {
        do {
            return StreamAdapter(try await engine.makeStream(options: Self.options(options)))
        } catch {
            throw Self.mapped(error)
        }
    }

    func warmUp(allowGPU: Bool) async {
        await DictationEngine.warmUp(allowGPU: allowGPU)
    }

    var isWarmedUp: Bool { DictationEngine.isWarmedUp }

    var isGPUAvailable: Bool { DictationEngine.isGPUAvailable }

    var notices: String { OfflineSpeechNotices.text }

    var versions: [String: String] { DictationEngine.engineVersions }

    private static func info(_ model: SpeechModel) -> SpeechModelInfo? {
        guard let language = SpeechLanguage(rawValue: model.language.rawValue),
              let tier = SpeechTier(rawValue: model.tier.rawValue) else { return nil }
        return SpeechModelInfo(
            id: model.id, label: model.label, language: language, tier: tier, approxBytes: model.approxBytes,
            streamsWordByWord: model.streamsWordByWord, recommendedMemoryGB: model.recommendedMemoryGB)
    }

    private static func spec(_ model: SpeechModelInfo) -> SpeechModel? {
        SpeechModelCatalog.all.first { $0.id == model.id }
    }

    /// Formatting happens where the text is typed (the keyboard knows the text box), so the engine returns plain text.
    /// The recorder ends phrases itself, so a stream is one phrase (or, for Hindi + English accurate, only a preview).
    private static func options(_ options: EngineOptions) -> TranscriptionOptions {
        var result = TranscriptionOptions(
            vocabulary: options.vocabulary, smartFormatting: false, allowGPU: options.allowGPU,
            maxSeconds: options.maxSeconds)
        result.liveTyping = false
        return result
    }

    /// The engine's errors in the app's words (`SpeechEngineError`): a failure of the engine itself (an audio converter
    /// that failed, a model that was closed) is shown with the engine's message.
    fileprivate static func mapped(_ error: Error) -> Error {
        guard let error = error as? DictationError else { return error }
        switch error {
        case .modelMissing(let name): return SpeechEngineError.modelMissing(name)
        case .engineFailure(let message): return SpeechEngineError.failed(message)
        case .cancelled: return SpeechEngineError.cancelled
        case .tooLong: return SpeechEngineError.tooLong
        }
    }
}

private final class StreamAdapter: SpeechStreaming, @unchecked Sendable {
    private let stream: DictationStream

    init(_ stream: DictationStream) {
        self.stream = stream
    }

    func accept(_ samples: [Float]) {
        stream.accept(samples, sampleRate: 16_000)
    }

    var partialText: String { stream.partialText }

    func finish() async throws -> String {
        do {
            return try await stream.finish()
        } catch {
            throw OfflineSpeechEngine.mapped(error)
        }
    }

    func cancel() {
        stream.cancel()
    }
}
