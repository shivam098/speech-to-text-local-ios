import XCTest
@testable import OfflineSpeech

/// Dictating into a `DictationStream`: the text while you speak, the final text, cancelling and the time limit.
final class StreamTests: XCTestCase {
    /// The streaming model's text grows word by word as the audio comes. Kroko (a streaming Zipformer) decodes 1.28 s
    /// of audio at a time (its encoder's `decode_chunk_len` is 128 frames of 10 ms), so the text gains a few words
    /// about every 1.28 s, and a phrase ends after 0.8 s of silence (sherpa-onnx endpoint rule 2, as on the Mac).
    func testTheLiveModelTypesWordByWord() async throws {
        let model = SpeechModelCatalog.englishLive
        let engine = try await loadedEngine(model)
        let clip = try TestFiles.clip("english-long")
        let stream = try await engine.makeStream(options: TranscriptionOptions())
        XCTAssertEqual(stream.model, model)

        let snapshots = await stream.speak(clip)
        let first = try XCTUnwrap(snapshots.first { !$0.partialText.isEmpty }, "no text while speaking")
        XCTAssertLessThan(first.seconds, 2.5)
        let distinct = Set(snapshots.map(\.partialText)).count
        Metrics.record(model.id, "stream.distinctPartials", Double(distinct))
        // 38.5 s of speech in 1.28 s chunks: about 30 updates.
        XCTAssertGreaterThanOrEqual(distinct, 20, "the text should change with every chunk of audio")
        assertFinishedPhrasesOnlyGrow(snapshots)

        // The clip's pauses are 0.9 s, just over the 0.8 s an endpoint needs, so only some of them end a phrase.
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(snapshots.last).finishedPhrases.count, 1, "pauses end phrases")

        // Word counts rise steadily: no long silences in the text while there's speech.
        let counts = snapshots.map { WordErrorRate.words($0.partialText).count }
        XCTAssertGreaterThan(counts[counts.count / 2], counts.last! / 3)

        let final = try await finishTimed(stream, model, clip)
        XCTAssertLessThanOrEqual(WordErrorRate.of(final.text, clip.text), 0.15, final.text)
        XCTAssertEqual(final.text, stream.partialText, "the text so far is the final text at the end")
    }

    /// Without `settle()`: the stream picks up audio on its own while the microphone runs at real time.
    func testTheTextSoFarUpdatesOnItsOwn() async throws {
        let engine = try await loadedEngine(SpeechModelCatalog.englishLive)
        let clip = try TestFiles.clip("english")
        let stream = try await engine.makeStream(options: TranscriptionOptions())
        var seen: [String] = []
        for piece in clip.pieces(of: 0.1) {
            stream.accept(piece, sampleRate: clip.sampleRate)
            try await Task.sleep(nanoseconds: 100_000_000)
            seen.append(stream.partialText)
        }

        // 4.2 s of speech in 1.28 s chunks.
        XCTAssertGreaterThanOrEqual(Set(seen.filter { !$0.isEmpty }).count, 2, "\(seen)")
        XCTAssertEqual(stream.recordedSeconds, clip.seconds, accuracy: 0.001)
        let text = try await stream.finish()
        XCTAssertLessThanOrEqual(WordErrorRate.of(text, clip.text), 0.15, text)
    }

    /// Live typing with a model that isn't streaming: each phrase a pause ends is read once and kept.
    func testTheFastModelKeepsEachPhraseAPauseEnds() async throws {
        let model = SpeechModelCatalog.englishFast
        let engine = try await loadedEngine(model)
        let clip = try TestFiles.clip("english-long")
        let stream = try await engine.makeStream(options: TranscriptionOptions())

        let snapshots = await stream.speak(clip)
        let first = try XCTUnwrap(snapshots.first { !$0.partialText.isEmpty }, "no text while speaking")
        XCTAssertLessThan(first.seconds, 2.5)
        assertFinishedPhrasesOnlyGrow(snapshots)
        let kept = try XCTUnwrap(snapshots.last).finishedPhrases
        XCTAssertGreaterThanOrEqual(kept.count, 6, "the pauses between the eight sentences: \(kept)")

        let final = try await finishTimed(stream, model, clip)
        XCTAssertLessThanOrEqual(WordErrorRate.of(final.text, clip.text), 0.1, final.text)
        XCTAssertEqual(Array(final.phrases.prefix(kept.count)), kept, "kept phrases are in the final text as they were")
    }

    /// Live typing off: the text while you speak is only shown, and the whole recording is read at the end.
    func testWithoutLiveTypingTheEndReadsEverything() async throws {
        let model = SpeechModelCatalog.englishFast
        let engine = try await loadedEngine(model)
        let clip = try TestFiles.clip("english-long")
        var options = TranscriptionOptions()
        options.liveTyping = false
        let stream = try await engine.makeStream(options: options)

        let snapshots = await stream.speak(clip)
        XCTAssertTrue(snapshots.allSatisfy(\.finishedPhrases.isEmpty))
        XCTAssertFalse(try XCTUnwrap(snapshots.last).partialText.isEmpty)
        let final = try await finishTimed(stream, model, clip, label: "stream.noLiveTyping")
        XCTAssertLessThanOrEqual(WordErrorRate.of(final.text, clip.text), 0.1, final.text)
    }

    /// The microphone's rate (48 kHz) in 10 ms pieces, converted on the way in.
    func testMicrophoneRateAudio() async throws {
        let engine = try await loadedEngine(SpeechModelCatalog.englishFast)
        let clip = try TestFiles.clip("english-48k")
        XCTAssertEqual(clip.sampleRate, 48_000)
        let stream = try await engine.makeStream(options: TranscriptionOptions())
        _ = await stream.speak(clip, pieceSeconds: 0.01)
        XCTAssertFalse(stream.partialText.isEmpty)
        let text = try await stream.finish()
        XCTAssertLessThanOrEqual(WordErrorRate.of(text, clip.text), 0.1, text)
    }

    func testHindiEnglishFastStream() async throws {
        let model = SpeechModelCatalog.hindiEnglishFast
        let engine = try await loadedEngine(model)
        let clip = try TestFiles.clip("hindi")
        let stream = try await engine.makeStream(options: TranscriptionOptions())
        let snapshots = await stream.speak(clip)
        XCTAssertTrue(snapshots.contains { !$0.partialText.isEmpty })
        XCTAssertFalse(snapshots.contains { Hinglish.hasDevanagari($0.partialText) })
        let final = try await finishTimed(stream, model, clip)
        XCTAssertFalse(final.text.isEmpty)
        XCTAssertFalse(Hinglish.hasDevanagari(final.text), final.text)
    }

    /// The accurate Hindi + English model shows the fast one's reading while you speak, then reads it all itself.
    func testHindiEnglishAccurateShowsTheFastReadingWhileYouSpeak() async throws {
        try TestFiles.require(SpeechModelCatalog.hindiEnglishFast)
        let model = SpeechModelCatalog.hindiEnglishAccurate
        let engine = try await loadedEngine(model)
        let clip = try TestFiles.clip("hindi")
        let stream = try await engine.makeStream(options: TranscriptionOptions())
        let snapshots = await stream.speak(clip)
        XCTAssertTrue(snapshots.contains { !$0.partialText.isEmpty }, "the fast model's reading")
        XCTAssertTrue(snapshots.allSatisfy(\.finishedPhrases.isEmpty), "nothing is final until the end")
        let final = try await finishTimed(stream, model, clip)
        XCTAssertFalse(final.text.isEmpty)
        XCTAssertFalse(Hinglish.hasDevanagari(final.text), final.text)
    }

    func testCancelStopsTheDictation() async throws {
        let engine = try await loadedEngine(SpeechModelCatalog.englishFast)
        let clip = try TestFiles.clip("english")
        let stream = try await engine.makeStream(options: TranscriptionOptions())
        stream.accept(clip.samples, sampleRate: clip.sampleRate)
        stream.cancel()
        stream.cancel()
        stream.accept(clip.samples, sampleRate: clip.sampleRate)
        await assertThrows(.cancelled) { try await stream.finish() }
        await assertThrows(.cancelled) { try await stream.finish() }
    }

    /// Cancelling the task that waits for `finish()` cancels the dictation, without waiting for the model.
    func testCancellingTheTaskStopsFinish() async throws {
        let model = SpeechModelCatalog.englishAccurate
        let engine = try await loadedEngine(model)
        let clip = try TestFiles.clip("english-long")
        var options = TranscriptionOptions()
        options.liveTyping = false
        let stream = try await engine.makeStream(options: options)
        stream.accept(clip.samples, sampleRate: clip.sampleRate)

        let finishing = Task { try await stream.finish() }
        try await Task.sleep(nanoseconds: 200_000_000)
        let cancelled = await Metrics.time { () -> Result<String, Error> in
            finishing.cancel()
            return await finishing.result
        }
        XCTAssertThrowsError(try cancelled.value.get()) { error in
            XCTAssertTrue((error as? DictationError)?.matches(.cancelled) == true, "\(error)")
        }
        Metrics.record(model.id, "cancelSeconds", cancelled.seconds, "s")
        XCTAssertLessThan(cancelled.seconds, 1.5)
        await assertThrows(.cancelled) { try await stream.finish() }

        // The engine still works.
        let text = try await engine.transcribe(
            samples: Array(clip.samples.prefix(16_000 * 5)), sampleRate: clip.sampleRate, options: TranscriptionOptions())
        XCTAssertFalse(text.isEmpty)
    }

    func testFinishTwiceGivesTheSameTextAndCancelAfterwardsDoesNothing() async throws {
        let engine = try await loadedEngine(SpeechModelCatalog.englishFast)
        let clip = try TestFiles.clip("english")
        let stream = try await engine.makeStream(options: TranscriptionOptions())
        stream.accept(clip.samples, sampleRate: clip.sampleRate)
        let text = try await stream.finish()
        XCTAssertFalse(text.isEmpty)
        stream.accept(clip.samples, sampleRate: clip.sampleRate)
        stream.cancel()
        let again = try await stream.finish()
        XCTAssertEqual(again, text)
    }

    func testTheTimeLimit() async throws {
        let engine = try await loadedEngine(SpeechModelCatalog.englishFast)
        let clip = try TestFiles.clip("english")
        var options = TranscriptionOptions()
        options.maxSeconds = 2
        await assertThrows(.tooLong) {
            try await engine.transcribe(samples: clip.samples, sampleRate: clip.sampleRate, options: options)
        }

        let stream = try await engine.makeStream(options: options)
        _ = await stream.speak(clip)
        XCTAssertTrue(stream.reachedTimeLimit)
        XCTAssertEqual(stream.recordedSeconds, 2, accuracy: 0.001)
        let text = try await stream.finish()
        XCTAssertTrue(text.lowercased().hasPrefix("please send"), text)
        XCTAssertLessThan(WordErrorRate.words(text).count, WordErrorRate.words(clip.text).count)

        options.maxSeconds = 0
        let unlimited = try await engine.transcribe(samples: clip.samples, sampleRate: clip.sampleRate, options: options)
        XCTAssertFalse(unlimited.isEmpty)
    }

    func testBadSampleRatesAreReported() async throws {
        let engine = try await loadedEngine(SpeechModelCatalog.englishFast)
        await assertThrows(.engineFailure("")) {
            try await engine.transcribe(samples: [0, 0, 0], sampleRate: 0, options: TranscriptionOptions())
        }

        let stream = try await engine.makeStream(options: TranscriptionOptions())
        stream.accept([0, 0, 0], sampleRate: .nan)
        await assertThrows(.engineFailure("")) { try await stream.finish() }
    }

    /// A stream keeps its model when the engine unloads it, and an unload while loading cancels the load.
    func testUnloadingAndStreams() async throws {
        let engine = try await loadedEngine(SpeechModelCatalog.englishFast)
        let clip = try TestFiles.clip("english")
        let stream = try await engine.makeStream(options: TranscriptionOptions())
        await engine.unload()
        stream.accept(clip.samples, sampleRate: clip.sampleRate)
        let text = try await stream.finish()
        XCTAssertLessThanOrEqual(WordErrorRate.of(text, clip.text), 0.1, text)

        try TestFiles.require(SpeechModelCatalog.englishAccurate)
        let loading = Task { try await engine.load(SpeechModelCatalog.englishAccurate, allowGPU: true) }
        try await Task.sleep(nanoseconds: 50_000_000)
        await engine.unload()
        let result = await loading.result
        XCTAssertThrowsError(try result.get()) { error in
            XCTAssertTrue((error as? DictationError)?.matches(.cancelled) == true, "\(error)")
        }

        let loaded = await engine.loadedModel
        XCTAssertNil(loaded)
    }

    /// `unload()` also stops the loads waiting for the one in progress: none of them puts a model back afterwards.
    func testUnloadStopsTheLoadsWaitingTheirTurn() async throws {
        try TestFiles.require(SpeechModelCatalog.englishAccurate)
        try TestFiles.require(SpeechModelCatalog.englishFast)
        let engine = DictationEngine(modelsDirectory: TestFiles.models)

        // The speech queue is busy until `hold` is signalled: the first load waits for it, the second for the first.
        let hold = DispatchSemaphore(value: 0)
        engine.speech.queue.async { hold.wait() }
        let first = Task { try await engine.load(SpeechModelCatalog.englishAccurate, allowGPU: true) }
        try await Task.sleep(nanoseconds: 50_000_000)
        let second = Task { try await engine.load(SpeechModelCatalog.englishFast, allowGPU: true) }
        try await Task.sleep(nanoseconds: 50_000_000)
        await engine.unload()
        hold.signal()

        for load in [first, second] {
            let result = await load.result
            XCTAssertThrowsError(try result.get()) { error in
                XCTAssertTrue((error as? DictationError)?.matches(.cancelled) == true, "\(error)")
            }
        }

        let loaded = await engine.loadedModel
        XCTAssertNil(loaded)
        try await engine.load(SpeechModelCatalog.englishFast, allowGPU: true)
        let reloaded = await engine.loadedModel
        XCTAssertEqual(reloaded, SpeechModelCatalog.englishFast, "a load after unload() works")
    }

    /// Cancelling the task waiting in `finish()` before the model gets to it cancels the dictation as `cancel()` does:
    /// a later `finish()` throws too, and the stream lets go of its model.
    func testCancellingFinishBeforeItRunsCancelsTheDictation() async throws {
        let engine = try await loadedEngine(SpeechModelCatalog.englishFast)
        let clip = try TestFiles.clip("english")
        let stream = try await engine.makeStream(options: TranscriptionOptions())
        stream.accept(clip.samples, sampleRate: clip.sampleRate)
        weak let model = await engine.current
        XCTAssertNotNil(model)

        let hold = DispatchSemaphore(value: 0)
        engine.speech.queue.async { hold.wait() }
        let finishing = Task { try await stream.finish() }
        try await Task.sleep(nanoseconds: 100_000_000)
        finishing.cancel()
        hold.signal()
        await assertThrows(.cancelled) { try await finishing.value }
        await assertThrows(.cancelled) { try await stream.finish() }

        await engine.unload()
        await stream.settle()
        XCTAssertNil(model, "the cancelled stream still holds its model")
    }

    /// A model loaded for the GPU is let go before it's loaded again for the CPU (as the app goes to the background),
    /// so the two copies aren't in memory together.
    func testTheGPUCopyIsLetGoBeforeTheCPUCopyLoads() async throws {
        let model = SpeechModelCatalog.hindiEnglishFast
        try TestFiles.require(model)
        _ = try TestFiles.requireVAD()
        let spec = try XCTUnwrap(model.spec)
        let engine = DictationEngine(modelsDirectory: TestFiles.models)

        // The Simulator has no Metal for Whisper, so this copy runs on the CPU and only says it's the GPU's.
        var gpu: LoadedModel? = LoadedModel(
            spec: spec, directory: TestFiles.models,
            recognizer: try WhisperRecognizer(
                modelPath: spec.path(in: TestFiles.models).path,
                options: RecognizerOptions(threads: 2, audioContextSize: Decoding.finalAudioContext), useGPU: false),
            detector: nil, threads: 2, usesGPU: true)
        weak let gpuCopy = gpu
        await engine.install(try XCTUnwrap(gpu))
        gpu = nil
        let usedGPU = await engine.loadedModelUsesGPU
        XCTAssertTrue(usedGPU)

        // The CPU copy waits for the speech queue until `hold` is signalled.
        let hold = DispatchSemaphore(value: 0)
        engine.speech.queue.async { hold.wait() }
        let making = Task { try await engine.makeStream(options: TranscriptionOptions(allowGPU: false)) }
        let deadline = ContinuousClock.now + .seconds(5)
        while await engine.loadedModel != nil, ContinuousClock.now < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }

        XCTAssertNil(gpuCopy, "the GPU copy is still in memory while the CPU copy loads")
        hold.signal()
        let stream = try await making.value
        stream.cancel()
        let loaded = await engine.loadedModel
        let usesGPU = await engine.loadedModelUsesGPU
        XCTAssertEqual(loaded, model)
        XCTAssertFalse(usesGPU)
    }

    /// Audio the converter can't take fails the dictation, rather than going missing from a text that looks complete.
    func testAudioThatCantBeConvertedFailsTheDictation() async throws {
        let engine = try await loadedEngine(SpeechModelCatalog.englishFast)
        let clip = try TestFiles.clip("english")
        let stream = try await engine.makeStream(options: TranscriptionOptions())
        stream.accept(clip.samples, sampleRate: clip.sampleRate)
        await stream.settle()

        // AVAudioConverter takes rates up to a few MHz.
        stream.accept([Float](repeating: 0, count: 1000), sampleRate: 1e9)
        await stream.settle()
        stream.accept(clip.samples, sampleRate: clip.sampleRate)
        await assertThrows(.engineFailure("")) { try await stream.finish() }
        await assertThrows(.engineFailure("")) { try await stream.finish() }
    }

    /// `.infinity`, or any number too big for a count of samples, is no time limit.
    func testAnUnboundedTimeLimit() async throws {
        let engine = try await loadedEngine(SpeechModelCatalog.englishFast)
        let clip = try TestFiles.clip("english")
        for limit in [Double.infinity, .greatestFiniteMagnitude] {
            let options = TranscriptionOptions(maxSeconds: limit)
            let stream = try await engine.makeStream(options: options)
            stream.accept(clip.samples, sampleRate: clip.sampleRate)
            XCTAssertFalse(stream.reachedTimeLimit)
            XCTAssertEqual(stream.recordedSeconds, clip.seconds, accuracy: 0.001)
            let text = try await stream.finish()
            XCTAssertLessThanOrEqual(WordErrorRate.of(text, clip.text), 0.1, text)
            let whole = try await engine.transcribe(
                samples: clip.samples, sampleRate: clip.sampleRate, options: options)
            XCTAssertFalse(whole.isEmpty)
        }
    }

    // MARK: Helpers

    private func loadedEngine(_ model: SpeechModel) async throws -> DictationEngine {
        try TestFiles.require(model)
        let engine = DictationEngine(modelsDirectory: TestFiles.models)
        try await engine.load(model, allowGPU: true)
        return engine
    }

    /// `finishResult()`, with how long it took after the last audio (what the user waits for) as a METRIC.
    private func finishTimed(
        _ stream: DictationStream, _ model: SpeechModel, _ clip: Clip, label: String = "stream"
    ) async throws -> DictationResult {
        let run = try await Metrics.time { try await stream.finishResult() }
        Metrics.record(model.id, "\(label).\(clip.name).finishSeconds", run.seconds, "s")
        Metrics.note(model.id, "\(label).\(clip.name)", run.value.text)
        let again = try await stream.finish()
        XCTAssertEqual(again, run.value.text)
        return run.value
    }

    private func assertFinishedPhrasesOnlyGrow(_ snapshots: [Snapshot], file: StaticString = #filePath, line: UInt = #line) {
        var previous: [String] = []
        for snapshot in snapshots {
            XCTAssertEqual(
                Array(snapshot.finishedPhrases.prefix(previous.count)), previous,
                "finished phrases changed at \(snapshot.seconds) s", file: file, line: line)
            previous = snapshot.finishedPhrases
        }
    }
}

extension DictationEngine {
    /// Makes `model` the loaded model (tests).
    func install(_ model: LoadedModel) {
        current = model
    }
}
