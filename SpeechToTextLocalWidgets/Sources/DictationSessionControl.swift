import AppIntents
import DictationStatusKit
import SwiftUI
import WidgetKit

/// "Dictation session" for Control Center, the Lock Screen and the Action button (Settings › Action Button ›
/// Controls): on turns the microphone on for the keyboard, without opening the app; off ends the session. It shows
/// the session as the app last wrote it, with the microphone as checked (`status.json`).
struct DictationSessionControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: DictationControlKind.session, provider: DictationStatusValueProvider()) { status in
            ControlWidgetToggle(isOn: status.isOn, action: SetDictationSessionIntent()) {
                Label("Dictation", systemImage: "mic")
            } valueLabel: { isOn in
                Label(
                    isOn ? status.title : (status.display == .off || status.isStale(at: Date()) ? "Off" : status.title),
                    systemImage: isOn ? "mic.fill" : "mic.slash")
            }
            .tint(.orange)
        }
        .displayName("Dictation session")
        .description("Turns the microphone on so the Speech To Text Local keyboard can dictate in any app. Turn it off to end the session.")
    }
}

struct DictationStatusValueProvider: ControlValueProvider {
    var previewValue: DictationStatus { DictationStatus(updatedAt: .distantPast) }

    func currentValue() async throws -> DictationStatus {
        let now = Date()
        guard let url = StatusLocation.shared, let status = DictationStatus.load(at: url), !status.isStale(at: now) else {
            return DictationStatus(updatedAt: now)
        }

        return status
    }
}
