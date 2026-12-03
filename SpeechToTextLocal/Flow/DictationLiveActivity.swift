import ActivityKit
import DictationKit
import Foundation
import WidgetKit

/// Shows the session's Live Activity. A protocol so the unit tests can check when it's shown (before the microphone
/// turns on for the control) without ActivityKit.
@MainActor
protocol LiveActivityPresenting: AnyObject {
    /// One is on screen: not ended, and not dismissed by the user.
    var isShowing: Bool { get }
    /// Shows one, or updates the one showing; throws why it can't (Live Activities are off, say).
    func start(_ status: DictationStatus, staleDate: Date?) throws
    func update(_ status: DictationStatus, staleDate: Date?)
    func end(_ status: DictationStatus)
    /// At launch: ends the ones left from before (the app was killed with a session on).
    func endLeftovers()
}

struct LiveActivityError: LocalizedError {
    let errorDescription: String?
}

enum LiveActivities {
    @MainActor
    static func make() -> LiveActivityPresenting {
        if #available(iOS 18.0, *) {
            return DictationLiveActivity()
        }

        return NoLiveActivity()
    }
}

/// The Control Center control and the Live Activity read `status.json` again.
enum DictationControls {
    static func reload() {
        if #available(iOS 18.0, *) {
            ControlCenter.shared.reloadControls(ofKind: DictationControlKind.session)
        }
    }
}

/// iOS 17: the widget extension, and so the Live Activity and the control, needs iOS 18.
@MainActor
final class NoLiveActivity: LiveActivityPresenting {
    var isShowing: Bool { false }

    func start(_ status: DictationStatus, staleDate: Date?) throws {
        throw LiveActivityError(errorDescription: "The Live Activity needs iOS 18 or later.")
    }

    func update(_ status: DictationStatus, staleDate: Date?) {}
    func end(_ status: DictationStatus) {}
    func endLeftovers() {}
}

@available(iOS 18.0, *)
@MainActor
final class DictationLiveActivity: LiveActivityPresenting {
    private var activity: Activity<DictationActivityAttributes>?
    /// Updates and the end are sent in order, one after the other.
    private var pending: Task<Void, Never>?

    var isShowing: Bool {
        guard let activity else { return false }
        switch activity.activityState {
        case .active, .stale: return true
        default: return false
        }
    }

    func start(_ status: DictationStatus, staleDate: Date?) throws {
        if isShowing {
            update(status, staleDate: staleDate)
            return
        }

        activity = nil
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            throw LiveActivityError(errorDescription:
                "Live Activities are off for Speech To Text Local. Turn them on in Settings › Speech To Text Local.")
        }

        do {
            activity = try Activity.request(
                attributes: DictationActivityAttributes(),
                content: ActivityContent(state: status, staleDate: staleDate),
                pushType: nil)
        } catch {
            throw LiveActivityError(errorDescription:
                "Speech To Text Local couldn't show its Live Activity (\(error.localizedDescription)).")
        }
    }

    func update(_ status: DictationStatus, staleDate: Date?) {
        guard let activity, isShowing else { return }
        let box = ActivityBox(activity: activity)
        enqueue { await Self.update(box, ActivityContent(state: status, staleDate: staleDate)) }
    }

    func end(_ status: DictationStatus) {
        guard let activity else { return }
        self.activity = nil
        let box = ActivityBox(activity: activity)
        enqueue { await Self.end(box, ActivityContent(state: status, staleDate: nil)) }
    }

    func endLeftovers() {
        for leftover in Activity<DictationActivityAttributes>.activities where leftover.id != activity?.id {
            let box = ActivityBox(activity: leftover)
            enqueue { await Self.end(box, nil) }
        }
    }

    private func enqueue(_ work: @escaping @Sendable () async -> Void) {
        let previous = pending
        pending = Task {
            await previous?.value
            await work()
        }
    }

    // `Activity` isn't Sendable; its async update and end are called from nonisolated helpers.
    private struct ActivityBox: @unchecked Sendable {
        let activity: Activity<DictationActivityAttributes>
    }

    private nonisolated static func update(
        _ box: ActivityBox, _ content: ActivityContent<DictationActivityAttributes.ContentState>
    ) async {
        await box.activity.update(content)
    }

    private nonisolated static func end(
        _ box: ActivityBox, _ content: ActivityContent<DictationActivityAttributes.ContentState>?
    ) async {
        await box.activity.end(content, dismissalPolicy: .immediate)
    }
}
