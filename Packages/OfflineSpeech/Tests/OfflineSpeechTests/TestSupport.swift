import AVFoundation
import XCTest
@testable import OfflineSpeech

/// Where the tests find models, audio and the repository's scripts. The simulator reads the Mac's files, so these are
/// paths in this checkout unless the environment says otherwise. `xcodebuild test` passes variables to the tests with
/// the TEST_RUNNER_ prefix: `TEST_RUNNER_OFFLINE_SPEECH_REQUIRE_MODELS=1 xcodebuild test …`.
enum TestFiles {
    private static let environment = ProcessInfo.processInfo.environment

    /// A Whisper model loaded with `allowGPU` runs on Metal: on an iPhone, but not in the Simulator.
    static let metalRunsWhisper: Bool = {
        #if targetEnvironment(simulator)
        return false
        #else
        return true
        #endif
    }()

    /// The repository root: <root>/Packages/OfflineSpeech/Tests/OfflineSpeechTests/<this file>.
    static let repository: URL = {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 {
            url.deleteLastPathComponent()
        }

        return url
    }()

    /// OFFLINE_SPEECH_MODELS, else the cache scripts/fetch-models.sh fills (<root>/ModelCache).
    static let models = environment["OFFLINE_SPEECH_MODELS"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        ?? repository.appendingPathComponent("ModelCache", isDirectory: true)

    /// What scripts/make-test-audio.sh makes: Packages/OfflineSpeech/Tests/Audio.
    static let audio = repository.appendingPathComponent("Packages/OfflineSpeech/Tests/Audio", isDirectory: true)

    /// OFFLINE_SPEECH_REQUIRE_MODELS=1: a missing model or clip fails the test instead of skipping it.
    static let required = environment["OFFLINE_SPEECH_REQUIRE_MODELS"] == "1"

    /// Skips the test (fails it when `required`) unless `model` is in `models`. The live model, Apple's dictation model,
    /// doesn't run in the Simulator: its tests are skipped there even when `required`, and run on an iPhone.
    static func require(_ model: SpeechModel, file: StaticString = #filePath, line: UInt = #line) throws {
        #if targetEnvironment(simulator)
        if model == SpeechModelCatalog.englishLive {
            throw XCTSkip("Apple's on-device dictation model (\(model.id)) doesn't run in the Simulator: run on an iPhone.")
        }
        #endif

        if !SpeechModelCatalog.isInstalled(model, in: models) {
            try missing("\(model.id) isn't in \(models.path): run scripts/fetch-models.sh", file: file, line: line)
        }
    }

    /// Skips the test (fails it when `required`) unless the voice activity model is in `models`.
    static func requireVAD(file: StaticString = #filePath, line: UInt = #line) throws -> URL {
        let url = models.appendingPathComponent(SpeechModelCatalog.voiceActivityFile)
        if !FileManager.default.fileExists(atPath: url.path) {
            try missing("\(url.path) is missing: run scripts/fetch-models.sh", file: file, line: line)
        }

        return url
    }

    /// A clip from scripts/make-test-audio.sh, with what's said in it.
    static func clip(_ name: String, file: StaticString = #filePath, line: UInt = #line) throws -> Clip {
        let wav = audio.appendingPathComponent(name + ".wav")
        let text = audio.appendingPathComponent(name + ".txt")
        guard FileManager.default.fileExists(atPath: wav.path), FileManager.default.fileExists(atPath: text.path) else {
            try missing("\(wav.path) is missing: run scripts/make-test-audio.sh", file: file, line: line)
            throw XCTSkip()
        }

        let audioFile = try AVAudioFile(forReading: wav, commonFormat: .pcmFormatFloat32, interleaved: false)
        let format = audioFile.processingFormat
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(audioFile.length)))
        try audioFile.read(into: buffer)
        XCTAssertEqual(format.channelCount, 1, "\(name).wav should be mono")
        let channel = try XCTUnwrap(buffer.floatChannelData?[0])
        return Clip(
            name: name,
            samples: Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength))),
            sampleRate: format.sampleRate,
            text: try String(contentsOf: text, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func missing(_ message: String, file: StaticString, line: UInt) throws {
        if required {
            XCTFail(message, file: file, line: line)
        }

        throw XCTSkip(message)
    }
}

/// Recorded speech and what's said in it.
struct Clip {
    let name: String
    let samples: [Float]
    let sampleRate: Double
    let text: String

    var seconds: Double { Double(samples.count) / sampleRate }

    /// The audio in pieces of `seconds` (the last may be shorter), as a microphone delivers it.
    func pieces(of seconds: Double) -> [[Float]] {
        let size = max(1, Int(seconds * sampleRate))
        return stride(from: 0, to: samples.count, by: size).map { Array(samples[$0..<min(samples.count, $0 + size)]) }
    }
}

/// What a stream showed after a piece of audio.
struct Snapshot {
    let seconds: Double
    let partialText: String
    let finishedPhrases: [String]
}

extension DictationStream {
    /// Gives the stream `clip` in pieces of `pieceSeconds`, letting it catch up after each (as on a device fast enough
    /// to keep up with speech), and returns what it showed after each piece.
    func speak(_ clip: Clip, pieceSeconds: Double = 0.1) async -> [Snapshot] {
        var snapshots: [Snapshot] = []
        var seconds = 0.0
        for piece in clip.pieces(of: pieceSeconds) {
            accept(piece, sampleRate: clip.sampleRate)
            await settle()
            seconds += Double(piece.count) / clip.sampleRate
            snapshots.append(Snapshot(seconds: seconds, partialText: partialText, finishedPhrases: finishedPhrases))
        }

        return snapshots
    }
}

/// Word error rate: the word-level edit distance from the reference, over the reference's length. Case, punctuation
/// and small numbers written as digits don't count.
enum WordErrorRate {
    static func of(_ hypothesis: String, _ reference: String) -> Double {
        let hypothesisWords = words(hypothesis)
        let referenceWords = words(reference)
        guard !referenceWords.isEmpty else { return hypothesisWords.isEmpty ? 0 : 1 }
        var previous = Array(0...hypothesisWords.count)
        for (i, word) in referenceWords.enumerated() {
            var current = [i + 1] + Array(repeating: 0, count: hypothesisWords.count)
            for (j, heard) in hypothesisWords.enumerated() {
                current[j + 1] = min(previous[j] + (word == heard ? 0 : 1), previous[j + 1] + 1, current[j] + 1)
            }

            previous = current
        }

        return Double(previous[hypothesisWords.count]) / Double(referenceWords.count)
    }

    static func words(_ text: String) -> [String] {
        text.lowercased()
            .split { !($0.isLetter || $0.isNumber || $0 == "'") }
            .map { numbers[String($0)] ?? String($0) }
    }

    private static let numbers: [String: String] = [
        "0": "zero", "1": "one", "2": "two", "3": "three", "4": "four", "5": "five", "6": "six", "7": "seven",
        "8": "eight", "9": "nine", "10": "ten", "11": "eleven", "12": "twelve",
    ]
}

/// Measurements the tests print, one line each (`METRIC <model> <name>=<value>`), for the report.
enum Metrics {
    static func record(_ model: String, _ name: String, _ value: Double, _ unit: String = "") {
        print("METRIC \(model) \(name)=\(String(format: "%.3f", value))\(unit)")
    }

    static func note(_ model: String, _ name: String, _ text: String) {
        print("METRIC \(model) \(name)=\"\(text.replacingOccurrences(of: "\n", with: "\\n"))\"")
    }

    /// How long `work` took, in seconds.
    static func time<T>(_ work: () async throws -> T) async rethrows -> (value: T, seconds: Double) {
        let start = ContinuousClock.now
        let value = try await work()
        let elapsed = ContinuousClock.now - start
        return (value, Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18)
    }
}

/// Text checks for the Hindi + English models.
enum Hinglish {
    /// Devanagari (U+0900–U+097F, U+A8E0–U+A8FF): Hindi + English text must not have any.
    static func hasDevanagari(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x0900...0x097F).contains($0.value) || (0xA8E0...0xA8FF).contains($0.value) }
    }

    /// The share of `keywords` (each a set of spellings) that `text` has as words.
    static func keywordShare(_ text: String, _ keywords: [Set<String>]) -> Double {
        let words = Set(WordErrorRate.words(text))
        let found = keywords.filter { !$0.isDisjoint(with: words) }.count
        return Double(found) / Double(max(keywords.count, 1))
    }
}

extension XCTestCase {
    /// Asserts `work` throws `expected`.
    func assertThrows<T>(
        _ expected: DictationError, file: StaticString = #filePath, line: UInt = #line, _ work: () async throws -> T
    ) async {
        do {
            _ = try await work()
            XCTFail("expected \(expected), but nothing was thrown", file: file, line: line)
        } catch let error as DictationError {
            XCTAssertTrue(error.matches(expected), "expected \(expected), got \(error)", file: file, line: line)
        } catch {
            XCTFail("expected \(expected), got \(error)", file: file, line: line)
        }
    }
}

extension DictationError {
    /// The same case (the message of `modelMissing` and `engineFailure` isn't compared).
    func matches(_ other: DictationError) -> Bool {
        switch (self, other) {
        case (.modelMissing, .modelMissing), (.engineFailure, .engineFailure), (.cancelled, .cancelled),
             (.tooLong, .tooLong):
            return true
        default:
            return false
        }
    }
}
