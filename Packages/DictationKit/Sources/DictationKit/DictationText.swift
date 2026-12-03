import Foundation
import ThumbFreeCore

/// The text pipeline the Mac's dictation host runs (ThumbFree's DictationHost), shared by the app and the keyboard:
/// each phrase is cleaned as it's recognized; formatting (filler words, spoken punctuation, word fixes, snippets,
/// smart formatting) happens where it's typed, with the text box as context (`LiveTyping`).
public enum DictationText {
    /// A phrase as the text pipeline takes it (the Mac's `DictationHost.prepare`): cleaned; dropped when it's one of
    /// Whisper's well-known outputs on short noise (models that aren't streaming) or the word list read back (models
    /// given the word list as a prompt); then near misses of listed words written the way they're listed.
    public static func prepare(
        _ raw: String?,
        samples: Int,
        vocabulary: [String],
        streaming: Bool,
        vocabularyPrompted: Bool
    ) -> String {
        let text = TranscriptText.clean(raw)
        if text.isEmpty || (!streaming && Hallucinations.isLikely(text, samples))
            || (vocabularyPrompted && !vocabulary.isEmpty && Vocabulary.isEcho(text, vocabulary)) {
            return ""
        }

        return Vocabulary.correct(text, vocabulary)
    }

    /// The end of a dictation ends a sentence: the last phrase with any words, cut at a pause, may end in a comma or
    /// nothing, and gets a full stop (as on the Mac and Android).
    public static func endingSentence(_ phrases: [String], formatter: DictationFormatter) -> [String] {
        var ended = phrases
        if let last = ended.lastIndex(where: { !formatter.format($0).isEmpty }) {
            ended[last] = LiveText.endSentence(ended[last])
        }

        return ended
    }

    /// The dictation formatted for no particular text box: History, the clipboard, the dictation pad's start.
    public static func plainText(_ phrases: [String], settings: FlowSettings, multiLine: Bool = true) -> String {
        let typing = LiveTyping(
            DictationFormatter(settings.dictationOptions),
            LiveTypingContext(
                textBefore: nil, field: FieldInfo(multiLine: multiLine), live: false,
                smartFormatting: settings.smartFormatting))
        _ = typing.finish(phrases)
        return typing.finalText
    }

    /// A live-typing session for a text box, with the dictation settings.
    public static func liveTyping(textBefore: String?, field: FieldInfo, settings: FlowSettings) -> LiveTyping {
        LiveTyping(
            DictationFormatter(settings.dictationOptions),
            LiveTypingContext(
                textBefore: textBefore, field: field, live: settings.typeAsISpeak,
                smartFormatting: settings.smartFormatting))
    }
}

/// Taking typed text back (the keyboard's undo, and ✕ after live typing) only when the text before the cursor still
/// ends with it, so the person's own text is never deleted.
public enum TextUndo {
    /// How many characters `deleteBackward` must remove to take back `inserted`; nil when the text before the cursor
    /// doesn't end with it (the cursor moved, or something was typed after it). Apps often report only the end of the
    /// text before the cursor (the current line or sentence): that end must then be the end of `inserted`.
    public static func deleteCount(inserted: String, before: String?) -> Int? {
        guard !inserted.isEmpty, let before, !before.isEmpty else { return nil }
        if before.hasSuffix(inserted) || inserted.hasSuffix(before) {
            return inserted.count
        }

        return nil
    }
}

/// Delete held down: one character, a pause, then faster and faster.
public enum KeyRepeat {
    public static let initialDelay: TimeInterval = 0.45

    /// The wait before the `n`th repeat (from 1).
    public static func interval(afterRepeats n: Int) -> TimeInterval {
        switch n {
        case ..<10: return 0.1
        case ..<30: return 0.06
        default: return 0.035
        }
    }
}

#if canImport(UIKit)
import UIKit

extension FieldInfo {
    /// The text box the keyboard is typing into, from its traits. A secure box is never dictated into (iOS shows
    /// its own keyboard there anyway). Search, address and email boxes get no full stop and no smart formatting.
    /// Return inserts a line only where its key is the plain return key; elsewhere it sends, searches or goes.
    public init(traits: UITextInputTraits) {
        let keyboard = traits.keyboardType ?? .default
        let returnKey = traits.returnKeyType ?? .default
        let content = traits.textContentType ?? nil
        let searchKeyboards: [UIKeyboardType] = [.webSearch, .URL, .emailAddress]
        let searchReturns: [UIReturnKeyType] = [.search, .go, .google, .yahoo, .route]
        let searchContent: [UITextContentType] = [.URL, .emailAddress, .username]
        let search = searchKeyboards.contains(keyboard) || searchReturns.contains(returnKey)
            || content.map(searchContent.contains) == true
        self.init(
            password: traits.isSecureTextEntry ?? false,
            search: search,
            multiLine: returnKey == .default && !search)
    }
}
#endif
