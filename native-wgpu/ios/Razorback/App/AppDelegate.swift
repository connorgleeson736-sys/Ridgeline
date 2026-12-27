import UIKit

/// The app: one window showing the map (MainActivity on Android).
@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    var window: UIWindow?
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        NSLog("Razorback: launching")
        DownloadKeeper.register()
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
        // The recording's card on the Lock Screen.
        if #available(iOS 16.2, *) { LiveCard.shared.begin() }
        NSLog("Razorback: window shown")
        return true
    }
    /// The Lock Screen card's links (open, pause, resume).
    func application(_ app: UIApplication, open url: URL, options: [UIApplication.OpenURLOptionsKey: Any] = [:]) -> Bool {
        if #available(iOS 16.2, *) { return LiveCard.opened(url) }
        return false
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
