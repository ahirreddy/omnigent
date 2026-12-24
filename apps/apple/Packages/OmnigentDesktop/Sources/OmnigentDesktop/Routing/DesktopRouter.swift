// Re-export link parsing and routing types so clients importing OmnigentDesktop keep seeing them.
import AppKit
public import Foundation
@_exported public import OmnigentDeepLinks

/// Opens deep links and notification taps in the right window, one request at a time.
public final class DesktopRouter {
  enum Request {
    case link(OmnigentDeepLink)
    case trusted(DeepLinkRoute, serverURL: URL, origin: ServerOrigin)
    case newWindow(DeepLinkRoute, serverURL: URL)
  }

  /// Servers the user connected to before.
  public var knownServers: () -> [URL] = { [] }
  /// Records a server the user just consented to, so the next link opens without a prompt.
  public var rememberServer: (URL) -> Void = { _ in }
  /// Asks before trusting a never-used server with a window. Defaults to `DeepLinkConsentAlert`.
  public var confirmUnknownServer: (ServerOrigin) async -> Bool = { origin in
    await ModalLoop.run { DeepLinkConsentAlert.confirm(origin) }
  }
  /// Opens a server window.
  public var requestWindow: () -> Void = { NewWindowMenuItem.perform() }
  /// The first waiting link's server while `requestWindow` runs.
  public private(set) var requestedServerURL: URL?
  var windowRequestDelay: Duration = .milliseconds(500)
  private(set) var windowRequest: Task<Void, Never>?

  private let registry: ServerWindowRegistry
  private let acknowledger: any DeepLinkAcknowledging
  private let reportIssue: DesktopIssueReporter
  /// The application’s primary window factory. Scene-backed clients use their mounted opener.
  public var primaryWindowOpener: ((ServerWindowID) -> Void)? { didSet { drain() } }
  /// AppKit may restore a window on the requested server before its content is ready.
  public private(set) var isRestoringWindows = false
  private var sceneWindowOpener: ((ServerWindowID) -> Void)?
  private var openWindow: ((ServerWindowID) -> Void)? { primaryWindowOpener ?? sceneWindowOpener }
  private var queue: [Request] = []
  private(set) var drainTask: Task<Void, Never>?

  /// Creates a router.
  public init(
    registry: ServerWindowRegistry,
    acknowledger: any DeepLinkAcknowledging = LoopbackDeepLinkAcknowledger(),
    reportIssue: @escaping DesktopIssueReporter = StandardErrorIssueReporter.report
  ) {
    self.registry = registry
    self.acknowledger = acknowledger
    self.reportIssue = reportIssue
  }

  /// Holds incoming links until AppKit has restored the open workspaces.
  public func beginRestoringWindows(openWith factory: @escaping (ServerWindowID) -> Void) {
    isRestoringWindows = true
    primaryWindowOpener = factory
  }

  /// Delivers links to the restored windows or opens the needed workspace.
  public func finishRestoringWindows() {
    isRestoringWindows = false
    drain()
  }

  /// Gives the router a way to open and focus windows, and runs queued requests.
  public func attachWindowOpener(_ openWindow: @escaping (ServerWindowID) -> Void) {
    sceneWindowOpener = openWindow
    drain()
  }

  /// Handles URLs from `application(_:open:)`. Unsupported URLs are reported and dropped.
  public func open(_ urls: [URL]) {
    for url in urls {
      do { queue.append(.link(try OmnigentDeepLink(parsing: url.absoluteString))) } catch {
        reportIssue(.deepLinkRejected(url.absoluteString, error))
      }
    }
    drain()
  }

  /// Opens a route on a server the app already trusts, such as a notification's server.
  public func open(_ route: DeepLinkRoute, onServer serverURL: URL) {
    do {
      queue.append(.trusted(route, serverURL: serverURL, origin: try ServerOrigin(url: serverURL)))
    } catch {
      reportIssue(.invalidServerURL(serverURL, error))
    }
    drain()
  }

  /// Shows a route in a window already on its server without activating or raising it.
  public func openBehind(_ route: DeepLinkRoute, onServer serverURL: URL) {
    let origin: ServerOrigin
    do { origin = try ServerOrigin(url: serverURL) } catch {
      reportIssue(.invalidServerURL(serverURL, error))
      return
    }
    switch DeepLinkRouting.strategy(
      target: origin, windows: registry.routingSnapshots, knownOrigins: [origin],
      focused: registry.keyWindow)
    {
    case .navigate(let instance), .navigateWhenReady(let instance):
      registry.deliver(route, to: instance)
    case .openKnownServer, .requireConsent:
      open(route, onServer: serverURL)
    }
  }

  /// Opens a route in a new window on a server the app already trusts.
  public func openInNewWindow(_ route: DeepLinkRoute, onServer serverURL: URL) {
    queue.append(.newWindow(route, serverURL: serverURL))
    drain()
  }

  /// Shows Settings in the front server window, bringing it forward.
  public func showSettings(toggling: Bool = false) {
    guard let front = registry.settingsPages.front else {
      registry.settingsPages.showInNextWindow()
      requestWindow()
      return
    }
    front.page.setShown(toggling ? !front.page.isShown() : true)
    if let entry = registry.entry(front.instance) { present(entry.id) }
  }

  /// Shows Settings in the server window `instance`, bringing it forward.
  public func showSettings(in instance: UUID) {
    guard let page = registry.settingsPages.page(of: instance), let entry = registry.entry(instance)
    else {
      showSettings()
      return
    }
    page.setShown(true)
    present(entry.id)
  }

  private func drain() {
    guard !isRestoringWindows, drainTask == nil, !queue.isEmpty else { return }
    guard openWindow != nil else {
      reportIssue(.awaitingWindowOpener(pending: queue.count))
      scheduleWindowRequest()
      return
    }
    drainTask = Task {
      while !queue.isEmpty { await process(queue.removeFirst()) }
      drainTask = nil
    }
  }

  private func scheduleWindowRequest() {
    guard windowRequest == nil else { return }
    let delay = windowRequestDelay
    windowRequest = Task { [weak self] in
      do { try await Task.sleep(for: delay) } catch { return }
      guard let self else { return }
      windowRequest = nil
      guard !isRestoringWindows, openWindow == nil, let first = queue.first else { return }
      requestedServerURL = knownServerURL(for: first)
      requestWindow()
      requestedServerURL = nil
    }
  }

  private func knownServerURL(for request: Request) -> URL? {
    switch request {
    case .link(let link): knownServerURLs()[link.origin]
    case .trusted(_, let serverURL, _), .newWindow(_, let serverURL): serverURL
    }
  }

  private func process(_ request: Request) async {
    switch request {
    case .link(let link):
      if let acknowledgment = link.acknowledgment {
        do {
          guard try await acknowledger.acknowledge(acknowledgment) else {
            reportIssue(.acknowledgmentDeclined(link))
            return
          }
        } catch {
          reportIssue(.acknowledgmentFailed(link, error))
          return
        }
      }
      await route(link.route, origin: link.origin, trustedURL: nil)
    case .trusted(let route, let serverURL, let origin):
      await self.route(route, origin: origin, trustedURL: serverURL)
    case .newWindow(let route, let serverURL):
      openNewWindow(serverURL, route: route)
    }
  }

  private func knownServerURLs() -> [ServerOrigin: URL] {
    var known: [ServerOrigin: URL] = [:]
    for url in knownServers() {
      do {
        let origin = try ServerOrigin(url: url)
        if known[origin] == nil { known[origin] = url }
      } catch {
        reportIssue(.invalidServerURL(url, error))
      }
    }
    return known
  }

  private func route(_ route: DeepLinkRoute, origin: ServerOrigin, trustedURL: URL?) async {
    var known = knownServerURLs()
    if let trustedURL { known[origin] = trustedURL }
    let strategy = DeepLinkRouting.strategy(
      target: origin, windows: registry.routingSnapshots, knownOrigins: Set(known.keys),
      focused: registry.keyWindow)
    await follow(strategy, route: route, origin: origin, originURL: origin.url, known: known)
  }

  func follow(
    _ strategy: DeepLinkStrategy<UUID>, route: DeepLinkRoute, origin: ServerOrigin,
    originURL: URL?, known: [ServerOrigin: URL]
  ) async {
    switch strategy {
    case .navigate(let instance), .navigateWhenReady(let instance):
      guard let entry = registry.entry(instance) else {
        reportIssue(.routingFailed("window \(instance) closed while routing"))
        return
      }
      registry.deliver(route, to: instance)
      present(entry.id)
    case .openKnownServer:
      guard let serverURL = known[origin] else {
        reportIssue(.routingFailed("no known URL for \(origin)"))
        return
      }
      openNewWindow(serverURL, route: route)
    case .requireConsent:
      guard await confirmUnknownServer(origin) else {
        reportIssue(.consentDeclined(origin))
        return
      }
      guard let serverURL = originURL else {
        reportIssue(.routingFailed("Foundation rejected \(origin)"))
        return
      }
      rememberServer(serverURL)
      openNewWindow(serverURL, route: route)
    }
  }

  private func present(_ id: ServerWindowID) {
    if registry.windows[id.instance]?.present() != true { openWindow?(id) }
  }

  private func openNewWindow(_ serverURL: URL, route: DeepLinkRoute) {
    let id = ServerWindowID.newWindow(serverURL: serverURL)
    registry.deliver(route, to: id.instance)
    openWindow?(id)
  }
}

/// The native confirmation before a link connects to a never-used server.
public enum DeepLinkConsentAlert {
  /// Shows an app-modal alert.
  public static func confirm(_ origin: ServerOrigin) -> Bool {
    NSApplication.shared.activate()
    return DesktopAlert.make(
      title: "Open this Omnigent link?",
      message: """
        This link will connect Omnigent to \(origin.authority).

        Only open links from a server you trust. Once connected, it can show notifications.
        """,
      style: .warning, buttons: ["Cancel", "Open"]
    ).runModal() == .alertSecondButtonReturn
  }
}

/// Why the CLI handshake could not be completed.
nonisolated public enum DeepLinkAcknowledgmentError: Error, Sendable {
  case transport(any Error)
  case nonHTTPResponse
}

/// Claims a CLI navigation so `omnigent start --open-in-desktop` does not also open a browser.
public protocol DeepLinkAcknowledging: Sendable {
  func acknowledge(_ acknowledgment: DeepLinkAcknowledgment)
    async throws(DeepLinkAcknowledgmentError) -> Bool
}

/// URLSession implementation.
nonisolated public struct LoopbackDeepLinkAcknowledger: DeepLinkAcknowledging {
  private let timeout: TimeInterval

  /// Creates an acknowledger.
  public init(timeout: TimeInterval = 2) { self.timeout = timeout }

  /// Posts the acknowledgment to the CLI's loopback listener.
  public func acknowledge(_ acknowledgment: DeepLinkAcknowledgment)
    async throws(DeepLinkAcknowledgmentError) -> Bool
  {
    var components = URLComponents()
    components.scheme = "http"
    components.host = "127.0.0.1"
    components.port = acknowledgment.port
    components.path = acknowledgment.callbackPath
    guard let url = components.url else { throw .transport(URLError(.badURL)) }
    var request = URLRequest(url: url, timeoutInterval: timeout)
    request.httpMethod = "POST"
    let configuration = URLSessionConfiguration.ephemeral
    configuration.connectionProxyDictionary = [:]
    let session = URLSession(configuration: configuration)
    defer { session.finishTasksAndInvalidate() }
    let response: URLResponse
    do {
      (_, response) = try await session.data(for: request, delegate: RefuseRedirects())
    } catch {
      throw .transport(error)
    }
    guard let http = response as? HTTPURLResponse else { throw .nonHTTPResponse }
    return http.statusCode == 204
  }
}

enum NewWindowMenuItem {
  @discardableResult
  static func perform(in menu: NSMenu? = NSApp.mainMenu) -> Bool {
    guard let menu else { return false }
    for (index, item) in menu.items.enumerated() {
      if isNewWindow(item) {
        menu.performActionForItem(at: index)
        return true
      }
      if perform(in: item.submenu) { return true }
    }
    return false
  }

  static func isNewWindow(_ item: NSMenuItem) -> Bool {
    let modifiers = item.keyEquivalentModifierMask.intersection(.deviceIndependentFlagsMask)
    switch item.keyEquivalent {
    case "n": return modifiers == [.command, .shift]
    case "N": return modifiers == .command || modifiers == [.command, .shift]
    default: return false
    }
  }
}
