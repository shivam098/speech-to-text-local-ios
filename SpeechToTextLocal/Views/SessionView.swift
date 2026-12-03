import DictationKit
import SwiftUI

/// The Flow tab: the session (on or off, honestly), the model, and how to dictate with the keyboard.
struct SessionView: View {
    @EnvironmentObject private var flow: FlowController
    @Binding var showSetup: Bool
    @State private var keyboardAdded = KeyboardSetup.isAdded
    @State private var fullAccess = KeyboardSetup.hasFullAccess
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    if flow.pendingRoute == .startSession, flow.hasSession {
                        goBackBanner
                    }

                    SessionCard()
                    if !setupDone {
                        setupCard
                    }

                    howToCard
                }
                .padding(16)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("Speech To Text Local")
            .navigationBarTitleDisplayMode(.inline)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                refreshSetup()
            }
        }
        .onAppear(perform: refreshSetup)
        .onChange(of: flow.state.phase) { _, phase in
            if phase == .off, flow.pendingRoute == .startSession {
                flow.pendingRoute = nil
            }
        }
    }

    private var setupDone: Bool {
        keyboardAdded && fullAccess && (flow.micPermission == .granted || flow.usesTestAudio)
    }

    private func refreshSetup() {
        keyboardAdded = KeyboardSetup.isAdded
        fullAccess = KeyboardSetup.hasFullAccess
    }

    private var goBackBanner: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "arrow.uturn.backward.circle.fill")
                .font(.title2)
                .foregroundStyle(.white)
            VStack(alignment: .leading, spacing: 4) {
                Text("Session on. Go back to your app")
                    .font(.headline)
                    .foregroundStyle(.white)
                Text("Tap ◀ at the top left (or swipe right along the bottom edge), then tap the keyboard's mic.")
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.9))
            }

            Spacer(minLength: 0)
            Button {
                flow.pendingRoute = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(.white)
            }
            .accessibilityLabel("Dismiss")
        }
        .padding(16)
        .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 18))
        .accessibilityIdentifier("session.goBack")
    }

    private var setupCard: some View {
        Card {
            Text("Set up the keyboard")
                .font(.headline)
            CheckRow(
                title: "Add the keyboard",
                detail: "Settings › General › Keyboard › Keyboards › Add New Keyboard › Speech To Text Local.",
                done: keyboardAdded)
            CheckRow(
                title: "Allow Full Access",
                detail: "So the keyboard can reach this app. Nothing you say leaves your iPhone.",
                done: fullAccess)
            CheckRow(
                title: "Allow the microphone",
                detail: flow.usesTestAudio ? "Test audio replaces the microphone in this build." : "The app listens; keyboards can't.",
                done: flow.micPermission == .granted || flow.usesTestAudio)
            Button("Open the setup guide") { showSetup = true }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("session.setupGuide")
        }
    }

    private var howToCard: some View {
        Card {
            Text("Dictate in any app")
                .font(.headline)
            VStack(alignment: .leading, spacing: 8) {
                step(1, "Start a session here (or with the Action button: Settings › Action Button › Shortcut › Speech To Text Local).")
                step(2, "In any app, switch to the Speech To Text Local keyboard with 🌐.")
                step(3, "Tap the mic and speak. Tap ✓ and the text is typed where your cursor is; ✕ throws it away.")
                step(4, "EN / HI+EN on the keyboard switches between English and Hindi + English.")
            }
            .font(.footnote)
        }
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text("\(number)")
                .font(.footnote.weight(.bold))
                .frame(width: 20, height: 20)
                .background(Circle().fill(Color.accentColor.opacity(0.15)))
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The session as it is: off, starting, on (the microphone is on, so iOS shows its indicator), listening, writing or
/// paused (the microphone stopped: a call, Siri).
struct SessionCard: View {
    @EnvironmentObject private var flow: FlowController

    var body: some View {
        Card {
            HStack(spacing: 10) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 12, height: 12)
                Text(title)
                    .font(.title3.weight(.semibold))
                    .accessibilityIdentifier("session.status")
                Spacer()
                if micOn {
                    Label("Mic on", systemImage: "mic.fill")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.orange.opacity(0.18), in: Capsule())
                        .foregroundStyle(.orange)
                        .accessibilityIdentifier("session.micOn")
                }
            }

            detail
            modelRow

            if flow.usesTestAudio {
                Label("Test audio replaces the microphone (debug build).", systemImage: "waveform.badge.magnifyingglass")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            if flow.hasSession {
                idlePicker
                Button(role: .destructive) {
                    flow.endSession()
                } label: {
                    Text("End session")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .accessibilityIdentifier("session.end")
            } else {
                Button {
                    flow.startSession()
                } label: {
                    Label("Start session", systemImage: "mic.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(flow.appDictation != nil)
                .accessibilityIdentifier("session.start")
            }
        }
    }

    private var phase: FlowPhase { flow.state.phase }

    private var micOn: Bool { flow.micActive }

    private var title: String {
        if flow.isEnding {
            return "Ending…"
        }

        switch phase {
        case .off: return "Session off"
        case .starting: return "Starting…"
        case .ready: return "Session on"
        case .listening: return "Listening"
        case .transcribing: return "Writing…"
        case .paused: return "Paused"
        }
    }

    private var dotColor: Color {
        switch phase {
        case .off: return .secondary
        case .starting, .paused: return .yellow
        case .ready: return .green
        case .listening, .transcribing: return .orange
        }
    }

    @ViewBuilder private var detail: some View {
        VStack(alignment: .leading, spacing: 6) {
            switch phase {
            case .off:
                if let reason = flow.lastEnd {
                    Text(reason.explanation)
                        .font(.subheadline)
                        .accessibilityIdentifier("session.ended")
                }

                if let message = flow.state.message {
                    Text(message)
                        .font(.subheadline)
                        .foregroundStyle(.orange)
                }

                Text("Start a session to dictate with the keyboard. While it's on, the microphone stays on and iOS shows its orange dot; only what you say between the keyboard's mic and ✓ becomes text, on this iPhone.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            case .starting:
                Text(flow.state.message ?? "Turning the microphone on…")
                    .font(.subheadline)
            case .ready:
                Text("Waiting for the keyboard. Nothing is transcribed until you tap its mic.")
                    .font(.subheadline)
                if let expires = flow.state.expiresAt {
                    (Text("Ends at ") + Text(expires, style: .time) + Text(" if you don't dictate."))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                if let message = flow.state.message {
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
            case .paused:
                Text(flow.state.message ?? "The microphone is paused.")
                    .font(.subheadline)
                    .foregroundStyle(.orange)
                    .accessibilityIdentifier("session.paused")
                Text("No dictation starts until the microphone is back. It comes back on its own after a call or Siri.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Button("Try the microphone again") {
                    flow.startSession()
                }
                .accessibilityIdentifier("session.resume")
            case .listening, .transcribing:
                if flow.isEnding {
                    Text("The microphone is off. The last dictation is being written; then the session ends.")
                        .font(.subheadline)
                        .accessibilityIdentifier("session.ending")
                }

                if let progress = flow.state.dictation {
                    HStack {
                        LevelMeter(level: phase == .listening ? progress.level : 0, color: .orange)
                        Spacer()
                        ElapsedLabel(since: progress.startedAt)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }

                    let words = LiveTextPreview.text(progress)
                    Text(words.isEmpty ? (flow.activeOwner == .app ? "Dictating in the app…" : "Dictating from the keyboard…") : words)
                        .font(.subheadline)
                        .lineLimit(4)
                        .accessibilityIdentifier("session.preview")
                }
            }

            if let note = flow.lastDelivery, phase != .listening, phase != .transcribing {
                Text(note.delivery == .inserted
                    ? "Last dictation was typed into your app."
                    : note.delivery == .savedToHistory
                    ? "Last dictation was kept in History: the keyboard was in another app or text box."
                    : "Last dictation was thrown away.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("session.lastDelivery")
            }
        }
    }

    private var modelRow: some View {
        NavigationLink {
            ModelPickerView()
        } label: {
            HStack {
                Image(systemName: "cpu")
                VStack(alignment: .leading, spacing: 2) {
                    Text(modelTitle)
                        .font(.subheadline.weight(.medium))
                    Text(flow.loadedModelID != nil && flow.loadedModelID == currentModel?.id ? "Loaded · \(flow.engine.name)" : flow.engine.name)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(12)
            .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("session.model")
    }

    private var currentModel: SpeechModelInfo? { flow.model(for: flow.settings.language) }

    private var modelTitle: String {
        let language = flow.settings.language
        return "\(language.title) · \(flow.settings.tier(for: language).title)"
    }

    private var idlePicker: some View {
        HStack {
            Text("End after no dictation for")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Spacer()
            Picker("End after", selection: Binding(
                get: { flow.settings.sessionIdleMinutes },
                set: { minutes in flow.updateSettings { $0.sessionIdleMinutes = minutes } })
            ) {
                ForEach(FlowSettings.idleMinuteChoices, id: \.self) { minutes in
                    Text(minutes == 60 ? "1 h" : "\(minutes) min").tag(minutes)
                }
            }
            .pickerStyle(.segmented)
            .frame(width: 180)
        }
    }
}

/// The words of a dictation in progress, finished phrases and the one being spoken.
enum LiveTextPreview {
    static func text(_ progress: DictationProgress) -> String {
        (progress.phrases + [progress.partial])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}
