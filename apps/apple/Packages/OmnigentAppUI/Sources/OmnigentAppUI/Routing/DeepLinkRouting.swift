public import Foundation
import OmnigentCoreFFI
public import OmnigentDeepLinks
import OmnigentStores
public import OmnigentUIComponents

#if os(iOS)
  import OmnigentAuthUI
  public import OmnigentPlatform
#endif

// MARK: - Destinations

/// Where a page or settings link lands in the app.
public enum DeepLinkDestinations {
  /// The sidebar destination of a page link.
  public static func selection(for page: DeepLinkPage) -> SidebarDestination {
    switch page {
    case .newSession: .newSession
    case .inbox: .inbox
    case .automations: .automations
    case .workflows: .workflows
    case .usage: .usage
    case .canvas: .canvas
    }
  }

  /// The Settings place of `/settings/<section>`, by the web's section ids.
  public static func settings(section: String?, server: String?) -> SettingsDestination {
    switch section {
    case "appearance": return .tab(SettingsNavigator.appearanceTab)
    case "notifications": return .tab(SettingsNavigator.notificationsTab)
    case "terminal": return .tab(SettingsNavigator.terminalTab)
    default: break
    }
    guard let pane = section.flatMap(serverPane) else {
      return .tab(SettingsNavigator.generalTab)
    }
    return .server(url: server, pane: pane)
  }

  static func serverPane(_ section: String) -> ServerSettingsPane? {
    switch section {
    case "custom-agents": .customAgents
    case "import": .importSessions
    default: ServerSettingsPane(rawValue: section)
    }
  }
}

// MARK: - Scene Link Plan

/// What a single-server scene (an iPhone or iPad window) does with an `omnigent://` link.
public enum SceneLinkPlan: Equatable, Sendable {
  case apply(OmnigentDeepLinks.DeepLinkRoute)
  case applyWhenReady(OmnigentDeepLinks.DeepLinkRoute)
  case switchServer(URL, OmnigentDeepLinks.DeepLinkRoute)
  case confirm

  /// Plans a link with the desktop's routing rules, the scene being its one window.
  public static func plan(
    _ link: OmnigentDeepLink, sceneServer: URL?, isReady: Bool, knownServers: [URL]
  ) -> Self {
    var known: [ServerOrigin: URL] = [:]
    for url in knownServers {
      // A recent entry that is not an http(s) server cannot match a link; it is skipped.
      if let origin = ServerOrigin(validURL: url), known[origin] == nil { known[origin] = url }
    }
    let windows = sceneServer.flatMap(ServerOrigin.init(validURL:)).map {
      [WindowRoutingSnapshot(id: 0, origin: $0, isReady: isReady)]
    }
    let strategy = DeepLinkRouting.strategy(
      target: link.origin, windows: windows ?? [], knownOrigins: Set(known.keys), focused: 0)
    switch strategy {
    case .navigate: return .apply(link.route)
    case .navigateWhenReady:
      return link.route.appliesBeforeSignIn ? .apply(link.route) : .applyWhenReady(link.route)
    case .openKnownServer:
      return known[link.origin].map { .switchServer($0, link.route) } ?? .confirm
    case .requireConsent: return .confirm
    }
  }

  /// The invite page on `server` that Create Account opens with, `…/register?invite=<token>`.
  public static func inviteLink(server: URL, invite: String) -> String? {
    URLComponents(url: server, resolvingAgainstBaseURL: false).flatMap { server in
      var components = server
      while components.path.hasSuffix("/") { components.path.removeLast() }
      components.path += "/register"
      components.queryItems = [URLQueryItem(name: "invite", value: invite)]
      return components.string
    }
  }
}

extension ServerOrigin {
  init?(validURL url: URL) {
    do { try self.init(url: url) } catch { return nil }
  }
}

extension ServerSession {
  /// The server the session is connected, connecting or signing in to.
  public var targetURL: URL? {
    let url: String? =
      switch connection.phase {
      case .disconnected, .failed: nil
      case .discovering(let url): url
      case .signInRequired(let url, _, _, _, _), .signingIn(let url),
        .awaitingBrowserLogin(let url, _), .connecting(let url):
        url
      case .connected(let server): server.baseUrl
      }
    return url.flatMap(URL.init(string:))
  }

  /// Two server URLs name the same server, ignoring case and a trailing slash.
  public nonisolated static func sameServer(_ lhs: URL?, _ rhs: URL?) -> Bool {
    guard let lhs, let rhs else { return false }
    return ServerChoice.normalizedID(lhs.absoluteString)
      == ServerChoice.normalizedID(rhs.absoluteString)
  }

  func applyImmediateRoute(_ route: OmnigentDeepLinks.DeepLinkRoute) -> SidebarDestination? {
    switch route {
    case .page(let page): return DeepLinkDestinations.selection(for: page)
    case .automation(let id):
      connection.pages?.requestedAutomationID = id
      return .automations
    case .workflow(let id):
      connection.workflows?.requestedWorkflowID = id
      return .workflows
    case .canvas(let board, let sessionID):
      connection.canvas?.requestedLink = CanvasLinkRequest(board: board, sessionID: sessionID)
      return .canvas
    case .extensionPage(let extensionID, let route):
      return .extensionPage(extensionID: extensionID, route: route)
    case .home, .conversation, .file, .message, .settings, .register, .approval:
      return nil
    }
  }
}

// MARK: - Scene Return

/// When a scene coming out of the background is a return that reopens its server's streams.
public enum SceneReturn {
  /// Lifecycle events sent by the owning scene delegate.
  public enum Phase: Sendable { case background, inactive, active }

  /// Whether `previous` to `phase` brings a scene that was on screen before back from the
  /// background.
  public static func isReturn(
    from previous: Phase, to phase: Phase, hasBeenActive: Bool
  ) -> Bool {
    hasBeenActive && previous == .background && phase != .background
  }
}

// MARK: - Phone Deep Links

#if os(iOS)
  /// Routes links through one scene, including links received before sign-in finishes.
  @MainActor public final class PhoneDeepLinks {
    private var session: ServerSession?
    private var restoringServer: URL?
    private let destination: NativeValue<SidebarDestination?>
    private var knownServers: [URL] = []
    private let switchServer: @MainActor (URL) -> Void
    private var context = NativeViewContext()
    private var waiting: OmnigentDeepLink?
    private var pending: (route: OmnigentDeepLinks.DeepLinkRoute, origin: ServerOrigin)?
    private var consent: OmnigentDeepLink?
    private var problem: String?
    private var navigation: Task<Void, Never>?

    /// Each window keeps its own server, navigation and settings actions.
    public init(
      selection: NativeValue<SidebarDestination?>, switchServer: @escaping @MainActor (URL) -> Void
    ) {
      destination = selection
      self.switchServer = switchServer
    }

    private var selection: SidebarDestination? {
      get { destination.value }
      set { destination.value = newValue }
    }

    private var readyServer: URL? {
      session?.isSignedIn == true ? session?.connectedURL : nil
    }

    /// Refresh the route as the scene signs in or switches servers.
    public func update(
      session: ServerSession?, restoringServer: URL? = nil,
      knownServers: [URL], in context: NativeViewContext
    ) {
      if self.session !== session { navigation?.cancel() }
      self.session = session
      self.restoringServer = restoringServer
      self.knownServers = knownServers
      self.context = context
      routeWaiting()
      deliverPending()
      presentPrompt()
    }

    /// Returns false for pairing links, which the supervision controller confirms separately.
    @discardableResult public func receive(_ url: URL) -> Bool {
      guard !Self.isPairingCode(url) else { return false }
      navigation?.cancel()
      pending = nil
      problem = nil
      consent = nil
      do {
        waiting = try OmnigentDeepLink(parsing: url.absoluteString)
        routeWaiting()
      } catch {
        waiting = nil
        problem = "This link could not be opened in Omnigent."
      }
      presentPrompt()
      return true
    }

    private func presentPrompt() {
      if let problem, context.acknowledge("Can’t Open This Link", message: problem) {
        self.problem = nil
      } else if let link = consent {
        let message =
          "This link will connect Omnigent to \(link.origin.authority). Only open links from "
          + "a server you trust. Once connected, it can show notifications."
        if context.confirm(
          "Open this Omnigent link?", message: message, accept: "Open",
          action: { [weak self] in self?.open(link) })
        {
          consent = nil
        }
      }
    }

    private func routeWaiting() {
      guard session != nil, let link = waiting else { return }
      waiting = nil
      route(link)
    }

    private func route(_ link: OmnigentDeepLink) {
      guard let session else { return }
      let plan = SceneLinkPlan.plan(
        link, sceneServer: session.targetURL ?? restoringServer, isReady: readyServer != nil,
        knownServers: knownServers)
      switch plan {
      case .apply(let route): apply(route, server: session.targetURL ?? link.origin.url)
      case .applyWhenReady(let route): pending = (route, link.origin)
      case .switchServer(let url, let route): move(to: url, then: route, origin: link.origin)
      case .confirm: consent = link
      }
    }

    private func open(_ link: OmnigentDeepLink) {
      guard let url = link.origin.url else {
        problem = "\(link.origin.authority) isn’t a server address this app can open."
        presentPrompt()
        return
      }
      move(to: url, then: link.route, origin: link.origin)
    }

    private func move(
      to server: URL, then route: OmnigentDeepLinks.DeepLinkRoute, origin: ServerOrigin
    ) {
      guard let session else { return }
      if case .register(let invite) = route,
        let link = SceneLinkPlan.inviteLink(server: server, invite: invite)
      {
        // Connecting with the invite link opens Create Account with it.
        session.connection.disconnect()
        selection = nil
        session.signIn.connect(link)
        return
      }
      pending = (route, origin)
      switchServer(server)
    }

    private func deliverPending() {
      guard let server = readyServer, let pending, ServerOrigin(validURL: server) == pending.origin
      else { return }
      self.pending = nil
      apply(pending.route, server: server)
    }

    // One case per route: a new route fails to compile here instead of going nowhere.
    private func apply(_ route: OmnigentDeepLinks.DeepLinkRoute, server: URL?) {
      if let destination = session?.applyImmediateRoute(route) {
        selection = destination
        return
      }
      switch route {
      case .home:
        selection = nil
      case .conversation(let sessionID):
        showChat(sessionID)
      case .file(let sessionID, let path, let commentID):
        navigation = Task { [weak self, session] in
          if let destination = await session?.showLinkedFile(
            path, commentID: commentID, in: sessionID), !Task.isCancelled
          {
            self?.selection = destination
          }
        }
      case .message(let sessionID, let messageID):
        session?.transcriptFocus.focus(messageID, in: sessionID)
        showChat(sessionID)
      case .settings(let section):
        // The screen shows the scene's own server.
        context.openSettingsAt?(DeepLinkDestinations.settings(section: section, server: nil))
      case .register(let invite):
        guard let server, let link = SceneLinkPlan.inviteLink(server: server, invite: invite)
        else { return }
        session?.signIn.openInvite(link)
      case .approval:
        session?.approvalLink = ApprovalLinkRequest(route)
      case .page, .automation, .workflow, .canvas, .extensionPage:
        break
      }
    }

    private func showChat(_ sessionID: String) {
      guard let session else { return }
      navigation = Task { [weak self] in
        let destination = await session.showLinkedSession(sessionID)
        if !Task.isCancelled { self?.selection = destination }
      }
    }

    private static func isPairingCode(_ url: URL) -> Bool {
      do {
        _ = try PairingCode(parsing: url.absoluteString)
        return true
      } catch .notAPairingCode {
        return false
      } catch {
        return true
      }
    }
  }
  // MARK: - Phone Window Request

  /// The server and page requested for a new iPad window.
  public struct PhoneWindowRequest: Hashable, Sendable {
    /// Stable identifier used by the window’s tab archive.
    public let window: UUID
    /// The requested workspace URL or nil to reconnect to the last server.
    public let serverURL: String?
    /// The initial session for a newly created window.
    public let sessionID: String?

    /// Each request opens a separate window, even when it targets the same session.
    public init(window: UUID = UUID(), serverURL: String? = nil, sessionID: String? = nil) {
      self.window = window
      self.serverURL = serverURL
      self.sessionID = sessionID
    }

    private static let activityType = "ai.omnigent.ios.workspace"

    /// Recreates a window from the activity supplied by UIKit.
    public init?(activity: NSUserActivity) {
      guard activity.activityType == Self.activityType, let info = activity.userInfo,
        let raw = info["window"] as? String, let window = UUID(uuidString: raw)
      else { return nil }
      self.init(
        window: window, serverURL: info["server"] as? String, sessionID: info["session"] as? String)
    }

    /// Session selection is restored separately from the current tab archive.
    public func activity(restoring: Bool = false) -> NSUserActivity {
      let activity = NSUserActivity(activityType: Self.activityType)
      activity.isEligibleForHandoff = false
      activity.isEligibleForSearch = false
      activity.targetContentIdentifier = window.uuidString
      var info = ["window": window.uuidString]
      info["server"] = serverURL
      if !restoring { info["session"] = sessionID }
      activity.userInfo = info
      return activity
    }
  }
#endif
