import Foundation

/// The serial queue an engine's models run on (the Mac's speech thread): one model call at a time, at user-initiated
/// priority, off the caller's thread and the actor's executor.
final class SpeechQueue: @unchecked Sendable {
    let queue = DispatchQueue(label: "OfflineSpeech.speech", qos: .userInitiated)

    /// Runs `work` on the queue. Cancelling the calling task sets `cancel` (the work checks it, and whisper.cpp stops
    /// at its next step), and the call then throws `DictationError.cancelled`. Errors come out as `DictationError`.
    func run<T>(cancel: Flag = Flag(), _ work: @escaping () throws -> T) async throws -> T {
        let result: Result<T, Error> = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Result<T, Error>, Never>) in
                queue.async {
                    if cancel.isSet {
                        continuation.resume(returning: .failure(DictationError.cancelled))
                    } else {
                        continuation.resume(returning: Result { try work() })
                    }
                }
            }
        } onCancel: {
            cancel.set(true)
        }

        switch result {
        case let .success(value):
            if cancel.isSet {
                throw DictationError.cancelled
            }

            return value
        case let .failure(error):
            throw cancel.isSet ? DictationError.cancelled : DictationError.from(error)
        }
    }
}

/// A loaded model with its voice activity model, owned by the engine and by the streams made from it: it stays in
/// memory until neither uses it. Runs on the speech queue only (its methods aren't thread-safe across calls).
final class LoadedModel: @unchecked Sendable {
    let spec: ModelSpec
    let directory: URL
    let recognizer: Recognizer
    let detector: SpeechDetector?
    let threads: Int

    /// The model was loaded for the GPU (Metal): Whisper models when allowed.
    let usesGPU: Bool

    /// The fast Hindi + English model, which shows the accurate one's text while you speak (loaded with the first
    /// stream; see `previewModel()`).
    private var preview: LoadedModel??

    init(
        spec: ModelSpec, directory: URL, recognizer: Recognizer, detector: SpeechDetector?, threads: Int, usesGPU: Bool
    ) {
        self.spec = spec
        self.directory = directory
        self.recognizer = recognizer
        self.detector = detector
        self.threads = threads
        self.usesGPU = usesGPU
    }

    deinit {
        recognizer.close()
        detector?.close()
    }

    /// Whether `spec` runs on the GPU (Metal) when the caller allows it: Whisper models only (sherpa-onnx runs on the
    /// CPU), in a process whose ggml setup has Metal or is still to come (see `Ggml`), and never in the Simulator. Its
    /// GPU is an Apple2-family device without the SIMD-group operations ggml's kernels use, and its Metal driver traps
    /// on ggml's model buffers; whisper.cpp's iOS example uses the CPU there too.
    static func usesGPU(_ spec: ModelSpec, allowGPU: Bool) -> Bool {
        allowGPU && spec.engine == .whisper && Ggml.platformRunsMetal && Ggml.metal != false
    }

    /// Speech queue: loads `spec` from `directory`. Throws `DictationError.modelMissing` when a file is missing or has
    /// the wrong size, `.engineFailure` when an engine rejects it.
    static func load(_ spec: ModelSpec, from directory: URL, useGPU: Bool, threads: Int) throws -> LoadedModel {
        let needed = spec.files.map(\.path) + (spec.engine.isLive ? [] : [ModelSpec.vad.path])
        for path in needed where !ModelSpec.hasFile(path, in: directory) {
            throw DictationError.modelMissing(directory.appendingPathComponent(path).path)
        }

        do {
            // ggml's setup for the Whisper model or the voice activity model, if this process hasn't had it: with Metal
            // only when the caller allows the GPU, so a load for the CPU never touches Metal.
            if !spec.engine.isLive {
                Ggml.wait(metal: useGPU)
            }

            let gpu = usesGPU(spec, allowGPU: useGPU)
            let recognizer: Recognizer
            switch spec.engine {
            case .whisper:
                recognizer = try WhisperRecognizer(
                    modelPath: spec.path(in: directory).path,
                    options: RecognizerOptions(threads: threads, audioContextSize: Decoding.finalAudioContext),
                    useGPU: gpu)
            case .parakeet:
                recognizer = try ParakeetRecognizer.load(spec.path(in: directory).path, threads: min(threads, 4))
            case .appleDictation:
                guard #available(iOS 26.0, *) else {
                    throw SpeechError.invalidData("English, live needs iOS 26 or later. Choose English (fast).")
                }

                recognizer = try AppleDictationRecognizer.load()
            }

            let detector = spec.engine.isLive
                ? nil : try SpeechDetector(modelPath: directory.appendingPathComponent(ModelSpec.vad.path).path)
            return LoadedModel(
                spec: spec, directory: directory, recognizer: recognizer, detector: detector, threads: threads,
                usesGPU: gpu)
        } catch {
            throw DictationError.from(error)
        }
    }

    /// The speech regions in 16 kHz audio (the whole audio for a model without a voice activity model).
    func detect(_ samples: [Float]) throws -> [SpeechRegion] {
        guard let detector else {
            return samples.isEmpty ? [] : [SpeechRegion(start: 0, end: Double(samples.count) / Double(Decoding.sampleRate))]
        }

        return try detector.detect(samples)
    }

    /// One piece of audio, cleaned and vocabulary-corrected. Throws `DictationError.cancelled` when cancelled.
    func transcribe(_ samples: [Float], _ pipeline: TextPipeline, preview: Bool, prompt: String?, cancel: Flag) throws
        -> String {
        guard let text = try recognizer.transcribe(samples, preview: preview, prompt: prompt, cancel: cancel) else {
            throw DictationError.cancelled
        }

        return pipeline.prepare(text, samples: samples.count)
    }

    /// A whole recording (16 kHz) as phrases, the way the Mac reads what's left at the end of a dictation: cut at
    /// pauses into pieces the model takes (14 s for Whisper, 30 s for Parakeet), each transcribed once. The live model
    /// hears it all, 100 ms at a time.
    func phrases(_ samples: [Float], _ pipeline: TextPipeline, cancel: Flag) throws -> [String] {
        if let live = recognizer as? LiveRecognizer {
            let session = try live.startSession()
            defer { session.close() }
            for start in stride(from: 0, to: samples.count, by: Decoding.liveChunkSamples) {
                if cancel.isSet {
                    throw DictationError.cancelled
                }

                session.accept(Array(samples[start..<min(samples.count, start + Decoding.liveChunkSamples)]))
            }

            return session.finish().map { pipeline.prepare($0, samples: 0) }
        }

        let maxMs = spec.maxPieceSamples * 1000 / Decoding.sampleRate
        let pieces = SpeechSegments.chunk(
            samples, try detect(samples), sampleRate: Decoding.sampleRate, maxMs: maxMs, padMs: 200)
        return try pieces.map { try transcribe($0, pipeline, preview: false, prompt: pipeline.prompt, cancel: cancel) }
    }

    /// Speech queue: the fast Hindi + English model from the same folder, for the accurate one's live text; nil for
    /// other models or when it isn't installed. Loaded once and kept with this model.
    func previewModel() -> LoadedModel? {
        guard spec.id == ModelSpec.hinglishAccurate.id else { return nil }
        if let preview {
            return preview
        }

        let fast = ModelSpec.hinglishFast
        let loaded = SpeechModelCatalog.isInstalled(fast.model, in: directory)
            ? try? LoadedModel.load(fast, from: directory, useGPU: usesGPU, threads: threads) : nil
        preview = .some(loaded)
        return loaded
    }
}
