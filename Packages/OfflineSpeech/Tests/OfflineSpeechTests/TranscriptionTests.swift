import XCTest
@testable import OfflineSpeech

/// Every model on recorded speech (macOS `say`; scripts/make-test-audio.sh), with load time and real-time factor
/// (transcription time over audio length) printed as METRIC lines. Skipped when a model or clip is missing, unless
/// OFFLINE_SPEECH_REQUIRE_MODELS=1.
final class EnglishTranscriptionTests: XCTestCase {
    func testEnglishFast() async throws {
        try await checkEnglish(SpeechModelCatalog.englishFast, maxWER: 0.1)
    }

    func testEnglishLive() async throws {
        try await checkEnglish(SpeechModelCatalog.englishLive, maxWER: 0.15)
    }

    func testEnglishAccurate() async throws {
        try await checkEnglish(SpeechModelCatalog.englishAccurate, maxWER: 0.1)
    }

    /// Spoken punctuation, "new line" and smart formatting on what a model heard, and the raw phrases with it off.
    func testSpokenCommandsAreFormatted() async throws {
        let model = SpeechModelCatalog.englishFast
        try TestFiles.require(model)
        let clip = try TestFiles.clip("english-commands")
        let engine = DictationEngine(modelsDirectory: TestFiles.models)
        try await engine.load(model, allowGPU: true)

        var options = TranscriptionOptions()
        options.field = DictationFieldContext(textBefore: "", multiLine: true)
        let formatted = try await engine.transcribe(samples: clip.samples, sampleRate: clip.sampleRate, options: options)
        Metrics.note(model.id, "commands", formatted)
        // Parakeet punctuates the question itself ("…Tuesday question mark?"), and ThumbFree's formatter keeps a "?"
        // after a spoken one (it only absorbs "," and "."), so the Mac types "Tuesday??" here too.
        let expected = try Regex(#"^Can we move the meeting to Tuesday\?{1,2}\nThanks for the update"#)
        XCTAssertNotNil(formatted.prefixMatch(of: expected), formatted)
        XCTAssertFalse(formatted.lowercased().contains("question mark"), formatted)

        let raw = try await engine.transcribe(
            samples: clip.samples, sampleRate: clip.sampleRate, options: TranscriptionOptions(smartFormatting: false))
        Metrics.note(model.id, "commandsUnformatted", raw)
        XCTAssertTrue(raw.lowercased().contains("question mark"), raw)
        XCTAssertFalse(raw.contains("\n"), raw)
    }

    private func checkEnglish(_ model: SpeechModel, maxWER: Double) async throws {
        try TestFiles.require(model)
        let short = try TestFiles.clip("english")
        let long = try TestFiles.clip("english-long")
        let microphone = try TestFiles.clip("english-48k")
        let engine = DictationEngine(modelsDirectory: TestFiles.models)

        let load = try await Metrics.time { try await engine.load(model, allowGPU: true) }
        Metrics.record(model.id, "loadSeconds", load.seconds, "s")
        let loaded = await engine.loadedModel
        XCTAssertEqual(loaded, model)
        let again = try await Metrics.time { try await engine.load(model, allowGPU: true) }
        XCTAssertLessThan(again.seconds, 0.1, "loading the loaded model again does nothing")

        for clip in [short, long, microphone] {
            let run = try await Metrics.time {
                try await engine.transcribeResult(
                    samples: clip.samples, sampleRate: clip.sampleRate, options: TranscriptionOptions())
            }
            let wer = WordErrorRate.of(run.value.text, clip.text)
            Metrics.record(model.id, "\(clip.name).rtf", run.seconds / clip.seconds)
            Metrics.record(model.id, "\(clip.name).wer", wer)
            Metrics.note(model.id, clip.name, run.value.text)
            XCTAssertLessThanOrEqual(wer, maxWER, "\(clip.name): \(run.value.text)")
            XCTAssertTrue(run.value.text.first?.isUppercase == true, run.value.text)
            XCTAssertTrue(run.value.text.hasSuffix("."), run.value.text)
        }

        // Long audio is read in pieces cut at pauses (the streaming model finds its own pauses).
        let phrases = try await engine.transcribeResult(
            samples: long.samples, sampleRate: long.sampleRate, options: TranscriptionOptions()).phrases
        XCTAssertGreaterThanOrEqual(phrases.count, 2, "\(phrases)")

        // Silence has no text.
        let silence = try await engine.transcribe(
            samples: [Float](repeating: 0, count: 48_000), sampleRate: 16_000, options: TranscriptionOptions())
        XCTAssertEqual(silence, "")

        await engine.unload()
        let unloaded = await engine.loadedModel
        XCTAssertNil(unloaded)
    }
}

final class HinglishTranscriptionTests: XCTestCase {
    /// What Lekha says in hindi.wav, as the models should spell it in Roman letters (with the spellings they use).
    private let keywords: [Set<String>] = [
        ["namaste", "namaskar", "namastey"], ["kal"], ["subah", "subha", "suba"], ["das", "ten"], ["baje", "bajey"],
        ["office", "ofis"], ["pahunchunga", "pahuchunga", "pahunchoonga", "pohchunga", "pahunchuga"],
        ["uske", "uskey"], ["baad", "bad"], ["hum", "ham"], ["naye", "naya", "nae", "new"], ["project"],
        ["baare", "bare"], ["mein", "me", "mai", "main"], ["meeting"], ["karenge", "karege", "karenge."],
    ]

    func testHindiEnglishFast() async throws {
        try await checkHinglish(SpeechModelCatalog.hindiEnglishFast, minKeywords: 0.6)
    }

    func testHindiEnglishAccurate() async throws {
        try await checkHinglish(SpeechModelCatalog.hindiEnglishAccurate, minKeywords: 0.6)
    }

    /// Listed words come out the way they're listed when a model hears them nearly right: the fast model hears Lekha's
    /// "pull request" as "pul request". The accurate model also gets the list as its prompt, and the rest of the
    /// sentence must survive it. Lekha's "GitHub" comes out as "githa" or "guitar", too far from a 6-letter entry, which
    /// is only matched exactly (as on the Mac); it stays listed so the prompt is a realistic one.
    func testVocabularyIsWrittenAsListed() async throws {
        let clip = try TestFiles.clip("hindi-vocabulary")
        for model in [SpeechModelCatalog.hindiEnglishFast, SpeechModelCatalog.hindiEnglishAccurate] {
            try TestFiles.require(model)
            let engine = DictationEngine(modelsDirectory: TestFiles.models)
            try await engine.load(model, allowGPU: true)
            let plain = try await engine.transcribe(
                samples: clip.samples, sampleRate: clip.sampleRate, options: TranscriptionOptions())
            let listed = try await engine.transcribe(
                samples: clip.samples, sampleRate: clip.sampleRate,
                options: TranscriptionOptions(vocabulary: ["GitHub", "pull request"]))
            Metrics.note(model.id, "vocabulary.without", plain)
            Metrics.note(model.id, "vocabulary.with", listed)
            XCTAssertFalse(Hinglish.hasDevanagari(listed), listed)
            XCTAssertTrue(listed.contains("pull request"), listed)
            for word in ["aaj", "naya", "feature", "phir", "bhej"] {
                XCTAssertTrue(listed.lowercased().contains(word), "\(word): \(listed)")
            }
        }
    }

    private func checkHinglish(_ model: SpeechModel, minKeywords: Double) async throws {
        try TestFiles.require(model)
        let clip = try TestFiles.clip("hindi")
        let engine = DictationEngine(modelsDirectory: TestFiles.models)

        let load = try await Metrics.time { try await engine.load(model, allowGPU: true) }
        let usesGPU = await engine.loadedModelUsesGPU
        XCTAssertEqual(usesGPU, TestFiles.metalRunsWhisper)
        let backend = usesGPU ? "gpu" : "cpu"
        Metrics.record(model.id, "loadSeconds.\(backend)", load.seconds, "s")

        let first = try await Metrics.time {
            try await engine.transcribe(samples: clip.samples, sampleRate: clip.sampleRate, options: TranscriptionOptions())
        }
        Metrics.record(model.id, "hindi.rtf.\(backend)", first.seconds / clip.seconds)
        Metrics.note(model.id, "hindi.\(backend)", first.value)

        // Without the GPU (the app in the background), a model on the GPU is loaded again for the CPU.
        var cpuOptions = TranscriptionOptions()
        cpuOptions.allowGPU = false
        let cpu = try await Metrics.time {
            try await engine.transcribe(samples: clip.samples, sampleRate: clip.sampleRate, options: cpuOptions)
        }
        let onCPU = await engine.loadedModelUsesGPU
        XCTAssertFalse(onCPU)
        Metrics.note(model.id, "hindi.allowGPUfalse", cpu.value)
        if usesGPU {
            let reread = try await Metrics.time {
                try await engine.transcribe(samples: clip.samples, sampleRate: clip.sampleRate, options: cpuOptions)
            }
            Metrics.record(model.id, "reloadSeconds.cpu", cpu.seconds - reread.seconds, "s")
            Metrics.record(model.id, "hindi.rtf.cpu", reread.seconds / clip.seconds)
        }

        for text in [first.value, cpu.value] {
            XCTAssertFalse(text.isEmpty)
            XCTAssertFalse(Hinglish.hasDevanagari(text), "not in Roman letters: \(text)")
            let share = Hinglish.keywordShare(text, keywords)
            Metrics.record(model.id, "hindi.keywords", share)
            XCTAssertGreaterThanOrEqual(share, minKeywords, text)
        }
    }
}
