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

    public init(_ language: SpeechLanguage) {
        self.language = language
    }

    /// The user switched language. Returns the command telling the app, when a session is live (else the setting is
    /// enough: a session starts with it).
    public mutating func toggle(liveSession: Bool, now: Date) -> FlowCommand? {
        language = language.toggled
        guard liveSession else {
            pending = nil
            return nil
        }

        let command = FlowCommand.setLanguage(language, at: now)
        pending = command
        return command
    }

    /// The stored setting, read as the keyboard appears: used unless a change is waiting for the app.
    public mutating func load(_ setting: SpeechLanguage) {
        if pending == nil {
            language = setting
        }
    }

    /// Follows the session's language once the last change sent has been read (or given up on).
    public mutating func sync(with snapshot: FlowSnapshot?, now: Date) {
        if let pending {
            let read = snapshot?.receipts.contains(FlowReceipt(.setLanguage, pending.id)) == true
            guard read || now.timeIntervalSince(pending.sentAt) > FlowTiming.commandMaxAge else { return }
            self.pending = nil
        }

        if let snapshot, snapshot.hasLiveSession(at: now) {
            language = snapshot.language
        }
    }
}
