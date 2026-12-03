import AppIntents
import DictationKit
import Foundation
import UIKit

/// Runs the "Dictation session" control and the Live Activity's End in the app.
@available(iOS 18.0, *)
@MainActor
enum DictationControlRunner {
    static func set(on: Bool, intent: SetDictationSessionIntent) async throws {
        let flow = FlowController.shared
        guard on else {
            await flow.endSessionFromControl()
            return
        }

        var outcome = await flow.startSessionFromControl(canPrompt: UIApplication.shared.applicationState == .active)
        if outcome == .needsForeground {
            // The microphone permission is asked once, with the app on screen.
            guard #available(iOS 26.0, *) else {
                throw failed("Open Speech To Text Local once to allow the microphone, then use the control.")
            }

            try await intent.continueInForeground(
                "Open Speech To Text Local to allow the microphone?", alwaysConfirm: false)
            outcome = await flow.startSessionFromControl(canPrompt: true)
        }

        switch outcome {
        case .ready, .stillStarting:
            return
        case .needsForeground:
            throw failed("Open Speech To Text Local to allow the microphone, then use the control.")
        case .failed(let message):
            throw failed(message)
        }
    }

    /// The Live Activity's End: the session ends and the microphone goes off (a dictation in the app is stopped and
    /// kept).
    static func end() async {
        let flow = FlowController.shared
        await flow.endSessionFromControl()
        flow.stopAppDictation()
    }

    private static func failed(_ message: String) -> FlowIntentError {
        // The control shows what the session is, not the value it was set to.
        DictationControls.reload()
        return FlowIntentError(message: message)
    }
}
