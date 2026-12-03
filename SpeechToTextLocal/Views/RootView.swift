import DictationKit
import SwiftUI

/// The app's tabs: the flow session, the dictation pad, History and Settings. The setup guide covers them until it's
/// done, and comes back from Settings or a link.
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
        .fullScreenCover(isPresented: setupBinding) {
            OnboardingView {
                flow.updateSettings { $0.onboardingDone = true }
                showSetup = false
            }
            .environmentObject(flow)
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
            case .startSession, .endSession:
                tab = .flow
            case .dictateToClipboard, nil:
                break
            }
        }
    }

    private var setupBinding: Binding<Bool> {
        Binding(
            get: { !flow.settings.onboardingDone || showSetup },
            set: { if !$0 { showSetup = false } })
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
