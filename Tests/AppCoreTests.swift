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
        prefersGPU: Bool = false,
        engine: SpeechEngine = StubSpeechEngine(),
        gpu: GPUAccess = GPUAccess(),
        reports: Reports = Reports()
    ) -> DictationRecorder {
        let model = SpeechModelInfo.placeholderCatalog.first { $0.language == language && $0.tier == tier }!
        let config = DictationRecorder.Config(
            requestID: UUID(), model: model, vocabulary: FlowSettings.defaultVocabulary, typeAsISpeak: typeAsISpeak,
            livePreview: livePreview, prefersGPU: prefersGPU, maxSeconds: 60)
        return DictationRecorder(config: config, host: EngineHost(engine: engine, gpu: gpu)) { phrases, partial in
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

    /// A read on the GPU is stopped as the app resigns active (iOS allows no GPU work in the background) and read again
    /// on the CPU: the dictation isn't lost.
    func testAReadOnTheGPUIsStoppedAsTheAppResignsActiveAndReadAgainOnTheCPU() async throws {
        let engine = WatchingEngine()
        engine.gpuAvailable = true
        engine.transcribeDelay = 2_000_000_000
        let gpu = GPUAccess()
        gpu.grant()
        let recorder = recorder(.hindiEnglish, livePreview: false, prefersGPU: true, engine: engine, gpu: gpu)
        await recorder.start()
        try await speak(Tone.audio([0.3, 1.2, 0.3]), into: recorder)
        let finishing = Task { await recorder.finish() }
        try await wait("the read on the GPU") { engine.calls.contains { $0.call == "transcribe" && $0.allowGPU } }

        let resigned = Date()
        gpu.revoke()
        try await wait("the read on the GPU to stop", timeout: 1) { engine.cancelledReads == 1 }
        XCTAssertLessThan(Date().timeIntervalSince(resigned), 1, "the read on the GPU went on")
        let outcome = await finishing.value
        XCTAssertEqual(outcome, .text(["yeh stub engine"]))
        XCTAssertEqual(
            engine.calls.map { "\($0.call) \($0.allowGPU)" },
            ["warmUp true", "load true", "transcribe true", "load false", "transcribe false"])
    }

    /// The accurate model's preview stream on the GPU is stopped as the app resigns active and opened again on the CPU,
    /// and the rest of the dictation stays on the CPU.
    func testAPreviewStreamOnTheGPUStartsAgainOnTheCPU() async throws {
        let engine = WatchingEngine()
        engine.gpuAvailable = true
        let gpu = GPUAccess()
        gpu.grant()
        let reports = Reports()
        let recorder = recorder(
            .hindiEnglish, tier: .accurate, prefersGPU: true, engine: engine, gpu: gpu, reports: reports)
        await recorder.start()
        try await speak(Tone.audio([0.3, 1.2]), into: recorder)
        try await wait("the preview on the GPU") { engine.calls.contains { $0.call == "stream" && $0.allowGPU } }

        gpu.revoke()
        try await speak(Tone.audio([1.2, 0.8, 0.3]), into: recorder)
        let outcome = await recorder.finish()
        XCTAssertEqual(outcome, .text(["yeh stub engine hai offline"]))
        let calls = engine.calls.map { "\($0.call) \($0.allowGPU)" }
        let revokedAt = try XCTUnwrap(calls.firstIndex(of: "cancel stream true"), "\(calls)")
        XCTAssertEqual(Array(calls[..<revokedAt]), ["warmUp true", "load true", "stream true"])
        XCTAssertEqual(Array(calls[(revokedAt + 1)...]).filter { $0.hasSuffix("true") && $0 != "cancel stream true" }, [])
        XCTAssertEqual(calls.suffix(4), ["load false", "stream false", "cancel stream false", "transcribe false"])
        // The preview went on after the move.
        XCTAssertTrue(reports.list.last?.partial.hasPrefix("yeh stub engine") == true, "\(reports.list)")
    }

    /// The engine failing as it finishes (its audio converter failed) ends the dictation with the engine's message.
    func testAnEngineFailureIsShownWithItsMessage() async throws {
        let engine = WatchingEngine()
        engine.streamError = SpeechEngineError.failed("Can't convert audio at 44100 Hz.")
        let recorder = recorder(tier: .live, engine: engine)
        await recorder.start()
        try await speak(Tone.audio([0.3, 1.2, 0.3]), into: recorder)
        let outcome = await recorder.finish()
        XCTAssertEqual(outcome, .failed("The speech engine failed: Can't convert audio at 44100 Hz. Try again."))
    }

    /// ✕ and failures let go of the dictation and its audio (no reference cycle through the preview).
    func testACancelledOrFailedDictationLetsGoOfItsAudio() async throws {
        let failing = WatchingEngine()
        failing.loadError = SpeechEngineError.modelMissing("English")
        for (engine, cancel) in [(StubSpeechEngine() as SpeechEngine, true), (failing, false)] {
            weak var gone: DictationRecorder?
            var buffer: SampleBuffer?
            do {
                let recorder = recorder(engine: engine)
                gone = recorder
                buffer = recorder.buffer
                await recorder.start()
                try await speak(Tone.audio([0.3, 1.2, 0.8, 0.5]), into: recorder)
                if cancel {
                    await recorder.cancel()
                } else {
                    let outcome = await recorder.finish()
                    XCTAssertEqual(outcome, .failed("The English model isn't in this build."))
                }
            }

            try await wait("the recorder to go (cancelled \(cancel))") { gone == nil }
            XCTAssertEqual(buffer?.count, 0)
            buffer?.append([0.1])
            XCTAssertEqual(buffer?.count, 0, "audio kept after the dictation")
        }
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

/// The engine as the dictations use it: set up once (for the CPU only unless the app is active), one call at a time,
/// each with the model it asked for.
final class EngineHostTests: XCTestCase {
    private let english = SpeechModelInfo.placeholderCatalog.first { $0.language == .english && $0.tier == .fast }!
    private let hindi = SpeechModelInfo.placeholderCatalog.first { $0.language == .hindiEnglish && $0.tier == .fast }!
    private let speech = Tone.audio([0.2, 1.2, 0.2])

    private func calls(_ engine: WatchingEngine) -> [String] {
        engine.calls.map { "\($0.call) \($0.allowGPU)" }
    }

    /// The keyboard works without the app having been opened: a first load in the background sets the engine up for
    /// the CPU only, and the process stays there.
    func testAFirstLoadInTheBackgroundSetsTheEngineUpForTheCPUOnly() async throws {
        let engine = WatchingEngine()
        engine.gpuAvailable = true
        let host = EngineHost(engine: engine)
        try await host.preload(hindi, prefersGPU: true)
        XCTAssertEqual(calls(engine), ["warmUp false", "load false"])

        // Opened later: the setup isn't done again, and the GPU isn't used.
        host.gpu.grant()
        await host.warmUp(allowGPU: true)
        let text = try await host.transcribe(speech, model: hindi, prefersGPU: true, vocabulary: [], maxSeconds: 60)
        XCTAssertEqual(text, "yeh stub engine")
        XCTAssertEqual(calls(engine), ["warmUp false", "load false", "transcribe false"])
    }

    func testItWarmsUpOnceHoweverManyAsk() async throws {
        let engine = WatchingEngine()
        let host = EngineHost(engine: engine)
        host.gpu.grant()
        async let first: Void = host.preload(english, prefersGPU: false)
        async let second: Void = host.warmUp(allowGPU: false)
        async let third: Void = host.preload(english, prefersGPU: false)
        _ = try await (first, second, third)
        XCTAssertTrue(engine.isWarmedUp)
        XCTAssertEqual(calls(engine), ["warmUp false", "load false"])
    }

    /// The engine is set up for the GPU (on an iPhone, Metal: shaders compiled, GPU memory) only for a Hindi + English
    /// dictation in the app, on screen. A session's model (its dictations run on the CPU in the background) and the
    /// English models (which never use the GPU) set it up for the CPU, even with the app on screen.
    func testOnlyAHindiEnglishDictationInTheAppSetsTheEngineUpForTheGPU() async throws {
        for (model, prefersGPU, expected) in [
            (hindi, false, ["warmUp false", "load false"]),
            (english, true, ["warmUp false", "load false"]),
            (hindi, true, ["warmUp true", "load true"]),
        ] {
            let engine = WatchingEngine()
            engine.gpuAvailable = true
            let host = EngineHost(engine: engine)
            host.gpu.grant()
            try await host.preload(model, prefersGPU: prefersGPU)
            XCTAssertEqual(calls(engine), expected, "\(model.id), prefers the GPU: \(prefersGPU)")
        }
    }

    /// A dictation started while another language's model is loading gets the model it asked for.
    func testEachCallGetsTheModelItAskedFor() async throws {
        let engine = WatchingEngine()
        let host = EngineHost(engine: engine)
        let preload = Task { try await host.preload(english, prefersGPU: false) }
        try await Task.sleep(nanoseconds: 50_000_000)
        let text = try await host.transcribe(speech, model: hindi, prefersGPU: false, vocabulary: [], maxSeconds: 60)
        try await preload.value
        XCTAssertEqual(text, "yeh stub engine")
        XCTAssertEqual(engine.loads, [english.id, hindi.id])
    }

    /// A preload replaced by a newer one leaves the line without loading anything.
    func testACallCancelledWhileItWaitsLeavesTheLine() async throws {
        let engine = WatchingEngine()
        engine.transcribeDelay = 1_000_000_000
        let host = EngineHost(engine: engine)
        let reading = Task {
            try await host.transcribe(self.speech, model: self.english, prefersGPU: false, vocabulary: [], maxSeconds: 60)
        }

        while !engine.calls.contains(where: { $0.call == "transcribe" }) {
            try await Task.sleep(nanoseconds: 20_000_000)
        }

        let waiting = Task { try await host.preload(self.hindi, prefersGPU: false) }
        try await Task.sleep(nanoseconds: 100_000_000)
        waiting.cancel()
        do {
            try await waiting.value
            XCTFail("the cancelled preload ran")
        } catch {
            XCTAssertEqual(error as? SpeechEngineError, .cancelled)
        }

        XCTAssertEqual(calls(engine), ["warmUp false", "load false", "transcribe false"], "it waited for the read")
        let text = try await reading.value
        XCTAssertEqual(text, "testing the flow")
        XCTAssertEqual(engine.loads, [english.id])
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

    /// An idle session keeps the microphone on, but its audio is dropped at once: no level is measured or sent to the
    /// main thread, and nothing is kept, until a dictation is attached.
    func testAnIdleSessionsAudioIsNeitherMeteredNorKept() {
        let tap = SampleTap()
        var levels = 0
        tap.onLevel = { _ in levels += 1 }
        tap.deliver([Float](repeating: 0.5, count: 1_600))
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        XCTAssertEqual(levels, 0, "no level while idle")
        XCTAssertFalse(tap.isRecording)

        let dictation = SampleBuffer(maxSeconds: 1)
        tap.attach(dictation)
        tap.deliver([Float](repeating: 0.5, count: 1_600))
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        XCTAssertEqual(levels, 1)
        XCTAssertEqual(dictation.count, 1_600)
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
    private func makeFlow(
        engine: SpeechEngine = StubSpeechEngine(),
        liveActivity: FakeLiveActivity? = nil,
        onReloadControls: @escaping () -> Void = {}
    ) -> FlowController {
        FlowController(
            engine: engine, settingsStore: store, paths: FlowPaths(root: root),
            liveActivity: liveActivity ?? FakeLiveActivity(), reloadControls: onReloadControls)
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
        engine.gpuAvailable = true
        let flow = makeFlow(engine: engine)
        let mailbox = FlowMailbox(paths: FlowPaths(root: root))
        // Even with the app on screen, a session's dictations stay on the CPU: they're mostly in the background.
        flow.sceneBecameActive()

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
        try await wait("the result") { mailbox.readSnapshot()?.result(for: id) != nil }
        let result = try XCTUnwrap(mailbox.readSnapshot()?.result(for: id))
        XCTAssertEqual(result.outcome, .text)
        XCTAssertEqual(result.text, "Testing the flow.")
        XCTAssertEqual(result.hostID, "notes")
        XCTAssertEqual(mailbox.readSnapshot()?.phase, .ready)
        XCTAssertEqual(flow.history.load().map(\.text), ["Testing the flow."])

        try mailbox.send(.ack(id, .inserted))
        flow.drainInbox()
        XCTAssertEqual(flow.lastDelivery?.delivery, .inserted)
        XCTAssertNil(mailbox.readSnapshot()?.result(for: id), "typed: no keyboard is offered it again")
        // The app is in the background during a session, where iOS allows no GPU work: the engine isn't even set up
        // for the GPU (on screen or not), so no Metal thread runs for the session.
        XCTAssertTrue(engine.calls.contains { $0.call == "transcribe" })
        XCTAssertFalse(engine.calls.contains { $0.allowGPU }, "\(engine.calls)")

        flow.endSession()
        XCTAssertEqual(mailbox.readSnapshot()?.phase, .off)
        XCTAssertEqual(flow.lastEnd, .user)
    }

    /// The app started again (closed, or it crashed) while a keyboard dictation was offered for "Insert": it's offered
    /// again (with History off it's nowhere else), but not one a keyboard typed or dismissed meanwhile, nor one too old
    /// to offer; and no session or dictation comes back with it.
    @MainActor
    func testStartingAgainKeepsTheDictationsStillOfferedToKeyboards() throws {
        store.update { $0.keepHistory = false }
        let mailbox = FlowMailbox(paths: FlowPaths(root: root))
        let now = Date()
        func result(_ text: String, finishedAgo: TimeInterval) -> DictationResult {
            DictationResult(
                requestID: UUID(), outcome: .text, phrases: [text], text: text, hostID: "notes",
                finishedAt: now.addingTimeInterval(-finishedAgo))
        }

        let offered = result("Still on offer.", finishedAgo: 10)
        let typed = result("Typed meanwhile.", finishedAgo: 20)
        let old = result("Too old.", finishedAgo: FlowTiming.offerTimeout + 1)
        try mailbox.writeSnapshot(FlowSnapshot(
            sessionID: UUID(), phase: .listening, heartbeat: now.addingTimeInterval(-30),
            dictation: DictationProgress(requestID: UUID(), hostID: "notes", language: .english, startedAt: now),
            results: [old, offered, typed]))
        store.noteHandled(typed.requestID)

        let flow = makeFlow()
        let snapshot = try XCTUnwrap(mailbox.readSnapshot())
        XCTAssertEqual(snapshot.results, [offered])
        XCTAssertEqual(snapshot.offer(excluding: store.handledResults(), at: Date()), offered)
        XCTAssertEqual(snapshot.phase, .off)
        XCTAssertNil(snapshot.sessionID)
        XCTAssertNil(snapshot.dictation)
        XCTAssertFalse(flow.hasSession)

        // Typed by a keyboard now: gone for good, also from the next launch.
        try mailbox.send(.ack(offered.requestID, .inserted))
        flow.drainInbox()
        XCTAssertEqual(mailbox.readSnapshot()?.results, [])
        _ = makeFlow()
        XCTAssertEqual(mailbox.readSnapshot()?.results, [])
    }

    @MainActor
    func testStartAfterOffPingUsesTheLanguageSavedWhileTheAppWasAlreadyOpen() async throws {
        let audio = root.appendingPathComponent("speech.wav")
        try Tone.writeWAV(Tone.audio([0.3]), to: audio)
        UserDefaults.standard.set(audio.path, forKey: "DebugAudioFile")
        let flow = makeFlow()
        let now = Date()
        let stale = FlowSnapshot(phase: .ready, heartbeat: now.addingTimeInterval(-12), language: .english)
        XCTAssertNil(store.keyboardLanguage(with: stale, togglingFrom: .english, now: now).command)
        try flow.mailbox.send(.ping())
        flow.drainInbox()
        XCTAssertEqual(flow.state.phase, .off)
        XCTAssertEqual(store.keyboardLanguage(with: flow.state).language, .hindiEnglish)

        let start = await flow.startSessionAndWait()
        XCTAssertEqual(start, .ready)
        XCTAssertEqual(flow.settings.language, .hindiEnglish)
        XCTAssertEqual(flow.state.language, .hindiEnglish)
        XCTAssertEqual(flow.mailbox.readSnapshot()?.language, .hindiEnglish)
        let newest = try XCTUnwrap(store.keyboardLanguage(with: flow.state).command)
        let superseded = FlowCommand.setLanguage(.english)
        try flow.mailbox.send(superseded)
        flow.drainInbox()
        XCTAssertTrue(flow.state.receipts.contains(.init(.setLanguage, superseded.id)))
        XCTAssertEqual(flow.state.language, .hindiEnglish, "reading an older command must not undo the saved choice")
        try flow.mailbox.send(newest)
        flow.drainInbox()
        let acknowledged = store.keyboardLanguage(with: flow.state)
        XCTAssertNil(acknowledged.command)
        XCTAssertEqual(acknowledged.language, .hindiEnglish)
        flow.endSession()
    }

    /// The microphone stopping mid-dictation (a route change it couldn't be restarted after): what was said is still
    /// written, the session takes no dictation while paused, and it's back once the microphone is.
    @MainActor
    func testLosingTheMicrophoneKeepsWhatWasSaidAndPausesUntilItsBack() async throws {
        let audio = root.appendingPathComponent("speech.wav")
        try Tone.writeWAV(Tone.audio([0.3, 1.2, 0.6]), to: audio)
        UserDefaults.standard.set(audio.path, forKey: "DebugAudioFile")
        let flow = makeFlow(engine: WatchingEngine())
        flow.inputRetryDelay = 2
        let mailbox = FlowMailbox(paths: FlowPaths(root: root))
        flow.startSession()
        try await wait("the session") { mailbox.readSnapshot()?.phase == .ready }

        let id = UUID()
        try mailbox.send(.start(id, language: .english, hostID: "notes"))
        flow.drainInbox()
        try await wait("listening") { mailbox.readSnapshot()?.phase == .listening }
        try await Task.sleep(nanoseconds: 1_500_000_000)

        flow.interrupted(.inputLost("No input."))
        try await wait("the result") { mailbox.readSnapshot()?.result(for: id) != nil }
        XCTAssertEqual(mailbox.readSnapshot()?.result(for: id)?.outcome, .text, "what was said is kept")
        XCTAssertEqual(mailbox.readSnapshot()?.phase, .paused)
        XCTAssertEqual(mailbox.readSnapshot()?.message, "Paused: the microphone stopped. No input.")

        let refused = UUID()
        try mailbox.send(.start(refused, language: .english, hostID: "notes"))
        flow.drainInbox()
        XCTAssertEqual(mailbox.readSnapshot()?.result(for: refused)?.outcome, .failed)

        try await wait("the microphone back") { mailbox.readSnapshot()?.phase == .ready }
        XCTAssertTrue(flow.micActive)
        flow.endSession()
    }

    /// A call after the microphone was lost: the retry the lost microphone scheduled is dropped (it would try the
    /// microphone mid-call, and end the session when that fails); the session stays paused until the call ends.
    @MainActor
    func testANewerInterruptionDropsTheRetryAndResumesWhenItEnds() async throws {
        let audio = root.appendingPathComponent("speech.wav")
        try Tone.writeWAV(Tone.audio([0.3, 1.2, 0.6]), to: audio)
        UserDefaults.standard.set(audio.path, forKey: "DebugAudioFile")
        let flow = makeFlow(engine: WatchingEngine())
        flow.inputRetryDelay = 1
        let mailbox = FlowMailbox(paths: FlowPaths(root: root))
        flow.startSession()
        try await wait("the session") { mailbox.readSnapshot()?.phase == .ready }

        flow.interrupted(.inputLost("No input."))
        flow.interrupted(.began)
        let broken = root.appendingPathComponent("broken.wav")
        try Data("not audio".utf8).write(to: broken)
        UserDefaults.standard.set(broken.path, forKey: "DebugAudioFile")
        try await Task.sleep(nanoseconds: 2_500_000_000)
        XCTAssertEqual(mailbox.readSnapshot()?.phase, .paused, "the retry didn't run (it would have ended the session)")
        XCTAssertEqual(mailbox.readSnapshot()?.message, "Paused: another app is using the microphone.")

        UserDefaults.standard.set(audio.path, forKey: "DebugAudioFile")
        flow.interrupted(.ended(shouldResume: true))
        try await wait("the microphone back") { mailbox.readSnapshot()?.phase == .ready && flow.micActive }
        flow.endSession()
    }

    /// "End dictation session" during a keyboard dictation: the microphone goes off once its audio is in, the text is
    /// still written and kept, then the session ends.
    @MainActor
    func testEndingTheSessionTurnsTheMicrophoneOffBeforeTheLastDictationIsWritten() async throws {
        let audio = root.appendingPathComponent("speech.wav")
        try Tone.writeWAV(Tone.audio([0.3, 1.2, 0.6]), to: audio)
        UserDefaults.standard.set(audio.path, forKey: "DebugAudioFile")
        let engine = WatchingEngine()
        let flow = makeFlow(engine: engine)
        let mailbox = FlowMailbox(paths: FlowPaths(root: root))
        flow.sceneBecameActive()
        flow.startSession()
        try await wait("the session") { mailbox.readSnapshot()?.phase == .ready }
        XCTAssertTrue(flow.micActive)

        let id = UUID()
        try mailbox.send(.start(id, language: .english, hostID: "notes"))
        flow.drainInbox()
        try await wait("listening") { mailbox.readSnapshot()?.dictation?.requestID == id }
        try await Task.sleep(nanoseconds: 2_000_000_000)
        engine.transcribeDelay = 1_500_000_000

        let ended = await flow.endSessionAndWait()
        XCTAssertEqual(ended, .writingLastDictation)
        XCTAssertFalse(flow.micActive, "the microphone is off while the text is written")
        XCTAssertTrue(flow.isEnding)
        XCTAssertEqual(mailbox.readSnapshot()?.phase, .transcribing)

        try await wait("the result", timeout: 15) { mailbox.readSnapshot()?.phase == .off }
        XCTAssertEqual(flow.history.load().map(\.text), ["Testing the flow."])
        XCTAssertFalse(flow.isEnding)
        XCTAssertEqual(flow.lastEnd, .user)
        let again = await flow.endSessionAndWait()
        XCTAssertEqual(again, .noSession)
    }

    /// "End dictation session" while a Start is on its way: End says the session was started again, not that the
    /// microphone is off.
    @MainActor
    func testEndingReportsAStartThatCameMeanwhile() async throws {
        let audio = root.appendingPathComponent("speech.wav")
        try Tone.writeWAV(Tone.audio([0.3, 1.2, 0.6]), to: audio)
        UserDefaults.standard.set(audio.path, forKey: "DebugAudioFile")
        let engine = WatchingEngine()
        let flow = makeFlow(engine: engine)
        let mailbox = FlowMailbox(paths: FlowPaths(root: root))
        flow.startSession()
        try await wait("the session") { mailbox.readSnapshot()?.phase == .ready }
        let id = UUID()
        try mailbox.send(.start(id, language: .english, hostID: "notes"))
        flow.drainInbox()
        try await wait("listening") { mailbox.readSnapshot()?.dictation?.requestID == id }
        try await Task.sleep(nanoseconds: 1_000_000_000)

        let ending = Task { await flow.endSessionAndWait() }
        for _ in 0..<1_000 where !flow.isEnding {
            await Task.yield()
        }

        XCTAssertTrue(flow.isEnding)
        flow.startSession()
        let ended = await ending.value
        XCTAssertEqual(ended, .startedAgain)
        try await wait("on again", timeout: 15) { mailbox.readSnapshot()?.phase == .ready && flow.micActive }
        XCTAssertEqual(mailbox.readSnapshot()?.result(for: id)?.outcome, .text)
        flow.endSession()
    }

    @MainActor
    func testEndDoesNotReportTheSessionOnAfterAnOverlappingRestartFailed() async throws {
        let audio = root.appendingPathComponent("speech.wav")
        try Tone.writeWAV(Tone.audio([0.1, 1, 0.6]), to: audio)
        UserDefaults.standard.set(audio.path, forKey: "DebugAudioFile")
        let broken = root.appendingPathComponent("broken.wav")
        try Data("not audio".utf8).write(to: broken)
        let engine = WatchingEngine()
        engine.transcribeDelay = 2_000_000_000
        let flow = makeFlow(engine: engine)
        let started = await flow.startSessionAndWait()
        XCTAssertEqual(started, .ready)
        let id = UUID()
        try flow.mailbox.send(.start(id, language: .english, hostID: "notes"))
        flow.drainInbox()
        XCTAssertEqual(flow.state.dictation?.requestID, id)
        try await Task.sleep(nanoseconds: 1_000_000_000)

        // Hold End at its poll until the microphone has actually stopped and the overlapping Start has failed.
        // No scheduling race between the intent's polling interval and the test.
        var restart: SessionStartOutcome?
        let ended = await flow.endSessionAndWait {
            try? await self.wait("microphone off") { !flow.micActive }
            UserDefaults.standard.set(broken.path, forKey: "DebugAudioFile")
            restart = await flow.startSessionAndWait(timeout: 5)
        }
        guard case .failed = restart else { return XCTFail("the restart did not fail: \(String(describing: restart))") }
        XCTAssertEqual(ended, .restartRequested)
        XCTAssertFalse(flow.micActive)
        try await wait("the final result") { flow.state.result(for: id) != nil }
        XCTAssertEqual(flow.state.result(for: id)?.outcome, .text)
    }

    /// Started again while the last dictation is written, with a microphone that won't come back: "Start dictation
    /// session" says so at once, and the dictation is still written, kept and delivered before the session ends.
    @MainActor
    func testAMicrophoneThatWontStartAgainNeverCostsTheDictationBeingWritten() async throws {
        let audio = root.appendingPathComponent("speech.wav")
        try Tone.writeWAV(Tone.audio([0.3, 1.2, 0.6]), to: audio)
        UserDefaults.standard.set(audio.path, forKey: "DebugAudioFile")
        let engine = WatchingEngine()
        let flow = makeFlow(engine: engine)
        let mailbox = FlowMailbox(paths: FlowPaths(root: root))
        flow.startSession()
        try await wait("the session") { mailbox.readSnapshot()?.phase == .ready }

        let id = UUID()
        try mailbox.send(.start(id, language: .english, hostID: "notes"))
        flow.drainInbox()
        try await wait("listening") { mailbox.readSnapshot()?.dictation?.requestID == id }
        try await Task.sleep(nanoseconds: 2_000_000_000)
        engine.transcribeDelay = 2_000_000_000
        let ended = await flow.endSessionAndWait()
        XCTAssertEqual(ended, .writingLastDictation)

        let broken = root.appendingPathComponent("broken.wav")
        try Data("not audio".utf8).write(to: broken)
        UserDefaults.standard.set(broken.path, forKey: "DebugAudioFile")
        let started = await flow.startSessionAndWait(timeout: 5)
        guard case .failed(let message) = started else {
            return XCTFail("\(started)")
        }

        XCTAssertTrue(message.hasPrefix("The microphone didn't start"), message)
        XCTAssertEqual(mailbox.readSnapshot()?.phase, .transcribing, "answered before the dictation is written")
        XCTAssertEqual(mailbox.readSnapshot()?.message, message)

        try await wait("the end", timeout: 15) { mailbox.readSnapshot()?.phase == .off }
        XCTAssertEqual(mailbox.readSnapshot()?.result(for: id)?.outcome, .text)
        XCTAssertEqual(flow.history.load().map(\.text), ["Testing the flow."])
        XCTAssertEqual(flow.lastEnd, .failed)
        XCTAssertEqual(mailbox.readSnapshot()?.message, message)
        XCTAssertFalse(flow.micActive)
    }

    /// The keyboard's mic opened the app (no session on): with the keyboard's request in the App Group, the session
    /// turns on and the keyboard's dictation listens at once (no button), for the keyboard's text box and language,
    /// while the listening screen shows. The keyboard then stops it as one started in place, and its text is its own.
    @MainActor
    func testTheKeyboardsLinkTurnsTheMicrophoneOnAndListensAtOnce() async throws {
        let audio = root.appendingPathComponent("speech.wav")
        try Tone.writeWAV(Tone.audio([0.3, 1.2, 0.6]), to: audio)
        UserDefaults.standard.set(audio.path, forKey: "DebugAudioFile")
        let live = FakeLiveActivity()
        let flow = makeFlow(liveActivity: live)
        let mailbox = FlowMailbox(paths: FlowPaths(root: root))
        let id = UUID()
        store.saveKeyboardLaunch(
            KeyboardLaunch(requestID: id, language: .hindiEnglish, hostID: "notes", createdAt: Date(), context: 7))
        XCTAssertFalse(flow.hasSession)

        flow.open(FlowURL.keyboardDictation(id))
        XCTAssertEqual(flow.pendingRoute, .keyboardDictation(id))
        try await wait("listening") { mailbox.readSnapshot()?.dictation?.requestID == id }
        let snapshot = try XCTUnwrap(mailbox.readSnapshot())
        XCTAssertEqual(snapshot.phase, .listening)
        XCTAssertEqual(snapshot.dictation?.owner, .keyboard)
        XCTAssertEqual(snapshot.dictation?.hostID, "notes")
        XCTAssertEqual(snapshot.dictation?.language, .hindiEnglish)
        XCTAssertTrue(flow.micActive)
        XCTAssertTrue(live.isShowing, "a session is on: its Live Activity shows")
        guard case .listening = flow.keyboardLaunchState else {
            return XCTFail("\(String(describing: flow.keyboardLaunchState))")
        }
        XCTAssertEqual(flow.settings.language, .english, "the dictation's language isn't saved as the preference")

        // The same link again (iOS delivering it twice) starts nothing new.
        flow.open(FlowURL.keyboardDictation(id))
        XCTAssertEqual(mailbox.readSnapshot()?.dictation?.requestID, id)

        try await Task.sleep(nanoseconds: 1_500_000_000)
        try mailbox.send(.stop(id))
        flow.drainInbox()
        try await wait("the result") { mailbox.readSnapshot()?.result(for: id) != nil }
        let result = try XCTUnwrap(mailbox.readSnapshot()?.result(for: id))
        XCTAssertEqual(result.outcome, .text)
        XCTAssertEqual(result.hostID, "notes")
        XCTAssertEqual(flow.keyboardLaunchState, .finished(result))
        XCTAssertTrue(flow.hasSession, "the session stays on for the next dictation in place")
        XCTAssertEqual(mailbox.readSnapshot()?.phase, .ready)

        try mailbox.send(.ack(id, .inserted))
        flow.drainInbox()
        XCTAssertEqual(flow.keyboardLaunchState, .done)
        // Back in the app later, the listening screen has gone.
        flow.sceneBecameActive()
        XCTAssertNil(flow.pendingRoute)
        XCTAssertNil(flow.keyboardLaunch)
        flow.endSession()
    }

    /// Only the keyboard's own recent request starts anything: the link alone (from a web page, say), an old request
    /// or another request's ID leaves the microphone off.
    @MainActor
    func testTheKeyboardsLinkWithoutItsRequestStartsNothing() async throws {
        let audio = root.appendingPathComponent("speech.wav")
        try Tone.writeWAV(Tone.audio([0.3]), to: audio)
        UserDefaults.standard.set(audio.path, forKey: "DebugAudioFile")
        let flow = makeFlow()
        flow.open(FlowURL.keyboardDictation(UUID()))
        let old = UUID()
        store.saveKeyboardLaunch(KeyboardLaunch(
            requestID: old, language: .english, hostID: "notes",
            createdAt: Date().addingTimeInterval(-FlowTiming.launchMaxAge - 1)))
        flow.open(FlowURL.keyboardDictation(old))
        flow.open(FlowURL.keyboardDictation(UUID()))
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertFalse(flow.hasSession)
        XCTAssertFalse(flow.micActive)
        XCTAssertNil(flow.pendingRoute)
        XCTAssertNil(flow.keyboardLaunch)
    }

    /// While a session only waits (the app in the background), nothing is read: no recognition, no voice detection, no
    /// model call. When it ends by itself, the model is let go.
    @MainActor
    func testAnIdleSessionReadsNothingAndLetsTheModelGoWhenItEnds() async throws {
        let audio = root.appendingPathComponent("speech.wav")
        try Tone.writeWAV(Tone.audio([0.3, 1.2, 0.6, 1.2, 0.6]), to: audio)
        UserDefaults.standard.set(audio.path, forKey: "DebugAudioFile")
        let engine = WatchingEngine()
        let flow = makeFlow(engine: engine)
        flow.startSession()
        try await wait("the model") { engine.loads.count == 1 && flow.loadedModelID != nil }
        flow.sceneEnteredBackground()
        let before = engine.calls.count
        try await Task.sleep(nanoseconds: 1_500_000_000)
        XCTAssertEqual(engine.calls.count, before, "the engine was called while the session waited: \(engine.calls)")
        XCTAssertTrue(flow.micActive, "the microphone stays on, ready")

        flow.tick(now: try XCTUnwrap(flow.state.expiresAt))
        XCTAssertFalse(flow.hasSession)
        XCTAssertFalse(flow.micActive)
        try await wait("the model let go") { engine.calls.contains { $0.call == "unload" } }
        XCTAssertNil(flow.loadedModelID)
    }

    /// Nobody has to end the session: after the chosen time without a dictation (5 minutes unless changed) it ends by
    /// itself and the microphone goes off, as checked; a dictation in between restarts the clock.
    @MainActor
    func testTheMicrophoneTurnsOffByItselfAfterTheIdleTime() async throws {
        let audio = root.appendingPathComponent("speech.wav")
        try Tone.writeWAV(Tone.audio([0.3]), to: audio)
        UserDefaults.standard.set(audio.path, forKey: "DebugAudioFile")
        let live = FakeLiveActivity()
        let flow = makeFlow(liveActivity: live)
        let mailbox = FlowMailbox(paths: FlowPaths(root: root))
        let id = UUID()
        store.saveKeyboardLaunch(KeyboardLaunch(requestID: id, language: .english, hostID: "notes", createdAt: Date()))
        flow.open(FlowURL.keyboardDictation(id))
        try await wait("listening") { mailbox.readSnapshot()?.dictation?.requestID == id }
        try mailbox.send(.cancel(id))
        flow.drainInbox()
        let ready = Date()
        let expires = try XCTUnwrap(flow.state.expiresAt)
        XCTAssertEqual(expires.timeIntervalSince(ready), 5 * 60, accuracy: 2)
        XCTAssertTrue(flow.micActive)

        flow.tick(now: expires.addingTimeInterval(-1))
        XCTAssertTrue(flow.hasSession)
        flow.tick(now: expires)
        XCTAssertFalse(flow.hasSession)
        XCTAssertEqual(flow.lastEnd, .idle)
        XCTAssertFalse(flow.micActive, "the microphone is off")
        XCTAssertEqual(mailbox.readSnapshot()?.phase, .off)
        XCTAssertFalse(live.isShowing)
        XCTAssertEqual(DictationStatus.load(from: FlowPaths(root: root))?.display, .off)
    }

    /// My words on the Flow tab: added (several at once, no repeats in any case), changed and removed in the same
    /// setting Settings › My words shows, and that the dictations use.
    @MainActor
    func testMyWordsFromTheFlowTabAreTheSettingsList() {
        let flow = makeFlow()
        let defaults = FlowSettings.defaultVocabulary
        XCTAssertTrue(flow.addWords("Kubernetes, Shivam"))
        XCTAssertEqual(store.load().vocabulary, defaults + ["Kubernetes", "Shivam"])
        XCTAssertFalse(flow.addWords("kubernetes"), "already listed")
        flow.replaceWord("Shivam", with: "Shivam Kumar")
        flow.removeWord("vibe coding")
        let expected = defaults.filter { $0 != "vibe coding" } + ["Kubernetes", "Shivam Kumar"]
        XCTAssertEqual(store.load().vocabulary, expected)
        XCTAssertEqual(makeFlow().settings.vocabulary, expected, "what Settings reads")
        flow.replaceWord("Kubernetes", with: " ")
        XCTAssertFalse(store.load().vocabulary.contains("Kubernetes"), "an empty word is removed")
    }

    /// "Start dictation session" finishes once the microphone is on, or fails with the reason.
    @MainActor
    func testStartingFromTheShortcutWaitsForTheMicrophoneOrSaysWhyNot() async throws {
        let broken = root.appendingPathComponent("broken.wav")
        try Data("not audio".utf8).write(to: broken)
        UserDefaults.standard.set(broken.path, forKey: "DebugAudioFile")
        let flow = makeFlow()
        let failed = await flow.startSessionAndWait(timeout: 5)
        guard case .failed(let message) = failed else {
            return XCTFail("\(failed)")
        }

        XCTAssertTrue(message.hasPrefix("The microphone didn't start"), message)
        XCTAssertFalse(flow.hasSession)
        XCTAssertFalse(flow.micActive)

        let audio = root.appendingPathComponent("speech.wav")
        try Tone.writeWAV(Tone.audio([0.3]), to: audio)
        UserDefaults.standard.set(audio.path, forKey: "DebugAudioFile")
        let started = await flow.startSessionAndWait(timeout: 5)
        XCTAssertEqual(started, .ready)
        XCTAssertTrue(flow.micActive)
        let ended = await flow.endSessionAndWait()
        XCTAssertEqual(ended, .ended)
        XCTAssertFalse(flow.micActive)
    }

    /// A dictation in the app may use the GPU, but if the app is left before it's finished, the rest runs on the CPU.
    @MainActor
    func testADictationInTheAppFinishesOnTheCPUWhenTheAppIsLeft() async throws {
        let audio = root.appendingPathComponent("speech.wav")
        try Tone.writeWAV(Tone.audio([0.3, 1.2, 0.6, 1.2, 0.6]), to: audio)
        UserDefaults.standard.set(audio.path, forKey: "DebugAudioFile")
        let engine = WatchingEngine()
        engine.gpuAvailable = true
        let flow = makeFlow(engine: engine)
        flow.updateSettings { $0.language = .hindiEnglish }
        flow.sceneBecameActive()

        let dictation = Task { await flow.dictateInApp(source: HistoryStore.sourcePad, autoStop: false) }
        try await wait("the model") { engine.calls.contains { $0.call == "load" } }
        XCTAssertEqual(engine.calls.first { $0.call == "load" }?.allowGPU, true)
        try await Task.sleep(nanoseconds: 2_500_000_000)

        flow.sceneWillResignActive()
        flow.sceneEnteredBackground()
        let result = await dictation.value
        XCTAssertEqual(result.outcome, .text)
        let lastLoad = try XCTUnwrap(engine.calls.lastIndex { $0.call == "load" })
        XCTAssertFalse(engine.calls[lastLoad].allowGPU, "the model wasn't moved to the CPU: \(engine.calls)")
        let finishing = engine.calls[(lastLoad + 1)...]
        XCTAssertTrue(finishing.contains { $0.call == "transcribe" }, "\(engine.calls)")
        XCTAssertFalse(finishing.contains { $0.allowGPU }, "\(engine.calls)")
    }

    /// "Dictate to clipboard" while the pad is dictating is refused, and the pad's dictation stays the app's (its
    /// screen keeps its Stop and Cancel).
    @MainActor
    func testARefusedDictationInTheAppLeavesTheOneRunningAlone() async throws {
        let audio = root.appendingPathComponent("speech.wav")
        try Tone.writeWAV(Tone.audio([0.3, 1.2, 0.6]), to: audio)
        UserDefaults.standard.set(audio.path, forKey: "DebugAudioFile")
        let flow = makeFlow()
        let pad = Task { await flow.dictateInApp(source: HistoryStore.sourcePad, autoStop: false) }
        try await wait("the pad's dictation") { flow.appDictation != nil }
        let running = try XCTUnwrap(flow.appDictation)

        let refused = await flow.dictateToClipboard()
        XCTAssertEqual(refused.outcome, .failed)
        XCTAssertEqual(refused.error, "Already dictating in the app.")
        XCTAssertEqual(flow.appDictation, running)
        XCTAssertEqual(flow.state.dictation?.requestID, running.requestID)

        flow.stopAppDictation()
        let result = await pad.value
        XCTAssertEqual(result.requestID, running.requestID)
        XCTAssertNil(flow.appDictation)
    }

    /// A dictation in the app whose audio can't start ends there, once, saying why.
    @MainActor
    func testADictationInTheAppThatCantStartEndsOnceSayingWhy() async throws {
        let audio = root.appendingPathComponent("broken.wav")
        try Data("not audio".utf8).write(to: audio)
        UserDefaults.standard.set(audio.path, forKey: "DebugAudioFile")
        let flow = makeFlow()

        let result = await flow.dictateInApp(source: HistoryStore.sourcePad, autoStop: false)
        XCTAssertEqual(result.outcome, .failed)
        XCTAssertTrue(result.error?.hasPrefix("The microphone didn't start") == true, result.error ?? "no error")
        XCTAssertNil(flow.appDictation)
        XCTAssertNil(flow.state.dictation)
    }

    /// The "Dictation session" control from the background: the Live Activity is on screen before the microphone (iOS
    /// stops an audio-recording intent that records without one), and it, the control and `status.json` follow the
    /// microphone as it is: paused while another app has it, off once the session ends.
    @MainActor
    func testTheControlShowsTheLiveActivityBeforeTheMicrophoneAndItFollowsTheMicrophone() async throws {
        let audio = root.appendingPathComponent("speech.wav")
        try Tone.writeWAV(Tone.audio([0.3, 1.2, 0.6]), to: audio)
        UserDefaults.standard.set(audio.path, forKey: "DebugAudioFile")
        let live = FakeLiveActivity()
        var reloads = 0
        let flow = makeFlow(liveActivity: live, onReloadControls: { reloads += 1 })
        live.micActive = { [weak flow] in flow?.micActive ?? false }
        let paths = FlowPaths(root: root)
        XCTAssertEqual(DictationStatus.load(from: paths)?.display, .off)
        flow.sceneEnteredBackground()

        let started = await flow.startSessionFromControl(canPrompt: false, timeout: 5)
        XCTAssertEqual(started, .ready)
        XCTAssertEqual(live.starts.count, 1)
        XCTAssertEqual(live.starts.first?.status.display, .starting)
        XCTAssertEqual(live.starts.first?.micActive, false, "the Live Activity came after the microphone")
        XCTAssertEqual(live.shown?.display, .ready)
        XCTAssertEqual(live.shown?.micOn, true)
        let on = try XCTUnwrap(DictationStatus.load(from: paths))
        XCTAssertTrue(on.isOn(at: Date()))
        XCTAssertEqual(on.sessionID, flow.state.sessionID)
        XCTAssertGreaterThan(reloads, 0)

        let reloadsBefore = reloads
        flow.interrupted(.began)
        XCTAssertEqual(DictationStatus.load(from: paths)?.display, .paused)
        XCTAssertEqual(DictationStatus.load(from: paths)?.isOn, false)
        XCTAssertEqual(live.shown?.display, .paused)
        XCTAssertEqual(live.shown?.message, "Paused: another app is using the microphone.")
        XCTAssertGreaterThan(reloads, reloadsBefore, "the control shows it's off")

        flow.interrupted(.ended(shouldResume: true))
        try await wait("the microphone back") { DictationStatus.load(from: paths)?.isOn == true }
        XCTAssertEqual(live.shown?.display, .ready)

        let ended = await flow.endSessionFromControl()
        XCTAssertEqual(ended, .ended)
        XCTAssertFalse(flow.micActive)
        XCTAssertFalse(live.isShowing)
        XCTAssertEqual(live.ended.last?.display, .off)
        XCTAssertEqual(DictationStatus.load(from: paths)?.display, .off)
        XCTAssertEqual(live.starts.count, 1)
    }

    /// Without a Live Activity (Live Activities turned off, say) the control never leaves the microphone on: it
    /// doesn't start, and a session already on ends.
    @MainActor
    func testTheControlLeavesTheMicrophoneOffWithoutALiveActivity() async throws {
        let audio = root.appendingPathComponent("speech.wav")
        try Tone.writeWAV(Tone.audio([0.3, 1.2, 0.6]), to: audio)
        UserDefaults.standard.set(audio.path, forKey: "DebugAudioFile")
        let live = FakeLiveActivity()
        live.failure = "Live Activities are off."
        let flow = makeFlow(liveActivity: live)

        let refused = await flow.startSessionFromControl(canPrompt: false, timeout: 5)
        XCTAssertEqual(refused, .failed("Live Activities are off."))
        XCTAssertFalse(flow.hasSession)
        XCTAssertFalse(flow.micActive)

        // Started in the app (on screen, where no Live Activity is needed), then the control.
        let started = await flow.startSessionAndWait(timeout: 5)
        XCTAssertEqual(started, .ready)
        XCTAssertTrue(flow.micActive)
        let ended = await flow.startSessionFromControl(canPrompt: false, timeout: 5)
        XCTAssertEqual(ended, .failed("Live Activities are off. The session was ended, so the microphone is off."))
        XCTAssertFalse(flow.hasSession)
        XCTAssertFalse(flow.micActive)
        XCTAssertEqual(DictationStatus.load(from: FlowPaths(root: root))?.display, .off)
    }

    /// The control turned off while the dictation pad has the microphone: the Live Activity stays until the
    /// microphone is off (iOS stops an app recording without one).
    @MainActor
    func testTheLiveActivityStaysWhileTheMicrophoneIsOn() async throws {
        let audio = root.appendingPathComponent("speech.wav")
        try Tone.writeWAV(Tone.audio([0.3, 1.2, 0.6]), to: audio)
        UserDefaults.standard.set(audio.path, forKey: "DebugAudioFile")
        let live = FakeLiveActivity()
        let flow = makeFlow(liveActivity: live)
        let started = await flow.startSessionFromControl(canPrompt: true, timeout: 5)
        XCTAssertEqual(started, .ready)
        let pad = Task { await flow.dictateInApp(source: HistoryStore.sourcePad, autoStop: false) }
        try await wait("the pad's dictation") { flow.appDictation != nil }

        let ended = await flow.endSessionFromControl()
        XCTAssertEqual(ended, .micInUseByApp)
        XCTAssertTrue(flow.micActive)
        XCTAssertTrue(live.isShowing)
        XCTAssertEqual(live.shown?.display, .dictatingInApp)
        XCTAssertEqual(DictationStatus.load(from: FlowPaths(root: root))?.isOn, false)

        flow.stopAppDictation()
        _ = await pad.value
        try await wait("the microphone off") { !flow.micActive }
        XCTAssertFalse(live.isShowing)
        XCTAssertEqual(live.ended.last?.display, .off)
    }

    /// The keyboard's language changed with no session on (saved, not yet read by the app), then the control from the
    /// background: the Live Activity it asked for, in that language, is the one on screen as the microphone opens.
    @MainActor
    func testTheControlReadsAPendingLanguageBeforeItsLiveActivity() async throws {
        let audio = root.appendingPathComponent("speech.wav")
        try Tone.writeWAV(Tone.audio([0.3, 1.2, 0.6]), to: audio)
        UserDefaults.standard.set(audio.path, forKey: "DebugAudioFile")
        let live = FakeLiveActivity()
        live.allowedStarts = 1
        let flow = makeFlow(liveActivity: live)
        live.micActive = { [weak flow] in flow?.micActive ?? false }
        flow.sceneEnteredBackground()
        XCTAssertNil(store.keyboardLanguage(with: flow.state, togglingFrom: .english).command)
        XCTAssertEqual(flow.settings.language, .english)

        let started = await flow.startSessionFromControl(canPrompt: false, timeout: 5)
        XCTAssertEqual(started, .ready)
        XCTAssertTrue(flow.micActive)
        XCTAssertTrue(live.isShowing, "the microphone is on without its Live Activity")
        XCTAssertEqual(live.starts.count, 1)
        XCTAssertEqual(live.refused, 0)
        XCTAssertTrue(live.ended.isEmpty, "the Live Activity asked for was ended before the microphone opened")
        XCTAssertEqual(live.starts.first?.micActive, false)
        XCTAssertEqual(live.starts.first?.status.language, .hindiEnglish)
        XCTAssertEqual(live.shown?.language, .hindiEnglish)
        XCTAssertEqual(flow.state.language, .hindiEnglish)

        let ended = await flow.endSessionFromControl()
        XCTAssertEqual(ended, .ended)
        XCTAssertFalse(live.isShowing)
    }

    /// The control's Live Activity gone before the microphone opened (and iOS refusing another from the background):
    /// the microphone stays off and the control says so; it never reports the session on.
    @MainActor
    func testTheControlLeavesTheMicrophoneOffIfItsLiveActivityIsGoneBeforeItOpens() async throws {
        let audio = root.appendingPathComponent("speech.wav")
        try Tone.writeWAV(Tone.audio([0.3, 1.2, 0.6]), to: audio)
        UserDefaults.standard.set(audio.path, forKey: "DebugAudioFile")
        let live = FakeLiveActivity()
        live.allowedStarts = 1
        live.dismissOnNextUpdate = true
        let flow = makeFlow(liveActivity: live)
        live.micActive = { [weak flow] in flow?.micActive ?? false }
        flow.sceneEnteredBackground()

        let started = await flow.startSessionFromControl(canPrompt: false, timeout: 5)
        XCTAssertEqual(started, .failed("\(FlowController.noLiveActivityMessage) The microphone stayed off."))
        XCTAssertEqual(live.starts.count, 1)
        XCTAssertFalse(live.isShowing)
        XCTAssertFalse(flow.micActive)
        XCTAssertFalse(flow.hasSession)
        XCTAssertEqual(DictationStatus.load(from: FlowPaths(root: root))?.display, .off)

        // On screen, the app's own Start needs no Live Activity.
        flow.sceneBecameActive()
        let again = await flow.startSessionAndWait(timeout: 5)
        XCTAssertEqual(again, .ready)
        XCTAssertTrue(flow.micActive)
        flow.endSession()
    }

    /// The control turned off with no Live Activity possible while the pad dictates: the pad's dictation is stopped as
    /// its Stop does (written, kept) so the microphone goes off, and that's what's reported. Cancel still discards.
    @MainActor
    func testTurningTheControlOffWithoutALiveActivityKeepsWhatThePadRecorded() async throws {
        let audio = root.appendingPathComponent("speech.wav")
        try Tone.writeWAV(Tone.audio([0.3, 1.2, 0.6]), to: audio)
        UserDefaults.standard.set(audio.path, forKey: "DebugAudioFile")
        let live = FakeLiveActivity()
        live.failure = "Live Activities are off."
        let flow = makeFlow(liveActivity: live)
        let started = await flow.startSessionAndWait(timeout: 5)
        XCTAssertEqual(started, .ready)
        let pad = Task { await flow.dictateInApp(source: HistoryStore.sourcePad, autoStop: false) }
        try await wait("the pad's dictation") { flow.appDictation != nil }
        try await Task.sleep(nanoseconds: 2_000_000_000)

        let ended = await flow.endSessionFromControl()
        XCTAssertEqual(ended, .ended)
        XCTAssertFalse(flow.micActive)
        XCTAssertFalse(flow.hasSession)
        let result = await pad.value
        XCTAssertEqual(result.outcome, .text)
        XCTAssertEqual(result.text, "Testing the flow.")
        XCTAssertEqual(flow.history.load().map(\.text), ["Testing the flow."])
        XCTAssertNil(flow.appDictation)

        let cancelled = Task { await flow.dictateInApp(source: HistoryStore.sourcePad, autoStop: false) }
        try await wait("the pad's dictation") { flow.appDictation != nil }
        try await Task.sleep(nanoseconds: 1_000_000_000)
        flow.cancelAppDictation()
        let discarded = await cancelled.value
        XCTAssertEqual(discarded.outcome, .cancelled)
        try await wait("the microphone off") { !flow.micActive }
        XCTAssertEqual(flow.history.load().map(\.text), ["Testing the flow."])
    }

    /// A keyboard's Start in English read late (it had timed out and been cancelled) and the language chosen after it:
    /// the Start's language is its dictation's only, never the saved choice, before or after that choice is read.
    @MainActor
    func testALateStartDoesNotReplaceTheLanguageChosenAfterIt() async throws {
        let audio = root.appendingPathComponent("speech.wav")
        try Tone.writeWAV(Tone.audio([0.3]), to: audio)
        UserDefaults.standard.set(audio.path, forKey: "DebugAudioFile")
        let flow = makeFlow()
        let started = await flow.startSessionAndWait(timeout: 5)
        XCTAssertEqual(started, .ready)
        XCTAssertEqual(flow.state.language, .english)

        let late = UUID()
        try flow.mailbox.send(.start(late, language: .english, hostID: "notes"))
        try flow.mailbox.send(.cancel(late))
        let choice = try XCTUnwrap(store.keyboardLanguage(with: flow.state, togglingFrom: .english).command)
        try flow.mailbox.send(choice)
        flow.drainInbox()
        XCTAssertTrue(flow.state.receipts.contains(.init(.setLanguage, choice.id)))
        XCTAssertEqual(store.load().language, .hindiEnglish)
        XCTAssertEqual(flow.settings.language, .hindiEnglish)
        XCTAssertEqual(flow.state.language, .hindiEnglish)
        // The keyboard hasn't read its receipt yet. Its first read comes during a different English dictation.
        let later = UUID()
        try flow.mailbox.send(.start(later, language: .english, hostID: "notes"))
        flow.drainInbox()
        let listening = try XCTUnwrap(flow.mailbox.readSnapshot())
        XCTAssertEqual(listening.dictation?.requestID, later)
        XCTAssertTrue(listening.receipts.contains(.init(.setLanguage, choice.id)))
        let acknowledged = store.keyboardLanguage(with: listening)
        XCTAssertNil(acknowledged.command)
        XCTAssertEqual(acknowledged.language, .english, "show the active dictation's language")
        XCTAssertEqual(store.load().language, .hindiEnglish, "reading a receipt isn't a preference edit")

        try flow.mailbox.send(.cancel(later))
        flow.drainInbox()
        flow.reloadSettings()
        XCTAssertNil(flow.state.dictation)
        XCTAssertEqual(flow.settings.language, .hindiEnglish)
        XCTAssertEqual(flow.state.language, .hindiEnglish)
        XCTAssertEqual(store.load().language, .hindiEnglish)
        XCTAssertEqual(store.keyboardLanguage(with: flow.state).language, .hindiEnglish)

        // A Start in the saved language, and the app's own choice, as before.
        let current = UUID()
        try flow.mailbox.send(.start(current, language: .hindiEnglish, hostID: "notes"))
        try flow.mailbox.send(.cancel(current))
        flow.drainInbox()
        XCTAssertEqual(flow.state.language, .hindiEnglish)
        flow.updateSettings { $0.language = .english }
        XCTAssertEqual(flow.state.language, .english)
        XCTAssertEqual(store.load().language, .english)
        flow.endSession()
    }

    /// The pad dictating, then the control: its Live Activity shown, then gone before the session's microphone opens
    /// (and iOS refusing another). The microphone is the pad's, already on: the pad's dictation is stopped as its Stop
    /// does (written, kept), and the control says the microphone is off because it is.
    @MainActor
    func testTheControlKeepsThePadsDictationIfItsLiveActivityIsGoneBeforeTheSessionOpens() async throws {
        let audio = root.appendingPathComponent("speech.wav")
        try Tone.writeWAV(Tone.audio([0.3, 1.2, 0.6]), to: audio)
        UserDefaults.standard.set(audio.path, forKey: "DebugAudioFile")
        let live = FakeLiveActivity()
        live.allowedStarts = 1
        live.dismissOnNextUpdate = true
        let flow = makeFlow(liveActivity: live)
        live.micActive = { [weak flow] in flow?.micActive ?? false }
        let pad = Task { await flow.dictateInApp(source: HistoryStore.sourcePad, autoStop: false) }
        try await wait("the pad's dictation") { flow.appDictation != nil }
        try await Task.sleep(nanoseconds: 2_000_000_000)
        XCTAssertTrue(flow.micActive)

        let started = await flow.startSessionFromControl(canPrompt: true, timeout: 5)
        XCTAssertEqual(started, .failed(
            "\(FlowController.noLiveActivityMessage) The dictation in the app was stopped and kept, so the microphone is off."))
        XCTAssertEqual(live.starts.count, 1)
        XCTAssertGreaterThan(live.refused, 0, "the Live Activity wasn't asked for again before the session's microphone")
        XCTAssertFalse(live.isShowing)
        XCTAssertFalse(flow.micActive)
        XCTAssertFalse(flow.hasSession)
        if flow.micActive {
            // Failed above: the pad's still recording (it would never finish on its own).
            flow.stopAppDictation()
        }

        let result = await pad.value
        XCTAssertEqual(result.outcome, .text)
        XCTAssertEqual(result.text, "Testing the flow.")
        XCTAssertEqual(flow.history.load().map(\.text), ["Testing the flow."])
        XCTAssertNil(flow.appDictation)
        XCTAssertEqual(DictationStatus.load(from: FlowPaths(root: root))?.display, .off)
    }

    /// The control's session in the background, a call, and its Live Activity dismissed meanwhile (iOS refusing
    /// another from the background): when the call ends, or after a lost input, the microphone isn't turned back on
    /// without it; the session ends and says why.
    @MainActor
    func testTheControlsSessionDoesNotTurnTheMicrophoneBackOnWithoutItsLiveActivity() async throws {
        let audio = root.appendingPathComponent("speech.wav")
        try Tone.writeWAV(Tone.audio([0.3, 1.2, 0.6]), to: audio)
        UserDefaults.standard.set(audio.path, forKey: "DebugAudioFile")
        let live = FakeLiveActivity()
        live.allowedStarts = 1
        let flow = makeFlow(liveActivity: live)
        live.micActive = { [weak flow] in flow?.micActive ?? false }
        let paths = FlowPaths(root: root)
        flow.sceneEnteredBackground()

        let started = await flow.startSessionFromControl(canPrompt: false, timeout: 5)
        XCTAssertEqual(started, .ready)
        XCTAssertTrue(flow.micActive)
        flow.interrupted(.began)
        XCTAssertEqual(live.shown?.display, .paused)
        live.dismiss()
        flow.interrupted(.ended(shouldResume: true))
        XCTAssertFalse(flow.micActive)
        XCTAssertFalse(flow.hasSession)
        XCTAssertFalse(live.isShowing)
        XCTAssertEqual(live.starts.count, 1)
        XCTAssertGreaterThan(live.refused, 0, "the Live Activity wasn't asked for again before the microphone")
        XCTAssertEqual(flow.lastEnd, .failed)
        XCTAssertEqual(flow.state.message, FlowController.noLiveActivityToResumeMessage)
        XCTAssertEqual(DictationStatus.load(from: paths)?.display, .off)

        // The input lost (a route change), its Live Activity dismissed before the retry.
        live.allowedStarts = 2
        let again = await flow.startSessionFromControl(canPrompt: false, timeout: 5)
        XCTAssertEqual(again, .ready)
        XCTAssertTrue(live.isShowing)
        flow.inputRetryDelay = 0.3
        flow.interrupted(.inputLost("The route changed."))
        live.dismiss()
        try await wait("the session ended") { !flow.hasSession }
        XCTAssertFalse(flow.micActive)
        XCTAssertFalse(live.isShowing)
        XCTAssertEqual(live.starts.count, 2)
        XCTAssertEqual(flow.lastEnd, .failed)
        XCTAssertEqual(flow.state.message, FlowController.noLiveActivityToResumeMessage)
        XCTAssertEqual(DictationStatus.load(from: paths)?.display, .off)
    }

    /// What the control's rule leaves as it was: a session the app started turns its microphone back on after a call
    /// with no Live Activity (Live Activities off); the control's own turns it back on once its Live Activity is shown
    /// again, by the app on screen or as the microphone reopens.
    @MainActor
    func testOnlyTheControlsSessionNeedsItsLiveActivityToTurnTheMicrophoneBackOn() async throws {
        let audio = root.appendingPathComponent("speech.wav")
        try Tone.writeWAV(Tone.audio([0.3, 1.2, 0.6]), to: audio)
        UserDefaults.standard.set(audio.path, forKey: "DebugAudioFile")
        let live = FakeLiveActivity()
        live.failure = "Live Activities are off."
        let flow = makeFlow(liveActivity: live)
        live.micActive = { [weak flow] in flow?.micActive ?? false }
        let paths = FlowPaths(root: root)
        let started = await flow.startSessionAndWait(timeout: 5)
        XCTAssertEqual(started, .ready)
        flow.sceneEnteredBackground()
        flow.interrupted(.began)
        flow.interrupted(.ended(shouldResume: true))
        try await wait("the microphone back") { DictationStatus.load(from: paths)?.isOn == true }
        XCTAssertTrue(flow.micActive)
        XCTAssertFalse(live.isShowing)
        flow.endSession()
        try await wait("the microphone off") { !flow.micActive }

        live.failure = nil
        live.allowedStarts = 1
        let fromControl = await flow.startSessionFromControl(canPrompt: false, timeout: 5)
        XCTAssertEqual(fromControl, .ready)
        flow.interrupted(.began)
        live.dismiss()
        // On screen, iOS lets the app show it again.
        live.allowedStarts = 2
        flow.sceneBecameActive()
        XCTAssertTrue(live.isShowing)
        flow.interrupted(.ended(shouldResume: true))
        try await wait("the microphone back") { DictationStatus.load(from: paths)?.isOn == true }
        XCTAssertTrue(flow.micActive)
        XCTAssertTrue(flow.hasSession)
        XCTAssertEqual(live.shown?.display, .ready)
        XCTAssertEqual(live.starts.count, 2)

        // Dismissed during another call, and shown again as the microphone reopens (iOS allowing it).
        flow.sceneEnteredBackground()
        flow.interrupted(.began)
        live.dismiss()
        live.allowedStarts = 3
        flow.interrupted(.ended(shouldResume: true))
        try await wait("the microphone back") { DictationStatus.load(from: paths)?.isOn == true }
        XCTAssertTrue(flow.micActive)
        XCTAssertTrue(live.isShowing)
        XCTAssertEqual(live.shown?.display, .ready)
        XCTAssertEqual(live.starts.count, 3)

        let ended = await flow.endSessionFromControl()
        XCTAssertEqual(ended, .ended)
        XCTAssertFalse(flow.micActive)
        XCTAssertFalse(live.isShowing)
        XCTAssertEqual(DictationStatus.load(from: paths)?.display, .off)
    }
}

/// The Live Activity, as shown, without ActivityKit: what each start showed, with the microphone then.
@MainActor
final class FakeLiveActivity: LiveActivityPresenting {
    var failure: String?
    /// After this many, starts are refused (as iOS refuses one from the background).
    var allowedStarts: Int?
    /// The next update finds it gone (the user dismissed it, or iOS ended it).
    var dismissOnNextUpdate = false
    var micActive: () -> Bool = { false }
    private(set) var starts: [(status: DictationStatus, micActive: Bool)] = []
    private(set) var refused = 0
    private(set) var shown: DictationStatus?
    private(set) var ended: [DictationStatus] = []

    var isShowing: Bool { shown != nil }

    func start(_ status: DictationStatus, staleDate: Date?) throws {
        if let failure {
            throw LiveActivityError(errorDescription: failure)
        }

        if let allowedStarts, starts.count >= allowedStarts {
            refused += 1
            throw LiveActivityError(errorDescription: "A Live Activity can't be started from the background.")
        }

        starts.append((status, micActive()))
        shown = status
    }

    func update(_ status: DictationStatus, staleDate: Date?) {
        guard shown != nil else { return }
        if dismissOnNextUpdate {
            dismissOnNextUpdate = false
            shown = nil
            return
        }

        shown = status
    }

    func end(_ status: DictationStatus) {
        shown = nil
        ended.append(status)
    }

    /// The user swiped it away (the app didn't end it).
    func dismiss() {
        shown = nil
    }

    func endLeftovers() {}
}

/// The stub, noting each call and whether it was allowed the GPU, as the engine on an iPhone would run it: set up
/// once (with the GPU only if asked, and only where there is one: `gpuAvailable`), a model loaded with the GPU allowed
/// runs on it. Reads can be slowed down; a cancelled read stops at once.
private final class WatchingEngine: SpeechEngine, @unchecked Sendable {
    private let stub = StubSpeechEngine()
    private let lock = NSLock()
    private var log: [(call: String, allowGPU: Bool)] = []
    private var loadLog: [String] = []
    private var warmed = false
    private var gpu = false
    private var lastLoadAllowedGPU = false
    private var stoppedReads = 0

    var calls: [(call: String, allowGPU: Bool)] { lock.withLock { log } }
    var loads: [String] { lock.withLock { loadLog } }
    var cancelledReads: Int { lock.withLock { stoppedReads } }
    var transcribeDelay: UInt64 = 0
    var loadError: Error?
    /// What a stream's `finish()` throws (the engine's audio converter failed).
    var streamError: Error?
    /// The device has a GPU the engine can use (never in the Simulator).
    var gpuAvailable: Bool {
        get { lock.withLock { gpu } }
        set { lock.withLock { gpu = newValue } }
    }

    var name: String { stub.name }
    var models: [SpeechModelInfo] { stub.models }

    func isInstalled(_ model: SpeechModelInfo) -> Bool { stub.isInstalled(model) }

    func warmUp(allowGPU: Bool) async {
        let first = lock.withLock { () -> Bool in
            guard !warmed else { return false }
            warmed = true
            gpu = gpu && allowGPU
            return true
        }

        if first {
            note("warmUp", allowGPU)
        }
    }

    var isWarmedUp: Bool { lock.withLock { warmed } }
    var isGPUAvailable: Bool { lock.withLock { warmed && gpu } }

    func loadedModelUsesGPU() async -> Bool {
        lock.withLock { lastLoadAllowedGPU && warmed && gpu }
    }

    func load(_ model: SpeechModelInfo, allowGPU: Bool) async throws {
        await warmUp(allowGPU: allowGPU)
        note("load", allowGPU)
        if let loadError {
            throw loadError
        }

        try await stub.load(model, allowGPU: allowGPU)
        lock.withLock {
            loadLog.append(model.id)
            lastLoadAllowedGPU = allowGPU
        }
    }

    func unload() async {
        note("unload", false)
        await stub.unload()
    }

    func transcribe(_ samples: [Float], options: EngineOptions) async throws -> String {
        note("transcribe", options.allowGPU)
        if transcribeDelay > 0 {
            do {
                try await Task.sleep(nanoseconds: transcribeDelay)
            } catch {
                lock.withLock { stoppedReads += 1 }
                throw SpeechEngineError.cancelled
            }
        }

        return try await stub.transcribe(samples, options: options)
    }

    func makeStream(options: EngineOptions) async throws -> SpeechStreaming {
        note("stream", options.allowGPU)
        return WatchedStream(try await stub.makeStream(options: options), error: streamError) { [weak self] in
            self?.note("cancel stream", options.allowGPU)
        }
    }

    private func note(_ call: String, _ allowGPU: Bool) {
        lock.withLock { log.append((call, allowGPU)) }
    }
}

private final class WatchedStream: SpeechStreaming, @unchecked Sendable {
    private let stream: SpeechStreaming
    private let error: Error?
    private let cancelled: @Sendable () -> Void

    init(_ stream: SpeechStreaming, error: Error?, cancelled: @escaping @Sendable () -> Void) {
        self.stream = stream
        self.error = error
        self.cancelled = cancelled
    }

    func accept(_ samples: [Float]) { stream.accept(samples) }
    var partialText: String { stream.partialText }

    func finish() async throws -> String {
        if let error {
            throw error
        }

        return try await stream.finish()
    }

    func cancel() {
        cancelled()
        stream.cancel()
    }
}
