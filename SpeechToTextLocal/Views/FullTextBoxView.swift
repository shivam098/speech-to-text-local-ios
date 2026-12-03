#if DEBUG
import DictationKit
import SwiftUI
import UIKit

/// DEBUG only, for the end-to-end tests (the launch argument `-E2EFullTextBox YES`): a text box already at its length
/// limit, as many apps' are, which refuses anything typed into it. It holds "Keep " and the newest dictation in History,
/// so it already ends with the words the keyboard's History would type.
struct FullTextBoxView: View {
    static var isRequested: Bool { UserDefaults.standard.bool(forKey: "E2EFullTextBox") }

    private let text = "Keep " + (HistoryStore.shared.load().first?.text ?? "Word.")

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("A full text box").font(.headline)
            FullTextBox(text: text)
                .frame(height: 44)
            Spacer()
        }
        .padding()
    }
}

private struct FullTextBox: UIViewRepresentable {
    let text: String

    func makeUIView(context: Context) -> UITextField {
        let field = EndOfTextField()
        field.text = text
        field.borderStyle = .roundedRect
        field.accessibilityIdentifier = "e2e.fullTextBox"
        field.delegate = context.coordinator
        return field
    }

    func updateUIView(_ field: UITextField, context: Context) {}

    func makeCoordinator() -> Limit {
        Limit(count: text.count)
    }

    // History can be wider than the field; the test tap must still land after the repeated words.
    private final class EndOfTextField: UITextField {
        override func closestPosition(to point: CGPoint) -> UITextPosition? { endOfDocument }
    }

    final class Limit: NSObject, UITextFieldDelegate {
        let count: Int

        init(count: Int) {
            self.count = count
        }

        func textField(
            _ field: UITextField, shouldChangeCharactersIn range: NSRange, replacementString string: String
        ) -> Bool {
            let current = field.text ?? ""
            guard let range = Range(range, in: current) else { return false }
            return current.replacingCharacters(in: range, with: string).count <= count
        }
    }
}
#endif
