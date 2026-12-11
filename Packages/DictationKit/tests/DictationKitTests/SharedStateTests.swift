import XCTest
@testable import DictationKit

/// A folder for one test's files, under the package's (ignored) .build folder.
func scratchFolder(_ test: String = #function) throws -> URL {
    let url = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent(".build/test-scratch/\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

final class FlowMailboxTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = try scratchFolder()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testCommandsArriveOnceInSendingOrder() throws {
        let keyboard = FlowMailbox(paths: FlowPaths(root: root))
        let app = FlowMailbox(paths: FlowPaths(root: root))
        let now = Date()
        let id = UUID()
        let commands = [
            FlowCommand.start(id, language: .hindiEnglish, hostID: "doc", at: now),
            .stop(id, at: now),
            .ack(id, .savedToHistory, at: now.addingTimeInterval(0.001)),
        ]
        for command in commands {
            try keyboard.send(command)
        }

        XCTAssertEqual(app.receive(now: now), commands)
        XCTAssertEqual(app.receive(now: now), [], "each command is read once")
    }

    func testOldCommandsAndGarbageAreDroppedUnread() throws {
        let mailbox = FlowMailbox(paths: FlowPaths(root: root))
        let now = Date()
        try mailbox.send(.ping(at: now.addingTimeInterval(-FlowTiming.commandMaxAge - 1)))
        try Data("not json".utf8).write(to: mailbox.paths.inbox.appendingPathComponent("0000000000000-x.json"))
        try mailbox.send(.start(UUID(), language: .english, hostID: nil, at: now.addingTimeInterval(-60)))
        try mailbox.send(.setLanguage(.hindiEnglish, at: now.addingTimeInterval(-60)))
        let fresh = FlowCommand.ping(at: now)
        try mailbox.send(fresh)
        XCTAssertEqual(mailbox.receive(now: now), [fresh])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: mailbox.paths.inbox.path), [])
    }

    /// A ✓ or ✕ (and an ack) read late still counts: the app was busy or suspended, and the microphone must go off.
    func testLateStopsCancelsAndAcksAreStillRead() throws {
        let mailbox = FlowMailbox(paths: FlowPaths(root: root))
        let now = Date()
        let id = UUID()
        let late = now.addingTimeInterval(-5 * 60)
        let commands = [FlowCommand.stop(id, at: late), .cancel(id, at: late), .ack(id, .inserted, at: late)]
        for command in commands {
            try mailbox.send(command)
        }

        XCTAssertEqual(mailbox.receive(now: now), commands)
    }

    func testTheSnapshotRoundTrips() throws {
        let mailbox = FlowMailbox(paths: FlowPaths(root: root))
        XCTAssertNil(mailbox.readSnapshot())
        let id = UUID()
        let snapshot = FlowSnapshot(
            sessionID: UUID(), phase: .listening, heartbeat: Date(timeIntervalSince1970: 1_800_000_000.25),
            sessionStartedAt: Date(timeIntervalSince1970: 1_800_000_000), language: .hindiEnglish,
            modelLabel: "Hindi + English — fast", engineName: "Offline models",
            dictation: DictationProgress(
                requestID: id, hostID: "doc", language: .hindiEnglish,
                startedAt: Date(timeIntervalSince1970: 1_800_000_000), level: 0.4, phrases: ["kya haal hai"],
                partial: "sab"),
            results: [DictationResult(
                requestID: UUID(), outcome: .text, phrases: ["Hi."], text: "Hi.",
                finishedAt: Date(timeIntervalSince1970: 1_799_999_000), duration: 1.5, modelLabel: "English — fast")])
        try mailbox.writeSnapshot(snapshot)
        XCTAssertEqual(mailbox.readSnapshot(), snapshot)
    }

    func testDarwinSignalsReachObserversUntilReleased() {
        var count = 0
        let delivered = expectation(description: "signal")
        var observation: DarwinNotifier.Observation? = DarwinNotifier.shared.observe([.heartbeat]) { signal in
            XCTAssertEqual(signal, .heartbeat)
            count += 1
            delivered.fulfill()
        }

        DarwinNotifier.shared.post(.heartbeat)
        wait(for: [delivered], timeout: 2)
        XCTAssertNotNil(observation)

        observation = nil
        DarwinNotifier.shared.post(.heartbeat)
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        XCTAssertEqual(count, 1, "a released observation hears nothing more")
    }

    func testOnlyAKeyboardsRecentTextIsOfferedToKeyboards() {
        let now = Date()
        let keyboards = DictationResult(requestID: UUID(), outcome: .text, text: "Hi.", hostID: "notes", finishedAt: now)
        XCTAssertTrue(keyboards.isOfferedToKeyboards(at: now.addingTimeInterval(60)))
        XCTAssertFalse(keyboards.isOfferedToKeyboards(at: now.addingTimeInterval(FlowTiming.offerTimeout + 1)))

        var inTheApp = keyboards
        inTheApp.hostID = nil
        XCTAssertFalse(inTheApp.isOfferedToKeyboards(at: now), "the pad's or the clipboard's dictation")

        var empty = keyboards
        empty.outcome = .empty
        XCTAssertFalse(empty.isOfferedToKeyboards(at: now))
    }
}

final class HistoryStoreTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = try scratchFolder()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testKeepsDictationsNewestFirstAndSkipsBlankText() {
        let store = HistoryStore(url: FlowPaths(root: root).history)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertNil(store.add("  \n", source: HistoryStore.sourceKeyboard, at: now))
        store.add("First note.", source: HistoryStore.sourceKeyboard, at: now)
        store.add("Line one\nline two\twith a tab", source: HistoryStore.sourcePad, at: now.addingTimeInterval(1))
        let items = store.load(now: now.addingTimeInterval(2))
        XCTAssertEqual(items.map(\.text), ["Line one\nline two\twith a tab", "First note."])
        XCTAssertEqual(items.map(\.source), [HistoryStore.sourcePad, HistoryStore.sourceKeyboard])
        XCTAssertEqual(store.search("FIRST", now: now).map(\.text), ["First note."])

        store.delete(items[0], now: now)
        XCTAssertEqual(store.load(now: now).map(\.text), ["First note."])
        store.clear()
        XCTAssertEqual(store.load(now: now), [])
    }

    func testKeepsThirtyDaysAndAtMostFiveHundred() {
        let store = HistoryStore(url: FlowPaths(root: root).history)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        store.add("old", source: HistoryStore.sourceKeyboard, at: start)
        let later = start.addingTimeInterval(31 * 24 * 3600)
        for i in 0..<505 {
            store.add("note \(i)", source: HistoryStore.sourceKeyboard, at: later.addingTimeInterval(Double(i)))
        }

        let items = store.load(now: later.addingTimeInterval(600))
        XCTAssertEqual(items.count, 500)
        XCTAssertEqual(items.first?.text, "note 504")
        XCTAssertFalse(items.contains { $0.text == "old" })
    }

    func testPruningIsWrittenToTheFileButTheKeyboardsReadsNeverWrite() throws {
        let store = HistoryStore(url: FlowPaths(root: root).history)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        store.add("old note", source: HistoryStore.sourceKeyboard, at: start)
        store.add("new note", source: HistoryStore.sourceKeyboard, at: start.addingTimeInterval(24 * 3600))
        let late = start.addingTimeInterval(30.5 * 24 * 3600)
        let file = { try String(contentsOf: store.url, encoding: .utf8) }

        XCTAssertEqual(store.recent(now: late).map(\.excerpt), ["new note"])
        _ = store.item(for: try XCTUnwrap(store.recent(now: start).last), now: late)
        XCTAssertTrue(try file().contains("old note"), "the keyboard only reads")

        XCTAssertEqual(store.load(now: late).map(\.text), ["new note"])
        XCTAssertFalse(try file().contains("old note"))
        store.prune(now: start.addingTimeInterval(32 * 24 * 3600))
        XCTAssertEqual(try file(), "")
    }

    func testTheKeyboardsListIsTheNewestExcerptsWithinItsBounds() throws {
        let store = HistoryStore(url: FlowPaths(root: root).history)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let long = String(repeating: "pull request é\n", count: 400)
        for i in 0..<30 {
            store.add(i == 27 ? long : "note \(i)", source: HistoryStore.sourcePad, at: start.addingTimeInterval(Double(i)))
        }

        let now = start.addingTimeInterval(60)
        let list = store.recent(limit: 5, excerptLength: 20, now: now)
        XCTAssertEqual(list.map(\.isComplete), [true, true, false, true, true])
        XCTAssertEqual(list.map(\.excerpt)[0...1], ["note 29", "note 28"])
        XCTAssertEqual(list[2].excerpt, String(long.prefix(20)))
        XCTAssertEqual(list[2].source, HistoryStore.sourcePad)

        // 30 lines of ~6 KB: the first 64 KB chunk holds about ten of them; nothing past `maxBytes` is read.
        for i in 0..<30 {
            store.add(String(repeating: "\(i) ", count: 3000), source: HistoryStore.sourceKeyboard, at: now.addingTimeInterval(Double(i)))
        }

        let bounded = store.recent(limit: 100, maxBytes: 64 * 1024, now: now.addingTimeInterval(60))
        XCTAssertGreaterThan(bounded.count, 5)
        XCTAssertLessThan(bounded.count, 15)
        XCTAssertTrue(bounded[0].excerpt.hasPrefix("29 29 "))
        XCTAssertEqual(store.recent(limit: 100, now: now.addingTimeInterval(60)).count, 60)
    }

    func testAnExcerptCutInsideACharacterOrAnEscapeIsStillTheStartOfItsText() throws {
        let store = HistoryStore(url: FlowPaths(root: root).history)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        // 3-byte Devanagari letters and 3-byte escaped line breaks ("a\n"), cut mid-character and mid-escape.
        let hindi = String(repeating: "नमस्ते दुनिया ", count: 40)
        let lines = String(repeating: "a\n", count: 300)
        store.add(hindi, source: HistoryStore.sourceKeyboard, at: now)
        store.add(lines, source: HistoryStore.sourceKeyboard, at: now.addingTimeInterval(1))

        let list = store.recent(excerptLength: 50, now: now.addingTimeInterval(2))
        XCTAssertEqual(list.count, 2)
        for (excerpt, text) in zip(list, [lines, hindi]) {
            XCTAssertFalse(excerpt.isComplete)
            XCTAssertFalse(excerpt.excerpt.isEmpty)
            XCTAssertFalse(excerpt.excerpt.contains("\u{FFFD}"))
            XCTAssertFalse(excerpt.excerpt.hasSuffix("\\"))
            XCTAssertTrue(text.unicodeScalars.starts(with: excerpt.excerpt.unicodeScalars))
            XCTAssertEqual(store.item(for: excerpt, now: now.addingTimeInterval(3))?.text, text)
        }
    }

    func testTheChosenDictationIsReadInFullOnlyWhileItsStillInHistory() throws {
        let store = HistoryStore(url: FlowPaths(root: root).history)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let first = "First line\nsecond\tline, with a backslash \\ and more words after it."
        store.add(first, source: HistoryStore.sourceKeyboard, at: now)
        store.add("Second note.", source: HistoryStore.sourcePad, at: now.addingTimeInterval(1))
        let list = store.recent(excerptLength: 12, now: now.addingTimeInterval(2))
        let excerpt = try XCTUnwrap(list.last)
        XCTAssertEqual(excerpt.excerpt, String(first.prefix(12)))
        XCTAssertEqual(store.item(for: excerpt, now: now.addingTimeInterval(2))?.text, first)

        // A newer dictation moves every line: it's found anyway.
        store.add("Third note.", source: HistoryStore.sourceKeyboard, at: now.addingTimeInterval(3))
        XCTAssertEqual(store.item(for: excerpt, now: now.addingTimeInterval(4))?.text, first)
        XCTAssertNil(store.item(for: excerpt, now: now.addingTimeInterval(31 * 24 * 3600)), "expired")

        store.delete(try XCTUnwrap(store.load(now: now.addingTimeInterval(4)).last), now: now.addingTimeInterval(4))
        XCTAssertNil(store.item(for: excerpt, now: now.addingTimeInterval(5)), "deleted")
        let second = try XCTUnwrap(list.first)
        XCTAssertEqual(store.item(for: second, now: now.addingTimeInterval(5))?.text, "Second note.")
        store.clear()
        XCTAssertNil(store.item(for: second, now: now.addingTimeInterval(5)))
        XCTAssertEqual(store.recent(now: now), [])
    }
}

final class SettingsStoreTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suite = "DictationKitTests.settings"

    override func setUp() {
        UserDefaults().removePersistentDomain(forName: suite)
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() {
        UserDefaults().removePersistentDomain(forName: suite)
    }

    func testDefaultsAreTheMacs() {
        let s = SettingsStore(defaults: defaults).load()
        XCTAssertEqual(s.language, .english)
        XCTAssertEqual(s.currentTier, .fast)
        XCTAssertEqual(s.vocabulary, ["GitHub Copilot", "vibe coding", "iterate", "pull request", "commit"])
        XCTAssertTrue(s.typeAsISpeak && s.smartFormatting && s.keepHistory)
        XCTAssertEqual(s.maxDictation, 600)
        XCTAssertEqual(s.sessionIdleSeconds, 5 * 60, "the microphone turns off by itself after 5 minutes")
        XCTAssertFalse(s.onboardingDone)
    }

    func testSettingsRoundTripAndSavesDoNotOverwriteOtherChanges() {
        let app = SettingsStore(defaults: defaults)
        var s = app.load()
        s.language = .hindiEnglish
        s.setTier(.accurate, for: .hindiEnglish)
        s.setTier(.live, for: .english)
        s.vocabulary = ["Kubernetes", "Shivam"]
        s.replacements = [TextPair("jarvis", "Jarvis")]
        s.snippets = [TextPair("my sign off", "Thanks, Shivam")]
        s.profession = "Software engineer"
        s.keepHistory = false
        s.sessionIdleMinutes = 60
        s.maxDictationSeconds = 120
        app.save(s)
        XCTAssertEqual(app.load(), s)

        // The keyboard switches the language while the app still holds the settings it loaded.
        let keyboard = SettingsStore(defaults: defaults)
        keyboard.update { $0.language = .english }
        var changed = s
        changed.smartFormatting = false
        app.save(changed, changedFrom: s)
        let merged = app.load()
        XCTAssertEqual(merged.language, .english, "the app's save didn't undo the keyboard's change")
        XCTAssertFalse(merged.smartFormatting)
        XCTAssertEqual(merged.tier(for: .english), .live)
        XCTAssertEqual(merged.tier(for: .hindiEnglish), .accurate)

        app.reset()
        XCTAssertEqual(app.load(), FlowSettings())
    }

    func testHindiEnglishHasNoLiveTierAndOddValuesFallBack() {
        var s = FlowSettings()
        s.setTier(.live, for: .hindiEnglish)
        XCTAssertEqual(s.tier(for: .hindiEnglish), .fast)
        s.hindiEnglishTier = .live
        XCTAssertEqual(s.tier(for: .hindiEnglish), .fast)
        s.sessionIdleMinutes = 7
        XCTAssertEqual(s.sessionIdleSeconds, 5 * 60)
        s.maxDictationSeconds = 5000
        XCTAssertEqual(s.maxDictation, 600)

        defaults.set("live", forKey: "hindiEnglishTier")
        XCTAssertEqual(SettingsStore(defaults: defaults).load().hindiEnglishTier, .fast)
    }

    /// The keyboard's launch goes through the App Group: the app reads it, a keyboard done with it clears only it.
    func testTheKeyboardsLaunchIsSharedAndClearedOnlyByItsOwnDictation() {
        let keyboard = SettingsStore(defaults: defaults)
        let app = SettingsStore(defaults: UserDefaults(suiteName: suite)!)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let first = KeyboardLaunch(requestID: UUID(), language: .hindiEnglish, hostID: "doc", createdAt: now, context: 42)
        keyboard.saveKeyboardLaunch(first)
        XCTAssertEqual(app.keyboardLaunch, first)
        XCTAssertTrue(first.isFresh(at: now.addingTimeInterval(FlowTiming.launchMaxAge)))
        XCTAssertFalse(first.isFresh(at: now.addingTimeInterval(FlowTiming.launchMaxAge + 1)), "an old one starts nothing")

        let second = KeyboardLaunch(requestID: UUID(), language: .english, hostID: "doc", createdAt: now)
        keyboard.saveKeyboardLaunch(second)
        keyboard.clearKeyboardLaunch(first.requestID)
        XCTAssertEqual(app.keyboardLaunch, second, "a newer launch stays")
        keyboard.clearKeyboardLaunch(second.requestID)
        XCTAssertNil(app.keyboardLaunch)

        keyboard.saveKeyboardLaunch(first)
        keyboard.reset()
        XCTAssertNil(keyboard.keyboardLaunch)
    }

    /// The same place is the same text around the cursor in the same kind of text box; unknown text before the cursor
    /// matches nothing.
    func testTheContextDigestTellsTheSamePlaceApart() {
        let digest = KeyboardLaunch.contextDigest(before: "Hello ", after: nil, traits: "0,4")
        XCTAssertEqual(digest, KeyboardLaunch.contextDigest(before: "Hello ", after: "", traits: "0,4"))
        XCTAssertNotEqual(digest, KeyboardLaunch.contextDigest(before: "Hello", after: " ", traits: "0,4"))
        XCTAssertNotEqual(digest, KeyboardLaunch.contextDigest(before: "Hello ", after: nil, traits: "7,4"))
        XCTAssertNil(KeyboardLaunch.contextDigest(before: nil, after: "", traits: "0,4"))
    }

    func testTheKeyboardReportsFullAccess() {
        let store = SettingsStore(defaults: defaults)
        XCTAssertFalse(store.keyboardHasFullAccess)
        XCTAssertNil(store.keyboardLastSeen)
        store.noteKeyboardShown(hasFullAccess: true, now: Date(timeIntervalSince1970: 1_800_000_000))
        XCTAssertTrue(store.keyboardHasFullAccess)
        XCTAssertEqual(store.keyboardLastSeen, Date(timeIntervalSince1970: 1_800_000_000))
        store.noteKeyboardShown(hasFullAccess: false)
        XCTAssertFalse(store.keyboardHasFullAccess)
    }

    func testReplacementKeyboardKeepsTheUnsentChoiceAndItsEventualReceipt() throws {
        let now = Date()
        func keyboard() -> SettingsStore { SettingsStore(defaults: UserDefaults(suiteName: suite)!) }
        let old = FlowSnapshot(phase: .ready, heartbeat: now.addingTimeInterval(-12), language: .english)
        let first = keyboard().keyboardLanguage(with: old, togglingFrom: .english, now: now)
        XCTAssertNil(first.command)
        XCTAssertEqual(keyboard().load().language, .hindiEnglish)

        // The first keyboard died before its ping reply. An off reply to its replacement isn't a session receipt.
        let off = FlowSnapshot(phase: .off, heartbeat: now, language: .english)
        XCTAssertEqual(keyboard().keyboardLanguage(with: off, now: now).language, .hindiEnglish)
        let live = FlowSnapshot(phase: .ready, heartbeat: now, language: .english)
        let choice = keyboard().keyboardLanguage(with: live, now: now)
        let command = try XCTUnwrap(choice.command)
        XCTAssertEqual(command.language, .hindiEnglish)
        let next = keyboard().keyboardLanguage(with: live, now: now)
        XCTAssertNil(next.command, "a replacement also remembers the in-flight command")
        XCTAssertEqual(next.language, .hindiEnglish)

        var ack = live
        ack.language = .hindiEnglish
        ack.receipts = [.init(.setLanguage, command.id)]
        let acknowledged = keyboard().keyboardLanguage(with: ack, now: now)
        XCTAssertNil(acknowledged.command)
        XCTAssertEqual(acknowledged.language, .hindiEnglish)
        XCTAssertEqual(keyboard().load().language, .hindiEnglish)
        XCTAssertEqual(keyboard().keyboardLanguage(with: live, now: now).language, .english,
                       "after a receipt, ordinary session changes are followed")
    }

    func testOlderReceiptCannotSettleANewerChoiceOrMakeTheSessionLanguageAPreference() throws {
        let now = Date()
        func keyboard() -> SettingsStore { SettingsStore(defaults: UserDefaults(suiteName: suite)!) }
        var snapshot = FlowSnapshot(phase: .ready, heartbeat: now, language: .english)
        let first = try XCTUnwrap(keyboard().keyboardLanguage(with: snapshot, togglingFrom: .english, now: now).command)
        let newer = try XCTUnwrap(keyboard().keyboardLanguage(with: snapshot, togglingFrom: .hindiEnglish, now: now).command)

        snapshot.language = .hindiEnglish
        snapshot.receipts = [.init(.setLanguage, first.id)]
        let stillPending = keyboard().keyboardLanguage(with: snapshot, now: now)
        XCTAssertNil(stillPending.command)
        XCTAssertEqual(stillPending.language, .english, "an older receipt must not release the newer choice")
        XCTAssertEqual(keyboard().load().language, .english)

        snapshot.receipts.append(.init(.setLanguage, newer.id))
        snapshot.phase = .listening
        snapshot.dictation = DictationProgress(requestID: UUID(), hostID: "notes", language: .hindiEnglish, startedAt: now)
        let settled = keyboard().keyboardLanguage(with: snapshot, now: now)
        XCTAssertNil(settled.command)
        XCTAssertEqual(settled.language, .hindiEnglish, "the current session is followed once the newer command is read")
        XCTAssertEqual(keyboard().load().language, .english, "only the explicit preference survives a reload")
    }

    /// A keyboard result typed or dismissed isn't offered again, also not by a keyboard process started later; one only
    /// kept in History still is, until it's too old.
    func testTypedOrDismissedResultsAreNotOfferedAgainAfterTheKeyboardRestarts() {
        let now = Date()
        func text(_ ago: TimeInterval) -> DictationResult {
            DictationResult(
                requestID: UUID(), outcome: .text, phrases: ["Hi."], text: "Hi.", hostID: "notes",
                finishedAt: now.addingTimeInterval(-ago))
        }

        let tooOld = text(FlowTiming.offerTimeout)
        let older = text(20)
        let newer = text(10)
        let snapshot = FlowSnapshot(heartbeat: now, results: [tooOld, older, newer])
        SettingsStore(defaults: defaults).noteHandled(newer.requestID)

        let restarted = SettingsStore(defaults: defaults)
        XCTAssertEqual(snapshot.offer(excluding: restarted.handledResults(), at: now), older)
        restarted.noteHandled(older.requestID)
        XCTAssertNil(snapshot.offer(excluding: SettingsStore(defaults: defaults).handledResults(), at: now))
    }

    /// Showing a chip settles nothing: a newer result is offered first, and once it's typed or dismissed the one
    /// before it comes back, until it's too old.
    func testANewerResultNeverStrandsTheOneBeforeIt() {
        let now = Date()
        let first = DictationResult(
            requestID: UUID(), outcome: .text, phrases: ["One."], text: "One.", hostID: "notes",
            finishedAt: now.addingTimeInterval(-30))
        let second = DictationResult(
            requestID: UUID(), outcome: .text, phrases: ["Two."], text: "Two.", hostID: "mail", finishedAt: now)
        let snapshot = FlowSnapshot(heartbeat: now, results: [first, second])

        let chip = FlowSnapshot.insertOffer(in: snapshot, shown: first, settled: [], at: now)
        XCTAssertEqual(chip, second)
        XCTAssertEqual(FlowSnapshot.insertOffer(in: snapshot, shown: chip, settled: [second.requestID], at: now), first)
        let expired = now.addingTimeInterval(FlowTiming.offerTimeout - 29)
        XCTAssertNil(FlowSnapshot.insertOffer(in: snapshot, shown: first, settled: [second.requestID], at: expired))
    }

    /// A snapshot that can't be read proves nothing: the chip shown stays until it's settled or too old. Tapped, it's
    /// checked against a snapshot just read.
    func testTheChipIsCheckedAgainWhenTapped() {
        let now = Date()
        let shown = DictationResult(
            requestID: UUID(), outcome: .text, phrases: ["One."], text: "One.", hostID: "notes", finishedAt: now)
        XCTAssertEqual(FlowSnapshot.insertOffer(in: nil, shown: shown, settled: [], at: now), shown)
        XCTAssertNil(FlowSnapshot.insertOffer(in: nil, shown: shown, settled: [shown.requestID], at: now))
        XCTAssertNil(
            FlowSnapshot.insertOffer(in: nil, shown: shown, settled: [], at: now + FlowTiming.offerTimeout))

        let fresh = FlowSnapshot(heartbeat: now, results: [shown])
        XCTAssertEqual(fresh.offered(shown.requestID, excluding: [], at: now), shown)
        XCTAssertNil(fresh.offered(shown.requestID, excluding: [shown.requestID], at: now), "another keyboard typed it")
        XCTAssertNil(fresh.offered(shown.requestID, excluding: [], at: now + FlowTiming.offerTimeout), "too old")
        XCTAssertNil(FlowSnapshot(heartbeat: now).offered(shown.requestID, excluding: [], at: now), "the app dropped it")
    }
}

final class SpeechModelInfoTests: XCTestCase {
    func testTheAccurateModelsWarnOnAnIPhoneWithLessMemory() throws {
        let catalog = SpeechModelInfo.placeholderCatalog
        let hinglish = try XCTUnwrap(catalog.first { $0.language == .hindiEnglish && $0.tier == .accurate })
        let english = try XCTUnwrap(catalog.first { $0.language == .english && $0.tier == .accurate })
        let fast = try XCTUnwrap(catalog.first { $0.language == .english && $0.tier == .fast })

        // An "8 GB" iPhone reports a little under 8 billion bytes; a "6 GB" one a little under 6.
        XCTAssertNil(hinglish.memoryWarning(physicalMemory: 7_980_000_000))
        XCTAssertEqual(
            hinglish.memoryWarning(physicalMemory: 5_920_000_000), "Needs 8 GB+ memory; this iPhone has 6 GB.")
        XCTAssertNil(english.memoryWarning(physicalMemory: 5_920_000_000))
        XCTAssertNil(fast.memoryWarning(physicalMemory: 3_900_000_000))

        XCTAssertTrue(hinglish.readsOnceAtTheEnd)
        XCTAssertFalse(english.readsOnceAtTheEnd)
    }
}

final class FlowURLTests: XCTestCase {
    func testRoutes() {
        XCTAssertEqual(FlowURL.route(FlowURL.startSession), .startSession)
        XCTAssertEqual(FlowURL.route(URL(string: "speechtotextlocal://session/end")!), .endSession)
        XCTAssertEqual(FlowURL.route(FlowURL.setup), .setup)
        XCTAssertEqual(FlowURL.route(FlowURL.history), .history)
        XCTAssertEqual(FlowURL.route(URL(string: "SpeechToTextLocal://dictate/clipboard")!), .dictateToClipboard)
        XCTAssertNil(FlowURL.route(URL(string: "speechtotextlocal://nowhere")!))
        let id = UUID()
        XCTAssertEqual(FlowURL.route(FlowURL.keyboardDictation(id)), .keyboardDictation(id))
        XCTAssertNil(FlowURL.route(URL(string: "speechtotextlocal://dictate/keyboard")!), "no request, nothing to start")
        XCTAssertNil(FlowURL.route(URL(string: "speechtotextlocal://dictate/keyboard?id=nope")!))
        XCTAssertNil(FlowURL.route(URL(string: "https://session/start")!))
    }
}

/// What the Live Activity and the Control Center control show: the microphone as the app checked it, not as the
/// session's phase suggests, and off once the app stops renewing it.
final class DictationStatusTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func snapshot(_ phase: FlowPhase, session: Bool = true, message: String? = nil) -> FlowSnapshot {
        FlowSnapshot(
            sessionID: session ? UUID() : nil, phase: phase, heartbeat: now,
            sessionStartedAt: session ? now.addingTimeInterval(-60) : nil, message: message)
    }

    func testTheMicrophoneDecidesWhetherTheSessionShowsOn() {
        let ready = DictationStatus(snapshot: snapshot(.ready), micOn: true, ending: false, now: now)
        XCTAssertEqual(ready.display, .ready)
        XCTAssertTrue(ready.isOn(at: now))
        XCTAssertEqual(ready.title, "Mic on")

        for phase in [FlowPhase.ready, .listening, .transcribing] {
            let silent = DictationStatus(snapshot: snapshot(phase), micOn: false, ending: false, now: now)
            XCTAssertEqual(silent.display, .paused, "\(phase) without the microphone")
            XCTAssertFalse(silent.isOn(at: now))
        }

        let paused = DictationStatus(
            snapshot: snapshot(.paused, message: "Paused: another app is using the microphone."), micOn: false,
            ending: false, now: now)
        XCTAssertFalse(paused.isOn)
        XCTAssertEqual(paused.detail, "Paused: another app is using the microphone.")

        let ending = DictationStatus(snapshot: snapshot(.transcribing), micOn: true, ending: true, now: now)
        XCTAssertEqual(ending.display, .ending)
        XCTAssertFalse(ending.isOn, "an ending session is off even while its last words come in")

        let starting = DictationStatus(snapshot: snapshot(.starting), micOn: false, ending: false, now: now)
        XCTAssertEqual(starting.display, .starting)
        XCTAssertFalse(starting.isOn)

        let pad = DictationStatus(snapshot: snapshot(.off, session: false), micOn: true, ending: false, now: now)
        XCTAssertEqual(pad.display, .dictatingInApp)
        XCTAssertFalse(pad.isOn, "the app's own dictation isn't a session to end")
        XCTAssertEqual(DictationStatus(snapshot: snapshot(.off, session: false), micOn: false, ending: false, now: now).display, .off)
    }

    /// Nothing the Live Activity shows changes every second while a session waits: it shows the fixed time the
    /// microphone turns off; only a dictation has a start for the system's running timer.
    func testAnIdleSessionShowsWhenItTurnsOffAndOnlyADictationAClock() {
        var idle = snapshot(.ready)
        idle.expiresAt = now.addingTimeInterval(5 * 60)
        let waiting = DictationStatus(snapshot: idle, micOn: true, ending: false, now: now)
        XCTAssertEqual(waiting.expiresAt, now.addingTimeInterval(5 * 60))
        XCTAssertNil(waiting.dictationStartedAt)
        var renewed = waiting
        renewed.updatedAt = now.addingTimeInterval(DictationStatus.renewAfter)
        XCTAssertTrue(renewed.showsSame(as: waiting), "renewing it changes nothing shown")
        XCTAssertLessThan(DictationStatus.renewAfter, DictationStatus.staleAfter, "renewed before the control takes it as stale")

        var dictating = snapshot(.listening)
        dictating.dictation = DictationProgress(requestID: UUID(), hostID: "doc", language: .english, startedAt: now)
        let listening = DictationStatus(snapshot: dictating, micOn: true, ending: false, now: now)
        XCTAssertNil(listening.expiresAt)
        XCTAssertEqual(listening.dictationStartedAt, now)
    }

    func testAStatusTheAppStoppedRenewingShowsOff() {
        let on = DictationStatus(snapshot: snapshot(.listening), micOn: true, ending: false, now: now)
        XCTAssertTrue(on.isOn(at: now.addingTimeInterval(DictationStatus.staleAfter)))
        XCTAssertFalse(on.isOn(at: now.addingTimeInterval(DictationStatus.staleAfter + 1)))
        XCTAssertTrue(on.isStale(at: now.addingTimeInterval(DictationStatus.staleAfter + 1)))
        let off = DictationStatus(updatedAt: now)
        XCTAssertFalse(off.isStale(at: now.addingTimeInterval(3600)), "off needs no renewing")
    }

    func testOnlyWhatIsShownCountsAsAChange() {
        let status = DictationStatus(snapshot: snapshot(.ready), micOn: true, ending: false, now: now)
        var renewed = status
        renewed.updatedAt = now.addingTimeInterval(2)
        XCTAssertTrue(renewed.showsSame(as: status))
        var micOff = renewed
        micOff.micOn = false
        XCTAssertFalse(micOff.showsSame(as: status))
        XCTAssertFalse(status.showsSame(as: nil))
    }

    func testTheStatusRoundTripsThroughTheAppGroup() throws {
        let root = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = FlowPaths(root: root)
        XCTAssertNil(DictationStatus.load(from: paths))
        let status = DictationStatus(
            snapshot: snapshot(.listening), micOn: true, ending: false, now: now.addingTimeInterval(0.25))
        try status.write(to: paths)
        XCTAssertEqual(DictationStatus.load(from: paths), status)
        try Data("garbage".utf8).write(to: paths.status)
        XCTAssertNil(DictationStatus.load(from: paths))
    }
}
