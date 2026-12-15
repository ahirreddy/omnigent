import OmnigentTerminalUI

#if os(macOS)
  import AppKit
  private typealias GalleryView = NSView
#else
  import UIKit
  private typealias GalleryView = UIView
#endif

/// Launch arguments:
/// - `-page <echo|harnessTUI|recordedTUI|states|list|settings>` opens that gallery page.
/// - `-type <text>` types `text` and Return into the echo shell once it is attached, through the
///   same encoder a keyboard uses, to show input round-tripping.
/// - `-attach <ws-url>` attaches to a live terminal instead (a local Omnigent server), for
///   example `ws://127.0.0.1:6798/v1/sessions/<id>/resources/terminals/<tid>/attach`.
struct GalleryArguments {
  var page: TerminalGalleryView.Page = .echo
  var typed: String?
  var attachURL: URL?

  init(_ arguments: [String]) {
    var iterator = arguments.dropFirst().makeIterator()
    while let argument = iterator.next() {
      switch argument {
      case "-page":
        page = iterator.next().flatMap(TerminalGalleryView.Page.init(rawValue:)) ?? .echo
      case "-type": typed = iterator.next()
      case "-attach": attachURL = iterator.next().flatMap(URL.init(string:))
      default: continue
      }
    }
  }
}

/// One gallery or live terminal per window. Input stops as soon as the window closes.
private final class GalleryContent: GalleryView {
  private var input: Task<Void, any Error>?

  override init(frame: CGRect) {
    super.init(frame: frame)
    let arguments = GalleryArguments(ProcessInfo.processInfo.arguments)
    let content = makeContent(arguments)
    content.translatesAutoresizingMaskIntoConstraints = false
    addSubview(content)
    #if os(macOS)
      let bottom = bottomAnchor
    #else
      let bottom = keyboardLayoutGuide.topAnchor
    #endif
    NSLayoutConstraint.activate([
      content.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor),
      content.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor),
      content.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor),
      content.bottomAnchor.constraint(equalTo: bottom),
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  deinit { input?.cancel() }

  private func makeContent(_ arguments: GalleryArguments) -> GalleryView {
    let connection: any TerminalConnection
    if let url = arguments.attachURL {
      connection = LiveAttachConnection(url: url)
    } else if arguments.typed != nil {
      connection = EchoTerminalConnection()
    } else {
      return TerminalGalleryView(initialPage: arguments.page)
    }
    do {
      let surface = try TerminalSurfaceController(connection: connection)
      input = Task {
        let live = arguments.attachURL != nil
        try await Task.sleep(for: live ? .seconds(1) : .milliseconds(800))
        surface.focus()
        guard let typed = arguments.typed else { return }
        if live { try await Task.sleep(for: .seconds(1)) }
        surface.type(typed)
        surface.press(.enter)
        if !live {
          try await Task.sleep(for: .milliseconds(300))
          surface.type("colors")
          surface.press(.enter)
        }
      }
      return SessionTerminalView(controller: surface)
    } catch {
      #if os(macOS)
        let label = NSTextField(wrappingLabelWithString: error.description)
        label.alignment = .center
      #else
        let label = UILabel()
        label.numberOfLines = 0
        label.text = error.description
        label.textAlignment = .center
      #endif
      return label
    }
  }
}

#if os(macOS)
  @main
  final class TerminalGalleryApp: NSObject, NSApplicationDelegate {
    static func main() {
      let application = NSApplication.shared
      let delegate = TerminalGalleryApp()
      application.delegate = delegate
      application.setActivationPolicy(.regular)
      withExtendedLifetime(delegate) { application.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
      let main = NSMenu()
      let app = NSMenu(title: "Terminal Gallery")
      app.addItem(
        withTitle: "Quit Terminal Gallery", action: #selector(NSApplication.terminate(_:)),
        keyEquivalent: "q")
      let file = NSMenu(title: "File")
      file.addItem(withTitle: "New Window", action: #selector(openWindow), keyEquivalent: "n")
        .target = self
      file.addItem(
        withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
      let edit = NSMenu(title: "Edit")
      edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
      edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
      edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
      edit.addItem(
        withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
      let windows = NSMenu(title: "Window")
      for menu in [app, file, edit, windows] {
        main.addItem(withTitle: menu.title, action: nil, keyEquivalent: "").submenu = menu
      }
      NSApp.mainMenu = main
      NSApp.windowsMenu = windows
      openWindow()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool)
      -> Bool
    {
      if !flag { openWindow() }
      return true
    }

    @objc private func openWindow() {
      let frame = CGRect(x: 0, y: 0, width: 1000, height: 700)
      let window = NSWindow(
        contentRect: frame, styleMask: [.titled, .closable, .miniaturizable, .resizable],
        backing: .buffered, defer: false)
      window.title = "Terminal Gallery"
      window.contentMinSize = CGSize(width: 900, height: 600)
      window.contentView = GalleryContent(frame: frame)
      window.center()
      window.makeKeyAndOrderFront(nil)
    }
  }
#else
  @main
  final class TerminalGalleryApp: NSObject, UIApplicationDelegate {
    func application(
      _ application: UIApplication,
      configurationForConnecting session: UISceneSession,
      options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
      let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
      configuration.delegateClass = GalleryScene.self
      return configuration
    }
  }

  private final class GalleryScene: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(
      _ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions
    ) {
      guard let scene = scene as? UIWindowScene else { return }
      let window = UIWindow(windowScene: scene)
      let controller = UIViewController()
      controller.view = GalleryContent(frame: window.bounds)
      controller.view.backgroundColor = .systemBackground
      window.rootViewController = controller
      self.window = window
      window.makeKeyAndVisible()
    }
  }
#endif
