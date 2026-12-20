import OmnigentAppUI
import UIKit

/// Each iPad window has independent navigation, keyboard commands and server routing.
final class PhoneSceneDelegate: UIResponder, UIWindowSceneDelegate {
  var window: UIWindow?
  private var root: IOSRootView? { window?.rootViewController as? IOSRootView }

  func scene(
    _ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions
  ) {
    guard let scene = scene as? UIWindowScene else { return }
    attach(to: scene, options: options)
  }

  func attach(to scene: UIWindowScene, options: UIScene.ConnectionOptions? = nil) {
    guard window == nil else { return }
    let request =
      options?.userActivities.compactMap(PhoneWindowRequest.init(activity:)).first
      ?? scene.session.stateRestorationActivity.flatMap(PhoneWindowRequest.init(activity:))
    let controller = IOSRootView(request: request)
    let window = UIWindow(windowScene: scene)
    window.rootViewController = controller
    self.window = window
    window.makeKeyAndVisible()
    if let url = options?.urlContexts.first?.url
      ?? options?.userActivities.compactMap(\.webpageURL).first
    {
      controller.receive(url)
    } else if request == nil, let launch = IOSWorkspace.launchLink {
      controller.receive(launch)
    }
  }

  func scene(_ scene: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) {
    for context in contexts { root?.receive(context.url) }
  }

  func scene(_ scene: UIScene, continue userActivity: NSUserActivity) {
    if let url = userActivity.webpageURL { root?.receive(url) }
  }

  func stateRestorationActivity(for scene: UIScene) -> NSUserActivity? {
    root?.restorationActivity
  }

  func sceneWillEnterForeground(_ scene: UIScene) { root?.transition(to: .inactive) }
  func sceneDidBecomeActive(_ scene: UIScene) { root?.transition(to: .active) }
  func sceneWillResignActive(_ scene: UIScene) { root?.transition(to: .inactive) }
  func sceneDidEnterBackground(_ scene: UIScene) { root?.transition(to: .background) }

  func sceneDidDisconnect(_ scene: UIScene) {
    root?.disconnect()
    window = nil
  }
}
