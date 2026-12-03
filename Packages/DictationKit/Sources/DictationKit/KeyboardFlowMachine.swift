import Foundation

/// What the keyboard shows.
public enum KeyboardFlowState: Equatable, Sendable {
    /// Without Full Access the keyboard can't reach the App Group: it explains how to turn it on.
    case needsFullAccess
    /// The app's heartbeat is old: a ping was sent, waiting for the app to answer.
    case checking(since: Date)
    /// No session (or the app is gone): "Start session" opens the app.
    case noSession
    /// The session is starting in the app.
    case sessionStarting
    /// The mic key starts a dictation.
    case ready
    /// The session is on, but its microphone is paused (a call, Siri, or it stopped): no dictation until it's back.
    case paused
    /// The app is dictating on its own (the dictation pad, "Dictate to clipboard"): the microphone is busy, and this
    /// keyboard can neither stop that dictation nor get its text.
    case appDictating
    /// Start was sent; waiting for the app to start recording.
    case starting(requestID: UUID, since: Date)
    case listening(requestID: UUID)
    /// Stop was sent (or the app finished it at the length limit); waiting for the text.
    case finishing(requestID: UUID, since: Date)

    public var requestID: UUID? {
        switch self {
        case .starting(let id, _), .listening(let id), .finishing(let id, _): return id
        default: return nil
        }
    }

    /// A dictation is in progress: ✓ and ✕ are shown, the other keys aren't.
    public var isDictating: Bool { requestID != nil }
}

public enum KeyboardFlowEvent: Equatable, Sendable {
    /// The keyboard was shown in a text box (`hostID`: its document identifier), or the text box changed, with the
    /// snapshot as just read. The text box is known before the snapshot is looked at, so a dictation that finished
    /// while the keyboard was away is never typed into the next text box.
    case appeared(hasFullAccess: Bool, hostID: String?, snapshot: FlowSnapshot?, now: Date)
    /// The snapshot as just read (after a signal or the poll); nil when there's none.
    case snapshot(FlowSnapshot?, now: Date)
    case micTapped(language: SpeechLanguage, now: Date)
    case doneTapped(now: Date)
    case cancelTapped(now: Date)
    case startSessionTapped
    case tick(now: Date)
}

public enum KeyboardFlowEffect: Equatable, Sendable {
    case send(FlowCommand)
    /// Opens the app (the responder chain's openURL).
    case openApp(URL)
    /// The dictation's progress. `own`: this keyboard started it in this text box, so finished phrases may be typed.
    case progress(DictationProgress, own: Bool)
    /// The dictation is over. `insert`: type it here (this keyboard started it, in this text box); otherwise it's kept
    /// in History and offered as "Insert here".
    case deliver(DictationResult, insert: Bool)
    /// ✕: take back whatever this dictation typed while it was spoken.
    case discardTyped(requestID: UUID)
}

/// The keyboard's side of the flow session, without any I/O. It never records: the app does, while a session runs.
/// Start must be acknowledged (the snapshot shows the dictation, its result or the app's receipt for the start) within
/// `FlowTiming.startAckTimeout`; until then a snapshot without the dictation proves nothing. The text is awaited while
/// the app's heartbeat stays fresh, at most `FlowTiming.resultTimeout` (`transcribingTimeout` while the app says it's
/// still transcribing it). ✓ and ✕ are sent again while the app is alive until a snapshot proves the app acted on
/// them (its receipt, the dictation's result, or for ✓ the dictation being transcribed); an old or unreadable
/// snapshot proves nothing. A quiet heartbeat mid-dictation gets `FlowTiming.appGoneGrace` before the dictation is
/// given up. A dictation the app is recording for another keyboard (the keyboard was closed and opened again, maybe in
/// another app) is taken over: its ✓ and ✕ work here, but its text is only typed in the text box it was started in.
/// The app's own dictations are only shown as busy (`appDictating`).
public struct KeyboardFlowMachine: Sendable {
    public private(set) var state: KeyboardFlowState
    public private(set) var message: String?
    public private(set) var snapshot: FlowSnapshot?
    public private(set) var hostID: String?
    /// The dictation this keyboard started (it may type into its text box).
    public private(set) var ownRequestID: UUID?
    /// Dictations over for this keyboard (typed, cancelled, given up), newest last, so a result read again is never
    /// typed twice. The app keeps far fewer results (`FlowSessionMachine.maxKeptResults`) than this remembers.
    private var delivered: [UUID] = []
    private static let maxDelivered = 64
    /// The last progress handed over: the poll rereads the snapshot, and only changes are passed on.
    private var lastProgress: KeyboardFlowEffect?
    /// ✓ and ✕ sent, by dictation, not yet shown acted on: sent again every `FlowTiming.commandRetryInterval`.
    private var pending: [UUID: PendingCommand] = [:]
    private static let maxPending = 8
    /// This keyboard's last start, until the app shows it read it.
    private var unacknowledged: (requestID: UUID, sentAt: Date)?
    /// When the app's heartbeat went quiet in the middle of a dictation.
    private var quietSince: Date?

    private struct PendingCommand: Sendable {
        var kind: FlowCommand.Kind
        var sentAt: Date
        let firstSentAt: Date
    }

    public init(now: Date) {
        state = .checking(since: now)
    }

    public mutating func handle(_ event: KeyboardFlowEvent) -> [KeyboardFlowEffect] {
        switch event {
        case .appeared(let hasFullAccess, let host, let snap, let now):
            hostID = host
            guard hasFullAccess else {
                state = .needsFullAccess
                snapshot = nil
                return []
            }

            snapshot = snap

            if state.isDictating {
                return refresh(now: now)
            }

            // Shown again: check the session from now, asking the app if its heartbeat is old.
            message = nil
            state = .checking(since: now)
            if snapshot?.isAlive(at: now) == true {
                return refresh(now: now)
            }

            return [.send(.ping(at: now))] + refresh(now: now)

        case .snapshot(let snap, let now):
            snapshot = snap
            return refresh(now: now)

        case .micTapped(let language, let now):
            switch state {
            case .ready:
                let id = UUID()
                ownRequestID = id
                unacknowledged = (id, now)
                message = nil
                state = .starting(requestID: id, since: now)
                return [.send(.start(id, language: language, hostID: hostID, at: now))]
            case .noSession:
                return [.openApp(FlowURL.startSession)]
            default:
                // Extra taps while a dictation runs are ignored.
                return []
            }

        case .doneTapped(let now):
            switch state {
            case .starting(let id, _), .listening(let id):
                // Before the start is acknowledged too: the stop follows it in the inbox.
                state = .finishing(requestID: id, since: now)
                return queue(.stop, id, now: now)
            default:
                return []
            }

        case .cancelTapped(let now):
            guard let id = state.requestID else { return [] }
            markDelivered(id)
            if unacknowledged?.requestID == id {
                unacknowledged = nil
            }

            state = snapshot?.hasLiveSession(at: now) == true ? .ready : .noSession
            message = nil
            return queue(.cancel, id, now: now) + [.discardTyped(requestID: id)]

        case .startSessionTapped:
            return [.openApp(FlowURL.startSession)]

        case .tick(let now):
            let effects = timeouts(now: now)
            return effects + retryPending(now: now)
        }
    }

    /// Sends ✓ or ✕ for a dictation, and keeps it (replacing the other) until the app is shown to have acted on it.
    private mutating func queue(_ kind: FlowCommand.Kind, _ id: UUID, now: Date) -> [KeyboardFlowEffect] {
        pending[id] = PendingCommand(kind: kind, sentAt: now, firstSentAt: pending[id]?.firstSentAt ?? now)
        if pending.count > Self.maxPending,
           let oldest = pending.min(by: { $0.value.firstSentAt < $1.value.firstSentAt })?.key {
            pending[oldest] = nil
        }

        return [.send(FlowCommand(kind: kind, requestID: id, sentAt: now))]
    }

    /// ✓ or ✕ the app hasn't been shown to act on is sent again while the app is alive, so a lost or late command
    /// can't leave the microphone recording. One older than any dictation could last is dropped.
    private mutating func retryPending(now: Date) -> [KeyboardFlowEffect] {
        pending = pending.filter { now.timeIntervalSince($0.value.firstSentAt) < FlowTiming.transcribingTimeout }
        guard let snap = snapshot, snap.isAlive(at: now) else { return [] }
        var effects: [KeyboardFlowEffect] = []
        for (id, command) in pending.sorted(by: { $0.value.firstSentAt < $1.value.firstSentAt })
        where now.timeIntervalSince(command.sentAt) >= FlowTiming.commandRetryInterval {
            pending[id]?.sentAt = now
            effects.append(.send(FlowCommand(kind: command.kind, requestID: id, sentAt: now)))
        }

        return effects
    }

    /// What a snapshot proves, old or not: the app read this keyboard's start, or acted on a ✓ or ✕.
    private mutating func settle(with snap: FlowSnapshot) {
        if let start = unacknowledged, snap.dictation?.requestID == start.requestID
            || snap.result(for: start.requestID) != nil || snap.receipts.contains(.init(.start, start.requestID)) {
            unacknowledged = nil
        }

        for (id, command) in pending where Self.proves(snap, actedOn: command.kind, id) {
            pending[id] = nil
        }
    }

    private static func proves(_ snap: FlowSnapshot, actedOn kind: FlowCommand.Kind, _ id: UUID) -> Bool {
        if snap.result(for: id) != nil || snap.receipts.contains(.init(kind, id)) {
            return true
        }

        return kind == .stop && snap.dictation?.requestID == id && snap.phase == .transcribing
    }

    private mutating func markDelivered(_ id: UUID) {
        guard !delivered.contains(id) else { return }
        delivered.append(id)
        if delivered.count > Self.maxDelivered {
            delivered.removeFirst(delivered.count - Self.maxDelivered)
        }
    }

    private mutating func refresh(now: Date) -> [KeyboardFlowEffect] {
        if state == .needsFullAccess {
            return []
        }

        if let snap = snapshot {
            settle(with: snap)
        }

        guard let snap = snapshot, snap.isAlive(at: now) else {
            return appGone(now: now)
        }

        if quietSince != nil {
            quietSince = nil
            message = nil
        }

        // A result for the dictation in progress (or one this keyboard is still owed).
        if let id = state.requestID, let result = snap.result(for: id) {
            return finish(with: result, snap: snap)
        }

        switch state {
        case .needsFullAccess:
            return []

        case .starting(let id, _):
            if let progress = snap.dictation, progress.requestID == id {
                state = snap.phase == .transcribing ? .finishing(requestID: id, since: now) : .listening(requestID: id)
                return emit(progress)
            }

            return []

        case .listening(let id), .finishing(let id, _):
            guard let progress = snap.dictation, progress.requestID == id else {
                if unacknowledged?.requestID == id {
                    // ✓ before the app read the start: this snapshot is older than the start, and proves nothing.
                    return []
                }

                // The app read the start, no longer has it and gave no result for it: lost (the app restarted).
                message = "That dictation was lost."
                markDelivered(id)
                state = resting(snap)
                return []
            }

            if snap.phase == .transcribing, case .listening = state {
                // Finished by the app (the length limit, or the session ending).
                state = .finishing(requestID: id, since: now)
            }

            return emit(progress)

        case .checking, .noSession, .sessionStarting, .ready, .appDictating, .paused:
            switch snap.phase {
            case .off, .starting, .ready, .paused:
                state = resting(snap)
            case .listening, .transcribing:
                guard let progress = snap.dictation else {
                    state = .ready
                    return []
                }

                if progress.owner == .app {
                    // The dictation pad or "Dictate to clipboard": busy, but not this keyboard's to stop or type.
                    state = .appDictating
                    return []
                }

                if delivered.contains(progress.requestID) {
                    // Cancelled here; the app hasn't caught up yet.
                    state = .ready
                    return []
                }

                // Taken over: started by another keyboard, or by this one before it was closed.
                state = snap.phase == .listening
                    ? .listening(requestID: progress.requestID)
                    : .finishing(requestID: progress.requestID, since: now)
                return emit(progress)
            }

            return []
        }
    }

    /// Where the keyboard waits between dictations, as the snapshot has it.
    private func resting(_ snap: FlowSnapshot) -> KeyboardFlowState {
        switch snap.phase {
        case .off: return .noSession
        case .starting: return .sessionStarting
        case .paused: return .paused
        case .ready, .listening, .transcribing: return .ready
        }
    }

    private mutating func finish(with result: DictationResult, snap: FlowSnapshot) -> [KeyboardFlowEffect] {
        let id = result.requestID
        state = resting(snap)
        guard !delivered.contains(id) else { return [] }
        markDelivered(id)
        switch result.outcome {
        case .text:
            message = nil
            let insert = id == ownRequestID && result.hostID != nil && result.hostID == hostID
            return [.deliver(result, insert: insert)]
        case .empty:
            message = "Didn't hear anything."
            return []
        case .cancelled:
            message = nil
            return [.discardTyped(requestID: id)]
        case .failed:
            message = result.error ?? "Dictation failed."
            return []
        case .noSession:
            state = .noSession
            message = "Start a session first."
            return []
        }
    }

    private mutating func appGone(now: Date) -> [KeyboardFlowEffect] {
        switch state {
        case .needsFullAccess, .noSession:
            return []
        case .checking(let since):
            if now.timeIntervalSince(since) < FlowTiming.pingTimeout {
                return []
            }

            state = .noSession
            return []
        case .listening, .finishing:
            // The app may only be busy or briefly suspended: ask, and keep the dictation (and the ✓ or ✕ waiting for
            // it) for a while before giving up on it.
            guard let since = quietSince else {
                quietSince = now
                message = "Waiting for the app…"
                return [.send(.ping(at: now))]
            }

            guard now.timeIntervalSince(since) >= FlowTiming.appGoneGrace else { return [] }
            return gaveUp(now: now)
        case .starting(let id, _):
            // Cancelled for when the app catches up (sent again once it's back, until it shows it read it), so it
            // can't start recording with nobody waiting.
            markDelivered(id)
            unacknowledged = nil
            let cancel = queue(.cancel, id, now: now)
            return gaveUp(now: now) + cancel
        case .ready, .sessionStarting, .appDictating, .paused:
            // Ask once: the app may only have been slow to write its heartbeat.
            state = .checking(since: now)
            return [.send(.ping(at: now))]
        }
    }

    /// The app is gone. A dictation still listening is stopped for when it's back (it may only be suspended), so it
    /// doesn't record on with nobody waiting; ✓ and ✕ waiting for it stay.
    private mutating func gaveUp(now: Date) -> [KeyboardFlowEffect] {
        var effects: [KeyboardFlowEffect] = []
        if case .listening(let id) = state, pending[id] == nil {
            effects = queue(.stop, id, now: now)
        }

        quietSince = nil
        message = "The app stopped. Start a session again."
        state = .noSession
        return effects
    }

    private mutating func timeouts(now: Date) -> [KeyboardFlowEffect] {
        if let id = state.requestID, let start = unacknowledged, start.requestID == id,
           now.timeIntervalSince(start.sentAt) >= FlowTiming.startAckTimeout {
            // The start was never read (✓ may have been tapped meanwhile): cancelled for when the app catches up.
            message = "The app didn't answer."
            markDelivered(id)
            unacknowledged = nil
            state = snapshot?.hasLiveSession(at: now) == true ? .ready : .noSession
            return queue(.cancel, id, now: now)
        }

        switch state {
        case .checking, .listening, .starting:
            return refresh(now: now)
        case .finishing(let id, let since):
            if now.timeIntervalSince(since) >= finishingTimeout(id, now: now) {
                message = "The text didn't arrive in time. It will be in History."
                markDelivered(id)
                state = snapshot?.hasLiveSession(at: now) == true ? .ready : .noSession
                // An app still recording it never took ✓: told again until it does, so the microphone isn't left on.
                let listening = snapshot?.phase == .listening && snapshot?.dictation?.requestID == id
                return listening && pending[id] == nil ? queue(.stop, id, now: now) : []
            }

            return refresh(now: now)
        default:
            return refresh(now: now)
        }
    }

    /// `FlowTiming.resultTimeout`, or `transcribingTimeout` while the app says it's still transcribing this dictation
    /// (a slow model, on the CPU in the background).
    private func finishingTimeout(_ id: UUID, now: Date) -> TimeInterval {
        guard let snap = snapshot, snap.hasLiveSession(at: now), snap.phase == .transcribing,
              snap.dictation?.requestID == id else { return FlowTiming.resultTimeout }
        return FlowTiming.transcribingTimeout
    }

    private mutating func emit(_ progress: DictationProgress) -> [KeyboardFlowEffect] {
        let effect = KeyboardFlowEffect.progress(progress, own: isOwn(progress))
        if effect == lastProgress {
            return []
        }

        lastProgress = effect
        return [effect]
    }

    private func isOwn(_ progress: DictationProgress) -> Bool {
        progress.requestID == ownRequestID && progress.hostID != nil && progress.hostID == hostID
    }
}
