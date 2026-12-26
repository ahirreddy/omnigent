public import Foundation
public import Observation
import OmnigentCoreFFI
public import OmnigentPlatform
public import OmnigentStores
public import OmnigentUIComponents

#if os(macOS)
  public import AppKit
#else
  import OmnigentAuthUI
  import OmnigentTerminalUI
  public import UIKit
#endif
/// Settings > Servers: the server settings of each signed-in server, with a server picker.
public struct ServerSettingsContainer {
  private let connections: @MainActor () -> [ConnectionStore]
  private let opener: ExternalURLOpener
  private let openSession: (@MainActor (URL, String) -> Void)?
  private let navigator: SettingsNavigator
  private let leadingSections: NativeView?
  var pushPane: (@MainActor (ServerSettingsPane) -> Void)?
  @Observable fileprivate final class Fields {
    var selected: String?
    var pane: ServerSettingsPane?
    var openFailure: String?
    var reload = 0
    @ObservationIgnored var stores: [SettingsSearchAccount: ServerSettingsStore] = [:]
  }
  private var fields = Fields()
  /// Creates the settings.
  public init(
    connections: @escaping @MainActor () -> [ConnectionStore] = {
      SupervisionConnections.shared.connections
    }, opener: ExternalURLOpener = .system, navigator: SettingsNavigator = SettingsNavigator(),
    openSession: (@MainActor (URL, String) -> Void)? = nil, leadingSections: NativeView? = nil
  ) {
    (self.connections, self.opener, self.navigator) = (connections, opener, navigator)
    (self.openSession, self.leadingSections) = (openSession, leadingSections)
  }
  /// Uses the embedded web SPA for server management panes by default (opt out via `OmnigentNativeServerSettings`).
  public static var usesEmbeddedWebSettings: Bool {
    !UserDefaults.standard.bool(forKey: "OmnigentNativeServerSettings")
      && ProcessInfo.processInfo.environment["OMNIGENT_NATIVE_SERVER_SETTINGS"] != "1"
  }
  static func embeddedWebPath(for pane: ServerSettingsPane, focus: HarnessSettingsFocus? = nil)
    -> String?
  {
    switch pane {
    case .harnesses:
      var path = "/settings/harnesses"
      if let harness = focus?.harness, !harness.isEmpty {
        let encoded = harness.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? harness
        path += "/\(encoded)"
      }
      if let host = focus?.hostID, !host.isEmpty {
        let encoded = host.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? host
        path += "?host=\(encoded)"
      }
      return path
    case .customAgents: return "/settings/custom-agents"
    case .mcp: return "/settings/mcp"
    case .integrations: return "/settings/integrations"
    case .importSessions: return "/settings/import"
    case .adminGeneral: return "/settings/admin"
    case .members: return "/settings/members"
    case .policies: return "/settings/policies"
    case .sharing: return "/settings/sharing"
    case .archived: return "/settings/archived"
    case .account, .sessions, .advisor, .git: return nil
    }
  }
  /// The selected server and its panes share the same stores while the page is mounted.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let view = Mounted(frame: .zero)
    update(view, in: context)
    return view
  }
  /// Updates the server panes while preserving edits to the mounted fields.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    guard let view = view as? Mounted else { return }
    var source = self
    source.fields = view.fields
    view.show(source, in: context)
  }
  private final class Mounted: NativeSlot {
    let (fields, changes) = (Fields(), Watch())
    var account: SettingsSearchAccount?
    var source: ServerSettingsView?
    var pane: ServerSettingsPane?
    weak var detail: NativeView?
    func show(_ container: ServerSettingsContainer, in context: ViewContext) {
      changes.observe { [weak self] in
        guard let self else { return }
        let (servers, fields, navigator) = (
          container.connections(), container.fields, container.navigator
        )
        _ = fields.reload
        let ids = servers.compactMap(\.supervisedServerURL)
        if let request = navigator.takeServerRequest() {
          if let match = ServerSettingsContainer.server(request.url, in: ids),
            fields.selected != match
          {
            fields.selected = match
          }
          fields.pane = request.pane
        }
        if fields.selected.map(ids.contains) != true {
          let next =
            ServerSettingsContainer.server(navigator.settingsServerURL, in: ids) ?? ids.first
          if fields.selected != next { fields.selected = next }
        }
        let accounts = Set(servers.compactMap(SettingsSearchAccount.init))
        fields.stores = fields.stores.filter { accounts.contains($0.key) }
        let connection = servers.first { $0.supervisedServerURL == fields.selected }
        let account = SettingsSearchAccount(connection)
        if let account {
          if fields.stores[account] == nil { fields.stores[account] = connection?.serverSettings() }
          if navigator.settingsServerURL != account.serverURL {
            navigator.settingsServerURL = account.serverURL
          }
        }
        let store = account.flatMap { fields.stores[$0] }
        if let account, let info = store?.info.value {
          navigator.recordServerPanes(ServerSettingsAdapter.panes(info), for: account)
        }
        let webHost: EmbeddedWebPagesHost? =
          if ServerSettingsContainer.usesEmbeddedWebSettings, let connection,
            connection.isSignedIn, !connection.isOffline, !isPairedSession(connection)
          {
            SupervisionConnections.shared.webPages(for: connection)
          } else { nil }
        if let webHost, webHost.availability == .idle { webHost.ensureStarted() }
        let webReady: Bool =
          if let webHost {
            if case .ready = webHost.availability { true } else { false }
          } else { false }
        var state = ServerSettingsAdapter.state(
          store, servers: servers.map(ServerSettingsContainer.choice),
          projects: connection?.sessionList.projects ?? [],
          advisor: connection?.pages?.feeds.advisor)
        if let failure = fields.openFailure { state.errorMessage = failure }
        let selected = NativeValue.constant(fields)
        let config = ServerSettingsView(
          state: state, selectedServer: selected.selected, selectedPane: selected.pane,
          actions: store.map {
            let open: IDAction? = container.openSession.flatMap { open in
              fields.selected.flatMap(URL.init(string:)).map { url in { open(url, $0) } }
            }
            return ServerSettingsWiring(
              store: $0, connection: connection, openSession: open,
              openWebSettings: container.openWebSettings, signOut: container.signOut
            ).actions()
          } ?? ServerSettingsActions(), leadingSections: container.leadingSections,
          pushPane: container.pushPane, hostedRevision: webReady ? 1 : 0,
          hostedPane: { pane in
            guard let connection else { return nil }
            if webReady, let webHost, let account,
              let path = ServerSettingsContainer.embeddedWebPath(
                for: pane, focus: pane == .harnesses ? navigator.takeHarnessFocus() : nil)
            {
              let selectedURL = fields.selected.flatMap(URL.init(string:))
              let routes = EmbeddedWebRoutes(
                openDestination: { _ in },
                syncDestination: { _ in },
                syncProjectByName: { _ in },
                openLinkedSession: { sessionID in
                  #if os(macOS)
                    navigator.close()
                  #endif
                  if let selectedURL { container.openSession?(selectedURL, sessionID) }
                },
                openLinkedFile: { _, _, sessionID in
                  #if os(macOS)
                    navigator.close()
                  #endif
                  if let selectedURL { container.openSession?(selectedURL, sessionID) }
                },
                openLinkedMessage: { sessionID, _ in
                  #if os(macOS)
                    navigator.close()
                  #endif
                  if let selectedURL { container.openSession?(selectedURL, sessionID) }
                },
                openSettings: { section in
                  if let section, let next = DeepLinkDestinations.serverPane(section) {
                    fields.pane = next
                  }
                },
                openApproval: { _ in },
                openExternalURL: { url in Task { _ = await container.opener.open(url) } },
                openNewSession: { _ in
                  #if os(macOS)
                    navigator.close()
                  #endif
                },
                onSignOut: { container.signOut(connection) },
                syncSettingsSection: { section in
                  if let next = DeepLinkDestinations.serverPane(section), fields.pane != next {
                    fields.pane = next
                  }
                })
              return EmbeddedWebPage(
                host: webHost, title: pane.title, path: path,
                slotKey: "settings:\(account.serverURL)", forceNavigation: true,
                allowsSettingsNavigation: true, routes: routes
              ).makeView(in: context)
            }
            switch pane {
            case .harnesses:
              return HarnessesSettingsView(connection: connection, navigator: navigator).makeView(
                in: context)
            case .customAgents:
              return ObservedContent(
                reading: {
                  let info = store?.info.value
                  return [info?.agentDetail == true, info?.agentConfigEdit == true]
                },
                render: { (flags: [Bool]) in
                  CustomAgentsSettingsView(
                    connection: connection, isSupported: flags[0], canEdit: flags[0] && flags[1]
                  ).makeView(in: context)
                })
            default: return nil
            }
          })
        if let content, self.account == account {
          config.update(content, in: context)
        } else {
          (self.account, content) = (account, config.makeView(in: context))
        }
        source = config
        if let detail, let pane { config.updatePane(pane, view: detail, in: context) }
      }
    }
  }
  static func pushed(_ pane: ServerSettingsPane, from root: NativeView, in context: ViewContext)
    -> NativeView?
  {
    guard let root = root as? Mounted, let source = root.source else { return nil }
    let detail = source.makePane(pane, in: context)
    (root.pane, root.detail) = (pane, detail)
    return detail
  }
  private static func choice(_ connection: ConnectionStore) -> ServerChoice {
    let url = connection.supervisedServerURL ?? ""
    let name =
      connection.connectedServer?.serverName ?? URL(string: url)?.host(percentEncoded: false) ?? url
    return ServerChoice(id: url, name: name, url: url)
  }
  static func server(_ url: String?, in ids: [String]) -> String? {
    guard let url else { return nil }
    let key = ServerChoice.normalizedID(url)
    return ids.first { ServerChoice.normalizedID($0) == key }
  }
  private func signOut(_ connection: ConnectionStore) {
    if disconnectPairedSession(connection) {
      fields.reload += 1
      return
    }
    if let url = connection.supervisedServerURL {
      RememberedAccounts(defaults: .standard).forget(url)
    }
    Task {
      await connection.signOut()
      fields.reload += 1
    }
  }
  private func openWebSettings(_ pane: ServerSettingsPane) {
    guard let selected = fields.selected, var url = URL(string: selected) else { return }
    url.append(path: "settings/\(pane == .mcp ? "mcp" : "integrations")")
    Task {
      fields.openFailure = await opener.open(url) ? nil : "Could not open \(url.absoluteString)."
    }
  }
  private static func searchConnection(_ choices: [ConnectionStore], navigator: SettingsNavigator)
    -> ConnectionStore?
  {
    let signedIn = choices.filter(\.isSignedIn)
    return signedIn.first { $0.connectedServer?.baseUrl == navigator.settingsServerURL }
      ?? signedIn.first
  }
  /// The selected signed-in server a search result opens.
  public static func searchServerURL(
    navigator: SettingsNavigator,
    connections: [ConnectionStore] = SupervisionConnections.shared.connections
  ) -> String? { searchConnection(connections, navigator: navigator)?.connectedServer?.baseUrl }
  /// The selected account's panes, with universally available panes while its read is pending.
  public static func searchablePanes(
    navigator: SettingsNavigator,
    connections: [ConnectionStore] = SupervisionConnections.shared.connections
  ) -> [ServerSettingsPane] {
    guard let account = SettingsSearchAccount(searchConnection(connections, navigator: navigator))
    else { return [] }
    return account == navigator.indexedSettingsAccount
      ? navigator.serverPanes : ServerSettingsAdapter.panes(nil)
  }
  /// Reads the selected account's capabilities and permissions when a new Settings search begins.
  public static func loadSearchPanes(
    navigator: SettingsNavigator,
    connections: [ConnectionStore] = SupervisionConnections.shared.connections
  ) async {
    let selected = searchConnection(connections, navigator: navigator)
    guard let account = SettingsSearchAccount(selected), let store = selected?.serverSettings()
    else { return }
    await store.loadInfo()
    guard !Task.isCancelled, let info = store.info.value,
      SettingsSearchAccount(searchConnection(connections, navigator: navigator)) == account
    else { return }
    navigator.recordServerPanes(ServerSettingsAdapter.panes(info), for: account)
  }
}
struct SettingsSearchAccount: Hashable {
  let serverURL: String
  private let accountID: String
  private let connectionID: ObjectIdentifier
  init?(_ connection: ConnectionStore?) {
    guard let connection, let server = connection.connectedServer else { return nil }
    (serverURL, accountID) = (server.baseUrl, server.accountId)
    connectionID = ObjectIdentifier(connection)
  }
}
struct ServerSettingsWiring {
  let store: ServerSettingsStore
  let connection: ConnectionStore?
  let openSession: IDAction?
  let openWebSettings: @MainActor (ServerSettingsPane) -> Void
  let signOut: @MainActor (ConnectionStore) -> Void
  func actions() -> ServerSettingsActions {
    let info = store.info.value
    var act = ServerSettingsActions()
    (act.load, act.openInBrowser) = (asyncAction(load), openWebSettings)
    act.changePassword = store.changePassword(current:new:)
    act.saveTitleInstructions = store.saveTitleInstructions
    act.loadServer = asyncAction {
      if store.info.value == nil, !store.info.isLoading { await store.loadInfo() }
    }
    act.connectMCP = { await store.connectMCPService($0.id, token: $1) }
    act.disconnectMCP = asyncAction { await store.disconnectMCPService($0.id) }
    act.disconnectProvider = asyncAction { await store.disconnectProvider($0.id) }
    act.resetPassword = { await store.resetPassword($0.id) }
    act.removeMember = asyncAction { await store.removeMember($0.id) }
    act.testMCP = { service in
      do throws(CoreError) {
        let tools = try await store.testMCPService(service.id)
        return tools.isEmpty
          ? "Connected; no tools listed." : "Tools: \(tools.joined(separator: ", "))"
      } catch { return "Test failed: \(error.message)" }
    }
    act.importSessions = {
      await store.importSessions(hostID: $0, source: $1, limit: UInt32(clamping: $2), sessionID: $3)
        .map(ServerSettingsAdapter.importSummary)
    }
    if info?.accountsEnabled == true { act.invite = store.invite(isAdmin:) }
    act.setPolicyEnabled = asyncAction { await store.setPolicyEnabled($0.id, $1) }
    act.deletePolicy = asyncAction { await store.deletePolicy($0.id) }
    act.changeSharing = asyncAction { await store.updateSharing(ServerSettingsAdapter.update($0)) }
    act.addPolicy = { template, name, values in
      guard let entry = store.policyRegistry.value?.first(where: { $0.handler == template.id })
      else { return false }
      return await store.addPolicy(entry, name: name, values: values)
    }
    (act.unarchive, act.delete) = (asyncAction(store.unarchive), asyncAction(store.delete))
    act.discoverArchivedProjects = store.discoverArchivedProjects
    act.loadMoreArchived = asyncAction(store.loadMoreArchived)
    (act.advisor, act.openSession) = (AdvisorMapping.actions(advisor), openSession)
    act.selectArchiveProject = asyncAction { choice in
      await store.selectArchiveProject(
        choice.map {
          OmnigentCoreFFI.ProjectSummary(
            id: $0.id.hasPrefix("label:") ? nil : $0.id, name: $0.title, icon: nil)
        })
    }
    if let connection, info?.adminView == true {
      act.setAdminView = asyncAction {
        await connection.setAdminView($0)
        await store.loadInfo()
      }
    }
    if let connection, info?.hasLoginSession ?? false { act.signOut = { signOut(connection) } }
    return act
  }
  private var advisor: AdvisorStore? { connection?.pages?.feeds.advisor }
  func load(_ pane: ServerSettingsPane) async {
    if store.info.value == nil { await store.loadInfo() }
    switch pane {
    case .mcp: await store.loadMCPServices()
    case .integrations: await store.loadConnections(store.info.value?.connections ?? [])
    case .importSessions: await store.loadImportHosts()
    case .members: await store.loadMembers()
    case .policies:
      await store.loadPolicies()
      await store.loadPolicyRegistry()
    case .archived: await store.loadArchived()
    case .sessions: await store.loadTitleInstructions()
    case .sharing, .adminGeneral, .advisor:
      if pane != .advisor { await store.loadSharing() }
      if pane != .sharing {
        await AdvisorMapping.load(advisor, info: store.info.value, admin: pane == .adminGeneral)
      }
    default: break
    }
  }
}
/// A place in Settings: a tab (a category of the Mac's page), or one server's settings pane.
public enum SettingsDestination: Hashable, Sendable {
  case tab(String)
  case server(url: String?, pane: ServerSettingsPane?)
  case harness(url: String?, focus: HarnessSettingsFocus)
  case search
}
/// The host and harness the Harnesses pane opens to.
public struct HarnessSettingsFocus: Hashable, Sendable {
  /// The harness whose details open; `nil` shows the harness list.
  public let harness: String?
  /// The host shown; `nil` keeps the pane's.
  public let hostID: String?
  let id: UUID
  /// Creates a focus.
  public init(harness: String?, hostID: String?) {
    (self.harness, self.hostID, id) = (harness, hostID, UUID())
  }
}
/// A server and pane the Servers tab shows next.
public struct ServerSettingsRequest: Hashable, Sendable {
  /// The server, or `nil` for the first one.
  public let url: String?
  /// The pane, or `nil` for the first one.
  public let pane: ServerSettingsPane?
  let id = UUID()
}
/// Which Settings tab shows, and the server pane to show next.
@MainActor @Observable public final class SettingsNavigator {
  /// General (the built-in tab's title).
  public static let generalTab = "General"
  /// Appearance.
  public static let appearanceTab = "Appearance"
  /// Terminal.
  public static let terminalTab = "Terminal"
  static let notificationsTab = "Notifications"
  /// Each signed-in server's settings.
  public static let serversTab = "Servers"
  /// The shown tab's id.
  public var tab = SettingsNavigator.generalTab
  private(set) var serverRequest: ServerSettingsRequest?
  private(set) var harnessFocus: HarnessSettingsFocus?
  /// Whether a Mac window shows its Settings page over its content.
  public private(set) var isPresented = false
  /// Settings search takes the keyboard; its field clears this once it has.
  public var focusesSearch = false
  /// The panes the shown server's settings offer, once they have shown.
  public private(set) var serverPanes: [ServerSettingsPane] = []
  var settingsServerURL: String?
  var indexedSettingsAccount: SettingsSearchAccount?
  func recordServerPanes(_ panes: [ServerSettingsPane], for account: SettingsSearchAccount) {
    (settingsServerURL, indexedSettingsAccount) = (account.serverURL, account)
    if serverPanes != panes { serverPanes = panes }
  }
  /// Creates a navigator on General.
  public init() {}
  /// Moves Settings to `destination`; the caller shows it.
  public func show(_ destination: SettingsDestination) {
    switch destination {
    case .tab(let id): select(id)
    case .server(let url, let pane):
      select(Self.serversTab)
      serverRequest = ServerSettingsRequest(url: url, pane: pane)
    case .harness(let url, let focus):
      select(Self.serversTab)
      (serverRequest, harnessFocus) = (ServerSettingsRequest(url: url, pane: .harnesses), focus)
    case .search: focusesSearch = true
    }
  }
  func focusHarness(_ focus: HarnessSettingsFocus) { harnessFocus = focus }
  func takeHarnessFocus() -> HarnessSettingsFocus? {
    defer { harnessFocus = nil }
    return harnessFocus
  }
  /// Takes the pending server request, clearing it.
  public func takeServerRequest() -> ServerSettingsRequest? {
    defer { serverRequest = nil }
    return serverRequest
  }
  private func select(_ id: String) { if tab != id { tab = id } }
}
/// Opens Settings at a destination. The app sets it where it has Settings to show.
public struct OpenSettingsDestinationAction {
  private let open: @MainActor (SettingsDestination) -> Void
  /// Creates the action.
  public init(_ open: @escaping @MainActor (SettingsDestination) -> Void) { self.open = open }
  /// Opens Settings at `destination`.
  @MainActor public func callAsFunction(_ destination: SettingsDestination) { open(destination) }
}
extension NativeViewContext {
  /// Opens Settings at a destination; `nil` where there is no Settings to show.
  public var openSettingsAt: OpenSettingsDestinationAction? {
    get { self[OpenSettingsAt.self] }
    set { self[OpenSettingsAt.self] = newValue }
  }
  private enum OpenSettingsAt: NativeContextKey {
    static let defaultValue: OpenSettingsDestinationAction? = nil
  }
}
enum PhoneSettingsPage: String, Hashable, CaseIterable, Identifiable {
  case general, appearance, notifications, terminal
  var id: Self { self }
  var title: String { rawValue.capitalized }
  init?(tab: String) {
    guard let match = Self.allCases.first(where: { $0.title == tab }) else { return nil }
    self = match
  }
  var systemImage: String {
    switch self {
    case .general: "gearshape"
    case .appearance: "paintpalette"
    case .notifications: "bell.badge"
    case .terminal: "apple.terminal"
    }
  }
}
struct PhoneSettingsRoute: Equatable {
  enum Page: Equatable {
    case app(PhoneSettingsPage)
    case server(ServerSettingsPane)
    init?(launchName name: String) {
      if let page = PhoneSettingsPage(rawValue: name) {
        self = .app(page)
      } else if let pane = ServerSettingsPane(rawValue: name) {
        self = .server(pane)
      } else {
        return nil
      }
    }
  }
  let serverURL: String?
  let page: Page?
  init(_ destination: SettingsDestination, sceneServer: String?) {
    switch destination {
    case .tab(let id):
      serverURL = sceneServer
      page = PhoneSettingsPage(tab: id).flatMap { $0 == .general ? nil : .app($0) }
    case .server(let url, let pane): (serverURL, page) = (url ?? sceneServer, pane.map(Page.server))
    case .harness(let url, _): (serverURL, page) = (url ?? sceneServer, .server(.harnesses))
    case .search: (serverURL, page) = (sceneServer, nil)
    }
  }
}
@MainActor @Observable final class PhoneSettingsRouter {
  var isPresented = false
  var path: [PhoneSettingsRoute.Page] = []
  var searchQuery = ""
  var isSearching = false
  let navigator = SettingsNavigator()
  @ObservationIgnored var sceneServer: @MainActor () -> String? = { nil }
  @ObservationIgnored private(set) var openAt: OpenSettingsDestinationAction?
  @ObservationIgnored let screen = SettingsScreenPresenter()
  @ObservationIgnored let appearance = AppearanceSettingsPresenter()
  @ObservationIgnored let notifications = NotificationSettingsPresenter()
  @ObservationIgnored private var pendingPage: PhoneSettingsRoute.Page?
  init() {
    openAt = OpenSettingsDestinationAction { [weak self] in self?.open($0) }
    screen.open = { [weak self] in self?.open(.tab(SettingsNavigator.generalTab)) }
    appearance.open = { [weak self] in self?.open(.tab(SettingsNavigator.appearanceTab)) }
    notifications.open = { [weak self] in self?.open(.tab(SettingsNavigator.notificationsTab)) }
  }
  func open(_ destination: SettingsDestination) {
    let route = PhoneSettingsRoute(destination, sceneServer: sceneServer())
    show(route.page, server: route.serverURL)
    if case .harness(_, let focus) = destination { navigator.focusHarness(focus) }
    if case .search = destination { isSearching = true }
  }
  func show(_ page: PhoneSettingsRoute.Page?, server: String?) {
    navigator.show(.server(url: server, pane: nil))
    if isPresented {
      path = page.map { [$0] } ?? []
    } else {
      // Push once the root list is on screen (`screenAppeared()`).
      (path, pendingPage, isPresented) = ([], page, true)
    }
  }
  func screenAppeared() { if let page = pendingPage { (pendingPage, path) = (nil, [page]) } }
}
#if os(macOS)
  private func isPairedSession(_ connection: ConnectionStore) -> Bool { false }
  private func disconnectPairedSession(_ connection: ConnectionStore) -> Bool { false }
  extension SettingsNavigator {
    /// Shows the window's Settings page, at `destination` or where it last was.
    public func open(_ destination: SettingsDestination? = nil) {
      if let destination { show(destination) }
      if !isPresented { isPresented = true }
    }
    /// Goes back to the window's content.
    public func close() { if isPresented { isPresented = false } }
  }
  extension OpenSettingsDestinationAction {
    /// Shows a window's Settings page at the destination.
    @MainActor public static func settingsPage(_ navigator: SettingsNavigator) -> Self {
      Self { navigator.open($0) }
    }
  }
  /// Covers a workspace with its Settings page, retaining its tabs, scroll offsets and drafts.
  public final class SettingsPageHost: NativeLayoutView {
    private let navigator: SettingsNavigator
    private let (screen, appearancePresenter, takeover, presentation, navigation) = (
      SettingsScreenPresenter(), AppearanceSettingsPresenter(), SettingsWindowTakeover(), Watch(),
      Watch()
    )
    private var (content, displayedPage, context): (NSView?, NSView?, ViewContext) = (
      nil, nil, .init()
    )
    private let makePage: @MainActor (ViewContext) -> NSView
    private let updatePage: @MainActor (NSView, ViewContext) -> Void
    /// Builds the page only when Settings opens. The host keeps the workspace mounted underneath.
    public init(
      navigator: SettingsNavigator, page: @escaping @MainActor (NativeViewContext) -> NSView,
      update: @escaping @MainActor (NSView, NativeViewContext) -> Void = { _, _ in }
    ) {
      (self.navigator, makePage, updatePage) = (navigator, page, update)
      super.init(frame: .zero)
      screen.open = { navigator.open() }
      appearancePresenter.open = { navigator.open(.tab(SettingsNavigator.appearanceTab)) }
    }
    /// Supplies the window's gear, Appearance command and direct Settings links.
    public func configure(_ context: inout NativeViewContext) {
      context.openSettingsAt = .settingsPage(navigator)
      context.openSettingsPage = OpenSettingsScreenAction(presenter: screen)
      context.openAppearanceSettings = OpenAppearanceSettingsAction(presenter: appearancePresenter)
    }
    /// Mounts a workspace or refreshes its current Settings page after appearance changes.
    public func show(_ view: NSView, in context: NativeViewContext = .init()) {
      self.context = context
      guard content !== view else {
        if let displayedPage { updatePage(displayedPage, context) }
        return
      }
      content?.removeFromSuperview()
      (content, view.isHidden) = (view, displayedPage != nil)
      insert(view, below: displayedPage)
      presentation.bind(
        { [navigator] in navigator.isPresented },
        update: { [weak self] shown in
          guard let self, shown != (displayedPage != nil) else { return }
          content?.isHidden = shown
          if shown {
            addSubview(takeover)
            let page = makePage(context)
            displayedPage = page
            addSubview(page)
          } else {
            displayedPage?.removeFromSuperview()
            displayedPage = nil
            takeover.removeFromSuperview()
          }
          setAccessibleElements([shown ? displayedPage : content].compactMap { $0 })
          requestLayout()
        })
    }
    /// A shortcut or deep link changing the underlying page leaves Settings.
    public func leaveOnNavigation<Place: Equatable>(_ read: @escaping @MainActor () -> Place) {
      var previous = read()
      navigation.bind(read) { [navigator] current in
        if current != previous { navigator.close() }
        previous = current
      }
    }
    public override func arrange(in rect: CGRect) {
      content?.place(in: rect)
      displayedPage?.place(in: rect)
    }
  }
  final class SettingsWindowTakeover: NSView {
    static let title = "Settings"
    private weak var covered: NSWindow?
    private weak var previousResponder: NSResponder?
    private var (coveredTitle, coveredSubtitle, hiddenToolbars, observations):
      (String, String, [(toolbar: NSToolbar, autosaves: Bool)], [NSKeyValueObservation]) = (
        "", "", [], []
      )
    override func viewWillMove(toWindow newWindow: NSWindow?) {
      if covered !== newWindow { handBack() }
      super.viewWillMove(toWindow: newWindow)
    }
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      // `NSView.window` is `unowned(unsafe)`; it is read while AppKit attaches the view.
      guard let window = unsafe self.window, covered == nil else { return }
      (covered, previousResponder) = (window, window.firstResponder)
      window.makeFirstResponder(nil)
      (coveredTitle, coveredSubtitle) = (window.title, window.subtitle)
      keepTitle(of: window)
      hideToolbar(of: window)
      // The covered content still names the window and swaps its toolbar as it changes.
      let keepTitle: @Sendable (NSWindow, NSKeyValueObservedChange<String>) -> Void = {
        [weak self] window, _ in MainActor.assumeIsolated { self?.keepTitle(of: window) }
      }
      observations = [
        window.observe(\.title, changeHandler: keepTitle),
        window.observe(\.subtitle, changeHandler: keepTitle),
        window.observe(\.toolbar) { [weak self] window, _ in
          MainActor.assumeIsolated { self?.hideToolbar(of: window) }
        },
      ]
    }
    private func keepTitle(of window: NSWindow) {
      if window.title != Self.title { (coveredTitle, window.title) = (window.title, Self.title) }
      if !window.subtitle.isEmpty { (coveredSubtitle, window.subtitle) = (window.subtitle, "") }
    }
    private func hideToolbar(of window: NSWindow) {
      guard let toolbar = window.toolbar, toolbar.isVisible else { return }
      hiddenToolbars.append((toolbar, toolbar.autosavesConfiguration))
      (toolbar.autosavesConfiguration, toolbar.isVisible) = (false, false)
    }
    func handBack() {
      observations = []
      guard let window = covered else { return }
      (covered, window.title, window.subtitle) = (nil, coveredTitle, coveredSubtitle)
      for (toolbar, autosaves) in hiddenToolbars {
        (toolbar.isVisible, toolbar.autosavesConfiguration) = (true, autosaves)
      }
      hiddenToolbars = []
      guard let view = previousResponder as? NSView, unsafe view.window === window else { return }
      window.makeFirstResponder(view)
    }
  }
#else
  private func isPairedSession(_ connection: ConnectionStore) -> Bool {
    PhoneRelayPairingController.shared.isPairedSession(connection)
  }
  private func disconnectPairedSession(_ connection: ConnectionStore) -> Bool {
    PhoneRelayPairingController.shared.disconnectPairedSession(connection)
  }
  final class PhoneSettingsHost {
    private let supervision: PhoneSupervision
    @NativeValue private var selection: NavTarget?
    private let (router, observation) = (PhoneSettingsRouter(), Watch())
    private var (connection, sheet, context): (ConnectionStore?, NativeSheet?, ViewContext) = (
      nil, nil, .init()
    )
    #if DEBUG
      private var lastServer: String?
      private lazy var hooks = PerformanceHooks(
        Self.perfPages.map { "settings.\($0)" },
        action: { [weak self] hook in
          self?.openPage(
            named: String(hook.dropFirst("settings.".count)),
            server: self?.connection?.supervisedServerURL)
        })
    #endif
    init(
      supervision: PhoneSupervision, connection: ConnectionStore?,
      selection: NativeValue<NavTarget?>
    ) {
      (self.supervision, self.connection, _selection) = (supervision, connection, selection)
      router.sceneServer = { [weak self] in self?.connection?.supervisedServerURL }
    }
    func update(_ context: inout ViewContext, connection: ConnectionStore?) {
      (self.connection, context.openSettingsAt) = (connection, router.openAt)
      context.openSettingsScreen = OpenSettingsScreenAction(presenter: router.screen)
      context.openAppearanceSettings = OpenAppearanceSettingsAction(presenter: router.appearance)
      context.openNotificationSettings = OpenNotificationSettingsAction(
        presenter: router.notifications)
      self.context = context
      observation.bind(
        { [router] in router.isPresented },
        update: { [weak self] shown in
          guard let self else { return }
          guard shown else {
            sheet?.dismiss()
            return
          }
          guard sheet == nil else { return }
          sheet = self.context.presentSheet(
            "Settings", size: CGSize(width: 610, height: 760), showsDone: false,
            onDismiss: { [weak self] in
              guard let self else { return }
              (sheet, router.isPresented, router.isSearching) = (nil, false, false)
              router.searchQuery = ""
              router.path.removeAll()
            },
            content: {
              [
                router, supervision, connection = self.connection,
                theme = self.context.themePreferences
              ] local in
              PhoneSettingsNavigation(
                router: router, supervision: supervision, connection: connection, theme: theme,
                openSession: { [weak self] in self?.openSession($0, $1) }, in: local)
            })
        })
      #if DEBUG
        if let anchor = context.presentationAnchor, hooks.parentView !== anchor {
          anchor.addSubview(hooks)
        }
        if connection?.supervisedServerURL != lastServer {
          lastServer = connection?.supervisedServerURL
          Task { [weak self] in
            if let server = self?.connection?.supervisedServerURL,
              let name = UserDefaults.standard.string(forKey: "OmnigentOpenSettings")
            {
              self?.openPage(named: name, server: server)
            }
          }
        }
      #endif
    }
    #if DEBUG
      private static let perfPages =
        ["close", "usage", "root"] + PhoneSettingsPage.allCases.map(\.rawValue)
        + ServerSettingsPane.allCases.map(\.rawValue)
      private func openPage(named name: String, server: String?) {
        switch name {
        case "close": router.isPresented = false
        case "usage": selection = .usage
        default: router.show(PhoneSettingsRoute.Page(launchName: name), server: server)
        }
      }
    #endif
    private func openSession(_ server: URL, _ sessionID: String) {
      guard let current = connection?.supervisedServerURL,
        SupervisionConnections.key(current) == SupervisionConnections.key(server.absoluteString)
      else { return }
      (router.isPresented, selection) = (false, .session(sessionID))
    }
  }
  final class PhoneSettingsNavigation: NativeLayoutView, UINavigationControllerDelegate,
    UISearchBarDelegate
  {
    private let router: PhoneSettingsRouter
    private let supervision: PhoneSupervision
    private let connection: ConnectionStore?
    private let theme: ThemePreferences?
    private let context: ViewContext
    private let list: UIView
    private let (reveal, search) = (NativeValue<SettingsReveal?>.local(nil), UISearchBar())
    private let results = NativeListView<Int, SettingsSearchEntry>(
      style: .plain, rowHeight: .automatic(estimated: 56))
    private let (selection, filter, focus) = (Watch(), Watch(), Watch())
    private var matches: [SettingsSearchEntry] = []
    private var loading: Task<Void, Never>?
    private var pushed: PhoneSettingsRoute.Page?
    private weak var navigation: UINavigationController?
    private weak var root: UIViewController?
    init(
      router: PhoneSettingsRouter, supervision: PhoneSupervision, connection: ConnectionStore?,
      theme: ThemePreferences?, openSession: @escaping @MainActor (URL, String) -> Void,
      in context: ViewContext
    ) {
      (self.router, self.supervision, self.connection) = (router, supervision, connection)
      self.theme = theme
      let values = context.setting(\.settingsRevealRequest, reveal)
      self.context = values
      let pages = PhoneSettingsPage.allCases.filter { $0 != .appearance || theme != nil }
      let rows = pages.map { page in
        let row = NativeStack(.horizontal, spacing: 10)
        row.append(contentIcon(page.systemImage, color: .primaryText), fixed: 24)
        row.append(contentLabel(page.title, font: values.font(.body)), share: 1)
        row.append(contentIcon("chevron.forward", size: 13))
        return PressableContent(row, label: page.title, in: values) { router.path = [.app(page)] }
          .named("settings-page-\(page.rawValue)")
      }
      var container = ServerSettingsContainer(
        connections: { SupervisionConnections.shared.connections(including: connection) },
        navigator: router.navigator, openSession: openSession,
        leadingSections: values.formSection(views: rows))
      container.pushPane = { router.path = [.server($0)] }
      list = container.makeView(in: values)
      super.init(frame: .zero)
      accessibilityIdentifier = "settings-screen"
      (search.placeholder, search.delegate) = ("Search Settings", self)
      search.searchTextField.accessibilityIdentifier = "settings-search"
      (results.showsSeparators, results.activationPolicy) = (true, .singleClick)
      results.tableView.keyboardDismissMode = .onDrag
      results.configureUIKitCell = { cell, entry, _ in
        var line = cell.defaultContentConfiguration()
        (line.text, line.secondaryText) = (entry.title, entry.location)
        cell.contentConfiguration = line
        cell.accessibilityIdentifier = "settings-search-result-\(entry.id)"
        cell.accessibilityLabel = [entry.title, entry.location, entry.keys].compactMap(\.self)
          .joined(separator: ", ")
        cell.accessoryView = entry.keys.map {
          let field = contentLabel($0, font: values.font(.caption1), lines: 1)
          field.sizeToFit()
          return field
        }
      }
      results.onActivate = { [weak self] entry, _ in self?.pick(entry) }
      for subview in [search, list, results] as [UIView] { addSubview(subview) }
      filter.observe { [weak self] in
        guard let self else { return }
        let query = router.searchQuery
        if search.text != query { search.text = query }
        (results.isHidden, list.isHidden) = (query.isEmpty, !query.isEmpty)
        if query.isEmpty {
          loading?.cancel()
          loading = nil
          matches.removeAll()
        } else {
          if loading == nil {
            reveal.value = nil
            loading = Task { [router, connection] in
              await ServerSettingsContainer.loadSearchPanes(
                navigator: router.navigator,
                connections: SupervisionConnections.shared.connections(including: connection))
            }
          }
          let entries = SettingsSearchIndex.entries(
            SettingsSearchScope(
              categories: pages.map(\.title),
              serverPanes: ServerSettingsContainer.searchablePanes(
                navigator: router.navigator, connections: serverConnections), isMac: false))
          matches = SettingsSearchIndex.results(query, in: entries)
        }
        results.apply(rows: matches)
      }
      attachmentDidChange = { [weak self] attached in
        guard attached, let self, root == nil, let root = containingController,
          let navigation = root.navigationController
        else { return }
        (self.root, self.navigation, navigation.delegate) = (root, navigation, self)
        configure(root, title: "Settings")
        Task { [weak self] in
          guard let self, isAttachedToWindow else { return }
          router.screenAppeared()
          selection.bind(
            { [router] in router.path.last }, update: { [weak self] in self?.show($0) })
          focus.bind(
            { [router] in router.isSearching },
            update: { [weak self] active in
              _ = active ? self?.search.becomeFirstResponder() : self?.search.resignFirstResponder()
            })
        }
      }
    }
    deinit { loading?.cancel() }
    override func arrange(in rect: CGRect) {
      let height = min(rect.height, search.sizeThatFits(rect.size).height)
      search.place(in: CGRect(x: 0, y: 0, width: rect.width, height: height))
      let body = CGRect(x: 0, y: height, width: rect.width, height: max(0, rect.height - height))
      list.place(in: body)
      results.place(in: body)
    }
    private var pages: [PhoneSettingsPage] {
      PhoneSettingsPage.allCases.filter { $0 != .appearance || theme != nil }
    }
    private var serverConnections: [ConnectionStore] {
      SupervisionConnections.shared.connections(including: connection)
    }
    private func configure(_ controller: UIViewController, title: String) {
      (controller.title, controller.navigationItem.largeTitleDisplayMode) = (title, .never)
      let item = UIBarButtonItem(
        systemItem: .done,
        primaryAction: UIAction { [weak router] _ in router?.isPresented = false })
      item.accessibilityIdentifier = "settings-done"
      controller.navigationItem.rightBarButtonItem = item
    }
    private func show(_ next: PhoneSettingsRoute.Page?) {
      guard let navigation, let root, pushed != next else { return }
      let animate = !context.accessibilityReduceMotion && navigation.transitionCoordinator == nil
      guard let next else {
        pushed = nil
        navigation.popToRootViewController(animated: animate)
        return
      }
      let screen = Detail()
      var values = context.setting(\.presentationAnchor, screen.body)
      switch next {
      case .app(let page):
        configure(screen, title: page.title)
        let reveal = NativeSettingsReveal(request: self.reveal)
        reveal.update(&values)
        (screen.reveal, screen.body.content) = (reveal, content(page, in: values))
      case .server(let pane):
        configure(screen, title: pane.title)
        screen.body.content = ServerSettingsContainer.pushed(pane, from: list, in: values)
      }
      pushed = next
      navigation.setViewControllers([root, screen], animated: animate)
    }
    private func pick(_ entry: SettingsSearchEntry) {
      (router.searchQuery, router.isSearching) = ("", false)
      switch entry.target {
      case .category(let title):
        guard let page = PhoneSettingsPage(tab: title) else { return }
        router.show(.app(page), server: connection?.supervisedServerURL)
      case .serverPane(let pane):
        guard
          let selected = ServerSettingsContainer.searchServerURL(
            navigator: router.navigator, connections: serverConnections)
        else { return }
        router.show(.server(pane), server: selected)
      case .shortcut:
        KeyboardShortcutsSheet().present(in: context)
        return
      }
      reveal.value = entry.anchor.map { SettingsReveal(anchor: $0) }
    }
    private func content(_ page: PhoneSettingsPage, in context: ViewContext) -> NativeView {
      switch page {
      case .general:
        let group = NativeStack(
          spacing: 16, insets: .init(16),
          views: [
            ObservedContent {
              let paired = PairedMacsSection().makeView(options: context.phoneAuthOptions)
              return paired.intrinsicContentSize.height > 0 ? paired : nil
            }, ComposerSettingsSection().makeView(in: context),
            ProjectBoardSettingsSection().makeView(in: context),
            SessionSettingsSection().makeView(in: context),
            LinksAndSessionsSettingsSection().makeView(in: context),
          ])
        return NativeScrollPane(content: group)
      case .appearance:
        guard let theme else { return UIView() }
        let values = context.setting(
          \.pickerVisibilitySource,
          PickerVisibilityAdapter.source(
            connection.map { [$0] } ?? SupervisionConnections.shared.connections))
        return AppearanceSettingsView(preferences: theme, includesData: true).makeView(in: values)
      case .notifications:
        return PhoneNotificationSettingsView(supervision: supervision).makeView(in: context)
      case .terminal:
        let settings = TerminalSettingsView()
        settings.update(in: context)
        return settings
      }
    }
    func navigationController(
      _ navigationController: UINavigationController, didShow viewController: UIViewController,
      animated: Bool
    ) {
      if viewController === root, navigationController.topViewController === root, pushed != nil {
        pushed = nil
        router.path.removeAll()
      }
    }
    private func setSearching(_ active: Bool, on searchBar: UISearchBar) {
      router.isSearching = active
      searchBar.setShowsCancelButton(active, animated: !context.accessibilityReduceMotion)
    }
    func searchBarTextDidBeginEditing(_ searchBar: UISearchBar) {
      setSearching(true, on: searchBar)
    }
    func searchBarTextDidEndEditing(_ searchBar: UISearchBar) { setSearching(false, on: searchBar) }
    func searchBarCancelButtonClicked(_ searchBar: UISearchBar) {
      router.searchQuery = ""
      searchBar.resignFirstResponder()
    }
    func searchBar(_ searchBar: UISearchBar, textDidChange text: String) {
      router.searchQuery = text
    }
    func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
      if let match = matches.first { pick(match) }
    }
    private final class Detail: UIViewController {
      let body = Slot()
      var reveal: NativeSettingsReveal?
      override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        view.addSubview(body)
      }
      override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        var frame = view.safeAreaLayoutGuide.layoutFrame
        frame.size.height = max(
          0, min(frame.maxY, view.keyboardLayoutGuide.layoutFrame.minY) - frame.minY)
        body.place(in: frame)
      }
      override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        reveal?.reveal(in: body)
      }
    }
  }
#endif
