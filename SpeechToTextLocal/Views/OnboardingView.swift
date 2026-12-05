import AVFoundation
import DictationKit
import SwiftUI

/// The setup guide: add the keyboard, allow Full Access, allow the microphone, try it. Each step shows whether it's
/// done; the guide can be finished at any point and opened again from Settings.
struct OnboardingView: View {
    @EnvironmentObject private var flow: FlowController
    @Environment(\.scenePhase) private var scenePhase
    @State private var hasConnected = KeyboardSetup.hasConnected
    let onDone: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    header
                    stepCard(
                        number: 1, title: "Add the keyboard", done: hasConnected,
                        text: "Settings › General › Keyboard › Keyboards › Add New Keyboard… › Speech To Text Local. (Or Settings › Apps › Speech To Text Local › Keyboards.)",
                        id: "onboarding.keyboard"
                    ) {
                        Button("Open Settings", action: KeyboardSetup.openSettings)
                            .buttonStyle(.bordered)
                    }

                    stepCard(
                        number: 2, title: "Optional: connect voice features", done: hasConnected,
                        text: "You can type without Full Access. For offline voice and History, allow the keyboard to communicate with this app using Full Access. The app records, not the keyboard.",
                        id: "onboarding.fullAccess"
                    ) {
                        if hasConnected {
                            Text("The keyboard has connected before. If voice stops working, check Full Access in Settings.")
                                .font(.footnote)
                        } else {
                            Text("Turn on Allow Full Access under Speech To Text Local in the same Keyboards screen, then show the keyboard once.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }

                    stepCard(
                        number: 3, title: "Allow the microphone", done: micReady,
                        text: "The app uses the microphone for keyboard sessions and in-app dictation. It turns your words into text on this device.",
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

    private var allDone: Bool { hasConnected && micReady }

    private func refresh() {
        hasConnected = KeyboardSetup.hasConnected
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(systemName: "waveform.circle.fill")
                .font(.system(size: 52))
                .foregroundStyle(Color.accentColor)
            Text("Dictate in any app")
                .font(.largeTitle.weight(.bold))
            Text("Speak and the Speech To Text Local keyboard types it, in English or Hindi + English, with speech models that run on this device.")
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
