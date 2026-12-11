import DictationKit
import SwiftUI

/// The app's tabs: the flow session (with My words), the dictation pad, History and Settings. The setup guide covers
/// them until it's done, and comes back from Settings or a link. Opened by the keyboard's mic, the app shows only
/// that it's listening and how to go back.
struct RootView: View {
    @EnvironmentObject private var flow: FlowController
    @State private var tab: Tab = .flow
    @State private var showSetup = false
    #if DEBUG
    @State private var showFullTextBox = FullTextBoxView.isRequested
    #endif

    enum Tab: Hashable {
        case flow, pad, history, settings
    }

    /// What covers the tabs: one at a time, the keyboard's dictation first.
    enum Cover: Identifiable {
        case keyboardDictation
        case setup

        var id: Self { self }
    }

    var body: some View {
        TabView(selection: $tab) {
            SessionView(showSetup: $showSetup)
                .tabItem { Label("Flow", systemImage: "waveform") }
                .tag(Tab.flow)
            DictationPadView()
                .tabItem { Label("Dictate", systemImage: "square.and.pencil") }
                .tag(Tab.pad)
            HistoryView()
                .tabItem { Label("History", systemImage: "clock.arrow.circlepath") }
                .tag(Tab.history)
            SettingsView(showSetup: $showSetup)
                .tabItem { Label("Settings", systemImage: "gearshape") }
                .tag(Tab.settings)
        }
        .fullScreenCover(item: coverBinding) { cover in
            switch cover {
            case .keyboardDictation:
                KeyboardDictationView()
                    .environmentObject(flow)
            case .setup:
                OnboardingView {
                    flow.updateSettings { $0.onboardingDone = true }
                    showSetup = false
                }
                .environmentObject(flow)
            }
        }
        .sheet(isPresented: clipboardBinding) {
            ClipboardDictationView()
                .environmentObject(flow)
        }
        #if DEBUG
        .sheet(isPresented: $showFullTextBox) {
            FullTextBoxView()
        }
        #endif
        .onChange(of: flow.pendingRoute) { _, route in
            switch route {
            case .setup:
                showSetup = true
                flow.pendingRoute = nil
            case .history:
                tab = .history
                flow.pendingRoute = nil
            case .startSession, .endSession, .keyboardDictation:
                tab = .flow
            case .dictateToClipboard, nil:
                break
            }
        }
    }

    private var coverBinding: Binding<Cover?> {
        Binding(
            get: {
                if case .keyboardDictation = flow.pendingRoute {
                    return .keyboardDictation
                }

                return !flow.settings.onboardingDone || showSetup ? .setup : nil
            },
            set: { cover in
                // Each cover closes itself through the flow (onboarding done, the listening screen's buttons).
                if cover == nil {
                    showSetup = false
                }
            })
    }

    private var clipboardBinding: Binding<Bool> {
        Binding(
            get: { flow.pendingRoute == .dictateToClipboard },
            set: { presented in
                guard !presented else { return }
                // Swiped away while listening: nothing is copied.
                if flow.appDictation?.source == HistoryStore.sourceClipboard {
                    flow.cancelAppDictation()
                }

                flow.pendingRoute = nil
            })
    }
}
