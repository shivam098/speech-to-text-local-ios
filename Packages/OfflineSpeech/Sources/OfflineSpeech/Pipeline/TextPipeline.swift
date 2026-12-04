import Foundation

/// What happens to recognized text, as on the Mac (thumbfree-mac DictationHost.prepare and LiveTyping.shape): each
/// phrase is cleaned and vocabulary-corrected as it's recognized, and the dictation is formatted for its field at the
/// end.
struct TextPipeline: Sendable {
    /// The vocabulary entries in use (`Vocabulary.parse`).
    let words: [String]

    /// The vocabulary as the model's prompt, for models that take it; nil otherwise.
    let prompt: String?

    let streaming: Bool
    let smartFormatting: Bool
    private let corrections: Bool
    private let formatter: DictationFormatter
    private let field: FieldInfo?
    private let textBefore: String?

    init(_ options: TranscriptionOptions, _ spec: ModelSpec) {
        words = Vocabulary.parse(options.vocabulary.joined(separator: "\n"))
        prompt = spec.promptVocabulary ? Vocabulary.prompt(words) : nil
        streaming = spec.engine == .streaming
        smartFormatting = options.smartFormatting
        formatter = DictationFormatter(
            DictationOptions(
                removeFillerWords: options.removeFillerWords,
                spokenPunctuation: options.spokenPunctuation,
                replacements: options.replacements.map { (key: $0.spoken, value: $0.written) },
                snippets: options.snippets.map { (key: $0.spoken, value: $0.written) }))
        field = options.field?.fieldInfo

        // As on the Mac (and Android), search and address boxes get no smart formatting.
        corrections = options.correctionsAndLayout && !(options.field?.search ?? false)
        textBefore = Insertion.normalizeLineEnds(options.field?.textBefore)
    }

    /// A phrase as the text pipeline takes it: cleaned; Whisper's known hallucinations on short audio and echoes of
    /// the vocabulary prompt dropped; near misses of listed words fixed. `samples` is the length of its audio.
    func prepare(_ raw: String?, samples: Int) -> String {
        let text = TranscriptText.clean(raw)
        if text.isEmpty || (!streaming && Hallucinations.isLikely(text, samples))
            || (prompt != nil && Vocabulary.isEcho(text, words)) {
            return ""
        }

        return Vocabulary.correct(text, words)
    }

    /// Every phrase of a finished dictation. A streaming model's last phrase, cut at a pause, may end in a comma: the
    /// end of a dictation ends a sentence.
    func finalPhrases(_ phrases: [String]) -> [String] {
        var ended = phrases
        if streaming, let last = ended.lastIndex(where: { !formatter.format($0).isEmpty }) {
            ended[last] = LiveText.endSentence(ended[last])
        }

        return ended
    }

    /// The text of a finished dictation (from `finalPhrases`).
    func finalText(_ phrases: [String]) -> String {
        let said = LiveText.join(phrases, "")
        return smartFormatting ? shape(said, layout: true) : said
    }

    /// The text so far while recording, for display: no layout, which waits for the end.
    func partialText(_ phrases: [String], _ partial: String) -> String {
        let said = LiveText.join(phrases, partial)
        return smartFormatting ? shape(said, layout: false) : said
    }

    /// LiveTyping.shape: the formatter, then layout or corrections only, then the field's rules. No joining space.
    private func shape(_ said: String, layout: Bool) -> String {
        let info = field ?? FieldInfo(multiLine: true)
        let atStart = textBefore != nil && DotNet.isNullOrWhiteSpace(textBefore)
        let continues = Insertion.continuesSentence(textBefore)
        var text = formatter.format(said, continuesSentence: continues, searchField: info.search)
        if !text.isEmpty && corrections {
            let corrected = SelfCorrection.apply(text)
            let laid = layout && field?.multiLine == true
                ? DictationLayout.apply(text, LayoutContext(multiLine: true, atStart: atStart, email: info.email))
                : corrected

            // A laid-out list or email starts on its own line unless the cursor is at the start of one.
            let midLine = textBefore.flatMap { $0.unicodeScalars.last }.map { $0 != "\n" } ?? false
            text = !DotNet.ordinalEquals(laid, corrected) && !atStart && midLine ? "\n" + laid : laid
        }

        return Insertion.forField(text, info)
    }
}
