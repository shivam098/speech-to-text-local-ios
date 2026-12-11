import DictationKit
import UIKit
import XCTest

@MainActor
final class KeyboardInsertionOrderTests: XCTestCase {
    func testTypingAndEditingWithoutFullAccessNeverOpensSharedState() {
        let host = Field()
        host.hasFullAccess = false
        host.before = ""
        host.after = ""
        let keyboard = KeyboardModel(mailbox: {
            XCTFail("Denied keyboard opened the mailbox")
            return FlowMailbox(paths: FlowPaths(root: .cachesDirectory))
        }(), store: {
            XCTFail("Denied keyboard opened settings")
            return SettingsStore(defaults: .standard)
        }())
        keyboard.attach(host)
        defer { keyboard.detach(host) }
        for key in ["H", "i", "!"] { keyboard.typeKey(key) }
        keyboard.deleteDown()
        keyboard.deleteUp()
        keyboard.space()
        keyboard.typeKey("2")
        keyboard.returnKey()
        keyboard.toggleHistory()
        keyboard.toggleLanguage()
        keyboard.micTapped()
        XCTAssertEqual(host.before, "Hi 2\n")
        XCTAssertEqual(keyboard.state, .needsFullAccess)
        XCTAssertEqual(host.opened, [], "no app is opened without Full Access")
        XCTAssertFalse(keyboard.showingHistory)
        XCTAssertNil(keyboard.snapshot)
    }

    /// iOS 27.2.1 crashed the keyboard (an unrecognized selector raised inside UIKit, under `returnKeyType`) when it
    /// read the text box's traits from `viewWillAppear`: while appearing it reads nothing of the text box (the model
    /// isn't attached until `viewDidAppear`).
    func testTheKeyboardReadsNothingOfTheTextBoxWhileAppearing() {
        let controller = KeyboardViewController()
        controller.loadViewIfNeeded()
        controller.beginAppearanceTransition(true, animated: false)
        if case .checking = KeyboardModel.shared.state {
        } else {
            XCTFail("the text box was read while appearing: \(KeyboardModel.shared.state)")
        }

        controller.beginAppearanceTransition(false, animated: false)
        controller.endAppearanceTransition()
    }

    func testGlobeIsMountedOutsideModeContentWithSystemTapAndHoldHandler() throws {
        let controller = KeyboardViewController()
        controller.loadViewIfNeeded()
        let globe = try XCTUnwrap(controller.view.subviews.compactMap { $0 as? UIButton }.first {
            $0.accessibilityIdentifier == "kb.globe"
        })
        let selector = NSStringFromSelector(#selector(UIInputViewController.handleInputModeList(from:with:)))
        for event: UIControl.Event in [.touchDown, .touchDragInside, .touchUpInside] {
            XCTAssertTrue(globe.actions(forTarget: controller, forControlEvent: event)?.contains(selector) == true)
        }
        XCTAssertTrue(globe.isEnabled && !globe.isHidden)
    }

    func testRevocationClearsVoiceOffersAndKeepsTypingInTheSameField() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let root = URL.cachesDirectory.appendingPathComponent(suite)
        let mailbox = FlowMailbox(paths: FlowPaths(root: root))
        let keyboard = KeyboardModel(mailbox: mailbox, store: SettingsStore(defaults: defaults))
        let host = Field()
        defer {
            keyboard.detach(host)
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let result = DictationResult(requestID: UUID(), outcome: .text, text: "Private", hostID: host.hostID, finishedAt: Date())
        try mailbox.writeSnapshot(FlowSnapshot(phase: .off, heartbeat: Date(), results: [result]))
        keyboard.attach(host)
        XCTAssertEqual(keyboard.pendingInsert?.requestID, result.requestID)
        host.hasFullAccess = false
        keyboard.textChanged(host)
        XCTAssertEqual(keyboard.state, .needsFullAccess)
        XCTAssertNil(keyboard.pendingInsert)
        XCTAssertNil(keyboard.snapshot)
        keyboard.typeKey("!")
        XCTAssertEqual(host.before, "Keep.!")
    }

    /// A keyboard on a fresh App Group (temporary folder and defaults), with haptics off.
    private func makeKeyboard() throws -> (KeyboardModel, FlowMailbox, SettingsStore, cleanUp: () -> Void) {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let root = URL.cachesDirectory.appendingPathComponent(suite)
        let store = SettingsStore(defaults: defaults)
        store.update { $0.haptics = false }
        let mailbox = FlowMailbox(paths: FlowPaths(root: root))
        return (KeyboardModel(mailbox: mailbox, store: store), mailbox, store, {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        })
    }

    /// No session: the mic writes the launch to the App Group (this text box, the language, a digest of where the
    /// cursor is) and asks iOS to open the app at its link, instead of a start in place. If iOS doesn't open it, one
    /// line says so, the launch is withdrawn and the mic works again.
    func testWithNoSessionTheMicOpensTheAppForThisDictation() throws {
        let (keyboard, mailbox, store, cleanUp) = try makeKeyboard()
        let host = Field()
        defer {
            keyboard.detach(host)
            cleanUp()
        }

        try mailbox.writeSnapshot(FlowSnapshot(phase: .off, heartbeat: Date()))
        keyboard.attach(host)
        XCTAssertEqual(keyboard.state, .noSession)
        keyboard.micTapped()
        let launch = try XCTUnwrap(store.keyboardLaunch)
        XCTAssertEqual(host.opened, [FlowURL.keyboardDictation(launch.requestID)])
        XCTAssertEqual(launch.hostID, host.hostID)
        XCTAssertEqual(launch.language, .english)
        XCTAssertNotNil(launch.context)
        XCTAssertEqual(keyboard.state.requestID, launch.requestID)
        XCTAssertFalse(mailbox.receive().contains { $0.kind == .start }, "nothing to start in place")

        keyboard.cancelTapped()
        XCTAssertNil(store.keyboardLaunch, "✕: withdrawn")
        host.opens = false
        keyboard.micTapped()
        XCTAssertEqual(host.opened.count, 2)
        XCTAssertEqual(keyboard.state, .noSession)
        XCTAssertEqual(keyboard.message, KeyboardFlowMachine.openFailedMessage)
        XCTAssertNil(store.keyboardLaunch)
        guard case .keyboardDictation(let failed) = try XCTUnwrap(host.opened.last.flatMap(FlowURL.route)) else {
            return XCTFail("not the keyboard's link: \(host.opened)")
        }
        XCTAssertTrue(mailbox.receive().contains { $0.kind == .cancel && $0.requestID == failed }, "withdrawn")
        XCTAssertTrue(keyboard.state.acceptsMic)
    }

    /// Back from the app, iOS has given the text box a new identifier. With the same text around the cursor it's the
    /// same place: the launched dictation's words are typed there, and at ✓ confirmed as typed. Elsewhere (other text
    /// around the cursor) the text is only offered, as for any dictation started in another text box.
    func testBackFromTheAppTheLaunchedDictationIsTypedInItsTextBoxOnly() async throws {
        for sameField in [true, false] {
            let (keyboard, mailbox, store, cleanUp) = try makeKeyboard()
            let host = Field()
            host.before = "Note:"
            host.after = ""
            try mailbox.writeSnapshot(FlowSnapshot(phase: .off, heartbeat: Date()))
            keyboard.attach(host)
            keyboard.micTapped()
            let launch = try XCTUnwrap(store.keyboardLaunch)
            let id = launch.requestID

            // The app is in front and listening; the keyboard comes back with a new identifier.
            keyboard.detach(host)
            host.documentIdentifier = UUID()
            if !sameField {
                host.before = "Other text"
            }
            var snapshot = FlowSnapshot(
                sessionID: UUID(), phase: .listening, heartbeat: Date(),
                dictation: DictationProgress(
                    requestID: id, hostID: launch.hostID, language: .english, startedAt: Date(),
                    phrases: ["hello there"]),
                receipts: [FlowReceipt(.start, id)])
            try mailbox.writeSnapshot(snapshot)
            keyboard.attach(host)
            XCTAssertEqual(keyboard.state, .listening(requestID: id))

            keyboard.doneTapped()
            snapshot.phase = .ready
            snapshot.dictation = nil
            snapshot.heartbeat = Date()
            snapshot.results = [DictationResult(
                requestID: id, outcome: .text, phrases: ["hello there", "how are you."],
                text: "Hello there how are you.", hostID: launch.hostID, finishedAt: Date())]
            try mailbox.writeSnapshot(snapshot)
            keyboard.attach(host)
            let delivery = try await acknowledgment(mailbox, id)
            if sameField {
                XCTAssertEqual(delivery, .inserted)
                XCTAssertTrue(host.before.hasPrefix("Note: "), host.before)
                XCTAssertTrue(host.before.localizedCaseInsensitiveContains("hello there how are you."), host.before)
                XCTAssertNil(keyboard.pendingInsert)
                XCTAssertNil(store.keyboardLaunch, "done with it")
            } else {
                XCTAssertEqual(delivery, .awaitingInsertion)
                XCTAssertEqual(host.before, "Other text", "nothing typed in another place")
                XCTAssertEqual(keyboard.pendingInsert?.requestID, id)
            }

            keyboard.detach(host)
            cleanUp()
        }
    }

    func testCaretMoveCannotConfirmAutomaticDelivery() async throws {
        try await checkDelivery(automatic: true)
    }

    func testCaretMoveCannotConfirmManualDelivery() async throws {
        try await checkDelivery(automatic: false)
    }

    private func checkDelivery(automatic: Bool) async throws {
        let suite = UUID().uuidString
        let root = URL.cachesDirectory.appendingPathComponent(suite)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let store = SettingsStore(defaults: defaults)
        var settings = store.load()
        settings.keepHistory = false
        settings.haptics = false
        store.save(settings)
        let mailbox = FlowMailbox(paths: FlowPaths(root: root))
        let keyboard = KeyboardModel(mailbox: mailbox, store: store)
        let host = Field()
        defer {
            host.onRefusal = nil
            keyboard.detach(host)
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }

        var snapshot = FlowSnapshot(sessionID: UUID(), phase: .ready, heartbeat: Date())
        try mailbox.writeSnapshot(snapshot)
        keyboard.attach(host)
        let id: UUID
        if automatic {
            keyboard.micTapped()
            id = try XCTUnwrap(mailbox.receive().first { $0.kind == .start }?.requestID)
            keyboard.doneTapped()
        } else {
            id = UUID()
        }
        snapshot.results = [DictationResult(
            requestID: id, outcome: .text, phrases: ["Word."], text: "Word.", hostID: host.hostID, finishedAt: Date())]
        try mailbox.writeSnapshot(snapshot)

        // The full field rejects the write. Deliver a selection change *after* insertText returns, before the
        // delayed verification reads the new caret position. The whole field still reads "Keep. Word.".
        host.onRefusal = {
            DispatchQueue.main.async {
                host.before += host.after
                host.after = ""
                keyboard.textChanged(host)
            }
        }
        keyboard.attach(host)
        if !automatic { keyboard.insertPending() }
        let first = try await acknowledgment(mailbox, id)
        XCTAssertEqual(first, .awaitingInsertion)
        XCTAssertEqual(host.before, "Keep. Word.")
        XCTAssertEqual(host.attempts, [" Word."])
        XCTAssertFalse(keyboard.canUndo)
        XCTAssertFalse(store.handledResults().contains(id))
        XCTAssertEqual(try XCTUnwrap(keyboard.pendingInsert).requestID, id)

        host.onRefusal = nil
        host.before = ""
        keyboard.textChanged(host)
        keyboard.attach(host)
        try await Task.sleep(for: .seconds(2 * FlowTiming.pollInterval))
        XCTAssertEqual(host.attempts, [" Word."], "a writable field and a poll must not retry automatically")
        XCTAssertEqual(host.before, "")
        keyboard.insertPending()
        keyboard.insertPending() // Even a second tap before confirmation must not type twice.
        let retry = try await acknowledgment(mailbox, id)
        XCTAssertEqual(retry, .inserted)
        keyboard.attach(host) // The app still has the old snapshot.
        keyboard.insertPending()
        XCTAssertEqual(host.before, "Word.")
        XCTAssertEqual(host.attempts, [" Word.", "Word."])
        XCTAssertNil(keyboard.pendingInsert)
        XCTAssertTrue(store.handledResults().contains(id))
        XCTAssertTrue(keyboard.canUndo)
        if automatic {
            keyboard.undo()
            XCTAssertEqual(host.before, "")
        } else {
            // This time the move follows confirmation: only Undo goes away.
            host.after = host.before
            host.before = ""
            keyboard.textChanged(host)
            keyboard.attach(host)
            XCTAssertNil(keyboard.pendingInsert)
            XCTAssertTrue(store.handledResults().contains(id))
        }
        XCTAssertFalse(keyboard.canUndo)
    }

    private func acknowledgment(_ mailbox: FlowMailbox, _ id: UUID) async throws -> FlowCommand.Delivery {
        let deadline = ContinuousClock.now + .seconds(3)
        repeat {
            if let receipt = mailbox.receive().first(where: { $0.kind == .ack && $0.requestID == id })?.delivery {
                return receipt
            }
            try await Task.sleep(for: .milliseconds(20))
        } while ContinuousClock.now < deadline
        return try XCTUnwrap(nil, "No delivery acknowledgment for \(id)")
    }

    private final class Field: NSObject, KeyboardHost, UITextDocumentProxy {
        var documentIdentifier = UUID()
        var hostID: String? { documentIdentifier.uuidString }
        var textDocumentProxy: UITextDocumentProxy { self }
        var hasFullAccess = true
        var before = "Keep."
        var after = " Word."
        var attempts: [String] = []
        var onRefusal: (() -> Void)?
        /// The links the keyboard asked iOS to open, and whether iOS "opens" them.
        var opened: [URL] = []
        var opens = true
        var documentContextBeforeInput: String? { before }
        var documentContextAfterInput: String? { after }
        var hasText: Bool { !(before + after).isEmpty }

        func openContainingApp(_ url: URL, completion: @escaping @MainActor (Bool) -> Void) {
            opened.append(url)
            completion(opens)
        }

        func insertText(_ text: String) {
            attempts.append(text)
            if let onRefusal { onRefusal() } else { before += text }
        }
        func deleteBackward() { if !before.isEmpty { before.removeLast() } }

        var selectedText: String? { nil }
        var documentInputMode: UITextInputMode? { nil }
        func setMarkedText(_ markedText: String, selectedRange: NSRange) {}
        func unmarkText() {}
        func adjustTextPosition(byCharacterOffset offset: Int) {}
    }
}
