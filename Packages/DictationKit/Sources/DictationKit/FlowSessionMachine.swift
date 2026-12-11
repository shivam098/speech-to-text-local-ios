import Foundation

/// Why a flow session ended.
public enum FlowEndReason: String, Codable, Sendable {
    /// "End session" in the app, or the intent.
    case user
    /// No dictation for the idle timeout.
    case idle
    /// A phone call, Siri or another app took the microphone, and it couldn't be had back.
    case interrupted
    /// The microphone or the model failed.
    case failed
}

public enum FlowEvent: Equatable, Sendable {
    /// Turn the session on (the app's button, a user-invoked link or intent).
    case startSession(now: Date)
    /// The microphone is on for start attempt `attempt` (`FlowEffect.prepareSession`): the session can take dictations.
    case sessionReady(attempt: Int, now: Date)
    /// Start attempt `attempt` couldn't turn the microphone on (no permission, or it didn't start).
    case sessionFailed(attempt: Int, message: String, now: Date)
    case endSession(FlowEndReason, now: Date)
    /// The microphone stopped (a call or Siri took it, or it couldn't be restarted): the dictation being recorded is
    /// finished with what was heard, and none starts until `resumed`.
    case paused(reason: String, now: Date)
    /// The microphone is back.
    case resumed(now: Date)
    case command(FlowCommand, from: DictationOwner, now: Date)
    /// The keyboard's mic opened the app (`FlowURL.keyboardDictation`, its `KeyboardLaunch`): this keyboard start runs
    /// at once with the session on; otherwise the session is turned on (or its microphone tried again) and it runs
    /// as soon as the session is ready, or gets a failed result saying why not.
    case keyboardLaunch(FlowCommand, now: Date)
    case level(Float, now: Date)
    case progress(requestID: UUID, phrases: [String], partial: String, now: Date)
    /// The recorder is done with a dictation (text, nothing, or a failure).
    case finished(DictationResult, now: Date)
    case modelLoaded(label: String, language: SpeechLanguage)
    case status(String?)
    /// Every `FlowTiming.heartbeatInterval` (and when the settings change): heartbeat, idle timeout, max length.
    case tick(now: Date)
}

/// What the app must do after an event.
public enum FlowEffect: Equatable, Sendable {
    /// Turn the audio session and the microphone on, load the model (then send `sessionReady` or `sessionFailed` with
    /// this attempt: only the newest attempt's outcome counts).
    case prepareSession(attempt: Int)
    /// Turn the microphone off (unless the app is still dictating on its own: `needsAudio`).
    case tearDownSession(FlowEndReason)
    case beginRecording(requestID: UUID, language: SpeechLanguage)
    /// Stop recording and transcribe (then send `finished`).
    case finishRecording(requestID: UUID)
    case cancelRecording(requestID: UUID)
    /// Load the language's model before the next dictation needs it.
    case switchLanguage(SpeechLanguage)
    /// A dictation ended: keep it in History (if on), tell the app's own screens.
    case deliver(DictationResult, owner: DictationOwner)
    case acknowledged(requestID: UUID, delivery: FlowCommand.Delivery)
    /// Write the snapshot, then post this signal.
    case publish(FlowSignal)
}

/// The flow session as the app runs it, without any I/O: events in, effects out, the snapshot for the keyboard as
/// state. One dictation at a time. The session transcribes only between the keyboard's start and stop (or the app's
/// own); the microphone stays on in between so the app keeps running in the background, and turns off after
/// `idleTimeout` without a dictation.
public struct FlowSessionMachine: Sendable {
    public struct Session: Equatable, Sendable {
        public let id: UUID
        public let startedAt: Date
        public var ready: Bool
        /// Why the microphone is paused (`FlowPhase.paused`), nil while it runs.
        public var pausedReason: String? = nil
        /// The start attempt turning the microphone on (`FlowEffect.prepareSession`); nil once it's on, failed, or
        /// the session was ended meanwhile.
        public var preparing: Int? = nil
        /// Why the microphone couldn't be turned on again while a dictation was being finished: the session ends with
        /// it once that dictation is delivered.
        public var failure: String? = nil
    }

    /// A start attempt that couldn't turn the microphone on.
    public struct StartFailure: Equatable, Sendable {
        public let attempt: Int
        public let message: String
    }

    public struct Active: Equatable, Sendable {
        public var progress: DictationProgress
        public var stopping: Bool
        public var owner: DictationOwner { progress.owner }
    }

    /// A keyboard's launch waiting for the session to be ready (`FlowEvent.keyboardLaunch`).
    public struct PendingLaunch: Equatable, Sendable {
        public let command: FlowCommand
        public let since: Date
        public var requestID: UUID? { command.requestID }
    }

    /// The most keyboard results kept for the keyboards at once.
    static let maxKeptResults = 10
    static let maxReceipts = 16

    public private(set) var session: Session?
    public private(set) var active: Active?
    public private(set) var language: SpeechLanguage
    public private(set) var modelLabel: String
    public var engineName: String
    /// The last dictation's result, whoever started it (the app's own screens wait for theirs here).
    public private(set) var lastResult: DictationResult?
    /// The keyboard's results, for the snapshot (`FlowSnapshot.results`).
    public private(set) var keyboardResults: [DictationResult] = []
    /// The keyboards' latest commands read (`FlowSnapshot.receipts`).
    private var receipts: [FlowReceipt] = []
    public private(set) var lastActivity: Date
    public private(set) var heartbeat: Date
    public private(set) var message: String?
    /// The session ends once the dictation being finished is delivered.
    public private(set) var endAfterDictation: FlowEndReason?
    /// Start attempts so far (each `prepareSession` carries its number).
    public private(set) var attempts = 0
    /// The newest start attempt that failed ("Start dictation session" waits for its own attempt, or a newer one).
    public private(set) var startFailure: StartFailure?
    /// The keyboard's dictation that starts once the session is ready (the keyboard opened the app for it).
    public private(set) var pendingLaunch: PendingLaunch?
    public var idleTimeout: TimeInterval
    public var maxDictation: TimeInterval

    public init(
        language: SpeechLanguage,
        modelLabel: String = "",
        engineName: String = "",
        idleTimeout: TimeInterval = 5 * 60,
        maxDictation: TimeInterval = 600,
        now: Date
    ) {
        self.language = language
        self.modelLabel = modelLabel
        self.engineName = engineName
        self.idleTimeout = idleTimeout
        self.maxDictation = maxDictation
        lastActivity = now
        heartbeat = now
    }

    /// As the keyboard sees it: without a session it's off, even while the app dictates on its own.
    public var phase: FlowPhase {
        guard let session else { return .off }
        guard session.ready else { return .starting }
        guard let active else {
            if session.pausedReason != nil {
                return .paused
            }

            // Started again after it was ending or paused: not ready until the microphone is on again.
            return session.preparing == nil ? .ready : .starting
        }

        return active.stopping ? .transcribing : .listening
    }

    /// The microphone has to be on: a session that isn't ending, or a dictation still listening. A dictation being
    /// written needs no microphone once its audio is in (the app waits for its last words: `FlowController`).
    public var needsAudio: Bool {
        if let active, !active.stopping {
            return true
        }

        return session != nil && endAfterDictation == nil
    }

    /// When an idle session ends.
    public var expiresAt: Date? {
        guard session != nil, active == nil else { return nil }
        return lastActivity.addingTimeInterval(idleTimeout)
    }

    public var snapshot: FlowSnapshot {
        FlowSnapshot(
            sessionID: session?.id,
            phase: phase,
            heartbeat: heartbeat,
            sessionStartedAt: session?.startedAt,
            expiresAt: expiresAt,
            language: language,
            modelLabel: modelLabel,
            engineName: engineName,
            dictation: active?.progress,
            results: keyboardResults,
            message: session?.failure ?? session?.pausedReason ?? message,
            receipts: receipts)
    }

    public mutating func handle(_ event: FlowEvent) -> [FlowEffect] {
        switch event {
        case .startSession(let now):
            heartbeat = now
            lastActivity = now
            if let session {
                guard endAfterDictation != nil || session.pausedReason != nil else { return [.publish(.state)] }
                // Started again while it was ending (the microphone may be off already) or paused: the microphone is
                // turned on again, by a new attempt (an older attempt's outcome no longer counts).
                attempts += 1
                endAfterDictation = nil
                message = nil
                self.session?.failure = nil
                self.session?.preparing = attempts
                return [.prepareSession(attempt: attempts), .publish(.state)]
            }

            attempts += 1
            session = Session(id: UUID(), startedAt: now, ready: false, preparing: attempts)
            message = nil
            return [.prepareSession(attempt: attempts), .publish(.state)]

        case .sessionReady(let attempt, let now):
            guard session?.preparing == attempt else { return [] }
            session?.preparing = nil
            session?.ready = true
            session?.pausedReason = nil
            heartbeat = now
            lastActivity = now
            message = nil
            guard let launch = pendingLaunch else { return [.publish(.state)] }
            // The dictation the keyboard opened the app for starts now, as if its mic key had just been tapped.
            pendingLaunch = nil
            return start(launch.command, from: .keyboard, now: now)

        case .sessionFailed(let attempt, let text, let now):
            guard session?.preparing == attempt else { return [] }
            session?.preparing = nil
            heartbeat = now
            startFailure = StartFailure(attempt: attempt, message: text)
            let launch = rejectPendingLaunch(error: text, now: now)
            if let active, active.owner == .keyboard {
                // Started again while a dictation was being finished, and the microphone can't be had back: that
                // dictation's audio is in, so it's still written and delivered; then the session ends with this.
                session?.failure = text
                endAfterDictation = .failed
                if active.stopping {
                    return launch + [.publish(.state)]
                }

                self.active?.stopping = true
                lastActivity = now
                return launch + [.finishRecording(requestID: active.progress.requestID), .publish(.state)]
            }

            message = text
            return launch + end(.failed, now: now)

        case .endSession(let reason, let now):
            guard session != nil else { return [] }
            heartbeat = now
            // A start attempt still turning the microphone on no longer counts.
            session?.preparing = nil
            if let active, active.owner == .keyboard {
                // Whatever was said is still transcribed and kept; then the session ends. The microphone goes off as
                // soon as the dictation's audio is in (`needsAudio`), before the text is written.
                endAfterDictation = endAfterDictation ?? reason
                if active.stopping {
                    return [.publish(.state)]
                }

                self.active?.stopping = true
                return [.finishRecording(requestID: active.progress.requestID), .publish(.state)]
            }

            return end(reason, now: now)

        case .paused(let reason, let now):
            heartbeat = now
            var effects: [FlowEffect] = []
            if let active, !active.stopping {
                // What was said until the microphone stopped is still written and kept.
                self.active?.stopping = true
                lastActivity = now
                effects.append(.finishRecording(requestID: active.progress.requestID))
            }

            guard session != nil else { return effects }
            session?.pausedReason = reason
            return effects + [.publish(.state)]

        case .resumed(let now):
            guard session?.pausedReason != nil else { return [] }
            session?.pausedReason = nil
            heartbeat = now
            return [.publish(.state)]

        case .command(let command, let owner, let now):
            return handle(command, from: owner, now: now)

        case .keyboardLaunch(let command, let now):
            return launch(command, now: now)

        case .level(let level, let now):
            guard active != nil, active?.stopping == false else { return [] }
            active?.progress.level = level
            heartbeat = now
            return session == nil ? [] : [.publish(.level)]

        case .progress(let requestID, let phrases, let partial, let now):
            guard active?.progress.requestID == requestID else { return [] }
            if active?.progress.phrases == phrases && active?.progress.partial == partial {
                return []
            }

            active?.progress.phrases = phrases
            active?.progress.partial = partial
            heartbeat = now
            return session == nil ? [] : [.publish(.partial)]

        case .finished(let result, let now):
            guard let active, active.progress.requestID == result.requestID else { return [] }
            self.active = nil
            keep(result, owner: active.owner)
            lastActivity = now
            heartbeat = now
            var effects: [FlowEffect] = [.deliver(result, owner: active.owner), .publish(.result)]
            if let reason = endAfterDictation {
                effects += end(reason, now: now)
            }

            return effects

        case .modelLoaded(let label, let loadedLanguage):
            guard loadedLanguage == language else { return [] }
            modelLabel = label
            return session == nil ? [] : [.publish(.state)]

        case .status(let text):
            guard message != text else { return [] }
            message = text
            return session == nil ? [] : [.publish(.state)]

        case .tick(let now):
            heartbeat = now
            var effects: [FlowEffect] = []
            let kept = keyboardResults.count
            keyboardResults.removeAll { now.timeIntervalSince($0.finishedAt) >= FlowTiming.offerTimeout }
            if keyboardResults.count != kept && session == nil {
                effects.append(.publish(.state))
            }

            if let launch = pendingLaunch, now.timeIntervalSince(launch.since) >= FlowTiming.launchStartTimeout {
                // The microphone never came (its permission is still being asked, say): the keyboard is told.
                effects += rejectPendingLaunch(error: "The microphone didn't start in time.", now: now)
            }

            if let active, !active.stopping, now.timeIntervalSince(active.progress.startedAt) >= maxDictation {
                // The longest dictation: finished and typed, so the mic can't stay on by mistake.
                self.active?.stopping = true
                effects += [.finishRecording(requestID: active.progress.requestID), .publish(.state)]
            }

            if let expiresAt, now >= expiresAt {
                return effects + end(.idle, now: now)
            }

            if session != nil && effects.isEmpty {
                // The snapshot is written with it (results that got too old are gone from it).
                effects.append(.publish(.heartbeat))
            }

            return effects
        }
    }

    private mutating func handle(_ command: FlowCommand, from owner: DictationOwner, now: Date) -> [FlowEffect] {
        heartbeat = now
        if owner == .keyboard, command.kind != .ping, command.kind != .ack {
            // Proof the command was read, published with whatever it did (each of these publishes).
            receipts.append(FlowReceipt(command.kind, command.requestID ?? command.id))
            if receipts.count > Self.maxReceipts {
                receipts.removeFirst(receipts.count - Self.maxReceipts)
            }
        }

        switch command.kind {
        case .ping:
            return [.publish(.heartbeat)]

        case .setLanguage:
            guard let wanted = command.language, wanted != language else { return [.publish(.state)] }
            language = wanted
            return [.switchLanguage(wanted), .publish(.state)]

        case .start:
            return start(command, from: owner, now: now)

        case .stop:
            guard let requestID = command.requestID else { return [.publish(.state)] }
            if pendingLaunch?.requestID == requestID {
                // ✓ before the microphone was on: nothing was heard.
                pendingLaunch = nil
                return reject(requestID, outcome: .empty, error: nil, owner: .keyboard, now: now)
            }

            // A keyboard can only stop its own dictations; the app can stop any.
            if let active, active.progress.requestID == requestID, owner == .app || active.owner == .keyboard {
                if active.stopping {
                    return [.publish(.state)]
                }

                self.active?.stopping = true
                lastActivity = now
                return [.finishRecording(requestID: requestID), .publish(.state)]
            }

            // Already finished: the result is in the snapshot; say so again.
            return keyboardResults.contains { $0.requestID == requestID } ? [.publish(.result)] : [.publish(.state)]

        case .cancel:
            if let requestID = command.requestID, pendingLaunch?.requestID == requestID {
                pendingLaunch = nil
                return reject(requestID, outcome: .cancelled, error: nil, owner: .keyboard, now: now)
            }

            guard let requestID = command.requestID, let active, active.progress.requestID == requestID,
                  owner == .app || active.owner == .keyboard else {
                return [.publish(.state)]
            }

            self.active = nil
            lastActivity = now
            let result = DictationResult(
                requestID: requestID, outcome: .cancelled, hostID: active.progress.hostID, finishedAt: now,
                duration: now.timeIntervalSince(active.progress.startedAt))
            keep(result, owner: active.owner)
            var effects: [FlowEffect] = [.cancelRecording(requestID: requestID), .publish(.result)]
            if let reason = endAfterDictation {
                effects += end(reason, now: now)
            }

            return effects

        case .ack:
            guard let requestID = command.requestID, let delivery = command.delivery else { return [] }
            var effects: [FlowEffect] = [.acknowledged(requestID: requestID, delivery: delivery)]
            // Typed or thrown away: no keyboard is offered it again. Kept in History instead: still offered to a
            // keyboard (one started later may type it) until it's too old.
            if delivery == .inserted || delivery == .discarded, keyboardResults.contains(where: { $0.requestID == requestID }) {
                keyboardResults.removeAll { $0.requestID == requestID }
                effects.append(.publish(.state))
            }

            return effects
        }
    }

    /// A dictation starts, if it can: one at a time, and the keyboard's only with the session ready.
    private mutating func start(_ command: FlowCommand, from owner: DictationOwner, now: Date) -> [FlowEffect] {
        guard let requestID = command.requestID else { return [.publish(.state)] }
        if active?.progress.requestID == requestID {
            // Sent again (the keyboard's retry): it's already recording.
            return [.publish(.state)]
        }

        if owner == .keyboard && (session == nil || session?.ready == false || session?.preparing != nil) {
            let error = session == nil ? nil : "The session is still starting."
            return reject(
                requestID, outcome: session == nil ? .noSession : .failed, error: error, owner: owner, now: now)
        }

        if let reason = session?.pausedReason {
            return reject(requestID, outcome: .failed, error: reason, owner: owner, now: now)
        }

        if let active {
            let error = active.stopping
                ? "Still writing the last dictation."
                : active.owner == .app ? "Already dictating in the app." : "Already dictating."
            return reject(requestID, outcome: .failed, error: error, owner: owner, now: now)
        }

        var effects: [FlowEffect] = []
        if let wanted = command.language, wanted != language {
            language = wanted
            effects.append(.switchLanguage(wanted))
        }

        active = Active(
            progress: DictationProgress(
                requestID: requestID, hostID: command.hostID, language: language, startedAt: now, owner: owner),
            stopping: false)
        lastActivity = now
        effects.append(.beginRecording(requestID: requestID, language: language))
        if session != nil {
            effects.append(.publish(.state))
        }

        return effects
    }

    /// The keyboard opened the app to dictate (`FlowEvent.keyboardLaunch`). The same link again changes nothing.
    private mutating func launch(_ command: FlowCommand, now: Date) -> [FlowEffect] {
        guard command.kind == .start, let requestID = command.requestID else { return [] }
        heartbeat = now
        if active?.progress.requestID == requestID || pendingLaunch?.requestID == requestID
            || keyboardResults.contains(where: { $0.requestID == requestID }) {
            return [.publish(.state)]
        }

        if let session, session.ready, session.preparing == nil, session.pausedReason == nil, active == nil {
            return handle(command, from: .keyboard, now: now)
        }

        // Read: its keyboard knows the app has it while the microphone turns on.
        receipts.append(FlowReceipt(.start, requestID))
        if receipts.count > Self.maxReceipts {
            receipts.removeFirst(receipts.count - Self.maxReceipts)
        }

        if let active {
            // Never at the cost of the dictation on now (the pad's audio is kept).
            let error = active.stopping
                ? "Still writing the last dictation."
                : active.owner == .app ? "Already dictating in the app." : "Already dictating."
            return reject(requestID, outcome: .failed, error: error, owner: .keyboard, now: now)
        }

        // A newer launch replaces one still waiting (its keyboard was put away, then the mic tapped again).
        var effects: [FlowEffect] = []
        if let older = pendingLaunch?.requestID {
            pendingLaunch = nil
            effects += reject(older, outcome: .cancelled, error: nil, owner: .keyboard, now: now)
        }

        pendingLaunch = PendingLaunch(command: command, since: now)
        // Turned on, or its microphone tried again (paused); one already starting is waited for.
        return effects + handle(.startSession(now: now))
    }

    /// The keyboard's launch won't start (the microphone didn't, or the session ended): its keyboard gets the reason.
    private mutating func rejectPendingLaunch(error: String, now: Date) -> [FlowEffect] {
        guard let requestID = pendingLaunch?.requestID else { return [] }
        pendingLaunch = nil
        return reject(requestID, outcome: .failed, error: error, owner: .keyboard, now: now)
    }

    /// The app started again (it was closed, or it crashed): the keyboard results its last snapshot (`previous`) still
    /// had are kept for the keyboards again, unless a keyboard settled them meanwhile (`settled`: typed or dismissed)
    /// or they're too old to offer. With History off, they're nowhere else. Nothing else is restored: no session, no
    /// dictation, no `lastResult` (the app's own screens start afresh).
    public mutating func restoreResults(from previous: FlowSnapshot?, settled: Set<UUID>, now: Date) {
        guard let previous else { return }
        let restored = previous.results.filter { result in
            !settled.contains(result.requestID) && now.timeIntervalSince(result.finishedAt) < FlowTiming.offerTimeout
                && !keyboardResults.contains { $0.requestID == result.requestID }
        }

        keyboardResults = Array((restored + keyboardResults).suffix(Self.maxKeptResults))
    }

    /// Notes a dictation's result: the app's screens wait for `lastResult`, the keyboards read theirs from the snapshot.
    private mutating func keep(_ result: DictationResult, owner: DictationOwner) {
        lastResult = result
        guard owner == .keyboard else { return }
        keyboardResults.removeAll { $0.requestID == result.requestID }
        keyboardResults.append(result)
        if keyboardResults.count > Self.maxKeptResults {
            keyboardResults.removeFirst(keyboardResults.count - Self.maxKeptResults)
        }
    }

    private mutating func reject(
        _ requestID: UUID,
        outcome: DictationResult.Outcome,
        error: String?,
        owner: DictationOwner,
        now: Date
    ) -> [FlowEffect] {
        keep(DictationResult(requestID: requestID, outcome: outcome, error: error, finishedAt: now), owner: owner)
        return [.publish(.result)]
    }

    /// Never with a keyboard dictation on: its audio is in, so it's finished and delivered first (`endAfterDictation`).
    /// The app's own dictation goes on without the session.
    private mutating func end(_ reason: FlowEndReason, now: Date) -> [FlowEffect] {
        let launch = rejectPendingLaunch(error: "The session ended before the microphone was on.", now: now)
        let failure = session?.failure
        session = nil
        endAfterDictation = nil
        lastActivity = now
        message = reason == .failed ? failure ?? message : nil
        return launch + [.tearDownSession(reason), .publish(.state)]
    }
}
