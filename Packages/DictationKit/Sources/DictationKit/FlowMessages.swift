import DictationStatusKit
import Foundation

/// What the flow session is doing, as the keyboard sees it.
public enum FlowPhase: String, Codable, Sendable {
    /// No session: the microphone is off; the keyboard types locally.
    case off
    /// The app is turning the microphone on and loading the model.
    case starting
    /// The session is on and waiting for the keyboard's mic key.
    case ready
    /// A dictation is being recorded.
    case listening
    /// The dictation was stopped and is being transcribed.
    case transcribing
    /// The session is on, but the microphone isn't (a call, Siri, or it stopped and couldn't be restarted): no dictation
    /// starts until it's back. The snapshot's `message` says why.
    case paused
}

/// Keyboard → app. Each command is a file in the inbox plus a Darwin notification (`FlowSignal`).
public struct FlowCommand: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case start, stop, cancel, ping, setLanguage, ack

        /// Starts, pings and language changes only count soon after they're sent (`FlowTiming.commandMaxAge`): the
        /// keyboard has given up on them by then. Stops, cancels and acks are about a dictation and count whenever
        /// they're read, so a late ✓ or ✕ still turns the microphone off; one for a dictation the app no longer has
        /// is ignored.
        public var expires: Bool { self == .start || self == .ping || self == .setLanguage }
    }

    /// How the keyboard used a result.
    public enum Delivery: String, Codable, Sendable {
        case inserted
        /// The keyboard came back in another app (or another text box): kept in History instead.
        case savedToHistory
        /// No confirmed insertion: keep the original offer for an explicit tap, regardless of History.
        case awaitingInsertion
        case discarded
    }

    public var kind: Kind
    public var id: UUID
    /// The dictation it's about (start, stop, cancel, ack).
    public var requestID: UUID?
    public var sentAt: Date
    /// start, setLanguage.
    public var language: SpeechLanguage?
    /// start: the text box the dictation is for (the keyboard's document identifier).
    public var hostID: String?
    /// ack.
    public var delivery: Delivery?

    public init(
        kind: Kind,
        id: UUID = UUID(),
        requestID: UUID? = nil,
        sentAt: Date = Date(),
        language: SpeechLanguage? = nil,
        hostID: String? = nil,
        delivery: Delivery? = nil
    ) {
        self.kind = kind
        self.id = id
        self.requestID = requestID
        self.sentAt = sentAt
        self.language = language
        self.hostID = hostID
        self.delivery = delivery
    }

    public static func start(_ requestID: UUID, language: SpeechLanguage, hostID: String?, at now: Date = Date())
        -> FlowCommand {
        FlowCommand(kind: .start, requestID: requestID, sentAt: now, language: language, hostID: hostID)
    }

    public static func stop(_ requestID: UUID, at now: Date = Date()) -> FlowCommand {
        FlowCommand(kind: .stop, requestID: requestID, sentAt: now)
    }

    public static func cancel(_ requestID: UUID, at now: Date = Date()) -> FlowCommand {
        FlowCommand(kind: .cancel, requestID: requestID, sentAt: now)
    }

    public static func ping(at now: Date = Date()) -> FlowCommand { FlowCommand(kind: .ping, sentAt: now) }

    public static func setLanguage(_ language: SpeechLanguage, at now: Date = Date()) -> FlowCommand {
        FlowCommand(kind: .setLanguage, sentAt: now, language: language)
    }

    public static func ack(_ requestID: UUID, _ delivery: Delivery, at now: Date = Date()) -> FlowCommand {
        FlowCommand(kind: .ack, requestID: requestID, sentAt: now, delivery: delivery)
    }
}

/// Who started a dictation: the keyboard (through the inbox), or the app itself (the dictation pad, "Dictate to
/// clipboard"). Only the keyboard's own can be stopped, cancelled or typed by a keyboard.
public enum DictationOwner: String, Codable, Sendable {
    case keyboard
    case app
}

/// The dictation being recorded or transcribed.
public struct DictationProgress: Codable, Equatable, Sendable {
    public var requestID: UUID
    public var hostID: String?
    public var language: SpeechLanguage
    public var startedAt: Date
    public var owner: DictationOwner
    /// 0 (silence) to 1 (loud speech), for the level meter.
    public var level: Float
    /// Finished phrases (cut at pauses, never changed once here), ready for live typing.
    public var phrases: [String]
    /// The phrase being spoken (preview only).
    public var partial: String

    public init(
        requestID: UUID,
        hostID: String?,
        language: SpeechLanguage,
        startedAt: Date,
        owner: DictationOwner = .keyboard,
        level: Float = 0,
        phrases: [String] = [],
        partial: String = ""
    ) {
        self.requestID = requestID
        self.hostID = hostID
        self.language = language
        self.startedAt = startedAt
        self.owner = owner
        self.level = level
        self.phrases = phrases
        self.partial = partial
    }
}

/// How a dictation ended.
public struct DictationResult: Codable, Equatable, Sendable {
    public enum Outcome: String, Codable, Sendable {
        /// `phrases` hold the text.
        case text
        /// Nothing was said.
        case empty
        case cancelled
        /// The model failed or is missing (`error` says which).
        case failed
        /// The keyboard asked to dictate in place with no session on.
        case noSession
    }

    public var requestID: UUID
    public var outcome: Outcome
    /// Every phrase, the last one ending its sentence: the keyboard types them for the text box it's in.
    public var phrases: [String]
    /// The text formatted without a text box (History, the clipboard).
    public var text: String
    public var hostID: String?
    public var error: String?
    public var finishedAt: Date
    public var duration: TimeInterval
    public var modelLabel: String?

    public init(
        requestID: UUID,
        outcome: Outcome,
        phrases: [String] = [],
        text: String = "",
        hostID: String? = nil,
        error: String? = nil,
        finishedAt: Date,
        duration: TimeInterval = 0,
        modelLabel: String? = nil
    ) {
        self.requestID = requestID
        self.outcome = outcome
        self.phrases = phrases
        self.text = text
        self.hostID = hostID
        self.error = error
        self.finishedAt = finishedAt
        self.duration = duration
        self.modelLabel = modelLabel
    }

    /// A keyboard dictation's text the keyboard didn't get to type (it was closed, or came back in another app),
    /// still recent enough for a keyboard to offer it ("Insert: …"). The app's own dictations (the pad, the clipboard)
    /// have no text box, so they're never offered.
    public func isOfferedToKeyboards(at now: Date) -> Bool {
        outcome == .text && hostID != nil && now.timeIntervalSince(finishedAt) < FlowTiming.offerTimeout
    }
}

/// The app read a keyboard's start, stop, cancel or language change (`requestID`: the dictation's, or the language
/// command's own id), whether or not it had anything to do: proof for the keyboard, which sends ✓ and ✕ again until it
/// has it.
public struct FlowReceipt: Codable, Equatable, Sendable {
    public var kind: FlowCommand.Kind
    public var requestID: UUID

    public init(_ kind: FlowCommand.Kind, _ requestID: UUID) {
        self.kind = kind
        self.requestID = requestID
    }
}

/// App → keyboard: the session's whole state, written atomically to `FlowPaths.snapshot`.
public struct FlowSnapshot: Codable, Equatable, Sendable {
    public var sessionID: UUID?
    public var phase: FlowPhase
    /// Renewed every `FlowTiming.heartbeatInterval` while the app runs: an old one means the app is gone.
    public var heartbeat: Date
    public var sessionStartedAt: Date?
    /// When the session ends if no dictation starts before then.
    public var expiresAt: Date?
    public var language: SpeechLanguage
    public var modelLabel: String
    /// "Offline models".
    public var engineName: String
    public var dictation: DictationProgress?
    /// How the keyboard's recent dictations ended, oldest first: each stays until a keyboard typed or discarded it, or
    /// it's older than `FlowTiming.offerTimeout`. The app's own dictations are never here.
    public var results: [DictationResult]
    /// Something to show: "Loading English…", "Microphone permission is off".
    public var message: String?
    /// The keyboards' latest commands the app read, oldest first (`FlowSessionMachine.maxReceipts`).
    public var receipts: [FlowReceipt]

    public init(
        sessionID: UUID? = nil,
        phase: FlowPhase = .off,
        heartbeat: Date,
        sessionStartedAt: Date? = nil,
        expiresAt: Date? = nil,
        language: SpeechLanguage = .english,
        modelLabel: String = "",
        engineName: String = "",
        dictation: DictationProgress? = nil,
        results: [DictationResult] = [],
        message: String? = nil,
        receipts: [FlowReceipt] = []
    ) {
        self.sessionID = sessionID
        self.phase = phase
        self.heartbeat = heartbeat
        self.sessionStartedAt = sessionStartedAt
        self.expiresAt = expiresAt
        self.language = language
        self.modelLabel = modelLabel
        self.engineName = engineName
        self.dictation = dictation
        self.results = results
        self.message = message
        self.receipts = receipts
    }

    public func result(for requestID: UUID) -> DictationResult? {
        results.last { $0.requestID == requestID }
    }

    /// The newest keyboard dictation's text no keyboard typed yet (`handled`: typed or dismissed already), still recent
    /// enough to offer as "Insert: …".
    public func offer(excluding handled: Set<UUID>, at now: Date) -> DictationResult? {
        results.last { $0.isOfferedToKeyboards(at: now) && !handled.contains($0.requestID) }
    }

    /// The keyboard's "Insert: …" chip, worked out again from every read: the newest dictation no keyboard typed or
    /// dismissed (`settled`), still recent enough. Only typing or dismissing settles one, so then the one before it is
    /// offered: none is lost to a newer one. An unreadable snapshot (nil) proves nothing, so the chip `shown` stays
    /// until it's settled or too old.
    public static func insertOffer(
        in snapshot: FlowSnapshot?, shown: DictationResult?, settled: Set<UUID>, at now: Date
    ) -> DictationResult? {
        guard let snapshot else {
            guard let shown, shown.isOfferedToKeyboards(at: now), !settled.contains(shown.requestID) else { return nil }
            return shown
        }

        return snapshot.offer(excluding: settled, at: now)
    }

    /// A chip tapped, checked against a snapshot just read: the app still has it, no keyboard typed or dismissed it,
    /// and it isn't too old.
    public func offered(_ requestID: UUID, excluding settled: Set<UUID>, at now: Date) -> DictationResult? {
        guard !settled.contains(requestID), let result = result(for: requestID), result.isOfferedToKeyboards(at: now)
        else { return nil }
        return result
    }

    /// The app answered recently: it's running (a session keeps it running in the background).
    public func isAlive(at now: Date) -> Bool {
        now.timeIntervalSince(heartbeat) <= FlowTiming.heartbeatStaleAfter
    }

    /// A session is on and the app is alive.
    public func hasLiveSession(at now: Date) -> Bool {
        phase != .off && isAlive(at: now)
    }
}

/// Darwin notifications: "a command is waiting" (keyboard → app) and "the snapshot changed" (app → keyboard). They
/// carry no data; the files do.
public enum FlowSignal: String, CaseIterable, Sendable {
    // Keyboard → app.
    case start, stop, cancel, ping, setLanguage, ack
    // App → keyboard.
    case state, level, partial, result, heartbeat

    public var name: String { "com.speechtotextlocal.flow.\(rawValue)" }

    public static let keyboardToApp: [FlowSignal] = [.start, .stop, .cancel, .ping, .setLanguage, .ack]
    public static let appToKeyboard: [FlowSignal] = [.state, .level, .partial, .result, .heartbeat]

    public init(_ kind: FlowCommand.Kind) {
        switch kind {
        case .start: self = .start
        case .stop: self = .stop
        case .cancel: self = .cancel
        case .ping: self = .ping
        case .setLanguage: self = .setLanguage
        case .ack: self = .ack
        }
    }
}

/// The session's clocks.
public enum FlowTiming {
    /// The app renews its heartbeat this often.
    public static let heartbeatInterval: TimeInterval = 2
    /// A heartbeat older than this means the app is gone (killed, crashed or suspended).
    public static let heartbeatStaleAfter: TimeInterval = 5
    /// The keyboard waits this long for the app to start recording.
    public static let startAckTimeout: TimeInterval = 3
    /// The keyboard waits this long for an answer to a ping before it takes the session as off.
    public static let pingTimeout: TimeInterval = 1.5
    /// The app starts listening for a keyboard's launch (`KeyboardLaunch`) only this soon after its mic was tapped.
    public static let launchMaxAge: TimeInterval = 30
    /// The app waits this long for the microphone (its permission may be asked) before it gives a keyboard's launch up.
    public static let launchStartTimeout: TimeInterval = 60
    /// A keyboard still on screen this long after asking iOS to open the app, with no word from the app, says the app
    /// didn't open.
    public static let launchOpenTimeout: TimeInterval = 5
    /// Once the app has read a keyboard's launch, the keyboard waits this long for the dictation to start (the app's
    /// own `launchStartTimeout` comes first).
    public static let launchTimeout: TimeInterval = 75
    /// A keyboard process started later takes up a launch this recent (the longest dictation, plus its writing).
    public static let launchRestoreWindow: TimeInterval = 15 * 60
    /// The longest the keyboard waits for a transcript (while the app's heartbeat stays fresh).
    public static let resultTimeout: TimeInterval = 120
    /// The longest it waits while the app says it's still transcribing that dictation: Hindi + English accurate reads
    /// a long dictation on the CPU in the background, which can take several minutes.
    public static let transcribingTimeout: TimeInterval = 30 * 60
    /// How long a keyboard offers a dictation it didn't get to type.
    public static let offerTimeout: TimeInterval = 120
    /// Starts, pings and language changes older than this are dropped unread: the keyboard has given up on them.
    public static let commandMaxAge: TimeInterval = 10
    /// The keyboard sends a stop or cancel again this often until the snapshot shows the app acted on it.
    public static let commandRetryInterval: TimeInterval = 2
    /// How long a keyboard in the middle of a dictation waits for an app whose heartbeat went quiet (busy, or briefly
    /// suspended) before it gives the dictation up.
    public static let appGoneGrace: TimeInterval = 10
    /// The keyboard rereads the snapshot this often while it's shown, in case a notification was missed.
    public static let pollInterval: TimeInterval = 0.5
}
