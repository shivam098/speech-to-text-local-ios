import DictationKit
import SwiftUI

/// The letter keys are local to the keyboard. Voice comes from the app: the mic dictates in place while its session is
/// on, and with none it opens the app, which turns the microphone on and starts listening.
struct KeyboardView: View {
    @ObservedObject var model: KeyboardModel
    @State private var prefersTyping = false
    @State private var shifted = false
    @State private var symbols = false

    var body: some View {
        VStack(spacing: 6) {
            topBar
            ZStack {
                middle
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            bottomRow
                .padding(.leading, 50) // The controller's persistent system input-mode button.
        }
        .padding(.horizontal, 6)
        .padding(.top, 6)
        .padding(.bottom, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Top

    private var topBar: some View {
        HStack(spacing: 8) {
            if model.state != .needsFullAccess {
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
                .disabled(model.state.isDictating)
                .accessibilityLabel("Language: \(model.language.title). Switch to \(model.language.toggled.title)")
                .accessibilityIdentifier("kb.language")
            }

            Text(statusLine)
                .font(.footnote)
                .foregroundStyle(statusIsWarning ? Color.orange : Color.secondary)
                .lineLimit(2)
                .minimumScaleFactor(0.85)
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("kb.status")

            if model.state.acceptsMic {
                Button(prefersTyping ? "Mic" : "ABC") {
                    if model.showingHistory { model.toggleHistory() }
                    prefersTyping.toggle()
                }
                .buttonStyle(.bordered)
                .accessibilityLabel(prefersTyping ? "Show dictation" : "Show character keys")
                .accessibilityIdentifier("kb.mode")
            }

            if historyAvailable {
                Button(action: model.toggleHistory) {
                    Image(systemName: model.showingHistory ? "xmark" : "clock.arrow.circlepath")
                        .font(.footnote.weight(.semibold))
                        .frame(width: 40, height: 30)
                        .background(Capsule().fill(Keys.special))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(model.showingHistory ? "Close History" : "History")
                .accessibilityIdentifier("kb.history")
            }

            if model.state != .needsFullAccess {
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
        case .needsFullAccess: return "Type here. Full Access is only needed for voice."
        case .checking, .noSession: return model.modelLabel
        case .sessionStarting: return model.snapshot?.message ?? "Starting the microphone…"
        case .ready:
            if let message = model.snapshot?.message {
                return message
            }

            return model.modelLabel
        case .appDictating: return "Dictating in the app…"
        case .paused: return model.snapshot?.message ?? "Paused"
        case .launching(let id, _):
            // The app's receipt: it has the request and is turning the microphone on.
            return model.snapshot?.receipts.contains(FlowReceipt(.start, id)) == true
                ? "Starting the microphone…" : "Opening ThumbFree…"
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
            typingPanel
        case .ready, .noSession, .checking, .sessionStarting:
            if prefersTyping {
                typingPanel
            } else {
                micPanel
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

        case .launching, .starting, .listening, .finishing:
            dictating
        }
    }

    /// The mic, always there for voice: in place with the session on, otherwise it opens the app to turn the
    /// microphone on (said under it, so opening the app is never a surprise).
    private var micPanel: some View {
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
            if model.state != .ready {
                Text("ThumbFree opens to turn the mic on.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("kb.micHint")
            }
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
                    if isWaiting {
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
                .disabled(isWaiting)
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

    /// Writing the text, or waiting for the app to start listening: nothing to insert yet.
    private var isWaiting: Bool {
        switch model.state {
        case .finishing, .launching: return true
        default: return false
        }
    }

    // MARK: Bottom

    private var typingPanel: some View {
        VStack(spacing: 4) {
            pendingChip
            characterKeys
        }
    }

    private var characterKeys: some View {
        let rows = symbols ? ["1234567890", "-/:;()$&@", ".,?!'\"#"] : ["qwertyuiop", "asdfghjkl", "zxcvbnm"]
        return VStack(spacing: 4) {
            ForEach(rows.indices, id: \.self) { row in
                HStack(spacing: 3) {
                    if row == 2 {
                        if !symbols {
                            Button {
                                shifted.toggle()
                            } label: {
                                Image(systemName: shifted ? "shift.fill" : "shift")
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                                    .background(RoundedRectangle(cornerRadius: 5).fill(Keys.special))
                            }
                            .accessibilityLabel("Shift")
                            .accessibilityIdentifier("kb.shift")
                        }
                        Button {
                            symbols.toggle()
                            shifted = false
                        } label: {
                            Text(symbols ? "ABC" : "123")
                                .font(.subheadline)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .background(RoundedRectangle(cornerRadius: 5).fill(Keys.special))
                        }
                        .accessibilityIdentifier("kb.symbols")
                    }
                    ForEach(Array(rows[row]).map(String.init), id: \.self) { key in
                        let text = shifted ? key.uppercased() : key
                        Button {
                            model.typeKey(text)
                            shifted = false
                        } label: {
                            Text(text)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .background(RoundedRectangle(cornerRadius: 5).fill(Keys.key))
                        }
                        .accessibilityIdentifier("kb.key.\(key)")
                    }
                }
            }
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private var bottomRow: some View {
        if model.state.isDictating {
            Text("Keep talking — tap ✓ to insert, ✕ to cancel")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .frame(height: 42)
        } else {
            HStack(spacing: 6) {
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
