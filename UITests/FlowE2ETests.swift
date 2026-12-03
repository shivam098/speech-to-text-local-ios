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
        XCTAssertTrue(app.otherElements["onboarding.keyboard"].waitForExistence(timeout: 10) ||
                      app.staticTexts["Add the keyboard"].waitForExistence(timeout: 5))
        screenshot("01-onboarding")

        addKeyboardInSettings()

        app.activate()
        // The app notices Full Access once the keyboard has been shown with it; the step list updates when the app
        // comes back.
        XCTAssertTrue(app.buttons["onboarding.done"].waitForExistence(timeout: 10))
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

        let typed = try waitForText(in: field, matching: expectation("E2E_EXPECT_HI", default: "yeh|stub"))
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

        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        openTab("History")
        XCTAssertTrue(app.descendants(matching: .any)["history.item"].firstMatch.waitForExistence(timeout: 10))
        screenshot("11-history")
    }

    /// With the app gone, the keyboard's "Start session" opens it and starts one.
    func test5TheKeyboardStartsASessionWhenTheAppIsGone() throws {
        launchApp(audio: env["E2E_AUDIO_EN"])
        app.terminate()

        _ = newContactField()
        switchToOurKeyboard(in: contacts)
        let start = contacts.buttons["kb.startSession"]
        XCTAssertTrue(start.waitForExistence(timeout: 15), "the keyboard didn't notice the app is gone")
        screenshot("12-keyboard-no-session")
        start.tap()

        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 15), "the keyboard didn't open the app")
        XCTAssertTrue(app.descendants(matching: .any)["session.goBack"].waitForExistence(timeout: 10))
        XCTAssertTrue(waitForStatus("Session on"))
        screenshot("13-session-started-from-keyboard")

        contacts.activate()
        XCTAssertTrue(contacts.buttons["kb.mic"].waitForExistence(timeout: 15))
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
    /// types one from History again, and delete and space type.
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
    }

    /// The in-app dictation pad, which records without a session.
    func test8DictationPad() throws {
        launchApp(audio: env["E2E_AUDIO_EN"])
        openTab("Dictate")
        let text = app.textViews["pad.text"]
        XCTAssertTrue(text.waitForExistence(timeout: 10))
        if !typed(text).isEmpty, app.buttons["Clear"].exists, app.buttons["Clear"].isEnabled {
            app.buttons["Clear"].tap()
        }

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

    // MARK: The app

    private func launchApp(reset: Bool = false, audio: String? = nil) {
        app.terminate()
        var arguments: [String] = []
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
        let tab = app.tabBars.buttons[name]
        XCTAssertTrue(tab.waitForExistence(timeout: 10), "no \(name) tab")
        for _ in 0..<3 where !tab.isSelected {
            tab.tap()
            _ = XCTWaiter.wait(for: [expectation(for: NSPredicate(format: "isSelected == true"), evaluatedWith: tab)], timeout: 3)
        }

        XCTAssertTrue(tab.isSelected, "the \(name) tab didn't open")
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

    private func addKeyboardInSettings() {
        settings.terminate()
        settings.launch()
        settings.buttons["com.apple.settings.general"].tap()
        settings.buttons["Keyboard"].firstMatch.tap()
        settings.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Keyboards'")).firstMatch.tap()
        let ours = settings.staticTexts["com.speechtotextlocal.app.keyboard"]
        if !ours.waitForExistence(timeout: 3) {
            settings.buttons["AddNewKeyboard"].tap()
            settings.staticTexts["com.speechtotextlocal.app"].tap()
            XCTAssertTrue(ours.waitForExistence(timeout: 5), "the keyboard wasn't added")
        }

        screenshot("01b-settings-keyboards")
        ours.tap()
        let fullAccess = settings.switches["Allow Full Access"]
        XCTAssertTrue(fullAccess.waitForExistence(timeout: 5))
        if (fullAccess.value as? String) != "1" {
            // The switch is at the right end of its row.
            fullAccess.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
            let allow = settings.alerts.buttons["Allow"]
            XCTAssertTrue(allow.waitForExistence(timeout: 5))
            screenshot("01c-settings-full-access")
            allow.tap()
        }

        XCTAssertEqual(fullAccess.value as? String, "1")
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

    /// The system keyboard's one-time "slide to type" card, and Safari's first-run search card, cover the keys.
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

    private func matches(_ text: String, _ alternatives: String) -> Bool {
        alternatives.split(separator: "|").contains { text.localizedCaseInsensitiveContains($0) }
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
