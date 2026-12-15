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
    Self.supervision.install()
    #if DEBUG
      FrameMonitor.startIfRequested()
      PerfDriver.startIfRequested()
    #endif
    return true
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
