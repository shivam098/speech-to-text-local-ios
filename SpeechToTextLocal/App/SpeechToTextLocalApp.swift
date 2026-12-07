import SwiftUI

@main
struct SpeechToTextLocalApp: App {
    @StateObject private var flow = FlowController.shared
    @StateObject private var pad = DictationPadDocument()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(flow)
                .environmentObject(pad)
                .onOpenURL { flow.open($0) }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active: flow.sceneBecameActive()
            case .inactive: flow.sceneWillResignActive()
            case .background: flow.sceneEnteredBackground()
            @unknown default: break
            }
        }
    }
}
