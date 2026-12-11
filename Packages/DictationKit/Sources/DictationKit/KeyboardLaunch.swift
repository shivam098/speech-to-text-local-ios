import Foundation

/// The keyboard's mic was tapped with no session on: the keyboard opens the app (`FlowURL.keyboardDictation`), which
/// turns the microphone on and starts this dictation for the keyboard. Written to the App Group (`SettingsStore`)
/// before the link is opened. The app acts only on a recent one whose ID is in the link, so a link alone (from a web
/// page, say) can't start a dictation. A keyboard process started while the app was in front reads it to take the
/// dictation as its own.
public struct KeyboardLaunch: Codable, Equatable, Sendable {
    public var requestID: UUID
    public var language: SpeechLanguage
    /// The text box the mic was tapped in (the keyboard's document identifier).
    public var hostID: String
    public var createdAt: Date
    /// A digest of the text around the cursor and the text box's traits when the mic was tapped (`contextDigest`), not
    /// the text itself: iOS gives the text box a new identifier when its app comes back from the background, and the
    /// same text around the cursor in the same kind of text box shows it's still the same place.
    public var context: UInt64?

    public init(requestID: UUID, language: SpeechLanguage, hostID: String, createdAt: Date, context: UInt64? = nil) {
        self.requestID = requestID
        self.language = language
        self.hostID = hostID
        self.createdAt = createdAt
        self.context = context
    }

    /// The start command the app runs for it.
    public var command: FlowCommand {
        .start(requestID, language: language, hostID: hostID, at: createdAt)
    }

    /// Recent enough for the app to start listening for it (the link was just opened).
    public func isFresh(at now: Date) -> Bool {
        let age = now.timeIntervalSince(createdAt)
        return age >= -FlowTiming.launchMaxAge && age <= FlowTiming.launchMaxAge
    }

    /// FNV-1a over the text before and after the cursor and the text box's traits; nil when the text before the
    /// cursor is unknown (the host isn't reporting it). Stable across processes, unlike `Hasher`.
    public static func contextDigest(before: String?, after: String?, traits: String) -> UInt64? {
        guard let before else { return nil }
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in Array(before.utf8) + [0] + Array((after ?? "").utf8) + [0] + Array(traits.utf8) {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }

        return hash
    }
}
