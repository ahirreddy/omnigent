#if os(iOS)
  import OmnigentPlatform
  import OmnigentUIComponents
  import UIKit

  final class PlaygroundAppDelegate: UIResponder, UIApplicationDelegate {
    func application(
      _ application: UIApplication, configurationForConnecting session: UISceneSession,
      options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
      let configuration = UISceneConfiguration(name: "Playground", sessionRole: session.role)
      configuration.delegateClass = PlaygroundScene.self
      return configuration
    }
  }

  final class PlaygroundScene: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(
      _ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions
    ) {
      guard let scene = scene as? UIWindowScene else { return }
      let launch = OmnigentPlaygroundApp.gallery
      if launch.exports {
        Task { await GalleryExportRunner.run(launch) }
        return
      }
      let window = UIWindow(windowScene: scene)
      window.rootViewController = PlaygroundController()
      self.window = window
      window.makeKeyAndVisible()
    }
  }

  private final class PlaygroundController: OmnigentCommandController {
    private let model = OmnigentPlaygroundApp.initialModel()
    private var workspace: NativeViewContext?
    private lazy var menu = PlaygroundMenu(model: model) { [weak self] in self?.openGallery() }

    override func loadView() {
      let launch = OmnigentPlaygroundApp.gallery
      let root = PlaygroundSurface(model: model, gallery: launch.showsGallery ? launch : nil)
      root.commands = { [weak self] in self?.workspace = $0 }
      commandContext = { [weak self] in self?.workspace }
      view = root
      root.refresh()
    }

    override func buildMenu(with builder: any UIMenuBuilder) {
      super.buildMenu(with: builder)
      guard builder.system === UIMenuSystem.main else { return }
      builder.insertSibling(menu.menu, afterMenu: .view)
    }

    override var keyCommands: [UIKeyCommand] {
      let shortcuts = menu.scenarioKeys.map {
        UIKeyCommand(input: $0, modifierFlags: .command, action: #selector(scenario(_:)))
      }
      return super.keyCommands + shortcuts + [
        UIKeyCommand(input: "g", modifierFlags: [.command, .shift], action: #selector(openGallery))
      ]
    }

    @objc private func scenario(_ sender: UIKeyCommand) {
      guard let input = sender.input else { return }
      menu.select(key: input)
      UIMenuSystem.main.setNeedsRebuild()
    }

    @objc private func openGallery() {
      NativeViewContext(view: view).presentSheet("Gallery", fullScreen: true) { context in
        GalleryCatalogView().makeView(in: context)
      }
    }
  }
#endif
