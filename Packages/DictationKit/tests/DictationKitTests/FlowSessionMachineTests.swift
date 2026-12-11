import XCTest
@testable import DictationKit

final class FlowSessionMachineTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }

    private func readyMachine(idle: TimeInterval = 15 * 60, max: TimeInterval = 600) -> FlowSessionMachine {
        var m = FlowSessionMachine(language: .english, idleTimeout: idle, maxDictation: max, now: t0)
        _ = m.handle(.startSession(now: t0))
        _ = m.handle(.sessionReady(attempt: m.attempts, now: t0))
        return m
    }

    func testStartingASessionPreparesAudioAndBecomesReady() {
        var m = FlowSessionMachine(language: .english, now: t0)
        XCTAssertEqual(m.phase, .off)
        XCTAssertEqual(m.handle(.startSession(now: t0)), [.prepareSession(attempt: 1), .publish(.state)])
        XCTAssertEqual(m.phase, .starting)
        XCTAssertNotNil(m.snapshot.sessionID)
        XCTAssertEqual(m.handle(.sessionReady(attempt: 1, now: at(1))), [.publish(.state)])
        XCTAssertEqual(m.phase, .ready)
        XCTAssertEqual(m.snapshot.expiresAt, at(1 + 5 * 60), "it ends by itself after 5 minutes without dictation")

        // Starting again only renews it.
        XCTAssertEqual(m.handle(.startSession(now: at(2))), [.publish(.state)])
    }

    func testKeyboardStartStopProducesOneResult() {
        var m = readyMachine()
        let id = UUID()
        let start = FlowCommand.start(id, language: .english, hostID: "doc-1", at: at(5))
        XCTAssertEqual(
            m.handle(.command(start, from: .keyboard, now: at(5))),
            [.beginRecording(requestID: id, language: .english), .publish(.state)])
        XCTAssertEqual(m.phase, .listening)
        XCTAssertEqual(m.snapshot.dictation?.hostID, "doc-1")
        XCTAssertNil(m.snapshot.expiresAt, "a session never times out while dictating")

        // A retry of the same start changes nothing.
        XCTAssertEqual(m.handle(.command(start, from: .keyboard, now: at(5.5))), [.publish(.state)])

        XCTAssertEqual(m.handle(.level(0.5, now: at(6))), [.publish(.level)])
        XCTAssertEqual(
            m.handle(.progress(requestID: id, phrases: ["hello"], partial: "wor", now: at(6))), [.publish(.partial)])
        XCTAssertEqual(m.handle(.progress(requestID: id, phrases: ["hello"], partial: "wor", now: at(6.1))), [])
        XCTAssertEqual(m.snapshot.dictation?.phrases, ["hello"])

        XCTAssertEqual(
            m.handle(.command(.stop(id, at: at(8)), from: .keyboard, now: at(8))),
            [.finishRecording(requestID: id), .publish(.state)])
        XCTAssertEqual(m.phase, .transcribing)
        // Stop again while transcribing: nothing new.
        XCTAssertEqual(m.handle(.command(.stop(id, at: at(8.2)), from: .keyboard, now: at(8.2))), [.publish(.state)])
        XCTAssertEqual(m.handle(.level(0.9, now: at(8.3))), [], "no level after stop")

        let result = DictationResult(
            requestID: id, outcome: .text, phrases: ["Hello world."], text: "Hello world.", hostID: "doc-1",
            finishedAt: at(9))
        XCTAssertEqual(
            m.handle(.finished(result, now: at(9))), [.deliver(result, owner: .keyboard), .publish(.result)])
        XCTAssertEqual(m.phase, .ready)
        XCTAssertEqual(m.snapshot.results, [result])
        XCTAssertEqual(m.snapshot.expiresAt, at(9 + 15 * 60), "the idle clock restarts after a dictation")

        // A late stop for it says the result again.
        XCTAssertEqual(m.handle(.command(.stop(id, at: at(10)), from: .keyboard, now: at(10))), [.publish(.result)])
        // A late result for an unknown dictation is ignored.
        XCTAssertEqual(m.handle(.finished(result, now: at(11))), [])
    }

    func testKeyboardStartWithoutSessionIsRejected() {
        var m = FlowSessionMachine(language: .english, now: t0)
        let id = UUID()
        XCTAssertEqual(
            m.handle(.command(.start(id, language: .english, hostID: nil, at: t0), from: .keyboard, now: t0)),
            [.publish(.result)])
        XCTAssertEqual(m.snapshot.result(for: id)?.outcome, .noSession)
        XCTAssertEqual(m.phase, .off)
    }

    /// The keyboard's mic opened the app with no session on: the session turns on and, once the microphone is, the
    /// keyboard's dictation listens with no button pressed, in the keyboard's language, for its text box.
    func testAKeyboardLaunchTurnsTheSessionOnAndListensOnceReady() {
        var m = FlowSessionMachine(language: .english, now: t0)
        let id = UUID()
        let launch = FlowCommand.start(id, language: .hindiEnglish, hostID: "doc", at: t0)
        XCTAssertEqual(m.handle(.keyboardLaunch(launch, now: at(1))), [.prepareSession(attempt: 1), .publish(.state)])
        XCTAssertEqual(m.phase, .starting)
        XCTAssertEqual(m.pendingLaunch?.requestID, id)
        XCTAssertTrue(m.snapshot.receipts.contains(FlowReceipt(.start, id)), "its keyboard knows the app has it")
        XCTAssertEqual(m.handle(.keyboardLaunch(launch, now: at(1.5))), [.publish(.state)], "the same link again")

        XCTAssertEqual(
            m.handle(.sessionReady(attempt: 1, now: at(3))),
            [.switchLanguage(.hindiEnglish), .beginRecording(requestID: id, language: .hindiEnglish), .publish(.state)])
        XCTAssertNil(m.pendingLaunch)
        XCTAssertEqual(m.phase, .listening)
        XCTAssertEqual(m.snapshot.dictation?.requestID, id)
        XCTAssertEqual(m.snapshot.dictation?.hostID, "doc")
        XCTAssertEqual(m.snapshot.dictation?.owner, .keyboard)
        XCTAssertEqual(m.snapshot.receipts.filter { $0 == FlowReceipt(.start, id) }.count, 1)

        // Its keyboard stops it as one it started in place.
        XCTAssertEqual(
            m.handle(.command(.stop(id, at: at(9)), from: .keyboard, now: at(9))),
            [.finishRecording(requestID: id), .publish(.state)])
    }

    func testAKeyboardLaunchWithTheSessionOnListensAtOnce() {
        var m = readyMachine()
        let id = UUID()
        XCTAssertEqual(
            m.handle(.keyboardLaunch(.start(id, language: .english, hostID: "doc", at: at(1)), now: at(1))),
            [.beginRecording(requestID: id, language: .english), .publish(.state)])
        XCTAssertEqual(m.phase, .listening)

        // A paused session tries its microphone again, then listens.
        var paused = readyMachine()
        _ = paused.handle(.paused(reason: "Paused: a call.", now: at(1)))
        let other = UUID()
        XCTAssertEqual(
            paused.handle(.keyboardLaunch(.start(other, language: .english, hostID: "doc", at: at(2)), now: at(2))),
            [.prepareSession(attempt: 2), .publish(.state)])
        XCTAssertEqual(paused.handle(.sessionReady(attempt: 2, now: at(3))).last, .publish(.state))
        XCTAssertEqual(paused.snapshot.dictation?.requestID, other)
    }

    /// Without the microphone (permission refused, say), the keyboard is told why; and a launch that never starts in
    /// `launchStartTimeout`, or that the user cancelled or stopped meanwhile, never listens.
    func testAKeyboardLaunchThatCantListenSaysWhyAndNeverListensLater() {
        var m = FlowSessionMachine(language: .english, now: t0)
        let id = UUID()
        _ = m.handle(.keyboardLaunch(.start(id, language: .english, hostID: "doc", at: t0), now: t0))
        XCTAssertEqual(
            m.handle(.sessionFailed(attempt: 1, message: "Microphone access is off.", now: at(4))),
            [.publish(.result), .tearDownSession(.failed), .publish(.state)])
        XCTAssertEqual(m.snapshot.result(for: id)?.outcome, .failed)
        XCTAssertEqual(m.snapshot.result(for: id)?.error, "Microphone access is off.")
        XCTAssertEqual(m.phase, .off)

        var slow = FlowSessionMachine(language: .english, now: t0)
        let late = UUID()
        _ = slow.handle(.keyboardLaunch(.start(late, language: .english, hostID: "doc", at: t0), now: t0))
        _ = slow.handle(.tick(now: at(FlowTiming.launchStartTimeout - 1)))
        XCTAssertNotNil(slow.pendingLaunch)
        _ = slow.handle(.tick(now: at(FlowTiming.launchStartTimeout)))
        XCTAssertEqual(slow.snapshot.result(for: late)?.error, "The microphone didn't start in time.")
        XCTAssertEqual(slow.handle(.sessionReady(attempt: 1, now: at(70))), [.publish(.state)], "nothing listens")
        XCTAssertEqual(slow.phase, .ready)

        for (command, outcome) in [(FlowCommand.Kind.cancel, DictationResult.Outcome.cancelled), (.stop, .empty)] {
            var m = FlowSessionMachine(language: .english, now: t0)
            let id = UUID()
            _ = m.handle(.keyboardLaunch(.start(id, language: .english, hostID: "doc", at: t0), now: t0))
            XCTAssertEqual(
                m.handle(.command(FlowCommand(kind: command, requestID: id), from: .keyboard, now: at(1))),
                [.publish(.result)])
            XCTAssertEqual(m.snapshot.result(for: id)?.outcome, outcome)
            XCTAssertEqual(m.handle(.sessionReady(attempt: 1, now: at(2))), [.publish(.state)])
            XCTAssertNil(m.snapshot.dictation)
        }
    }

    /// The dictation pad's audio is never lost to a keyboard launch: the launch is refused, the pad goes on.
    func testAKeyboardLaunchNeverCostsTheDictationInTheApp() {
        var m = FlowSessionMachine(language: .english, now: t0)
        let pad = UUID()
        _ = m.handle(.command(.start(pad, language: .english, hostID: nil, at: t0), from: .app, now: t0))
        let id = UUID()
        XCTAssertEqual(
            m.handle(.keyboardLaunch(.start(id, language: .english, hostID: "doc", at: at(1)), now: at(1))),
            [.publish(.result)])
        XCTAssertEqual(m.snapshot.result(for: id)?.error, "Already dictating in the app.")
        XCTAssertEqual(m.active?.progress.requestID, pad)
        XCTAssertNil(m.session, "no session was started for it")
        XCTAssertNil(m.pendingLaunch)
    }

    func testTheAppCanDictateWithoutASessionButTheKeyboardDoesNotSeeIt() {
        var m = FlowSessionMachine(language: .english, now: t0)
        let id = UUID()
        XCTAssertEqual(
            m.handle(.command(.start(id, language: .english, hostID: nil, at: t0), from: .app, now: t0)),
            [.beginRecording(requestID: id, language: .english)])
        XCTAssertTrue(m.needsAudio)
        XCTAssertEqual(m.phase, .off)
        XCTAssertEqual(m.handle(.level(0.3, now: at(1))), [])
        XCTAssertEqual(m.handle(.command(.stop(id, at: at(2)), from: .app, now: at(2))).first,
                       .finishRecording(requestID: id))
        let result = DictationResult(requestID: id, outcome: .text, phrases: ["hi"], text: "Hi.", finishedAt: at(3))
        XCTAssertEqual(m.handle(.finished(result, now: at(3))), [.deliver(result, owner: .app), .publish(.result)])
        XCTAssertFalse(m.needsAudio)
    }

    func testOneDictationAtATime() {
        var m = readyMachine()
        let first = UUID()
        _ = m.handle(.command(.start(first, language: .english, hostID: nil, at: t0), from: .app, now: t0))
        let second = UUID()
        XCTAssertEqual(
            m.handle(.command(.start(second, language: .english, hostID: "x", at: t0), from: .keyboard, now: t0)),
            [.publish(.result)])
        XCTAssertEqual(m.snapshot.result(for: second)?.outcome, .failed)
        XCTAssertEqual(m.snapshot.result(for: second)?.error, "Already dictating in the app.")
        XCTAssertEqual(m.snapshot.dictation?.requestID, first, "the first dictation goes on")
    }

    func testCancelDropsTheDictation() {
        var m = readyMachine()
        let id = UUID()
        _ = m.handle(.command(.start(id, language: .english, hostID: "d", at: t0), from: .keyboard, now: t0))
        XCTAssertEqual(
            m.handle(.command(.cancel(id, at: at(1)), from: .keyboard, now: at(1))),
            [.cancelRecording(requestID: id), .publish(.result)])
        XCTAssertEqual(m.phase, .ready)
        XCTAssertEqual(m.snapshot.result(for: id)?.outcome, .cancelled)

        // The recorder's late result for it is ignored.
        let late = DictationResult(requestID: id, outcome: .text, phrases: ["x"], text: "X.", finishedAt: at(2))
        XCTAssertEqual(m.handle(.finished(late, now: at(2))), [])
        XCTAssertEqual(m.snapshot.result(for: id)?.outcome, .cancelled)
    }

    func testStartInTheOtherLanguageSwitchesFirst() {
        var m = readyMachine()
        let id = UUID()
        XCTAssertEqual(
            m.handle(.command(.start(id, language: .hindiEnglish, hostID: nil, at: t0), from: .keyboard, now: t0)),
            [.switchLanguage(.hindiEnglish), .beginRecording(requestID: id, language: .hindiEnglish), .publish(.state)])
        XCTAssertEqual(m.snapshot.language, .hindiEnglish)

        var other = readyMachine()
        XCTAssertEqual(
            other.handle(.command(.setLanguage(.hindiEnglish, at: t0), from: .keyboard, now: t0)),
            [.switchLanguage(.hindiEnglish), .publish(.state)])
        XCTAssertEqual(other.handle(.command(.setLanguage(.hindiEnglish, at: t0), from: .keyboard, now: t0)),
                       [.publish(.state)])
        // A model loaded for the old language doesn't change the label.
        XCTAssertEqual(other.handle(.modelLoaded(label: "English", language: .english)), [])
        XCTAssertEqual(other.handle(.modelLoaded(label: "Hindi + English", language: .hindiEnglish)), [.publish(.state)])
        XCTAssertEqual(other.snapshot.modelLabel, "Hindi + English")
    }

    func testIdleTimeoutEndsTheSessionButNotWhileDictating() {
        var m = readyMachine(idle: 5 * 60)
        XCTAssertEqual(m.handle(.tick(now: at(60))), [.publish(.heartbeat)])
        XCTAssertEqual(m.snapshot.heartbeat, at(60))

        let id = UUID()
        _ = m.handle(.command(.start(id, language: .english, hostID: nil, at: at(100)), from: .keyboard, now: at(100)))
        XCTAssertEqual(m.handle(.tick(now: at(100 + 5 * 60 + 1))), [.publish(.heartbeat)], "still dictating")
        _ = m.handle(.command(.cancel(id, at: at(500)), from: .keyboard, now: at(500)))

        XCTAssertEqual(m.handle(.tick(now: at(500 + 5 * 60 - 1))), [.publish(.heartbeat)])
        XCTAssertEqual(m.handle(.tick(now: at(500 + 5 * 60))), [.tearDownSession(.idle), .publish(.state)])
        XCTAssertEqual(m.phase, .off)
        XCTAssertNil(m.snapshot.sessionID)
        XCTAssertEqual(m.handle(.tick(now: at(1000))), [], "no heartbeat without a session")
    }

    func testTheLengthLimitFinishesTheDictation() {
        var m = readyMachine(max: 600)
        let id = UUID()
        _ = m.handle(.command(.start(id, language: .english, hostID: nil, at: t0), from: .keyboard, now: t0))
        XCTAssertEqual(m.handle(.tick(now: at(599))), [.publish(.heartbeat)])
        XCTAssertEqual(m.handle(.tick(now: at(600))), [.finishRecording(requestID: id), .publish(.state)])
        XCTAssertEqual(m.phase, .transcribing)
        XCTAssertEqual(m.handle(.tick(now: at(602))), [.publish(.heartbeat)], "finished once")
    }

    func testEndingTheSessionFinishesTheKeyboardDictationFirst() {
        var m = readyMachine()
        let id = UUID()
        _ = m.handle(.command(.start(id, language: .english, hostID: "d", at: t0), from: .keyboard, now: t0))
        XCTAssertTrue(m.needsAudio)
        XCTAssertEqual(
            m.handle(.endSession(.interrupted, now: at(3))), [.finishRecording(requestID: id), .publish(.state)])
        XCTAssertEqual(m.phase, .transcribing)
        XCTAssertFalse(m.needsAudio, "the microphone goes off while the text is written")
        XCTAssertEqual(m.handle(.endSession(.user, now: at(3.5))), [.publish(.state)])
        XCTAssertFalse(m.needsAudio)
        let result = DictationResult(requestID: id, outcome: .text, phrases: ["a"], text: "A.", finishedAt: at(4))
        XCTAssertEqual(
            m.handle(.finished(result, now: at(4))),
            [.deliver(result, owner: .keyboard), .publish(.result), .tearDownSession(.interrupted), .publish(.state)])
        XCTAssertEqual(m.phase, .off)
        XCTAssertEqual(m.snapshot.results, [result], "the text stays for the keyboard")
    }

    func testTheSessionKeepsTheMicrophoneWhileADictationIsWritten() {
        var m = readyMachine()
        let id = UUID()
        _ = m.handle(.command(.start(id, language: .english, hostID: "d", at: t0), from: .keyboard, now: t0))
        _ = m.handle(.command(.stop(id, at: at(2)), from: .keyboard, now: at(2)))
        XCTAssertEqual(m.phase, .transcribing)
        XCTAssertTrue(m.needsAudio, "it keeps the app running in the background, ready for the next dictation")
    }

    func testStartingTheSessionAgainWhileItEndsKeepsItOn() {
        var m = readyMachine()
        let id = UUID()
        _ = m.handle(.command(.start(id, language: .english, hostID: "d", at: t0), from: .keyboard, now: t0))
        _ = m.handle(.endSession(.user, now: at(2)))
        XCTAssertFalse(m.needsAudio)
        XCTAssertEqual(m.handle(.startSession(now: at(3))), [.prepareSession(attempt: 2), .publish(.state)])
        XCTAssertNil(m.endAfterDictation)
        XCTAssertTrue(m.needsAudio)
        let result = DictationResult(requestID: id, outcome: .text, phrases: ["a"], text: "A.", finishedAt: at(4))
        XCTAssertEqual(m.handle(.finished(result, now: at(4))), [.deliver(result, owner: .keyboard), .publish(.result)])
        XCTAssertEqual(m.phase, .starting, "no dictation until the microphone is on again")
        let next = UUID()
        _ = m.handle(.command(.start(next, language: .english, hostID: "d", at: at(5)), from: .keyboard, now: at(5)))
        XCTAssertEqual(m.snapshot.result(for: next)?.error, "The session is still starting.")
        XCTAssertEqual(m.handle(.sessionReady(attempt: 2, now: at(6))), [.publish(.state)])
        XCTAssertEqual(m.phase, .ready)
    }

    /// Started again while the last dictation is written, and the microphone won't come back: the dictation is still
    /// written and delivered (its audio is in), the failure is reported on its own, then the session ends with it.
    func testAMicrophoneThatWontStartAgainNeverCostsTheDictationBeingWritten() {
        var m = readyMachine()
        let id = UUID()
        _ = m.handle(.command(.start(id, language: .english, hostID: "d", at: t0), from: .keyboard, now: t0))
        _ = m.handle(.endSession(.user, now: at(2)))
        XCTAssertEqual(m.handle(.startSession(now: at(3))), [.prepareSession(attempt: 2), .publish(.state)])
        let failure = "The microphone didn't start: no input."
        XCTAssertEqual(m.handle(.sessionFailed(attempt: 2, message: failure, now: at(4))), [.publish(.state)])
        XCTAssertEqual(m.startFailure, .init(attempt: 2, message: failure))
        XCTAssertEqual(m.phase, .transcribing, "still writing it")
        XCTAssertEqual(m.endAfterDictation, .failed)
        XCTAssertFalse(m.needsAudio)
        XCTAssertEqual(m.snapshot.message, failure)
        _ = m.handle(.status(nil))
        XCTAssertEqual(m.snapshot.message, failure, "a model's news doesn't hide it")

        let result = DictationResult(
            requestID: id, outcome: .text, phrases: ["Hi."], text: "Hi.", hostID: "d", finishedAt: at(5))
        XCTAssertEqual(
            m.handle(.finished(result, now: at(5))),
            [.deliver(result, owner: .keyboard), .publish(.result), .tearDownSession(.failed), .publish(.state)])
        XCTAssertEqual(m.snapshot.result(for: id), result)
        XCTAssertEqual(m.phase, .off)
        XCTAssertEqual(m.snapshot.message, failure)

        // Paused with nothing to finish: it just ends.
        var paused = readyMachine()
        _ = paused.handle(.paused(reason: "Paused: the microphone stopped.", now: at(1)))
        _ = paused.handle(.startSession(now: at(2)))
        XCTAssertEqual(
            paused.handle(.sessionFailed(attempt: 2, message: failure, now: at(3))),
            [.tearDownSession(.failed), .publish(.state)])
        XCTAssertEqual(paused.snapshot.message, failure)
    }

    /// Each start attempt's outcome counts only while it's the session's newest: one that was ended, or started
    /// again, meanwhile is ignored.
    func testOnlyTheNewestStartAttemptCounts() {
        var m = FlowSessionMachine(language: .english, now: t0)
        _ = m.handle(.startSession(now: t0))
        _ = m.handle(.endSession(.user, now: at(1)))
        XCTAssertEqual(m.handle(.startSession(now: at(2))), [.prepareSession(attempt: 2), .publish(.state)])
        XCTAssertEqual(m.handle(.sessionFailed(attempt: 1, message: "Old.", now: at(3))), [])
        XCTAssertEqual(m.handle(.sessionReady(attempt: 1, now: at(3))), [])
        XCTAssertEqual(m.phase, .starting)
        XCTAssertNil(m.startFailure)
        XCTAssertEqual(m.handle(.sessionReady(attempt: 2, now: at(4))), [.publish(.state)])
        XCTAssertEqual(m.phase, .ready)

        // Ended while a dictation is written, after it was started again: the newer attempt no longer counts either.
        let id = UUID()
        _ = m.handle(.command(.start(id, language: .english, hostID: "d", at: at(5)), from: .keyboard, now: at(5)))
        _ = m.handle(.endSession(.user, now: at(6)))
        _ = m.handle(.startSession(now: at(7)))
        _ = m.handle(.endSession(.user, now: at(8)))
        XCTAssertEqual(m.handle(.sessionReady(attempt: 3, now: at(9))), [])
        XCTAssertEqual(m.endAfterDictation, .user)
    }

    func testAKeyboardStartWhileTheSessionIsStillStartingFails() {
        var m = FlowSessionMachine(language: .english, now: t0)
        _ = m.handle(.startSession(now: t0))
        let id = UUID()
        XCTAssertEqual(
            m.handle(.command(.start(id, language: .english, hostID: nil, at: t0), from: .keyboard, now: t0)),
            [.publish(.result)])
        XCTAssertEqual(m.snapshot.result(for: id)?.outcome, .failed)
    }

    func testPingAndAckNeedNoSession() {
        var m = FlowSessionMachine(language: .english, now: t0)
        XCTAssertEqual(m.handle(.command(.ping(at: at(3)), from: .keyboard, now: at(3))), [.publish(.heartbeat)])
        XCTAssertEqual(m.snapshot.heartbeat, at(3))
        let id = UUID()
        XCTAssertEqual(
            m.handle(.command(.ack(id, .savedToHistory, at: at(4)), from: .keyboard, now: at(4))),
            [.acknowledged(requestID: id, delivery: .savedToHistory)])
    }

    /// Each keyboard dictation's result stays for the keyboards until one typed or discarded it, or it's too old; the
    /// app's own dictations never replace it.
    func testKeyboardResultsAreKeptPerDictationUntilTypedOrTooOld() {
        var m = readyMachine()
        let missed = UUID()
        _ = m.handle(.command(.start(missed, language: .english, hostID: "d", at: at(1)), from: .keyboard, now: at(1)))
        _ = m.handle(.command(.stop(missed, at: at(2)), from: .keyboard, now: at(2)))
        let missedResult = DictationResult(
            requestID: missed, outcome: .text, phrases: ["Hi."], text: "Hi.", hostID: "d", finishedAt: at(3))
        _ = m.handle(.finished(missedResult, now: at(3)))

        // The dictation pad, while the keyboard was away.
        let pad = UUID()
        _ = m.handle(.command(.start(pad, language: .english, hostID: nil, at: at(4)), from: .app, now: at(4)))
        _ = m.handle(.command(.stop(pad, at: at(5)), from: .app, now: at(5)))
        let padResult = DictationResult(requestID: pad, outcome: .text, phrases: ["Pad."], text: "Pad.", finishedAt: at(6))
        _ = m.handle(.finished(padResult, now: at(6)))
        XCTAssertEqual(m.lastResult, padResult)
        XCTAssertEqual(m.snapshot.results, [missedResult], "the pad's text isn't the keyboard's")

        // Kept in History by a keyboard in another app: still offered to the next one.
        XCTAssertEqual(
            m.handle(.command(.ack(missed, .savedToHistory, at: at(7)), from: .keyboard, now: at(7))),
            [.acknowledged(requestID: missed, delivery: .savedToHistory)])
        XCTAssertEqual(m.snapshot.results, [missedResult])
        // Typed: gone, so no keyboard offers it again.
        XCTAssertEqual(
            m.handle(.command(.ack(missed, .inserted, at: at(8)), from: .keyboard, now: at(8))),
            [.acknowledged(requestID: missed, delivery: .inserted), .publish(.state)])
        XCTAssertEqual(m.snapshot.results, [])

        // Not picked up at all: gone once too old to offer.
        let late = UUID()
        _ = m.handle(.command(.start(late, language: .english, hostID: "d", at: at(9)), from: .keyboard, now: at(9)))
        let lateResult = DictationResult(
            requestID: late, outcome: .text, phrases: ["Bye."], text: "Bye.", hostID: "d", finishedAt: at(10))
        _ = m.handle(.command(.stop(late, at: at(9.5)), from: .keyboard, now: at(9.5)))
        _ = m.handle(.finished(lateResult, now: at(10)))
        _ = m.handle(.tick(now: at(10 + FlowTiming.offerTimeout - 1)))
        XCTAssertEqual(m.snapshot.results, [lateResult])
        _ = m.handle(.tick(now: at(10 + FlowTiming.offerTimeout)))
        XCTAssertEqual(m.snapshot.results, [])
    }

    /// The app started again: the keyboard results its last snapshot had come back, except those a keyboard typed or
    /// dismissed meanwhile and those too old to offer (at most `maxKeptResults`); the session and its dictation don't.
    func testStartingAgainRestoresOnlyTheResultsStillOffered() {
        func result(_ text: String, finished seconds: TimeInterval) -> DictationResult {
            DictationResult(
                requestID: UUID(), outcome: .text, phrases: [text], text: text, hostID: "d", finishedAt: at(seconds))
        }

        let old = result("Old.", finished: 0)
        let typed = result("Typed.", finished: 50)
        let offered = (0..<11).map { result("Offered \($0).", finished: 100 + Double($0)) }
        let previous = FlowSnapshot(
            sessionID: UUID(), phase: .listening, heartbeat: at(110), language: .hindiEnglish,
            dictation: DictationProgress(requestID: UUID(), hostID: "d", language: .hindiEnglish, startedAt: at(105)),
            results: [old, typed] + offered)

        var m = FlowSessionMachine(language: .english, now: at(130))
        m.restoreResults(from: previous, settled: [typed.requestID], now: at(130))
        XCTAssertEqual(m.snapshot.results, Array(offered.suffix(FlowSessionMachine.maxKeptResults)))
        XCTAssertEqual(m.phase, .off)
        XCTAssertNil(m.snapshot.dictation)
        XCTAssertNil(m.lastResult)
        XCTAssertEqual(m.language, .english, "the settings say which language")

        // Still dropped once too old.
        _ = m.handle(.tick(now: at(105 + FlowTiming.offerTimeout)))
        XCTAssertEqual(m.snapshot.results, Array(offered.suffix(5)))

        var unread = FlowSessionMachine(language: .english, now: at(130))
        unread.restoreResults(from: nil, settled: [], now: at(130))
        XCTAssertEqual(unread.snapshot.results, [])
    }

    func testAPausedSessionKeepsWhatWasSaidAndTakesNoDictationUntilItResumes() {
        var m = readyMachine()
        let id = UUID()
        _ = m.handle(.command(.start(id, language: .english, hostID: "d", at: at(1)), from: .keyboard, now: at(1)))
        let reason = "Paused: another app is using the microphone."
        XCTAssertEqual(
            m.handle(.paused(reason: reason, now: at(2))), [.finishRecording(requestID: id), .publish(.state)])
        XCTAssertEqual(m.phase, .transcribing)
        let result = DictationResult(
            requestID: id, outcome: .text, phrases: ["Hi."], text: "Hi.", hostID: "d", finishedAt: at(3))
        XCTAssertEqual(m.handle(.finished(result, now: at(3))), [.deliver(result, owner: .keyboard), .publish(.result)])
        XCTAssertEqual(m.phase, .paused)
        XCTAssertEqual(m.snapshot.message, reason)
        XCTAssertTrue(m.needsAudio, "the session still wants the microphone back")

        let refused = UUID()
        XCTAssertEqual(
            m.handle(.command(.start(refused, language: .english, hostID: "d", at: at(4)), from: .keyboard, now: at(4))),
            [.publish(.result)])
        XCTAssertEqual(m.snapshot.result(for: refused)?.error, reason)
        let pad = UUID()
        _ = m.handle(.command(.start(pad, language: .english, hostID: nil, at: at(4)), from: .app, now: at(4)))
        XCTAssertEqual(m.lastResult?.requestID, pad)
        XCTAssertEqual(m.lastResult?.outcome, .failed)
        XCTAssertNil(m.active)

        XCTAssertEqual(m.handle(.resumed(now: at(5))), [.publish(.state)])
        XCTAssertEqual(m.phase, .ready)
        XCTAssertNil(m.snapshot.message)
        let next = UUID()
        XCTAssertEqual(
            m.handle(.command(.start(next, language: .english, hostID: "d", at: at(6)), from: .keyboard, now: at(6))),
            [.beginRecording(requestID: next, language: .english), .publish(.state)])
    }

    func testStartingAPausedSessionTriesTheMicrophoneAgain() {
        var m = readyMachine()
        _ = m.handle(.paused(reason: "Paused: the microphone stopped.", now: at(1)))
        XCTAssertEqual(m.handle(.startSession(now: at(2))), [.prepareSession(attempt: 2), .publish(.state)])
        XCTAssertEqual(m.handle(.sessionReady(attempt: 2, now: at(3))), [.publish(.state)])
        XCTAssertEqual(m.phase, .ready)
    }

    func testAKeyboardCanOnlyStopOrCancelItsOwnDictations() {
        var m = readyMachine()
        let pad = UUID()
        _ = m.handle(.command(.start(pad, language: .english, hostID: nil, at: at(1)), from: .app, now: at(1)))
        XCTAssertEqual(m.snapshot.dictation?.owner, .app)
        XCTAssertEqual(m.handle(.command(.stop(pad, at: at(2)), from: .keyboard, now: at(2))), [.publish(.state)])
        XCTAssertEqual(m.handle(.command(.cancel(pad, at: at(2)), from: .keyboard, now: at(2))), [.publish(.state)])
        XCTAssertEqual(m.phase, .listening, "the pad goes on")
        XCTAssertEqual(
            m.handle(.command(.stop(pad, at: at(3)), from: .app, now: at(3))),
            [.finishRecording(requestID: pad), .publish(.state)])

        var other = readyMachine()
        let typed = UUID()
        _ = other.handle(
            .command(.start(typed, language: .english, hostID: "d", at: at(1)), from: .keyboard, now: at(1)))
        XCTAssertEqual(other.snapshot.dictation?.owner, .keyboard)
        XCTAssertEqual(
            other.handle(.command(.cancel(typed, at: at(2)), from: .app, now: at(2))),
            [.cancelRecording(requestID: typed), .publish(.result)], "the app can stop anything (End session, a call)")
    }

    /// Every keyboard start, stop, cancel and language change read is receipted in the snapshot, acted on or not, so
    /// the keyboard knows when to stop sending ✓ and ✕ again; the app's own commands, pings and acks aren't.
    func testTheKeyboardsCommandsAreReceipted() {
        var m = readyMachine()
        let unknown = UUID()
        XCTAssertEqual(m.handle(.command(.cancel(unknown, at: at(1)), from: .keyboard, now: at(1))), [.publish(.state)])
        XCTAssertEqual(m.handle(.command(.stop(unknown, at: at(1)), from: .keyboard, now: at(1))), [.publish(.state)])
        let language = FlowCommand.setLanguage(.hindiEnglish, at: at(2))
        _ = m.handle(.command(language, from: .keyboard, now: at(2)))
        _ = m.handle(.command(.ping(at: at(2)), from: .keyboard, now: at(2)))
        _ = m.handle(.command(.ack(unknown, .inserted, at: at(2)), from: .keyboard, now: at(2)))
        let pad = UUID()
        _ = m.handle(.command(.start(pad, language: .english, hostID: nil, at: at(3)), from: .app, now: at(3)))
        XCTAssertEqual(
            m.snapshot.receipts,
            [FlowReceipt(.cancel, unknown), FlowReceipt(.stop, unknown), FlowReceipt(.setLanguage, language.id)])

        for _ in 0..<20 {
            _ = m.handle(.command(.cancel(UUID(), at: at(4)), from: .keyboard, now: at(4)))
        }

        XCTAssertEqual(m.snapshot.receipts.count, 16, "only the latest")
    }
}
