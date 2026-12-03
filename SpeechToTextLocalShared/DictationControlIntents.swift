import AppIntents
import Foundation

// Compiled into the app and the widget extension. Audio-recording and Live Activity intents always run in the app's
// process, so the extension's copies only describe the action; their bodies are compiled out there.
//
// The control's intent is also a `LiveActivityIntent`: iOS only lets an app in the background (or behind the Lock
// Screen) start a Live Activity from one, and it stops an `AudioRecordingIntent` that records without a Live Activity.

/// Behind the "Dictation session" control: on turns the microphone on (the Live Activity first), off ends the session.
@available(iOS 18.0, *)
struct SetDictationSessionIntent: SetValueIntent, AudioRecordingIntent, LiveActivityIntent {
    static let title: LocalizedStringResource = "Dictation session"
    static let description = IntentDescription(
        "Turns the flow session's microphone on or off, so the Speech To Text Local keyboard can dictate in any app.")
    static let isDiscoverable = false

    @available(iOS 26.0, *)
    static var supportedModes: IntentModes { [.background, .foreground(.dynamic)] }

    @Parameter(title: "On")
    var value: Bool

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !WIDGET_EXTENSION
        try await DictationControlRunner.set(on: value, intent: self)
        #endif
        return .result()
    }
}

/// The Live Activity's End button.
@available(iOS 18.0, *)
struct EndDictationSessionLiveIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "End dictation session"
    static let description = IntentDescription("Turns the microphone off and ends the flow session.")
    static let isDiscoverable = false

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !WIDGET_EXTENSION
        await DictationControlRunner.end()
        #endif
        return .result()
    }
}
