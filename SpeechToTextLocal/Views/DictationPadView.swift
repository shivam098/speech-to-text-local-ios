import DictationKit
import SwiftUI
import ThumbFreeCore
import UIKit

/// A notepad to dictate into without the keyboard: the app records itself (no session needed). With "Type as I
/// speak", finished phrases are typed while you go on talking, as the keyboard does.
struct DictationPadView: View {
    @EnvironmentObject private var flow: FlowController
    @AppStorage("padText") private var text = ""
    @State private var typing: LiveTyping?
    @State private var pending = ""
    @State private var running = false
    @State private var notice: String?
    @FocusState private var editing: Bool

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                ZStack(alignment: .topLeading) {
                    TextEditor(text: $text)
                        .focused($editing)
                        .scrollContentBackground(.hidden)
                        .padding(8)
                        .accessibilityIdentifier("pad.text")
                    if text.isEmpty && !running {
                        Text("Tap the mic and speak. Your words appear here.")
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 13)
                            .padding(.vertical, 16)
                            .allowsHitTesting(false)
                    }
                }
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))

                if running {
                    VStack(spacing: 6) {
                        HStack {
                            LevelMeter(level: progress?.level ?? 0, color: .red)
                            Spacer()
                            if let progress {
                                ElapsedLabel(since: progress.startedAt)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        Text(pending.isEmpty ? "Listening…" : pending)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .lineLimit(3)
                            .accessibilityIdentifier("pad.preview")
                    }
                    .padding(.horizontal, 4)
                } else if let notice {
                    Text(notice)
                        .font(.footnote)
                        .foregroundStyle(.orange)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("pad.notice")
                }

                HStack(spacing: 28) {
                    Button {
                        flow.cancelAppDictation()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.title3.weight(.bold))
                            .frame(width: 52, height: 52)
                            .background(Circle().fill(Color(uiColor: .tertiarySystemFill)))
                    }
                    .buttonStyle(.plain)
                    .opacity(running ? 1 : 0)
                    .disabled(!running)
                    .accessibilityLabel("Cancel dictation")
                    .accessibilityIdentifier("pad.cancel")

                    MicButton(isRecording: running, action: toggle)
                        .disabled(!running && blocked)
                        .accessibilityIdentifier("pad.mic")

                    Text(flow.settings.language.shortTitle)
                        .font(.footnote.weight(.semibold))
                        .frame(width: 52, height: 52)
                        .background(Circle().fill(Color(uiColor: .tertiarySystemFill)))
                        .onTapGesture {
                            guard !running else { return }
                            flow.updateSettings { $0.language = $0.language.toggled }
                        }
                        .accessibilityAddTraits(.isButton)
                        .accessibilityLabel("Language: \(flow.settings.language.title)")
                        .accessibilityIdentifier("pad.language")
                }
                .padding(.bottom, 8)
            }
            .padding(16)
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("Dictate")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        UIPasteboard.general.string = text
                        notice = "Copied."
                    } label: {
                        Image(systemName: "doc.on.doc")
                    }
                    .disabled(text.isEmpty)
                    .accessibilityLabel("Copy")

                    ShareLink(item: text)
                        .disabled(text.isEmpty)

                    Button(role: .destructive) {
                        text = ""
                        notice = nil
                    } label: {
                        Image(systemName: "trash")
                    }
                    .disabled(text.isEmpty || running)
                    .accessibilityLabel("Clear")
                }

                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { editing = false }
                }
            }
        }
        .onChange(of: flow.state.dictation) { _, progress in
            follow(progress)
        }
    }

    /// The keyboard is dictating (one dictation at a time).
    private var blocked: Bool { flow.state.phase == .listening || flow.state.phase == .transcribing || flow.appDictation != nil }

    private var progress: DictationProgress? {
        guard let progress = flow.state.dictation, progress.requestID == flow.appDictation?.requestID else { return nil }
        return progress
    }

    private func toggle() {
        if running {
            flow.stopAppDictation()
            return
        }

        editing = false
        notice = nil
        pending = ""
        let live = DictationText.liveTyping(
            textBefore: text, field: FieldInfo(password: false, search: false, multiLine: true), settings: flow.settings)
        typing = live
        running = true
        Task {
            let result = await flow.dictateInApp(source: HistoryStore.sourcePad, autoStop: false)
            switch result.outcome {
            case .text:
                text += live.finish(result.phrases)
            case .cancelled:
                if !live.typed.isEmpty, text.hasSuffix(live.typed) {
                    text.removeLast(live.typed.count)
                }
            case .empty:
                notice = "Didn't hear anything."
            case .failed, .noSession:
                notice = result.error ?? "Dictation failed."
            }

            typing = nil
            pending = ""
            running = false
        }
    }

    private func follow(_ progress: DictationProgress?) {
        guard running, let typing, let progress, flow.appDictation?.source == HistoryStore.sourcePad,
              progress.requestID == flow.appDictation?.requestID
        else { return }
        let step = typing.update(progress.phrases, progress.partial)
        if !step.type.isEmpty {
            text += step.type
        }

        pending = step.pending
    }
}
