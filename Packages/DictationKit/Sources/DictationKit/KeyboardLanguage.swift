import Foundation

/// The language the keyboard shows and starts dictations in. It follows the session's (the snapshot's), except while a
/// change made on the keyboard hasn't been read by the app yet: then it's the keyboard's, so an older snapshot doesn't
/// switch it back, however slow the app is to answer.
///
/// The App Group remembers an outstanding choice and its command until a live session receipts it. If the command
/// expires it can be reissued; the user's choice doesn't expire with it.
public struct KeyboardLanguage: Codable, Equatable, Sendable {
    public private(set) var language: SpeechLanguage
    /// The last change sent to the app and not yet read.
    public private(set) var pending: FlowCommand?
    /// There was no fresh snapshot at the tap. No command has been sent (or started aging) yet.
    private var waitingForHeartbeat = false
    var hasPendingChoice: Bool { waitingForHeartbeat || pending != nil }

    public init(_ language: SpeechLanguage) {
        self.language = language
    }

    /// The user switched language. Tell the live session now, or defer until it answers.
    public mutating func toggle(with snapshot: FlowSnapshot?, now: Date) -> FlowCommand? {
        language = language.toggled
        pending = nil
        waitingForHeartbeat = true
        return sync(with: snapshot, now: now)
    }

    /// The stored setting, read as the keyboard appears: used unless a change is waiting for the app.
    public mutating func load(_ setting: SpeechLanguage) {
        if !waitingForHeartbeat && pending == nil {
            language = setting
        }
    }

    /// An off-session ping proves nothing about the next Start. Only a live session can confirm the choice.
    @discardableResult
    public mutating func sync(with snapshot: FlowSnapshot?, now: Date) -> FlowCommand? {
        guard let snapshot, snapshot.hasLiveSession(at: now) else { return nil }
        if let pending, snapshot.receipts.contains(FlowReceipt(.setLanguage, pending.id)) {
            self.pending = nil
        } else if let pending {
            guard now.timeIntervalSince(pending.sentAt) > FlowTiming.commandMaxAge else { return nil }
            waitingForHeartbeat = true
        }

        if waitingForHeartbeat {
            waitingForHeartbeat = false
            let command = FlowCommand.setLanguage(language, at: now)
            pending = command
            return command
        }

        language = snapshot.language
        return nil
    }
}
