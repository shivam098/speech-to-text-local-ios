import Foundation

/// The session as the Live Activity and the Control Center control show it: its phase with the microphone as it is
/// (checked, never assumed from the phase). The app writes it to the App Group (`FlowPaths.status`) when it changes and
/// renews `updatedAt` while a session is on or the microphone is, so a control read after the app is gone shows off.
public struct DictationStatus: Codable, Hashable, Sendable {
    public enum Display: String, Codable, Sendable {
        /// No session, and the microphone is off.
        case off
        /// The session is turning the microphone on.
        case starting
        /// The microphone is on; the session waits for the keyboard's mic key.
        case ready
        case listening
        /// A dictation is being written; the microphone stays on for the next one.
        case transcribing
        /// The session is on but the microphone isn't (a call, Siri, or it stopped).
        case paused
        /// Ending: the last dictation is being written, then the session ends.
        case ending
        /// No session, but the app's own dictation (the dictation pad, "Dictate to clipboard") has the microphone on.
        case dictatingInApp
    }

    /// A control read longer than this after the app's last word shows off: the app was killed or suspended.
    public static let staleAfter: TimeInterval = 10

    public var sessionID: UUID?
    public var display: Display
    /// The audio input is running, as checked by the app.
    public var micOn: Bool
    public var sessionStartedAt: Date?
    public var dictationStartedAt: Date?
    public var language: SpeechLanguage
    public var modelLabel: String
    /// Why the session is paused or ended ("Paused: another app is using the microphone.").
    public var message: String?
    public var updatedAt: Date

    public init(
        sessionID: UUID? = nil,
        display: Display = .off,
        micOn: Bool = false,
        sessionStartedAt: Date? = nil,
        dictationStartedAt: Date? = nil,
        language: SpeechLanguage = .english,
        modelLabel: String = "",
        message: String? = nil,
        updatedAt: Date
    ) {
        self.sessionID = sessionID
        self.display = display
        self.micOn = micOn
        self.sessionStartedAt = sessionStartedAt
        self.dictationStartedAt = dictationStartedAt
        self.language = language
        self.modelLabel = modelLabel
        self.message = message
        self.updatedAt = updatedAt
    }

    /// The session from its snapshot, `micOn` as the app checked it, and `ending` while it waits for its last
    /// dictation to be written.
    public init(snapshot: FlowSnapshot, micOn: Bool, ending: Bool, now: Date) {
        self.init(
            sessionID: snapshot.sessionID,
            display: Self.display(phase: snapshot.phase, micOn: micOn, ending: ending),
            micOn: micOn,
            sessionStartedAt: snapshot.sessionStartedAt,
            dictationStartedAt: snapshot.sessionID == nil ? nil : snapshot.dictation?.startedAt,
            language: snapshot.language,
            modelLabel: snapshot.modelLabel,
            message: snapshot.message,
            updatedAt: now)
    }

    /// A session whose phase says the microphone is on, but whose microphone isn't, shows paused.
    public static func display(phase: FlowPhase, micOn: Bool, ending: Bool) -> Display {
        switch phase {
        case .off:
            return micOn ? .dictatingInApp : .off
        case _ where ending:
            return .ending
        case .starting:
            return .starting
        case .paused:
            return .paused
        case .ready:
            return micOn ? .ready : .paused
        case .listening:
            return micOn ? .listening : .paused
        case .transcribing:
            return micOn ? .transcribing : .paused
        }
    }

    /// The session is on with its microphone on: the control shows on.
    public var isOn: Bool {
        sessionID != nil && micOn && (display == .ready || display == .listening || display == .transcribing)
    }

    /// `isOn`, unless the app hasn't renewed it for `staleAfter` (it was killed or suspended).
    public func isOn(at now: Date) -> Bool {
        isOn && !isStale(at: now)
    }

    public func isStale(at now: Date) -> Bool {
        (sessionID != nil || micOn) && now.timeIntervalSince(updatedAt) > Self.staleAfter
    }

    /// Everything shown, without `updatedAt`: the Live Activity and the control change only when this does.
    public func showsSame(as other: DictationStatus?) -> Bool {
        guard var other else { return false }
        other.updatedAt = updatedAt
        return other == self
    }

    /// The control's and the Live Activity's short state.
    public var title: String {
        switch display {
        case .off: return "Off"
        case .starting: return "Starting…"
        case .ready: return "Mic on"
        case .listening: return "Listening"
        case .transcribing: return "Writing"
        case .paused: return "Paused"
        case .ending: return "Ending"
        case .dictatingInApp: return "Mic on in app"
        }
    }

    /// The Live Activity's line under the title.
    public var detail: String {
        switch display {
        case .off:
            return message ?? "Session ended. The microphone is off."
        case .starting:
            return "Turning the microphone on…"
        case .ready:
            return "Dictate with the Speech To Text Local keyboard in any app."
        case .listening:
            return "Listening to your dictation."
        case .transcribing:
            return "Writing your dictation on this iPhone."
        case .paused:
            return message ?? "The microphone is off. Turn the session on again to dictate."
        case .ending:
            return "The microphone is off. Writing the last dictation, then the session ends."
        case .dictatingInApp:
            return "Dictating in Speech To Text Local."
        }
    }

    public static func load(from paths: FlowPaths) -> DictationStatus? {
        guard let data = try? Data(contentsOf: paths.status) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return try? decoder.decode(DictationStatus.self, from: data)
    }

    public func write(to paths: FlowPaths) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        let data = try encoder.encode(self)
        try FileManager.default.createDirectory(
            at: paths.status.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: paths.status, options: .atomic)
    }
}
