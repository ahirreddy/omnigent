public import AppKit
public import OmnigentPlatform

/// Window sizes, matching the Electron shell.
public enum ServerWindowMetrics {
  /// Size of a first window with no saved frame.
  public static let defaultSize = CGSize(width: 1280, height: 860)
  /// Smallest size at which the connect screen and the three-column layout still fit.
  public static let minimumSize = CGSize(width: 720, height: 600)
  /// The `NSWindow` frame autosave name for server windows.
  public static let frameAutosaveName = "OmnigentServerWindow"
}

/// Shared construction for a restored workspace and a new workspace.
public enum ServerWindowScene {
  /// Creates a native workspace window. Its controller supplies the restoration class and content.
  public static func makeWindow(_ id: ServerWindowID, title: String = "Omnigent") -> NSWindow {
    let window = NSWindow(
      contentRect: NSRect(origin: .zero, size: ServerWindowMetrics.defaultSize),
      styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
      backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    window.title = title
    window.toolbarStyle = .unified
    window.contentMinSize = ServerWindowMetrics.minimumSize
    window.identifier = NSUserInterfaceItemIdentifier(id.instance.uuidString)
    return window
  }
}

/// Owns route delivery and reports the viewed session and badge without redrawing the workspace.
public final class ServerWindowContent: NativeLayoutView {
  private let desktop: DesktopController
  private let owner: ServerWindowOwner
  private let registration = UUID()
  private let observation = NativeObservation()
  private var mounted: UUID?
  private var id: NativeValue<ServerWindowID>
  private var status: @MainActor () -> ServerWindowStatus
  private var onRoute: @MainActor (DeepLinkRoute) -> Void

  /// Wraps a window’s content. Supply a status reader so only the fields it uses are observed.
  public init(
    id: NativeValue<ServerWindowID>, desktop: DesktopController, owner: ServerWindowOwner = .scene,
    status: @escaping @MainActor () -> ServerWindowStatus,
    onRoute: @escaping @MainActor (DeepLinkRoute) -> Void
  ) {
    self.id = id
    self.desktop = desktop
    self.owner = owner
    self.status = status
    self.onRoute = onRoute
    super.init(frame: .zero)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  /// The menu bar resolves this on demand for the active window.
  public var focusedServerWindow: FocusedServerWindow {
    FocusedServerWindow(id: id.value, actions: status().actions)
  }

  /// Updates a pane’s callbacks while preserving its views and its route registration.
  public func update(
    id: NativeValue<ServerWindowID>, status: @escaping @MainActor () -> ServerWindowStatus,
    onRoute: @escaping @MainActor (DeepLinkRoute) -> Void
  ) {
    self.id = id
    self.status = status
    self.onRoute = onRoute
    if mounted != nil { observe() }
  }

  public override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    detach()
    guard let window = unsafe self.window else { return }
    NotificationCenter.default.addObserver(
      self, selector: #selector(detach), name: NSWindow.willCloseNotification, object: window)
    observe()
  }

  @objc private func detach() {
    NotificationCenter.default.removeObserver(
      self, name: NSWindow.willCloseNotification, object: nil)
    observation.cancel()
    if let mounted { desktop.registry.suspendContent(registration, for: mounted) }
    mounted = nil
  }

  private struct Report: Equatable {
    let id: ServerWindowID
    let isReady: Bool
    let viewedSessionID: String?
    let unreadCount: Int
  }

  private func observe() {
    observation.bind { [weak self] () -> Report? in
      guard let self else { return nil }
      let shown = status()
      return Report(
        id: id.value, isReady: shown.isReady, viewedSessionID: shown.viewedSessionID,
        unreadCount: shown.unreadCount)
    } update: { [weak self] shown in
      guard let self, let shown, let window = unsafe self.window else { return }
      let current = shown.id
      let registry = desktop.registry
      if mounted != current.instance {
        if let mounted { registry.suspendContent(registration, for: mounted) }
        mounted = current.instance
        if owner == .scene { registry.attach(window, to: current) }
        registry.registerContent(registration, for: current.instance) { [weak self] route in
          self?.onRoute(route)
        }
      }
      registry.update(
        current, isReady: shown.isReady, viewedSessionID: shown.viewedSessionID,
        unreadCount: shown.unreadCount)
    }
  }
}
