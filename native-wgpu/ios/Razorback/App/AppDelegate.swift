import UIKit

/// The app: one window showing the map (MainActivity on Android).
@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    var window: UIWindow?
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        NSLog("Razorback: launching")
        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = MapViewController()
        Theme.apply(window)
        window.makeKeyAndVisible()
        self.window = window
        // A tap outside the text being typed closes the keyboard, on every page and popup
        // (Android's back key; a rename could otherwise only end with its return key).
        let tap = UITapGestureRecognizer(target: keyboardCloser, action: #selector(KeyboardCloser.tapped(_:)))
        tap.cancelsTouchesInView = false; tap.delegate = keyboardCloser
        window.addGestureRecognizer(tap)
        NSLog("Razorback: window shown")
        return true
    }
}

/// Closes the keyboard on a tap away from the field being typed in.
private let keyboardCloser = KeyboardCloser()
final class KeyboardCloser: NSObject, UIGestureRecognizerDelegate {
    /// The keyboard is on screen (its own notifications: no search of the views per touch).
    private var shown = false
    override init() {
        super.init()
        let centre = NotificationCenter.default
        centre.addObserver(forName: UIResponder.keyboardWillShowNotification, object: nil, queue: .main) { [weak self] _ in self?.shown = true }
        centre.addObserver(forName: UIResponder.keyboardWillHideNotification, object: nil, queue: .main) { [weak self] _ in self?.shown = false }
        // Every box the keyboard opens for gets a bar above it with a keyboard-down button.
        for name in [UITextField.textDidBeginEditingNotification, UITextView.textDidBeginEditingNotification] {
            centre.addObserver(forName: name, object: nil, queue: .main) { note in
                guard let input = note.object as? UIResponder & UITextInputTraits else { return }
                if let f = input as? UITextField, f.inputAccessoryView == nil { f.inputAccessoryView = KeyboardBar(); f.reloadInputViews() }
                else if let t = input as? UITextView, t.isEditable, t.inputAccessoryView == nil { t.inputAccessoryView = KeyboardBar(); t.reloadInputViews() }
            }
        }
    }
    @objc func tapped(_ g: UITapGestureRecognizer) { g.view?.endEditing(true) }
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard shown else { return false }
        // Not on a text field or text view (moving the cursor, its clear button).
        var v = touch.view
        while let view = v { if view is UITextField || view is UITextView { return false }; v = view.superview }
        return true
    }
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}

/// The bar above the keyboard: a keyboard-down button at its right end that closes it.
final class KeyboardBar: UIInputView {
    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 320, height: 40), inputViewStyle: .keyboard)
        allowsSelfSizing = true
        let b = UIButton(type: .system)
        b.setImage(UIImage(systemName: "keyboard.chevron.compact.down", withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .regular)), for: .normal)
        b.tintColor = .label; b.accessibilityLabel = "Hide keyboard"
        b.addAction(UIAction { [weak self] _ in self?.window?.endEditing(true) }, for: .touchUpInside)
        b.translatesAutoresizingMaskIntoConstraints = false
        addSubview(b)
        NSLayoutConstraint.activate([
            b.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -8),
            b.centerYAnchor.constraint(equalTo: centerYAnchor),
            b.widthAnchor.constraint(equalToConstant: 48), b.heightAnchor.constraint(equalToConstant: 40),
            heightAnchor.constraint(equalToConstant: 40),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }
}
