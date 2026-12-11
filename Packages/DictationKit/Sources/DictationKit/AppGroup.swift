import DictationStatusKit
import Foundation

/// The App Group the app and the keyboard share: its settings, the flow session's files and History. A keyboard
/// without Full Access can't open it, so everything the keyboard reads from here needs Full Access.
public enum AppGroup {
    public static let identifier = StatusLocation.group
    public static let appBundleIdentifier = "com.speechtotextlocal.app"
    public static let keyboardBundleIdentifier = "com.speechtotextlocal.app.keyboard"
    public static let urlScheme = "speechtotextlocal"

    /// The shared container, or nil when this build has no App Group entitlement (or a keyboard has no Full Access).
    public static var sharedContainerURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier)
    }

    /// The shared settings, or nil without the App Group.
    public static var sharedDefaults: UserDefaults? {
        guard sharedContainerURL != nil else { return nil }
        return UserDefaults(suiteName: identifier)
    }
}

/// Where the shared files are, under one root: the App Group container in the apps, a temporary folder in tests.
public struct FlowPaths: Sendable, Equatable {
    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    /// The App Group container; without one (an unsigned build), the app's own Application Support folder, so the app
    /// still works on its own (the keyboard then can't reach it, which `isShared` reports).
    public static var shared: FlowPaths {
        if let url = AppGroup.sharedContainerURL {
            return FlowPaths(root: url)
        }

        let local = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return FlowPaths(root: local.appendingPathComponent("SpeechToTextLocal", isDirectory: true))
    }

    public static var isShared: Bool { AppGroup.sharedContainerURL != nil }

    /// Keyboard → app: one file per command.
    public var inbox: URL { root.appendingPathComponent("Flow/Inbox", isDirectory: true) }

    /// App → keyboard: the session's state, written whole.
    public var snapshot: URL { root.appendingPathComponent("Flow/snapshot.json") }

    /// App → Live Activity and Control Center control: the session with the microphone as it is (`DictationStatus`).
    public var status: URL { root.appendingPathComponent(StatusLocation.relativePath) }

    public var history: URL { root.appendingPathComponent("History/history.tsv") }

    /// DEBUG builds: audio files the app can play as its microphone.
    public var debugAudio: URL { root.appendingPathComponent("DebugAudio", isDirectory: true) }
}

/// Links into the app.
public enum FlowURL {
    /// Starts a flow session from a user-invoked app link or shortcut.
    public static let startSession = URL(string: "\(AppGroup.urlScheme)://session/start")!

    /// Opens the onboarding guide.
    public static let setup = URL(string: "\(AppGroup.urlScheme)://setup")!

    public static let history = URL(string: "\(AppGroup.urlScheme)://history")!

    /// The keyboard's mic with no session on: the app turns the microphone on and starts listening for the keyboard's
    /// dictation `requestID`, if the App Group has that `KeyboardLaunch` (recent) from the keyboard.
    public static func keyboardDictation(_ requestID: UUID) -> URL {
        URL(string: "\(AppGroup.urlScheme)://dictate/keyboard?id=\(requestID.uuidString)")!
    }

    public enum Route: Equatable, Sendable {
        case startSession
        case endSession
        case setup
        case history
        case dictateToClipboard
        case keyboardDictation(UUID)
    }

    public static func route(_ url: URL) -> Route? {
        guard url.scheme?.lowercased() == AppGroup.urlScheme else { return nil }
        let path = ([url.host ?? ""] + url.pathComponents.filter { $0 != "/" }).joined(separator: "/").lowercased()
        switch path {
        case "session/start", "session": return .startSession
        case "session/end", "session/stop": return .endSession
        case "setup", "onboarding": return .setup
        case "history": return .history
        case "dictate/clipboard", "clipboard": return .dictateToClipboard
        case "dictate/keyboard":
            let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                .first { $0.name == "id" }?.value.flatMap(UUID.init(uuidString:))
            return id.map(Route.keyboardDictation)
        default: return nil
        }
    }
}
