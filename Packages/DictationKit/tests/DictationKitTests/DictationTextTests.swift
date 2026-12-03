import XCTest
import ThumbFreeCore
@testable import DictationKit

final class DictationTextTests: XCTestCase {
    private let words = ["GitHub Copilot", "Kubernetes", "vibe coding"]

    private func prepare(_ raw: String?, samples: Int, streaming: Bool = false, prompted: Bool = true) -> String {
        DictationText.prepare(
            raw, samples: samples, vocabulary: words, streaming: streaming, vocabularyPrompted: prompted)
    }

    func testPhrasesAreCleanedAndListedWordsSpelledAsListed() {
        XCTAssertEqual(prepare("  Review the Kubirnets config.  ", samples: 48_000), "Review the Kubernetes config.")
        XCTAssertEqual(prepare("Review the Kubirnets config.", samples: 0, streaming: true), "Review the Kubernetes config.")
        XCTAssertEqual(prepare(nil, samples: 0), "")
    }

    func testWhisperQuirksAreDroppedAsOnTheMac() {
        // "Thank you for watching" on a second of noise: not from a streaming model, which doesn't make it up.
        XCTAssertEqual(prepare("Thank you for watching!", samples: 16_000), "")
        XCTAssertEqual(prepare("Thank you for watching!", samples: 16_000, streaming: true), "Thank you for watching!")
        XCTAssertEqual(prepare("Thank you for watching!", samples: 80_000), "Thank you for watching!", "long audio: said")
        // The word list read back, by a model it was given to as a prompt.
        XCTAssertEqual(prepare("GitHub Copilot, Kubernetes, vibe coding", samples: 64_000), "")
        XCTAssertEqual(
            prepare("GitHub Copilot, Kubernetes, vibe coding", samples: 64_000, prompted: false),
            "GitHub Copilot, Kubernetes, vibe coding")
    }

    func testTheLastPhraseWithWordsEndsTheSentence() {
        let formatter = DictationFormatter()
        XCTAssertEqual(
            DictationText.endingSentence(["send the logs,", "and the build"], formatter: formatter),
            ["send the logs,", "and the build."])
        XCTAssertEqual(
            DictationText.endingSentence(["meet at 4 pm", "um"], formatter: formatter), ["meet at 4 pm.", "um"],
            "a last phrase that formats to nothing (a filler) is skipped")
        XCTAssertEqual(DictationText.endingSentence([], formatter: formatter), [])
    }

    func testPlainTextUsesTheSettings() {
        var settings = FlowSettings()
        XCTAssertEqual(
            DictationText.plainText(
                DictationText.endingSentence(["um so git hub is down comma", "I think"], formatter: DictationFormatter(
                    settings.dictationOptions)),
                settings: settings),
            "So GitHub is down, I think.")
        settings.removeFillerWords = false
        settings.replacements = []
        XCTAssertEqual(
            DictationText.plainText(["um so git hub is down."], settings: settings), "Um so git hub is down.")
    }

    func testLiveTypingTypesFinishedPhrasesAndJoinsTheTextBefore() {
        let settings = FlowSettings()
        let typing = DictationText.liveTyping(
            textBefore: "Hello.", field: FieldInfo(multiLine: true), settings: settings)
        let step = typing.update(["the build is green"], "and the")
        XCTAssertEqual(step.type, "")
        XCTAssertEqual(typing.update(["the build is green", "and the tests pass"], "").type, " The build is green")
        XCTAssertEqual(typing.finish(["the build is green", "and the tests pass."]), " and the tests pass.")
        XCTAssertEqual(typing.typed, " The build is green and the tests pass.", "typed holds all of it, for undo")
    }

    func testUndoTakesBackOnlyTextThatIsStillThere() {
        XCTAssertEqual(TextUndo.deleteCount(inserted: " Hello there.", before: "Note: Hello there."), 13)
        XCTAssertEqual(
            TextUndo.deleteCount(inserted: "Café 👍🏽", before: "Café 👍🏽"), 6, "one delete per character, as iOS deletes")
        XCTAssertEqual(
            TextUndo.deleteCount(inserted: "First line.\nSecond line.", before: "Second line."), 24,
            "only the current line is reported: it ends the inserted text")
        XCTAssertNil(TextUndo.deleteCount(inserted: "Hello there.", before: "Hello there. And more"))
        XCTAssertNil(TextUndo.deleteCount(inserted: "Hello", before: nil))
        XCTAssertNil(TextUndo.deleteCount(inserted: "", before: "x"))
    }

    func testDeleteRepeatsFasterTheLongerItIsHeld() {
        XCTAssertGreaterThan(KeyRepeat.initialDelay, KeyRepeat.interval(afterRepeats: 1))
        XCTAssertGreaterThan(KeyRepeat.interval(afterRepeats: 1), KeyRepeat.interval(afterRepeats: 15))
        XCTAssertGreaterThan(KeyRepeat.interval(afterRepeats: 15), KeyRepeat.interval(afterRepeats: 40))
    }
}

final class EnergyVADTests: XCTestCase {
    private let rate = 16_000

    /// `seconds` of a 220 Hz tone at `amplitude` (speech-loud at 0.1), or of quiet noise at 0 amplitude.
    private func tone(_ seconds: Double, amplitude: Float = 0.1) -> [Float] {
        var generator = SystemRandomNumberGenerator()
        return (0..<Int(seconds * Double(rate))).map { i in
            let noise = Float.random(in: -0.0005...0.0005, using: &generator)
            return amplitude * sin(2 * .pi * 220 * Float(i) / Float(rate)) + noise
        }
    }

    private func silence(_ seconds: Double) -> [Float] { tone(seconds, amplitude: 0) }

    func testFindsSpeechBetweenPauses() throws {
        let audio = silence(0.5) + tone(1) + silence(0.8) + tone(0.6) + silence(0.3)
        let regions = EnergyVAD().detect(audio)
        XCTAssertEqual(regions.count, 2)
        let first = try XCTUnwrap(regions.first)
        XCTAssertEqual(first.start, 0.5, accuracy: 0.04)
        XCTAssertEqual(first.end, 1.5, accuracy: 0.04)
        XCTAssertEqual(regions[1].start, 2.3, accuracy: 0.04)
        XCTAssertEqual(EnergyVAD().trailingSilence(audio), 0.3, accuracy: 0.04)
    }

    func testShortDipsJoinAndShortClicksAreIgnored() {
        let dip = tone(0.5) + silence(0.12) + tone(0.5)
        XCTAssertEqual(EnergyVAD().detect(silence(0.3) + dip + silence(0.3)).count, 1)
        let click = silence(0.5) + tone(0.06, amplitude: 0.5) + silence(0.5)
        XCTAssertEqual(EnergyVAD().detect(click), [])
    }

    func testSilenceAndNoiseHaveNoSpeech() {
        XCTAssertFalse(EnergyVAD().hasSpeech(silence(2)))
        XCTAssertFalse(EnergyVAD().hasSpeech([]))
        XCTAssertEqual(EnergyVAD().trailingSilence(silence(2)), 2, accuracy: 0.001)
        XCTAssertTrue(EnergyVAD().hasSpeech(tone(1)), "speech from the first sample, with no quiet before it")
    }
}
