import DictationKit
import SwiftUI

/// "Dictate to clipboard" (the shortcut, or speechtotextlocal://dictate/clipboard): listens until you pause, then
/// copies the text, ready to paste anywhere.
struct ClipboardDictationView: View {
    @EnvironmentObject private var flow: FlowController
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                Spacer()
                if listening {
                    listeningView
                } else if let result = flow.clipboardResult {
                    resultView(result)
                } else {
                    ProgressView("Starting…")
                }

                Spacer()
            }
            .padding(24)
            .navigationTitle("Dictate to clipboard")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(listening ? "Cancel" : "Close") {
                        if listening {
                            flow.cancelAppDictation()
                        }

                        flow.pendingRoute = nil
                    }
                    .accessibilityIdentifier("clipboard.close")
                }
            }
        }
        .presentationDetents([.medium])
    }

    private var listening: Bool { flow.appDictation?.source == HistoryStore.sourceClipboard }

    private var progress: DictationProgress? {
        guard let progress = flow.state.dictation, progress.requestID == flow.appDictation?.requestID else { return nil }
        return progress
    }

    private var listeningView: some View {
        VStack(spacing: 16) {
            LevelMeter(level: progress?.level ?? 0, color: .red)
            if let progress {
                ElapsedLabel(since: progress.startedAt)
                    .foregroundStyle(.secondary)
            }

            Text(progress.map(LiveTextPreview.text).flatMap { $0.isEmpty ? nil : $0 } ?? "Listening… Stop talking and it's copied.")
                .font(.title3)
                .multilineTextAlignment(.center)
                .accessibilityIdentifier("clipboard.preview")
            Button {
                flow.stopAppDictation()
            } label: {
                Label("Copy now", systemImage: "doc.on.clipboard")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .accessibilityIdentifier("clipboard.stop")
        }
    }

    @ViewBuilder private func resultView(_ result: DictationResult) -> some View {
        VStack(spacing: 16) {
            switch result.outcome {
            case .text:
                Label("Copied to the clipboard", systemImage: "checkmark.circle.fill")
                    .font(.headline)
                    .foregroundStyle(.green)
                Text(result.text)
                    .font(.body)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
                    .textSelection(.enabled)
                    .accessibilityIdentifier("clipboard.text")
            case .empty:
                Label("Didn't hear anything", systemImage: "waveform.slash")
                    .font(.headline)
            case .cancelled:
                Label("Cancelled", systemImage: "xmark.circle")
                    .font(.headline)
            case .failed, .noSession:
                Label(result.error ?? "Dictation failed.", systemImage: "exclamationmark.triangle")
                    .font(.headline)
                    .foregroundStyle(.orange)
            }

            HStack {
                Button("Dictate again") {
                    Task { await flow.dictateToClipboard() }
                }
                .buttonStyle(.bordered)
                Button("Done") {
                    flow.pendingRoute = nil
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("clipboard.done")
            }
        }
    }
}
