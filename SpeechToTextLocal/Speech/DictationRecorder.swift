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
    private var stopping = false
    private var cancelled = false
    private var failure: Error?
    private var preview: DictationPreview?
    private var stream: SpeechStreaming?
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
        // A little past the limit: the session stops the dictation on its next tick.
        buffer = SampleBuffer(maxSeconds: config.maxSeconds + 5)
        gpu = OSAllocatedUnfairLock(initialState: config.allowGPU)
    }

    /// The app has left the screen: the rest of the dictation, its final transcription too, runs on the CPU.
    nonisolated func stopUsingGPU() {
        gpu.withLock { $0 = false }
    }

    private nonisolated var allowGPU: Bool { gpu.withLock { $0 } }

    /// Read at each call to the engine: a dictation still going when the app leaves the screen moves to the CPU.
    private nonisolated var options: EngineOptions {
        EngineOptions(vocabulary: config.vocabulary, allowGPU: allowGPU, maxSeconds: config.maxSeconds + 30)
    }

    private var usesStream: Bool {
        config.model.streamsWordByWord && (config.typeAsISpeak || config.livePreview)
    }

    private var usesPreview: Bool {
        !config.model.streamsWordByWord && (config.typeAsISpeak || config.livePreview)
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

        do {
            let phrases = try await finalPhrases().filter { !$0.isEmpty }
            return phrases.isEmpty ? .empty : .text(phrases)
        } catch {
            return cancelled ? .cancelled : .failed(Self.describe(error))
        }
    }

    func cancel() {
        cancelled = true
        stream?.cancel()
        stream = nil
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
            feed(current, upTo: audio.count)
            let text = prepare(try await current.finish(), samples: 0)
            stream = nil
            return streamedPhrases + [text]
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
            if cancelled {
                throw SpeechEngineError.cancelled
            }

            let text = try await host.engine.transcribe(piece, options: options)
            result.append(prepare(text, samples: piece.count))
        }

        return result
    }

    static func describe(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}
