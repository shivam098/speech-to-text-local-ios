import AVFoundation
import DictationKit
import SwiftUI
import UIKit

/// Whether the keyboard is set up, as far as the app can tell.
enum KeyboardSetup {
    /// The keyboard was added in Settings (iOS lists the active keyboards in the global defaults).
    static var isAdded: Bool {
        let keyboards = UserDefaults.standard.object(forKey: "AppleKeyboards") as? [String] ?? []
        return keyboards.contains(AppGroup.keyboardBundleIdentifier)
    }

    /// The keyboard has been shown with Full Access (it notes that in the App Group, which needs Full Access).
    static var hasFullAccess: Bool { SettingsStore.shared.keyboardHasFullAccess }

    static func openSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}

/// The microphone's level as bars that rise and fall around the middle.
struct LevelMeter: View {
    let level: Float
    var color: Color = .accentColor
    private let weights: [CGFloat] = [0.35, 0.6, 0.85, 1, 0.85, 0.6, 0.35]

    var body: some View {
        HStack(spacing: 4) {
            ForEach(weights.indices, id: \.self) { index in
                Capsule()
                    .fill(color)
                    .frame(width: 6, height: max(5, 30 * CGFloat(level) * weights[index]))
            }
        }
        .frame(height: 30)
        .animation(.easeOut(duration: 0.12), value: level)
        .accessibilityHidden(true)
    }
}

/// Minutes and seconds since `since`, ticking.
struct ElapsedLabel: View {
    let since: Date

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let seconds = max(0, Int(context.date.timeIntervalSince(since)))
            Text(String(format: "%d:%02d", seconds / 60, seconds % 60))
                .monospacedDigit()
        }
    }
}

/// A row of the setup checklist.
struct CheckRow: View {
    let title: String
    let detail: String
    let done: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: done ? "checkmark.circle.fill" : "circle")
                .font(.title3)
                .foregroundStyle(done ? Color.green : Color.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(done ? "Done" : "Not done")
    }
}

/// A card on the Flow screen.
struct Card<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
    }
}

extension FlowEndReason {
    /// Why the last session ended, for the session card.
    var explanation: String {
        switch self {
        case .user: return "You ended the session. The microphone is off."
        case .idle: return "The session ended after no dictation for a while. The microphone is off."
        case .interrupted: return "A call or another app took the microphone, so the session ended."
        case .failed: return "The session couldn't keep the microphone on."
        }
    }
}

extension SpeechTier {
    /// What each model is good at, as the Mac's settings put it.
    func summary(for language: SpeechLanguage) -> String {
        switch (language, self) {
        case (.english, .fast): return "Quick and light. The default."
        case (.english, .live): return "Streams word by word while you speak."
        case (.english, .accurate): return "Best for long or technical dictation. Slower."
        case (.hindiEnglish, .fast): return "Quick Hinglish, typed in Roman letters. Best for the keyboard."
        case (.hindiEnglish, .accurate):
            return "Better with mixed Hindi and English, but much slower, and slower still when used from the keyboard. You see the fast model's words while you speak; the text comes when you stop."
        case (.hindiEnglish, .live): return "Uses the fast model."
        }
    }
}
