import XCTest
@testable import DictationKit

final class KeyboardFlowMachineTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }

    private func snapshot(
        _ phase: FlowPhase,
        heartbeat: TimeInterval = 0,
        dictation: DictationProgress? = nil,
        result: DictationResult? = nil,
        receipts: [FlowReceipt] = [],
        language: SpeechLanguage = .english
    ) -> FlowSnapshot {
        FlowSnapshot(
            sessionID: phase == .off ? nil : UUID(), phase: phase, heartbeat: at(heartbeat), language: language,
            modelLabel: "English", engineName: "Test", dictation: dictation, results: result.map { [$0] } ?? [],
            receipts: receipts)
    }

    /// The commands sent (their ids are random).
    private func sent(_ effects: [KeyboardFlowEffect]) -> [FlowCommand] {
        effects.compactMap {
            if case .send(let command) = $0 { return command }
            return nil
        }
    }

    /// A keyboard shown in text box "doc" with a ready session.
    private func readyKeyboard(heartbeat: TimeInterval = 0) -> KeyboardFlowMachine {
        var k = KeyboardFlowMachine(now: at(heartbeat))
        _ = k.handle(.appeared(
            hasFullAccess: true, hostID: "doc", snapshot: snapshot(.ready, heartbeat: heartbeat), now: at(heartbeat)))
        return k
    }

    /// Starts a dictation and returns its request id.
    private func startDictation(_ k: inout KeyboardFlowMachine, at now: TimeInterval) throws -> UUID {
        let start = try XCTUnwrap(sent(k.handle(.micTapped(language: .english, now: at(now)))).first)
        XCTAssertEqual(start.kind, .start)
        return try XCTUnwrap(start.requestID)
    }

    func testWithoutFullAccessItOnlyExplains() {
        var k = KeyboardFlowMachine(now: t0)
        XCTAssertEqual(k.handle(.appeared(hasFullAccess: false, hostID: "doc", snapshot: nil, now: t0)), [])
        XCTAssertEqual(k.state, .needsFullAccess)
        XCTAssertEqual(k.handle(.snapshot(snapshot(.ready), now: t0)), [])
        XCTAssertEqual(k.handle(.micTapped(language: .english, now: t0)), [])
        XCTAssertEqual(k.state, .needsFullAccess)

        // Full Access turned on: shown again, it finds the session.
        XCTAssertEqual(
            k.handle(.appeared(hasFullAccess: true, hostID: "doc", snapshot: snapshot(.ready, heartbeat: 1), now: at(1))),
            [])
        XCTAssertEqual(k.state, .ready)
    }

    func testNoSessionOffersToStartOneInTheApp() {
        var k = KeyboardFlowMachine(now: t0)
        _ = k.handle(.appeared(hasFullAccess: true, hostID: "doc", snapshot: snapshot(.off), now: t0))
        XCTAssertEqual(k.state, .noSession)
        XCTAssertEqual(k.handle(.micTapped(language: .english, now: t0)), [.openApp(FlowURL.startSession)])
        XCTAssertEqual(k.handle(.startSessionTapped), [.openApp(FlowURL.startSession)])
    }

    func testAKilledAppIsFoundByItsOldHeartbeat() {
        var k = KeyboardFlowMachine(now: t0)
        // Shown long after the app's last heartbeat: it asks the app, and the app doesn't answer.
        let effects = k.handle(.appeared(
            hasFullAccess: true, hostID: "doc", snapshot: snapshot(.ready, heartbeat: 0), now: at(30)))
        XCTAssertEqual(sent(effects).map(\.kind), [.ping])
        XCTAssertEqual(k.handle(.snapshot(snapshot(.ready, heartbeat: 0), now: at(30))), [])
        XCTAssertEqual(k.state, .checking(since: at(30)))
        XCTAssertEqual(k.handle(.tick(now: at(31))), [])
        XCTAssertEqual(k.state, .checking(since: at(30)))
        XCTAssertEqual(k.handle(.tick(now: at(31.6))), [])
        XCTAssertEqual(k.state, .noSession)
        XCTAssertEqual(k.handle(.micTapped(language: .english, now: at(32))), [.openApp(FlowURL.startSession)])
    }

    func testAQuietHeartbeatIsCheckedWithAPing() {
        var k = readyKeyboard()
        XCTAssertEqual(k.state, .ready)
        XCTAssertEqual(k.handle(.tick(now: at(4))), [])
        let effects = k.handle(.tick(now: at(6)))
        XCTAssertEqual(sent(effects).map(\.kind), [.ping])
        XCTAssertEqual(k.state, .checking(since: at(6)))
        // The app answers.
        XCTAssertEqual(k.handle(.snapshot(snapshot(.ready, heartbeat: 6.2), now: at(6.3))), [])
        XCTAssertEqual(k.state, .ready)
    }

    func testDictationRoundTripInsertsInTheSameTextBox() throws {
        var k = readyKeyboard()
        let start = try XCTUnwrap(sent(k.handle(.micTapped(language: .hindiEnglish, now: at(1)))).first)
        XCTAssertEqual(start.kind, .start)
        XCTAssertEqual(start.hostID, "doc")
        XCTAssertEqual(start.language, .hindiEnglish)
        let id = try XCTUnwrap(start.requestID)
        XCTAssertEqual(k.state, .starting(requestID: id, since: at(1)))
        XCTAssertTrue(k.state.isDictating)
        XCTAssertEqual(k.handle(.micTapped(language: .english, now: at(1.1))), [], "extra taps are ignored")

        var progress = DictationProgress(requestID: id, hostID: "doc", language: .hindiEnglish, startedAt: at(1.2))
        XCTAssertEqual(
            k.handle(.snapshot(snapshot(.listening, heartbeat: 1.2, dictation: progress), now: at(1.3))),
            [.progress(progress, own: true)])
        XCTAssertEqual(k.state, .listening(requestID: id))

        progress.phrases = ["hello there"]
        progress.partial = "how are"
        XCTAssertEqual(
            k.handle(.snapshot(snapshot(.listening, heartbeat: 2, dictation: progress), now: at(2))),
            [.progress(progress, own: true)])

        let stop = sent(k.handle(.doneTapped(now: at(3))))
        XCTAssertEqual(stop.map(\.kind), [.stop])
        XCTAssertEqual(stop.first?.requestID, id)
        XCTAssertEqual(k.state, .finishing(requestID: id, since: at(3)))
        XCTAssertEqual(k.handle(.doneTapped(now: at(3.1))), [])

        let result = DictationResult(
            requestID: id, outcome: .text, phrases: ["hello there", "how are you."], text: "Hello there how are you.",
            hostID: "doc", finishedAt: at(4))
        XCTAssertEqual(
            k.handle(.snapshot(snapshot(.ready, heartbeat: 4, result: result), now: at(4))),
            [.deliver(result, insert: true)])
        XCTAssertEqual(k.state, .ready)
        // Read again (the poll): typed only once.
        XCTAssertEqual(k.handle(.snapshot(snapshot(.ready, heartbeat: 4.5, result: result), now: at(4.5))), [])
    }

    func testTheTextGoesToHistoryWhenTheKeyboardIsBackInAnotherTextBox() throws {
        var k = readyKeyboard()
        let id = try startDictation(&k, at: 1)
        let progress = DictationProgress(requestID: id, hostID: "doc", language: .english, startedAt: at(1.2))
        _ = k.handle(.snapshot(snapshot(.listening, heartbeat: 1.2, dictation: progress), now: at(1.3)))

        // The person switched apps while speaking; the keyboard is shown in another app's text box.
        XCTAssertEqual(
            k.handle(.appeared(
                hasFullAccess: true, hostID: "other-app",
                snapshot: snapshot(.listening, heartbeat: 5, dictation: progress), now: at(5))),
            [.progress(progress, own: false)], "phrases aren't typed into the other text box")
        XCTAssertEqual(
            k.handle(.snapshot(snapshot(.listening, heartbeat: 5, dictation: progress), now: at(5))), [],
            "an unchanged snapshot passes nothing on")
        _ = k.handle(.doneTapped(now: at(6)))
        let result = DictationResult(
            requestID: id, outcome: .text, phrases: ["hi."], text: "Hi.", hostID: "doc", finishedAt: at(7))
        XCTAssertEqual(
            k.handle(.snapshot(snapshot(.ready, heartbeat: 7, result: result), now: at(7))),
            [.deliver(result, insert: false)])
    }

    /// The keyboard was closed while its dictation finished, and shown again in another text box: the text box is
    /// known before the result is looked at, so it's kept for History, not typed there.
    func testAResultThatArrivedWhileAwayIsNotTypedIntoTheNextTextBox() throws {
        var k = readyKeyboard()
        let id = try startDictation(&k, at: 1)
        _ = k.handle(.doneTapped(now: at(2)))
        let result = DictationResult(
            requestID: id, outcome: .text, phrases: ["hi."], text: "Hi.", hostID: "doc", finishedAt: at(3))
        XCTAssertEqual(
            k.handle(.appeared(
                hasFullAccess: true, hostID: "next-field", snapshot: snapshot(.ready, heartbeat: 3, result: result),
                now: at(4))),
            [.deliver(result, insert: false)])

        // Back in its own text box, the next one is typed.
        let next = try startDictation(&k, at: 5)
        let nextResult = DictationResult(
            requestID: next, outcome: .text, phrases: ["yes."], text: "Yes.", hostID: "next-field", finishedAt: at(6))
        XCTAssertEqual(
            k.handle(.appeared(
                hasFullAccess: true, hostID: "next-field", snapshot: snapshot(.ready, heartbeat: 6, result: nextResult),
                now: at(6))),
            [.deliver(nextResult, insert: true)])
    }

    func testANewKeyboardTakesOverADictationButNeverTypesIt() throws {
        let id = UUID()
        let progress = DictationProgress(requestID: id, hostID: "doc", language: .english, startedAt: t0)
        var k = KeyboardFlowMachine(now: at(2))
        XCTAssertEqual(
            k.handle(.snapshot(snapshot(.listening, heartbeat: 2, dictation: progress), now: at(2))),
            [.progress(progress, own: false)])
        XCTAssertEqual(
            k.handle(.appeared(
                hasFullAccess: true, hostID: "doc", snapshot: snapshot(.listening, heartbeat: 2, dictation: progress),
                now: at(2))),
            [])
        XCTAssertEqual(k.state, .listening(requestID: id))

        // Its ✓ works.
        let stop = sent(k.handle(.doneTapped(now: at(3))))
        XCTAssertEqual(stop.first?.requestID, id)
        let result = DictationResult(requestID: id, outcome: .text, phrases: ["x."], text: "X.", hostID: "doc",
                                     finishedAt: at(4))
        XCTAssertEqual(
            k.handle(.snapshot(snapshot(.ready, heartbeat: 4, result: result), now: at(4))),
            [.deliver(result, insert: false)], "not started by this keyboard: offered, not typed")
    }

    func testTheAppsOwnDictationIsBusyButNotTheKeyboards() throws {
        var k = readyKeyboard()
        let pad = DictationProgress(
            requestID: UUID(), hostID: nil, language: .english, startedAt: at(1), owner: .app, phrases: ["secret"])
        XCTAssertEqual(k.handle(.snapshot(snapshot(.listening, heartbeat: 1, dictation: pad), now: at(1))), [])
        XCTAssertEqual(k.state, .appDictating)
        XCTAssertFalse(k.state.isDictating, "no ✓ or ✕ for it")
        XCTAssertEqual(k.handle(.doneTapped(now: at(2))), [])
        XCTAssertEqual(k.handle(.cancelTapped(now: at(2))), [])
        XCTAssertEqual(k.handle(.micTapped(language: .english, now: at(2))), [])
        XCTAssertEqual(k.handle(.snapshot(snapshot(.transcribing, heartbeat: 3, dictation: pad), now: at(3))), [])
        XCTAssertEqual(k.state, .appDictating)

        XCTAssertEqual(k.handle(.snapshot(snapshot(.ready, heartbeat: 4), now: at(4))), [])
        XCTAssertEqual(k.state, .ready)
    }

    func testAPausedSessionTakesNoDictationUntilTheMicrophoneIsBack() throws {
        var k = readyKeyboard()
        let id = try startDictation(&k, at: 1)
        let progress = DictationProgress(requestID: id, hostID: "doc", language: .english, startedAt: at(1))
        _ = k.handle(.snapshot(snapshot(.listening, heartbeat: 1, dictation: progress), now: at(1)))
        // A call: the app writes what was said, then pauses.
        _ = k.handle(.snapshot(snapshot(.transcribing, heartbeat: 2, dictation: progress), now: at(2)))
        XCTAssertEqual(k.state, .finishing(requestID: id, since: at(2)))
        let result = DictationResult(
            requestID: id, outcome: .text, phrases: ["Hi."], text: "Hi.", hostID: "doc", finishedAt: at(3))
        XCTAssertEqual(
            k.handle(.snapshot(snapshot(.paused, heartbeat: 3, result: result), now: at(3))),
            [.deliver(result, insert: true)])
        XCTAssertEqual(k.state, .paused)
        XCTAssertEqual(k.handle(.micTapped(language: .english, now: at(4))), [])
        XCTAssertEqual(k.state, .paused)

        XCTAssertEqual(k.handle(.snapshot(snapshot(.ready, heartbeat: 5), now: at(5))), [])
        XCTAssertEqual(k.state, .ready)
    }

    func testTheKeyboardFindsItsResultAmongOthers() throws {
        var k = readyKeyboard()
        let id = try startDictation(&k, at: 1)
        let mine = DictationResult(
            requestID: id, outcome: .text, phrases: ["Mine."], text: "Mine.", hostID: "doc", finishedAt: at(2))
        let older = DictationResult(
            requestID: UUID(), outcome: .text, phrases: ["Old."], text: "Old.", hostID: "doc", finishedAt: at(0.5))
        var snap = snapshot(.ready, heartbeat: 2)
        snap.results = [mine, older]
        XCTAssertEqual(k.handle(.snapshot(snap, now: at(2))), [.deliver(mine, insert: true)])
    }

    func testCancelTakesBackLiveTypedText() throws {
        var k = readyKeyboard()
        let id = try startDictation(&k, at: 1)
        let effects = k.handle(.cancelTapped(now: at(2)))
        XCTAssertEqual(sent(effects).map(\.kind), [.cancel])
        XCTAssertEqual(effects.last, .discardTyped(requestID: id))
        XCTAssertEqual(k.state, .ready)

        // The snapshot still shows it until the app catches up: not taken over again.
        let progress = DictationProgress(requestID: id, hostID: "doc", language: .english, startedAt: at(1))
        XCTAssertEqual(k.handle(.snapshot(snapshot(.listening, heartbeat: 2, dictation: progress), now: at(2))), [])
        XCTAssertEqual(k.state, .ready)
        let cancelled = DictationResult(requestID: id, outcome: .cancelled, finishedAt: at(2.1))
        XCTAssertEqual(k.handle(.snapshot(snapshot(.ready, heartbeat: 2.1, result: cancelled), now: at(2.1))), [])
    }

    func testAnUnansweredStartIsCancelled() throws {
        var k = readyKeyboard()
        let id = try startDictation(&k, at: 1)
        _ = k.handle(.snapshot(snapshot(.ready, heartbeat: 2), now: at(2)))
        XCTAssertEqual(k.handle(.tick(now: at(3.5))), [])
        let effects = k.handle(.tick(now: at(4)))
        XCTAssertEqual(sent(effects).map(\.kind), [.cancel])
        XCTAssertEqual(sent(effects).first?.requestID, id)
        XCTAssertEqual(k.message, "The app didn't answer.")
        XCTAssertEqual(k.state, .ready)
    }

    func testEmptyFailedAndNoSessionResultsShowAMessage() throws {
        var k = readyKeyboard()
        var id = try startDictation(&k, at: 1)
        let empty = DictationResult(requestID: id, outcome: .empty, finishedAt: at(2))
        XCTAssertEqual(k.handle(.snapshot(snapshot(.ready, heartbeat: 2, result: empty), now: at(2))), [])
        XCTAssertEqual(k.message, "Didn't hear anything.")

        id = try startDictation(&k, at: 3)
        XCTAssertNil(k.message)
        let failed = DictationResult(requestID: id, outcome: .failed, error: "Model missing", finishedAt: at(3.5))
        XCTAssertEqual(k.handle(.snapshot(snapshot(.ready, heartbeat: 3.5, result: failed), now: at(3.5))), [])
        XCTAssertEqual(k.message, "Model missing")
        XCTAssertEqual(k.state, .ready)

        id = try startDictation(&k, at: 4)
        let noSession = DictationResult(requestID: id, outcome: .noSession, finishedAt: at(4.2))
        XCTAssertEqual(k.handle(.snapshot(snapshot(.off, heartbeat: 4.2, result: noSession), now: at(4.2))), [])
        XCTAssertEqual(k.state, .noSession)
    }

    func testTheAppStoppingMidDictationIsReported() throws {
        var k = readyKeyboard()
        let id = try startDictation(&k, at: 1)
        let progress = DictationProgress(requestID: id, hostID: "doc", language: .english, startedAt: at(1))
        _ = k.handle(.snapshot(snapshot(.listening, heartbeat: 1, dictation: progress), now: at(1)))
        XCTAssertEqual(k.handle(.tick(now: at(5))), [])
        XCTAssertEqual(k.state, .listening(requestID: id))

        // The heartbeat went quiet: the app is asked, and given a while (it may only be busy).
        XCTAssertEqual(sent(k.handle(.tick(now: at(6.5)))).map(\.kind), [.ping])
        XCTAssertEqual(k.state, .listening(requestID: id))
        XCTAssertEqual(k.message, "Waiting for the app…")
        XCTAssertEqual(k.handle(.tick(now: at(6.5 + FlowTiming.appGoneGrace - 0.5))), [])
        XCTAssertEqual(k.state, .listening(requestID: id))
        let gaveUp = sent(k.handle(.tick(now: at(6.5 + FlowTiming.appGoneGrace))))
        XCTAssertEqual(gaveUp.map(\.kind), [.stop], "stopped for when the app is back, so it doesn't record on")
        XCTAssertEqual(gaveUp.first?.requestID, id)
        XCTAssertEqual(k.state, .noSession)
        XCTAssertEqual(k.message, "The app stopped. Start a session again.")

        // Not sent again while the app is gone; sent again once it's back, until it shows it read it.
        XCTAssertEqual(k.handle(.tick(now: at(30))), [])
        _ = k.handle(.snapshot(snapshot(.ready, heartbeat: 40), now: at(40)))
        XCTAssertEqual(sent(k.handle(.tick(now: at(40)))).map(\.kind), [.stop])
        _ = k.handle(.snapshot(snapshot(.ready, heartbeat: 41, receipts: [FlowReceipt(.stop, id)]), now: at(41)))
        XCTAssertEqual(k.handle(.tick(now: at(45))), [])
    }

    func testAnAppThatWasOnlyBusyKeepsTheDictationAndGetsTheStop() throws {
        var k = readyKeyboard()
        let id = try startDictation(&k, at: 1)
        let progress = DictationProgress(requestID: id, hostID: "doc", language: .english, startedAt: at(1))
        _ = k.handle(.snapshot(snapshot(.listening, heartbeat: 1, dictation: progress), now: at(1)))
        XCTAssertEqual(sent(k.handle(.doneTapped(now: at(2)))).map(\.kind), [.stop])

        // Quiet: the stop isn't dropped (sending it again to an app that isn't reading would only pile up).
        XCTAssertEqual(sent(k.handle(.tick(now: at(7)))).map(\.kind), [.ping])
        XCTAssertEqual(k.state, .finishing(requestID: id, since: at(2)))
        XCTAssertEqual(k.handle(.tick(now: at(9))), [])

        // Back, without having read it yet: sent again.
        _ = k.handle(.snapshot(snapshot(.listening, heartbeat: 10, dictation: progress), now: at(10)))
        XCTAssertNil(k.message)
        XCTAssertEqual(sent(k.handle(.tick(now: at(10)))).map(\.kind), [.stop])
        // It took the stop.
        _ = k.handle(.snapshot(snapshot(.transcribing, heartbeat: 11, dictation: progress), now: at(11)))
        XCTAssertEqual(k.handle(.tick(now: at(12))), [])
        XCTAssertEqual(k.handle(.tick(now: at(12.5))), [])
        let result = DictationResult(
            requestID: id, outcome: .text, phrases: ["hi."], text: "Hi.", hostID: "doc", finishedAt: at(13))
        XCTAssertEqual(
            k.handle(.snapshot(snapshot(.ready, heartbeat: 13, result: result), now: at(13))),
            [.deliver(result, insert: true)])
    }

    func testAStopOrCancelTheAppHasntActedOnIsSentAgain() throws {
        var k = readyKeyboard()
        var id = try startDictation(&k, at: 1)
        var progress = DictationProgress(requestID: id, hostID: "doc", language: .english, startedAt: at(1))
        _ = k.handle(.snapshot(snapshot(.listening, heartbeat: 1, dictation: progress), now: at(1)))
        _ = k.handle(.doneTapped(now: at(2)))
        _ = k.handle(.snapshot(snapshot(.listening, heartbeat: 3, dictation: progress), now: at(3)))
        XCTAssertEqual(k.handle(.tick(now: at(3))), [], "not yet")
        let again = sent(k.handle(.tick(now: at(4))))
        XCTAssertEqual(again.map(\.kind), [.stop])
        XCTAssertEqual(again.first?.requestID, id)
        _ = k.handle(.snapshot(snapshot(.transcribing, heartbeat: 5, dictation: progress), now: at(5)))
        XCTAssertEqual(k.handle(.tick(now: at(7))), [], "the app is writing it: no more stops")

        let result = DictationResult(requestID: id, outcome: .empty, finishedAt: at(8))
        _ = k.handle(.snapshot(snapshot(.ready, heartbeat: 8, result: result), now: at(8)))
        id = try startDictation(&k, at: 9)
        progress = DictationProgress(requestID: id, hostID: "doc", language: .english, startedAt: at(9))
        _ = k.handle(.snapshot(snapshot(.listening, heartbeat: 9, dictation: progress), now: at(9)))
        XCTAssertEqual(sent(k.handle(.cancelTapped(now: at(10)))).map(\.kind), [.cancel])
        _ = k.handle(.snapshot(snapshot(.listening, heartbeat: 12, dictation: progress), now: at(12)))
        XCTAssertEqual(sent(k.handle(.tick(now: at(12)))).map(\.kind), [.cancel])
        // Neither a snapshot without it nor an unreadable one proves the app read the cancel.
        _ = k.handle(.snapshot(snapshot(.ready, heartbeat: 13), now: at(13)))
        XCTAssertEqual(sent(k.handle(.tick(now: at(14)))).map(\.kind), [.cancel])
        _ = k.handle(.snapshot(nil, now: at(15)))
        XCTAssertEqual(k.handle(.tick(now: at(16))), [], "not sent to an app it can't see")
        _ = k.handle(.snapshot(snapshot(.ready, heartbeat: 17), now: at(17)))
        XCTAssertEqual(sent(k.handle(.tick(now: at(17)))).map(\.kind), [.cancel], "the unreadable snapshot settled it")
        _ = k.handle(.snapshot(snapshot(.ready, heartbeat: 18, receipts: [FlowReceipt(.cancel, id)]), now: at(18)))
        XCTAssertEqual(k.handle(.tick(now: at(21))), [], "read: no more cancels")
    }

    /// ✓ tapped before the app read the start: a snapshot older than the start (it doesn't show the dictation yet)
    /// doesn't make it lost, and the stop is sent again until the app shows it acted on it.
    func testAStopBeforeTheStartWasReadIsKeptUntilTheAppActsOnIt() throws {
        var k = readyKeyboard()
        let id = try startDictation(&k, at: 1)
        XCTAssertEqual(sent(k.handle(.doneTapped(now: at(1.5)))).map(\.kind), [.stop])
        XCTAssertEqual(k.handle(.snapshot(snapshot(.ready, heartbeat: 1.8), now: at(1.8))), [])
        XCTAssertNil(k.message, "not lost")
        XCTAssertEqual(k.state, .finishing(requestID: id, since: at(1.5)))
        XCTAssertEqual(sent(k.handle(.tick(now: at(3.5)))).map(\.kind), [.stop])

        // The app read the start (and then the stop): the dictation is written.
        let progress = DictationProgress(requestID: id, hostID: "doc", language: .english, startedAt: at(3.6))
        _ = k.handle(.snapshot(snapshot(.transcribing, heartbeat: 3.7, dictation: progress), now: at(3.7)))
        XCTAssertEqual(k.handle(.tick(now: at(6))), [], "acted on: not sent again")
        XCTAssertEqual(k.handle(.snapshot(snapshot(.ready, heartbeat: 6.5), now: at(6.5))), [])
        XCTAssertEqual(k.message, "That dictation was lost.", "the app read the start, then lost it")
    }

    /// ✓ tapped, and the app never reads the start: the stop becomes a cancel, kept until the app reads it.
    func testAStartNeverReadIsCancelledEvenAfterDone() throws {
        var k = readyKeyboard()
        let id = try startDictation(&k, at: 1)
        _ = k.handle(.doneTapped(now: at(1.5)))
        _ = k.handle(.snapshot(snapshot(.ready, heartbeat: 3), now: at(3)))
        let effects = k.handle(.tick(now: at(4)))
        XCTAssertEqual(sent(effects).map(\.kind), [.cancel])
        XCTAssertEqual(sent(effects).first?.requestID, id)
        XCTAssertEqual(k.message, "The app didn't answer.")
        XCTAssertEqual(k.state, .ready)
        XCTAssertEqual(sent(k.handle(.tick(now: at(6)))).map(\.kind), [.cancel], "the stop was replaced")
        let cancelled = DictationResult(requestID: id, outcome: .cancelled, finishedAt: at(6.5))
        XCTAssertEqual(k.handle(.snapshot(snapshot(.ready, heartbeat: 6.5, result: cancelled), now: at(6.5))), [])
        XCTAssertEqual(k.handle(.tick(now: at(9))), [])
    }

    /// ✕ before the app read the start: kept until the app shows it read it, even past an old snapshot.
    func testACancelBeforeTheStartWasReadIsKeptUntilTheAppReadsIt() throws {
        var k = readyKeyboard()
        let id = try startDictation(&k, at: 1)
        XCTAssertEqual(sent(k.handle(.cancelTapped(now: at(1.2)))).map(\.kind), [.cancel])
        XCTAssertEqual(k.handle(.snapshot(snapshot(.ready, heartbeat: 1.5), now: at(1.5))), [])
        XCTAssertEqual(sent(k.handle(.tick(now: at(3.2)))).map(\.kind), [.cancel])
        XCTAssertEqual(sent(k.handle(.tick(now: at(5.2)))).first?.requestID, id)
        let snap = snapshot(.ready, heartbeat: 6, receipts: [FlowReceipt(.start, id), FlowReceipt(.cancel, id)])
        XCTAssertEqual(k.handle(.snapshot(snap, now: at(6))), [])
        XCTAssertEqual(k.handle(.tick(now: at(9))), [])
        XCTAssertNil(k.message)
    }

    func testAStartToAQuietAppIsCancelledForWhenItCatchesUp() throws {
        var k = readyKeyboard()
        let id = try startDictation(&k, at: 1)
        let effects = k.handle(.tick(now: at(5.5)))
        XCTAssertEqual(sent(effects).map(\.kind), [.cancel])
        XCTAssertEqual(sent(effects).first?.requestID, id)
        XCTAssertEqual(k.state, .noSession)
    }

    func testADictationTheAppForgotIsReportedLost() throws {
        var k = readyKeyboard()
        let id = try startDictation(&k, at: 1)
        let progress = DictationProgress(requestID: id, hostID: "doc", language: .english, startedAt: at(1))
        _ = k.handle(.snapshot(snapshot(.listening, heartbeat: 1, dictation: progress), now: at(1)))
        // The app was restarted and started a new session.
        XCTAssertEqual(k.handle(.snapshot(snapshot(.ready, heartbeat: 2), now: at(2))), [])
        XCTAssertEqual(k.message, "That dictation was lost.")
        XCTAssertEqual(k.state, .ready)
    }

    func testTheAppFinishingAtTheLengthLimitIsFollowed() throws {
        var k = readyKeyboard()
        let id = try startDictation(&k, at: 1)
        let progress = DictationProgress(requestID: id, hostID: "doc", language: .english, startedAt: at(1))
        _ = k.handle(.snapshot(snapshot(.listening, heartbeat: 1, dictation: progress), now: at(1)))
        _ = k.handle(.snapshot(snapshot(.transcribing, heartbeat: 600, dictation: progress), now: at(600)))
        XCTAssertEqual(k.state, .finishing(requestID: id, since: at(600)))
        XCTAssertEqual(k.handle(.doneTapped(now: at(600.5))), [], "already stopping")
    }

    func testAResultThatNeverComesGivesUpAfterTheTimeout() throws {
        var k = readyKeyboard()
        let id = try startDictation(&k, at: 1)
        let progress = DictationProgress(requestID: id, hostID: "doc", language: .english, startedAt: at(1))
        _ = k.handle(.doneTapped(now: at(2)))
        // The app is alive but never took the stop: it's still recording.
        let waiting = snapshot(.listening, heartbeat: 2 + FlowTiming.resultTimeout, dictation: progress)
        _ = k.handle(.snapshot(waiting, now: at(2 + FlowTiming.resultTimeout)))
        let effects = k.handle(.tick(now: at(2 + FlowTiming.resultTimeout)))
        XCTAssertEqual(sent(effects).map(\.kind), [.stop], "told once more, so the microphone isn't left on")
        XCTAssertEqual(sent(effects).first?.requestID, id)
        XCTAssertEqual(k.state, .ready)
        XCTAssertEqual(k.message, "The text didn't arrive in time. It will be in History.")
    }

    func testASlowTranscriptionIsAwaitedWhileTheAppIsStillOnIt() throws {
        var k = readyKeyboard()
        let id = try startDictation(&k, at: 1)
        let progress = DictationProgress(requestID: id, hostID: "doc", language: .hindiEnglish, startedAt: at(1))
        _ = k.handle(.doneTapped(now: at(2)))
        // Hindi + English accurate on the CPU: minutes, with the heartbeat fresh throughout.
        let late = 2 + FlowTiming.resultTimeout + 60
        _ = k.handle(.snapshot(snapshot(.transcribing, heartbeat: late, dictation: progress), now: at(late)))
        XCTAssertEqual(k.handle(.tick(now: at(late))), [])
        XCTAssertEqual(k.state, .finishing(requestID: id, since: at(2)))

        let result = DictationResult(
            requestID: id, outcome: .text, phrases: ["kal milte hain."], text: "Kal milte hain.", hostID: "doc",
            finishedAt: at(late + 1))
        let effects = k.handle(.snapshot(snapshot(.ready, heartbeat: late + 1, result: result), now: at(late + 1)))
        XCTAssertEqual(effects, [.deliver(result, insert: true)])

        // It isn't awaited forever.
        let id2 = try startDictation(&k, at: late + 2)
        let progress2 = DictationProgress(requestID: id2, hostID: "doc", language: .hindiEnglish, startedAt: at(late + 2))
        _ = k.handle(.doneTapped(now: at(late + 3)))
        let end = late + 3 + FlowTiming.transcribingTimeout
        _ = k.handle(.snapshot(snapshot(.transcribing, heartbeat: end, dictation: progress2), now: at(end)))
        XCTAssertEqual(k.handle(.tick(now: at(end))), [])
        XCTAssertEqual(k.state, .ready)
        XCTAssertEqual(k.message, "The text didn't arrive in time. It will be in History.")
    }

    func testALanguageChangeHoldsUntilTheAppHasReadIt() throws {
        var language = KeyboardLanguage(.english)
        let first = try XCTUnwrap(language.toggle(with: snapshot(.ready, heartbeat: 0), now: at(0)))
        XCTAssertEqual(first.kind, .setLanguage)
        XCTAssertEqual(first.language, .hindiEnglish)

        // A slow app: its snapshots without the receipt don't switch the keyboard back, however late.
        language.sync(with: snapshot(.ready, heartbeat: 3), now: at(3))
        language.load(.english)
        XCTAssertEqual(language.language, .hindiEnglish)

        // Switched again before the app answered: only the last change sent counts.
        let second = try XCTUnwrap(language.toggle(with: snapshot(.ready, heartbeat: 4), now: at(4)))
        language.sync(
            with: snapshot(.ready, heartbeat: 5, receipts: [.init(.setLanguage, first.id)], language: .hindiEnglish),
            now: at(5))
        XCTAssertEqual(language.language, .english)
        XCTAssertNotNil(language.pending)

        let both: [FlowReceipt] = [.init(.setLanguage, first.id), .init(.setLanguage, second.id)]
        language.sync(with: snapshot(.ready, heartbeat: 6, receipts: both), now: at(6))
        XCTAssertNil(language.pending)
        XCTAssertEqual(language.language, .english)

        // Read: from then on, the session's language (changed in the app, say).
        language.sync(with: snapshot(.ready, heartbeat: 7, language: .hindiEnglish), now: at(7))
        XCTAssertEqual(language.language, .hindiEnglish)
    }

    func testALanguageChangeTheAppNeverReadsIsGivenUp() throws {
        var language = KeyboardLanguage(.english)
        _ = try XCTUnwrap(language.toggle(with: snapshot(.ready, heartbeat: 0), now: at(0)))
        language.sync(with: snapshot(.ready, heartbeat: FlowTiming.commandMaxAge), now: at(FlowTiming.commandMaxAge))
        XCTAssertEqual(language.language, .hindiEnglish)

        // The app ignores it by now: the keyboard shows what the session uses.
        let late = FlowTiming.commandMaxAge + 0.5
        language.sync(with: snapshot(.ready, heartbeat: late), now: at(late))
        XCTAssertEqual(language.language, .english)
        XCTAssertNil(language.pending)

        // No session: the setting is enough, nothing is sent and the setting is read as the keyboard appears.
        XCTAssertNil(language.toggle(with: snapshot(.off, heartbeat: 20), now: at(20)))
        XCTAssertEqual(language.language, .hindiEnglish)
        XCTAssertNil(language.pending)
        language.load(.english)
        XCTAssertEqual(language.language, .english)
    }

    func testLanguageSwitchedDuringASilentHeartbeatIsSentWhenTheSessionAnswers() throws {
        for silent in [nil, snapshot(.ready, heartbeat: 0)] {
            var language = KeyboardLanguage(.english)
            XCTAssertNil(language.toggle(with: silent, now: at(6)))
            language.load(.english)
            XCTAssertNil(language.sync(with: silent, now: at(20)))
            XCTAssertEqual(language.language, .hindiEnglish, "an unsent choice cannot have expired")

            let reply = snapshot(.ready, heartbeat: 21, language: .english)
            let command = try XCTUnwrap(language.sync(with: reply, now: at(21)))
            XCTAssertEqual(command.language, .hindiEnglish)
            XCTAssertEqual(command.sentAt, at(21))
            XCTAssertNil(language.sync(with: reply, now: at(22)), "send only once")
            var keyboard = readyKeyboard()
            let start = sent(keyboard.handle(.micTapped(language: language.language, now: at(22)))).first
            XCTAssertEqual(start?.language, .hindiEnglish, "a ping reply must not undo the switch")

            let receipt = snapshot(.ready, heartbeat: 23, receipts: [.init(.setLanguage, command.id)], language: .hindiEnglish)
            XCTAssertNil(language.sync(with: receipt, now: at(23)))
            XCTAssertNil(language.pending)
        }
    }
}
