import AppIntents
import DictationKit
import Foundation

/// "Start dictation session": for the Action button, Shortcuts and Siri. Opens the app (iOS only lets an app start
/// recording in the foreground) and starts a flow session; then go back and dictate with the keyboard.
struct StartDictationSessionIntent: AppIntent {
    static let title: LocalizedStringResource = "Start dictation session"
    static let description = IntentDescription(
        "Turns the microphone on so the Speech To Text Local keyboard can dictate in any app.")
    static let openAppWhenRun = true

    @available(iOS 26.0, *)
    static var supportedModes: IntentModes { .foreground(.immediate) }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        FlowController.shared.open(FlowURL.startSession)
        return .result(dialog: "Session on. Go back to your app and tap the keyboard's mic.")
    }
}

/// "End dictation session": turns the microphone off.
struct EndDictationSessionIntent: AppIntent {
    static let title: LocalizedStringResource = "End dictation session"
    static let description = IntentDescription("Turns the microphone off and ends the flow session.")

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let flow = FlowController.shared
        guard flow.hasSession else {
            return .result(dialog: "No session is on.")
        }

        flow.endSession()
        return .result(dialog: "Session ended. The microphone is off.")
    }
}

/// "Dictate to clipboard": listens until you pause, copies the text and returns it (for other shortcut actions).
struct DictateToClipboardIntent: AppIntent {
    static let title: LocalizedStringResource = "Dictate to clipboard"
    static let description = IntentDescription(
        "Listens until you stop talking, then copies what you said, ready to paste anywhere.")
    static let openAppWhenRun = true

    @available(iOS 26.0, *)
    static var supportedModes: IntentModes { .foreground(.immediate) }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let result = await FlowController.shared.dictateToClipboard()
        switch result.outcome {
        case .text:
            return .result(value: result.text, dialog: "Copied: \(result.text)")
        case .empty:
            return .result(value: "", dialog: "Didn't hear anything.")
        case .cancelled:
            return .result(value: "", dialog: "Cancelled.")
        case .failed, .noSession:
            return .result(value: "", dialog: IntentDialog(stringLiteral: result.error ?? "Dictation failed."))
        }
    }
}

struct DictationShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StartDictationSessionIntent(),
            phrases: [
                "Start dictation session in \(.applicationName)",
                "Start \(.applicationName) session",
                "Start dictating with \(.applicationName)",
            ],
            shortTitle: "Start dictation session",
            systemImageName: "mic.badge.plus")
        AppShortcut(
            intent: DictateToClipboardIntent(),
            phrases: [
                "Dictate to clipboard with \(.applicationName)",
                "\(.applicationName) dictate to clipboard",
            ],
            shortTitle: "Dictate to clipboard",
            systemImageName: "doc.on.clipboard")
        AppShortcut(
            intent: EndDictationSessionIntent(),
            phrases: [
                "End dictation session in \(.applicationName)",
                "Stop \(.applicationName) session",
            ],
            shortTitle: "End dictation session",
            systemImageName: "mic.slash")
    }
}
