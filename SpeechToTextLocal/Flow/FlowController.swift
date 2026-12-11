import AVFoundation
import DictationKit
import Foundation
import SwiftUI
import ThumbFreeCore

/// How the keyboard used the last result.
struct DeliveryNote: Equatable {
    let requestID: UUID
    let delivery: FlowCommand.Delivery
    let at: Date
}

/// A dictation the app runs itself: the dictation pad's, or "Dictate to clipboard".
struct AppDictation: Equatable {
    let requestID: UUID
    let source: String
}

/// The keyboard's dictation the app was opened for, as its listening screen shows it.
enum KeyboardLaunchState: Equatable {
    /// The microphone is turning on (its permission may be being asked).
    case starting
    case listening(DictationProgress)
    /// Stopped with ✓: the text is being written.
    case writing
    /// Over, with its result not yet typed or dismissed by the keyboard (or why it couldn't start).
    case finished(DictationResult)
    /// Over, and the keyboard is done with it.
    case done
}

/// How "Start dictation session" (the intent) went.
enum SessionStartOutcome: Equatable {
    case ready
    /// It's still turning on (waiting for the microphone permission, say).
    case stillStarting
    case failed(String)
}

/// How the "Dictation session" control's start went.
enum ControlStartOutcome: Equatable {
    case ready
    case stillStarting
    /// The microphone permission hasn't been asked yet: only the app on screen can ask it.
    case needsForeground
    case failed(String)
}

/// How "End dictation session" (the intent) left things.
enum SessionEndOutcome: Equatable {
    case noSession
    /// Ended; the microphone is off.
    case ended
    /// The microphone is off; the last dictation is still being written, then the session ends.
    case writingLastDictation
    /// Ended, but the microphone stays on for a dictation in the app (the dictation pad).
    case micInUseByApp
    /// Started again (by the keyboard, the app or the Action button) while it was ending: the session is on.
    case startedAgain
    /// There was a newer Start request, but no verified running session.
    case restartRequested
    /// Ended, but the microphone hadn't gone off when last checked (it's checked, never assumed).
    case micStillOn
}

/// The flow session in the app: runs `FlowSessionMachine` with the real microphone, models, App Group mailbox and
/// Darwin notifications. While a session is on, the audio session keeps the app running in the background (as a voice
/// recorder does), and only the audio between the keyboard's start and stop is transcribed.
@MainActor
final class FlowController: ObservableObject {
    static let shared = FlowController()

    /// The session as the keyboard sees it (updated after every event).
    @Published private(set) var state: FlowSnapshot
    @Published private(set) var settings: FlowSettings
    @Published private(set) var activeOwner: DictationOwner?
    @Published private(set) var micPermission: AVAudioApplication.recordPermission
    /// Bumped when History changes.
    @Published private(set) var historyRevision = 0
    @Published private(set) var lastEnd: FlowEndReason?
    @Published private(set) var lastDelivery: DeliveryNote?
    @Published private(set) var loadedModelID: String?
    @Published private(set) var modelError: String?
    /// A link the app was opened with, for the screens to show (setup, History, Dictate to clipboard, the keyboard's
    /// dictation).
    @Published var pendingRoute: FlowURL.Route?
    /// The keyboard's dictation the app was opened for (its mic with no session on): the listening screen follows it.
    @Published private(set) var keyboardLaunch: KeyboardLaunch?
    /// The app's own dictation in progress (the pad, the clipboard), so its screen can follow its words.
    @Published private(set) var appDictation: AppDictation?
    /// The last "Dictate to clipboard" result, for its screen.
    @Published private(set) var clipboardResult: DictationResult?
    /// The microphone is on: what the session card shows, as it is (not as the session's phase suggests).
    @Published private(set) var micActive = false
    /// The session ends once the dictation being written is done (the microphone is already off).
    @Published private(set) var isEnding = false

    let engine: SpeechEngine
    let host: EngineHost
    let settingsStore: SettingsStore
    let history: HistoryStore
    let mailbox: FlowMailbox
    private var machine: FlowSessionMachine
    private let audio = AudioPipeline()
    private var recorder: DictationRecorder?
    private var appSources: [UUID: String] = [:]
    private var waiters: [UUID: CheckedContinuation<DictationResult, Never>] = [:]
    private var observation: DarwinNotifier.Observation?
    private var timer: Timer?
    private var preload: Task<Void, Never>?
    private var preloading: SpeechModelInfo?
    private var clipboardTask: Task<DictationResult, Never>?
    /// Dictations stopped whose last words are still on their way from the microphone.
    private var collectingFinalAudio: Set<UUID> = []
    /// Waiting for `collectingFinalAudio` to be empty.
    private var finalAudioWaiters: [CheckedContinuation<Void, Never>] = []
    private(set) var isAppActive = true
    /// How long after losing the microphone it's tried again.
    var inputRetryDelay: TimeInterval = 1
    /// Each interruption event (a call, Siri, a lost input) is numbered: a retry scheduled by one is dropped once a
    /// newer one came. While an interruption is on (`began` without its `ended`), only its end resumes the microphone.
    private var interruptionEvent = 0
    private var interruptionActive = false
    private let paths: FlowPaths
    /// The Live Activity: on while a session is (or the microphone is), so the control can record from the background.
    let liveActivity: LiveActivityPresenting
    private let reloadControls: () -> Void
    /// What the Live Activity, the control and `status.json` show now.
    private(set) var lastStatus: DictationStatus?
    /// The session a Live Activity was last started for: one dismissed by the user is shown again only by the control
    /// or with the app on screen (iOS refuses other starts from the background).
    private var liveActivitySession: UUID?
    /// The session whose microphone the control turned on: as long as it's on, its microphone opens (and opens again,
    /// after a call or a route change) only while the Live Activity shows, as iOS requires of an audio-recording
    /// intent. Started again by the app, it's an ordinary session.
    private var controlSession: UUID?

    static let micOffMessage = "Microphone access is off. Turn it on in Settings › ThumbFree."
    static let noLiveActivity = "The session's Live Activity isn't on screen."
    static let noLiveActivityMessage = "The session's Live Activity isn't on screen, so the session didn't start."
    static let noLiveActivityToResumeMessage =
        "The session's Live Activity isn't on screen, so the session ended instead of turning the microphone back on."

    init(
        engine: SpeechEngine = SpeechEngines.make(),
        settingsStore: SettingsStore = .shared,
        paths: FlowPaths = .shared,
        liveActivity: LiveActivityPresenting? = nil,
        reloadControls: @escaping () -> Void = DictationControls.reload
    ) {
        self.engine = engine
        self.paths = paths
        self.liveActivity = liveActivity ?? LiveActivities.make()
        self.reloadControls = reloadControls
        let host = EngineHost(engine: engine)
        self.host = host
        self.settingsStore = settingsStore
        history = HistoryStore(url: paths.history)
        mailbox = FlowMailbox(paths: paths)
        var restoresResults = true
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "ResetState") {
            settingsStore.reset()
            HistoryStore(url: paths.history).clear()
            restoresResults = false
        }

        if let file = UserDefaults.standard.string(forKey: "DebugAudioFile") {
            settingsStore.debugAudioFile = file
        }
        #endif

        // Dictations over 30 days old leave the file, not just the list (the keyboard reads it as it is).
        history.prune()

        let settings = settingsStore.load()
        self.settings = settings
        machine = FlowSessionMachine(
            language: settings.language, engineName: engine.name, idleTimeout: settings.sessionIdleSeconds,
            maxDictation: settings.maxDictation, now: Date())
        // Restore only the outstanding keyboard results before publishing the new, off-session snapshot.
        if restoresResults {
            machine.restoreResults(from: mailbox.readSnapshot(), settled: settingsStore.handledResults(), now: Date())
        }

        state = machine.snapshot
        micPermission = AVAudioApplication.shared.recordPermission
        audio.tap.onLevel = { [weak self] level in
            MainActor.assumeIsolated { self?.levelChanged(level) }
        }

        audio.onInterruption = { [weak self] in self?.interrupted($0) }
        audio.inputBlocked = { [weak self] in self?.controlInputBlocked() }
        // Commands left from before the app started are stale: their keyboard has given up.
        mailbox.clearInbox()
        publish(.state)
        // A Live Activity left from before (the app was killed with a session on) shows a session that's gone.
        self.liveActivity.endLeftovers()
        syncStatus()
        observation = DarwinNotifier.shared.observe(FlowSignal.keyboardToApp) { [weak self] _ in
            MainActor.assumeIsolated { self?.drainInbox() }
        }

        timer = Timer.scheduledTimer(withTimeInterval: FlowTiming.heartbeatInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        // Its wake-ups may line up with the system's.
        timer?.tolerance = FlowTiming.heartbeatInterval / 4

        // The earliest word that the app is leaving the screen (before SwiftUI's scene phase): GPU work stops now.
        NotificationCenter.default.addObserver(
            forName: UIApplication.willResignActiveNotification, object: nil, queue: nil
        ) { [gpu = host.gpu] _ in
            gpu.revoke()
        }
    }

    // MARK: What the screens use

    var hasSession: Bool { machine.session != nil }
    var models: [SpeechModelInfo] { engine.models }
    var usesTestAudio: Bool { audio.usesTestAudio }

    func model(for language: SpeechLanguage) -> SpeechModelInfo? {
        SpeechEngines.model(engine, language: language, tier: settings.tier(for: language))
    }

    func startSession() {
        reloadSettings()
        let attempts = machine.attempts
        openSession()
        if machine.attempts != attempts {
            // The app (on screen), a user-invoked link or the Action button opens the microphone, not the control.
            controlSession = nil
        }
    }

    /// Starts the session with the settings as already read.
    private func openSession() {
        lastEnd = nil
        send(.startSession(now: Date()))
    }

    func endSession() {
        send(.endSession(.user, now: Date()))
        stopAudioIfUnneeded()
    }

    /// "Start dictation session" (the intent): opens the session and waits until the
    /// microphone is on, or its start attempt (or a newer one) failed (no microphone permission, say), even while the
    /// session stays to finish a dictation.
    func startSessionAndWait(timeout: TimeInterval = 30) async -> SessionStartOutcome {
        open(FlowURL.startSession)
        return await waitUntilStarted(since: machine.attempts, timeout: timeout)
    }

    /// The "Dictation session" control (Control Center, the Lock Screen, the Action button), with the app perhaps in
    /// the background: shows the Live Activity first (iOS stops an audio-recording intent that records without one,
    /// and lets the app start one from the background only now), then starts the session and waits as
    /// `startSessionAndWait` does. The microphone turns on only while that Live Activity shows; without it, it stays
    /// off (and if it was on, the session ends). `canPrompt`: the app is on screen to ask for the microphone
    /// permission.
    func startSessionFromControl(canPrompt: Bool, timeout: TimeInterval = 30) async -> ControlStartOutcome {
        if AudioPipeline.testAudioURL == nil {
            micPermission = AVAudioApplication.shared.recordPermission
            switch micPermission {
            case .denied:
                return .failed(Self.micOffMessage)
            case .undetermined where !canPrompt:
                return .needsForeground
            default:
                break
            }
        }

        // Settings changed meanwhile (the keyboard's language) are read before the Live Activity is: read after it,
        // with no session yet, the change would end it.
        reloadSettings()
        if !liveActivity.isShowing {
            let now = currentStatus(Date())
            let shown = now.isOn ? now : DictationStatus(
                sessionID: now.sessionID, display: .starting, micOn: now.micOn, sessionStartedAt: now.sessionStartedAt,
                language: now.language, modelLabel: now.modelLabel, updatedAt: now.updatedAt)
            if let failure = startLiveActivity(shown) {
                guard audio.isRunning else { return .failed(failure) }
                return .failed(await turnMicOffForControl(failure))
            }
        }

        openSession()
        if machine.session?.preparing != nil {
            // `prepareSession` runs after this (it's a task): it sees the session as the control's.
            controlSession = machine.session?.id
        }

        liveActivitySession = machine.session?.id ?? liveActivitySession
        switch await waitUntilStarted(since: machine.attempts, timeout: timeout) {
        case .ready: return .ready
        case .stillStarting: return .stillStarting
        case .failed(let message): return .failed(await controlStartFailed(message))
        }
    }

    /// The control's start failed: if the microphone is on (for the app's dictation) without a Live Activity, it's
    /// turned off, the dictation stopped and kept. Says why, and how the microphone is, as checked.
    private func controlStartFailed(_ message: String) async -> String {
        guard audio.isRunning else {
            return message == Self.noLiveActivityMessage ? "\(message) The microphone stayed off." : message
        }

        guard !liveActivity.isShowing else { return "\(message) The microphone is still on." }
        return await turnMicOffForControl(message)
    }

    /// No Live Activity for the control with the microphone on: it goes off (`turnMicOffWithoutLiveActivity`), and
    /// `why` says what was ended for that, and how the microphone is, as checked.
    private func turnMicOffForControl(_ why: String) async -> String {
        let ended = hasSession ? "The session was ended" : "The dictation in the app was stopped and kept"
        let off = await turnMicOffWithoutLiveActivity()
        return off == .micStillOn ? "\(why) The microphone is still on." : "\(why) \(ended), so the microphone is off."
    }

    /// Why the input may not open now: the control's session opens (and opens again) its microphone only with its Live
    /// Activity on screen, shown again if iOS lets the app (on screen, or while the control's intent runs).
    private func controlInputBlocked() -> String? {
        guard let controlSession, machine.session?.id == controlSession, !liveActivity.isShowing else { return nil }
        if startLiveActivity(currentStatus(Date())) == nil, liveActivity.isShowing {
            return nil
        }

        return Self.noLiveActivity
    }

    /// The control turned off, or the Live Activity's End: ends the session as "End dictation session" does. If the
    /// microphone stays on (for the dictation pad), so does a Live Activity (iOS stops the app otherwise); if none can
    /// be shown, the pad's dictation is stopped (and written) so the microphone goes off, and that's what's reported.
    @discardableResult
    func endSessionFromControl() async -> SessionEndOutcome {
        let outcome = await endSessionAndWait()
        guard audio.isRunning, !liveActivity.isShowing, startLiveActivity(currentStatus(Date())) != nil else {
            return outcome
        }

        let off = await turnMicOffWithoutLiveActivity()
        return off == .ended && outcome == .noSession ? .noSession : off
    }

    /// No Live Activity can be shown with the microphone on: the session ends, and the app's dictation is stopped as
    /// its Stop does, not cancelled: what it recorded is still written and kept. Once its audio is in, the microphone
    /// goes off. Says how that left things, as checked.
    private func turnMicOffWithoutLiveActivity() async -> SessionEndOutcome {
        if hasSession {
            _ = await endSessionAndWait()
        }

        stopAppDictation()
        await finalAudioIsIn()
        stopAudioIfUnneeded()
        if audio.isRunning {
            return .micStillOn
        }

        return isEnding ? .writingLastDictation : .ended
    }

    /// Returns once no stopped dictation's last words are still on their way (`finishRecording` turns the microphone
    /// off then, if nothing else needs it).
    private func finalAudioIsIn() async {
        guard !collectingFinalAudio.isEmpty else { return }
        await withCheckedContinuation { finalAudioWaiters.append($0) }
    }

    private func waitUntilStarted(since attempt: Int, timeout: TimeInterval) async -> SessionStartOutcome {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            if let failure = machine.startFailure, failure.attempt >= attempt {
                return .failed(failure.message)
            }

            guard let session = machine.session else {
                return .failed(machine.message ?? "The session ended before the microphone was on.")
            }

            if session.ready && session.preparing == nil && micActive {
                return .ready
            }

            guard Date() < deadline else { return .stillStarting }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    /// "End dictation session" (the intent): ends it, waits for a dictation being spoken to have its last words in
    /// and the microphone to go off, and says how things are left, as checked: a Start meanwhile is reported as one.
    func endSessionAndWait(
        poll: () async -> Void = { try? await Task.sleep(nanoseconds: 50_000_000) }
    ) async -> SessionEndOutcome {
        guard hasSession else { return .noSession }
        let attempt = machine.attempts
        endSession()
        let deadline = Date().addingTimeInterval(2)
        while machine.attempts == attempt, Date() < deadline,
              !collectingFinalAudio.isEmpty || (audio.isRunning && !machine.needsAudio) {
            await poll()
        }

        syncAudioState()
        if machine.attempts != attempt {
            guard let session = machine.session, session.ready, session.preparing == nil, session.pausedReason == nil,
                  !isEnding, micActive else { return .restartRequested }
            return .startedAgain
        }

        if audio.isRunning {
            return machine.needsAudio && machine.active?.owner == .app ? .micInUseByApp : .micStillOn
        }

        return isEnding ? .writingLastDictation : .ended
    }

    func open(_ url: URL) {
        guard let route = FlowURL.route(url) else { return }
        Log.flow.info("opened with \(url.absoluteString, privacy: .public)")
        switch route {
        case .startSession:
            // From a user-invoked link or the Action button: the session screen says to go back.
            pendingRoute = .startSession
            startSession()
        case .endSession:
            endSession()
        case .dictateToClipboard:
            Task { await dictateToClipboard() }
        case .setup, .history:
            pendingRoute = route
        case .keyboardDictation(let requestID):
            startKeyboardDictation(requestID)
        }
    }

    /// The keyboard's mic opened the app (no session was on): the session turns on (the microphone permission is
    /// asked if it hasn't been) and the keyboard's dictation starts listening at once, for the keyboard to carry on
    /// with when the user goes back. Only for the recent `KeyboardLaunch` the keyboard wrote to the App Group under
    /// this ID: a link alone starts nothing.
    func startKeyboardDictation(_ requestID: UUID, now: Date = Date()) {
        guard let launch = settingsStore.keyboardLaunch, launch.requestID == requestID, launch.isFresh(at: now) else {
            Log.flow.error("a keyboard dictation link without its request: ignored")
            return
        }

        keyboardLaunch = launch
        pendingRoute = .keyboardDictation(requestID)
        // Settings changed meanwhile (the keyboard's language, the idle time) count for this session.
        reloadSettings()
        lastEnd = nil
        let attempts = machine.attempts
        send(.keyboardLaunch(launch.command, now: now))
        if machine.attempts != attempts {
            // Turned on with the app on screen, as its Start button does: not the control's session.
            controlSession = nil
        }
    }

    /// The listening screen's Cancel: the keyboard's dictation is thrown away (the session stays on, for the next one).
    func cancelKeyboardLaunch() {
        if let id = keyboardLaunch?.requestID {
            send(.command(.cancel(id), from: .app, now: Date()))
        }

        closeKeyboardLaunch()
    }

    /// The listening screen goes (the dictation goes on, for the keyboard).
    func closeKeyboardLaunch() {
        keyboardLaunch = nil
        if case .keyboardDictation = pendingRoute {
            pendingRoute = nil
        }
    }

    /// How the keyboard's dictation the app was opened for is going, for the listening screen.
    var keyboardLaunchState: KeyboardLaunchState? {
        guard let id = keyboardLaunch?.requestID else { return nil }
        if let result = machine.keyboardResults.last(where: { $0.requestID == id }) {
            return .finished(result)
        }

        if let active = machine.active, active.progress.requestID == id {
            return active.stopping ? .writing : .listening(active.progress)
        }

        if machine.pendingLaunch?.requestID == id {
            return .starting
        }

        // Typed by the keyboard (its result is no longer kept) or ended otherwise.
        return .done
    }

    /// Changes settings: saved at once (only what changed, so the keyboard's language key is never overwritten), and
    /// the session follows.
    func updateSettings(_ change: (inout FlowSettings) -> Void) {
        var new = settings
        change(&new)
        guard new != settings else { return }
        let old = settings
        settingsStore.save(new, changedFrom: old)
        settings = new
        settingsChanged(from: old)
    }

    func reloadSettings() {
        let stored = settingsStore.load()
        guard stored != settings else { return }
        let old = settings
        settings = stored
        settingsChanged(from: old)
    }

    func requestMicPermission() async -> Bool {
        switch AVAudioApplication.shared.recordPermission {
        case .granted:
            micPermission = .granted
            return true
        case .denied:
            micPermission = .denied
            return false
        default:
            let granted = await AVAudioApplication.requestRecordPermission()
            micPermission = AVAudioApplication.shared.recordPermission
            return granted
        }
    }

    func sceneBecameActive() {
        isAppActive = true
        // The GPU is allowed while the app is active (a Hindi + English dictation in the app sets the engine up for it
        // then: `EngineHost.warmUp(allowGPU:)`; coming on screen alone, to start a session, doesn't).
        host.gpu.grant()
        publishState(force: true)
        reloadSettings()
        micPermission = AVAudioApplication.shared.recordPermission
        historyRevision += 1
        drainInbox()
        send(.tick(now: Date()))
        // Back in the app after the keyboard's dictation: its listening screen has done its job.
        switch keyboardLaunchState {
        case .finished(let result) where result.outcome != .failed:
            closeKeyboardLaunch()
        case .done:
            closeKeyboardLaunch()
        default:
            break
        }

        // A session started with the app in the background, whose Live Activity iOS refused or the user dismissed.
        if let status = lastStatus, status.sessionID != nil, !liveActivity.isShowing {
            startLiveActivity(status)
        }
    }

    /// The app is resigning active (leaving the screen, or covered by Control Center or a call): iOS allows no GPU work
    /// in the background, so what runs on the GPU stops and is done again on the CPU (`EngineHost`).
    func sceneWillResignActive() {
        host.gpu.revoke()
    }

    func sceneEnteredBackground() {
        isAppActive = false
        host.gpu.revoke()
        if let active = machine.active, active.owner == .app, !active.stopping {
            // A dictation in the app ends when the app is left: what was said is kept.
            send(.command(.stop(active.progress.requestID), from: .app, now: Date()))
        }

        stopAudioIfUnneeded()
        releaseModelIfIdle()
    }

    /// With no session and nothing to finish, the app in the background lets go of the model (iOS ends apps holding
    /// a lot of memory first).
    private func releaseModelIfIdle() {
        guard !isAppActive, machine.session == nil, machine.active == nil else { return }
        preload?.cancel()
        preload = nil
        preloading = nil
        loadedModelID = nil
        let host = self.host
        Task { await host.unload() }
    }

    // MARK: Dictations in the app (the dictation pad, "Dictate to clipboard")

    /// A dictation in the app, from start to its text: stopped by `stopAppDictation()`, by a pause after speech
    /// (`autoStop`), or at the length limit. Refused while the keyboard is dictating.
    func dictateInApp(source: String, autoStop: Bool) async -> DictationResult {
        let id = UUID()
        if AudioPipeline.testAudioURL == nil, !(await requestMicPermission()) {
            return DictationResult(requestID: id, outcome: .failed, error: Self.micOffMessage, finishedAt: Date())
        }

        appSources[id] = source
        let result = await withCheckedContinuation { continuation in
            waiters[id] = continuation
            send(.command(.start(id, language: settings.language, hostID: nil), from: .app, now: Date()))
            guard machine.active?.progress.requestID == id else {
                // Refused (the keyboard or another of the app's dictations is on), or failed as it started (no audio),
                // which delivered it already: the one running, if any, stays as it is.
                appSources[id] = nil
                guard waiters.removeValue(forKey: id) != nil else { return }
                let refused = machine.lastResult?.requestID == id ? machine.lastResult : nil
                continuation.resume(returning: refused ?? DictationResult(
                    requestID: id, outcome: .failed, error: "Can't dictate right now.", finishedAt: Date()))
                return
            }

            appDictation = AppDictation(requestID: id, source: source)
            if autoStop {
                stopAtPause(id)
            }
        }

        if appDictation?.requestID == id {
            appDictation = nil
        }

        return result
    }

    /// "Dictate to clipboard" (the shortcut, the link): records until a pause after speech, then copies the text.
    /// Asked again while it runs, it waits for the same dictation.
    @discardableResult
    func dictateToClipboard() async -> DictationResult {
        pendingRoute = .dictateToClipboard
        if let running = clipboardTask {
            return await running.value
        }

        clipboardResult = nil
        let task = Task { await self.dictateInApp(source: HistoryStore.sourceClipboard, autoStop: true) }
        clipboardTask = task
        let result = await task.value
        clipboardTask = nil
        if result.outcome == .text {
            UIPasteboard.general.string = result.text
        }

        clipboardResult = result
        return result
    }

    func stopAppDictation() {
        guard let active = machine.active, active.owner == .app, !active.stopping else { return }
        send(.command(.stop(active.progress.requestID), from: .app, now: Date()))
    }

    func cancelAppDictation() {
        guard let active = machine.active, active.owner == .app else { return }
        send(.command(.cancel(active.progress.requestID), from: .app, now: Date()))
    }

    /// "Dictate to clipboard": stops 1.2 s after the speech ends (or after 15 s of nothing said).
    private func stopAtPause(_ id: UUID) {
        Task { [weak self] in
            let started = Date()
            var heard = false
            let vad = EnergyVAD()
            while true {
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard let self, let active = self.machine.active, active.progress.requestID == id, !active.stopping
                else { return }
                guard let recorder = self.recorder, recorder.config.requestID == id else { continue }
                let count = recorder.buffer.count
                let recent = recorder.buffer.samples(from: max(0, count - 16_000 * 4))
                heard = heard || vad.hasSpeech(recent)
                let elapsed = Date().timeIntervalSince(started)
                if (heard && elapsed > 1.5 && vad.trailingSilence(recent) >= 1.2) || (!heard && elapsed > 15) {
                    self.stopAppDictation()
                    return
                }
            }
        }
    }

    // MARK: My words (the Flow tab's and Settings' lists are the same setting)

    /// Adds words or phrases (a comma between them) at the end: written as listed, without repeats (any case), at
    /// most `Vocabulary.maxEntries`. Says whether the list changed.
    @discardableResult
    func addWords(_ text: String) -> Bool {
        let before = settings.vocabulary
        updateSettings { $0.vocabulary = Vocabulary.parse(($0.vocabulary + [text]).joined(separator: "\n")) }
        return settings.vocabulary != before
    }

    func removeWord(_ word: String) {
        updateSettings { $0.vocabulary.removeAll { $0 == word } }
    }

    /// Changes one entry where it is in the list; an empty one removes it.
    func replaceWord(_ word: String, with replacement: String) {
        updateSettings { settings in
            guard let index = settings.vocabulary.firstIndex(of: word) else { return }
            var words = settings.vocabulary
            words[index] = replacement
            settings.vocabulary = Vocabulary.parse(words.joined(separator: "\n"))
        }
    }

    // MARK: History

    func deleteHistory(_ item: HistoryItem) {
        history.delete(item)
        historyRevision += 1
    }

    func clearHistory() {
        history.clear()
        historyRevision += 1
    }

    // MARK: The machine

    @discardableResult
    private func send(_ event: FlowEvent) -> [FlowEffect] {
        let effects = machine.handle(event)
        publishState()

        if activeOwner != machine.active?.owner {
            activeOwner = machine.active?.owner
        }

        for effect in effects {
            apply(effect)
        }

        followPreferredLanguage()
        syncAudioState()
        return effects
    }

    /// The screens follow the session. With the app in the background (nothing on screen) only what they'd show
    /// counts, not the heartbeat or a dictation's level and words: republishing those would redraw the app every 2 s
    /// (10 times a second while dictating) for a session left on. Brought up to date when the app is back.
    private func publishState(force: Bool = false) {
        let snapshot = machine.snapshot
        guard snapshot != state else { return }
        if !force, !isAppActive, Self.shown(snapshot) == Self.shown(state) {
            return
        }

        state = snapshot
    }

    /// A snapshot as the screens show it in the background: no heartbeat, no level, no live words.
    private static func shown(_ snapshot: FlowSnapshot) -> FlowSnapshot {
        var shown = snapshot
        shown.heartbeat = .distantPast
        shown.dictation?.level = 0
        shown.dictation?.phrases = []
        shown.dictation?.partial = ""
        return shown
    }

    private func syncAudioState() {
        let on = audio.isRunning
        if micActive != on {
            micActive = on
        }

        let ending = machine.endAfterDictation != nil
        if isEnding != ending {
            isEnding = ending
        }

        syncStatus()
    }

    private func currentStatus(_ now: Date) -> DictationStatus {
        DictationStatus(snapshot: machine.snapshot, micOn: micActive, ending: isEnding, now: now)
    }

    /// The Live Activity, the control and `status.json` follow the session and the microphone as they are: changed
    /// only when what they show does (never on a clock: the Live Activity's times are the system's own timers), and
    /// `status.json` renewed by the heartbeat while a session (or the microphone) is on, often enough that the control
    /// never takes it for stale (`DictationStatus.renewAfter`).
    private func syncStatus(heartbeat: Bool = false) {
        let now = Date()
        let status = currentStatus(now)
        let previous = lastStatus
        let changed = !status.showsSame(as: previous)
        let wasStale = previous?.isStale(at: now) ?? false
        let renew = heartbeat && (status.sessionID != nil || status.micOn)
            && now.timeIntervalSince(previous?.updatedAt ?? .distantPast) >= DictationStatus.renewAfter
        guard changed || renew else { return }
        do {
            try status.write(to: paths)
        } catch {
            Log.flow.error("couldn't write the status: \(error.localizedDescription, privacy: .public)")
        }

        lastStatus = status
        if changed {
            showInLiveActivity(status)
        }

        if changed && (previous?.display != status.display || previous?.isOn != status.isOn) || wasStale {
            reloadControls()
        }
    }

    private func showInLiveActivity(_ status: DictationStatus) {
        if liveActivity.isShowing {
            if status.sessionID == nil && !status.micOn {
                liveActivity.end(status)
                liveActivitySession = nil
            } else {
                liveActivity.update(status, staleDate: liveActivityStaleDate())
            }
        } else if let session = status.sessionID, session != liveActivitySession || isAppActive {
            startLiveActivity(status)
        }
    }

    /// Shows the Live Activity (or updates the one showing); says why not if it can't.
    @discardableResult
    private func startLiveActivity(_ status: DictationStatus) -> String? {
        liveActivitySession = status.sessionID ?? machine.session?.id
        do {
            try liveActivity.start(status, staleDate: liveActivityStaleDate())
            return nil
        } catch {
            Log.flow.error("no Live Activity: \(error.localizedDescription, privacy: .public)")
            return error.localizedDescription
        }
    }

    /// When the Live Activity shows it may be out of date: after the session would have ended, if the app no longer
    /// updates it (it was killed).
    private func liveActivityStaleDate() -> Date {
        if let expiresAt = machine.expiresAt {
            return expiresAt.addingTimeInterval(30)
        }

        return Date().addingTimeInterval(machine.maxDictation + machine.idleTimeout + 60)
    }

    /// Turns the microphone off once nothing needs it: no session (or one that's ending), no dictation listening, and
    /// no stopped dictation's last words still on their way.
    private func stopAudioIfUnneeded() {
        if !machine.needsAudio && collectingFinalAudio.isEmpty {
            audio.stop()
        }

        syncAudioState()
    }

    private func apply(_ effect: FlowEffect) {
        switch effect {
        case .prepareSession(let attempt):
            Task { await prepareSession(attempt) }
        case .tearDownSession(let reason):
            tearDown(reason)
        case .beginRecording(let requestID, let language):
            beginRecording(requestID, language)
        case .finishRecording(let requestID):
            finishRecording(requestID)
        case .cancelRecording(let requestID):
            cancelRecording(requestID)
        case .switchLanguage(let language):
            languageSwitched(language)
        case .deliver(let result, let owner):
            deliver(result, owner)
        case .acknowledged(let requestID, let delivery):
            Log.flow.info("keyboard: \(delivery.rawValue, privacy: .public)")
            lastDelivery = DeliveryNote(requestID: requestID, delivery: delivery, at: Date())
        case .publish(let signal):
            publish(signal)
        }
    }

    private func publish(_ signal: FlowSignal) {
        do {
            try mailbox.writeSnapshot(machine.snapshot)
        } catch {
            Log.flow.error("couldn't write the snapshot: \(error.localizedDescription, privacy: .public)")
        }

        DarwinNotifier.shared.post(signal)
    }

    /// Every `FlowTiming.heartbeatInterval`: the heartbeat, the idle timeout (the session ends by itself after the
    /// chosen time without a dictation) and the longest dictation.
    func tick(now: Date = Date()) {
        drainInbox()
        send(.tick(now: now))
        syncStatus(heartbeat: true)
    }

    func drainInbox() {
        for var command in mailbox.receive() {
            if command.kind == .start || command.kind == .setLanguage {
                reloadSettings()
            }
            if command.kind == .setLanguage {
                // The keyboard saves its choice before sending. Receipt an older queued command without letting it
                // overwrite a newer choice from another keyboard or from the app.
                command.language = settings.language
            }

            Log.flow.info("keyboard → \(command.kind.rawValue, privacy: .public)")
            send(.command(command, from: .keyboard, now: Date()))
        }
    }

    private func levelChanged(_ level: Float) {
        guard let active = machine.active, !active.stopping else { return }
        send(.level(level, now: Date()))
    }

    /// Start attempt `attempt`: the microphone on, then the model. An attempt the session no longer waits for (it was
    /// ended, or started again, while the permission was asked) does nothing.
    private func prepareSession(_ attempt: Int) async {
        if AudioPipeline.testAudioURL == nil, !(await requestMicPermission()) {
            send(.sessionFailed(attempt: attempt, message: Self.micOffMessage, now: Date()))
            return
        }

        guard machine.session?.preparing == attempt else { return }
        // Checked even with the input already on (for the app's dictation): it's the session's microphone now.
        if controlInputBlocked() != nil {
            send(.sessionFailed(attempt: attempt, message: Self.noLiveActivityMessage, now: Date()))
            return
        }

        do {
            try audio.start()
        } catch AudioInputError.notAllowed {
            send(.sessionFailed(attempt: attempt, message: Self.noLiveActivityMessage, now: Date()))
            return
        } catch {
            Log.audio.error("audio didn't start: \(error.localizedDescription, privacy: .public)")
            send(.sessionFailed(
                attempt: attempt, message: "The microphone didn't start: \(error.localizedDescription)", now: Date()))
            return
        }

        // The microphone is ours again: whatever interruption held it is over.
        interruptionActive = false
        send(.sessionReady(attempt: attempt, now: Date()))
        preloadModel()
    }

    /// Loads the session language's model before a dictation needs it, on the CPU (a session's dictations run with
    /// the app in the background). A newer preload replaces one still running.
    private func preloadModel() {
        guard let model = model(for: machine.language) else { return }
        let host = self.host
        preload?.cancel()
        preloading = model
        modelError = nil
        if loadedModelID != model.id {
            send(.status("Loading \(model.language.title)…"))
        }

        preload = Task { [weak self] in
            do {
                try await host.preload(model, prefersGPU: false)
                guard let self, !Task.isCancelled else { return }
                self.preloading = nil
                self.loadedModelID = model.id
                self.send(.status(nil))
                self.send(.modelLoaded(label: model.label, language: model.language))
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.preloading = nil
                self.loadedModelID = nil
                self.modelError = DictationRecorder.describe(error)
                self.send(.status("Couldn't load \(model.label): \(DictationRecorder.describe(error))"))
            }
        }
    }

    private func tearDown(_ reason: FlowEndReason) {
        if machine.session == nil {
            controlSession = nil
        }

        lastEnd = reason
        Log.flow.info("session ended: \(reason.rawValue, privacy: .public)")
        stopAudioIfUnneeded()
        releaseModelIfIdle()
    }

    private func beginRecording(_ requestID: UUID, _ language: SpeechLanguage) {
        if let old = recorder {
            audio.tap.detach(old.buffer)
            Task { await old.cancel() }
            recorder = nil
        }

        guard let model = model(for: language) else {
            fail(requestID, "There's no \(language.title) model in this build.")
            return
        }

        if let preloading, preloading.id != model.id {
            // The language changed as the session was loading the other one: this dictation's model comes first.
            preload?.cancel()
            preload = nil
            self.preloading = nil
            send(.status(nil))
        }

        do {
            try audio.start()
        } catch {
            fail(requestID, "The microphone didn't start: \(error.localizedDescription)")
            return
        }

        audio.rewind()
        // The GPU only for a dictation in the app with no session, and only while the app is active (`EngineHost`).
        let prefersGPU = machine.active?.owner == .app && machine.session == nil
        let config = DictationRecorder.Config(
            requestID: requestID, model: model, vocabulary: settings.vocabulary, typeAsISpeak: settings.typeAsISpeak,
            livePreview: settings.livePreview, prefersGPU: prefersGPU, maxSeconds: settings.maxDictation)
        let recorder = DictationRecorder(config: config, host: host) { [weak self] phrases, partial in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    _ = self?.send(.progress(requestID: requestID, phrases: phrases, partial: partial, now: Date()))
                }
            }
        }

        self.recorder = recorder
        audio.tap.attach(recorder.buffer)
        Task { await recorder.start() }
        Log.flow.info("dictating with \(model.id, privacy: .public) (gpu preferred \(prefersGPU))")
    }

    private func fail(_ requestID: UUID, _ message: String) {
        let progress = machine.active?.progress
        send(.finished(
            DictationResult(
                requestID: requestID, outcome: .failed, hostID: progress?.hostID, error: message, finishedAt: Date()),
            now: Date()))
    }

    private func finishRecording(_ requestID: UUID) {
        guard let recorder, recorder.config.requestID == requestID else {
            fail(requestID, "Nothing was recorded.")
            return
        }

        let progress = machine.active?.progress
        // The audio is read with the app perhaps in the background and, once the session or the app's dictation
        // needs no microphone, without the audio session keeping it running: iOS gives it some time to finish.
        let background = BackgroundWork("Finish dictation")
        collectingFinalAudio.insert(requestID)
        Task { [weak self] in
            defer { background.end() }
            // The last words are still on their way from the microphone.
            try? await Task.sleep(nanoseconds: 150_000_000)
            self?.audio.tap.detach(recorder.buffer)
            // With the session ending (or a dictation in the app), the microphone goes off now, before the text is
            // written.
            self?.finalAudioCollected(requestID)
            let outcome = await recorder.finish()
            guard let self else { return }
            if self.recorder === recorder {
                self.recorder = nil
            }

            let result = DictationResults.make(
                outcome, requestID: requestID, progress: progress, settings: self.settings,
                modelLabel: recorder.config.model.label, now: Date())
            Log.flow.info("dictation done: \(result.outcome.rawValue, privacy: .public)")
            self.send(.finished(result, now: Date()))
            self.stopAudioIfUnneeded()
            self.releaseModelIfIdle()
        }
    }

    private func cancelRecording(_ requestID: UUID) {
        if let recorder, recorder.config.requestID == requestID {
            audio.tap.detach(recorder.buffer)
            self.recorder = nil
            Task { await recorder.cancel() }
        }

        if let waiter = waiters.removeValue(forKey: requestID) {
            appSources[requestID] = nil
            let result = machine.lastResult?.requestID == requestID ? machine.lastResult : nil
            waiter.resume(returning: result ?? DictationResult(
                requestID: requestID, outcome: .cancelled, finishedAt: Date()))
        }

        finalAudioCollected(requestID)
    }

    /// No more audio is wanted for this dictation: the microphone goes off if nothing else needs it, and whoever
    /// waited for the last dictation's audio to be in is told once none is still on its way.
    private func finalAudioCollected(_ requestID: UUID) {
        collectingFinalAudio.remove(requestID)
        stopAudioIfUnneeded()
        guard collectingFinalAudio.isEmpty, !finalAudioWaiters.isEmpty else { return }
        let waiting = finalAudioWaiters
        finalAudioWaiters = []
        for waiter in waiting {
            waiter.resume()
        }
    }

    /// Only the session's language changes here; the preferred language is saved where it's chosen (the app's
    /// settings, the keyboard's language key). A keyboard's Start in another language (an old one, sent before the
    /// choice changed) is that dictation's only: `send` brings the session back to the preferred language after it.
    private func languageSwitched(_ language: SpeechLanguage) {
        if machine.session != nil && machine.active == nil {
            preloadModel()
        }
    }

    /// With no dictation on, the session is in the preferred language.
    private func followPreferredLanguage() {
        guard machine.active == nil, machine.language != settings.language else { return }
        send(.command(.setLanguage(settings.language), from: .app, now: Date()))
    }

    private func settingsChanged(from old: FlowSettings) {
        machine.idleTimeout = settings.sessionIdleSeconds
        machine.maxDictation = settings.maxDictation
        if old.keepHistory && !settings.keepHistory {
            history.clear()
            historyRevision += 1
        }

        if settings.language != machine.language {
            send(.command(.setLanguage(settings.language), from: .app, now: Date()))
        } else if settings.tier(for: settings.language) != old.tier(for: settings.language),
                  machine.session != nil, machine.active == nil {
            preloadModel()
        }

        send(.tick(now: Date()))
    }

    private func deliver(_ result: DictationResult, _ owner: DictationOwner) {
        if result.outcome == .text, settings.keepHistory, !result.text.isEmpty {
            let source = owner == .keyboard
                ? HistoryStore.sourceKeyboard : appSources[result.requestID] ?? HistoryStore.sourcePad
            history.add(result.text, source: source)
            historyRevision += 1
        }

        appSources[result.requestID] = nil
        waiters.removeValue(forKey: result.requestID)?.resume(returning: result)
    }

    /// The microphone stopped: what was said so far is finished and kept, and the session takes no dictation until
    /// the microphone is back (`FlowPhase.paused`).
    func interrupted(_ event: AudioPipeline.Interruption) {
        interruptionEvent += 1
        switch event {
        case .began:
            Log.audio.info("interrupted")
            interruptionActive = true
            send(.paused(reason: "Paused: another app is using the microphone.", now: Date()))
        case .inputLost(let reason):
            Log.audio.error("lost the microphone: \(reason, privacy: .public)")
            send(.paused(reason: "Paused: the microphone stopped. \(reason)", now: Date()))
            // Tried once more when the new route has settled, unless something newer happened meanwhile (a call:
            // then its end resumes); if that fails, the session ends.
            let event = interruptionEvent
            let session = machine.session?.id
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64((self?.inputRetryDelay ?? 1) * 1_000_000_000))
                guard let self, self.interruptionEvent == event, !self.interruptionActive, session != nil,
                      self.machine.session?.id == session, self.machine.session?.pausedReason != nil else { return }
                self.resumeAudio()
            }
        case .ended, .servicesReset:
            interruptionActive = false
            resumeAudio()
        }
    }

    private func resumeAudio() {
        guard machine.needsAudio else { return }
        do {
            try audio.restart()
            send(.resumed(now: Date()))
        } catch AudioInputError.notAllowed {
            // The control's session without its Live Activity: it ends, saying why, rather than record without one.
            Log.audio.error("not resumed: no Live Activity for the control's session")
            send(.status(Self.noLiveActivityToResumeMessage))
            send(.endSession(.failed, now: Date()))
        } catch {
            Log.audio.error("couldn't resume: \(error.localizedDescription, privacy: .public)")
            if machine.session != nil {
                send(.endSession(.interrupted, now: Date()))
            }
        }
    }
}

/// Time iOS gives the app to finish something after it leaves the screen (`beginBackgroundTask`); ended when the work
/// is done, or when the time is up (the app is then suspended, and the work goes on when it runs again).
@MainActor
final class BackgroundWork {
    private var id = UIBackgroundTaskIdentifier.invalid

    init(_ name: String) {
        id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            MainActor.assumeIsolated { self?.end() }
        }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}

/// A recorder's outcome as the result the keyboard and History get.
enum DictationResults {
    static func make(
        _ outcome: RecorderOutcome,
        requestID: UUID,
        progress: DictationProgress?,
        settings: FlowSettings,
        modelLabel: String,
        now: Date
    ) -> DictationResult {
        let duration = progress.map { now.timeIntervalSince($0.startedAt) } ?? 0
        let hostID = progress?.hostID
        switch outcome {
        case .text(let phrases):
            let ended = DictationText.endingSentence(phrases, formatter: DictationFormatter(settings.dictationOptions))
            let text = DictationText.plainText(ended, settings: settings)
            return DictationResult(
                requestID: requestID, outcome: text.isEmpty ? .empty : .text, phrases: text.isEmpty ? [] : ended,
                text: text, hostID: hostID, finishedAt: now, duration: duration, modelLabel: modelLabel)
        case .empty:
            return DictationResult(
                requestID: requestID, outcome: .empty, hostID: hostID, finishedAt: now, duration: duration,
                modelLabel: modelLabel)
        case .cancelled:
            return DictationResult(
                requestID: requestID, outcome: .cancelled, hostID: hostID, finishedAt: now, duration: duration)
        case .failed(let message):
            return DictationResult(
                requestID: requestID, outcome: .failed, hostID: hostID, error: message, finishedAt: now,
                duration: duration, modelLabel: modelLabel)
        }
    }
}
