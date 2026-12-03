import XCTest
@testable import OfflineSpeech

/// The shared vectors every ThumbFree platform passes (thumbfree-mac tests/vectors, generated from the C# formatter),
/// ported from thumbfree-mac's SharedVectorsTests: smart formatting here must type what the Mac types.
final class FormatterVectorTests: XCTestCase {
    func testFormatterMatchesTheSharedVectors() throws {
        let formatter = DictationFormatter(DictationOptions(
            replacements: [("git hub", "GitHub"), ("kube", "Kubernetes")],
            snippets: [("my signature", "Thanks,\nShivam")]))
        let rows = try Vectors.rows("formatter")
        XCTAssertGreaterThan(rows.count, 100, "expected the vector file, found \(rows.count) rows")

        var failures: [String] = []
        for row in rows {
            let cells = DotNet.split(row, ["\t"])
            guard cells.count == 4 else {
                XCTFail("bad row: \(row)")
                continue
            }

            let actual = formatter.format(
                Vectors.unescape(cells[2]), continuesSentence: cells[0] == "1", searchField: cells[1] == "1")
            if !DotNet.ordinalEquals(actual, Vectors.unescape(cells[3])) {
                failures.append(Vectors.failure(cells[0] + cells[1], cells[2], cells[3], actual))
            }
        }

        XCTAssertTrue(
            failures.isEmpty,
            "\(failures.count) of \(rows.count) vectors differ:\n" + failures.prefix(25).joined(separator: "\n"))
    }

    /// The formatter (default options), then layout, as the Android keyboard runs them.
    func testLayoutMatchesTheSharedVectors() throws {
        let formatter = DictationFormatter()
        let rows = try Vectors.rows("layout")
        XCTAssertGreaterThan(rows.count, 20, "expected the layout vectors, found \(rows.count) rows")

        var failures: [String] = []
        for row in rows {
            let cells = DotNet.split(row, ["\t"])
            guard cells.count == 3 else {
                XCTFail("bad row: \(row)")
                continue
            }

            let flags = cells[0].unicodeScalars
            let context = LayoutContext(
                multiLine: flags.contains("m"), atStart: flags.contains("s"), email: flags.contains("e"))
            let actual = DictationLayout.apply(formatter.format(Vectors.unescape(cells[1])), context)
            if !DotNet.ordinalEquals(actual, Vectors.unescape(cells[2])) {
                failures.append(Vectors.failure(cells[0], cells[1], cells[2], actual))
            }
        }

        XCTAssertTrue(
            failures.isEmpty, "\(failures.count) of \(rows.count) layout vectors differ:\n" + failures.joined(separator: "\n"))
    }
}

/// How `TranscriptionOptions` shape the text: what the engine adds around the Mac's formatter.
final class TextPipelineTests: XCTestCase {
    private let fast = ModelSpec.englishFast
    private let live = ModelSpec.englishLive

    func testSmartFormattingOffOnlyJoinsCleanedPhrases() {
        let pipeline = TextPipeline(TranscriptionOptions(smartFormatting: false), fast)
        let phrases = ["  um so the meeting ", "is at three comma ok"].map { pipeline.prepare($0, samples: 32_000) }
        XCTAssertEqual(pipeline.finalText(phrases), "um so the meeting is at three comma ok")
    }

    /// Expected texts come from the shared vectors (formatter.tsv and layout.tsv), split into phrases as a model writes
    /// them: the pipeline joins the phrases and formats them as the Mac does.
    func testSmartFormattingIsTheMacFormatter() {
        let pipeline = TextPipeline(TranscriptionOptions(), fast)
        XCTAssertEqual(pipeline.finalText(["Hello comma", "how are you question mark"]), "Hello, how are you?")
        XCTAssertEqual(
            pipeline.finalText(["First item new line second item", "new paragraph next section"]),
            "First item\nSecond item\n\nNext section")
        XCTAssertEqual(
            pipeline.finalText(["Um, I think we should, uh,", "ship it."]), "I think we should, ship it.")
        XCTAssertEqual(
            pipeline.finalText(["Ship it today.", "Ship it tomorrow, scratch that, ship it Friday."]),
            "Ship it today. Ship it Friday.")

        var options = TranscriptionOptions()
        options.removeFillerWords = false
        options.spokenPunctuation = false
        XCTAssertEqual(TextPipeline(options, fast).finalText(["Um, hello comma how are you?"]), "Um, hello comma how are you?")
    }

    func testTheFieldDecidesTheStartAndTheEnd() {
        var options = TranscriptionOptions()
        options.field = DictationFieldContext(textBefore: "We checked it ")
        XCTAssertEqual(TextPipeline(options, fast).finalText(["So the build is green."]), "so the build is green.")

        options.field = DictationFieldContext(textBefore: "Done. ")
        XCTAssertEqual(TextPipeline(options, fast).finalText(["So the build is green."]), "So the build is green.")

        options.field = DictationFieldContext(search: true)
        XCTAssertEqual(TextPipeline(options, fast).finalText(["So the build is green."]), "So the build is green")

        // A spoken new line in a single-line field is a space: Return would send.
        let said = ["Dear John new line new line", "thanks for the update"]
        options.field = DictationFieldContext(multiLine: false)
        XCTAssertFalse(TextPipeline(options, fast).finalText(said).contains("\n"))
        options.field = DictationFieldContext(multiLine: true)
        XCTAssertEqual(TextPipeline(options, fast).finalText(said), "Dear John\n\nThanks for the update")
    }

    func testEmailAndListLayoutOnlyAtTheEndAndOnlyInMultiLineFields() {
        let said = ["Hey Tim, would love to connect.", "Are you available on Friday at 3 PM... actually 4 PM?", "Thanks, Ben."]
        var options = TranscriptionOptions()
        options.field = DictationFieldContext(textBefore: "", multiLine: true, email: true)
        let pipeline = TextPipeline(options, fast)
        XCTAssertEqual(
            pipeline.finalText(said), "Hey Tim,\n\nWould love to connect. Are you available on Friday at 4 PM?\n\nThanks,\nBen")
        XCTAssertEqual(
            pipeline.partialText(said, ""),
            "Hey Tim, would love to connect. Are you available on Friday at 4 PM? Thanks, Ben.",
            "the text so far is corrected but not laid out")

        options.field = DictationFieldContext(textBefore: "", multiLine: true)
        XCTAssertEqual(
            TextPipeline(options, fast).finalText(["Things to do today:", "order groceries, go on a walk, and call mom."]),
            "Things to do today:\n- Order groceries.\n- Go on a walk.\n- Call mom.")

        options.field = DictationFieldContext(textBefore: "", multiLine: false, email: true)
        XCTAssertFalse(TextPipeline(options, fast).finalText(said).contains("\n"), "no layout in a single-line field")

        options.field = DictationFieldContext(textBefore: "", multiLine: true, email: true)
        options.correctionsAndLayout = false
        XCTAssertEqual(
            TextPipeline(options, fast).finalText(said),
            "Hey Tim, would love to connect. Are you available on Friday at 3 PM. Actually 4 PM? Thanks, Ben.",
            "only the formatter, which makes the \"...\" a full stop")
    }

    func testSelfCorrectionsUnlessSearching() {
        var options = TranscriptionOptions()
        let said = ["Are you available on Friday at 3 PM... actually 4 PM?"]
        XCTAssertEqual(TextPipeline(options, fast).finalText(said), "Are you available on Friday at 4 PM?")

        options.field = DictationFieldContext(search: true)
        XCTAssertEqual(TextPipeline(options, fast).finalText(said), "Are you available on Friday at 3 PM. Actually 4 PM?")
    }

    func testVocabularyCorrectsEveryModelAndPromptsOnlyTheAccurateHinglishOne() {
        let options = TranscriptionOptions(vocabulary: ["GitHub Copilot", "Kubernetes, Shivam"])
        let swift = TextPipeline(options, ModelSpec.hinglishFast)
        let apex = TextPipeline(options, ModelSpec.hinglishAccurate)
        XCTAssertEqual(swift.words, ["GitHub Copilot", "Kubernetes", "Shivam"])
        XCTAssertNil(swift.prompt)
        XCTAssertEqual(apex.prompt.map { $0.contains("GitHub Copilot") }, true)

        XCTAssertEqual(swift.prepare("maine git hub co-pilot se pucha", samples: 48_000), "maine GitHub Copilot se pucha")
        XCTAssertEqual(apex.prepare("kubernetes deploy shivam ne kiya", samples: 48_000), "Kubernetes deploy Shivam ne kiya")

        // The accurate model sometimes just repeats its prompt for silence.
        XCTAssertEqual(apex.prepare("GitHub Copilot, Kubernetes, Shivam", samples: 48_000), "")
    }

    func testReplacementsAndSnippets() {
        var options = TranscriptionOptions()
        options.replacements = [TextReplacement(spoken: "kube", written: "Kubernetes")]
        options.snippets = [TextReplacement(spoken: "my signature", written: "Thanks,\nShivam")]
        let pipeline = TextPipeline(options, fast)
        XCTAssertEqual(pipeline.finalText(["Deploy it to kube."]), "Deploy it to Kubernetes.")
        XCTAssertEqual(pipeline.finalText(["My signature."]), "Thanks,\nShivam")
    }

    /// The streaming model's last phrase, cut at a pause, ends the dictation's sentence.
    func testTheStreamingModelsLastPhraseEndsASentence() {
        let pipeline = TextPipeline(TranscriptionOptions(smartFormatting: false), live)
        XCTAssertEqual(pipeline.finalPhrases(["Hello there,", "how are you,", ""]), ["Hello there,", "how are you.", ""])
        XCTAssertEqual(TextPipeline(TranscriptionOptions(smartFormatting: false), fast).finalPhrases(["hi,"]), ["hi,"])
    }

    func testInsertionTextAddsTheSpaceBefore() {
        XCTAssertEqual(DictationFieldContext(textBefore: "Hello").insertionText(for: "world."), " world.")
        XCTAssertEqual(DictationFieldContext(textBefore: "Hello ").insertionText(for: "world."), "world.")
        XCTAssertEqual(DictationFieldContext(textBefore: "Line\n").insertionText(for: "Next."), "Next.")
        XCTAssertEqual(DictationFieldContext().insertionText(for: "Hi."), "Hi.")
    }
}

/// The vector files (Tests/OfflineSpeechTests/Vectors, from thumbfree-mac tests/vectors): one row per line, # comments,
/// backslash escapes.
enum Vectors {
    static func rows(_ name: String) throws -> [String] {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "tsv", subdirectory: "Vectors"))
        let text = try String(contentsOf: url, encoding: .utf8)
        return DotNet.lines(text).filter { !$0.isEmpty && $0.unicodeScalars.first != "#" }
    }

    static func unescape(_ s: String) -> String {
        let scalars = Array(s.unicodeScalars)
        var out = String.UnicodeScalarView()
        var i = 0
        while i < scalars.count {
            if scalars[i] == "\\" && i + 1 < scalars.count {
                switch scalars[i + 1] {
                case "n": out.append("\n")
                case "t": out.append("\t")
                case "r": out.append("\r")
                default: out.append(scalars[i + 1])
                }

                i += 2
            } else {
                out.append(scalars[i])
                i += 1
            }
        }

        return String(out)
    }

    static func escape(_ s: String) -> String {
        let backslashes = DotNet.replace(s, "\\", "\\\\")
        return DotNet.replace(DotNet.replace(DotNet.replace(backslashes, "\t", "\\t"), "\r", "\\r"), "\n", "\\n")
    }

    static func failure(_ flags: String, _ input: String, _ expected: String, _ actual: String) -> String {
        "  [\(flags)] \(input)\n     expected: \(expected)\n     actual:   \(escape(actual))"
    }
}
