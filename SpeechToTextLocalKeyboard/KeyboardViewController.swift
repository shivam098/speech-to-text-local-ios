import DictationKit
import SwiftUI
import UIKit

/// The keyboard: a view controller around the SwiftUI keyboard. Text goes in through `textDocumentProxy`.
final class KeyboardViewController: UIInputViewController, KeyboardHost {
    private let model = KeyboardModel.shared
    private var hosting: UIHostingController<KeyboardView>?

    override func viewDidLoad() {
        super.viewDidLoad()
        let hosting = UIHostingController(rootView: KeyboardView(model: model))
        hosting.view.backgroundColor = .clear
        hosting.view.translatesAutoresizingMaskIntoConstraints = false
        addChild(hosting)
        view.addSubview(hosting.view)
        NSLayoutConstraint.activate([
            hosting.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            hosting.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            hosting.view.topAnchor.constraint(equalTo: view.topAnchor),
            hosting.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        hosting.didMove(toParent: self)
        self.hosting = hosting
        let height = view.heightAnchor.constraint(equalToConstant: 262)
        height.priority = UILayoutPriority(999)
        height.isActive = true
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        model.attach(self)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        model.detach(self)
    }

    override func textDidChange(_ textInput: UITextInput?) {
        super.textDidChange(textInput)
        model.textChanged(self)
    }

    override func selectionDidChange(_ textInput: UITextInput?) {
        super.selectionDidChange(textInput)
        model.textChanged(self)
    }

    /// The text box this keyboard types into: a dictation's text is typed only into the box it was started in.
    var hostID: String? {
        // UIKit briefly returns nil while switching fields, despite the nonnull SDK annotation. Read the public
        // Objective-C getter without forcing that nil through Swift's nonoptional UUID bridge.
        let value = textDocumentProxy.perform(#selector(getter: UITextDocumentProxy.documentIdentifier))
        return (value?.takeUnretainedValue() as? NSUUID)?.uuidString
    }

    /// Opens the app (to start a flow session). Keyboards may not call `UIApplication.open` directly; the application
    /// object is found up the responder chain and asked by selector, as other voice keyboards do.
    @discardableResult
    func openApp(_ url: URL) -> Bool {
        let selector = NSSelectorFromString("openURL:options:completionHandler:")
        var responder: UIResponder? = self
        while let current = responder {
            if current is UIApplication, current.responds(to: selector) {
                typealias Open = @convention(c) (AnyObject, Selector, NSURL, NSDictionary, AnyObject?) -> Void
                let open = unsafeBitCast(current.method(for: selector), to: Open.self)
                open(current, selector, url as NSURL, NSDictionary(), nil)
                return true
            }

            responder = current.next
        }

        return false
    }
}
