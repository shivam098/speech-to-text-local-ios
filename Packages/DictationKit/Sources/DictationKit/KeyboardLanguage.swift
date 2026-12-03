import Foundation

/// The language the keyboard shows and starts dictations in. It follows the session's (the snapshot's), except while a
/// change made on the keyboard hasn't been read by the app yet: then it's the keyboard's, so an older snapshot doesn't
/// switch it back, however slow the app is to answer.
///
/// A change counts as read once a snapshot has its receipt (`FlowReceipt(.setLanguage, command.id)`), or once it's
/// older than `FlowTiming.commandMaxAge` (the app ignores it from then on).
public struct KeyboardLanguage: Equatable, Sendable {
    public private(set) var language: SpeechLanguage
    /// The last change sent to the app and not yet read.
    public private(set) var pending: FlowCommand?
    /// There was no fresh snapshot at the tap. No command has been sent (or started aging) yet.
    private var waitingForHeartbeat = false

    public init(_ language: SpeechLanguage) {
        self.language = language
    }

    /// The user switched language. Returns the command telling the app, when a session is live (else the setting is
    /// enough: a session starts with it).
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

    /// Sends a deferred choice once, when a live session answers. A fresh off-session snapshot needs only the setting.
    /// Follows the session's language once the last command sent has been read (or expired).
    @discardableResult
    public mutating func sync(with snapshot: FlowSnapshot?, now: Date) -> FlowCommand? {
        if waitingForHeartbeat {
            guard let snapshot, snapshot.isAlive(at: now) else { return nil }
            waitingForHeartbeat = false
            guard snapshot.hasLiveSession(at: now) else { return nil }
            let command = FlowCommand.setLanguage(language, at: now)
            pending = command
            return command
        }

        if let pending {
            let read = snapshot?.receipts.contains(FlowReceipt(.setLanguage, pending.id)) == true
            guard read || now.timeIntervalSince(pending.sentAt) > FlowTiming.commandMaxAge else { return nil }
            self.pending = nil
        }

        if let snapshot, snapshot.hasLiveSession(at: now) {
            language = snapshot.language
        }
        return nil
    }
}
