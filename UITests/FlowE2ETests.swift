import UIKit
import XCTest

/// The whole loop on a simulator, as a person would do it: set up the keyboard in Settings, start a flow session in
/// the app, dictate with the keyboard in another app (Contacts) and see the text typed there.
///
/// The app is a DEBUG build told to play a sound file instead of the microphone (`-DebugAudioFile`), so every run hears
/// the same speech. Run it with `scripts/e2e-simulator.sh`, which makes the sound files and passes these (through
/// `TEST_RUNNER_` variables):
/// - `E2E_AUDIO_EN`, `E2E_AUDIO_HI`: the English and the Hindi + English sound files;
/// - `E2E_EXPECT_EN`, `E2E_EXPECT_HI`: words the typed text must contain (`|` between alternatives, any case);
/// - `E2E_SCREENSHOTS`: a folder for the screenshots (optional; they're attached to the test results too).
final class FlowE2ETests: XCTestCase {
    private let app = XCUIApplication()
    private let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
    private let contacts = XCUIApplication(bundleIdentifier: "com.apple.MobileAddressBook")
    private let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
    private let env = ProcessInfo.processInfo.environment

    override func setUp() {
        continueAfterFailure = false
    }

    // MARK: The steps

    /// Onboarding, then the keyboard added in Settings with Full Access, as the onboarding says.
    func test1SetUpTheKeyboard() throws {
        launchApp(reset: true)
        openSetupGuideIfNeeded()
        XCTAssertTrue(app.staticTexts["Add the keyboard"].waitForExistence(timeout: 5))
        screenshot("01-onboarding")

        addKeyboardInSettings(fullAccess: false)
        let field = newContactField()
        switchToOurKeyboard(in: contacts)
        XCTAssertFalse(contacts.buttons["kb.mic"].exists)
        XCTAssertFalse(contacts.buttons["kb.history"].exists)
        for id in ["kb.shift", "kb.key.h", "kb.key.i", "kb.space", "kb.symbols", "kb.key.2", "kb.key.!", "kb.delete"] {
            contacts.buttons[id].tap()
        }
        XCTAssertTrue(waitUntil { self.typed(field) == "Hi 2" })
        contacts.buttons["kb.globe"].tap()
        XCTAssertTrue(contacts.buttons["kb.symbols"].waitForNonExistence(timeout: 10), "the globe didn't switch keyboards")
        addKeyboardInSettings(fullAccess: true)

        // Settings can terminate the host when it grants the extension Full Access. Start a fresh process without
        // repeating the initial state reset instead of trying to activate a process that may already be gone.
        app.launchArguments = []
        app.launch()
        openSetupGuideIfNeeded()
        screenshot("02-onboarding-keyboard-added")
        app.buttons["onboarding.done"].tap()
        XCTAssertTrue(app.buttons["session.start"].waitForExistence(timeout: 10))
    }

    /// The session screen, the model picker, and a dictation with the keyboard in Contacts.
    func test2DictateInAnotherApp() throws {
        launchApp(audio: env["E2E_AUDIO_EN"])
        startSession()
        let model = app.buttons["session.model"]
        _ = XCTWaiter.wait(for: [expectation(for: NSPredicate(format: "label CONTAINS 'Loaded'"), evaluatedWith: model)], timeout: 60)
        screenshot("03-session-on")

        openModelPicker()
        screenshot("04-model-picker")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        openTab("Flow")

        let field = newContactField()
        switchToOurKeyboard(in: contacts)
        screenshot("05-keyboard-ready")
        setLanguage("English", in: contacts)

        contacts.buttons["kb.mic"].tap()
        XCTAssertTrue(contacts.descendants(matching: .any)["kb.timer"].waitForExistence(timeout: 10), "the keyboard didn't start listening")
        sleep(2)
        screenshot("06-keyboard-listening")
        waitForSpeechToEnd(seconds: 4)
        contacts.buttons["kb.done"].tap()

        let typed = try waitForText(in: field, matching: expectation("E2E_EXPECT_EN", default: "testing|flow"))
        print("E2E typed (English): \(typed)")
        screenshot("07-keyboard-typed-english")

        XCTAssertTrue(contacts.buttons["kb.undo"].isEnabled)
    }

    /// Hindi + English, with the keyboard's language key.
    func test3HindiEnglish() throws {
        launchApp(audio: env["E2E_AUDIO_HI"])
        startSession()

        let field = newContactField()
        switchToOurKeyboard(in: contacts)
        setLanguage("Hindi + English", in: contacts)
        contacts.buttons["kb.mic"].tap()
        XCTAssertTrue(contacts.descendants(matching: .any)["kb.timer"].waitForExistence(timeout: 10))
        waitForSpeechToEnd(seconds: 6)
        screenshot("08-keyboard-listening-hindi")
        contacts.buttons["kb.done"].tap()

        let typed = try waitForText(in: field, matching: expectation("E2E_EXPECT_HI", default: "meeting|request|namaste"))
        print("E2E typed (Hindi + English): \(typed)")
        screenshot("09-keyboard-typed-hindi-english")
        setLanguage("English", in: contacts)
    }

    /// A dictation started in Contacts and finished in Safari is kept in History, not typed into Safari.
    func test4AnotherAppGetsNothingButHistoryKeepsIt() throws {
        launchApp(audio: env["E2E_AUDIO_EN"])
        startSession()

        _ = newContactField()
        switchToOurKeyboard(in: contacts)
        contacts.buttons["kb.mic"].tap()
        XCTAssertTrue(contacts.descendants(matching: .any)["kb.timer"].waitForExistence(timeout: 10))

        // The keyboard comes back in another app while the dictation runs.
        safari.launch()
        let address = safariAddressField()
        address.tap()
        switchToOurKeyboard(in: safari)
        XCTAssertTrue(safari.buttons["kb.done"].waitForExistence(timeout: 10), "the dictation wasn't taken over")
        waitForSpeechToEnd(seconds: 3)
        safari.buttons["kb.done"].tap()
        XCTAssertTrue(safari.buttons["kb.insertPending"].waitForExistence(timeout: 30), "no Insert here chip")
        screenshot("10-keyboard-other-app-history")
        XCTAssertFalse(fieldText(address).localizedCaseInsensitiveContains("testing"))

        // Relaunch the app while the result is still on offer. Its first (off-session) snapshot must not erase it.
        launchApp()
        safari.activate()
        if !safari.descendants(matching: .any)["kb.status"].waitForExistence(timeout: 4) {
            address.tap()
            switchToOurKeyboard(in: safari)
        }
        XCTAssertTrue(safari.buttons["kb.insertPending"].waitForExistence(timeout: 10), "relaunch erased the offer")

        // Insert types it here after all, once: the chip goes.
        safari.buttons["kb.insertPending"].tap()
        let expected = expectation("E2E_EXPECT_EN", default: "testing|flow")
        XCTAssertTrue(waitUntil { self.matches(self.fieldText(address), expected) }, "Insert: \(fieldText(address))")
        XCTAssertTrue(waitUntil { !self.safari.buttons["kb.insertPending"].exists }, "the chip stayed")

        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        openTab("History")
        XCTAssertTrue(app.descendants(matching: .any)["history.item"].firstMatch.waitForExistence(timeout: 10))
        screenshot("11-history")
    }

    /// With the app gone (no session), the keys still type and the mic is there: it opens the app, which turns the
    /// microphone on and starts listening at once, with no button to press. Back in Contacts (as with ◀︎), the keyboard
    /// carries on with that dictation and types it at ✓; the session stays on, so the next tap dictates in place.
    func test5TheMicOpensTheAppWhenNoSessionIsOn() throws {
        launchApp(audio: env["E2E_AUDIO_EN"])
        app.terminate()

        let field = newContactField()
        switchToOurKeyboard(in: contacts)
        let mic = contacts.buttons["kb.mic"]
        XCTAssertTrue(mic.waitForExistence(timeout: 15), "no mic without a session")
        XCTAssertTrue(contacts.staticTexts["kb.micHint"].waitForExistence(timeout: 5), "no hint that the app opens")
        XCTAssertFalse(contacts.staticTexts["kb.status"].label.localizedCaseInsensitiveContains("session"))
        contacts.buttons["kb.mode"].tap()
        let key = contacts.buttons["kb.key.a"]
        XCTAssertTrue(key.waitForExistence(timeout: 5))
        key.tap()
        XCTAssertTrue(waitUntil { self.typed(field) == "a" })
        contacts.buttons["kb.mode"].tap()
        XCTAssertEqual(app.state, .notRunning)
        screenshot("12-keyboard-no-session")

        XCTAssertTrue(mic.waitForExistence(timeout: 5))
        mic.tap()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20), "the keyboard's mic didn't open the app")
        let title = app.staticTexts["handoff.title"]
        XCTAssertTrue(
            waitUntil(timeout: 30) { title.exists && title.label == "Listening — go back to your app" },
            "the app didn't start listening: \(title.exists ? title.label : "no listening screen")")
        XCTAssertFalse(app.buttons["session.start"].isHittable, "a Start button to press")
        screenshot("13-app-listening-go-back")

        goBack(to: contacts)
        XCTAssertTrue(
            contacts.descendants(matching: .any)["kb.timer"].waitForExistence(timeout: 15),
            "the keyboard didn't carry on with the dictation")
        screenshot("13b-keyboard-back-listening")
        waitForSpeechToEnd(seconds: 6)
        contacts.buttons["kb.done"].tap()
        let typed = try waitForText(in: field, matching: expectation("E2E_EXPECT_EN", default: "testing|flow"))
        print("E2E typed after the mic opened the app: \(typed)")
        XCTAssertTrue(typed.hasPrefix("a"), typed)
        XCTAssertFalse(contacts.buttons["kb.insertPending"].exists, "offered instead of typed")
        screenshot("14-keyboard-typed-after-the-app-opened")

        // The session is on now: the mic dictates in place, with no hint that the app opens.
        XCTAssertTrue(mic.waitForExistence(timeout: 30))
        XCTAssertTrue(waitUntil { !self.contacts.staticTexts["kb.micHint"].exists }, "the session didn't stay on")
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        XCTAssertTrue(waitUntil { !title.exists }, "the listening screen stayed after the dictation")
        openTab("Flow")
        XCTAssertTrue(waitForStatus("Session on"))
    }

    /// Back to the app being typed in: the status bar's ◀︎ breadcrumb if the simulator shows it, else the app switch.
    private func goBack(to host: XCUIApplication) {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let candidates = [
            app.statusBars.buttons.matching(NSPredicate(format: "identifier == 'breadcrumb' OR label BEGINSWITH 'Return to'")).firstMatch,
            springboard.statusBars.buttons.matching(NSPredicate(format: "identifier == 'breadcrumb' OR label BEGINSWITH 'Return to'")).firstMatch,
        ]
        if let breadcrumb = candidates.first(where: { $0.exists && $0.isHittable }) {
            breadcrumb.tap()
            if host.wait(for: .runningForeground, timeout: 5) {
                return
            }
        }

        host.activate()
        XCTAssertTrue(host.wait(for: .runningForeground, timeout: 10))
    }

    /// "Dictate to clipboard", the shortcut's link.
    func test6DictateToClipboard() throws {
        launchApp(audio: env["E2E_AUDIO_EN"])
        app.open(URL(string: "speechtotextlocal://dictate/clipboard")!)
        let text = app.staticTexts["clipboard.text"]
        XCTAssertTrue(text.waitForExistence(timeout: 40), "no clipboard result")
        print("E2E clipboard: \(text.label)")
        XCTAssertTrue(matches(text.label, expectation("E2E_EXPECT_EN", default: "testing|flow")))
        screenshot("14-dictate-to-clipboard")
        app.buttons["clipboard.done"].tap()
    }

    /// The keyboard's other keys in Contacts: ✕ throws a dictation away, undo takes the last one out, the clock key
    /// types one from History again, delete and space type, and undo goes once the cursor moves.
    func test7CancelUndoHistoryAndKeys() throws {
        launchApp(audio: env["E2E_AUDIO_EN"])
        startSession()
        let field = newContactField()
        switchToOurKeyboard(in: contacts)
        setLanguage("English", in: contacts)

        contacts.buttons["kb.mic"].tap()
        XCTAssertTrue(contacts.descendants(matching: .any)["kb.timer"].waitForExistence(timeout: 10))
        waitForSpeechToEnd(seconds: 3)
        contacts.buttons["kb.cancel"].tap()
        XCTAssertTrue(contacts.buttons["kb.mic"].waitForExistence(timeout: 10), "✕ didn't go back to the mic")
        sleep(2)
        XCTAssertEqual(typed(field), "", "✕ typed something")
        XCTAssertFalse(contacts.buttons["kb.insertPending"].exists, "✕ offered its text")

        contacts.buttons["kb.mic"].tap()
        XCTAssertTrue(contacts.descendants(matching: .any)["kb.timer"].waitForExistence(timeout: 10))
        waitForSpeechToEnd(seconds: 6)
        contacts.buttons["kb.done"].tap()
        let text = try waitForText(in: field, matching: expectation("E2E_EXPECT_EN", default: "testing|flow"))

        let undo = contacts.buttons["kb.undo"]
        XCTAssertTrue(undo.waitForExistence(timeout: 5) && undo.isEnabled)
        undo.tap()
        XCTAssertTrue(waitUntil { self.typed(field).isEmpty }, "undo left \(typed(field))")

        contacts.buttons["kb.history"].tap()
        let item = contacts.buttons.matching(identifier: "kb.historyItem").firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5), "the keyboard's History is empty")
        screenshot("15-keyboard-history")
        item.tap()
        XCTAssertTrue(waitUntil { !self.typed(field).isEmpty }, "the History item wasn't typed")
        XCTAssertEqual(typed(field).trimmingCharacters(in: .whitespaces), text.trimmingCharacters(in: .whitespaces))

        if contacts.buttons["kb.history"].label == "Close History" {
            contacts.buttons["kb.history"].tap()
        }

        let before = typed(field)
        contacts.buttons["kb.delete"].tap()
        XCTAssertTrue(waitUntil { self.typed(field) == String(before.dropLast()) }, "delete: \(typed(field))")
        contacts.buttons["kb.space"].tap()
        XCTAssertTrue(waitUntil { self.typed(field) == String(before.dropLast()) + " " }, "space: \(typed(field))")
        screenshot("16-keyboard-keys")

        // The cursor moved (a tap in the text): what was typed can't be shown to be where it was, so no undo.
        contacts.buttons["kb.history"].tap()
        XCTAssertTrue(item.waitForExistence(timeout: 5))
        item.tap()
        XCTAssertTrue(waitUntil { undo.isEnabled }, "no undo for the History item")
        let all = typed(field)
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.5)).tap()
        XCTAssertTrue(waitUntil { !undo.isEnabled }, "undo outlived the cursor moving")
        XCTAssertEqual(typed(field), all)
    }

    /// A text box at its length limit (a DEBUG screen in the app, holding "Keep " and the newest dictation in History)
    /// refuses that dictation from the keyboard's History. Undo takes nothing back: the text box already ended with the
    /// same words, which undo deleted before round 4.
    func test7bAFullTextBoxKeepsItsText() throws {
        if historyIsEmpty() {
            // Run on its own: a dictation for History first.
            launchApp(audio: env["E2E_AUDIO_EN"])
            startSession()
            _ = newContactField()
            switchToOurKeyboard(in: contacts)
            contacts.buttons["kb.mic"].tap()
            XCTAssertTrue(contacts.descendants(matching: .any)["kb.timer"].waitForExistence(timeout: 10))
            waitForSpeechToEnd(seconds: 6)
            contacts.buttons["kb.done"].tap()
            XCTAssertTrue(contacts.buttons["kb.mic"].waitForExistence(timeout: 60))
        }

        launchApp(arguments: ["-E2EFullTextBox", "YES"])
        let box = app.textFields["e2e.fullTextBox"]
        XCTAssertTrue(box.waitForExistence(timeout: 10), "no full text box")
        let full = typed(box)
        XCTAssertTrue(full.hasPrefix("Keep ") && full.count > 5, full)
        box.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
        switchToOurKeyboard(in: app)
        app.buttons["kb.history"].tap()
        let item = app.buttons.matching(identifier: "kb.historyItem").firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5), "the keyboard's History is empty")
        item.tap()
        sleep(2)
        XCTAssertEqual(typed(box), full, "the full text box took more text")
        let undo = app.buttons["kb.undo"]
        XCTAssertTrue(undo.waitForExistence(timeout: 5))
        screenshot("16b-full-text-box")
        let offeredUndo = undo.isEnabled
        if offeredUndo {
            undo.tap()
            sleep(1)
        }

        XCTAssertEqual(typed(box), full, "undo deleted text the keyboard never typed")
        XCTAssertFalse(offeredUndo, "undo was offered for text the text box refused")
    }

    func testRefusedDictationStaysAvailableForAnExplicitRetryWithoutHistory() throws {
        func setHistory(_ enabled: Bool) {
            launchApp()
            openTab("Settings")
            let toggle = app.switches["settings.keepHistory"]
            for _ in 0..<5 where !toggle.isHittable { app.swipeUp() }
            XCTAssertTrue(toggle.isHittable)
            if (toggle.value as? String == "1") != enabled {
                toggle.coordinate(withNormalizedOffset: .init(dx: 0.9, dy: 0.5)).tap()
            }
            XCTAssertEqual(toggle.value as? String, enabled ? "1" : "0")
        }

        setHistory(false)
        defer { setHistory(true) }
        launchApp(audio: env["E2E_AUDIO_EN"], arguments: ["-E2EFullTextBox", "YES"])
        app.open(URL(string: "speechtotextlocal://session/start")!)
        let full = app.textFields["e2e.fullTextBox"]
        XCTAssertTrue(full.waitForExistence(timeout: 10))
        XCTAssertEqual(typed(full), "Keep Word.")
        full.tap()
        switchToOurKeyboard(in: app)
        setLanguage("English", in: app)
        app.buttons["kb.mic"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["kb.timer"].waitForExistence(timeout: 10))
        waitForSpeechToEnd(seconds: 6)
        app.buttons["kb.done"].tap()

        let chip = app.buttons["kb.insertPending"]
        XCTAssertTrue(chip.waitForExistence(timeout: 30), "automatic refusal consumed the transcript")
        let text = String(chip.label.dropFirst("Insert: ".count))
        XCTAssertTrue(matches(text, expectation("E2E_EXPECT_EN", default: "testing|flow")), text)
        let refusals = app.staticTexts["e2e.refusals"]
        let count = try XCTUnwrap(Int(refusals.label))
        XCTAssertGreaterThan(count, 0)
        sleep(2)
        XCTAssertEqual(Int(refusals.label), count, "polling retried automatically")
        chip.tap()
        XCTAssertTrue(waitUntil { Int(refusals.label) == count + 1 })
        XCTAssertTrue(chip.waitForExistence(timeout: 5), "manual refusal consumed the transcript")
        XCTAssertEqual(typed(full), "Keep Word.")
        XCTAssertFalse(app.buttons["kb.undo"].isEnabled)
        let delivery = app.staticTexts["session.lastDelivery"]
        XCTAssertTrue(waitUntil { delivery.label.contains("left for you to insert") }, delivery.label)

        let destination = app.textFields["e2e.retryField"]
        destination.tap()
        switchToOurKeyboard(in: app)
        XCTAssertTrue(chip.waitForExistence(timeout: 5))
        XCTAssertEqual(typed(destination), "", "switching fields must not retry automatically")
        chip.tap()
        XCTAssertTrue(waitUntil { self.typed(destination) == text && !chip.exists }, "Expected \(text); got \(typed(destination))")
        XCTAssertTrue(waitUntil { delivery.label.contains("typed into your app") }, delivery.label)
        sleep(2)
        XCTAssertEqual(typed(destination), text, "the retry inserted more than once")
        XCTAssertFalse(chip.exists)
    }

    /// The in-app dictation pad, which records without a session.
    func test8DictationPad() throws {
        launchApp(audio: env["E2E_AUDIO_EN"])
        openTab("Dictate")
        let text = app.textViews["pad.text"]
        XCTAssertTrue(text.waitForExistence(timeout: 10))
        clearPad(text)

        app.buttons["pad.mic"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["pad.preview"].waitForExistence(timeout: 10), "the pad didn't start")
        waitForSpeechToEnd(seconds: 6)
        screenshot("17-dictation-pad-listening")
        app.buttons["pad.mic"].tap()
        let typedText = try waitForText(in: text, matching: expectation("E2E_EXPECT_EN", default: "testing|flow"))
        print("E2E pad: \(typedText)")
        XCTAssertTrue(app.descendants(matching: .any)["pad.preview"].waitForNonExistence(timeout: 10))
        screenshot("18-dictation-pad")
    }

    /// The App Shortcuts, run from the Shortcuts app as the Action button runs them: "Start dictation session",
    /// "Dictate to clipboard" and "End dictation session". iOS runs an app's shortcuts only when the app is signed by a
    /// team: a simulator build signed to run locally gets "Unable to run App Shortcut" (linkd: "Couldn't find
    /// AppShortcutsProvider"), so then the test checks the three are listed and is skipped there.
    func test9AppShortcuts() throws {
        launchApp(audio: env["E2E_AUDIO_EN"])
        app.terminate()

        let shortcuts = XCUIApplication(bundleIdentifier: "com.apple.shortcuts")
        shortcuts.launch()
        // A fresh simulator's Shortcuts (iOS 27) first shows "What's New in Shortcuts".
        let whatsNew = shortcuts.buttons["Continue"]
        if whatsNew.waitForExistence(timeout: 3) {
            whatsNew.tap()
        }

        let start = shortcut("Start dictation session", in: shortcuts)
        if !start.waitForExistence(timeout: 10) {
            // Shortcuts opens where it was left; the apps' shortcuts are under All Shortcuts.
            shortcuts.tabBars.buttons["Library"].tap()
            shortcuts.staticTexts["All Shortcuts"].firstMatch.tap()
        }

        XCTAssertTrue(start.waitForExistence(timeout: 10), "the app's shortcuts aren't in Shortcuts")
        XCTAssertTrue(shortcut("Dictate to clipboard", in: shortcuts).exists)
        XCTAssertTrue(shortcut("End dictation session", in: shortcuts).exists)
        screenshot("19-shortcuts-app")
        start.tap()
        let refused = shortcuts.alerts["Unable to run App Shortcut"]
        if refused.waitForExistence(timeout: 5) {
            screenshot("19b-shortcut-refused-unsigned-build")
            refused.buttons.firstMatch.tap()
            throw XCTSkip("Listed, but iOS runs no App Shortcut of an app not signed by a team. Run them on a device.")
        }

        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 15), "Start dictation session didn't open the app")
        XCTAssertTrue(waitForStatus("Session on"), "Start dictation session didn't start a session")
        screenshot("20-session-started-by-shortcut")

        shortcuts.activate()
        let clipboard = shortcut("Dictate to clipboard", in: shortcuts)
        XCTAssertTrue(clipboard.waitForExistence(timeout: 10))
        clipboard.tap()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 15), "Dictate to clipboard didn't open the app")
        let text = app.staticTexts["clipboard.text"]
        XCTAssertTrue(text.waitForExistence(timeout: 40), "no clipboard result")
        print("E2E shortcut clipboard: \(text.label)")
        XCTAssertTrue(matches(text.label, expectation("E2E_EXPECT_EN", default: "testing|flow")))
        app.buttons["clipboard.done"].tap()

        shortcuts.activate()
        let end = shortcut("End dictation session", in: shortcuts)
        XCTAssertTrue(end.waitForExistence(timeout: 10))
        end.tap()
        sleep(3)
        screenshot("21-shortcut-ended-session")
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 15))
        XCTAssertTrue(waitForStatus("Session off"), "End dictation session didn't end the session")
    }

    /// The "Dictation session" control, added to Control Center and used on the Lock Screen with the app in the
    /// background, as the Action button would: on shows the Live Activity and turns the microphone on, off ends the
    /// session and the Live Activity. Then on again, and the Live Activity's End ends it. (iOS 18 and later.)
    func test10ControlAndLiveActivity() throws {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        launchApp(audio: env["E2E_AUDIO_EN"])
        openTab("Flow")
        XCTAssertTrue(waitForStatus("Session off"), "a session was already on")
        XCUIDevice.shared.press(.home)
        sleep(2)
        addSessionControl(springboard)

        XCUIDevice.shared.perform(NSSelectorFromString("pressLockButton"))
        sleep(2)
        XCUIDevice.shared.press(.home)
        sleep(2)
        openControlCenter(springboard)
        let control = sessionControl(springboard)
        guard control.waitForExistence(timeout: 5) else {
            saveHierarchy(springboard, "22-control-not-found")
            return XCTFail("no Dictation session control in Control Center")
        }

        screenshot("22-lock-screen-control-off")
        control.tap()
        sleep(3)
        saveHierarchy(springboard, "23-control-on")
        closeControlCenterOnLockScreen(springboard)
        let end = springboard.buttons["End dictation session"].firstMatch
        XCTAssertTrue(end.waitForExistence(timeout: 15), "the control didn't show the Live Activity")
        XCTAssertTrue(springboard.staticTexts["Mic on"].waitForExistence(timeout: 15), "the Live Activity doesn't say the microphone is on")
        screenshot("23-lock-screen-live-activity-mic-on")
        saveHierarchy(springboard, "23-lock-screen-live-activity-mic-on")

        openControlCenter(springboard)
        let on = sessionControl(springboard)
        XCTAssertTrue(on.waitForExistence(timeout: 5))
        XCTAssertTrue("\(on.label) \(on.value ?? "")".contains("Mic on"), "the control doesn't show the session on: \(on.label) \(on.value ?? "")")
        screenshot("24-lock-screen-control-on")
        on.tap()
        sleep(3)
        closeControlCenterOnLockScreen(springboard)
        XCTAssertTrue(end.waitForNonExistence(timeout: 15), "turning the control off didn't end the Live Activity")
        screenshot("25-lock-screen-control-turned-off")

        openControlCenter(springboard)
        sessionControl(springboard).tap()
        sleep(3)
        closeControlCenterOnLockScreen(springboard)
        XCTAssertTrue(end.waitForExistence(timeout: 15), "the control didn't show the Live Activity again")
        end.tap()
        XCTAssertTrue(end.waitForNonExistence(timeout: 15), "End in the Live Activity didn't end the session")
        screenshot("26-lock-screen-live-activity-ended")

        unlock(springboard)
        app.activate()
        openTab("Flow")
        XCTAssertTrue(waitForStatus("Session off"), "the session is still on")
    }

    /// A shortcut's tile in the Shortcuts app: its icon is the button that runs it (the title under it isn't).
    private func shortcut(_ title: String, in shortcuts: XCUIApplication) -> XCUIElement {
        shortcuts.otherElements[title].buttons.firstMatch
    }

    func testPrivacyInformationIsAvailableOffline() {
        launchApp()
        openTab("Settings")
        let privacy = app.buttons["settings.privacy"]
        for _ in 0..<5 where !privacy.isHittable { app.swipeUp() }
        XCTAssertTrue(privacy.isHittable)
        privacy.tap()
        XCTAssertTrue(app.navigationBars["Privacy & data use"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["privacy.history"].exists)
        let expected = env["E2E_EXPECT_POLICY_LINK"] ?? "1"
        let link = app.descendants(matching: .any)["privacy.policy"].firstMatch
        XCTAssertEqual(link.exists, expected == "1", "configured publisher policy link")
        if expected == "1" {
            XCTAssertEqual(link.label, "Publisher's privacy policy")
        }
        print("Checked publisher policy link: expected \(expected), present \(link.exists)")
        // Only a publication smoke opens the browser; the normal Settings test stays offline.
        if env["E2E_OPEN_PUBLISHED_POLICY"] == "1" {
            link.tap()
            XCTAssertTrue(safari.wait(for: .runningForeground, timeout: 15))
            let heading = safari.webViews.descendants(matching: .any)["Privacy policy"].firstMatch
            XCTAssertTrue(heading.waitForExistence(timeout: 30), "the published policy did not open")
        }
    }

    /// My words on the Flow tab, where a first-time user sees them: added there, a word is in Settings › My words (the
    /// same list); changed and removed there, it's gone from both.
    func testMyWordsOnTheFlowTab() throws {
        launchApp()
        openTab("Flow")
        XCTAssertTrue(app.staticTexts["words.title"].waitForExistence(timeout: 5), "no My words on the Flow tab")
        let field = app.textFields["words.new"]
        for _ in 0..<5 where !field.isHittable { app.swipeUp() }
        typeWithTheSystemKeyboard("Kubernetes", into: field)
        app.buttons["words.add"].tap()
        let word = app.buttons.matching(NSPredicate(format: "label == 'Kubernetes'")).firstMatch
        XCTAssertTrue(word.waitForExistence(timeout: 5), "not added")
        XCTAssertEqual(typed(field), "", "the field didn't clear")
        field.typeText("\n")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), "the keyboard stayed")
        screenshot("27-my-words-flow-tab")

        // Changed in place.
        for _ in 0..<5 where !word.isHittable { app.swipeUp() }
        word.tap()
        let edit = app.alerts.textFields.firstMatch
        XCTAssertTrue(edit.waitForExistence(timeout: 5), "no way to change the word")
        edit.typeText(" Pods")
        app.alerts.buttons["Save"].firstMatch.tap()
        let changed = app.buttons.matching(NSPredicate(format: "label == 'Kubernetes Pods'")).firstMatch
        XCTAssertTrue(changed.waitForExistence(timeout: 5), "not changed")
        _ = app.keyboards.firstMatch.waitForNonExistence(timeout: 5)

        openMyWordsInSettings()
        XCTAssertTrue(app.staticTexts["Kubernetes Pods"].waitForExistence(timeout: 5), "not in Settings › My words")
        app.navigationBars.buttons.element(boundBy: 0).tap()

        openTab("Flow")
        let remove = app.buttons.matching(NSPredicate(format: "label == 'Remove Kubernetes Pods'")).firstMatch
        for _ in 0..<5 where !remove.isHittable { app.swipeUp() }
        remove.tap()
        XCTAssertTrue(changed.waitForNonExistence(timeout: 5), "not removed")
        openMyWordsInSettings()
        XCTAssertFalse(app.staticTexts["Kubernetes Pods"].exists, "still in Settings › My words")
        app.navigationBars.buttons.element(boundBy: 0).tap()
    }

    /// Settings › My words (iOS 26 leaves rows below the fold out of the accessibility tree: scrolled to first).
    private func openMyWordsInSettings() {
        openTab("Settings")
        let row = app.buttons["settings.vocabulary"]
        for _ in 0..<5 where !row.isHittable { app.swipeUp() }
        row.tap()
        XCTAssertTrue(app.navigationBars["My words"].waitForExistence(timeout: 5), "Settings › My words didn't open")
    }

    /// Types with the system keyboard (XCUITest can't type through ours), switching to it with 🌐 if ours is up.
    private func typeWithTheSystemKeyboard(_ text: String, into field: XCUIElement) {
        field.tap()
        let ours = app.descendants(matching: .any)["kb.status"]
        for _ in 0..<3 where ours.waitForExistence(timeout: 2) {
            app.buttons["kb.globe"].tap()
            _ = ours.waitForNonExistence(timeout: 3)
        }

        field.typeText(text)
    }

    /// Not a check of its own: holds an idle session (no dictation) with the app in the background for
    /// `E2E_IDLE_SECONDS`, so its CPU can be sampled from outside (`top`); then checks the session is still on. Skipped
    /// unless that's set.
    func testZIdleSessionForSampling() throws {
        guard let seconds = env["E2E_IDLE_SECONDS"].flatMap(UInt32.init) else {
            throw XCTSkip("Only for sampling an idle session's CPU: set E2E_IDLE_SECONDS.")
        }

        launchApp(audio: env["E2E_AUDIO_EN"])
        startSession()
        XCUIDevice.shared.press(.home)
        sleep(seconds)
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        XCTAssertTrue(waitForStatus("Session on"), "the idle session didn't stay on")
    }

    /// Settings › Acknowledgements: the engines' versions and the engines' and models' licence notices.
    func testAcknowledgements() throws {
        launchApp()
        openTab("Settings")
        let link = app.buttons["settings.acknowledgements"]
        for _ in 0..<5 where !link.isHittable {
            app.swipeUp()
        }

        link.tap()
        let notices = app.textViews["acknowledgements.text"]
        XCTAssertTrue(notices.waitForExistence(timeout: 10), "no Acknowledgements")
        let text = notices.value as? String ?? ""
        for name in ["whisper.cpp", "sherpa-onnx", "ONNX Runtime", "Parakeet", "Hindi2Hinglish", "Silero"] {
            XCTAssertTrue(text.contains(name), "the notices don't mention \(name)")
        }

        XCTAssertTrue(app.staticTexts["whisper.cpp"].exists, "no whisper.cpp version")
        screenshot("22-acknowledgements")
    }

    // MARK: Every model

    func testModel1EnglishFast() throws {
        try dictate(with: .englishFast)
    }

    func testModel2EnglishLive() throws {
        #if targetEnvironment(simulator)
        throw XCTSkip("English, live is Apple's on-device dictation model, which doesn't run in the Simulator: test it on an iPhone.")
        #else
        try dictate(with: .englishLive)
        #endif
    }

    func testModel3EnglishAccurate() throws {
        try dictate(with: .englishAccurate)
    }

    func testModel4HindiEnglishFast() throws {
        try dictate(with: .hindiEnglishFast)
    }

    func testModel5HindiEnglishAccurate() throws {
        try dictate(with: .hindiEnglishAccurate)
    }

    /// A model of the real engines, as the model picker lists it.
    private struct ModelCase {
        let language: String
        /// `models.<id>` in the picker.
        let id: String
        /// What the keyboard shows once the app has it loaded.
        let label: String
        let english: Bool
        /// For the text, after the dictation is stopped.
        let timeout: TimeInterval

        static let englishFast = ModelCase(
            language: "English", id: "english.fast", label: "English", english: true, timeout: 60)
        static let englishLive = ModelCase(
            language: "English", id: "english.live", label: "English, live (types as you speak)", english: true,
            timeout: 60)
        static let englishAccurate = ModelCase(
            language: "English", id: "english.accurate", label: "English, accurate (slower; needs 6 GB+ memory)",
            english: true, timeout: 120)
        static let hindiEnglishFast = ModelCase(
            language: "Hindi + English", id: "hindiEnglish.fast", label: "Hindi + English (typed in Roman letters)",
            english: false, timeout: 120)
        // On the CPU, several seconds per second of speech.
        static let hindiEnglishAccurate = ModelCase(
            language: "Hindi + English", id: "hindiEnglish.accurate",
            label: "Hindi + English, accurate (much slower; needs 8 GB+ memory)", english: false, timeout: 600)
    }

    /// Picks the model, dictates in the app's pad (the app on screen), then with the keyboard in Contacts (a flow
    /// session, the app in the background: CPU only).
    private func dictate(with model: ModelCase) throws {
        let expected = model.english
            ? expectation("E2E_EXPECT_EN", default: "testing|flow")
            : expectation("E2E_EXPECT_HI", default: "meeting|request|namaste")
        let name = model.id.replacingOccurrences(of: ".", with: "-")
        let pauseFixture = model.id == "english.live" ? env["E2E_AUDIO_EN_PAUSE"] : nil
        let exact = "The meeting starts at nine. Please send the notes today."
        launchApp(audio: pauseFixture ?? env[model.english ? "E2E_AUDIO_EN" : "E2E_AUDIO_HI"])
        addTeardownBlock { [self] in
            // Back to the fast models and English, as a new install has them.
            launchApp()
            pickModel(.hindiEnglishFast)
            pickModel(.englishFast)
        }

        pickModel(model, screenshot: "model-\(name)-picker")

        openTab("Dictate")
        let pad = app.textViews["pad.text"]
        XCTAssertTrue(pad.waitForExistence(timeout: 10))
        clearPad(pad)
        XCTAssertEqual(app.buttons["pad.language"].label, "Language: \(model.language)")
        app.buttons["pad.mic"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["pad.preview"].waitForExistence(timeout: 30), "the pad didn't start")
        waitForSpeechToEnd(seconds: 7)
        app.buttons["pad.mic"].tap()
        var stopped = Date()
        XCTAssertTrue(app.descendants(matching: .any)["pad.preview"].waitForNonExistence(timeout: model.timeout))
        let inApp = self.typed(pad)
        if pauseFixture != nil {
            XCTAssertEqual(inApp, exact)
        } else {
            XCTAssertTrue(matches(inApp, expected), inApp)
        }
        print("E2E \(model.id) in the app (\(Int(Date().timeIntervalSince(stopped))) s after stopping): \(inApp)")
        screenshot("model-\(name)-pad")

        startSession()
        let field = newContactField()
        switchToOurKeyboard(in: contacts)
        setLanguage(model.language, in: contacts)
        let status = contacts.descendants(matching: .any)["kb.status"]
        XCTAssertTrue(waitUntil(timeout: 180) { status.label == model.label }, "the keyboard shows \"\(status.label)\"")
        contacts.buttons["kb.mic"].tap()
        XCTAssertTrue(contacts.descendants(matching: .any)["kb.timer"].waitForExistence(timeout: 30), "the keyboard didn't start listening")
        waitForSpeechToEnd(seconds: 7)
        contacts.buttons["kb.done"].tap()
        stopped = Date()
        XCTAssertTrue(contacts.buttons["kb.done"].waitForNonExistence(timeout: model.timeout))
        XCTAssertTrue(contacts.buttons["kb.mic"].waitForExistence(timeout: model.timeout))
        let typed = self.typed(field)
        if pauseFixture != nil {
            XCTAssertEqual(typed, exact)
        } else {
            XCTAssertTrue(matches(typed, expected), typed)
        }
        print("E2E \(model.id) keyboard (\(Int(Date().timeIntervalSince(stopped))) s after ✓): \(typed)")
        screenshot("model-\(name)-keyboard")
    }

    private func pickModel(_ model: ModelCase, screenshot name: String? = nil) {
        openModelPicker()
        let language = app.segmentedControls.buttons[model.language]
        XCTAssertTrue(language.waitForExistence(timeout: 5))
        language.tap()
        let row = app.buttons["models.\(model.id)"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        XCTAssertTrue(waitUntil(timeout: 5) { row.isSelected }, "\(model.id) wasn't picked")
        if let name {
            screenshot(name)
        }

        app.navigationBars.buttons.element(boundBy: 0).tap()
    }

    private func clearPad(_ pad: XCUIElement) {
        let clear = app.buttons["Clear"]
        if !typed(pad).isEmpty, clear.exists, clear.isEnabled {
            clear.tap()
        }
    }

    // MARK: The app

    private func launchApp(reset: Bool = false, audio: String? = nil, arguments extra: [String] = []) {
        app.terminate()
        var arguments = extra
        if reset {
            arguments += ["-ResetState", "YES"]
        }

        if let audio, !audio.isEmpty {
            arguments += ["-DebugAudioFile", audio]
        }

        app.launchArguments = arguments
        app.launch()
        if app.buttons["onboarding.done"].waitForExistence(timeout: 5), !reset {
            app.buttons["onboarding.done"].tap()
        }
    }

    /// Taps a tab, again if the tap landed while the app was still coming to the front.
    private func openTab(_ name: String) {
        // The regular-width floating tab strip exposes ordinary buttons, not a tab bar.
        let tab = UIDevice.current.userInterfaceIdiom == .pad ? app.buttons[name].firstMatch : app.tabBars.buttons[name]
        XCTAssertTrue(tab.waitForExistence(timeout: 10), "no \(name) tab")
        for _ in 0..<3 where !tab.isSelected {
            tab.tap()
            _ = XCTWaiter.wait(for: [expectation(for: NSPredicate(format: "isSelected == true"), evaluatedWith: tab)], timeout: 3)
        }

        XCTAssertTrue(tab.isSelected, "the \(name) tab didn't open")
    }

    private func historyIsEmpty() -> Bool {
        launchApp()
        openTab("History")
        return !app.descendants(matching: .any)["history.item"].firstMatch.waitForExistence(timeout: 5)
    }

    private func startSession() {
        openTab("Flow")
        let start = app.buttons["session.start"]
        if start.waitForExistence(timeout: 5) {
            start.tap()
        }

        XCTAssertTrue(waitForStatus("Session on"), "the session didn't start")
    }

    private func waitForStatus(_ title: String, timeout: TimeInterval = 20) -> Bool {
        let status = app.staticTexts["session.status"]
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if status.exists && status.label == title {
                return true
            }

            usleep(250_000)
        }

        return false
    }

    private func openModelPicker() {
        openTab("Settings")
        let models = app.buttons["settings.models"]
        XCTAssertTrue(models.waitForExistence(timeout: 5))
        models.tap()
        XCTAssertTrue(app.descendants(matching: .any)["models.language"].waitForExistence(timeout: 5))
    }

    // MARK: Settings

    private func openSetupGuideIfNeeded() {
        let done = app.buttons["onboarding.done"]
        if !done.waitForExistence(timeout: 3) {
            openTab("Settings")
            let guide = app.buttons["settings.setup"]
            for _ in 0..<4 where !guide.isHittable { app.swipeUp() }
            guide.tap()
        }
        XCTAssertTrue(done.waitForExistence(timeout: 10))
    }

    private func addKeyboardInSettings(fullAccess enabled: Bool) {
        settings.terminate()
        settings.launch()
        settings.buttons["com.apple.settings.general"].tap()
        settings.buttons["Keyboard"].firstMatch.tap()
        settings.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Keyboards'")).firstMatch.tap()
        let ours = settings.staticTexts["com.speechtotextlocal.app.keyboard"]
        if !ours.waitForExistence(timeout: 3) {
            settings.buttons["AddNewKeyboard"].tap()
            let choice = settings.cells["com.speechtotextlocal.app"]
            XCTAssertTrue(choice.waitForExistence(timeout: 5))
            choice.tap()
            // On a fresh simulator the first tap can land during the Add New Keyboard sheet's entrance.
            if !ours.waitForExistence(timeout: 3), choice.isHittable {
                choice.tap()
            }
            XCTAssertTrue(ours.waitForExistence(timeout: 10), "the keyboard wasn't added")
        }

        screenshot("01b-settings-keyboards")
        ours.tap()
        let fullAccess = settings.switches["Allow Full Access"]
        XCTAssertTrue(fullAccess.waitForExistence(timeout: 5))
        if (fullAccess.value as? String) != (enabled ? "1" : "0") {
            // The switch is at the right end of its row.
            fullAccess.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
            if enabled {
                let allow = settings.alerts.buttons["Allow"]
                XCTAssertTrue(allow.waitForExistence(timeout: 5))
                screenshot("01c-settings-full-access")
                allow.tap()
            }
        }

        XCTAssertEqual(fullAccess.value as? String, enabled ? "1" : "0")
    }

    // MARK: Contacts and Safari

    /// A new contact's First name, with the keyboard up.
    private func newContactField() -> XCUIElement {
        contacts.terminate()
        contacts.launch()
        let add = contacts.buttons["Add"]
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        add.tap()
        let field = contacts.textFields["First name"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        return field
    }

    private func safariAddressField() -> XCUIElement {
        for candidate in [safari.textFields["Address"], safari.textFields["TabBarItemTitle"], safari.buttons["Address"]] {
            if candidate.waitForExistence(timeout: 3) {
                return candidate
            }
        }

        let any = safari.textFields.firstMatch
        XCTAssertTrue(any.waitForExistence(timeout: 5), "Safari has no address field")
        return any
    }

    /// Switches with 🌐 until ours is up (the keyboard the field had last comes first).
    private func switchToOurKeyboard(in host: XCUIApplication) {
        let ours = host.descendants(matching: .any)["kb.status"]
        for _ in 0..<4 {
            if ours.waitForExistence(timeout: 4) {
                return
            }

            dismissFirstRunTips(in: host)
            let next = host.buttons["Next keyboard"]
            if next.exists {
                next.tap()
            }
        }

        XCTAssertTrue(ours.waitForExistence(timeout: 5), "our keyboard didn't come up\n\(host.debugDescription)")
    }

    /// The system keyboard's one-time cards ("slide to type"; on iOS 26 with an Indian region, "Type English and
    /// Hindi"), and Safari's first-run search card, cover the keys.
    private func dismissFirstRunTips(in host: XCUIApplication) {
        for container in ["UIContinuousPathIntroductionView", "UniversalSearchFirstTimeExperienceView"] {
            let tip = host.descendants(matching: .any)[container]
            if tip.exists {
                let proceed = tip.buttons["Continue"].exists ? tip.buttons["Continue"] : host.buttons["Continue"].firstMatch
                if proceed.exists {
                    proceed.tap()
                }
            }
        }

        // The bilingual card has no identifier of its own.
        let bilingual = host.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Type English and '")).firstMatch
        if bilingual.exists, host.buttons["Continue"].firstMatch.exists {
            host.buttons["Continue"].firstMatch.tap()
        }
    }

    private func setLanguage(_ title: String, in host: XCUIApplication) {
        let key = host.buttons["kb.language"]
        XCTAssertTrue(key.waitForExistence(timeout: 5))
        // "Language: English. Switch to Hindi + English"
        for _ in 0..<2 where !key.label.hasPrefix("Language: \(title).") {
            key.tap()
            sleep(1)
        }

        XCTAssertTrue(key.label.hasPrefix("Language: \(title)."), key.label)
    }

    private func waitForSpeechToEnd(seconds: UInt32) {
        sleep(seconds)
    }

    // MARK: Checks

    private func expectation(_ key: String, default fallback: String) -> String {
        let value = env[key] ?? ""
        return value.isEmpty ? fallback : value
    }

    /// `|` between alternatives, `&` between words that must all be there: "pull request&commit|testing".
    private func matches(_ text: String, _ alternatives: String) -> Bool {
        alternatives.split(separator: "|").contains { alternative in
            alternative.split(separator: "&").allSatisfy {
                text.localizedCaseInsensitiveContains($0.trimmingCharacters(in: .whitespaces))
            }
        }
    }

    private func fieldText(_ field: XCUIElement) -> String {
        (field.value as? String) ?? ""
    }

    /// The field's text, not its placeholder.
    private func typed(_ field: XCUIElement) -> String {
        let value = fieldText(field)
        return value == field.placeholderValue ? "" : value
    }

    private func waitUntil(timeout: TimeInterval = 10, _ condition: @escaping () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if condition() {
                return true
            }

            usleep(300_000)
        }

        return condition()
    }

    @discardableResult
    private func waitForText(in field: XCUIElement, matching alternatives: String, timeout: TimeInterval = 60) throws -> String {
        let end = Date().addingTimeInterval(timeout)
        var text = ""
        while Date() < end {
            text = fieldText(field)
            if matches(text, alternatives) {
                return text
            }

            usleep(500_000)
        }

        XCTFail("the field has \"\(text)\", expected one of \(alternatives)")
        return text
    }

    // MARK: Control Center and the Lock Screen

    private static let sessionControlKind = "com.speechtotextlocal.app.control.session"

    private func sessionControl(_ springboard: XCUIApplication) -> XCUIElement {
        springboard.buttons.matching(NSPredicate(
            format: "identifier == %@ OR label BEGINSWITH %@", Self.sessionControlKind, "Dictation")).firstMatch
    }

    /// Control Center › + › Add a Control › "Dictation session", unless it's there already.
    private func addSessionControl(_ springboard: XCUIApplication) {
        closeControlCenter(springboard)
        openControlCenter(springboard)
        guard !sessionControl(springboard).exists else {
            closeControlCenter(springboard)
            return
        }

        let plus = springboard.buttons["Add Controls"].firstMatch
        XCTAssertTrue(plus.waitForExistence(timeout: 5), "no 'Add Controls' in Control Center")
        plus.tap()
        sleep(2)
        let add = springboard.buttons["Add a Control"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 5), "Control Center didn't enter edit mode")
        add.tap()
        sleep(2)
        let search = springboard.searchFields["Search Controls"].firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5), "the controls gallery didn't open")
        search.tap()
        search.typeText("ThumbFree")
        sleep(2)
        let control = springboard.buttons[Self.sessionControlKind].firstMatch
        guard control.waitForExistence(timeout: 5) else {
            saveHierarchy(springboard, "22-control-gallery")
            return XCTFail("'Dictation session' isn't in the controls gallery")
        }

        screenshot("22a-control-gallery")
        control.tap()
        sleep(2)
        if springboard.buttons["Add a Control"].exists {
            XCUIDevice.shared.press(.home)
            sleep(2)
        }

        closeControlCenter(springboard)
    }

    private func openControlCenter(_ springboard: XCUIApplication) {
        let from = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.005))
        let to = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.6))
        from.press(forDuration: 0.1, thenDragTo: to)
        sleep(2)
    }

    private func closeControlCenterOnLockScreen(_ springboard: XCUIApplication) {
        let from = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.995))
        let to = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
        from.press(forDuration: 0.05, thenDragTo: to)
        sleep(2)
    }

    /// Leaves the controls gallery and Control Center's edit mode, then closes Control Center.
    private func closeControlCenter(_ springboard: XCUIApplication) {
        for _ in 0..<5 {
            let close = springboard.buttons["Close"].firstMatch
            if springboard.searchFields["Search Controls"].exists, close.exists {
                close.tap()
            } else if springboard.buttons["Add a Control"].exists {
                XCUIDevice.shared.press(.home)
            } else if springboard.buttons["Add Controls"].exists {
                closeControlCenterOnLockScreen(springboard)
            } else {
                return
            }

            sleep(2)
        }

        XCTAssertFalse(springboard.buttons["Add Controls"].exists, "Control Center is still open")
    }

    private func unlock(_ springboard: XCUIApplication) {
        XCUIDevice.shared.press(.home)
        sleep(1)
        let from = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98))
        let to = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
        from.press(forDuration: 0.05, thenDragTo: to)
        sleep(2)
    }

    /// The accessibility tree next to the screenshots, to see why an element wasn't found.
    private func saveHierarchy(_ target: XCUIApplication, _ name: String) {
        let text = target.debugDescription
        let attachment = XCTAttachment(string: text)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let folder = env["E2E_SCREENSHOTS"], !folder.isEmpty {
            try? text.write(
                to: URL(fileURLWithPath: folder).appendingPathComponent("\(name).txt"), atomically: true, encoding: .utf8)
        }
    }

    private func screenshot(_ name: String) {
        // The screen can lag the accessibility tree by a few frames.
        usleep(800_000)
        let shot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let folder = env["E2E_SCREENSHOTS"], !folder.isEmpty {
            try? shot.pngRepresentation.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(name).png"))
        }
    }
}
