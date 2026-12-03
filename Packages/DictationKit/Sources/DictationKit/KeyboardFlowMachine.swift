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
/// Start must be acknowledged (the snapshot shows the dictation) within `FlowTiming.startAckTimeout`; the text is
/// awaited while the app's heartbeat stays fresh, at most `FlowTiming.resultTimeout` (`transcribingTimeout` while the
/// app says it's still transcribing it). ✓ and ✕ are sent again until the snapshot shows the app acted on them, and a
/// quiet heartbeat mid-dictation gets `FlowTiming.appGoneGrace` before the dictation is given up. A dictation the app
/// is recording for another keyboard (the keyboard was closed and opened again, maybe in another app) is taken over:
/// its ✓ and ✕ work here, but its text is only typed in the text box it was started in. The app's own dictations are
/// only shown as busy (`appDictating`).
public struct KeyboardFlowMachine: Sendable {
    public private(set) var state: KeyboardFlowState
    public private(set) var message: String?
    public private(set) var snapshot: FlowSnapshot?
    public private(set) var hostID: String?
    /// The dictation this keyboard started (it may type into its text box).
    public private(set) var ownRequestID: UUID?
    /// Results already handed over, so a result read again is never typed twice.
    private var delivered: Set<UUID> = []
    /// The last progress handed over: the poll rereads the snapshot, and only changes are passed on.
    private var lastProgress: KeyboardFlowEffect?
    /// ✓ or ✕ sent, not acted on yet: sent again every `FlowTiming.commandRetryInterval`.
    private var pending: (kind: FlowCommand.Kind, requestID: UUID, sentAt: Date)?
    /// When the app's heartbeat went quiet in the middle of a dictation.
    private var quietSince: Date?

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
                state = .finishing(requestID: id, since: now)
                pending = (.stop, id, now)
                return [.send(.stop(id, at: now))]
            default:
                return []
            }

        case .cancelTapped(let now):
            guard let id = state.requestID else { return [] }
            delivered.insert(id)
            state = snapshot?.hasLiveSession(at: now) == true ? .ready : .noSession
            message = nil
            pending = (.cancel, id, now)
            return [.send(.cancel(id, at: now)), .discardTyped(requestID: id)]

        case .startSessionTapped:
            return [.openApp(FlowURL.startSession)]

        case .tick(let now):
            let effects = timeouts(now: now)
            return effects + retryPending(now: now)
        }
    }

    /// ✓ or ✕ the app hasn't acted on yet (the snapshot still shows the dictation listening, or at all after ✕) is
    /// sent again, so a lost or late command can't leave the microphone recording.
    private mutating func retryPending(now: Date) -> [KeyboardFlowEffect] {
        guard let command = pending else { return [] }
        let shown = snapshot?.dictation?.requestID == command.requestID
        let waiting = command.kind == .stop ? shown && snapshot?.phase == .listening : shown
        guard waiting else {
            pending = nil
            return []
        }

        guard now.timeIntervalSince(command.sentAt) >= FlowTiming.commandRetryInterval else { return [] }
        pending?.sentAt = now
        return [.send(FlowCommand(kind: command.kind, requestID: command.requestID, sentAt: now))]
    }

    private mutating func refresh(now: Date) -> [KeyboardFlowEffect] {
        if state == .needsFullAccess {
            return []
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
                // The app no longer has it and gave no result for it: lost (the app restarted).
                message = "That dictation was lost."
                delivered.insert(id)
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
        delivered.insert(id)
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
            // Cancelled for when the app catches up, so it can't start recording with nobody waiting.
            delivered.insert(id)
            return gaveUp(now: now) + [.send(.cancel(id, at: now))]
        case .ready, .sessionStarting, .appDictating, .paused:
            // Ask once: the app may only have been slow to write its heartbeat.
            state = .checking(since: now)
            return [.send(.ping(at: now))]
        }
    }

    private mutating func gaveUp(now: Date) -> [KeyboardFlowEffect] {
        quietSince = nil
        pending = nil
        message = "The app stopped. Start a session again."
        state = .noSession
        return []
    }

    private mutating func timeouts(now: Date) -> [KeyboardFlowEffect] {
        switch state {
        case .checking, .listening:
            return refresh(now: now)
        case .starting(let id, let since):
            if now.timeIntervalSince(since) >= FlowTiming.startAckTimeout {
                message = "The app didn't answer."
                delivered.insert(id)
                state = snapshot?.hasLiveSession(at: now) == true ? .ready : .noSession
                return [.send(.cancel(id, at: now))]
            }

            return refresh(now: now)
        case .finishing(let id, let since):
            if now.timeIntervalSince(since) >= finishingTimeout(id, now: now) {
                message = "The text didn't arrive in time. It will be in History."
                delivered.insert(id)
                pending = nil
                state = snapshot?.hasLiveSession(at: now) == true ? .ready : .noSession
                // An app still recording it never took ✓: told once more, so the microphone isn't left on.
                let listening = snapshot?.phase == .listening && snapshot?.dictation?.requestID == id
                return listening ? [.send(.stop(id, at: now))] : []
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
