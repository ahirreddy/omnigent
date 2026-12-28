import CoreGraphics
public import Foundation
import OmnigentAuthUI
import OmnigentCoreFFI
public import OmnigentDeepLinks
public import OmnigentUIComponents

#if os(macOS)
  import LocalAuthentication
  public import Observation
  public import OmnigentDesktop
  import OmnigentPlatform
  public import OmnigentStores
#else
  public import OmnigentPlatform
  import OmnigentStores
#endif
typealias LinkRoute = OmnigentDeepLinks.DeepLinkRoute
@MainActor final class PaletteAdapter {
  let session: ServerSession
  @NativeValue var selection: NavTarget?
  let sessionMatches: PaletteSessionMatches
  var savedViews: [SidebarSavedView]
  var savedViewActions: SidebarSavedViewActions?
  var windowTabs: WindowTabs?
  private let (presenter, sidebarToggle, featureWatch) = (
    PalettePresentation(), SidebarToggle(), Watch()
  )
  private var context = ViewContext()
  private var selectedCommands: SessionCommandActions?
  private var featureSheet: NativeSheet?
  init(
    session: ServerSession, selection: NativeValue<NavTarget?>,
    sessionMatches: PaletteSessionMatches = PaletteSessionMatches(),
    savedViews: [SidebarSavedView] = [], savedViewActions: SidebarSavedViewActions? = nil,
    windowTabs: WindowTabs? = nil
  ) {
    (self.session, _selection, self.sessionMatches) = (session, selection, sessionMatches)
    (self.savedViews, self.savedViewActions) = (savedViews, savedViewActions)
    self.windowTabs = windowTabs
  }
  func update(_ context: inout ViewContext) {
    if !AppPlatform.isMac { context.sidebarToggle = sidebarToggle }
    if let selectedCommands { context.sessionCommands = selectedCommands }
    let publish = context.workspaceCommands
    context.workspaceCommands = { [weak self] workspace in
      self?.selectedCommands = workspace?.sessionCommands
      self?.presenter.updateWorkspace(workspace)
      publish?(workspace)
    }
    presenter.update(
      context: &context,
      state: { [weak self] in
        self?.state ?? PaletteViewState(scope: "", sessions: [], servers: [], hasNextRequest: false)
      },
      actions: PaletteActions(
        perform: { [weak self] in self?.perform($0) },
        search: { [weak self] in await self?.searchServer($0, limit: $1) ?? PaletteSearchResults()
        }, recent: { [weak self] in await self?.recentSessions(limit: $0) }))
    self.context = context
    featureWatch.bind(
      key: ObjectIdentifier(session),
      { [session] in session.connection.pages?.quickPickEnabled == true },
      update: { [weak self] in if !$0 { self?.featureSheet?.dismiss() } })
  }
  var state: PaletteViewState {
    let (connection, directory) = (session.connection, session.signIn.directory)
    let managed = directory.managed.map {
      PaletteEntry(
        id: $0.url, title: $0.displayName, detail: "Organization server", symbol: "server.rack",
        target: .server($0.url))
    }
    let managedURLs = Set(directory.managed.map(\.url))
    let recent: [PaletteEntry] =
      directory.serversAreForced
      ? []
      : directory.recentServers.filter { !managedURLs.contains($0) }.map {
        PaletteEntry(
          id: $0, title: URL(string: $0)?.host() ?? $0, detail: "Recent server",
          symbol: "server.rack", target: .server($0))
      }
    var out = PaletteViewState(
      scope: connection.connectedServer?.serverName ?? "Connected server",
      sessions: connection.sessionList.sessionsByID.values.sortedNewestFirst.map {
        entry($0, detail: nil, prefix: "session")
      }, servers: managed + recent, hasNextRequest: !connection.sessionList.needsResponse.isEmpty)
    // Gated as the sidebar rows are, on what the server offers.
    let (offered, quickPick) = (
      connection.pages?.offered, connection.pages?.featureDefault(.quickPick) != nil
    )
    (out.quickPickAvailable, out.usesFuzzySearch) = (
      quickPick, !quickPick || connection.pages?.quickPickEnabled == true
    )
    out.showsPullRequests = windowTabs?.pullRequestLauncher() != nil
    (out.showsAutomations, out.showsWorkflows, out.showsUsage) = (
      offered?.automations == true, offered?.workflows == true, offered?.usage == true
    )
    (out.offersNestedAgents, out.offersTerminalSplit) = (
      NestedAgentGate.offered(connection), offered?.splittableTerminalView == true
    )
    if savedViewActions != nil {
      out.sidebarViewCommands =
        [
          PaletteEntry(
            id: "save-sidebar-view", title: "Save sidebar view…", symbol: "bookmark",
            keywords: ["filter", "save view"], target: .sidebarView(.save))
        ]
        + savedViews.flatMap { view in
          [
            PaletteEntry(
              id: "apply-sidebar-view-\(view.id)", title: "Sidebar view: \(view.name)",
              symbol: "bookmark", keywords: ["apply", "filter"],
              target: .sidebarView(.apply(view.id))),
            PaletteEntry(
              id: "delete-sidebar-view-\(view.id)", title: "Delete sidebar view: \(view.name)",
              symbol: "trash", target: .sidebarView(.delete(view.id))),
          ]
        }
    }
    return out
  }
  func recentSessions(limit: Int) async -> PaletteSearchResults? {
    guard let rows = try? await session.connection.sessionList.paletteRecents(limit: UInt32(limit))
    else { return nil }
    if !Task.isCancelled {
      sessionMatches.replace(rows, recent: true, connection: session.connection)
    }
    return PaletteSearchResults(titles: rows.map { entry($0, detail: nil, prefix: "session") })
  }
  func searchServer(_ query: String, limit: Int) async -> PaletteSearchResults {
    let list = session.connection.sessionList
    do {
      let titles = try await list.search(query, inMessages: false, limit: UInt32(limit))
      let content = try await list.search(query, inMessages: true, limit: UInt32(limit))
      if !Task.isCancelled {
        sessionMatches.replace(titles + content, recent: false, connection: session.connection)
      }
      var results = PaletteSearchResults(
        titles: titles.map { entry($0, detail: nil, prefix: "found") },
        messages: content.map { entry($0, detail: $0.preview, prefix: "message") })
      results.hasMore = titles.count >= limit || content.count >= limit
      return results
    } catch { return PaletteSearchResults(failure: error.message) }
  }
  private func entry(_ core: CoreSession, detail: String?, prefix: String) -> PaletteEntry {
    let summary = UISession(core)
    let stateLabel =
      summary.isArchived
      ? "Archived"
      : summary.status == .needsResponse
        ? "Needs you"
        : summary.status == .running
          ? "Working" : summary.failureMessage == nil ? "Ready" : "Failed"
    let breadcrumb: PaletteBreadcrumb?
    if summary.isNestedMember {
      let list = session.connection.sessionList
      let project = zip(list.projects, list.members(of: [core])).first { !$0.1.isEmpty }?.0.name
      breadcrumb = .nested(summary, project: project, loadedTitle: list.title(of:))
    } else {
      breadcrumb = nil
    }
    var entry = PaletteEntry(
      id: "\(prefix)-\(summary.id)", title: summary.title,
      detail: detail ?? "\(stateLabel) · \(summary.agentName) · \(summary.workspace)",
      symbol: detail == nil ? "bubble.left.and.text.bubble.right" : "text.magnifyingglass",
      target: .session(summary.id), breadcrumb: breadcrumb)
    entry.archivedSession = summary.isArchived
    entry.keywords = [
      core.id, core.configuration?.gitBranch, core.agentName, core.pullRequest?.title,
    ].compactMap(\.self)
    entry.pullRequest = core.pullRequest.map {
      PalettePullRequest(number: $0.number, url: $0.url, repository: $0.repository)
    }
    return entry
  }
  func perform(_ target: PaletteTarget) {
    switch target {
    case .newSession: selection = .newSession
    case .inbox: selection = .inbox
    case .automations: selection = .automations
    case .workflows: selection = .workflows
    case .usage: selection = .usage
    case .session(let id): selection = .session(id)
    case .nextRequest:
      let ids = session.connection.sessionList.needsResponse.map(\.id)
      if let current = selection?.sessionID, let index = ids.firstIndex(of: current), !ids.isEmpty {
        selection = .session(ids[(index + 1) % ids.count])
      } else if let first = ids.first {
        selection = .session(first)
      }
    case .enableQuickPick: session.connection.pages?.setOverride(.enabled, for: .quickPick)
    case .featureOverrides:
      if let pages = session.connection.pages, pages.quickPickEnabled, featureSheet == nil {
        featureSheet = context.presentSheet(
          "UI feature flags", size: CGSize(width: 500, height: 540),
          onDismiss: { [weak self] in self?.featureSheet = nil },
          content: { DeviceUIFeatureSheet(pages: pages).makeView(in: $0) })
      }
    case .sidebarView(let command): savedViewActions?.perform(command)
    case .pullRequests: windowTabs?.pullRequestLauncher()?()
    case .server(let url):
      selection = nil
      session.signIn.connect(url)
    case .settings, .searchSettings:
      context.openSettingsAt?(target == .settings ? .tab(SettingsNavigator.generalTab) : .search)
    case .toggleSidebar: toggleApplicationSidebar(sidebarToggle)
    default: break
    }
  }
}
@MainActor final class PaletteSessionMatches {
  typealias Record = CoreSession
  private var account: String?
  private var search: [String: Record] = [:]
  private var recents: [String: Record] = [:]
  func replace(_ records: [Record], recent: Bool, connection: ConnectionStore) {
    let current = connection.connectedServer?.accountId
    if current != account { (search, recents, account) = ([:], [:], current) }
    let indexed = records.filter { connection.sessionList.session($0.id) == nil }.keyed(by: \.id)
    if recent { recents = indexed } else { search = indexed }
  }
  func record(_ id: String, connection: ConnectionStore, includingActivity: Bool = true) -> Record?
  {
    let list = connection.sessionList
    if let live = includingActivity ? list.session(id) : list.sessionWithoutActivity(id) {
      (search[id], recents[id]) = (nil, nil)
      return live
    }
    return account == connection.connectedServer?.accountId ? (search[id] ?? recents[id]) : nil
  }
  func row(_ id: String, connection: ConnectionStore) -> SidebarRowContent? {
    guard let core = record(id, connection: connection) else { return nil }
    let (list, server) = (connection.sessionList, connection.connectedServer)
    let singleUser = server?.mode == .localSingleUser
    // A header without an owner proves ownership only with the server's owner permission (4).
    let ownerLevel = core.permissionLevel != nil && core.canArchive
    let owned = singleUser || (core.owner.map { $0 == list.viewerID } ?? ownerLevel)
    var info = SidebarAdapter.rowInfo(
      core, isOwned: owned, environments: list.hostEnvironments, lookup: list.sessionWithoutActivity
    )
    info.ownerIsUnknown = !singleUser && core.owner == nil && !ownerLevel
    let unread = list.session(id) == nil ? core.reportedUnseen : list.isUnread(id)
    return SidebarRowContent(
      session: SidebarAdapter.summary(core, attention: list.attention(of: id), list: list),
      info: info, isUnread: unread)
  }
}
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
    case "appearance": .tab(SettingsNavigator.appearanceTab)
    case "notifications": .tab(SettingsNavigator.notificationsTab)
    case "terminal": .tab(SettingsNavigator.terminalTab)
    default:
      section.flatMap(serverPane).map { .server(url: server, pane: $0) }
        ?? .tab(SettingsNavigator.generalTab)
    }
  }
  static func serverPane(_ section: String) -> ServerSettingsPane? {
    switch section {
    case "custom-agents": .customAgents
    case "import": .importSessions
    case "admin": .adminGeneral
    default: ServerSettingsPane(rawValue: section)
    }
  }
}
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
    return
      switch DeepLinkRouting.strategy(
        target: link.origin, windows: windows ?? [], knownOrigins: Set(known.keys), focused: 0)
    {
    case .navigate: .apply(link.route)
    case .navigateWhenReady:
      link.route.appliesBeforeSignIn ? .apply(link.route) : .applyWhenReady(link.route)
    case .openKnownServer: known[link.origin].map { .switchServer($0, link.route) } ?? .confirm
    case .requireConsent: .confirm
    }
  }
  /// The invite page on `server` that Create Account opens with, `…/register?invite=<token>`.
  public static func inviteLink(server: URL, invite: String) -> String? {
    URLComponents(url: server, resolvingAgainstBaseURL: false).flatMap {
      var components = $0
      while components.path.hasSuffix("/") { components.path.removeLast() }
      components.path += "/register"
      components.queryItems = [URLQueryItem(name: "invite", value: invite)]
      return components.string
    }
  }
}
extension ServerOrigin {
  init?(validURL url: URL) { do { try self.init(url: url) } catch { return nil } }
}
extension ServerSession {
  /// The server the session is connected, connecting or signing in to.
  public var targetURL: URL? {
    let url: String? =
      switch connection.phase {
      case .disconnected, .failed: nil
      case .discovering(let url), .signInRequired(let url, _, _, _, _), .signingIn(let url),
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
  enum DeepLinkOpenResult { case opened, failed, fallback }
  private enum DeepLinkStep {
    case handled, unhandledSettings
    case navigate(@MainActor () async -> NavTarget?)
  }
  /// Applies `route` immediately where possible, returning a cancellable task for async lookups.
  @discardableResult public func applyDeepLinkRoute(
    _ route: OmnigentDeepLinks.DeepLinkRoute, server: URL? = nil, settingsServer: String? = nil,
    select: @escaping @MainActor (SidebarDestination?) -> Void,
    openSettings: OpenSettingsDestinationAction? = nil
  ) -> Task<Void, Never>? {
    guard
      case .navigate(let resolve) = stepDeepLinkRoute(
        route, settingsServer: settingsServer, select: select, openSettings: openSettings,
        register: { invite in
          if let server, let link = SceneLinkPlan.inviteLink(server: server, invite: invite) {
            signIn.openInvite(link)
          }
        })
    else { return nil }
    return Task {
      if let destination = await resolve(), !Task.isCancelled { select(destination) }
    }
  }
  func openDeepLinkRoute(
    _ route: LinkRoute, account: String?, settingsServer: String?,
    select: @escaping @MainActor (NavTarget?) -> Void, openSettings: OpenSettingsDestinationAction?
  ) async -> DeepLinkOpenResult {
    switch stepDeepLinkRoute(
      route, settingsServer: settingsServer, select: select, openSettings: openSettings,
      register: { _ in select(nil) })
    {
    case .handled: return .opened
    case .unhandledSettings: return .fallback
    case .navigate(let resolve):
      if case .file = route, connection.connectedServer?.accountId != account { return .failed }
      guard let destination = await resolve() else { return .failed }
      select(destination)
      return .opened
    }
  }
  // One case per route across applyImmediateRoute and stepDeepLinkRoute so new routes fail to compile.
  private func applyImmediateRoute(_ route: LinkRoute, select: @MainActor (NavTarget?) -> Void)
    -> Bool
  {
    switch route {
    case .page(let page): select(DeepLinkDestinations.selection(for: page))
    case .automation(let id):
      connection.pages?.requestedAutomationID = id
      select(.automations)
    case .workflow(let id):
      connection.workflows?.requestedWorkflowID = id
      select(.workflows)
    case .canvas(let board, let sessionID):
      connection.pages?.requestedCanvasLink = CanvasLinkRequest(board: board, sessionID: sessionID)
      select(.canvas)
    case .extensionPage(let extensionID, let route):
      select(.extensionPage(extensionID: extensionID, route: route))
    case .home: select(AppPlatform.isMac ? .newSession : nil)
    case .approval: approvalLink = ApprovalLinkRequest(route)
    case .conversation, .file, .message, .settings, .register: return false
    }
    return true
  }
  private func stepDeepLinkRoute(
    _ route: LinkRoute, settingsServer: String?, select: @MainActor (NavTarget?) -> Void,
    openSettings: OpenSettingsDestinationAction?, register: @MainActor (String) -> Void
  ) -> DeepLinkStep {
    if applyImmediateRoute(route, select: select) { return .handled }
    switch route {
    case .conversation(let sessionID):
      return .navigate { await self.showLinkedSession(sessionID) }
    case .file(let sessionID, let path, let commentID):
      return .navigate { await self.showLinkedFile(path, commentID: commentID, in: sessionID) }
    case .message(let sessionID, let messageID):
      transcriptFocus.focus(messageID, in: sessionID)
      return .navigate { await self.showLinkedSession(sessionID) }
    case .settings(let section):
      guard let openSettings else { return .unhandledSettings }
      openSettings(DeepLinkDestinations.settings(section: section, server: settingsServer))
      return .handled
    case .register(let invite):
      register(invite)
      return .handled
    case .page, .automation, .workflow, .canvas, .extensionPage, .home, .approval: return .handled
    }
  }
}
/// When a scene coming out of the background is a return that reopens its server's streams.
public enum SceneReturn {
  /// Lifecycle events sent by the owning scene delegate.
  public enum Phase: Sendable { case background, inactive, active }
  /// Whether `previous` to `phase` returns a previously active scene from the background.
  public static func isReturn(from previous: Phase, to phase: Phase, hasBeenActive: Bool) -> Bool {
    hasBeenActive && previous == .background && phase != .background
  }
}
#if os(iOS)
  /// Routes links through one scene, including links received before sign-in finishes.
  @MainActor public final class PhoneDeepLinks {
    private let destination: NativeValue<NavTarget?>
    private let switchServer: @MainActor (URL) -> Void
    private var (session, restoringServer): (ServerSession?, URL?) = (nil, nil)
    private var (knownServers, context): ([URL], ViewContext) = ([], ViewContext())
    private var (waiting, consent): (OmnigentDeepLink?, OmnigentDeepLink?) = (nil, nil)
    private var pending: (route: LinkRoute, origin: ServerOrigin)?
    private var (problem, navigation): (String?, Task<Void, Never>?) = (nil, nil)
    /// Each window keeps its own server, navigation and settings actions.
    public init(
      selection: NativeValue<SidebarDestination?>, switchServer: @escaping @MainActor (URL) -> Void
    ) { (destination, self.switchServer) = (selection, switchServer) }
    private var selection: NavTarget? {
      get { destination.value }
      set { destination.value = newValue }
    }
    private var readyServer: URL? { session?.isSignedIn == true ? session?.connectedURL : nil }
    /// Refresh the route as the scene signs in or switches servers.
    public func update(
      session: ServerSession?, restoringServer: URL? = nil, knownServers: [URL],
      in context: NativeViewContext
    ) {
      if self.session !== session { navigation?.cancel() }
      (self.session, self.restoringServer) = (session, restoringServer)
      (self.knownServers, self.context) = (knownServers, context)
      routeWaiting()
      if let server = readyServer, let pending, ServerOrigin(validURL: server) == pending.origin {
        self.pending = nil
        apply(pending.route, server: server)
      }
      presentPrompt()
    }
    /// Returns false for pairing links, which the supervision controller confirms separately.
    @discardableResult public func receive(_ url: URL) -> Bool {
      do {
        _ = try PairingCode(parsing: url.absoluteString)
        return false
      } catch .notAPairingCode {} catch { return false }
      navigation?.cancel()
      (pending, problem, consent) = (nil, nil, nil)
      do {
        waiting = try OmnigentDeepLink(parsing: url.absoluteString)
        routeWaiting()
      } catch { (waiting, problem) = (nil, "This link could not be opened in Omnigent.") }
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
          action: { [weak self] in
            guard let self else { return }
            guard let url = link.origin.url else {
              problem = "\(link.origin.authority) isn’t a server address this app can open."
              presentPrompt()
              return
            }
            move(to: url, then: link.route, origin: link.origin)
          })
        {
          consent = nil
        }
      }
    }
    private func routeWaiting() {
      guard let session, let link = waiting else { return }
      waiting = nil
      switch SceneLinkPlan.plan(
        link, sceneServer: session.targetURL ?? restoringServer, isReady: readyServer != nil,
        knownServers: knownServers)
      {
      case .apply(let route): apply(route, server: session.targetURL ?? link.origin.url)
      case .applyWhenReady(let route): pending = (route, link.origin)
      case .switchServer(let url, let route): move(to: url, then: route, origin: link.origin)
      case .confirm: consent = link
      }
    }
    private func move(to server: URL, then route: LinkRoute, origin: ServerOrigin) {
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
    private func apply(_ route: LinkRoute, server: URL?) {
      // Settings opens for the scene's own server (settingsServer: nil).
      navigation = session?.applyDeepLinkRoute(
        route, server: server, select: { [weak self] in self?.selection = $0 },
        openSettings: context.openSettingsAt)
    }
  }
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
      (self.window, self.serverURL, self.sessionID) = (window, serverURL, sessionID)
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
      (activity.isEligibleForHandoff, activity.isEligibleForSearch) = (false, false)
      activity.targetContentIdentifier = window.uuidString
      var info = ["window": window.uuidString]
      info["server"] = serverURL
      if !restoring { info["session"] = sessionID }
      activity.userInfo = info
      return activity
    }
  }
#endif
#if os(macOS)
  enum DesktopAttention {
    static func event(
      for notification: AttentionNotification, serverURL: URL, sessionTitle: String?
    ) throws(ServerOriginError) -> DesktopNotificationEvent {
      DesktopNotificationEvent(
        kind: notification.kind == .approval
          ? .elicitation : notification.kind == .completed ? .turnFinished : .turnFailed,
        origin: try ServerOrigin(url: serverURL), serverURL: serverURL,
        sessionID: notification.sessionId, title: notification.title ?? sessionTitle ?? "Omnigent",
        body: notification.body)
    }
    @MainActor static var ledger = SupervisionLedger()
    static func deliverPending(
      _ notifications: NotificationsStore, list: SessionListStore, serverURL: URL,
      desktop: DesktopController, source: (any SupervisionDecisionSource)? = nil
    ) async {
      let (taken, failures) = await notifications.takeWithReplyPreviews()
      // Those turn ends still notify, with the default body.
      for failure in failures {
        desktop.onIssue(.supervision("Reply preview not read: \(failure.message)"))
      }
      for notification in taken {
        let title = list.session(notification.sessionId)?.title
        let event: DesktopNotificationEvent
        do {
          event = try Self.event(for: notification, serverURL: serverURL, sessionTitle: title)
        } catch {
          desktop.onIssue(.invalidServerURL(serverURL, error))
          continue
        }
        if notification.kind == .approval, let source, let sessionID = event.sessionID {
          do {
            for actionable in try await actionableEvents(
              for: event, sessionID: sessionID, sessionTitle: title, source: source)
            { await post(actionable, desktop: desktop) }
            continue
          } catch {
            // The plain notification still goes out; only its buttons are lost.
            desktop.onIssue(.supervision("Requests of \(sessionID) not read: \(error.message)"))
          }
        }
        await post(event, desktop: desktop)
      }
    }
    static func actionableEvents(
      for event: DesktopNotificationEvent, sessionID: String, sessionTitle: String?,
      source: any SupervisionDecisionSource
    ) async throws(SupervisionError) -> [DesktopNotificationEvent] {
      let contents = try await SupervisionNotifier.decisions(
        in: sessionID, openSessionID: sessionID, sessionTitle: sessionTitle ?? event.title,
        source: source, isEnabled: { _ in true })
      return contents.filter { ledger.admit($0) }.map { content in
        var actionable = event
        (actionable.title, actionable.body) = (content.title, content.body)
        actionable.actions = NotificationActions(
          categoryIdentifier: content.category.rawValue, identifier: content.identifier,
          context: content.payload.context)
        return actionable
      }
    }
    static func event(hostWentOffline host: HostWentOffline, serverURL: URL)
      throws(ServerOriginError) -> DesktopNotificationEvent
    {
      DesktopNotificationEvent(
        kind: .runnerOffline(runnerID: host.hostID), origin: try ServerOrigin(url: serverURL),
        serverURL: serverURL, sessionID: nil, title: "\(host.name) went offline",
        body: "Sessions on this host pause until it reconnects.")
    }
    static func deliverHostsWentOffline(
      _ connection: ConnectionStore, serverURL: URL, desktop: DesktopController
    ) async {
      for host in connection.notifications?.offlineHosts.take() ?? [] {
        do {
          await post(try event(hostWentOffline: host, serverURL: serverURL), desktop: desktop)
        } catch { desktop.onIssue(.invalidServerURL(serverURL, error)) }
      }
    }
    static func post(_ event: DesktopNotificationEvent, desktop: DesktopController) async {
      do { try await desktop.notifications.post(event) } catch {
        desktop.onIssue(.notificationFailed(error))
      }
    }
  }
  /// Scoped to one mounted server window. Message traffic only rechecks the pending queues.
  @MainActor public final class DesktopAttentionMonitor {
    private let (signIn, permission, pending, offline) = (Watch(), Watch(), Watch(), Watch())
    private struct Queue: Equatable {
      let store: ObjectIdentifier?
      let server: URL?
      let pendingCount: Int
    }
    /// Starts observing the connection and current binding of one workspace.
    public init(
      _ connection: ConnectionStore, serverURL: @escaping @MainActor () -> URL?,
      desktop: DesktopController
    ) {
      signIn.bind(
        { connection.isSignedIn },
        update: { if $0 { SupervisionConnections.shared.register(connection) } })
      permission.bind(
        {
          let auth = desktop.notifications.authorization
          return Queue(
            store: connection.notifications.map(ObjectIdentifier.init), server: nil,
            pendingCount: auth == .authorized || auth == .provisional ? 1 : 0)
        }, update: { connection.notifications?.setAllowed($0.pendingCount != 0) })
      Self.observeQueue(
        pending, connection: connection, serverURL: serverURL, count: { $0?.pending.count ?? 0 },
        deliver: {
          await DesktopAttention.deliverPending(
            $0, list: connection.sessionList, serverURL: $1, desktop: desktop, source: connection)
        })
      Self.observeQueue(
        offline, connection: connection, serverURL: serverURL,
        count: { $0?.offlineHosts.pending.count ?? 0 },
        deliver: { _, server in
          await DesktopAttention.deliverHostsWentOffline(
            connection, serverURL: server, desktop: desktop)
        })
    }
    private static func observeQueue(
      _ observation: Watch, connection: ConnectionStore, serverURL: @escaping @MainActor () -> URL?,
      count: @escaping @MainActor (NotificationsStore?) -> Int,
      deliver: @escaping @MainActor (NotificationsStore, URL) async -> Void
    ) {
      observation.bind(
        {
          Queue(
            store: connection.notifications.map(ObjectIdentifier.init), server: serverURL(),
            pendingCount: count(connection.notifications))
        },
        update: { queue in
          guard queue.pendingCount > 0, let server = queue.server,
            let notifications = connection.notifications
          else { return }
          Task { await deliver(notifications, server) }
        })
    }
    /// Stops receiving changes when the window disconnects.
    public func stop() { cancelAll(signIn, permission, pending, offline) }
  }
  /// Approve, Deny and Reply from the Mac's notifications.
  public enum DesktopSupervision {
    /// Registers the categories and handles their actions.
    public static func install(
      on desktop: DesktopController, connections: SupervisionConnections = .shared
    ) {
      registerCategories(on: desktop, isAvailable: DesktopNotificationCenter.isAvailable)
      desktop.notifications.onAction = {
        await perform($0, desktop: desktop, connections: connections)
      }
    }
    static func registerCategories(on desktop: DesktopController, isAvailable: Bool) {
      guard isAvailable else { return }
      do { try desktop.notifications.setCategories(SupervisionNotificationCategories.all) } catch {
        desktop.onIssue(.notificationFailed(error))
      }
    }
    static func perform(
      _ response: NotificationActionResponse, desktop: DesktopController,
      connections: SupervisionConnections
    ) async {
      await perform(
        response, desktop: desktop, connections: connections, evaluate: askTheDeviceOwner)
    }
    static func perform(
      _ response: NotificationActionResponse, desktop: DesktopController,
      connections: SupervisionConnections, evaluate: () async throws -> Bool
    ) async {
      let payload: SupervisionPayload
      do { payload = try SupervisionPayload(context: response.context) } catch {
        desktop.onIssue(.supervision("Ignored a notification action: \(error.message)"))
        return
      }
      guard let action = SupervisionAction(rawValue: response.actionIdentifier) else {
        desktop.onIssue(.supervision("Unknown notification action \(response.actionIdentifier)"))
        return
      }
      do throws(SupervisionError) {
        if action == .approve { try await authenticate(evaluate: evaluate) }
        guard let connection = connections.connection(for: payload.serverURL) else {
          throw .notConnected
        }
        try await SupervisionActionRouter.perform(
          action, text: response.text, payload: payload, source: connection)
      } catch {
        desktop.onIssue(.supervision("A notification action did not run: \(error.message)"))
        let serverURL = response.activation.serverURL
        let origin: ServerOrigin
        do { origin = try ServerOrigin(url: serverURL) } catch {
          desktop.onIssue(.invalidServerURL(serverURL, error))
          return
        }
        let sessionID: String? =
          if case .conversation(let id) = response.activation.route { id } else { nil }
        await DesktopAttention.post(
          DesktopNotificationEvent(
            kind: .elicitation, origin: origin, serverURL: serverURL, sessionID: sessionID,
            title: "Omnigent", body: error.message), desktop: desktop)
      }
    }
    static func authenticate(evaluate: () async throws -> Bool) async throws(SupervisionError) {
      guard (try? await evaluate()) == true else { throw .authenticationFailed }
    }
    // coverage:off shows the system's Touch ID prompt; VM flow backlog: approve from a notification
    private static func askTheDeviceOwner() async throws -> Bool {
      try await LAContext().evaluatePolicy(
        .deviceOwnerAuthentication, localizedReason: "approve a request from a notification")
    }  // coverage:on
  }
  /// The menu bar extra's sessions, across every open server window.
  @Observable public final class MenuBarSessions: MenuBarSessionSource {
    private var windows: [UUID: (serverURL: URL, connection: ConnectionStore)] = [:]
    /// Creates an empty source.
    public init() {}
    /// Starts listing `connection`'s sessions for the window `instance`.
    public func register(_ connection: ConnectionStore, serverURL: URL, instance: UUID) {
      windows[instance] = (serverURL, connection)
    }
    /// Stops listing the window `instance`.
    public func unregister(_ instance: UUID) { windows[instance] = nil }
    /// Sessions that need the user.
    public var sessionsNeedingAttention: [AttentionSession] {
      var (seen, rows): (Set<String>, [AttentionSession]) = ([], [])
      for (serverURL, connection) in windows.values {
        let list = connection.sessionList
        for summary in list.sessionsByID.values {
          // An archived session is listed only for a pending decision, as the totals count it.
          let reason: AttentionSession.Reason? =
            switch list.attention(of: summary.id).state {
            case .needsYou: .awaitingInput
            case .failed: .failed
            case .unread: .unread(count: 1)
            case .working, .idle: nil
            }
          guard let reason, !summary.isArchived || reason == .awaitingInput,
            seen.insert("\(serverURL.absoluteString)#\(summary.id)").inserted
          else { continue }
          rows.append(
            AttentionSession(
              id: summary.id, title: summary.title, serverURL: serverURL, reason: reason,
              updatedAt: summary.updatedAt.unixDate))
        }
      }
      let rank: (AttentionSession.Reason) -> Int = {
        $0 == .awaitingInput ? 0 : $0 == .failed ? 1 : 2
      }
      return rows.sorted {
        let (left, right) = (rank($0.reason), rank($1.reason))
        return left == right ? $0.updatedAt > $1.updatedAt : left < right
      }
    }
    /// Sessions needing the user across servers (deduped per server), matching the Dock badge.
    public var unreadCount: Int {
      Dictionary(
        windows.values.map {
          ($0.serverURL, Int($0.connection.sessionList.attentionTotals.sessionsNeedingYou))
        }, uniquingKeysWith: { _, latest in latest }
      ).values.reduce(0, +)
    }
  }
  /// Keeps one window registered for the duration of its current server binding.
  @MainActor public final class MenuBarSessionRegistration {
    private let menuBar: MenuBarSessions
    private let instance: UUID
    private let observation = Watch()
    /// Registers the connection while the window is bound and signed in.
    public init(
      _ connection: ConnectionStore, serverURL: @escaping @MainActor () -> URL?, instance: UUID,
      in menuBar: MenuBarSessions
    ) {
      (self.menuBar, self.instance) = (menuBar, instance)
      observation.bind(serverURL) { server in
        if let server {
          menuBar.register(connection, serverURL: server, instance: instance)
        } else {
          menuBar.unregister(instance)
        }
      }
    }
    /// Stops listing sessions immediately when the window closes.
    public func stop() {
      observation.cancel()
      menuBar.unregister(instance)
    }
    isolated deinit { stop() }
  }
#endif
