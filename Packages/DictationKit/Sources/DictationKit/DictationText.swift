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
/// text or selection changed, the keyboard was put away, or the text box wasn't as the last insert left it. Nor is it
/// unless each insert can be seen to have happened (`append`): a text box that refused it (one at its length limit)
/// may already end with the same words. So only this text is ever deleted, and when that can't be shown, nothing is.
public struct TypedText: Equatable, Sendable {
    public let hostID: String
    /// Everything typed, in order.
    public private(set) var typed = ""
    /// The text before and after the cursor as the text box reported them right after the last insert (before the
    /// first, until then). An absent after-context reads as ""; a missing before-context cannot prove an insert.
    public private(set) var expectedBefore: String
    public private(set) var expectedAfter: String
    /// The cursor may have moved or the text changed since: it can't be shown to be where it was typed any more.
    public private(set) var isInvalidated = false
    /// Delivery is historical: moving the caret disarms undo, but doesn't undo a confirmed insertion.
    public var insertionConfirmed: Bool { receipt == .confirmed }
    /// init/check takes the pre-edit read; append verifies that write. An unconfirmed step fails the whole delivery.
    private enum Receipt { case awaitingRead, confirmed, unconfirmed }
    private var receipt: Receipt = .awaitingRead
    private var hadBeforeContext: Bool

    /// Typing begins in `hostID`, which reports `before` and `after` around the cursor.
    public init(hostID: String, before: String?, after: String?) {
        self.hostID = hostID
        expectedBefore = before ?? ""
        expectedAfter = after ?? ""
        hadBeforeContext = before != nil
        isInvalidated = before == nil
    }

    /// The text box as read just before the keyboard types more: unless it's exactly as the last insert left it, the
    /// cursor or the text moved meanwhile, and none of it is taken back.
    public mutating func check(hostID current: String?, before: String?, after: String?) {
        if current != hostID || before != expectedBefore || (after ?? "") != expectedAfter {
            isInvalidated = true
        }
        if current != hostID {
            receipt = .unconfirmed
        } else if receipt == .confirmed {
            receipt = .awaitingRead
        }
        hadBeforeContext = before != nil
        expectedBefore = before ?? ""
        expectedAfter = after ?? ""
    }

    /// The keyboard typed `text`; the text box now reports `before` and `after` around the cursor. Unless that read
    /// shows the insert happened, none of the typing is taken back: the text before the cursor must have changed and
    /// read as the text before it plus `text` (the end of that, if the text box reports only the last part), all of
    /// `text` included, and the text after the cursor as it was (or its start). A text box that refused the text reads
    /// as before, and may already end with the same words; one that changed or cut it doesn't end with it; in text that
    /// repeats, a read can look the same either way.
    public mutating func append(_ text: String, before: String?, after: String?) {
        let oldBefore = expectedBefore
        let oldAfter = expectedAfter
        typed += text
        expectedBefore = before ?? ""
        expectedAfter = after ?? ""
        let full = oldBefore + text
        // Even without a selection callback yet, a read consistent with just moving across the old suffix
        // cannot prove an insert. An accepted insert normally leaves that suffix *after* the caret.
        let couldBeOldSuffix = oldAfter.hasPrefix(text) && oldAfter.dropFirst(text.count).hasPrefix(expectedAfter)
        // A shortened read that also fits before the end of the expected insertion doesn't prove all of it landed.
        let confirmed = receipt == .awaitingRead && hadBeforeContext && !text.isEmpty && !couldBeOldSuffix
            && expectedBefore.hasSuffix(text)
            && full.hasSuffix(expectedBefore) && oldAfter.hasPrefix(expectedAfter)
            && (expectedBefore == full || !full.dropLast().contains(expectedBefore))
        hadBeforeContext = before != nil
        receipt = confirmed ? .confirmed : .unconfirmed
        if !confirmed {
            isInvalidated = true
        }
    }

    /// Something other than the keyboard's own typing may have moved the cursor or changed the text.
    public mutating func invalidate() {
        isInvalidated = true
        if receipt == .awaitingRead { receipt = .unconfirmed }
    }

    /// How many `deleteBackward` calls (one per character, as iOS deletes) take the typed text back; nil unless
    /// nothing invalidated it, the keyboard is in the same text box, the text around the cursor reads exactly as the
    /// last insert left it, and all of the typed text is seen right before the cursor (text boxes often report only
    /// part of the text: the current line, or the last few hundred characters).
    public func deleteCount(hostID current: String?, before: String?, after: String?) -> Int? {
        guard !isInvalidated, insertionConfirmed, current == hostID, (before ?? "") == expectedBefore,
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

/// A text box's traits, each read only if the object answers its selector (`responds(to:)`): UIKit's document proxy
/// raises for one it doesn't, so nothing is read on faith, and `textContentType` (implicitly unwrapped) is never
/// force-unwrapped. The keyboard also reads them only once it's on screen (`viewDidAppear`, `textDidChange(_:)`): on
/// iOS 27.2.1 reading `returnKeyType` from `viewWillAppear` raised inside UIKit (`_controllerState`, an unrecognized
/// selector) and crashed the keyboard.
public struct TextTraits: Equatable {
    public var keyboardType: UIKeyboardType?
    public var returnKeyType: UIReturnKeyType?
    public var autocapitalizationType: UITextAutocapitalizationType?
    public var textContentType: UITextContentType?
    public var isSecureTextEntry: Bool?

    public init(_ traits: UITextInputTraits) {
        let object = traits as AnyObject
        func answers(_ selector: Selector) -> Bool { object.responds(to: selector) }
        keyboardType = answers(#selector(getter: UITextInputTraits.keyboardType)) ? traits.keyboardType : nil
        returnKeyType = answers(#selector(getter: UITextInputTraits.returnKeyType)) ? traits.returnKeyType : nil
        autocapitalizationType = answers(#selector(getter: UITextInputTraits.autocapitalizationType))
            ? traits.autocapitalizationType : nil
        textContentType = answers(#selector(getter: UITextInputTraits.textContentType))
            ? traits.textContentType ?? nil : nil
        isSecureTextEntry = answers(#selector(getter: UITextInputTraits.isSecureTextEntry))
            ? traits.isSecureTextEntry : nil
    }
}

extension FieldInfo {
    /// The text box the keyboard is typing into, from its traits. A secure box is never dictated into (iOS shows
    /// its own keyboard there anyway). Search, address and email boxes get no full stop and no smart formatting.
    /// Return inserts a line only where its key is the plain return key; elsewhere it sends, searches or goes.
    public init(traits: UITextInputTraits) {
        let traits = TextTraits(traits)
        let keyboard = traits.keyboardType ?? .default
        let returnKey = traits.returnKeyType ?? .default
        let content = traits.textContentType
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
