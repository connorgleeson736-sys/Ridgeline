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
        NSLog("Razorback: window shown")
        return true
    }
}
