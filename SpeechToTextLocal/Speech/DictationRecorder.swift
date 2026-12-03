import DictationKit
import Foundation
import ThumbFreeCore

/// How a dictation ended, as the recorder saw it.
enum RecorderOutcome: Equatable, Sendable {
    /// The phrases, in order, each cleaned and with listed words spelled as listed.
    case text([String])
    case empty
    case cancelled
    case failed(String)
}

/// One dictation, as the Mac's ThumbFree records it: the audio between start and stop; while it's spoken, a preview
/// and (with "type as I speak") phrases finished at each pause, which never change once given; when it's stopped,
/// the rest transcribed at final quality, cut at pauses into pieces the model takes.
///
/// - Models that aren't streaming re-read the audio after the last finished phrase every half second
///   (`DictationPreview`).
/// - A streaming model hears the audio as it comes, one stream per phrase; a pause finishes the stream.
/// - Hindi + English accurate takes seconds per read on the CPU: the engine's stream shows the fast model's reading
///   while it's spoken, and the whole dictation is read once at the end (`SpeechModelInfo.readsOnceAtTheEnd`).
actor DictationRecorder {
    struct Config: Sendable {
        let requestID: UUID
        let model: SpeechModelInfo
        let vocabulary: [String]
        let typeAsISpeak: Bool
        let livePreview: Bool
        /// A dictation in the app with no session: it may use the GPU while the app is active.
        let prefersGPU: Bool
        let maxSeconds: Double
    }

    static let sampleRate = 16_000
    static let phrasePauseMs = 700
    /// Audio is given to a streaming model this far behind: a pause found later still falls after what it heard.
    static let streamLagSamples = sampleRate / 5

    /// An engine stream and, if it runs on the GPU, its tracking: iOS allows no GPU work in the background, so it's
    /// stopped as the app resigns active, and heard again on the CPU.
    private struct LiveStream {
        let engine: SpeechStreaming
        let token: UUID?
        let stopped: StopFlag
    }

    nonisolated let config: Config
    nonisolated let buffer: SampleBuffer
    private let host: EngineHost
    private let report: @Sendable (_ phrases: [String], _ partial: String) -> Void
    /// `GPUAccess.revocationCount` when the dictation began: once the app has resigned active, the rest of the
    /// dictation stays on the CPU (no model reloads back and forth).
    private nonisolated let gpuEpoch: Int
    private var loop: Task<Void, Never>?
    private var finalWork: Task<[String], Error>?
    private var stopping = false
    private var finishing = false
    private var cancelled = false
    private var failure: Error?
    private var preview: DictationPreview?
    private var stream: LiveStream?
    private var streamFed = 0
    private var phraseStart = 0
    private var streamedPhrases: [String] = []
    private var streamPartial = ""

    init(
        config: Config,
        host: EngineHost,
        report: @escaping @Sendable (_ phrases: [String], _ partial: String) -> Void
    ) {
        self.config = config
        self.host = host
        self.report = report
        gpuEpoch = host.gpu.revocationCount
        // A little past the limit: the session stops the dictation on its next tick.
        buffer = SampleBuffer(maxSeconds: config.maxSeconds + 5)
    }

    /// Asked at each engine call (the host decides with the app's state at that moment).
    private nonisolated var prefersGPU: Bool {
        config.prefersGPU && host.gpu.revocationCount == gpuEpoch
    }

    /// The engine's own limit, past the session's (which stops the dictation first).
    private nonisolated var engineMaxSeconds: Double { config.maxSeconds + 30 }

    /// The engine's stream: a streaming model's words, or the fast model's preview for one that reads once at the end.
    private var usesStream: Bool {
        config.model.streamsWordByWord
            ? config.typeAsISpeak || config.livePreview
            : config.model.readsOnceAtTheEnd && config.livePreview
    }

    private var usesPreview: Bool {
        !config.model.streamsWordByWord && !config.model.readsOnceAtTheEnd
            && (config.typeAsISpeak || config.livePreview)
    }

    /// The longest piece the model is given: Whisper (Hindi + English) reads 14 s at a time, the others 30 s.
    private var maxPieceMs: Int {
        config.model.language == .hindiEnglish ? Decoding.maxPieceSamples * 1000 / Self.sampleRate : 30_000
    }

    func start() {
        loop = Task { await self.run() }
    }

    /// Stops recording (the caller has stopped feeding the buffer) and transcribes what's left. Everything the
    /// dictation holds is let go once it's done.
    func finish() async -> RecorderOutcome {
        stopping = true
        finishing = true
        await loop?.value
        defer { cleanUp() }
        if cancelled {
            return .cancelled
        }

        if let failure {
            return .failed(Self.describe(failure))
        }

        // A task of its own, so ✕ stops the engine mid-read (a slow model can take a minute).
        let work = Task { try await self.finalPhrases() }
        finalWork = work
        do {
            let phrases = try await work.value.filter { !$0.isEmpty }
            if cancelled {
                return .cancelled
            }

            return phrases.isEmpty ? .empty : .text(phrases)
        } catch {
            return cancelled ? .cancelled : .failed(Self.describe(error))
        }
    }

    /// Stops the dictation where it is; nothing is transcribed after. Lets go of what it holds (at the end of
    /// `finish()` if that's running).
    func cancel() {
        cancelled = true
        loop?.cancel()
        finalWork?.cancel()
        // A stream's last read stops too (it doesn't follow its task).
        closeStream()
        if !finishing {
            cleanUp()
        }
    }

    /// Lets go of the stream (and its model), the preview, the tasks and the audio.
    private func cleanUp() {
        closeStream()
        preview = nil
        finalWork = nil
        loop = nil
        buffer.release()
    }

    private func run() async {
        do {
            if usesStream {
                try await openStream()
            } else {
                try await host.preload(config.model, prefersGPU: prefersGPU)
                if usesPreview, !stopping, !cancelled {
                    preview = makePreview()
                }
            }
        } catch {
            if !cancelled {
                failure = error
            }

            return
        }

        guard usesStream || usesPreview else { return }
        while !stopping && !cancelled {
            do {
                if usesStream {
                    try await streamStep()
                } else {
                    try await previewStep()
                }
            } catch {
                guard !cancelled else { return }
                Log.speech.error("preview failed: \(Self.describe(error), privacy: .public)")
                if usesStream {
                    failure = error
                    return
                }
            }

            await pause(milliseconds: usesStream ? 200 : 500)
        }
    }

    /// Sleeps, waking early when the dictation is stopped.
    private func pause(milliseconds: Int) async {
        var left = milliseconds
        while left > 0 && !stopping && !cancelled {
            try? await Task.sleep(nanoseconds: 50_000_000)
            left -= 50
        }
    }

    private nonisolated func prepare(_ raw: String?, samples: Int) -> String {
        Self.prepare(raw, samples: samples, config: config)
    }

    private static func prepare(_ raw: String?, samples: Int, config: Config) -> String {
        DictationText.prepare(
            raw, samples: samples, vocabulary: config.vocabulary, streaming: config.model.streamsWordByWord,
            vocabularyPrompted: config.model.language == .hindiEnglish)
    }

    /// One piece of audio, read by the host with this dictation's model.
    private nonisolated func read(_ audio: [Float]) async throws -> String {
        try await host.transcribe(
            audio, model: config.model, prefersGPU: prefersGPU, vocabulary: config.vocabulary,
            maxSeconds: engineMaxSeconds)
    }

    // MARK: Models that aren't streaming

    /// The preview's reads go to the host, not through the recorder, so the two don't hold each other.
    private func makePreview() -> DictationPreview {
        let config = self.config
        let read: @Sendable ([Float]) async throws -> String = { [weak self] audio in
            guard let self else { throw SpeechEngineError.cancelled }
            return Self.prepare(try await self.read(audio), samples: audio.count, config: config)
        }

        return DictationPreview(
            transcribe: { audio in config.livePreview ? try await read(audio) : "" },
            detect: { audio in EnergyVAD(sampleRate: Self.sampleRate).detect(audio) },
            sampleRate: Self.sampleRate,
            phrasePauseMs: config.typeAsISpeak ? Self.phrasePauseMs : nil,
            commit: read)
    }

    private func previewStep() async throws {
        guard let preview else { return }
        _ = try await preview.update(buffer.samples(from: preview.committedSamples))
        guard !cancelled else { return }
        if config.typeAsISpeak {
            report(preview.phrases, preview.tentative)
        } else {
            // Only the preview: the model reads everything once the dictation is stopped.
            report([], LiveText.join(preview.phrases, preview.tentative))
        }
    }

    // MARK: Streams

    /// A new stream for the phrase being spoken (from `phraseStart`), from the host, with this dictation's model. On
    /// the GPU, it's stopped if the app resigns active.
    private func openStream() async throws {
        streamFed = phraseStart
        let (made, usesGPU) = try await host.makeStream(
            model: config.model, prefersGPU: prefersGPU, vocabulary: config.vocabulary, maxSeconds: engineMaxSeconds)
        guard !cancelled else {
            made.cancel()
            throw SpeechEngineError.cancelled
        }

        let stopped = StopFlag()
        let token = usesGPU
            ? host.gpu.track {
                stopped.raise()
                made.cancel()
            }
            : nil
        stream = LiveStream(engine: made, token: token, stopped: stopped)
    }

    private func closeStream() {
        guard let stream else { return }
        self.stream = nil
        host.gpu.untrack(stream.token)
        stream.engine.cancel()
    }

    /// The stream, opened again on the CPU (from `phraseStart`) if iOS's rule stopped it on the GPU.
    private func liveStream() async throws -> SpeechStreaming? {
        if let current = stream, current.stopped.isSet {
            closeStream()
            Log.speech.info("a stream on the GPU was stopped as the app resigned active: starting it again on the CPU")
            try await openStream()
        }

        return stream?.engine
    }

    private func streamStep() async throws {
        if config.model.readsOnceAtTheEnd {
            await previewOnlyStep()
            return
        }

        guard let current = try await liveStream(), !stopping, !cancelled else { return }
        let total = buffer.count

        if config.typeAsISpeak {
            let audio = buffer.samples(from: phraseStart, to: total)
            let speech = EnergyVAD(sampleRate: Self.sampleRate).detect(audio)
            let pause = Self.sampleRate * Self.phrasePauseMs / 1000
            if let end = DictationPreview.findPhraseEnd(speech, audio.count, Self.sampleRate, pause) {
                // A pause ends the phrase: it's heard to its end, kept, and the next phrase gets a new stream.
                let text = try await finishPhrase(upTo: phraseStart + end)
                if !text.isEmpty {
                    streamedPhrases.append(text)
                }

                phraseStart += end
                streamPartial = ""
                if !cancelled {
                    try await openStream()
                }

                reportStream()
                return
            }
        }

        feed(current, upTo: max(streamFed, total - Self.streamLagSamples))
        streamPartial = prepare(current.partialText, samples: 0)
        reportStream()
    }

    /// The phrase's stream given the audio to `end` and finished. A stream that iOS's rule stopped on the GPU hears
    /// the phrase again on the CPU.
    private func finishPhrase(upTo end: Int) async throws -> String {
        while true {
            if stream == nil {
                try await openStream()
            }

            guard let current = try await liveStream() else { return "" }
            feed(current, upTo: end)
            let stopped = stream?.stopped
            do {
                let text = try await current.finish()
                closeStream()
                return prepare(text, samples: 0)
            } catch {
                guard stopped?.isSet == true, !cancelled, !Task.isCancelled else {
                    closeStream()
                    throw error
                }
            }
        }
    }

    /// The accurate Hindi + English model: the engine's stream shows the fast model's reading; nothing is typed until
    /// the whole dictation is read at the end.
    private func previewOnlyStep() async {
        let current: SpeechStreaming?
        do {
            current = try await liveStream()
        } catch {
            // Only the preview stops: the read at the end doesn't need it.
            Log.speech.error("the preview didn't start again on the CPU: \(Self.describe(error), privacy: .public)")
            closeStream()
            return
        }

        guard let current, !stopping, !cancelled else { return }
        let total = buffer.count
        feed(current, upTo: total)
        report([], prepare(current.partialText, samples: total))
    }

    private func feed(_ stream: SpeechStreaming, upTo end: Int) {
        guard end > streamFed else { return }
        let audio = buffer.samples(from: streamFed, to: end)
        for start in stride(from: 0, to: audio.count, by: 1_600) {
            stream.accept(Array(audio[start..<min(audio.count, start + 1_600)]))
        }

        streamFed += audio.count
    }

    private func reportStream() {
        if config.typeAsISpeak {
            report(streamedPhrases, config.livePreview ? streamPartial : "")
        } else {
            report([], LiveText.join(streamedPhrases, streamPartial))
        }
    }

    // MARK: The end

    private func finalPhrases() async throws -> [String] {
        let total = buffer.count
        if config.model.streamsWordByWord && usesStream {
            // The phrase being spoken is heard to the end by its stream.
            let last = try await finishPhrase(upTo: total)
            return streamedPhrases + [last]
        }

        // The accurate model's preview is done; it lets go of its model before the read.
        closeStream()
        var result: [String] = []
        var from = 0
        if config.typeAsISpeak, let preview {
            result += preview.phrases
            from = min(preview.committedSamples, total)
        }

        preview = nil
        let tail = buffer.samples(from: from, to: total)
        let speech = EnergyVAD(sampleRate: Self.sampleRate).detect(tail)
        for piece in SpeechSegments.chunk(tail, speech, sampleRate: Self.sampleRate, maxMs: maxPieceMs, padMs: 200) {
            if cancelled || Task.isCancelled {
                throw SpeechEngineError.cancelled
            }

            // On the GPU when allowed; a read the app's leaving stops is read again on the CPU (`EngineHost`).
            result.append(prepare(try await read(piece), samples: piece.count))
        }

        return result
    }

    static func describe(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}
