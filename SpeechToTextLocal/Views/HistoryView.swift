import DictationKit
import SwiftUI
import UIKit

/// Every dictation kept on this device for 30 days (when "Keep history" is on): search, copy, share, use again.
/// The keyboard's clock key types any of them again where the cursor is.
struct HistoryView: View {
    @EnvironmentObject private var flow: FlowController
    @State private var query = ""
    @State private var items: [HistoryItem] = []
    @State private var copiedID: String?
    @State private var confirmClear = false
    @EnvironmentObject private var pad: DictationPadDocument

    var body: some View {
        NavigationStack {
            List {
                if !flow.settings.keepHistory {
                    Section {
                        Label("History is off. Turn on Keep history in Settings to keep your dictations here.", systemImage: "clock.badge.xmark")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }

                ForEach(items) { item in
                    row(item)
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                flow.deleteHistory(item)
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                        .swipeActions(edge: .leading) {
                            Button {
                                copy(item)
                            } label: {
                                Label("Copy", systemImage: "doc.on.doc")
                            }
                            .tint(.accentColor)
                        }
                        .contextMenu {
                            Button {
                                copy(item)
                            } label: {
                                Label("Copy", systemImage: "doc.on.doc")
                            }

                            Button {
                                pad.text += (pad.text.isEmpty || pad.text.hasSuffix("\n") ? "" : "\n") + item.text
                            } label: {
                                Label("Add to the dictation pad", systemImage: "square.and.pencil")
                            }

                            ShareLink(item: item.text)
                            Button(role: .destructive) {
                                flow.deleteHistory(item)
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                }

                if items.isEmpty && flow.settings.keepHistory {
                    Text(query.isEmpty ? "Your dictations will be listed here." : "No dictation matches.")
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("history.empty")
                }

                if !items.isEmpty {
                    Section {
                        EmptyView()
                    } footer: {
                        Text("Kept on this device for 30 days. To type one again in another app, tap the clock key on the Speech To Text Local keyboard.")
                    }
                }
            }
            .searchable(text: $query)
            .navigationTitle("History")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Clear", role: .destructive) { confirmClear = true }
                        .disabled(items.isEmpty)
                }
            }
            .confirmationDialog("Delete all History?", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("Delete all", role: .destructive) { flow.clearHistory() }
            }
            .onAppear(perform: reload)
            .onChange(of: query) { _, _ in reload() }
            .onChange(of: flow.historyRevision) { _, _ in reload() }
            .refreshable { reload() }
        }
    }

    private func reload() {
        items = query.isEmpty ? flow.history.load() : flow.history.search(query)
    }

    private func copy(_ item: HistoryItem) {
        UIPasteboard.general.string = item.text
        copiedID = item.id
    }

    private func row(_ item: HistoryItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(item.text)
                .font(.body)
                .lineLimit(6)
                .textSelection(.enabled)
            HStack(spacing: 6) {
                Text(item.date, format: .relative(presentation: .named))
                Text("·")
                Text(item.source)
                Spacer()
                if copiedID == item.id {
                    Label("Copied", systemImage: "checkmark")
                        .foregroundStyle(.green)
                } else {
                    Button {
                        copy(item)
                    } label: {
                        Image(systemName: "doc.on.doc")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Copy")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
        .accessibilityIdentifier("history.item")
    }
}
