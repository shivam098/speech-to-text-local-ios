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
        // Outside the state-dependent SwiftUI content: reachable even during recording, finishing or History.
        let globe = InputModeButton(type: .system)
        globe.inputController = self
        globe.setImage(UIImage(systemName: "globe"), for: .normal)
        globe.tintColor = .label
        globe.backgroundColor = .tertiarySystemFill
        globe.layer.cornerRadius = 6
        globe.accessibilityLabel = "Next keyboard"
        globe.accessibilityIdentifier = "kb.globe"
        globe.addTarget(self, action: #selector(handleInputModeList(from:with:)), for: .allTouchEvents)
        globe.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(globe)
        NSLayoutConstraint.activate([
            globe.leadingAnchor.constraint(equalTo: hosting.view.leadingAnchor, constant: 6),
            globe.bottomAnchor.constraint(equalTo: hosting.view.bottomAnchor, constant: -4),
            globe.widthAnchor.constraint(equalToConstant: 44),
            globe.heightAnchor.constraint(equalToConstant: 42),
        ])
        let height = view.heightAnchor.constraint(equalToConstant: 262)
        height.priority = UILayoutPriority(999)
        height.isActive = true
    }

    /// Nothing of the text box is read before the keyboard is on screen: on iOS 27.2.1, reading `returnKeyType` from
    /// `viewWillAppear` raised inside UIKit (`-[_UITextDocumentInterface _controllerState]`: unrecognized selector) and
    /// crashed the keyboard. `viewDidAppear` and `textDidChange(_:)` read it.
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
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
        // Objective-C getter without forcing that nil through Swift's nonoptional UUID bridge, and only if the proxy
        // answers it (`perform` raises for a selector it doesn't).
        let getter = #selector(getter: UITextDocumentProxy.documentIdentifier)
        guard textDocumentProxy.responds(to: getter) else { return nil }
        let value = textDocumentProxy.perform(getter)
        return (value?.takeUnretainedValue() as? NSUUID)?.uuidString
    }

    /// Opens the app (only after the user tapped the mic with no session on), the way voice keyboards do: through the
    /// `UIApplication` in this extension's responder chain, with `open(_:options:completionHandler:)` (the old
    /// `openURL:` does nothing since iOS 18). That method is unavailable to extension code at compile time, so it's
    /// called through the Objective-C runtime. Without that object, `NSExtensionContext.open` is tried.
    func openContainingApp(_ url: URL, completion: @escaping @MainActor (Bool) -> Void) {
        let selector = NSSelectorFromString("openURL:options:completionHandler:")
        var responder: UIResponder? = self
        while let current = responder {
            if current is UIApplication, current.responds(to: selector) {
                typealias Open = @convention(c) (
                    AnyObject, Selector, NSURL, NSDictionary, (@convention(block) (Bool) -> Void)?
                ) -> Void
                let open = unsafeBitCast(current.method(for: selector), to: Open.self)
                open(current, selector, url as NSURL, NSDictionary(), { opened in
                    DispatchQueue.main.async { completion(opened) }
                })
                return
            }

            responder = current.next
        }

        guard let context = extensionContext else {
            completion(false)
            return
        }

        context.open(url) { opened in
            DispatchQueue.main.async { completion(opened) }
        }
    }
}

private final class InputModeButton: UIButton {
    weak var inputController: UIInputViewController?

    override func accessibilityActivate() -> Bool {
        guard let inputController else { return false }
        inputController.advanceToNextInputMode()
        return true
    }
}
