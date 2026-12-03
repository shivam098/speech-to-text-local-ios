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

/// Text the keyboard typed, and where: the text box, and the text on either side of the cursor as the text box
/// reported it right after the keyboard's last insert. Taking it back (undo, and ✕ after live typing) needs the text box
/// to report exactly that again, with all of the typed text right before the cursor. It's never taken back once
/// anything but the keyboard's own typing may have moved the cursor or changed the text (`invalidate`): iOS said the
/// text or selection changed, the keyboard was put away, or the text box wasn't as the last insert left it. So only
/// this text is ever deleted, and when that can't be shown, nothing is.
public struct TypedText: Equatable, Sendable {
    public let hostID: String
    /// Everything typed, in order.
    public private(set) var typed = ""
    /// The text before and after the cursor as the text box reported them right after the last insert (before the
    /// first, until then). nil reads as "".
    public private(set) var expectedBefore: String
    public private(set) var expectedAfter: String
    /// The cursor may have moved or the text changed since: it can't be shown to be where it was typed any more.
    public private(set) var isInvalidated = false

    /// Typing begins in `hostID`, which reports `before` and `after` around the cursor.
    public init(hostID: String, before: String?, after: String?) {
        self.hostID = hostID
        expectedBefore = before ?? ""
        expectedAfter = after ?? ""
    }

    /// The text box as read just before the keyboard types more: unless it's exactly as the last insert left it, the
    /// cursor or the text moved meanwhile, and none of it is taken back.
    public mutating func check(hostID current: String?, before: String?, after: String?) {
        if current != hostID || (before ?? "") != expectedBefore || (after ?? "") != expectedAfter {
            isInvalidated = true
        }
    }

    /// The keyboard typed `text`; the text box now reports `before` and `after` around the cursor.
    public mutating func append(_ text: String, before: String?, after: String?) {
        typed += text
        expectedBefore = before ?? ""
        expectedAfter = after ?? ""
    }

    /// Something other than the keyboard's own typing may have moved the cursor or changed the text.
    public mutating func invalidate() {
        isInvalidated = true
    }

    /// How many `deleteBackward` calls (one per character, as iOS deletes) take the typed text back; nil unless
    /// nothing invalidated it, the keyboard is in the same text box, the text around the cursor reads exactly as the
    /// last insert left it, and all of the typed text is seen right before the cursor (text boxes often report only
    /// part of the text: the current line, or the last few hundred characters).
    public func deleteCount(hostID current: String?, before: String?, after: String?) -> Int? {
        guard !isInvalidated, !typed.isEmpty, current == hostID, (before ?? "") == expectedBefore,
              (after ?? "") == expectedAfter, expectedBefore.hasSuffix(typed)
        else { return nil }
        return typed.count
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
