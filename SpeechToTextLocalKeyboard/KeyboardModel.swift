import DictationKit
import SwiftUI
import ThumbFreeCore
import UIKit

@MainActor
protocol KeyboardHost: AnyObject {
    var hostID: String? { get }
    var textDocumentProxy: UITextDocumentProxy { get }
    var hasFullAccess: Bool { get }
    /// Asks iOS to open the app at `url`; `completion` says whether it did.
    func openContainingApp(_ url: URL, completion: @escaping @MainActor (Bool) -> Void)
}

/// The keyboard's side of the flow session. It never records (iOS keeps the microphone from keyboards): the app does,
/// in a flow session, and this sends it start and stop, shows the level and the words, and types the text. With no
/// session on, the mic key opens the app, which turns the microphone on and starts listening; back here, the keyboard
/// carries on with that dictation. One per extension process, so a dictation survives the keyboard being closed and
/// opened again (and a launched one a new process too: `KeyboardLaunch`).
@MainActor
final class KeyboardModel: ObservableObject {
    static let shared = KeyboardModel()

    @Published private(set) var state: KeyboardFlowState
    /// The session's news ("Didn't hear anything", "The app stopped").
    @Published private(set) var message: String?
    /// The keyboard's own, until the next key.
    @Published private(set) var notice: String?
    @Published private(set) var snapshot: FlowSnapshot?
    /// The words heard but not typed yet.
    @Published private(set) var preview = ""
    @Published private(set) var level: Float = 0
    @Published private(set) var startedAt: Date?
    @Published private(set) var language: SpeechLanguage
    /// A keyboard dictation that wasn't typed (it ended in another app or text box, or while the keyboard was
    /// closed): "Insert: …". Worked out again from every snapshot read (`FlowSnapshot.insertOffer`).
    @Published private(set) var pendingInsert: DictationResult?
    @Published private(set) var canUndo = false
    /// The clock key's list: recent dictations from History (the start of each), to type again.
    @Published private(set) var showingHistory = false
    @Published private(set) var recent: [HistoryExcerpt] = []
    @Published private(set) var returnKeyTitle = "return"

    private var machine: KeyboardFlowMachine
    // Resolve the group only after iOS grants this keyboard Full Access, not at extension launch.
    private let makeMailbox: () -> FlowMailbox
    private let makeStore: () -> SettingsStore
    private lazy var mailbox = makeMailbox()
    private lazy var store = makeStore()
    private var observation: DarwinNotifier.Observation?
    private var poll: Timer?
    private weak var controller: KeyboardHost?
    /// The keyboard is on screen (between `attach` and `detach`): only then is anything typed.
    private var isAttached = false
    /// The keyboard's own dictation, typed as it's spoken: what was typed, and where.
    private var typing: (requestID: UUID, live: LiveTyping, insertion: Insertion)?
    private var confirming: [UUID: Insertion] = [:]
    /// The dictation this keyboard opened the app for, until it's over (also in the App Group, for a keyboard process
    /// started meanwhile).
    private var launch: KeyboardLaunch?
    private final class Insertion {
        /// The text box it types into (moved with a launched dictation's `rebind`, before anything is typed).
        var hostID: String
        var typed: TypedText?
        var tail: Task<Void, Never>?
        var cancelled = false

        init(hostID: String) { self.hostID = hostID }
    }
    /// The last text typed here (a dictation, or one from History), for undo; nil once it can't be shown to be where
    /// it was typed.
    private var lastInsert: TypedText?
    /// The keyboard is typing or deleting through the proxy: text and selection changes iOS reports meanwhile are its
    /// own.
    private var editing = false
    /// Keyboard results typed or dismissed (or cancelled with ✕) by any keyboard (`SettingsStore.handledResults`,
    /// shared by keyboard processes): never offered again. Showing one as a chip settles nothing.
    private var settledResults: Set<UUID>
    private var deleteTimer: Timer?
    private var deleteRepeats = 0

    init(mailbox: @escaping @autoclosure () -> FlowMailbox = FlowMailbox(paths: .shared),
         store: @escaping @autoclosure () -> SettingsStore = .shared) {
        makeMailbox = mailbox
        makeStore = store
        let now = Date()
        machine = KeyboardFlowMachine(now: now)
        state = machine.state
        language = .english
        settledResults = []
    }

    private var proxy: UITextDocumentProxy? { controller?.textDocumentProxy }

    var modelLabel: String {
        guard let snapshot, snapshot.hasLiveSession(at: Date()), !snapshot.modelLabel.isEmpty else {
            return language.title
        }

        return snapshot.modelLabel
    }

    // MARK: The keyboard on screen

    /// The keyboard is on screen (`viewDidAppear`): only from now on is the text box read (its identifier, traits and
    /// text), never while it's still appearing.
    func attach(_ controller: KeyboardHost) {
        self.controller = controller
        isAttached = true
        refreshKeys()
        let full = controller.hasFullAccess
        if full {
            store.noteKeyboardShown(hasFullAccess: true)
            // Another keyboard process may have typed or dismissed results meanwhile.
            settledResults = store.handledResults()
            if observation == nil {
                observation = DarwinNotifier.shared.observe(FlowSignal.appToKeyboard) { [weak self] _ in
                    MainActor.assumeIsolated { self?.readSnapshot() }
                }
            }

            poll?.invalidate()
            poll = Timer.scheduledTimer(withTimeInterval: FlowTiming.pollInterval, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.pollTick() }
            }
        } else {
            stopObserving()
            showingHistory = false
            recent = []
            pendingInsert = nil
            notice = nil
            invalidateTyped()
            typing?.insertion.cancelled = true
            typing = nil
            preview = ""
            for insertion in confirming.values { insertion.cancelled = true }
            settledResults = []
        }

        // The text box first, then the snapshot: a dictation that finished while the keyboard was away isn't typed
        // into this text box unless it was started here.
        snapshot = full ? mailbox.readSnapshot() : nil
        if full {
            restoreLaunch()
        }

        run(machine.handle(.appeared(hasFullAccess: full, hostID: controller.hostID, snapshot: snapshot, now: Date())))
        rebindLaunch()
        if showingHistory {
            // History may have changed while the keyboard was away (new dictations, deleted or expired ones).
            loadRecent()
        }
    }

    func detach(_ controller: KeyboardHost) {
        guard self.controller === controller else { return }
        isAttached = false
        stopObserving()
        stopDeleteRepeat()
        // Put away, the keyboard doesn't see the cursor move: nothing typed so far is taken back.
        invalidateTyped()
    }

    private func stopObserving() {
        poll?.invalidate()
        poll = nil
        observation?.cancel()
        observation = nil
    }

    /// iOS says the text or the selection changed: another text box, or the cursor moved or the text changed in this
    /// one. Not for the keyboard's own typing, which iOS doesn't report (and `editing` covers).
    func textChanged(_ controller: KeyboardHost) {
        guard isAttached, self.controller === controller else { return }
        let voiceAccessExpected = state != .needsFullAccess
        if controller.hasFullAccess != voiceAccessExpected {
            attach(controller)
            return
        }
        refreshKeys()
        if !editing {
            invalidateTyped()
        }

        let host = controller.hostID
        if host != machine.hostID {
            let full = controller.hasFullAccess
            snapshot = full ? mailbox.readSnapshot() : nil
            run(machine.handle(
                .appeared(hasFullAccess: full, hostID: host, snapshot: snapshot, now: Date())))
        }

        rebindLaunch()
    }

    /// A keyboard process started while the app was in front for a launch: that dictation is this keyboard's.
    private func restoreLaunch() {
        guard launch == nil, let stored = store.keyboardLaunch else { return }
        let age = Date().timeIntervalSince(stored.createdAt)
        guard age >= 0, age < FlowTiming.launchRestoreWindow else {
            store.clearKeyboardLaunch(stored.requestID)
            return
        }

        let effects = machine.handle(.restore(stored, now: Date()))
        // Not taken up (this keyboard is dictating, or was done with it): left for the keyboard that has it.
        guard machine.state.requestID == stored.requestID else { return }
        launch = stored
        run(effects)
    }

    /// Back from the app, iOS gives the text box the mic was tapped in a new identifier: the same text around the
    /// cursor in the same kind of text box as at the mic key, with nothing typed yet, shows it's the same place, so the
    /// dictation types here (once; `KeyboardFlowMachine` allows it only for the dictation it opened the app for).
    private func rebindLaunch() {
        guard let launch, let context = launch.context, machine.state.requestID == launch.requestID,
              machine.ownRequestID == launch.requestID, let controller, controller.hasFullAccess,
              let host = controller.hostID, host != machine.ownHostID,
              typing?.insertion.typed == nil, Self.contextDigest(controller.textDocumentProxy) == context
        else { return }
        let effects = machine.handle(.rebind(requestID: launch.requestID, hostID: host, now: Date()))
        if machine.ownHostID == host, let typing, typing.requestID == launch.requestID {
            // Before its words are typed (`run`), so they go here.
            typing.insertion.hostID = host
        }

        run(effects)
    }

    /// What's before the cursor must be known (an empty text box has nothing); nothing reported after it is nothing.
    private static func contextDigest(_ proxy: UITextDocumentProxy) -> UInt64? {
        let box = TextTraits(proxy)
        let traits = [box.keyboardType?.rawValue, box.returnKeyType?.rawValue, box.autocapitalizationType?.rawValue]
            .map { $0.map(String.init) ?? "-" }.joined(separator: ",") + "," + (box.textContentType?.rawValue ?? "-")
        return KeyboardLaunch.contextDigest(
            before: proxy.documentContextBeforeInput ?? (proxy.hasText ? nil : ""),
            after: proxy.documentContextAfterInput, traits: traits)
    }

    /// Only once the keyboard is on screen (`attach` from `viewDidAppear`, `textChanged` from `textDidChange(_:)`).
    private func refreshKeys() {
        guard isAttached, let controller else { return }
        returnKeyTitle = Self.title(for: TextTraits(controller.textDocumentProxy).returnKeyType ?? .default)
    }

    private func pollTick() {
        guard isAttached, let controller else { return }
        guard controller.hasFullAccess else {
            attach(controller)
            return
        }
        readSnapshot()
        run(machine.handle(.tick(now: Date())))
    }

    private func readSnapshot() {
        guard isAttached, controller?.hasFullAccess == true else { return }
        let snap = mailbox.readSnapshot()
        snapshot = snap
        run(machine.handle(.snapshot(snap, now: Date())))
    }

    // MARK: Keys

    /// With the session ready the dictation starts here; with none, the app is opened to turn the microphone on.
    func micTapped() {
        notice = nil
        showingHistory = false
        guard isAttached, state.acceptsMic, let controller, controller.hasFullAccess else { return }
        guard let host = controller.hostID else {
            notice = "Select a text field and try again."
            return
        }
        if host != machine.hostID {
            run(machine.handle(.appeared(
                hasFullAccess: true, hostID: host, snapshot: mailbox.readSnapshot(), now: Date())))
            guard state.acceptsMic else { return }
        }
        // Made before the start, so the typing is ready for the dictation's first words.
        let field = proxy.map {
            DictationText.liveTyping(
                textBefore: $0.documentContextBeforeInput, field: FieldInfo(traits: $0), settings: store.load())
        }
        run(machine.handle(.micTapped(language: language, now: Date())))
        if let id = machine.state.requestID, id == machine.ownRequestID, let field {
            typing = (id, field, Insertion(hostID: host))
            preview = ""
            haptic(.medium)
        }
    }

    func doneTapped() {
        notice = nil
        run(machine.handle(.doneTapped(now: Date())))
        haptic(.light)
    }

    func cancelTapped() {
        notice = nil
        let id = machine.state.requestID
        run(machine.handle(.cancelTapped(now: Date())))
        if let id {
            // Its text may be finished already (the app hadn't read ✕ yet): thrown away, not offered as "Insert".
            settled(id, .discarded)
            sync()
        }

        haptic(.light)
    }

    func toggleLanguage() {
        guard controller?.hasFullAccess == true else { return }
        notice = nil
        let choice = store.keyboardLanguage(with: snapshot, togglingFrom: language)
        language = choice.language
        if let command = choice.command {
            send(command)
        }

        haptic(.light)
    }

    func typeKey(_ text: String) {
        guard isAttached, !state.isDictating else { return }
        notice = nil
        invalidateTyped()
        proxy?.insertText(text)
    }

    func space() { typeKey(" ") }
    func returnKey() { typeKey("\n") }

    func deleteDown() {
        guard isAttached else { return }
        notice = nil
        invalidateTyped()
        proxy?.deleteBackward()
        deleteRepeats = 0
        deleteTimer?.invalidate()
        deleteTimer = Timer.scheduledTimer(withTimeInterval: KeyRepeat.initialDelay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.repeatDelete() }
        }
    }

    private func repeatDelete() {
        proxy?.deleteBackward()
        deleteRepeats += 1
        deleteTimer = Timer.scheduledTimer(
            withTimeInterval: KeyRepeat.interval(afterRepeats: deleteRepeats), repeats: false
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.repeatDelete() }
        }
    }

    func deleteUp() {
        stopDeleteRepeat()
    }

    private func stopDeleteRepeat() {
        deleteTimer?.invalidate()
        deleteTimer = nil
    }

    /// Takes back the last dictation typed, if it's still right before the cursor, where it was typed.
    func undo() {
        guard let inserted = lastInsert else { return }
        if !takeBack(inserted) {
            notice = "The text around the cursor changed, so nothing was undone."
        }

        lastInsert = nil
        syncUndo()
        haptic(.light)
    }

    /// Types the dictation on the "Insert" chip here, if it's still on offer: checked again against the snapshot as
    /// it is now (another keyboard may have typed it, or it's too old).
    func insertPending() {
        notice = nil
        guard isAttached, let shown = pendingInsert, confirming[shown.requestID] == nil else { return }
        guard let host = controller?.hostID, let proxy else {
            notice = "Select a text field and try again."
            return
        }
        settledResults = store.handledResults()
        guard let fresh = mailbox.readSnapshot() else {
            notice = "Couldn't reach the app. Try again."
            return
        }

        guard let result = fresh.offered(shown.requestID, excluding: settledResults, at: Date()) else {
            notice = "That dictation can no longer be inserted."
            readSnapshot()
            return
        }

        let typing = DictationText.liveTyping(
            textBefore: proxy.documentContextBeforeInput, field: FieldInfo(traits: proxy), settings: store.load())
        finishInsertion(result, live: typing, insertion: Insertion(hostID: host), manual: true)
        sync()
    }

    func dismissPending() {
        guard let result = pendingInsert else { return }
        settled(result.requestID, .discarded)
        sync()
    }

    /// A keyboard result was typed or thrown away: the app drops it from the snapshot, and no keyboard offers it again.
    private func settled(_ requestID: UUID, _ delivery: FlowCommand.Delivery) {
        guard controller?.hasFullAccess == true else { return }
        settledResults.insert(requestID)
        store.noteHandled(requestID)
        send(.ack(requestID, delivery))
    }

    func toggleHistory() {
        guard controller?.hasFullAccess == true else { return }
        notice = nil
        if showingHistory {
            showingHistory = false
            return
        }

        loadRecent()
        showingHistory = true
    }

    /// The newest 20, read without loading the whole file (keyboards get very little memory).
    private func loadRecent() {
        recent = HistoryStore.shared.recent(limit: 20)
    }

    /// Types a dictation from History again, where the cursor is: read in full now, if it's still there.
    func insertHistory(_ excerpt: HistoryExcerpt) {
        guard isAttached, let host = controller?.hostID, let proxy else { return }
        guard let item = HistoryStore.shared.item(for: excerpt) else {
            notice = "That dictation is no longer in History."
            loadRecent()
            return
        }

        notice = nil
        var typed = beforeInsert(nil, hostID: host, proxy: proxy)
        let before = typed.expectedBefore
        let text = (before.isEmpty || before.last?.isWhitespace == true ? "" : " ") + item.text
        edit { proxy.insertText(text) }
        typed.append(text, before: proxy.documentContextBeforeInput, after: proxy.documentContextAfterInput)
        lastInsert = typed.isInvalidated ? nil : typed
        showingHistory = false
        syncUndo()
        haptic(.light)
    }

    // MARK: The machine

    private func run(_ effects: [KeyboardFlowEffect]) {
        for effect in effects {
            switch effect {
            case .send(let command):
                send(command)
            case .openApp(let launch):
                openApp(for: launch)
            case .progress(let progress, let own):
                show(progress, own: own)
            case .deliver(let result, let insert):
                deliver(result, insert: insert)
            case .discardTyped(let requestID):
                discard(requestID)
            }
        }

        sync()
    }

    private func sync() {
        if state != machine.state {
            state = machine.state
        }

        if state.isDictating {
            showingHistory = false
        } else {
            level = 0
            startedAt = nil
            if typing == nil {
                preview = ""
            }
        }

        if message != machine.message {
            message = machine.message
        }
        if let launch, machine.state.requestID != launch.requestID {
            // Typed, cancelled or given up: no keyboard takes it up again.
            self.launch = nil
            if controller?.hasFullAccess == true {
                store.clearKeyboardLaunch(launch.requestID)
            }
        }
        guard controller?.hasFullAccess == true else { return }
        let choice = store.keyboardLanguage(with: machine.snapshot)
        if let command = choice.command {
            send(command)
        }
        if language != choice.language {
            language = choice.language
        }

        // A keyboard dictation that ended while this keyboard wasn't looking (closed, or in another app): offered here.
        let offer = state.isDictating
            ? nil
            : FlowSnapshot.insertOffer(
                in: machine.snapshot, shown: pendingInsert, settled: settledResults.union(confirming.keys), at: Date())
        if pendingInsert != offer {
            pendingInsert = offer
        }
    }

    private func send(_ command: FlowCommand) {
        guard controller?.hasFullAccess == true else { return }
        do {
            _ = try mailbox.send(command)
            DarwinNotifier.shared.post(FlowSignal(command.kind))
        } catch {
            notice = "Couldn't reach the app. Is Full Access on?"
        }
    }

    /// No session: the launch goes to the App Group (the app starts only a recent one it finds there), then iOS is asked
    /// to open the app. If it doesn't, the keyboard says so in one line.
    private func openApp(for request: KeyboardLaunch) {
        var request = request
        if let proxy {
            request.context = Self.contextDigest(proxy)
        }

        launch = request
        store.saveKeyboardLaunch(request)
        guard let controller else {
            run(machine.handle(.launchFailed(now: Date())))
            return
        }

        controller.openContainingApp(FlowURL.keyboardDictation(request.requestID)) { [weak self] opened in
            guard let self, !opened else { return }
            self.run(self.machine.handle(.launchFailed(now: Date())))
        }
    }

    /// Text may be typed for a dictation started in `hostID`: the keyboard is on screen, in that text box.
    private func canType(into hostID: String?) -> Bool {
        guard isAttached, let hostID, let controller else { return false }
        return controller.hasFullAccess && controller.hostID == hostID
    }

    private func show(_ progress: DictationProgress, own: Bool) {
        level = progress.level
        startedAt = progress.startedAt
        if own, typing == nil, let host = machine.ownHostID, canType(into: host), let proxy {
            // This keyboard's dictation, taken up by a keyboard process started while the app was in front.
            typing = (progress.requestID, DictationText.liveTyping(
                textBefore: proxy.documentContextBeforeInput, field: FieldInfo(traits: proxy), settings: store.load()),
                Insertion(hostID: host))
        }
        if own, canType(into: machine.ownHostID), let typing, typing.requestID == progress.requestID {
            let step = typing.live.update(progress.phrases, progress.partial)
            enqueue(step.type, into: typing.insertion)
            preview = step.pending
        } else {
            preview = LiveText.join(progress.phrases, progress.partial)
        }
    }

    private func deliver(_ result: DictationResult, insert: Bool) {
        defer {
            typing = nil
            preview = ""
            syncUndo()
        }

        settledResults.formUnion(store.handledResults())
        guard !settledResults.contains(result.requestID) else { return }
        guard insert, let host = machine.ownHostID, canType(into: host), let proxy else {
            // Kept for an "Insert" chip (`sync`), here or in the text box it was meant for.
            send(.ack(result.requestID, .awaitingInsertion))
            return
        }

        let own = typing?.requestID == result.requestID ? typing : nil
        let live = own?.live ?? DictationText.liveTyping(
            textBefore: proxy.documentContextBeforeInput, field: FieldInfo(traits: proxy), settings: store.load())
        finishInsertion(result, live: live, insertion: own?.insertion ?? Insertion(hostID: host), manual: false)
    }

    /// The proxy can echo insertText optimistically while the host is still deciding whether to accept it.
    /// Verify from a later read, serializing live chunks so an unconfirmed edit never leads to more typing.
    private func enqueue(_ text: String, into insertion: Insertion) {
        guard !text.isEmpty else { return }
        let previous = insertion.tail
        insertion.tail = Task {
            await previous?.value
            guard !insertion.cancelled, insertion.typed?.insertionConfirmed != false else { return }
            guard canType(into: insertion.hostID), let proxy else {
                insertion.cancelled = true
                return
            }
            insertion.typed = beforeInsert(insertion.typed, hostID: insertion.hostID, proxy: proxy)
            edit { proxy.insertText(text) }
            try? await Task.sleep(for: .milliseconds(500))
            let current = canType(into: insertion.hostID) ? self.proxy : nil
            insertion.typed?.append(
                text, before: current?.documentContextBeforeInput, after: current?.documentContextAfterInput)
        }
    }

    private func finishInsertion(_ result: DictationResult, live: LiveTyping, insertion: Insertion, manual: Bool) {
        guard confirming[result.requestID] == nil else { return }
        confirming[result.requestID] = insertion
        lastInsert = nil
        syncUndo()
        enqueue(live.finish(result.phrases), into: insertion)
        Task {
            await insertion.tail?.value
            confirming.removeValue(forKey: result.requestID)
            if let typed = insertion.typed, typed.insertionConfirmed, typed.typed == live.typed, !live.phrasesChanged {
                lastInsert = typed.isInvalidated ? nil : typed
                settled(result.requestID, .inserted)
                if manual { haptic(.medium) } else { notifyHaptic(.success) }
            } else {
                // Automatic delivery is over. Only the user's Insert tap tries again.
                notice = "Couldn't confirm insertion. Check the field before tapping Insert to retry."
                send(.ack(result.requestID, .awaitingInsertion))
            }
            sync()
            syncUndo()
        }
    }

    /// ✕: whatever this dictation typed while it was spoken is taken back.
    private func discard(_ requestID: UUID) {
        defer {
            if typing?.requestID == requestID {
                typing = nil
            }

            preview = ""
        }

        guard let typing, typing.requestID == requestID else { return }
        let insertion = typing.insertion
        insertion.cancelled = true
        confirming[requestID] = insertion
        Task {
            await insertion.tail?.value
            confirming.removeValue(forKey: requestID)
            if let typed = insertion.typed, !takeBack(typed) {
                notice = "The cursor moved or the text changed, so the words already typed were left."
            }
        }
    }

    private func beforeInsert(_ previous: TypedText?, hostID: String, proxy: UITextDocumentProxy) -> TypedText {
        // nil can mean either an empty field or a host that isn't reporting its text.
        let before = proxy.documentContextBeforeInput ?? (proxy.hasText ? nil : "")
        let after = proxy.documentContextAfterInput
        guard var typed = previous else {
            return TypedText(hostID: hostID, before: before, after: after)
        }
        typed.check(hostID: hostID, before: before, after: after)
        return typed
    }

    /// The keyboard's own typing: what iOS reports meanwhile isn't somebody else's.
    private func edit(_ change: () -> Void) {
        editing = true
        defer { editing = false }
        change()
    }

    /// Something other than the keyboard's own typing may have moved the cursor or changed the text: undo and ✕ take
    /// nothing typed before now back.
    private func invalidateTyped() {
        typing?.insertion.typed?.invalidate()
        for insertion in confirming.values { insertion.typed?.invalidate() }
        if lastInsert != nil {
            lastInsert = nil
            syncUndo()
        }
    }

    /// Deletes typed text if it's still right before the cursor, in the text box and place it was typed.
    private func takeBack(_ typed: TypedText) -> Bool {
        guard isAttached, let controller else { return false }
        let proxy = controller.textDocumentProxy
        guard let count = typed.deleteCount(
            hostID: controller.hostID, before: proxy.documentContextBeforeInput, after: proxy.documentContextAfterInput)
        else { return false }
        edit {
            for _ in 0..<count {
                proxy.deleteBackward()
            }
        }

        return true
    }

    private func syncUndo() {
        canUndo = lastInsert != nil
    }

    private func haptic(_ style: UIImpactFeedbackGenerator.FeedbackStyle) {
        guard controller?.hasFullAccess == true, store.load().haptics else { return }
        UIImpactFeedbackGenerator(style: style).impactOccurred()
    }

    private func notifyHaptic(_ type: UINotificationFeedbackGenerator.FeedbackType) {
        guard controller?.hasFullAccess == true, store.load().haptics else { return }
        UINotificationFeedbackGenerator().notificationOccurred(type)
    }

    static func title(for returnKey: UIReturnKeyType) -> String {
        switch returnKey {
        case .go: return "go"
        case .google, .yahoo, .search: return "search"
        case .join: return "join"
        case .next: return "next"
        case .route: return "route"
        case .send: return "send"
        case .done: return "done"
        case .emergencyCall: return "call"
        case .continue: return "continue"
        default: return "return"
        }
    }
}
