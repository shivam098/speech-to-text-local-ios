import Foundation
import os

/// A finished dictation: its text and the phrases it was made from.
public struct DictationResult: Sendable, Equatable {
    /// What `finish()` and `transcribe` return.
    public let text: String

    /// The phrases in order, cleaned and vocabulary-corrected but not formatted, as ThumbFreeCore's `LiveTyping.finish`
    /// takes them. A streaming model's last phrase ends a sentence here (a comma becomes a full stop).
    public let phrases: [String]
}

/// One dictation from a microphone: audio goes in while you speak, the text so far is in `partialText`, and `finish()`
/// gives the final text. Made by `DictationEngine.makeStream(options:)`. It keeps its model in memory until it's
/// finished or cancelled, even if the engine unloads it. The streaming model hears the audio as it comes; the others
/// re-read the newest audio every half second of speech and read what's left once more at the end, as on the Mac.
public final class DictationStream: @unchecked Sendable {
    /// The model this dictation runs on.
    public let model: SpeechModel

    private let pipeline: TextPipeline
    private let speech: SpeechQueue
    private let maxSeconds: Double?
    private let liveTyping: Bool
    private let job = Flag()
    private let wake: DispatchSourceUserDataOr

    /// What `accept`, `cancel` and the getters share with the speech queue.
    private struct Shared {
        var incoming: [(samples: [Float], rate: Double)] = []
        var seconds = 0.0
        var reachedLimit = false
        var closed = false
        var cancelled = false
        var badInput: DictationError?
        var final: DictationResult?
        var partialText = ""
        var finishedPhrases: [String] = []
        var currentPhrase = ""
    }

    private let shared = OSAllocatedUnfairLock(initialState: Shared())

    // Speech queue only.
    private var loaded: LoadedModel?
    private var opened = false
    private var audio: [Float] = []
    private var base = 0
    private var lastPass = 0
    private var resampler: Resampler?
    private var session: StreamingRecognizer.Session?
    private var phrases: [String] = []
    private var preview: DictationPreview?
    private var previewFailed = false
    private var live = false
    private var shown: (phrases: Int, current: String)?
    private var result: Result<DictationResult, DictationError>?

    /// A pause this long ends a phrase while you speak (the Mac's `phrasePauseMs`).
    private static let phrasePauseMs = 700

    /// New audio a re-read waits for: half a second, as the Mac's preview timer.
    private static let passSamples = Decoding.sampleRate / 2

    init(model loaded: LoadedModel, options: TranscriptionOptions, speech: SpeechQueue) {
        model = loaded.spec.model
        self.loaded = loaded
        pipeline = TextPipeline(options, loaded.spec)
        self.speech = speech
        maxSeconds = options.maxSeconds > 0 ? options.maxSeconds : nil
        liveTyping = options.liveTyping
        wake = DispatchSource.makeUserDataOrSource(queue: speech.queue)
        wake.setEventHandler { [weak self] in self?.pump() }
        wake.activate()
    }

    deinit {
        wake.cancel()
        session?.close()
    }

    /// Adds recorded audio: mono, at any sample rate (16 kHz needs no conversion). Safe to call from the audio thread:
    /// it only copies the samples and wakes the speech queue. Audio past `TranscriptionOptions.maxSeconds` is dropped
    /// (`reachedTimeLimit` turns true), and so is audio after `finish()` or `cancel()`.
    public func accept(_ samples: [Float], sampleRate: Double) {
        guard !samples.isEmpty else { return }
        let limit = maxSeconds
        let added = shared.withLock { state -> Bool in
            if state.closed || state.reachedLimit {
                return false
            }

            guard sampleRate.isFinite, sampleRate >= 1000 else {
                if state.badInput == nil {
                    state.badInput = .engineFailure("Unsupported sample rate: \(sampleRate) Hz.")
                }

                return false
            }

            var chunk = samples
            if let limit {
                let room = Int(((limit - state.seconds) * sampleRate).rounded(.down))
                if room < chunk.count {
                    state.reachedLimit = true
                    chunk = Array(chunk.prefix(max(room, 0)))
                }
            }

            if chunk.isEmpty {
                return false
            }

            state.seconds += Double(chunk.count) / sampleRate
            state.incoming.append((chunk, sampleRate))
            return true
        }

        if added {
            wake.or(data: 1)
        }
    }

    /// The text so far, for display, formatted like the final text when `smartFormatting` is on (without the email or
    /// list layout, which waits for the end). Word by word for the streaming model. The others re-read the newest
    /// audio every half second of speech; the accurate Hindi + English model shows the fast one's reading when that's
    /// installed in the same folder, and nothing until `finish()` otherwise.
    public var partialText: String { shared.withLock { $0.partialText } }

    /// Phrases that a pause ended and that are in the final text as they are: cleaned and vocabulary-corrected but not
    /// formatted, for type-as-you-speak with ThumbFreeCore's `LiveTyping.update`. Only ever grows. Stays empty while
    /// recording with the accurate Hindi + English model, or with `liveTyping` off and a model that isn't streaming.
    public var finishedPhrases: [String] { shared.withLock { $0.finishedPhrases } }

    /// The phrase being spoken, like `finishedPhrases` but still changing.
    public var currentPhrase: String { shared.withLock { $0.currentPhrase } }

    /// Audio was dropped because the dictation reached `TranscriptionOptions.maxSeconds`: time to finish it.
    public var reachedTimeLimit: Bool { shared.withLock { $0.reachedLimit } }

    /// Seconds of audio accepted so far.
    public var recordedSeconds: Double { shared.withLock { $0.seconds } }

    /// Stops taking audio and returns the final text (see `TranscriptionOptions.smartFormatting`); calling it again
    /// returns the same text. Throws `DictationError.cancelled` after `cancel()`, or when the calling task is cancelled
    /// (which cancels the dictation).
    public func finish() async throws -> String {
        try await finishResult().text
    }

    /// `finish()`, with the phrases the text was made from.
    public func finishResult() async throws -> DictationResult {
        let state = shared.withLock { state -> (final: DictationResult?, cancelled: Bool) in
            state.closed = true
            return (state.final, state.cancelled)
        }

        if let final = state.final {
            return final
        }

        if state.cancelled {
            throw DictationError.cancelled
        }

        return try await speech.run(cancel: job) { [self] in try finishOnQueue() }
    }

    /// Stops the dictation and frees what it holds; a `finish()` still working throws `DictationError.cancelled`. Does
    /// nothing once `finish()` has returned. Safe from any thread.
    public func cancel() {
        let first = shared.withLock { state -> Bool in
            if state.cancelled || state.final != nil {
                return false
            }

            state.cancelled = true
            state.closed = true
            state.incoming = []
            return true
        }

        guard first else { return }
        job.set(true)
        speech.queue.async { [self] in
            if result == nil {
                result = .failure(.cancelled)
            }

            close()
        }
    }

    // MARK: Speech queue

    /// Starts the dictation: the streaming model's session, or the re-reading for the others.
    func open() throws {
        guard let loaded else { throw DictationError.cancelled }
        defer { opened = true }
        if let streaming = loaded.recognizer as? StreamingRecognizer {
            session = try streaming.startSession()
            return
        }

        // A model re-reads its own audio, and with live typing each phrase is final once a pause ends it. The accurate
        // Hindi + English model takes seconds per pass, so the fast one reads for it, only for display.
        let reader: LoadedModel
        if loaded.spec.id == ModelSpec.hinglishAccurate.id {
            guard let fast = loaded.previewModel() else { return }
            reader = fast
        } else {
            reader = loaded
            live = liveTyping
        }

        let pipeline = pipeline
        let job = job
        let readerPrompt = reader.spec.promptVocabulary ? pipeline.prompt : nil
        var commit: (([Float]) throws -> String)?
        if live {
            commit = { audio in
                try loaded.transcribe(audio, pipeline, preview: false, prompt: pipeline.prompt, cancel: job)
            }
        }

        preview = DictationPreview(
            transcribe: { audio in
                try reader.transcribe(audio, pipeline, preview: true, prompt: readerPrompt, cancel: job)
            },
            detect: { audio in try loaded.detect(audio) },
            sampleRate: Decoding.sampleRate,
            phrasePauseMs: live ? Self.phrasePauseMs : nil,
            commit: commit)
    }

    /// Waits until the audio accepted so far has been taken in (tests).
    func settle() async {
        _ = try? await speech.run { [self] in pump() }
    }

    /// Takes the new audio and updates the text so far.
    private func pump() {
        guard opened, result == nil, !job.isSet else { return }
        do {
            let fresh = try drain(flush: false)
            if let session {
                feed(session, fresh)
                return
            }

            audio += fresh
            if let preview, !previewFailed {
                try reread(preview)
            }
        } catch {
            // Only the text so far suffers: `finish` reads the rest of the audio again and reports what fails then.
            previewFailed = true
        }
    }

    /// The audio from `accept` since the last time, at 16 kHz.
    private func drain(flush: Bool) throws -> [Float] {
        let chunks = shared.withLock { state -> [(samples: [Float], rate: Double)] in
            defer { state.incoming = [] }
            return state.incoming
        }

        var fresh: [Float] = []
        for chunk in chunks {
            if resampler?.inputRate != chunk.rate {
                if let old = resampler {
                    fresh += try old.flush()
                }

                resampler = try Resampler(inputRate: chunk.rate)
            }

            fresh += try resampler?.process(chunk.samples) ?? []
        }

        if flush, let resampler {
            fresh += try resampler.flush()
        }

        return fresh
    }

    /// Gives the streaming session new audio, 100 ms at a time, and takes its phrases.
    private func feed(_ session: StreamingRecognizer.Session, _ samples: [Float]) {
        let size = StreamingRecognizer.chunkSamples
        for start in stride(from: 0, to: samples.count, by: size) {
            session.accept(Array(samples[start..<min(samples.count, start + size)]))
        }

        for phrase in session.finished.dropFirst(phrases.count) {
            phrases.append(pipeline.prepare(phrase, samples: 0))
        }

        publish(phrases, pipeline.prepare(session.partial, samples: 0))
    }

    /// Re-reads the audio after the kept phrases once there's half a second more of it, as the Mac's preview.
    private func reread(_ preview: DictationPreview) throws {
        let total = base + audio.count
        guard total - preview.committedSamples >= Self.passSamples, total - lastPass >= Self.passSamples else {
            return
        }

        lastPass = total
        _ = try preview.update(Array(audio[(preview.committedSamples - base)...]))
        if live {
            // A kept phrase's audio isn't read again.
            let kept = preview.committedSamples - base
            if kept > 0 {
                audio.removeFirst(kept)
                base += kept
            }

            publish(preview.phrases, preview.tentative)
        } else {
            publish([], LiveText.join(preview.phrases, preview.tentative))
        }
    }

    private func publish(_ finished: [String], _ current: String) {
        let kept = finished.filter { !$0.isEmpty }
        if let shown, shown.phrases == kept.count, shown.current == current {
            return
        }

        shown = (kept.count, current)
        let text = pipeline.partialText(kept, current)
        shared.withLock { state in
            state.finishedPhrases = kept
            state.currentPhrase = current
            state.partialText = text
        }
    }

    private func finishOnQueue() throws -> DictationResult {
        if result == nil {
            do {
                let value = try finalResult()
                result = .success(value)
                shared.withLock { $0.final = value }
            } catch {
                result = .failure(job.isSet ? .cancelled : DictationError.from(error))
            }

            close()
        }

        return try result!.get()
    }

    /// Every phrase: those already final, then the rest of the audio, read once by the model itself.
    private func finalResult() throws -> DictationResult {
        guard let loaded else { throw DictationError.cancelled }
        if let badInput = shared.withLock({ $0.badInput }) {
            throw badInput
        }

        let fresh = try drain(flush: true)
        var all: [String] = []
        if let session {
            feed(session, fresh)
            for phrase in session.finish().dropFirst(phrases.count) {
                phrases.append(pipeline.prepare(phrase, samples: 0))
            }

            all = phrases
        } else {
            audio += fresh
            var from = 0
            if live, let preview {
                all = preview.phrases
                from = preview.committedSamples - base
            }

            all += try loaded.phrases(Array(audio[from...]), pipeline, cancel: job)
        }

        let kept = all.filter { !$0.isEmpty }
        let ended = pipeline.finalPhrases(kept)
        let text = pipeline.finalText(ended)
        shared.withLock { state in
            state.finishedPhrases = kept
            state.currentPhrase = ""
            state.partialText = text
        }

        return DictationResult(text: text, phrases: ended)
    }

    /// Frees the audio, the session, the re-reading and this stream's hold on the model.
    private func close() {
        wake.cancel()
        session?.close()
        session = nil
        preview = nil
        audio = []
        resampler = nil
        loaded = nil
    }
}
