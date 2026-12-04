import DictationKit
import SwiftUI

/// The keyboard as Wispr Flow's: a big mic in the middle; while you speak, ✕, the level, the time and ✓, with the
/// words as they're heard; space, delete, return and the language below.
struct KeyboardView: View {
    @ObservedObject var model: KeyboardModel

    var body: some View {
        VStack(spacing: 6) {
            topBar
            ZStack {
                middle
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            bottomRow
        }
        .padding(.horizontal, 6)
        .padding(.top, 6)
        .padding(.bottom, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Top

    private var topBar: some View {
        HStack(spacing: 8) {
            Button(action: model.toggleLanguage) {
                HStack(spacing: 4) {
                    Image(systemName: "globe.asia.australia")
                    Text(model.language.shortTitle)
                        .fontWeight(.semibold)
                }
                .font(.footnote)
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(Capsule().fill(Keys.special))
            }
            .buttonStyle(.plain)
            .disabled(model.state.isDictating || model.state == .needsFullAccess)
            .accessibilityLabel("Language: \(model.language.title). Switch to \(model.language.toggled.title)")
            .accessibilityIdentifier("kb.language")

            Text(statusLine)
                .font(.footnote)
                .foregroundStyle(statusIsWarning ? Color.orange : Color.secondary)
                .lineLimit(2)
                .minimumScaleFactor(0.85)
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("kb.status")

            Button(action: model.toggleHistory) {
                Image(systemName: model.showingHistory ? "xmark" : "clock.arrow.circlepath")
                    .font(.footnote.weight(.semibold))
                    .frame(width: 40, height: 30)
                    .background(Capsule().fill(Keys.special))
            }
            .buttonStyle(.plain)
            .opacity(historyAvailable ? 1 : 0)
            .disabled(!historyAvailable)
            .accessibilityLabel(model.showingHistory ? "Close History" : "History")
            .accessibilityIdentifier("kb.history")

            Button(action: model.undo) {
                Image(systemName: "arrow.uturn.backward")
                    .font(.footnote.weight(.semibold))
                    .frame(width: 44, height: 30)
                    .background(Capsule().fill(Keys.special))
            }
            .buttonStyle(.plain)
            .opacity(model.canUndo && !model.state.isDictating ? 1 : 0)
            .disabled(!model.canUndo || model.state.isDictating)
            .accessibilityLabel("Undo the last dictation")
            .accessibilityIdentifier("kb.undo")
        }
        .frame(height: 32)
    }

    private var historyAvailable: Bool { model.state != .needsFullAccess && !model.state.isDictating }

    private var statusIsWarning: Bool { model.notice != nil || model.message != nil }

    private var statusLine: String {
        if let notice = model.notice {
            return notice
        }

        if let message = model.message {
            return message
        }

        switch model.state {
        case .needsFullAccess: return "Full Access is off"
        case .checking: return "Connecting to the app…"
        case .noSession: return "No session"
        case .sessionStarting: return model.snapshot?.message ?? "Starting the session…"
        case .ready:
            if let message = model.snapshot?.message {
                return message
            }

            return model.modelLabel
        case .appDictating: return "Dictating in the app…"
        case .paused: return model.snapshot?.message ?? "Paused"
        case .starting: return "Starting…"
        case .listening: return "Listening · \(model.language.title)"
        case .finishing: return "Writing…"
        }
    }

    // MARK: Middle

    @ViewBuilder private var middle: some View {
        if model.showingHistory {
            historyList
        } else {
            stateView
        }
    }

    private var historyList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 6) {
                if model.recent.isEmpty {
                    Text("Nothing in History yet.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 30)
                }

                ForEach(model.recent) { item in
                    Button {
                        model.insertHistory(item)
                    } label: {
                        Text(item.isComplete ? item.excerpt : item.excerpt + "…")
                            .font(.callout)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(RoundedRectangle(cornerRadius: 8).fill(Keys.key))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("kb.historyItem")
                }
            }
            .padding(.horizontal, 4)
        }
    }

    @ViewBuilder private var stateView: some View {
        switch model.state {
        case .needsFullAccess:
            VStack(spacing: 6) {
                Text("Allow Full Access to dictate")
                    .font(.headline)
                Text("Settings › General › Keyboard › Keyboards › Speech To Text Local › Allow Full Access. The app listens; the keyboard needs Full Access to talk to it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 12)
            .accessibilityIdentifier("kb.fullAccess")

        case .checking, .sessionStarting:
            VStack(spacing: 8) {
                pendingChip
                ProgressView()
            }

        case .noSession:
            VStack(spacing: 8) {
                pendingChip
                Button(action: model.startSessionTapped) {
                    Label("Start session", systemImage: "mic.badge.plus")
                        .font(.headline)
                        .padding(.horizontal, 22)
                        .frame(height: 48)
                        .background(Capsule().fill(Color.accentColor))
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("kb.startSession")
                Text("Opens the app to turn the microphone on. Then swipe back here.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

        case .ready:
            VStack(spacing: 6) {
                pendingChip
                Button(action: model.micTapped) {
                    Image(systemName: "mic.fill")
                        .font(.system(size: 30, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 76, height: 76)
                        .background(Circle().fill(Color.accentColor))
                        .shadow(color: .black.opacity(0.15), radius: 4, y: 2)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dictate")
                .accessibilityIdentifier("kb.mic")
            }

        case .paused:
            VStack(spacing: 6) {
                pendingChip
                Image(systemName: "mic.slash.fill")
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 76, height: 76)
                    .background(Circle().fill(Keys.special))
                    .accessibilityLabel("Dictation is paused")
                    .accessibilityIdentifier("kb.paused")
                Text("Dictation starts again when the microphone is back.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

        case .appDictating:
            VStack(spacing: 6) {
                pendingChip
                Image(systemName: "mic.fill")
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 76, height: 76)
                    .background(Circle().fill(Keys.special))
                    .accessibilityLabel("The app is dictating")
                    .accessibilityIdentifier("kb.appDictating")
                Text("The app is using the microphone. Its text stays in the app.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

        case .starting, .listening, .finishing:
            dictating
        }
    }

    @ViewBuilder private var pendingChip: some View {
        if let pending = model.pendingInsert {
            HStack(spacing: 6) {
                Button(action: model.insertPending) {
                    HStack(spacing: 6) {
                        Image(systemName: "text.insert")
                        Text("Insert: \(pending.text)")
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .font(.footnote)
                    .padding(.horizontal, 12)
                    .frame(height: 30)
                    .background(Capsule().fill(Keys.key))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("kb.insertPending")
                Button(action: model.dismissPending) {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.bold))
                        .frame(width: 30, height: 30)
                        .background(Circle().fill(Keys.special))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss")
            }
            .padding(.horizontal, 8)
        }
    }

    private var dictating: some View {
        VStack(spacing: 8) {
            HStack {
                Button(action: model.cancelTapped) {
                    Image(systemName: "xmark")
                        .font(.system(size: 20, weight: .bold))
                        .frame(width: 56, height: 56)
                        .background(Circle().fill(Keys.special))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Cancel dictation")
                .accessibilityIdentifier("kb.cancel")

                Spacer()
                VStack(spacing: 6) {
                    if case .finishing = model.state {
                        ProgressView()
                            .frame(height: 28)
                    } else {
                        LevelBars(level: model.level)
                            .frame(width: 120, height: 28)
                    }

                    ElapsedTime(since: model.startedAt)
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                Spacer()
                Button(action: model.doneTapped) {
                    Image(systemName: "checkmark")
                        .font(.system(size: 22, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 56, height: 56)
                        .background(Circle().fill(Color.accentColor))
                }
                .buttonStyle(.plain)
                .disabled({ if case .finishing = model.state { return true } else { return false } }())
                .accessibilityLabel("Insert the text")
                .accessibilityIdentifier("kb.done")
            }
            .padding(.horizontal, 18)

            Text(model.preview.isEmpty ? " " : model.preview)
                .font(.callout)
                .lineLimit(2)
                .truncationMode(.head)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 12)
                .accessibilityIdentifier("kb.preview")
        }
    }

    // MARK: Bottom

    @ViewBuilder private var bottomRow: some View {
        if model.state.isDictating {
            Text("Keep talking — tap ✓ to insert, ✕ to cancel")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .frame(height: 42)
        } else {
            HStack(spacing: 6) {
                if model.needsGlobeKey {
                    Button(action: model.nextKeyboard) {
                        Image(systemName: "globe")
                            .frame(width: 44, height: 42)
                            .background(RoundedRectangle(cornerRadius: 6).fill(Keys.special))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Next keyboard")
                    .accessibilityIdentifier("kb.globe")
                }

                Button(action: model.space) {
                    Text("space")
                        .frame(maxWidth: .infinity)
                        .frame(height: 42)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Keys.key))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("kb.space")

                RepeatingKey(down: model.deleteDown, up: model.deleteUp) {
                    Image(systemName: "delete.left")
                        .frame(width: 52, height: 42)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Keys.special))
                }
                .accessibilityLabel("Delete")
                .accessibilityIdentifier("kb.delete")

                Button(action: model.returnKey) {
                    Text(model.returnKeyTitle)
                        .frame(width: 88, height: 42)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Keys.special))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("kb.return")
            }
            .font(.body)
            .foregroundStyle(.primary)
        }
    }
}

/// The system keyboard's key colours.
enum Keys {
    static let key = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.42, alpha: 1) : .white })
    static let special = Color(uiColor: UIColor {
        $0.userInterfaceStyle == .dark
            ? UIColor(white: 0.27, alpha: 1) : UIColor(red: 0.68, green: 0.70, blue: 0.74, alpha: 1)
    })
}

/// Delete: one character on touch, then repeating while held.
struct RepeatingKey<Label: View>: View {
    let down: () -> Void
    let up: () -> Void
    @ViewBuilder let label: () -> Label
    @State private var pressed = false

    var body: some View {
        label()
            .opacity(pressed ? 0.6 : 1)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        if !pressed {
                            pressed = true
                            down()
                        }
                    }
                    .onEnded { _ in
                        pressed = false
                        up()
                    })
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction {
                down()
                up()
            }
    }
}

/// The microphone's level as bars that rise and fall around the middle.
struct LevelBars: View {
    let level: Float
    private let weights: [CGFloat] = [0.45, 0.7, 0.9, 1, 0.9, 0.7, 0.45]

    var body: some View {
        HStack(spacing: 4) {
            ForEach(weights.indices, id: \.self) { index in
                Capsule()
                    .fill(Color.accentColor)
                    .frame(width: 6, height: max(5, 28 * CGFloat(level) * weights[index]))
            }
        }
        .animation(.easeOut(duration: 0.12), value: level)
        .accessibilityHidden(true)
    }
}

struct ElapsedTime: View {
    let since: Date?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let seconds = max(0, Int(context.date.timeIntervalSince(since ?? context.date)))
            Text(String(format: "%d:%02d", seconds / 60, seconds % 60))
        }
        .accessibilityIdentifier("kb.timer")
    }
}
