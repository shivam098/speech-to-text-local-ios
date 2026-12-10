import AVFoundation
import Foundation
import Speech

/// English, live: Apple's on-device dictation model (`DictationTranscriber` with `SpeechAnalyzer`, iOS 26), the model
/// the system keyboard's dictation uses. It's part of iOS, so the app bundles no files for it. Audio never leaves the
/// device: SpeechAnalyzer's modules don't send it to Apple's servers, and they need no speech recognition permission.
/// If this iPhone doesn't have the English model yet, loading asks iOS to install it (once, from Apple).
@available(iOS 26.0, macOS 26.0, *)
final class AppleDictationRecognizer: LiveRecognizer, @unchecked Sendable {
    /// The English this iPhone dictates in, such as en_IN or en_US.
    let locale: Locale

    private let format: AVAudioFormat
    private let aborted = Flag()
    private let lock = NSLock()
    private var sessions: [ObjectIdentifier: WeakSession] = [:]
    private var closed = false

    private struct WeakSession {
        weak var session: AppleDictationSession?
    }

    static let notInstalled = "English, live uses Apple's on-device English dictation model, which isn't on this iPhone "
        + "yet. Connect to the internet once so iOS can install it, or choose English (fast)."

    static let notSupported = "Apple's on-device dictation model doesn't run on this device. Choose English (fast)."

    private init(locale: Locale, format: AVAudioFormat) {
        self.locale = locale
        self.format = format
    }

    deinit {
        close()
    }

    /// The transcriber every session uses: punctuated text, with the words so far while you speak.
    static func module(_ locale: Locale) -> DictationTranscriber {
        DictationTranscriber(
            locale: locale, contentHints: [], transcriptionOptions: [.punctuation], reportingOptions: [.volatileResults],
            attributeOptions: [])
    }

    /// Speech queue: finds the English model for this device's English (its region's, such as en_IN, else en_US) and
    /// makes sure iOS has it. Throws `SpeechError.invalidData` with a message for the user when it can't be used.
    static func load() throws -> AppleDictationRecognizer {
        let found = try AsyncBridge.wait { () -> (Locale, AVAudioFormat) in
            guard let locale = await Self.supportedLocale() else { throw SpeechError.invalidData(Self.notSupported) }
            let transcriber = Self.module(locale)
            if await AssetInventory.status(forModules: [transcriber]) != .installed {
                do {
                    _ = try? await AssetInventory.reserve(locale: locale)
                    try await AssetInventory.assetInstallationRequest(supporting: [transcriber])?.downloadAndInstall()
                } catch {
                    throw SpeechError.invalidData(Self.notInstalled)
                }
            }

            guard await AssetInventory.status(forModules: [transcriber]) == .installed else {
                throw SpeechError.invalidData(Self.notInstalled)
            }

            // Nil where the model can't run (the Simulator).
            guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
                throw SpeechError.invalidData(Self.notSupported)
            }

            return (locale, format)
        }

        return AppleDictationRecognizer(locale: found.0, format: found.1)
    }

    /// This device's English if the model has it, else US English; nil when dictation has no English at all.
    private static func supportedLocale() async -> Locale? {
        let current = Locale.current
        var wanted: [Locale] = []
        if current.language.languageCode?.identifier == "en" {
            wanted.append(current)
        } else if let region = current.region?.identifier {
            wanted.append(Locale(identifier: "en_\(region)"))
        }

        wanted.append(Locale(identifier: "en_US"))
        for locale in wanted {
            if let supported = await DictationTranscriber.supportedLocale(equivalentTo: locale) {
                return supported
            }
        }

        return nil
    }

    func startSession() throws -> any LiveSession {
        guard !lock.withLock({ closed }) else { throw SpeechError.closed }
        let session = try AppleDictationSession(locale: locale, format: format)
        let open = lock.withLock { () -> Bool in
            if closed {
                return false
            }

            sessions = sessions.filter { $0.value.session != nil }
            sessions[ObjectIdentifier(session)] = WeakSession(session: session)
            return true
        }

        guard open else {
            session.close()
            throw SpeechError.closed
        }

        return session
    }

    /// The whole recording at once, 100 ms at a time (tests, and the fallback when no live session ran). `preview` and
    /// `prompt` are ignored.
    func transcribe(_ samples16k: [Float], preview: Bool, prompt: String?, cancel: Flag?) throws -> String? {
        if aborted.isSet || cancel?.isSet == true {
            return nil
        }

        let session = try startSession()
        defer { session.close() }
        for start in stride(from: 0, to: samples16k.count, by: Decoding.liveChunkSamples) {
            session.accept(Array(samples16k[start..<min(samples16k.count, start + Decoding.liveChunkSamples)]))
            if aborted.isSet || cancel?.isSet == true {
                return nil
            }
        }

        let phrases = session.finish()
        if aborted.isSet || cancel?.isSet == true {
            return nil
        }

        return LiveText.endSentence(LiveText.join(phrases, ""))
    }

    func abort() { aborted.set(true) }

    func resume() { aborted.set(false) }

    /// Ends open sessions. Safe to call twice.
    func close() {
        aborted.set(true)
        let open = lock.withLock { () -> [AppleDictationSession] in
            closed = true
            defer { sessions = [:] }
            return sessions.values.compactMap(\.session)
        }

        open.forEach { $0.close() }
    }
}

/// One dictation on Apple's model: audio goes in as it's recorded, converted to the format the model takes; the
/// words so far come back while you speak, and settled phrases as the model finalizes them.
@available(iOS 26.0, macOS 26.0, *)
final class AppleDictationSession: LiveSession, @unchecked Sendable {
    private let analyzer: SpeechAnalyzer
    private let input: AsyncStream<AnalyzerInput>.Continuation
    private let source: AVAudioFormat
    private let target: AVAudioFormat
    private let converter: AVAudioConverter
    private let lock = NSLock()
    private var settled: [String] = []
    private var volatile = ""
    private var results: Task<Void, Never>?
    private var ended = false
    private var outcome: [String]?

    /// The longest `finish` waits for the model to settle the last words, and `init` for it to start.
    private static let timeout: TimeInterval = 15

    init(locale: Locale, format: AVAudioFormat) throws {
        guard let source = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: Double(Decoding.sampleRate), channels: 1, interleaved: false),
            let converter = AVAudioConverter(from: source, to: format)
        else {
            throw SpeechError.invalidData("The audio can't be converted for Apple's dictation model.")
        }

        let module = AppleDictationRecognizer.module(locale)
        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .unbounded)
        self.source = source
        target = format
        self.converter = converter
        input = continuation
        analyzer = SpeechAnalyzer(modules: [module])
        results = Task { [weak self] in
            do {
                for try await result in module.results {
                    self?.receive(String(result.text.characters), isFinal: result.isFinal)
                }
            } catch {
                // The analysis failed: `finish` returns what was heard.
            }
        }

        let analyzer = analyzer
        do {
            try AsyncBridge.wait(timeout: Self.timeout) {
                try await analyzer.prepareToAnalyze(in: format)
                try await analyzer.start(inputSequence: stream)
            }
        } catch {
            continuation.finish()
            results?.cancel()
            throw error
        }
    }

    deinit {
        close()
    }

    var finished: [String] { lock.withLock { settled } }

    var partial: String { lock.withLock { volatile } }

    @discardableResult
    func accept(_ chunk: [Float]) -> String {
        guard !chunk.isEmpty, !lock.withLock({ ended }) else { return text }
        let count = AVAudioFrameCount(chunk.count)
        let capacity = AVAudioFrameCount((Double(chunk.count) * target.sampleRate / source.sampleRate).rounded(.up)) + 64
        guard let buffer = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: count),
              let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity),
              let channel = buffer.floatChannelData?[0]
        else { return text }

        buffer.frameLength = count
        chunk.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: chunk.count) }
        let once = GivenOnce(buffer)
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, inputStatus in once.next(inputStatus) }
        if status != .error, output.frameLength > 0 {
            input.yield(AnalyzerInput(buffer: output))
        }

        return text
    }

    @discardableResult
    func finish() -> [String] {
        let wasOpen = lock.withLock { () -> Bool? in
            if outcome != nil {
                return nil
            }

            defer { ended = true }
            return !ended
        }

        guard let wasOpen else { return lock.withLock { outcome ?? [] } }
        if wasOpen {
            input.finish()
            let analyzer = analyzer
            let results = results
            // Past the timeout, the words settled so far are the result.
            try? AsyncBridge.wait(timeout: Self.timeout) {
                try await analyzer.finalizeAndFinishThroughEndOfInput()
                await results?.value
            }
        }

        return lock.withLock {
            var phrases = settled
            if !volatile.isEmpty {
                // Words the model never settled (it stopped early): kept rather than lost.
                phrases.append(volatile)
            }

            settled = phrases
            volatile = ""
            outcome = phrases
            return phrases
        }
    }

    func close() {
        let first = lock.withLock { () -> Bool in
            defer { ended = true }
            return !ended
        }

        guard first else { return }
        input.finish()
        results?.cancel()
        let analyzer = analyzer
        Task { await analyzer.cancelAndFinishNow() }
    }

    /// The text so far: settled phrases, then the words still changing.
    private var text: String { lock.withLock { LiveText.join(settled, volatile) } }

    private func receive(_ text: String, isFinal: Bool) {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        lock.withLock {
            guard outcome == nil else { return }
            if isFinal {
                if !words.isEmpty {
                    settled.append(words)
                }

                volatile = ""
            } else {
                volatile = words
            }
        }
    }
}

/// Hands `AVAudioConverter` one buffer, then reports that there's no more for now (so the converter stays usable).
private final class GivenOnce: @unchecked Sendable {
    private var buffer: AVAudioPCMBuffer?

    init(_ buffer: AVAudioPCMBuffer) {
        self.buffer = buffer
    }

    func next(_ status: UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioBuffer? {
        guard let buffer else {
            status.pointee = .noDataNow
            return nil
        }

        self.buffer = nil
        status.pointee = .haveData
        return buffer
    }
}
