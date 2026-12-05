import SwiftUI
import UIKit

/// The speech engines' versions and the licence notices of the engines and models built into the app.
struct AcknowledgementsView: View {
    @EnvironmentObject private var flow: FlowController

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("These engines and models turn speech into text on this iPhone. Their credits and license terms are below.")
                .font(.footnote)
                .foregroundStyle(.secondary)

            ForEach(flow.engine.versions.sorted { $0.key < $1.key }, id: \.key) { name, version in
                LabeledContent(name, value: version)
                    .font(.footnote)
            }

            NoticeText(text: flow.engine.notices.isEmpty ? "No notices." : flow.engine.notices)
                .accessibilityIdentifier("acknowledgements.text")
        }
        .padding(.horizontal)
        .padding(.top, 8)
        .navigationTitle("Acknowledgements")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// The notices are a few hundred kilobytes: a text view lays out only what's on screen, which SwiftUI's `Text`
/// doesn't.
private struct NoticeText: UIViewRepresentable {
    let text: String

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.font = UIFontMetrics(forTextStyle: .footnote).scaledFont(for: .monospacedSystemFont(ofSize: 11, weight: .regular))
        view.adjustsFontForContentSizeCategory = true
        view.textColor = .label
        view.backgroundColor = .clear
        view.textContainerInset = .zero
        view.text = text
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        if view.text != text {
            view.text = text
        }
    }
}
