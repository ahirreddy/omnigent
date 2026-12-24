public import AppKit
public import Foundation
public import Observation
public import OmnigentPlatform

/// Live state of every server window: binding, readiness, viewed session and unread count.
///
/// Windows report through ServerWindowContent. The registry feeds deep-link
/// routing, notification suppression and the Dock badge.
@Observable
public final class ServerWindowRegistry {
  /// One open window.
  public struct Entry: Equatable, Sendable {
    /// The window's current value.
    public var id: ServerWindowID
    /// The bound server's origin, or `nil` on the connect screen.
    public var origin: ServerOrigin?
    /// Whether the window is connected and can navigate in place.
    public var isReady: Bool
    /// The conversation the window shows, if any.
    public var viewedSessionID: String?
    /// The server-wide unread count the window last reported.
    public var unreadCount: Int
  }

  /// Open windows in creation order.
  public private(set) var entries: [Entry] = []
  /// The instance of the key window, if it is a server window.
  public private(set) var keyWindow: UUID?
  private var pendingRoutes: [UUID: DeepLinkRoute] = [:]

  /// Called with the new Dock badge total whenever it changes.
  @ObservationIgnored public var onUnreadTotalChange: (Int) -> Void = { _ in }
  @ObservationIgnored private let reportIssue: DesktopIssueReporter
  @ObservationIgnored private var lastUnreadTotal = 0
  @ObservationIgnored private var routeHandlers: [UUID: (DeepLinkRoute) -> Void] = [:]
  @ObservationIgnored private var mountedContent: [UUID: UUID] = [:]
  /// The shared frame to restore when the first primary window attaches. Set before launch.
  @ObservationIgnored public var frameAutosaveName: String?
  @ObservationIgnored private(set) weak var frameOwner: AppKitServerWindow?
  /// Called when a new AppKit window is attached to its workspace.
  @ObservationIgnored public var windowDidAttach: (UUID) -> Void = { _ in }
  /// Runs when AppKit closes the server window, including while its content is unmounted.
  @ObservationIgnored public var windowDidClose: (UUID) -> Void = { _ in }
  @ObservationIgnored private(set) var windows: [UUID: AppKitServerWindow] = [:]
  /// The windows' Settings pages, for Omnigent > Settings and the menu bar.
  @ObservationIgnored let settingsPages = WindowSettingsPages()

  /// Creates an empty registry.
  /// - Parameter reportIssue: Receives windows bound to invalid server URLs.
  public init(reportIssue: @escaping DesktopIssueReporter = StandardErrorIssueReporter.report) {
    self.reportIssue = reportIssue
  }

  /// Adds or updates a window.
  /// - Parameters:
  ///   - id: The window's current value.
  ///   - isReady: Whether it is connected.
  ///   - viewedSessionID: The conversation it shows.
  ///   - unreadCount: Its server's unread count.
  public func update(
    _ id: ServerWindowID, isReady: Bool, viewedSessionID: String?, unreadCount: Int
  ) {
    let origin: ServerOrigin?
    do {
      origin = try id.origin
    } catch {
      origin = nil
      if let url = id.serverURL { reportIssue(.invalidServerURL(url, error)) }
    }
    let entry = Entry(
      id: id, origin: origin, isReady: isReady && origin != nil,
      viewedSessionID: viewedSessionID, unreadCount: max(0, unreadCount))
    if let index = entries.firstIndex(where: { $0.id.instance == id.instance }) {
      guard entries[index] != entry else { return }
      entries[index] = entry
    } else {
      entries.append(entry)
    }
    publishUnreadTotal()
    applyPendingRoute(for: id.instance)
  }

  /// Sets what shows a window's routes, and applies one already waiting if the window can.
  /// - Parameters:
  ///   - instance: The window's instance.
  ///   - handler: Shows a route in the window.
  public func setRouteHandler(
    for instance: UUID, _ handler: @escaping (DeepLinkRoute) -> Void
  ) {
    routeHandlers[instance] = handler
    applyPendingRoute(for: instance)
  }

  /// The registered workspace that can receive a menu command for this native window.
  /// - Parameter window: The key window at the time of the command.
  /// - Returns: Its instance when the workspace can accept the action.
  public func commandWindow(for window: NSWindow?) -> UUID? {
    guard let window, window.sheetParent == nil, window.attachedSheet == nil
    else { return nil }
    if let keyWindow, windows[keyWindow]?.window === window { return keyWindow }
    return windows.first { $0.value.window === window }?.key
  }

  /// Finds the frontmost workspace, or the last active one when none is showing.
  /// - Parameter orderedWindows: AppKit's front-to-back windows.
  /// - Returns: An attached workspace, including a minimized one.
  public func workspaceToReopen(in orderedWindows: [NSWindow]) -> NSWindow? {
    let attached = windows.values.compactMap(\.window)
    let front = orderedWindows.first { window in
      window.isVisible && !window.isMiniaturized && attached.contains { $0 === window }
    }
    let recent = settingsPages.recency.reversed().lazy.compactMap { self.windows[$0]?.window }.first
    return front ?? recent ?? attached.first
  }

  /// Registers the restored binding before the workspace content connects to its server.
  public func attach(_ window: NSWindow, to id: ServerWindowID, restoringSharedFrame: Bool = true) {
    if entry(id.instance) == nil {
      update(id, isReady: false, viewedSessionID: nil, unreadCount: 0)
    }
    attach(window, to: id.instance, restoringSharedFrame: restoringSharedFrame)
  }

  /// Associates a native primary window with its persisted workspace.
  /// - Parameters:
  ///   - window: The window hosting the workspace.
  ///   - instance: The workspace identity.
  ///   - restoringSharedFrame: Whether this window needs the shared last-window frame.
  public func attach(_ window: NSWindow, to instance: UUID, restoringSharedFrame: Bool = true) {
    guard windows[instance]?.window !== window else { return }
    if let previous = windows[instance], previous === frameOwner { previous.endFrameSaving() }
    let owner = AppKitServerWindow(window, instance: instance, registry: self)
    windows[instance] = owner
    if frameOwner == nil || frameOwner?.instance == instance {
      claimFrame(for: owner, restoring: restoringSharedFrame)
    }
    windowDidAttach(instance)
    owner.reportFocus()
  }

  func closed(_ window: AppKitServerWindow, instance: UUID) {
    guard windows[instance] === window else { return }
    windows[instance] = nil
    remove(instance)
    if frameOwner === window {
      window.endFrameSaving()
      frameOwner = nil
      if let survivor = workspaceToReopen(in: NSApp.orderedWindows),
        let next = windows.values.first(where: { $0.window === survivor })
      {
        claimFrame(for: next, restoring: false)
      }
    }
    windowDidClose(instance)
  }

  private func claimFrame(for owner: AppKitServerWindow, restoring: Bool) {
    guard let frameAutosaveName else { return }
    frameOwner = owner
    owner.beginFrameSaving(named: frameAutosaveName, restoring: restoring)
  }

  func registerContent(
    _ owner: UUID, for instance: UUID, _ handler: @escaping (DeepLinkRoute) -> Void
  ) {
    mountedContent[instance] = owner
    setRouteHandler(for: instance, handler)
  }

  func suspendContent(_ owner: UUID, for instance: UUID) {
    guard mountedContent[instance] == owner else { return }
    mountedContent[instance] = nil
    guard windows[instance]?.window != nil else {
      remove(instance)
      return
    }
    routeHandlers[instance] = nil
    guard let index = entries.firstIndex(where: { $0.id.instance == instance }) else { return }
    entries[index].isReady = false
    entries[index].viewedSessionID = nil
  }

  /// Forgets a closed window and any route waiting for it.
  /// - Parameter instance: The window's instance.
  public func remove(_ instance: UUID) {
    entries.removeAll { $0.id.instance == instance }
    pendingRoutes[instance] = nil
    routeHandlers[instance] = nil
    mountedContent[instance] = nil
    settingsPages.remove(instance)
    if keyWindow == instance { keyWindow = nil }
    publishUnreadTotal()
  }

  /// Registers a window's Settings page. Settings asked for while no window was open shows in
  /// this one at once.
  /// - Parameters:
  ///   - instance: The window's instance.
  ///   - page: The window's Settings page.
  public func setSettingsPage(for instance: UUID, _ page: WindowSettingsPage) {
    settingsPages.register(page, for: instance)
  }

  /// Records whether a window is key.
  /// - Parameters:
  ///   - instance: The window's instance.
  ///   - isKey: Whether it is now key.
  public func setKey(_ instance: UUID, isKey: Bool) {
    if isKey {
      keyWindow = instance
      settingsPages.becameKey(instance)
    } else if keyWindow == instance {
      keyWindow = nil
    }
  }

  /// The entry for an instance.
  /// - Parameter instance: The window's instance.
  /// - Returns: The entry, if the window is open.
  public func entry(_ instance: UUID) -> Entry? {
    entries.first { $0.id.instance == instance }
  }

  /// Queues a route for a window, which shows it through its route handler once it is ready.
  /// - Parameters:
  ///   - route: The destination.
  ///   - instance: The window's instance; it need not be open yet.
  public func deliver(_ route: DeepLinkRoute, to instance: UUID) {
    pendingRoutes[instance] = route
    applyPendingRoute(for: instance)
  }

  /// Hands a waiting route to the window's handler when the window can take it.
  private func applyPendingRoute(for instance: UUID) {
    guard let handler = routeHandlers[instance], let route = takePendingRoute(for: instance)
    else { return }
    handler(route)
  }

  /// The route waiting for a window.
  /// - Parameter instance: The window's instance.
  /// - Returns: The route, if any.
  public func pendingRoute(for instance: UUID) -> DeepLinkRoute? {
    pendingRoutes[instance]
  }

  /// Removes and returns the route waiting for a ready window, or for any open window when the
  /// route applies before sign-in (an invite).
  /// - Parameter instance: The window's instance.
  /// - Returns: The route, or `nil` when none is waiting or the window cannot take it yet.
  public func takePendingRoute(for instance: UUID) -> DeepLinkRoute? {
    guard let entry = entry(instance), let route = pendingRoutes[instance],
      entry.isReady || route.appliesBeforeSignIn
    else {
      return nil
    }
    pendingRoutes[instance] = nil
    return route
  }

  /// Snapshots for `DeepLinkRouting`.
  public var routingSnapshots: [WindowRoutingSnapshot<UUID>] {
    entries.map {
      WindowRoutingSnapshot(id: $0.id.instance, origin: $0.origin, isReady: $0.isReady)
    }
  }

  /// Distinct servers with an open window.
  public var activeOrigins: Set<ServerOrigin> { Set(entries.compactMap(\.origin)) }

  /// The Dock badge total: each server's count once (the maximum across its windows, which report
  /// the same server-wide number), summed across servers.
  public var unreadTotal: Int {
    var perOrigin: [ServerOrigin: Int] = [:]
    for entry in entries {
      guard let origin = entry.origin else { continue }
      perOrigin[origin] = max(perOrigin[origin] ?? 0, entry.unreadCount)
    }
    return perOrigin.values.reduce(0, +)
  }

  /// What notification suppression needs to know about the key window.
  /// - Parameter appIsActive: Whether the app is frontmost.
  /// - Returns: The context.
  public func notificationContext(appIsActive: Bool) -> NotificationContext {
    let key = keyWindow.flatMap(entry)
    let viewing: ViewedSession? =
      if let origin = key?.origin, let session = key?.viewedSessionID {
        ViewedSession(origin: origin, sessionID: session)
      } else {
        nil
      }
    return NotificationContext(
      appIsActive: appIsActive, viewing: viewing, activeServerCount: activeOrigins.count)
  }

  private func publishUnreadTotal() {
    let total = unreadTotal
    guard total != lastUnreadTotal else { return }
    lastUnreadTotal = total
    onUnreadTotalChange(total)
  }
}

/// A restorable window identity. Separate windows may use the same server.
/// Only the instance and bound URL are persisted, never credentials or navigation state.
nonisolated public struct ServerWindowID: Hashable, Codable, Sendable, Identifiable {
  /// Stable identity of the window across server changes and relaunches.
  public var instance: UUID
  /// The full server URL including any workspace mount, or `nil` for the connect screen.
  public var serverURL: URL?

  /// Creates a window value.
  /// - Parameters:
  ///   - instance: The window identity.
  ///   - serverURL: The server, or `nil` for the connect screen.
  public init(instance: UUID = UUID(), serverURL: URL?) {
    self.instance = instance
    self.serverURL = serverURL
  }

  /// A new window on `serverURL`, or on the connect screen when `nil`.
  /// - Parameter serverURL: The server.
  /// - Returns: A value with a fresh instance.
  public static func newWindow(serverURL: URL?) -> Self {
    Self(serverURL: serverURL)
  }

  /// The window's identity for `Identifiable`; unchanged when the server changes.
  public var id: UUID { instance }

  /// The bound server's origin, or `nil` on the connect screen.
  /// - Throws: `ServerOriginError` when `serverURL` is not a valid http(s) URL.
  public var origin: ServerOrigin? {
    get throws(ServerOriginError) {
      guard let serverURL else { return nil }
      return try ServerOrigin(url: serverURL)
    }
  }

  /// The same window bound to another server.
  /// - Parameter serverURL: The new server, or `nil` to return to the connect screen.
  /// - Returns: A value with the same instance.
  public func rebound(to serverURL: URL?) -> Self {
    Self(instance: instance, serverURL: serverURL)
  }
}

/// Determines who attaches the native window and provides the router's window opener.
nonisolated public enum ServerWindowOwner: Sendable {
  /// The scene attaches when its content reaches a window.
  case scene
  /// The application delegate and window controller manage the window directly.
  case appKit
}

/// What a server window tells the desktop shell about itself.
public struct ServerWindowStatus {
  /// Whether the window is connected and can navigate.
  public var isReady: Bool
  /// The conversation it shows, which suppresses its notifications.
  public var viewedSessionID: String?
  /// Its server's unread count for the Dock badge.
  public var unreadCount: Int
  /// Its menu actions.
  public var actions: ServerWindowActions

  /// Creates a status.
  /// - Parameters:
  ///   - isReady: Whether the window is connected and can navigate.
  ///   - viewedSessionID: The conversation it shows.
  ///   - unreadCount: Its server's unread count.
  ///   - actions: Its menu actions.
  public init(
    isReady: Bool, viewedSessionID: String? = nil, unreadCount: Int = 0,
    actions: ServerWindowActions = ServerWindowActions()
  ) {
    self.isReady = isReady
    self.viewedSessionID = viewedSessionID
    self.unreadCount = unreadCount
    self.actions = actions
  }
}

/// Associates loading content with a window before that content can receive routes.
final class ServerWindowAttachment: NSView {
  var onWindow: ((NSWindow) -> Void)? {
    didSet { attach() }
  }

  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    attach()
  }

  private func attach() {
    guard let window = unsafe self.window else { return }
    onWindow?(window)
  }

  static func autosave(_ name: String) -> ServerWindowAttachment {
    let view = ServerWindowAttachment(frame: .zero)
    view.onWindow = { window in
      guard window.frameAutosaveName != name, window.setFrameAutosaveName(name) else { return }
      _ = window.setFrameUsingName(name)
    }
    return view
  }
}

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

/// Tracks one server window and its sheets independently of mounted workspace views.
final class AppKitServerWindow: NSObject {
  weak var window: NSWindow?
  let instance: UUID
  private weak var registry: ServerWindowRegistry?
  private weak var keyMember: NSWindow?
  private var frameName: String?
  private var pendingRestore = false
  private var savedFrame: NSRect?

  init(_ window: NSWindow, instance: UUID, registry: ServerWindowRegistry) {
    self.window = window
    self.instance = instance
    self.registry = registry
    super.init()
    let center = NotificationCenter.default
    center.addObserver(
      self, selector: #selector(keyChanged), name: NSWindow.didBecomeKeyNotification, object: nil)
    center.addObserver(
      self, selector: #selector(keyChanged), name: NSWindow.didResignKeyNotification, object: nil)
    center.addObserver(
      self, selector: #selector(closed), name: NSWindow.willCloseNotification, object: window)
  }

  func reportFocus() {
    if let key = NSApp.keyWindow, window?.containsSheet(key) == true {
      keyMember = key
    } else if window?.isKeyWindow == true {
      keyMember = window
    }
    if keyMember != nil { registry?.setKey(instance, isKey: true) }
  }

  func present() -> Bool {
    guard let window else { return false }
    window.presentWithSheets()
    return true
  }

  func beginFrameSaving(named name: String, restoring: Bool) {
    guard let window else { return }
    frameName = name
    pendingRestore = restoring
    savedFrame = window.frame
    let center = NotificationCenter.default
    if restoring {
      DispatchQueue.main.async { [weak self] in self?.restoreFrame() }
    }
    center.addObserver(
      self, selector: #selector(frameChanged), name: NSWindow.didMoveNotification, object: window)
    center.addObserver(
      self, selector: #selector(frameChanged), name: NSWindow.didResizeNotification, object: window)
    center.addObserver(
      self, selector: #selector(frameChanged), name: NSWindow.didEndLiveResizeNotification,
      object: window)
  }

  func endFrameSaving() {
    guard let window, frameName != nil else { return }
    frameChanged()
    let center = NotificationCenter.default
    center.removeObserver(self, name: NSWindow.didResizeNotification, object: window)
    center.removeObserver(self, name: NSWindow.didMoveNotification, object: window)
    center.removeObserver(self, name: NSWindow.didEndLiveResizeNotification, object: window)
    frameName = nil
  }

  private func restoreFrame() {
    guard let window, let frameName, pendingRestore else { return }
    pendingRestore = false
    _ = window.setFrameUsingName(frameName)
    savedFrame = window.frame
  }

  @objc private func frameChanged() {
    guard !pendingRestore, let window, let frameName, !window.styleMask.contains(.fullScreen),
      !window.inLiveResize, window.frame != savedFrame
    else { return }
    savedFrame = window.frame
    window.saveFrame(usingName: frameName)
  }

  @objc private func keyChanged(_ notification: Notification) {
    guard let member = notification.object as? NSWindow, window?.containsSheet(member) == true
    else { return }
    if notification.name == NSWindow.didBecomeKeyNotification {
      keyMember = member
      registry?.setKey(instance, isKey: true)
    } else if member === keyMember {
      keyMember = nil
      registry?.setKey(instance, isKey: false)
    }
  }

  @objc private func closed(_: Notification) {
    registry?.closed(self, instance: instance)
  }
}

extension NSWindow {
  func presentWithSheets() {
    if isMiniaturized { deminiaturize(nil) }
    if !NSApp.isActive { NSApp.activate() }
    var target: NSWindow = self
    while let sheet = target.attachedSheet { target = sheet }
    if !target.isKeyWindow {
      if let modal = NSApp.modalWindow, !containsSheet(modal) {
        orderFront(nil)
        modal.makeKeyAndOrderFront(nil)
      } else {
        target.makeKeyAndOrderFront(nil)
      }
    }
  }

  func containsSheet(_ candidate: NSWindow) -> Bool {
    var member: NSWindow? = candidate
    while let current = member {
      if current === self { return true }
      member = current.sheetParent
    }
    return false
  }
}

/// Reports the window minimum without measuring its entire content on each streamed update.
public final class WindowMinimumSize: NativeLayoutView {
  private let minimum: CGSize

  /// Places the supplied content in the available window area.
  public init(_ minimum: CGSize, content: () -> NSView) {
    self.minimum = minimum
    super.init(frame: CGRect(origin: .zero, size: minimum))
    addSubview(content())
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  public override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    MinimumSizeLayout.size(for: limit, minimum: minimum)
  }
}

/// A server window's Settings page, as Omnigent > Settings and the menu bar reach it.
public struct WindowSettingsPage {
  /// Whether the window shows Settings now.
  public var isShown: () -> Bool
  /// Shows Settings over the window's content, or goes back to that content.
  public var setShown: (Bool) -> Void

  /// Creates a page.
  /// - Parameters:
  ///   - isShown: Whether the window shows Settings now.
  ///   - setShown: Shows Settings, or goes back to the window's content.
  public init(isShown: @escaping () -> Bool, setShown: @escaping (Bool) -> Void) {
    self.isShown = isShown
    self.setShown = setShown
  }
}

/// Every server window's Settings page, and which of the windows is in front.
final class WindowSettingsPages {
  private var pages: [UUID: WindowSettingsPage] = [:]
  /// The windows from back to front: one that becomes key, or opens, goes last.
  private(set) var recency: [UUID] = []
  /// Settings was asked for with no window open; the next window shows it.
  private(set) var awaitsWindow = false

  /// The front window that has a Settings page.
  var front: (instance: UUID, page: WindowSettingsPage)? {
    for instance in recency.reversed() {
      if let page = pages[instance] { return (instance, page) }
    }
    return nil
  }

  /// The Settings page of the window `instance`.
  func page(of instance: UUID) -> WindowSettingsPage? { pages[instance] }

  func register(_ page: WindowSettingsPage, for instance: UUID) {
    pages[instance] = page
    if !recency.contains(instance) { recency.append(instance) }
    guard awaitsWindow else { return }
    awaitsWindow = false
    page.setShown(true)
  }

  func becameKey(_ instance: UUID) {
    recency.removeAll { $0 == instance }
    recency.append(instance)
  }

  func remove(_ instance: UUID) {
    pages[instance] = nil
    recency.removeAll { $0 == instance }
  }

  func showInNextWindow() {
    awaitsWindow = true
  }
}
