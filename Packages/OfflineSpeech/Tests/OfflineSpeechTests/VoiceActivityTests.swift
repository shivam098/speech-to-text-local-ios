import XCTest
@testable import OfflineSpeech

/// Silero voice activity detection (via whisper.cpp), and how long audio is cut at its pauses for the models.
final class VoiceActivityTests: XCTestCase {
    private var detector: SpeechDetector!

    override func setUpWithError() throws {
        detector = try SpeechDetector(modelPath: try TestFiles.requireVAD().path)
    }

    override func tearDown() {
        detector?.close()
        detector = nil
    }

    func testSilenceAndNoiseHaveNoSpeech() throws {
        XCTAssertEqual(try detector.detect([]).count, 0)
        XCTAssertEqual(try detector.detect([Float](repeating: 0, count: 48_000)).count, 0)

        var generator = SystemRandomNumberGenerator()
        let hiss = (0..<48_000).map { _ in Float.random(in: -0.01...0.01, using: &generator) }
        XCTAssertEqual(try detector.detect(hiss).count, 0, "quiet noise isn't speech")
    }

    func testSpeechIsFoundWhereItIs() throws {
        let clip = try TestFiles.clip("english")
        let regions = try detector.detect(clip.samples)
        XCTAssertFalse(regions.isEmpty)
        XCTAssertLessThan(regions[0].start, 0.6)
        XCTAssertGreaterThan(try XCTUnwrap(regions.last).end, clip.seconds - 0.8)

        // Speech in the middle of silence is found there.
        let silence = [Float](repeating: 0, count: 32_000)
        let padded = try detector.detect(silence + clip.samples + silence)
        XCTAssertGreaterThan(try XCTUnwrap(padded.first).start, 1.8)
        XCTAssertLessThan(try XCTUnwrap(padded.last).end, 2 + clip.seconds + 0.3)
    }

    /// 38 s of speech with 0.9 s pauses between sentences: more than one piece for every model, cut at pauses.
    func testLongAudioIsCutAtPausesIntoPiecesTheModelsTake() throws {
        let clip = try TestFiles.clip("english-long")
        let regions = try detector.detect(clip.samples)
        XCTAssertGreaterThanOrEqual(regions.count, 8, "the eight sentences")
        let speech = regions.reduce(0) { $0 + $1.end - $1.start }

        for spec in [ModelSpec.hinglishFast, ModelSpec.englishFast] {
            let maxMs = spec.maxPieceSamples * 1000 / Decoding.sampleRate
            let pieces = SpeechSegments.chunk(clip.samples, regions, sampleRate: 16_000, maxMs: maxMs, padMs: 200)
            let seconds = pieces.map { Double($0.count) / 16_000 }
            XCTAssertGreaterThanOrEqual(pieces.count, Int((clip.seconds * 1000 / Double(maxMs)).rounded(.up)))
            XCTAssertTrue(seconds.allSatisfy { $0 <= Double(maxMs) / 1000 }, "\(seconds)")
            XCTAssertGreaterThanOrEqual(seconds.reduce(0, +), speech, "every bit of speech is in a piece")
            XCTAssertLessThan(seconds.reduce(0, +), clip.seconds + 0.5)

            // Each cut is in a pause (say's pauses are silent): the pieces start and end quietly where they meet.
            for (i, piece) in pieces.enumerated() {
                let edge = 480
                if i > 0 {
                    XCTAssertLessThan(rms(piece.prefix(edge)), 0.005, "piece \(i) starts in speech")
                }

                if i < pieces.count - 1 {
                    XCTAssertLessThan(rms(piece.suffix(edge)), 0.005, "piece \(i) ends in speech")
                }
            }
        }
    }

    private func rms(_ samples: ArraySlice<Float>) -> Float {
        (samples.reduce(0) { $0 + $1 * $1 } / Float(max(samples.count, 1))).squareRoot()
    }
}
