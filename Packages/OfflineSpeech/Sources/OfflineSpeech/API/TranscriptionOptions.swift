import Foundation

/// How a dictation is recognized and formatted.
public struct TranscriptionOptions: Sendable, Equatable {
    /// "Words I use often" (names, jargon), as the Mac's dictation vocabulary: one entry per element (an element may
    /// also hold several, separated by commas or new lines); at most 40 are used. Near misses are written the way
    /// they're listed ("git hub co-pilot" → "GitHub Copilot"), and the accurate Hindi + English model also gets them as
    /// a prompt.
    public var vocabulary: [String]

    /// Format the text as the Mac types it (ThumbFree's DictationFormatter and smart formatting): capitals and
    /// punctuation tidied, filler words removed, spoken punctuation ("comma", "new line") and "scratch that" applied,
    /// `replacements` and `snippets` applied, then self-corrections ("at 3 PM… actually 4 PM" → "at 4 PM") and, in a
    /// multi-line `field`, email and list layout. Off: the recognized phrases joined, only cleaned up and
    /// vocabulary-corrected, for callers that run their own formatter (ThumbFreeCore's `LiveTyping`).
    public var smartFormatting: Bool

    /// The Hindi + English (Whisper) models may run on the GPU (Metal). iOS doesn't let an app in the background use
    /// the GPU: pass false then, and the model is reloaded for the CPU if it was loaded for the GPU. True is a
    /// permission, not a demand: a model loaded for the CPU is used as it is. The other models always run on the CPU.
    public var allowGPU: Bool

    /// The longest dictation in seconds: `transcribe` throws `DictationError.tooLong` for longer audio, and a stream
    /// ignores audio past it (see `DictationStream.reachedTimeLimit`). Zero or less, or `.infinity`: no limit.
    public var maxSeconds: Double

    /// With `smartFormatting`: drop "um", "uh" and the like (the Mac's `removeFillerWords`, on by default).
    public var removeFillerWords = true

    /// With `smartFormatting`: "comma", "question mark", "new line"… become symbols (the Mac's `spokenPunctuation`).
    public var spokenPunctuation = true

    /// With `smartFormatting`: the self-corrections and email/list layout above (the Mac's "Smart formatting"
    /// setting). Off keeps the rest of the formatting. Never applied in search fields.
    public var correctionsAndLayout = true

    /// With `smartFormatting`: whole-word, case-insensitive fixes ("git hub" → "GitHub"), as the Mac's personal
    /// dictionary. Longer phrases win; of two the same length, the first listed.
    public var replacements: [TextReplacement] = []

    /// With `smartFormatting`: saying a trigger as a whole phrase (or "insert <trigger>") types its expansion instead.
    public var snippets: [TextReplacement] = []

    /// The text field the dictation goes into, when known: it decides capitals and spacing at the start, line breaks,
    /// layout and search-box rules. Nil: a new sentence in a field whose line breaks are kept.
    public var field: DictationFieldContext?

    /// For a `DictationStream` with a model that isn't streaming (the Mac's "Live typing", on by default): each phrase
    /// a 0.7 s pause ends is transcribed once, at final quality, and kept (`DictationStream.finishedPhrases`), so
    /// `finish()` only reads the last one. Off: the text while you speak is only for display and `finish()` reads the
    /// whole recording again, which takes longer but lets the model hear whole sentences. The accurate Hindi + English
    /// model always works the second way; the streaming model is unaffected.
    public var liveTyping = true

    public init(vocabulary: [String] = [], smartFormatting: Bool = true, allowGPU: Bool = true, maxSeconds: Double = 600) {
        self.vocabulary = vocabulary
        self.smartFormatting = smartFormatting
        self.allowGPU = allowGPU
        self.maxSeconds = maxSeconds
    }
}

/// A phrase that's said and the text that's written for it (a replacement or a snippet).
public struct TextReplacement: Codable, Hashable, Sendable {
    public var spoken: String

    /// May contain "\n" for a line break.
    public var written: String

    public init(spoken: String, written: String) {
        self.spoken = spoken
        self.written = written
    }
}

/// The text field a dictation goes into, read when dictation starts (on iOS from the keyboard's
/// `textDocumentProxy`). Formatting follows ThumbFree's rules for the Mac's fields.
public struct DictationFieldContext: Sendable, Equatable {
    /// The text before the cursor (`documentContextBeforeInput`); nil when unknown. Text that doesn't end a sentence
    /// makes the dictation continue it ("and then…" stays lower case).
    public var textBefore: String?

    /// The field takes line breaks. In a single-line field a spoken "new line" becomes a space, since Return would send
    /// or search.
    public var multiLine: Bool

    /// An email body: a greeting or a sign-off alone is enough for email layout.
    public var email: Bool

    /// A search or address box: no full stop at the end and no corrections or layout.
    public var search: Bool

    public init(textBefore: String? = nil, multiLine: Bool = false, email: Bool = false, search: Bool = false) {
        self.textBefore = textBefore
        self.multiLine = multiLine
        self.email = email
        self.search = search
    }

    /// `text` as it's inserted after `textBefore`: with a leading space when it would otherwise run into the word
    /// before. The engine's text never starts with that space.
    public func insertionText(for text: String) -> String {
        Insertion.withSpacing(Insertion.normalizeLineEnds(textBefore), text)
    }

    var fieldInfo: FieldInfo { FieldInfo(search: search, multiLine: multiLine, email: email) }
}
