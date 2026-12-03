import DictationKit
import Foundation
import os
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
        let allowGPU: Bool
        let maxSeconds: Double
    }

    static let sampleRate = 16_000
    static let phrasePauseMs = 700
    /// Audio is given to a streaming model this far behind: a pause found later still falls after what it heard.
    static let streamLagSamples = sampleRate / 5

    nonisolated let config: Config
    nonisolated let buffer: SampleBuffer
    /// `config.allowGPU` until the app leaves the screen, where iOS allows no GPU work.
    private nonisolated let gpu: OSAllocatedUnfairLock<Bool>
    private let host: EngineHost
    private let report: @Sendable (_ phrases: [String], _ partial: String) -> Void
    private var loop: Task<Void, Never>?
    private var finalWork: Task<[String], Error>?
    private var stopping = false
    private var cancelled = false
    private var failure: Error?
    private var preview: DictationPreview?
    private var stream: SpeechStreaming?
    private var streamFed = 0
    private var phraseStart = 0
    private var streamedPhrases: [String] = []
    private var streamPartial = ""
    /// The accurate model's preview stream was on the GPU when the app left the screen: start it again on the CPU.
    private var restartPreview = false

    init(
        config: Config,
        host: EngineHost,
        report: @escaping @Sendable (_ phrases: [String], _ partial: String) -> Void
    ) {
        self.config = config
        self.host = host
        self.report = report
        // A little past the limit: the session stops the dictation on its next tick.
        buffer = SampleBuffer(maxSeconds: config.maxSeconds + 5)
        gpu = OSAllocatedUnfairLock(initialState: config.allowGPU)
    }

    /// The app has left the screen: the rest of the dictation, its final transcription too, runs on the CPU.
    nonisolated func stopUsingGPU() {
        let wasAllowed = gpu.withLock { allowed -> Bool in
            defer { allowed = false }
            return allowed
        }

        if wasAllowed {
            Task { await self.leaveGPU() }
        }
    }

    private nonisolated var allowGPU: Bool { gpu.withLock { $0 } }

    /// Read at each call to the engine: a dictation still going when the app leaves the screen moves to the CPU.
    private nonisolated var options: EngineOptions {
        EngineOptions(vocabulary: config.vocabulary, allowGPU: allowGPU, maxSeconds: config.maxSeconds + 30)
    }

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

    /// Stops recording (the caller has stopped feeding the buffer) and transcribes what's left.
    func finish() async -> RecorderOutcome {
        stopping = true
        await loop?.value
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
            return phrases.isEmpty ? .empty : .text(phrases)
        } catch {
            return cancelled ? .cancelled : .failed(Self.describe(error))
        }
    }

    func cancel() {
        cancelled = true
        finalWork?.cancel()
        stream?.cancel()
        stream = nil
    }

    /// A stream keeps the model it was made with. The accurate model's preview may be on the GPU, which iOS stops in
    /// the background, so it starts again on the CPU, from the start of the recording. (The streaming model is English,
    /// always on the CPU.)
    private func leaveGPU() {
        guard config.model.readsOnceAtTheEnd, let stream, !stopping, !cancelled else { return }
        stream.cancel()
        self.stream = nil
        streamFed = 0
        restartPreview = true
    }

    private func run() async {
        do {
            try await host.ensureLoaded(config.model, allowGPU: allowGPU)
            guard !stopping, !cancelled else { return }
            if usesStream {
                stream = try await host.engine.makeStream(options: options)
            } else if usesPreview {
                preview = makePreview()
            } else {
                return
            }
        } catch {
            failure = error
            return
        }

        while !stopping && !cancelled {
            do {
                if usesStream {
                    try await streamStep()
                } else {
                    try await previewStep()
                }
            } catch {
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
        DictationText.prepare(
            raw, samples: samples, vocabulary: config.vocabulary, streaming: config.model.streamsWordByWord,
            vocabularyPrompted: config.model.language == .hindiEnglish)
    }

    // MARK: Models that aren't streaming

    private func makePreview() -> DictationPreview {
        let engine = host.engine
        let config = self.config
        let phrase: ([Float]) async throws -> String = { [self] audio in
            prepare(try await engine.transcribe(audio, options: options), samples: audio.count)
        }

        return DictationPreview(
            transcribe: { audio in config.livePreview ? try await phrase(audio) : "" },
            detect: { audio in EnergyVAD(sampleRate: Self.sampleRate).detect(audio) },
            sampleRate: Self.sampleRate,
            phrasePauseMs: config.typeAsISpeak ? Self.phrasePauseMs : nil,
            commit: phrase)
    }

    private func previewStep() async throws {
        guard let preview else { return }
        _ = try await preview.update(buffer.samples(from: preview.committedSamples))
        if config.typeAsISpeak {
            report(preview.phrases, preview.tentative)
        } else {
            // Only the preview: the model reads everything once the dictation is stopped.
            report([], LiveText.join(preview.phrases, preview.tentative))
        }
    }

    // MARK: Streaming models

    private func streamStep() async throws {
        if config.model.readsOnceAtTheEnd {
            await previewOnlyStep()
            return
        }

        guard let current = stream else { return }
        let total = buffer.count

        if config.typeAsISpeak {
            let audio = buffer.samples(from: phraseStart, to: total)
            let speech = EnergyVAD(sampleRate: Self.sampleRate).detect(audio)
            let pause = Self.sampleRate * Self.phrasePauseMs / 1000
            if let end = DictationPreview.findPhraseEnd(speech, audio.count, Self.sampleRate, pause) {
                // A pause ends the phrase: it's heard to its end, kept, and the next phrase gets a new stream.
                feed(current, upTo: phraseStart + end)
                let text = prepare(try await current.finish(), samples: 0)
                if !text.isEmpty {
                    streamedPhrases.append(text)
                }

                phraseStart = streamFed
                streamPartial = ""
                stream = cancelled ? nil : try await host.engine.makeStream(options: options)
                reportStream()
                return
            }
        }

        feed(current, upTo: max(streamFed, total - Self.streamLagSamples))
        streamPartial = prepare(current.partialText, samples: 0)
        reportStream()
    }

    /// The accurate Hindi + English model: the engine's stream shows the fast model's reading; nothing is typed until
    /// the whole dictation is read at the end.
    private func previewOnlyStep() async {
        if stream == nil, restartPreview {
            restartPreview = false
            do {
                let fresh = try await host.engine.makeStream(options: options)
                guard !stopping, !cancelled else {
                    fresh.cancel()
                    return
                }

                stream = fresh
            } catch {
                // Only the preview stops: the read at the end doesn't need it.
                Log.speech.error("the preview didn't start again on the CPU: \(Self.describe(error), privacy: .public)")
            }
        }

        guard let current = stream else { return }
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
        let audio = buffer.all
        if let current = stream {
            stream = nil
            if config.model.readsOnceAtTheEnd {
                // The preview is done; it lets go of its model before the accurate read.
                current.cancel()
            } else {
                feed(current, upTo: audio.count)
                return streamedPhrases + [prepare(try await current.finish(), samples: 0)]
            }
        }

        try await host.ensureLoaded(config.model, allowGPU: allowGPU)
        var result: [String] = []
        var from = 0
        if config.typeAsISpeak, let preview {
            result += preview.phrases
            from = min(preview.committedSamples, audio.count)
        }

        preview = nil
        let tail = Array(audio[from...])
        let speech = EnergyVAD(sampleRate: Self.sampleRate).detect(tail)
        for piece in SpeechSegments.chunk(tail, speech, sampleRate: Self.sampleRate, maxMs: maxPieceMs, padMs: 200) {
            if cancelled || Task.isCancelled {
                throw SpeechEngineError.cancelled
            }

            result.append(prepare(try await read(piece), samples: piece.count))
        }

        return result
    }

    /// One piece at final quality. A read on the GPU that fails because the app left the screen meanwhile (iOS stops
    /// GPU work in the background) is read again on the CPU.
    private func read(_ piece: [Float]) async throws -> String {
        let options = self.options
        do {
            return try await host.engine.transcribe(piece, options: options)
        } catch {
            guard options.allowGPU, !allowGPU, !cancelled, !Task.isCancelled else { throw error }
            Log.speech.info("the app left the screen during a read on the GPU: reading it again on the CPU")
            try await host.ensureLoaded(config.model, allowGPU: false)
            return try await host.engine.transcribe(piece, options: self.options)
        }
    }

    static func describe(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}
