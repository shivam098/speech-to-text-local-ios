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

    /// `text` typed where the text box reported `before` and `after`; it then reports `nowBefore` (`before` + `text`
    /// unless given) and `nowAfter` (`after` unless given).
    private func typed(
        _ text: String, before: String?, after: String? = nil, nowBefore: String? = nil, nowAfter: String? = nil,
        in host: String = "doc"
    ) -> TypedText {
        var typed = TypedText(hostID: host, before: before, after: after)
        typed.append(text, before: nowBefore ?? (before ?? "") + text, after: nowAfter ?? after)
        return typed
    }

    func testUndoTakesBackTypedTextWhereItWasTyped() {
        let hello = typed(" Hello there.", before: "Note:")
        XCTAssertEqual(hello.deleteCount(hostID: "doc", before: "Note: Hello there.", after: nil), 13)
        XCTAssertEqual(hello.deleteCount(hostID: "doc", before: "Note: Hello there.", after: ""), 13)
        XCTAssertEqual(
            typed("Café 👍🏽", before: "").deleteCount(hostID: "doc", before: "Café 👍🏽", after: nil), 6,
            "one delete per character, as iOS deletes")

        // Typed in two steps (live typing), in the middle of the text.
        var live = TypedText(hostID: "doc", before: "Dear Sam, ", after: " Best, Ana")
        live.append("Thanks for", before: "Dear Sam, Thanks for", after: " Best, Ana")
        live.check(hostID: "doc", before: "Dear Sam, Thanks for", after: " Best, Ana")
        live.append(" the update.", before: "Dear Sam, Thanks for the update.", after: " Best, Ana")
        XCTAssertEqual(
            live.deleteCount(hostID: "doc", before: "Dear Sam, Thanks for the update.", after: " Best, Ana"), 22)

        // Text boxes that report only part of the text (the last characters, the current line) are compared with what
        // they reported right after the insert.
        let long = String(repeating: "word ", count: 40)
        XCTAssertEqual(
            typed("Done.", before: long, nowBefore: "word word Done.")
                .deleteCount(hostID: "doc", before: "word word Done.", after: nil), 5)
        XCTAssertEqual(
            typed(" More.", before: "Line two.", after: "\nLine three.", nowAfter: "\nLine")
                .deleteCount(hostID: "doc", before: "Line two. More.", after: "\nLine"), 6)
    }

    func testUndoDeletesNothingItCantVerify() {
        let hello = typed(" Hello there.", before: "Note:")
        XCTAssertNil(hello.deleteCount(hostID: "other", before: "Note: Hello there.", after: nil), "another text box")
        XCTAssertNil(hello.deleteCount(hostID: nil, before: "Note: Hello there.", after: nil))
        XCTAssertNil(hello.deleteCount(hostID: "doc", before: "Note: Hello there. And more", after: nil))
        XCTAssertNil(hello.deleteCount(hostID: "doc", before: nil, after: nil))
        XCTAssertNil(
            hello.deleteCount(hostID: "doc", before: "Note: Hello there.", after: " P.S."), "text typed after it")
        XCTAssertNil(
            hello.deleteCount(hostID: "doc", before: "Intro: Hello there.", after: nil),
            "the cursor is after the same words somewhere else")
        XCTAssertNil(
            hello.deleteCount(hostID: "doc", before: "Hello there.", after: nil), "only an exact read counts")

        // Only the end of what was typed is seen (the text box reports the current line): it can't be verified.
        XCTAssertNil(
            typed("First line.\nSecond line.", before: nil, nowBefore: "Second line.")
                .deleteCount(hostID: "doc", before: "Second line.", after: nil))
        XCTAssertNil(TypedText(hostID: "doc", before: "x", after: nil).deleteCount(hostID: "doc", before: "x", after: nil))

        var moved = hello
        moved.invalidate()
        XCTAssertNil(moved.deleteCount(hostID: "doc", before: "Note: Hello there.", after: nil), "the cursor moved")
    }

    /// A text box that refused an insert (one at its length limit) may already end with the same words: nothing is
    /// taken back unless the read right after the insert shows it happened.
    func testUndoTakesNothingBackThatWasntTyped() {
        // "Keep Word." at the text box's limit: " Word." from History is refused, and the text reads as before.
        var refused = TypedText(hostID: "doc", before: "Keep Word.", after: "")
        refused.append(" Word.", before: "Keep Word.", after: "")
        XCTAssertTrue(refused.isInvalidated)
        XCTAssertNil(refused.deleteCount(hostID: "doc", before: "Keep Word.", after: ""), "would leave \"Keep\"")

        // The first read was missing, and the text box refused the words it already ends with.
        XCTAssertTrue(typed("Word.", before: nil, nowBefore: "Word.").isInvalidated)
        XCTAssertNil(
            typed(" Word.", before: nil, nowBefore: "Keep Word.").deleteCount(hostID: "doc", before: "Keep Word.", after: nil))
        // The text before the cursor changed otherwise meanwhile, or the text after it did (it went somewhere else).
        XCTAssertNil(
            typed(" Word.", before: "Keep", nowBefore: "Kept Word.").deleteCount(hostID: "doc", before: "Kept Word.", after: nil))
        XCTAssertNil(
            typed(" Word.", before: "Keep", after: " end", nowAfter: " other")
                .deleteCount(hostID: "doc", before: "Keep Word.", after: " other"))
        // A text box that reports nothing around the cursor shows nothing.
        var blind = TypedText(hostID: "doc", before: nil, after: nil)
        blind.append("Word.", before: nil, after: nil)
        XCTAssertNil(blind.deleteCount(hostID: "doc", before: nil, after: nil))
        // Repeated text, of which the text box reports only the last characters, reads the same either way.
        XCTAssertNil(
            typed(" go", before: "go go go", nowBefore: "go go go").deleteCount(hostID: "doc", before: "go go go", after: nil))
        // A shorter context window could show the attempted words even after a refused or partial insertion.
        XCTAssertTrue(typed(" Word.", before: "Keep Word.", nowBefore: " Word.").isInvalidated)
        XCTAssertTrue(typed("go go ", before: "Keep go ", nowBefore: "go go ").isInvalidated)
        // Part of live typing refused: none of it is taken back.
        var live = TypedText(hostID: "doc", before: "Note:", after: nil)
        live.append(" Hello", before: "Note: Hello", after: nil)
        live.check(hostID: "doc", before: "Note: Hello", after: nil)
        live.append(" there.", before: "Note: Hello", after: nil)
        XCTAssertTrue(live.isInvalidated)
    }

    /// In repeated text the same words are before the cursor in more than one place. Once the cursor moved, nothing is
    /// taken back, even back where it reads the same; nor is live typing that went on somewhere else.
    func testRepeatedTextIsNeverTakenBackFromAnotherPlace() {
        var go = typed(" go", before: "go go")
        XCTAssertEqual(go.deleteCount(hostID: "doc", before: "go go go", after: nil), 3)
        XCTAssertNil(go.deleteCount(hostID: "doc", before: "go go", after: " go"), "the cursor before the last go")
        go.invalidate()
        XCTAssertNil(go.deleteCount(hostID: "doc", before: "go go go", after: nil), "moved away and back")

        var live = TypedText(hostID: "doc", before: "go go go go", after: nil)
        live.append(" go", before: "go go go go go", after: nil)
        live.check(hostID: "doc", before: "go go go", after: " go go")
        live.append(" go", before: "go go go go", after: " go go")
        XCTAssertTrue(live.isInvalidated)
        XCTAssertNil(live.deleteCount(hostID: "doc", before: "go go go go", after: " go go"), "typed in two places")

        var elsewhere = TypedText(hostID: "doc", before: "go", after: nil)
        elsewhere.append(" go", before: "go go", after: nil)
        elsewhere.check(hostID: "other", before: "go go", after: nil)
        XCTAssertTrue(elsewhere.isInvalidated, "another text box that reads the same")
    }

    func testDeliveryNeedsEveryInsertButNotAnUnmovedCaret() {
        let refused = typed(" Word.", before: "Keep Word.", nowBefore: "Keep Word.")
        XCTAssertFalse(refused.insertionConfirmed)
        XCTAssertFalse(typed("Word.", before: nil, nowBefore: "Word.").insertionConfirmed)
        var live = typed("Hello", before: "")
        live.invalidate()
        live.check(hostID: "doc", before: "Somewhere else:", after: "")
        live.append(" World.", before: "Somewhere else: World.", after: "")
        XCTAssertTrue(live.insertionConfirmed, "both edits reached the field, though undo is no longer safe")
        XCTAssertNil(live.deleteCount(hostID: "doc", before: "Somewhere else: World.", after: ""))
        live.check(hostID: "doc", before: "Somewhere else: World.", after: "")
        live.append(" More.", before: "Somewhere else: World.", after: "")
        XCTAssertFalse(live.insertionConfirmed, "one accepted chunk isn't the whole transcript")
    }

    func testCaretMovementInvalidatesOnlyAnUnverifiedInsert() {
        var first = TypedText(hostID: "doc", before: "Keep.", after: " Word.")
        first.invalidate()
        first.append(" Word.", before: "Keep. Word.", after: "")
        XCTAssertFalse(first.insertionConfirmed, "the old suffix is not evidence that the refused write landed")
        XCTAssertFalse(
            typed(" Word.", before: "Keep.", after: " Word.", nowBefore: "Keep. Word.", nowAfter: "").insertionConfirmed,
            "an ambiguous old suffix proves nothing even if the notification hasn't arrived")
        let accepted = typed(" Word.", before: "Keep.", after: " Word.")
        XCTAssertTrue(accepted.insertionConfirmed, "the original suffix is still after the caret")
        XCTAssertEqual(accepted.deleteCount(hostID: "doc", before: "Keep. Word.", after: " Word."), 6)

        var live = typed("Keep.", before: "", after: " Word.")
        live.invalidate()
        XCTAssertTrue(live.insertionConfirmed, "moving after verification must not revoke delivery")
        live.check(hostID: "doc", before: "Keep.", after: "")
        live.invalidate()
        live.append(" Word.", before: "Keep. Word.", after: "")
        XCTAssertFalse(live.insertionConfirmed, "a confirmed earlier chunk cannot confirm the outstanding one")
        XCTAssertNil(live.deleteCount(hostID: "doc", before: "Keep. Word.", after: ""))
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
