import Foundation

/// Offline dictation: loads one of the catalog's models and turns speech into text, on the device. One model is loaded
/// at a time; its calls run one after another on the engine's own background queue, never on the caller's thread.
///
/// ```swift
/// let engine = DictationEngine()                      // the app's bundled Models folder
/// let model = SpeechModelCatalog.model(language: .hindiEnglish, tier: .fast)
/// try await engine.load(model, allowGPU: true)
/// let text = try await engine.transcribe(samples: audio, sampleRate: 48_000, options: TranscriptionOptions())
/// ```
public actor DictationEngine {
    /// Where the models are: the folder given to `init`, else `SpeechModelCatalog.bundledModelsDirectory`.
    public nonisolated let modelsDirectory: URL?

    nonisolated let speech = SpeechQueue()
    private let gate = AsyncGate()
    var current: LoadedModel?

    /// Counts the loads begun and `unload()` calls: a load publishes its model only if neither has changed since.
    private var generation = 0

    /// Counts `unload()` calls: a load waiting its turn (at the gate) when one comes gives up.
    private var unloads = 0

    /// Set by `unload()`: the load in progress doesn't start reading its model if it hasn't yet.
    private var loading: Flag?

    /// Threads for a model: two thirds of the cores (4 on a 6-core iPhone), from 2 to 8.
    static let threads = min(max(ProcessInfo.processInfo.activeProcessorCount * 2 / 3, 2), 8)

    /// - Parameter modelsDirectory: The folder with the models, laid out as `scripts/fetch-models.sh` makes it; nil
    ///   for the app's bundled ones (`SpeechModelCatalog.bundledModelsDirectory`).
    public init(modelsDirectory: URL? = nil) {
        self.modelsDirectory = modelsDirectory ?? SpeechModelCatalog.bundledModelsDirectory
    }

    /// The model `load` loaded, until `unload`.
    public var loadedModel: SpeechModel? { current?.spec.model }

    /// The loaded model runs on the GPU: a Hindi + English model loaded with `allowGPU`, on an iPhone (never in the
    /// Simulator, whose Metal can't run whisper.cpp), in a process whose ggml has Metal (see `warmUp(allowGPU:)`).
    public var loadedModelUsesGPU: Bool { current?.usesGPU ?? false }

    /// The catalog's models that are in `modelsDirectory`.
    public nonisolated var installedModels: [SpeechModel] {
        modelsDirectory.map { SpeechModelCatalog.installed(in: $0) } ?? []
    }

    /// Loads `model` (and the voice activity model) from `modelsDirectory`, replacing the loaded one. Loading the
    /// loaded model again does nothing, unless `allowGPU` changes where a Hindi + English model runs: iOS doesn't let
    /// an app in the background use the GPU, so load with `allowGPU: false` before going there. `allowGPU: true` says
    /// the app is in the foreground: the process's first load of a model that uses ggml (all but English live) sets
    /// ggml up then, with Metal, unless `warmUp(allowGPU:)` has. Throws `DictationError.modelMissing` when a file isn't
    /// installed, `.engineFailure` when an engine rejects it and `.cancelled` when the task is cancelled or `unload()`
    /// is called while it loads or waits for another load.
    public func load(_ model: SpeechModel, allowGPU: Bool) async throws {
        guard let spec = model.spec else { throw DictationError.modelMissing(model.id) }
        let epoch = unloads
        try await acquire()
        defer { gate.release() }
        guard unloads == epoch else { throw DictationError.cancelled }
        if let current, current.spec.id == spec.id, current.usesGPU == LoadedModel.usesGPU(spec, allowGPU: allowGPU) {
            return
        }

        try await replace(spec, allowGPU: allowGPU, epoch: epoch)
    }

    /// Frees the loaded model (a stream still running keeps it until it's finished). A `load` in progress, or waiting
    /// for one, throws `DictationError.cancelled`.
    public func unload() {
        current = nil
        generation += 1
        unloads += 1
        loading?.set(true)
    }

    /// The text of a recording (mono, any sample rate), with the loaded model: cut at pauses into pieces the model
    /// takes, as the Mac reads a dictation, then formatted as `options` say. Throws `DictationError.tooLong` past
    /// `options.maxSeconds`, `.engineFailure` when no model is loaded or it fails, and `.cancelled` when the task is
    /// cancelled. With `options.allowGPU` false, a model loaded for the GPU is loaded again for the CPU first.
    public func transcribe(samples: [Float], sampleRate: Double, options: TranscriptionOptions) async throws -> String {
        try await transcribeResult(samples: samples, sampleRate: sampleRate, options: options).text
    }

    /// `transcribe`, with the phrases the text was made from.
    public func transcribeResult(samples: [Float], sampleRate: Double, options: TranscriptionOptions) async throws
        -> DictationResult {
        guard sampleRate.isFinite, sampleRate >= 1000 else {
            throw DictationError.engineFailure("Unsupported sample rate: \(sampleRate) Hz.")
        }

        if options.maxSeconds > 0, Double(samples.count) / sampleRate > options.maxSeconds {
            throw DictationError.tooLong
        }

        let loaded = try await ready(allowGPU: options.allowGPU)
        let pipeline = TextPipeline(options, loaded.spec)
        let job = Flag()
        return try await speech.run(cancel: job) {
            let audio = try Resampler.convert(samples, from: sampleRate)
            let phrases = try loaded.phrases(audio, pipeline, cancel: job).filter { !$0.isEmpty }
            let ended = pipeline.finalPhrases(phrases)
            return DictationResult(text: pipeline.finalText(ended), phrases: ended)
        }
    }

    /// A dictation from the microphone with the loaded model (see `DictationStream`). With `options.allowGPU` false,
    /// a model loaded for the GPU is loaded again for the CPU first. Throws `DictationError.engineFailure` when no
    /// model is loaded.
    public func makeStream(options: TranscriptionOptions) async throws -> DictationStream {
        let loaded = try await ready(allowGPU: options.allowGPU)
        let stream = DictationStream(model: loaded, options: options, speech: speech)
        try await speech.run { try stream.open() }
        return stream
    }

    /// Sets up ggml, the library under the Hindi + English models and the voice activity model that all but English
    /// live use, in the background, and returns when it's done. ggml is set up once per process, by this or by the
    /// first load that needs it, and on an iPhone that setup decides whether the process ever uses the GPU: with
    /// `allowGPU`, ggml's Metal backend compiles its shaders and runs a first GPU command, which iOS doesn't allow an
    /// app in the background; without it, Metal is never touched, and every model in the process runs on the CPU.
    ///
    /// Call it while the app is active, as its scene becomes active (an app can be launched in the background), to
    /// have the GPU for Hindi + English and a quicker first load. Calling it again, or after a load, changes nothing.
    /// In the Simulator ggml never uses Metal.
    /// - Parameter allowGPU: false sets ggml up for the CPU only (what a first load with `allowGPU: false` does).
    public static func warmUp(allowGPU: Bool = true) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            Ggml.warmUp(metal: allowGPU) { continuation.resume() }
        }
    }

    /// ggml has been set up in this process (`warmUp(allowGPU:)`, or a load).
    public static var isWarmedUp: Bool { Ggml.metal != nil }

    /// ggml was set up with Metal, so a Hindi + English model loaded with `allowGPU` runs on the GPU: false before the
    /// setup, after one for the CPU only and in the Simulator.
    public static var isGPUAvailable: Bool { Ggml.metal == true }

    /// The engines' versions, for an about screen: whisper.cpp, sherpa-onnx and ONNX Runtime.
    public static var engineVersions: [String: String] {
        [
            "whisper.cpp": WhisperRecognizer.version,
            "sherpa-onnx": Sherpa.version,
            "onnxruntime": Sherpa.onnxruntimeVersion,
        ]
    }

    // MARK: Private

    /// The loaded model, waiting for a load in progress; loaded again for the CPU when the GPU isn't allowed. The GPU
    /// copy is let go before the CPU one loads (it isn't referenced here meanwhile), so the two aren't in memory
    /// together, unless a stream still running holds it.
    private func ready(allowGPU: Bool) async throws -> LoadedModel {
        try await acquire()
        defer { gate.release() }
        guard let spec = current?.spec else {
            throw DictationError.engineFailure("No speech model is loaded: call load(_:allowGPU:) first.")
        }

        if current?.usesGPU == true && !allowGPU {
            try await replace(spec, allowGPU: false, epoch: unloads)
        }

        guard let current else { throw DictationError.cancelled }
        return current
    }

    /// With the gate held: drops the loaded model and loads `spec`, unless `unload()` has been called since `epoch`.
    private func replace(_ spec: ModelSpec, allowGPU: Bool, epoch: Int) async throws {
        guard let directory = modelsDirectory else {
            throw DictationError.modelMissing(spec.id)
        }

        current = nil
        generation += 1
        let mine = generation
        let threads = Self.threads
        let stop = Flag()
        loading = stop
        defer {
            if loading === stop {
                loading = nil
            }
        }

        let loaded = try await speech.run(cancel: stop) {
            try LoadedModel.load(spec, from: directory, useGPU: allowGPU, threads: threads)
        }

        // `unload()` was called meanwhile.
        guard generation == mine, unloads == epoch else { throw DictationError.cancelled }
        current = loaded
    }

    private func acquire() async throws {
        do {
            try await gate.acquire()
        } catch {
            throw DictationError.cancelled
        }
    }
}
