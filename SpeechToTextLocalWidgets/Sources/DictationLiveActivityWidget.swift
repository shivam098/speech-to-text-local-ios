import ActivityKit
import AppIntents
import DictationStatusKit
import SwiftUI
import WidgetKit

/// Shown while a session is on (iOS requires it for recording started by the control), on the Lock Screen and in the
/// Dynamic Island: the microphone as it is, how long the dictation has been going (or, while the session waits, when
/// the microphone turns off by itself), and End. The app updates it only when what it shows changes; the only clock is
/// the system's own timer, and only during a dictation.
struct DictationLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: DictationActivityAttributes.self) { context in
            DictationLockScreenView(status: context.state, isStale: context.isStale)
                .activityBackgroundTint(Color.black.opacity(0.85))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label(context.state.title, systemImage: DictationStyle.icon(context.state))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(DictationStyle.accent(context.state))
                        .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    SessionTimeText(status: context.state, compact: true)
                        .font(.caption.monospacedDigit())
                        .padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack(alignment: .center) {
                        Text(DictationStyle.detail(context.state, isStale: context.isStale))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                        Spacer(minLength: 0)
                        EndSessionButton()
                    }
                    .padding(.horizontal, 4)
                }
            } compactLeading: {
                Image(systemName: DictationStyle.icon(context.state))
                    .foregroundStyle(DictationStyle.accent(context.state))
            } compactTrailing: {
                SessionTimeText(status: context.state, compact: true)
                    .font(.caption2.monospacedDigit())
                    .minimumScaleFactor(0.6)
                    .frame(maxWidth: 44)
            } minimal: {
                Image(systemName: DictationStyle.icon(context.state))
                    .foregroundStyle(DictationStyle.accent(context.state))
            }
            .keylineTint(.orange)
        }
    }
}

struct DictationLockScreenView: View {
    let status: DictationStatus
    let isStale: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            ZStack {
                Circle()
                    .fill(DictationStyle.accent(status).opacity(0.25))
                Image(systemName: DictationStyle.icon(status))
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(DictationStyle.accent(status))
            }
            .frame(width: 40, height: 40)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(status.title)
                        .font(.headline)
                    SessionTimeText(status: status, compact: false)
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Text(DictationStyle.detail(status, isStale: isStale))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Text("\(status.language.title) · On this iPhone")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            EndSessionButton()
        }
        .padding(14)
        .foregroundStyle(.white)
    }
}

struct EndSessionButton: View {
    var body: some View {
        Button(intent: EndDictationSessionLiveIntent()) {
            Label("End", systemImage: "stop.fill")
                .font(.caption.weight(.semibold))
        }
        .tint(.orange)
        .accessibilityLabel("End dictation session")
    }
}

/// During a dictation, how long it has been going (the system's timer, which the app never updates); while the session
/// waits, the fixed time the microphone turns off by itself, so nothing changes every second for a session left on.
struct SessionTimeText: View {
    let status: DictationStatus
    let compact: Bool

    var body: some View {
        if let start = status.dictationStartedAt {
            Text(timerInterval: start...Date.distantFuture, countsDown: false)
                .multilineTextAlignment(.trailing)
        } else if let end = status.expiresAt {
            if compact {
                Text(end, style: .time)
            } else {
                Text("Off at ") + Text(end, style: .time)
            }
        } else {
            Text("")
        }
    }
}

enum DictationStyle {
    static func icon(_ status: DictationStatus) -> String {
        switch status.display {
        case .ready, .dictatingInApp: return "mic.fill"
        case .listening: return "waveform"
        case .transcribing: return "text.bubble"
        case .starting: return "mic"
        case .paused, .ending, .off: return "mic.slash"
        }
    }

    static func accent(_ status: DictationStatus) -> Color {
        status.micOn ? .orange : .gray
    }

    /// The app updates the Live Activity as the session changes; one it no longer updates (it was stopped) is marked.
    static func detail(_ status: DictationStatus, isStale: Bool) -> String {
        isStale ? "The session may have stopped. Open ThumbFree to check." : status.detail
    }
}
