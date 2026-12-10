/// Text that arrives while you speak (live typing). A live recognizer gives each phrase as it ends (finished) plus the
/// words of the phrase in progress (partial). Same rules as the Android and Windows apps.
enum LiveText {
    /// The text so far: finished phrases, then the phrase in progress.
    static func join(_ finished: [String], _ partial: String) -> String {
        (finished + [DotNet.trim(partial)]).filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// The end of a dictation is the end of a sentence: a phrase cut at a pause may end in a comma (or nothing), which
    /// becomes a full stop. Text already ending in . ? ! (or a symbol) is left alone.
    static func endSentence(_ text: String) -> String {
        let t = DotNet.trimEnd(DotNet.trimEnd(DotNet.trimEnd(text), [",", ";", ":"]))
        guard let last = t.unicodeScalars.last, DotNet.isLetterOrDigit(last) else { return t }
        return t + "."
    }
}
