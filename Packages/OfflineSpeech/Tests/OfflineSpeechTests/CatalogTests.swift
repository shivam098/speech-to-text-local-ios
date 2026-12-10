import XCTest
@testable import OfflineSpeech

final class CatalogTests: XCTestCase {
    func testEveryLanguageAndTierHasAModel() {
        for language in DictationLanguage.allCases {
            for tier in ModelTier.allCases {
                let model = SpeechModelCatalog.model(language: language, tier: tier)
                XCTAssertEqual(model.language, language)
                XCTAssertTrue(SpeechModelCatalog.all.contains(model))
            }
        }

        // Hindi + English has no live model: the fast one, as on the Mac.
        XCTAssertEqual(
            SpeechModelCatalog.model(language: .hindiEnglish, tier: .live), SpeechModelCatalog.hindiEnglishFast)
        XCTAssertEqual(SpeechModelCatalog.model(language: .hindiEnglish, tier: .live).id, "hinglish-swift")

        // Every model is the one its own language and tier give.
        for model in SpeechModelCatalog.all {
            XCTAssertEqual(SpeechModelCatalog.model(language: model.language, tier: model.tier), model)
            XCTAssertEqual(SpeechModelCatalog.model(id: model.id), model)
        }

        XCTAssertEqual(SpeechModelCatalog.all.filter(\.streamsWordByWord), [SpeechModelCatalog.englishLive])
        XCTAssertEqual(SpeechModelCatalog.all.filter(\.usesVocabularyPrompt), [SpeechModelCatalog.hindiEnglishAccurate])
    }

    /// scripts/models.tsv (what fetch-models.sh and bundle-models.sh fetch and copy) lists the catalog's files.
    func testTheScriptsTableMatchesTheCatalog() throws {
        let table = TestFiles.repository.appendingPathComponent("scripts/models.tsv")
        let lines = try String(contentsOf: table, encoding: .utf8)
            .split(separator: "\n")
            .filter { !$0.hasPrefix("#") }
            .map { $0.split(separator: "\t", omittingEmptySubsequences: false).map(String.init) }
        XCTAssertEqual(lines.first, ["id", "set", "path", "sha256", "bytes", "url"])

        struct Row: Hashable {
            let id, set, path, sha256: String
            let bytes: Int64
            let url: String
        }

        let rows = Set(lines.dropFirst().map { cells in
            Row(id: cells[0], set: cells[1], path: cells[2], sha256: cells[3], bytes: Int64(cells[4]) ?? -1, url: cells[5])
        })

        var expected = Set(ModelSpec.all.flatMap { spec in
            spec.files.map { file in
                Row(
                    id: spec.id, set: spec.tier == .accurate ? "all" : "small", path: file.path, sha256: file.sha256,
                    bytes: file.bytes, url: file.url)
            }
        })
        let vad = ModelSpec.vad
        expected.insert(Row(id: "silero-vad", set: "small", path: vad.path, sha256: vad.sha256, bytes: vad.bytes, url: vad.url))
        XCTAssertEqual(lines.count - 1, expected.count, "a file is listed twice")
        XCTAssertEqual(rows.subtracting(expected), [], "in models.tsv, not in SpeechModel.swift")
        XCTAssertEqual(expected.subtracting(rows), [], "in SpeechModel.swift, not in models.tsv")

        for model in SpeechModelCatalog.all {
            XCTAssertEqual(model.approxBytes, model.spec?.files.reduce(0) { $0 + $1.bytes })
        }
    }

    /// A model is installed when its files and (for all but the live model) the voice activity model are there with
    /// their sizes. The live model is part of iOS 26 and later: it has no files.
    func testIsInstalledChecksEveryFileAndItsSize() throws {
        let directory = try temporaryDirectory()
        let swift = SpeechModelCatalog.hindiEnglishFast
        let live = SpeechModelCatalog.englishLive
        XCTAssertFalse(SpeechModelCatalog.isInstalled(swift, in: directory))

        try placeholders(for: swift.files, in: directory)
        XCTAssertFalse(SpeechModelCatalog.isInstalled(swift, in: directory), "the voice activity model is missing")
        try placeholders(for: [SpeechModelCatalog.voiceActivityFile], in: directory)
        XCTAssertTrue(SpeechModelCatalog.isInstalled(swift, in: directory))

        // The live model needs no files and no voice activity model.
        XCTAssertFalse(live.needsVAD)
        XCTAssertEqual(live.files, [])
        XCTAssertEqual(live.approxBytes, 0)
        XCTAssertEqual(SpeechModelCatalog.isInstalled(live, in: directory), ModelSpec.appleDictationAvailable)
        XCTAssertEqual(
            SpeechModelCatalog.installed(in: directory), ModelSpec.appleDictationAvailable ? [live, swift] : [swift])

        // A file of the wrong size (an interrupted copy) isn't installed.
        let vad = directory.appendingPathComponent(SpeechModelCatalog.voiceActivityFile)
        let handle = try FileHandle(forWritingTo: vad)
        try handle.truncate(atOffset: 1000)
        try handle.close()
        XCTAssertFalse(SpeechModelCatalog.isInstalled(swift, in: directory))
        XCTAssertEqual(SpeechModelCatalog.isInstalled(live, in: directory), ModelSpec.appleDictationAvailable)

        // A model that isn't in the catalog never is.
        let unknown = SpeechModel(
            id: "unknown", label: "Unknown", language: .english, tier: .fast, approxBytes: 0, streamsWordByWord: false)
        XCTAssertFalse(SpeechModelCatalog.isInstalled(unknown, in: directory))
    }

    func testMissingFilesAndUnloadedModelsAreReported() async throws {
        let directory = try temporaryDirectory()
        let engine = DictationEngine(modelsDirectory: directory)
        XCTAssertEqual(engine.modelsDirectory, directory)
        // Only the live model, which is part of iOS.
        XCTAssertEqual(
            engine.installedModels, ModelSpec.appleDictationAvailable ? [SpeechModelCatalog.englishLive] : [])

        do {
            try await engine.load(SpeechModelCatalog.englishFast, allowGPU: true)
            XCTFail("loaded a model that isn't there")
        } catch let DictationError.modelMissing(path) {
            XCTAssertTrue(path.hasSuffix("parakeet-tdt-110m/encoder.int8.onnx"), path)
        }

        let unknown = SpeechModel(
            id: "unknown", label: "Unknown", language: .english, tier: .fast, approxBytes: 0, streamsWordByWord: false)
        await assertThrows(.modelMissing("unknown")) { try await engine.load(unknown, allowGPU: true) }

        let loaded = await engine.loadedModel
        XCTAssertNil(loaded)
        let silence = [Float](repeating: 0, count: 16_000)
        await assertThrows(.engineFailure("")) {
            try await engine.transcribe(samples: silence, sampleRate: 16_000, options: TranscriptionOptions())
        }
        await assertThrows(.engineFailure("")) { try await engine.makeStream(options: TranscriptionOptions()) }
    }

    func testNoticesAndVersionsAreThere() throws {
        XCTAssertEqual(Set(OfflineSpeechNotices.files.map(\.lastPathComponent)), [
            "whisper-NOTICE.txt", "SherpaOnnxC-NOTICE.txt", "models-NOTICE.txt",
        ])
        XCTAssertTrue(OfflineSpeechNotices.text.contains("MIT License"))
        XCTAssertTrue(OfflineSpeechNotices.text.contains("Apache License"))
        let modelFile = try XCTUnwrap(OfflineSpeechNotices.files.first { $0.lastPathComponent == "models-NOTICE.txt" })
        let modelNotice = try String(contentsOf: modelFile, encoding: .utf8)
        XCTAssertTrue(modelNotice.contains("\"English, live\" uses Apple's on-device dictation model, which is part of iOS"))
        XCTAssertFalse(modelNotice.contains("Kroko"), "English, live bundles no third-party model")

        let versions = DictationEngine.engineVersions
        // The v1.9.5 tag's commit; whisper.cpp's CI builds call themselves "-dev" (see scripts/fetch-engines.sh).
        XCTAssertEqual(versions["whisper.cpp"], "1.9.5-dev")
        XCTAssertEqual(versions["sherpa-onnx"], "2.0.1")
        XCTAssertEqual(versions["onnxruntime"], "1.28.2")
    }

    /// ggml is set up once per process, without leaving GGML_METAL_DEVICES behind, and has Metal only where Whisper
    /// runs on it: in the Simulator, ggml has no Metal device, so Metal isn't touched at all.
    func testGgmlIsSetUpOnceAndWithMetalOnlyWhereItsUsed() async {
        await DictationEngine.warmUp()
        await DictationEngine.warmUp(allowGPU: false)
        XCTAssertTrue(DictationEngine.isWarmedUp)
        XCTAssertEqual(Ggml.runs, 1)
        XCTAssertNil(getenv("GGML_METAL_DEVICES"))
        XCTAssertEqual(DictationEngine.isGPUAvailable, !Ggml.gpuDevices.isEmpty)
        if !TestFiles.metalRunsWhisper {
            XCTAssertEqual(Ggml.gpuDevices, [])
            XCTAssertFalse(DictationEngine.isGPUAvailable)
        }
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    /// Empty (sparse) files of the catalog's sizes.
    private func placeholders(for paths: [String], in directory: URL) throws {
        let sizes = Dictionary(
            (ModelSpec.all.flatMap(\.files) + [ModelSpec.vad]).map { ($0.path, $0.bytes) }, uniquingKeysWith: { a, _ in a })
        for path in paths {
            let url = directory.appendingPathComponent(path)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            XCTAssertTrue(FileManager.default.createFile(atPath: url.path, contents: nil))
            let handle = try FileHandle(forWritingTo: url)
            try handle.truncate(atOffset: UInt64(try XCTUnwrap(sizes[path])))
            try handle.close()
        }
    }
}
