import OmnigentAppUI
import OmnigentPlatform
import OmnigentUIComponents
import UIKit

/// Installs phone supervision before launch finishes, so a notification action or a background
/// refresh that launches the app reaches it.
@main
final class PhoneAppDelegate: UIResponder, UIApplicationDelegate {
  /// The app's supervision coordinator, shared by every scene.
  static let supervision = PhoneSupervision()

  static let theme = ThemePreferences()

  func application(
    _ application: UIApplication,
    // swiftlint:disable:next discouraged_optional_collection
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
  ) -> Bool {
    Self.supervision.lastServerURL = {
      IOSWorkspace.isDemoLaunch
        ? nil : UserDefaults.standard.string(forKey: IOSWorkspace.lastServerKey)
    }
    NotificationCenter.default.addObserver(
      self, selector: #selector(restoreWindow(_:)), name: UIScene.willConnectNotification,
      object: nil)
    Self.supervision.install()
    #if DEBUG
      FrameMonitor.startIfRequested()
      PerfDriver.startIfRequested()
    #endif
    return true
  }

  // Restored sessions can reuse an obsolete delegate and skip configurationForConnecting.
  @objc private func restoreWindow(_ notification: Notification) {
    guard let scene = notification.object as? UIWindowScene,
      scene.session.role == .windowApplication, !(scene.delegate is PhoneSceneDelegate),
      scene.windows.isEmpty
    else { return }
    let delegate = PhoneSceneDelegate()
    scene.delegate = delegate
    delegate.attach(to: scene)
  }

  func application(
    _ application: UIApplication,
    configurationForConnecting session: UISceneSession,
    options: UIScene.ConnectionOptions
  ) -> UISceneConfiguration {
    let configuration = UISceneConfiguration(name: "Workspace", sessionRole: session.role)
    configuration.delegateClass = PhoneSceneDelegate.self
    return configuration
  }
}
