import AVFoundation
import DictationKit
import SwiftUI

/// The setup guide: add the keyboard, allow Full Access, allow the microphone, try it. Each step shows whether it's
/// done; the guide can be finished at any point and opened again from Settings.
struct OnboardingView: View {
    @EnvironmentObject private var flow: FlowController
    @Environment(\.scenePhase) private var scenePhase
    @State private var keyboardAdded = KeyboardSetup.isAdded
    @State private var fullAccess = KeyboardSetup.hasFullAccess
    let onDone: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    header
                    stepCard(
                        number: 1, title: "Add the keyboard", done: keyboardAdded,
                        text: "Settings › General › Keyboard › Keyboards › Add New Keyboard… › Speech To Text Local. (Or Settings › Apps › Speech To Text Local › Keyboards.)",
                        id: "onboarding.keyboard"
                    ) {
                        Button("Open Settings", action: KeyboardSetup.openSettings)
                            .buttonStyle(.bordered)
                    }

                    stepCard(
                        number: 2, title: "Allow Full Access", done: fullAccess,
                        text: "iOS doesn't let keyboards use the microphone, so this app listens and the keyboard asks it for the text. The keyboard needs Full Access to reach the app. Everything stays on this iPhone: no account, no internet.",
                        id: "onboarding.fullAccess"
                    ) {
                        if !fullAccess {
                            Text("Turn on Allow Full Access under Speech To Text Local in the same Keyboards screen, then show the keyboard once.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }

                    stepCard(
                        number: 3, title: "Allow the microphone", done: micReady,
                        text: "The app records only while a session runs and turns your words into text on this iPhone.",
                        id: "onboarding.mic"
                    ) {
                        if flow.usesTestAudio {
                            Text("Test audio replaces the microphone in this debug build.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        } else if flow.micPermission == .denied {
                            Button("Turn it on in Settings", action: KeyboardSetup.openSettings)
                                .buttonStyle(.bordered)
                        } else if flow.micPermission != .granted {
                            Button("Allow microphone") {
                                Task { _ = await flow.requestMicPermission() }
                            }
                            .buttonStyle(.borderedProminent)
                            .accessibilityIdentifier("onboarding.allowMic")
                        }
                    }

                    stepCard(
                        number: 4, title: "Dictate", done: false,
                        text: "Start a session, open any app, switch to the keyboard with 🌐 and tap the mic. Tap ✓ to type what you said. The session ends by itself after 15 minutes without dictation (you can change that).",
                        id: "onboarding.try"
                    ) {
                        EmptyView()
                    }
                }
                .padding(20)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .safeAreaInset(edge: .bottom) {
                Button(action: onDone) {
                    Text(allDone ? "Start dictating" : "Done")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .background(.bar)
                .accessibilityIdentifier("onboarding.done")
            }
            .navigationTitle("Set up")
            .navigationBarTitleDisplayMode(.inline)
        }
        .onAppear(perform: refresh)
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                refresh()
            }
        }
    }

    private var micReady: Bool { flow.micPermission == .granted || flow.usesTestAudio }

    private var allDone: Bool { keyboardAdded && fullAccess && micReady }

    private func refresh() {
        keyboardAdded = KeyboardSetup.isAdded
        fullAccess = KeyboardSetup.hasFullAccess
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(systemName: "waveform.circle.fill")
                .font(.system(size: 52))
                .foregroundStyle(Color.accentColor)
            Text("Dictate in any app")
                .font(.largeTitle.weight(.bold))
            Text("Speak and the Speech To Text Local keyboard types it, in English or Hindi + English, with speech models that run on this iPhone.")
                .font(.body)
                .foregroundStyle(.secondary)
        }
    }

    private func stepCard<Extra: View>(
        number: Int,
        title: String,
        done: Bool,
        text: String,
        id: String,
        @ViewBuilder extra: () -> Extra
    ) -> some View {
        let extra = extra()
        return Card {
            HStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(done ? Color.green : Color.accentColor.opacity(0.15))
                        .frame(width: 28, height: 28)
                    if done {
                        Image(systemName: "checkmark")
                            .font(.footnote.weight(.bold))
                            .foregroundStyle(.white)
                    } else {
                        Text("\(number)")
                            .font(.footnote.weight(.bold))
                    }
                }

                Text(title)
                    .font(.headline)
                Spacer()
            }

            Text(text)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            extra
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(id)
    }
}
