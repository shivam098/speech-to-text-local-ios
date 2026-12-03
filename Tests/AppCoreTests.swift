import AVFoundation
import DictationKit
import XCTest
@testable import SpeechToTextLocal

/// Synthetic "speech": tone bursts the energy detector hears as speech, with near-silence between them.
enum Tone {
    static let rate = 16_000

    /// Alternating quiet and tone, starting with quiet: `[0.5, 1.0, 0.8]` is 0.5 s quiet, 1 s tone, 0.8 s quiet.
    static func audio(_ seconds: [Double]) -> [Float] {
        var samples: [Float] = []
        for (index, length) in seconds.enumerated() {
            let count = Int(length * Double(rate))
            if index.isMultiple(of: 2) {
                samples += [Float](repeating: 0.0005, count: count)
            } else {
                samples += (0..<count).map { 0.3 * sin(2 * Float.pi * 220 * Float($0) / Float(rate)) }
            }
        }

        return samples
    }

    static func writeWAV(_ samples: [Float], to url: URL) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: 1)!
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))!
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { source in
            buffer.floatChannelData![0].update(from: source.baseAddress!, count: samples.count)
        }

        try file.write(from: buffer)
    }
}

final class Reports: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [(phrases: [String], partial: String)] = []

    func add(_ phrases: [String], _ partial: String) {
        lock.withLock { all.append((phrases, partial)) }
    }

    var list: [(phrases: [String], partial: String)] { lock.withLock { all } }
}

final class StubEngineTests: XCTestCase {
    func testSilenceIsNothingAndSpeechIsWordsInTheDictationsLanguage() {
        XCTAssertEqual(StubSpeechEngine.text(for: Tone.audio([1]), language: .english), "")
        let speech = Tone.audio([0.2, 1.2, 0.2])
        XCTAssertEqual(StubSpeechEngine.text(for: speech, language: .english), "testing the flow")
        XCTAssertEqual(StubSpeechEngine.text(for: speech, language: .hindiEnglish), "yeh stub engine")
    }

    func testTheStubOffersTheMacsModelsButNoneIsInstalled() {
        let engine = StubSpeechEngine()
        XCTAssertEqual(Set(engine.models.map(\.tier)), [.fast, .live, .accurate])
        XCTAssertEqual(engine.models.filter { $0.language == .hindiEnglish }.map(\.tier), [.fast, .accurate])
        XCTAssertFalse(engine.models.contains(where: engine.isInstalled))
        XCTAssertEqual(SpeechEngines.model(engine, language: .hindiEnglish, tier: .live)?.tier, .fast)
    }
}

final class DictationRecorderTests: XCTestCase {
    private func recorder(
        _ language: SpeechLanguage = .english,
        tier: SpeechTier = .fast,
        typeAsISpeak: Bool = true,
        livePreview: Bool = true,
        allowGPU: Bool = false,
        engine: SpeechEngine = StubSpeechEngine(),
        reports: Reports = Reports()
    ) -> DictationRecorder {
        let model = SpeechModelInfo.placeholderCatalog.first { $0.language == language && $0.tier == tier }!
        let config = DictationRecorder.Config(
            requestID: UUID(), model: model, vocabulary: FlowSettings.defaultVocabulary, typeAsISpeak: typeAsISpeak,
            livePreview: livePreview, allowGPU: allowGPU, maxSeconds: 60)
        return DictationRecorder(config: config, host: EngineHost(engine: engine)) { phrases, partial in
            reports.add(phrases, partial)
        }
    }

    private func wait(_ what: String, timeout: TimeInterval = 10, until done: () -> Bool) async throws {
        let end = Date().addingTimeInterval(timeout)
        while !done() {
            guard Date() < end else {
                XCTFail("timed out waiting for \(what)")
                return
            }

            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    /// Feeds audio as the microphone would (100 ms at a time), a little faster than real time.
    private func speak(_ audio: [Float], into recorder: DictationRecorder) async throws {
        for start in stride(from: 0, to: audio.count, by: 1_600) {
            recorder.buffer.append(Array(audio[start..<min(audio.count, start + 1_600)]))
            try await Task.sleep(nanoseconds: 40_000_000)
        }
    }

    private let twoPhrases = Tone.audio([0.3, 1.2, 1.2, 0.8, 0.3])

    func testPhrasesAreFinishedAtPausesWhileSpeakingAndTheRestAtTheEnd() async throws {
        let reports = Reports()
        let recorder = recorder(reports: reports)
        await recorder.start()
        try await speak(twoPhrases, into: recorder)
        let outcome = await recorder.finish()
        XCTAssertEqual(outcome, .text(["testing the flow", "testing the"]))
        // The first phrase was handed over at its pause, before the dictation was stopped.
        XCTAssertTrue(reports.list.contains { $0.phrases == ["testing the flow"] })
    }

    func testWithoutTypeAsISpeakOnlyThePreviewIsShownAndTheEndHasEverything() async throws {
        let reports = Reports()
        let recorder = recorder(typeAsISpeak: false, reports: reports)
        await recorder.start()
        try await speak(twoPhrases, into: recorder)
        let outcome = await recorder.finish()
        // Read once at the end, in one piece (up to 30 s): 2 s of speech.
        XCTAssertEqual(outcome, .text(["testing the flow keyboard with"]))
        XCTAssertFalse(reports.list.contains { !$0.phrases.isEmpty })
        XCTAssertTrue(reports.list.contains { !$0.partial.isEmpty })
    }

    func testAStreamingModelGivesItsPhrasesToo() async throws {
        let recorder = recorder(tier: .live)
        await recorder.start()
        try await speak(twoPhrases, into: recorder)
        let outcome = await recorder.finish()
        XCTAssertEqual(outcome, .text(["testing the flow", "testing the"]))
    }

    func testSilenceIsEmptyAndCancelIsCancelled() async throws {
        let quiet = recorder(.hindiEnglish)
        await quiet.start()
        try await speak(Tone.audio([1.5]), into: quiet)
        let silence = await quiet.finish()
        XCTAssertEqual(silence, .empty)

        let cancelled = recorder()
        await cancelled.start()
        try await speak(Tone.audio([0.3, 1.0]), into: cancelled)
        await cancelled.cancel()
        let outcome = await cancelled.finish()
        XCTAssertEqual(outcome, .cancelled)
    }

    /// Hindi + English accurate takes seconds per read: the fast model's preview while speaking, nothing typed, and
    /// the whole dictation read once at the end.
    func testTheAccurateHindiModelOnlyPreviewsAndReadsEverythingAtTheEnd() async throws {
        let reports = Reports()
        let engine = WatchingEngine()
        let recorder = recorder(.hindiEnglish, tier: .accurate, engine: engine, reports: reports)
        await recorder.start()
        try await speak(twoPhrases, into: recorder)
        let outcome = await recorder.finish()

        XCTAssertEqual(outcome, .text(["yeh stub engine hai offline"]))
        XCTAssertFalse(reports.list.contains { !$0.phrases.isEmpty }, "nothing is typed while speaking")
        XCTAssertTrue(reports.list.contains { $0.partial.hasPrefix("yeh stub") }, "\(reports.list)")
        XCTAssertEqual(engine.calls.filter { $0.call == "stream" }.count, 1)
        // The preview was let go before the read, and the read was the only transcription.
        XCTAssertEqual(engine.calls.map(\.call).suffix(2), ["cancel stream", "transcribe"])
    }

    /// A read on the GPU that iOS stops because the app left the screen is read again on the CPU.
    func testAReadTheGPULostIsReadAgainOnTheCPU() async throws {
        let engine = WatchingEngine()
        engine.transcribeDelay = 500_000_000
        let recorder = recorder(.hindiEnglish, livePreview: false, allowGPU: true, engine: engine)
        await recorder.start()
        try await speak(Tone.audio([0.3, 1.2, 0.3]), into: recorder)
        let finishing = Task { await recorder.finish() }
        try await wait("the read on the GPU") { engine.calls.contains { $0.call == "transcribe" && $0.allowGPU } }

        engine.gpuRevoked = true
        recorder.stopUsingGPU()
        let outcome = await finishing.value
        XCTAssertEqual(outcome, .text(["yeh stub engine"]))
        XCTAssertEqual(
            engine.calls.map { "\($0.call) \($0.allowGPU)" },
            ["warmUp false", "load true", "transcribe true", "load false", "transcribe false"])
    }

    /// ✕ stops a slow read at the end at once.
    func testCancellingDuringTheReadAtTheEndStopsIt() async throws {
        let engine = WatchingEngine()
        engine.transcribeDelay = 30_000_000_000
        let recorder = recorder(livePreview: false, engine: engine)
        await recorder.start()
        try await speak(Tone.audio([0.3, 1.2, 0.3]), into: recorder)
        let finishing = Task { await recorder.finish() }
        try await wait("the read") { engine.calls.contains { $0.call == "transcribe" } }

        let cancelledAt = Date()
        await recorder.cancel()
        let outcome = await finishing.value
        XCTAssertEqual(outcome, .cancelled)
        XCTAssertLessThan(Date().timeIntervalSince(cancelledAt), 2)
    }
}

/// The engine's first start sets up Metal, which iOS allows only in the foreground.
final class EngineHostTests: XCTestCase {
    private let model = SpeechModelInfo.placeholderCatalog[0]

    func testTheEngineStartsOnlyWithTheAppOnScreen() async throws {
        let engine = WatchingEngine()
        let inBackground = EngineHost(engine: engine, mayStart: { false })
        do {
            try await inBackground.ensureLoaded(model, allowGPU: false)
            XCTFail("loaded in the background")
        } catch {
            XCTAssertEqual(error as? SpeechEngineError, .needsForeground)
        }

        XCTAssertEqual(engine.calls.map(\.call), [])

        // Warmed up on screen: then a model loads in the background too.
        await inBackground.warmUp()
        try await inBackground.ensureLoaded(model, allowGPU: false)
        XCTAssertEqual(engine.calls.map(\.call), ["warmUp", "load"])
    }

    func testItWarmsUpOnceHoweverManyAsk() async throws {
        let engine = WatchingEngine()
        let host = EngineHost(engine: engine)
        async let first: Void = host.ensureLoaded(model, allowGPU: false)
        async let second: Void = host.warmUp()
        async let third: Void = host.ensureLoaded(model, allowGPU: false)
        _ = try await (first, second, third)
        let isWarm = await host.isWarm
        XCTAssertTrue(isWarm)
        XCTAssertEqual(engine.calls.map(\.call), ["warmUp", "load"])
    }
}

final class DictationResultsTests: XCTestCase {
    private let id = UUID()
    private let start = Date(timeIntervalSince1970: 1_000)

    private var progress: DictationProgress {
        DictationProgress(requestID: id, hostID: "notes", language: .english, startedAt: start)
    }

    func testTheLastPhraseEndsItsSentenceAndHistoryGetsTheFormattedText() {
        let result = DictationResults.make(
            .text(["send the pull request", "then commit"]), requestID: id, progress: progress,
            settings: FlowSettings(), modelLabel: "English", now: start.addingTimeInterval(4))
        XCTAssertEqual(result.outcome, .text)
        XCTAssertEqual(result.phrases, ["send the pull request", "then commit."])
        XCTAssertEqual(result.text, "Send the pull request then commit.")
        XCTAssertEqual(result.hostID, "notes")
        XCTAssertEqual(result.duration, 4, accuracy: 0.001)
        XCTAssertEqual(result.modelLabel, "English")
    }

    func testOnlyFillerWordsIsNothingSaid() {
        let result = DictationResults.make(
            .text(["um", "uh"]), requestID: id, progress: progress, settings: FlowSettings(), modelLabel: "English",
            now: start)
        XCTAssertEqual(result.outcome, .empty)
        XCTAssertEqual(result.phrases, [])
    }

    func testFailuresKeepTheirMessage() {
        let result = DictationResults.make(
            .failed("The English model isn't in this build."), requestID: id, progress: nil, settings: FlowSettings(),
            modelLabel: "English", now: start)
        XCTAssertEqual(result.outcome, .failed)
        XCTAssertEqual(result.error, "The English model isn't in this build.")
        XCTAssertNil(result.hostID)
    }
}

final class AudioTests: XCTestCase {
    func testTheMeterGoesFromSilenceToLoudSpeech() {
        XCTAssertEqual(SampleTap.meterLevel(rms: 0), 0)
        XCTAssertEqual(SampleTap.meterLevel(rms: pow(10, -12 / 20)), 1, accuracy: 0.001)
        XCTAssertEqual(SampleTap.meterLevel(rms: pow(10, -33.5 / 20)), 0.5, accuracy: 0.001)
        XCTAssertEqual(SampleTap.meterLevel(rms: 1), 1)
    }

    func testTheBufferStopsAtItsLimit() {
        let buffer = SampleBuffer(maxSeconds: 0.01)
        buffer.append([Float](repeating: 1, count: 100))
        buffer.append([Float](repeating: 2, count: 100))
        XCTAssertEqual(buffer.count, 160)
        XCTAssertEqual(buffer.samples(from: 95, to: 105), [1, 1, 1, 1, 1, 2, 2, 2, 2, 2])
        XCTAssertEqual(buffer.samples(from: 150, to: 500).count, 10)
    }

    func testTheTapFeedsOnlyTheAttachedDictation() {
        let tap = SampleTap()
        let first = SampleBuffer(maxSeconds: 1)
        let second = SampleBuffer(maxSeconds: 1)
        tap.attach(first)
        tap.deliver([0.1, 0.2])
        tap.detach(second)
        tap.deliver([0.3])
        tap.detach(first)
        tap.deliver([0.4])
        XCTAssertEqual(first.all, [0.1, 0.2, 0.3])
        XCTAssertEqual(second.count, 0)
    }
}

/// The app's side of the flow session, end to end without the keyboard: commands through the mailbox, test audio as
/// the microphone, the stub engine, the result in the snapshot and History.
final class FlowControllerTests: XCTestCase {
    private var root: URL!
    private var suite: String!

    override func setUpWithError() throws {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        root = caches.appendingPathComponent("FlowControllerTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        suite = "FlowControllerTests-\(UUID().uuidString)"
    }

    override func tearDownWithError() throws {
        UserDefaults.standard.removeObject(forKey: "DebugAudioFile")
        UserDefaults().removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }

    private var store: SettingsStore { SettingsStore(defaults: UserDefaults(suiteName: suite)!) }

    @MainActor
    private func makeFlow(engine: SpeechEngine = StubSpeechEngine()) -> FlowController {
        FlowController(engine: engine, settingsStore: store, paths: FlowPaths(root: root))
    }

    @MainActor
    private func wait(_ what: String, timeout: TimeInterval = 10, until done: () -> Bool) async throws {
        let end = Date().addingTimeInterval(timeout)
        while !done() {
            guard Date() < end else {
                XCTFail("timed out waiting for \(what)")
                return
            }

            try await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    @MainActor
    func testTurningHistoryOffDeletesIt() {
        let flow = makeFlow()
        flow.history.add("hello there", source: HistoryStore.sourceKeyboard)
        XCTAssertEqual(flow.history.load().count, 1)
        flow.updateSettings { $0.keepHistory = false }
        XCTAssertEqual(flow.history.load(), [])
        XCTAssertFalse(store.load().keepHistory)
    }

    @MainActor
    func testAKeyboardDictationOverTheMailboxEndsInTheSnapshotAndHistory() async throws {
        let audio = root.appendingPathComponent("speech.wav")
        try Tone.writeWAV(Tone.audio([0.3, 1.2, 0.6]), to: audio)
        UserDefaults.standard.set(audio.path, forKey: "DebugAudioFile")
        let engine = WatchingEngine()
        let flow = makeFlow(engine: engine)
        let mailbox = FlowMailbox(paths: FlowPaths(root: root))

        flow.startSession()
        try await wait("the session") { mailbox.readSnapshot()?.phase == .ready }
        XCTAssertTrue(flow.usesTestAudio)

        let id = UUID()
        try mailbox.send(.start(id, language: .english, hostID: "notes"))
        flow.drainInbox()
        try await wait("listening") { mailbox.readSnapshot()?.dictation?.requestID == id }
        XCTAssertEqual(mailbox.readSnapshot()?.phase, .listening)
        try await Task.sleep(nanoseconds: 2_000_000_000)

        try mailbox.send(.stop(id))
        flow.drainInbox()
        try await wait("the result") { mailbox.readSnapshot()?.lastResult?.requestID == id }
        let result = try XCTUnwrap(mailbox.readSnapshot()?.lastResult)
        XCTAssertEqual(result.outcome, .text)
        XCTAssertEqual(result.text, "Testing the flow.")
        XCTAssertEqual(result.hostID, "notes")
        XCTAssertEqual(mailbox.readSnapshot()?.phase, .ready)
        XCTAssertEqual(flow.history.load().map(\.text), ["Testing the flow."])

        try mailbox.send(.ack(id, .inserted))
        flow.drainInbox()
        XCTAssertEqual(flow.lastDelivery?.delivery, .inserted)
        // The app is in the background during a session, where iOS allows no GPU work.
        XCTAssertTrue(engine.calls.contains { $0.call == "transcribe" })
        XCTAssertFalse(engine.calls.contains { $0.allowGPU }, "\(engine.calls)")

        flow.endSession()
        XCTAssertEqual(mailbox.readSnapshot()?.phase, .off)
        XCTAssertEqual(flow.lastEnd, .user)
    }

    /// A dictation in the app may use the GPU, but if the app is left before it's finished, the rest runs on the CPU.
    @MainActor
    func testADictationInTheAppFinishesOnTheCPUWhenTheAppIsLeft() async throws {
        let audio = root.appendingPathComponent("speech.wav")
        try Tone.writeWAV(Tone.audio([0.3, 1.2, 0.6, 1.2, 0.6]), to: audio)
        UserDefaults.standard.set(audio.path, forKey: "DebugAudioFile")
        let engine = WatchingEngine()
        let flow = makeFlow(engine: engine)

        let dictation = Task { await flow.dictateInApp(source: HistoryStore.sourcePad, autoStop: false) }
        try await wait("the model") { engine.calls.contains { $0.call == "load" } }
        XCTAssertEqual(engine.calls.first { $0.call == "load" }?.allowGPU, true)
        try await Task.sleep(nanoseconds: 2_500_000_000)

        flow.sceneEnteredBackground()
        let result = await dictation.value
        XCTAssertEqual(result.outcome, .text)
        let lastLoad = try XCTUnwrap(engine.calls.lastIndex { $0.call == "load" })
        XCTAssertFalse(engine.calls[lastLoad].allowGPU, "the model wasn't moved to the CPU: \(engine.calls)")
        let finishing = engine.calls[(lastLoad + 1)...]
        XCTAssertTrue(finishing.contains { $0.call == "transcribe" }, "\(engine.calls)")
        XCTAssertFalse(finishing.contains { $0.allowGPU }, "\(engine.calls)")
    }
}

/// The stub, noting each call and whether it was allowed the GPU. Reads can be slowed down, and a read on the GPU
/// fails once iOS has stopped GPU work (`gpuRevoked`), as an app's does when it leaves the screen.
private final class WatchingEngine: SpeechEngine, @unchecked Sendable {
    private let stub = StubSpeechEngine()
    private let lock = NSLock()
    private var log: [(call: String, allowGPU: Bool)] = []
    private var revoked = false

    var calls: [(call: String, allowGPU: Bool)] { lock.withLock { log } }
    var transcribeDelay: UInt64 = 0
    var gpuRevoked: Bool {
        get { lock.withLock { revoked } }
        set { lock.withLock { revoked = newValue } }
    }

    var name: String { stub.name }
    var models: [SpeechModelInfo] { stub.models }

    func isInstalled(_ model: SpeechModelInfo) -> Bool { stub.isInstalled(model) }

    func warmUp() async {
        note("warmUp", false)
    }

    func load(_ model: SpeechModelInfo, allowGPU: Bool) async throws {
        note("load", allowGPU)
        try await stub.load(model, allowGPU: allowGPU)
    }

    func unload() async {
        await stub.unload()
    }

    func transcribe(_ samples: [Float], options: EngineOptions) async throws -> String {
        note("transcribe", options.allowGPU)
        if transcribeDelay > 0 {
            try await Task.sleep(nanoseconds: transcribeDelay)
        }

        if options.allowGPU && gpuRevoked {
            throw SpeechEngineError.failed("GPU work isn't allowed in the background.")
        }

        return try await stub.transcribe(samples, options: options)
    }

    func makeStream(options: EngineOptions) async throws -> SpeechStreaming {
        note("stream", options.allowGPU)
        return WatchedStream(try await stub.makeStream(options: options)) { [weak self] in
            self?.note("cancel stream", options.allowGPU)
        }
    }

    private func note(_ call: String, _ allowGPU: Bool) {
        lock.withLock { log.append((call, allowGPU)) }
    }
}

private final class WatchedStream: SpeechStreaming, @unchecked Sendable {
    private let stream: SpeechStreaming
    private let cancelled: @Sendable () -> Void

    init(_ stream: SpeechStreaming, cancelled: @escaping @Sendable () -> Void) {
        self.stream = stream
        self.cancelled = cancelled
    }

    func accept(_ samples: [Float]) { stream.accept(samples) }
    var partialText: String { stream.partialText }
    func finish() async throws -> String { try await stream.finish() }

    func cancel() {
        cancelled()
        stream.cancel()
    }
}
