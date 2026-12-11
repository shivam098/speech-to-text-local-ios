import AVFoundation
import DictationKit
import SwiftUI

/// What the app shows when the keyboard's mic opened it (no session was on): the microphone turns on and the keyboard's
/// dictation is already listening, so all that's left is to go back to the app being typed in, where the keyboard
/// carries on and types the text at ✓.
struct KeyboardDictationView: View {
    @EnvironmentObject private var flow: FlowController

    var body: some View {
        VStack(spacing: 24) {
            Spacer(minLength: 0)
            icon
            VStack(spacing: 10) {
                Text(title)
                    .font(.title.weight(.bold))
                    .multilineTextAlignment(.center)
                    .accessibilityIdentifier("handoff.title")
                Text(detail)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("handoff.detail")
            }

            if case .listening(let progress) = state {
                VStack(spacing: 10) {
                    LevelMeter(level: progress.level, color: .orange)
                    let words = LiveTextPreview.text(progress)
                    if !words.isEmpty {
                        Text(words)
                            .font(.callout)
                            .lineLimit(3)
                            .truncationMode(.head)
                            .multilineTextAlignment(.center)
                            .accessibilityIdentifier("handoff.preview")
                    }
                }
            } else if isWaiting {
                ProgressView()
            }

            Spacer(minLength: 0)
            buttons
        }
        .padding(24)
        .frame(maxWidth: 520)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemBackground))
    }

    private var state: KeyboardLaunchState { flow.keyboardLaunchState ?? .starting }

    private var isWaiting: Bool {
        switch state {
        case .starting, .writing: return true
        default: return false
        }
    }

    private var failure: String? {
        guard case .finished(let result) = state else { return nil }
        switch result.outcome {
        case .failed, .noSession: return result.error ?? "The microphone didn't start."
        default: return nil
        }
    }

    private var title: String {
        switch state {
        case .starting: return "Starting the microphone…"
        case .listening: return "Listening — go back to your app"
        case .writing: return "Writing…"
        case .finished(let result):
            switch result.outcome {
            case .text: return "Your text is ready"
            case .empty: return "Didn't hear anything"
            case .cancelled: return "Cancelled"
            case .failed, .noSession: return "Couldn't start listening"
            }
        case .done: return "Done"
        }
    }

    private var detail: String {
        switch state {
        case .starting:
            return flow.micPermission == .undetermined && !flow.usesTestAudio
                ? "Allow the microphone so ThumbFree can listen for your keyboard."
                : "Then go back to your app and keep talking."
        case .listening:
            return "Tap ◀︎ at the top left, or swipe right along the bottom edge. Keep talking, then tap ✓ on the keyboard."
        case .writing:
            return "Go back to your app: the keyboard types it."
        case .finished(let result):
            if let failure {
                return failure
            }

            return result.outcome == .text
                ? "Go back to your app: the keyboard types it."
                : "Go back to your app and tap the keyboard's mic to try again."
        case .done:
            return "Go back to your app to keep typing."
        }
    }

    @ViewBuilder private var icon: some View {
        let listening: Bool = { if case .listening = state { return true } else { return false } }()
        Image(systemName: failure != nil ? "mic.slash.fill" : listening ? "mic.fill" : "waveform")
            .font(.system(size: 40, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 96, height: 96)
            .background(Circle().fill(failure != nil ? Color.secondary : listening ? Color.orange : Color.accentColor))
            .accessibilityHidden(true)
    }

    @ViewBuilder private var buttons: some View {
        switch state {
        case .starting, .listening:
            Button(role: .cancel) {
                flow.cancelKeyboardLaunch()
            } label: {
                Text("Cancel")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .accessibilityIdentifier("handoff.cancel")
        default:
            VStack(spacing: 12) {
                if failure != nil, flow.micPermission == .denied {
                    Button {
                        KeyboardSetup.openSettings()
                    } label: {
                        Text("Open Settings")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .accessibilityIdentifier("handoff.settings")
                }

                Button {
                    flow.closeKeyboardLaunch()
                } label: {
                    Text("Close")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .accessibilityIdentifier("handoff.close")
            }
        }
    }
}
