public import Foundation
public import Observation
import OmnigentCoreFFI
public import OmnigentPlatform
public import OmnigentStores
public import OmnigentUIComponents

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Settings > Servers: the server settings of each signed-in server, with a server picker. Each
/// server's ``ServerSettingsStore`` lives while the Mac's Settings page (or the iPhone and iPad
/// Settings screen) shows it. Links and menus pick the server and pane through
/// ``SettingsNavigator``.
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
  /// - Parameters:
  ///   - connections: The signed-in connections, read when the settings appear.
  ///   - opener: Opens the server's web settings for browser-only sign-ins.
  ///   - navigator: Where links and menus ask for a server and pane.
  ///   - openSession: Opens a session of a server in a window (after Unarchive).
  ///   - leadingSections: The app's own rows above the server panes (iPhone and iPad).
  public init(
    connections: @escaping @MainActor () -> [ConnectionStore] = {
      SupervisionConnections.shared.connections
    },
    opener: ExternalURLOpener = .system, navigator: SettingsNavigator = SettingsNavigator(),
    openSession: (@MainActor (URL, String) -> Void)? = nil, leadingSections: NativeView? = nil
  ) {
    self.connections = connections
    self.opener = opener
    self.navigator = navigator
    self.openSession = openSession
    self.leadingSections = leadingSections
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
    let fields = Fields()
    private let changes = NativeObservation()
    private var account: SettingsSearchAccount?
    #if os(iOS)
      var source: ServerSettingsView?
      weak var detail: NativeView?
      var pane: ServerSettingsPane?
    #endif

    func show(_ container: ServerSettingsContainer, in context: NativeViewContext) {
      changes.observe { [weak self] in
        guard let self else { return }
        let servers = container.connections()
        let connection = container.selectedConnection(servers)
        let account = SettingsSearchAccount(connection)
        let configuration = container.configuration(
          connection: connection, servers: servers, account: account, in: context)
        if let content, self.account == account {
          configuration.update(content, in: context)
        } else {
          self.account = account
          content = configuration.makeView(in: context)
        }
        #if os(iOS)
          self.source = configuration
          if let detail, let pane {
            configuration.updatePane(pane, view: detail, in: context)
          }
        #endif
      }
    }
  }

  #if os(iOS)
    /// A pushed page follows the root's server selection and all updates from the same store.
    static func pushed(
      _ pane: ServerSettingsPane, from root: NativeView, in context: NativeViewContext
    ) -> NativeView? {
      guard let root = root as? Mounted, let source = root.source else { return nil }
      let detail = source.makePane(pane, in: context)
      root.pane = pane
      root.detail = detail
      return detail
    }
  #endif

  private func selectedConnection(_ servers: [ConnectionStore]) -> ConnectionStore? {
    _ = fields.reload
    let ids = servers.compactMap(\.supervisedServerURL)
    if let request = navigator.takeServerRequest() {
      if let match = Self.server(request.url, in: ids), fields.selected != match {
        fields.selected = match
      }
      fields.pane = request.pane
    }
    if fields.selected.map(ids.contains) != true {
      let next = Self.server(navigator.settingsServerURL, in: ids) ?? ids.first
      if fields.selected != next { fields.selected = next }
    }
    let accounts = Set(servers.compactMap(SettingsSearchAccount.init))
    fields.stores = fields.stores.filter { accounts.contains($0.key) }
    return servers.first { $0.supervisedServerURL == fields.selected }
  }

  private struct AgentAccess: Equatable {
    let available: Bool
    let editable: Bool
  }

  private func configuration(
    connection: ConnectionStore?, servers: [ConnectionStore], account: SettingsSearchAccount?,
    in context: NativeViewContext
  ) -> ServerSettingsView {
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
    var state = ServerSettingsAdapter.state(
      store, servers: servers.map(Self.choice),
      projects: connection?.sessionList.projects ?? [],
      advisor: connection?.pages?.feeds.advisor)
    if let failure = fields.openFailure { state.errorMessage = failure }
    let selected = NativeValue.constant(fields)
    return ServerSettingsView(
      state: state, selectedServer: selected.selected, selectedPane: selected.pane,
      actions: store.map { wiring($0, connection: connection).actions() }
        ?? ServerSettingsActions(),
      leadingSections: leadingSections, pushPane: pushPane,
      hostedPane: { pane in
        guard let connection else { return nil }
        switch pane {
        case .harnesses:
          return HarnessesSettingsView(connection: connection, navigator: navigator).makeView(
            in: context)
        case .customAgents:
          return ObservedContent(
            reading: {
              let info = store?.info.value
              return AgentAccess(
                available: info?.agentDetail == true, editable: info?.agentConfigEdit == true)
            },
            render: { access in
              CustomAgentsSettingsView(
                connection: connection, isSupported: access.available,
                canEdit: access.available && access.editable
              ).makeView(in: context)
            })
        default: return nil
        }
      })
  }

  private static func choice(_ connection: ConnectionStore) -> ServerChoice {
    let url = connection.supervisedServerURL ?? ""
    let name =
      connection.connectedServer?.serverName
      ?? URL(string: url)?.host(percentEncoded: false) ?? url
    return ServerChoice(id: url, name: name, url: url)
  }

  /// The signed-in server `url` names, ignoring case and a trailing slash.
  static func server(_ url: String?, in ids: [String]) -> String? {
    guard let url else { return nil }
    let key = ServerChoice.normalizedID(url)
    return ids.first { ServerChoice.normalizedID($0) == key }
  }

  private func wiring(_ store: ServerSettingsStore, connection: ConnectionStore?)
    -> ServerSettingsWiring
  {
    var open: (@MainActor (String) -> Void)?
    if let openSession, let selected = fields.selected, let url = URL(string: selected) {
      open = { openSession(url, $0) }
    }
    return ServerSettingsWiring(
      store: store, connection: connection, openSession: open,
      openWebSettings: { openWebSettings($0) }, signOut: { signOut($0) })
  }

  /// Signs the server's connection out and forgets its account, as the window's Sign Out does.
  private func signOut(_ connection: ConnectionStore) {
    #if os(iOS)
      if PhoneRelayPairingController.shared.disconnectPairedSession(connection) {
        fields.reload += 1
        return
      }
    #endif
    if let url = connection.supervisedServerURL {
      RememberedAccounts(defaults: .standard).forget(url)
    }
    Task {
      await connection.signOut()
      fields.reload += 1
    }
  }

  /// Opens the server's web settings page for `pane`: OAuth and provider sign-ins finish there,
  /// with the browser's own session.
  private func openWebSettings(_ pane: ServerSettingsPane) {
    let section = pane == .mcp ? "mcp" : "integrations"
    guard let selected = fields.selected, var url = URL(string: selected) else { return }
    url.append(path: "settings/\(section)")
    Task {
      fields.openFailure = await opener.open(url) ? nil : "Could not open \(url.absoluteString)."
    }
  }
}

// MARK: - Search

/// Scope the result index to the connected account and its live connection.
struct SettingsSearchAccount: Hashable {
  let serverURL: String
  private let accountID: String
  private let connectionID: ObjectIdentifier

  init?(_ connection: ConnectionStore?) {
    guard let connection, let server = connection.connectedServer else { return nil }
    serverURL = server.baseUrl
    accountID = server.accountId
    connectionID = ObjectIdentifier(connection)
  }
}

extension SettingsNavigator {
  func recordServerPanes(_ panes: [ServerSettingsPane], for account: SettingsSearchAccount) {
    settingsServerURL = account.serverURL
    indexedSettingsAccount = account
    recordServerPanes(panes)
  }
}

extension ServerSettingsContainer {
  private static func searchConnection(
    _ choices: [ConnectionStore], navigator: SettingsNavigator
  ) -> ConnectionStore? {
    let signedIn = choices.filter(\.isSignedIn)
    return signedIn.first { $0.connectedServer?.baseUrl == navigator.settingsServerURL }
      ?? signedIn.first
  }

  /// The selected signed-in server a search result opens.
  public static func searchServerURL(
    navigator: SettingsNavigator,
    connections: [ConnectionStore] = SupervisionConnections.shared.connections
  ) -> String? {
    searchConnection(connections, navigator: navigator)?.connectedServer?.baseUrl
  }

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

// MARK: - Wiring

/// What each control in a server's settings does to its ``ServerSettingsStore``.
struct ServerSettingsWiring {
  let store: ServerSettingsStore
  let connection: ConnectionStore?
  let openSession: (@MainActor (String) -> Void)?
  let openWebSettings: @MainActor (ServerSettingsPane) -> Void
  let signOut: @MainActor (ConnectionStore) -> Void

  func actions() -> ServerSettingsActions {
    var actions = ServerSettingsActions()
    actions.load = { pane in Task { await load(pane) } }
    actions.loadServer = {
      Task { if store.info.value == nil, !store.info.isLoading { await store.loadInfo() } }
    }
    actions.connectMCP = { await store.connectMCPService($0.id, token: $1) }
    actions.disconnectMCP = { service in Task { await store.disconnectMCPService(service.id) } }
    actions.testMCP = { service in
      do throws(CoreError) {
        let tools = try await store.testMCPService(service.id)
        return tools.isEmpty
          ? "Connected; no tools listed." : "Tools: \(tools.joined(separator: ", "))"
      } catch {
        return "Test failed: \(error.message)"
      }
    }
    actions.openInBrowser = openWebSettings
    actions.disconnectProvider = { row in Task { await store.disconnectProvider(row.id) } }
    actions.importSessions = { host, source, limit, sessionID in
      await store.importSessions(
        hostID: host, source: source, limit: UInt32(clamping: limit), sessionID: sessionID
      )
      .map(ServerSettingsAdapter.importSummary)
    }
    actions.changePassword = { await store.changePassword(current: $0, new: $1) }
    adminActions(&actions)
    actions.changeSharing = { change in
      Task { await store.updateSharing(ServerSettingsAdapter.update(change)) }
    }
    archivedActions(&actions)
    actions.saveTitleInstructions = { await store.saveTitleInstructions($0) }
    actions.advisor = AdvisorMapping.actions(advisor)
    if let connection, store.info.value?.adminView == true {
      actions.setAdminView = { enabled in
        Task {
          await connection.setAdminView(enabled)
          await store.loadInfo()
        }
      }
    }
    if let connection, store.info.value?.hasLoginSession ?? false {
      actions.signOut = { signOut(connection) }
    }
    actions.openSession = openSession
    return actions
  }

  private func archivedActions(_ actions: inout ServerSettingsActions) {
    actions.unarchive = { ids in Task { await store.unarchive(ids) } }
    actions.delete = { ids in Task { await store.delete(ids) } }
    actions.discoverArchivedProjects = { await store.discoverArchivedProjects() }
    actions.selectArchiveProject = { choice in
      let project = choice.map {
        OmnigentCoreFFI.ProjectSummary(
          id: $0.id.hasPrefix("label:") ? nil : $0.id, name: $0.title, icon: nil)
      }
      Task { await store.selectArchiveProject(project) }
    }
    actions.loadMoreArchived = { Task { await store.loadMoreArchived() } }
  }

  /// Members and Policies: password resets, removals, invites and default policies.
  private func adminActions(_ actions: inout ServerSettingsActions) {
    actions.resetPassword = { await store.resetPassword($0.id) }
    actions.removeMember = { member in Task { await store.removeMember(member.id) } }
    if store.info.value?.accountsEnabled == true {
      actions.invite = { isAdmin in
        await store.invite(isAdmin: isAdmin).map(ServerSettingsAdapter.inviteLink)
      }
    }
    actions.addPolicy = { template, name, values in
      guard let entry = store.policyRegistry.value?.first(where: { $0.handler == template.id })
      else { return false }
      return await store.addPolicy(entry, name: name, values: values)
    }
    actions.setPolicyEnabled = { row, enabled in
      Task { await store.setPolicyEnabled(row.id, enabled) }
    }
    actions.deletePolicy = { row in Task { await store.deletePolicy(row.id) } }
  }

  /// The connection's Omni Advisor.
  private var advisor: AdvisorStore? { connection?.pages?.feeds.advisor }

  /// Sharing, Admin › General (sharing and the advisor's admin controls) and Omni Advisor.
  private func loadShared(_ pane: ServerSettingsPane) async {
    if pane != .advisor { await store.loadSharing() }
    if pane != .sharing {
      await AdvisorMapping.load(advisor, info: store.info.value, admin: pane == .adminGeneral)
    }
  }

  /// Reads what `pane` shows.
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
    case .sharing, .adminGeneral, .advisor: await loadShared(pane)
    case .archived: await store.loadArchived()
    case .sessions: await store.loadTitleInstructions()
    case .account, .harnesses, .customAgents, .git: break
    }
  }
}

// MARK: - Settings Navigator

/// A place in Settings: a tab (a category of the Mac's page), or one server's settings pane.
public enum SettingsDestination: Hashable, Sendable {
  /// A tab, by id (its title, for example ``SettingsNavigator/generalTab``).
  case tab(String)
  /// The Servers tab on `url`'s settings (the first signed-in server when `nil`), at `pane`
  /// (the server's first pane when `nil` or not offered).
  case server(url: String?, pane: ServerSettingsPane?)
  /// The Harnesses pane of `url`'s settings, on a host and harness, as the web's
  /// `/settings/harnesses/<harness>?host=<host>`.
  case harness(url: String?, focus: HarnessSettingsFocus)
  /// Settings search, with the keyboard in its field (the palette's Search Settings…).
  case search
}

/// The host and harness the Harnesses pane opens to. Each request is distinct, so asking again
/// shows them again.
public struct HarnessSettingsFocus: Hashable, Sendable {
  /// The harness whose details open; `nil` shows the harness list.
  public let harness: String?
  /// The host shown; `nil` keeps the pane's.
  public let hostID: String?
  let id: UUID

  /// Creates a focus.
  /// - Parameters:
  ///   - harness: The harness to open.
  ///   - hostID: The host to show.
  public init(harness: String?, hostID: String?) {
    self.harness = harness
    self.hostID = hostID
    id = UUID()
  }
}

/// A server and pane the Servers tab shows next. Each request is distinct, so asking for the
/// same server twice still moves the tab back to it.
public struct ServerSettingsRequest: Hashable, Sendable {
  /// The server, or `nil` for the first one.
  public let url: String?
  /// The pane, or `nil` for the first one.
  public let pane: ServerSettingsPane?
  let id: UUID

  init(url: String?, pane: ServerSettingsPane?) {
    self.url = url
    self.pane = pane
    id = UUID()
  }
}

/// Which Settings tab shows, and the server pane to show next. Each Mac window has its own,
/// which also says whether the window shows its Settings page; iPhone and iPad have one for
/// their Settings screen.
@MainActor
@Observable
public final class SettingsNavigator {
  /// General (the built-in tab's title).
  public static let generalTab = "General"
  /// Appearance.
  public static let appearanceTab = "Appearance"
  /// Terminal.
  public static let terminalTab = "Terminal"
  /// Notifications (iPhone and iPad; the Mac notifies through its own system settings).
  public static let notificationsTab = "Notifications"
  /// Each signed-in server's settings.
  public static let serversTab = "Servers"

  /// The shown tab's id.
  public var tab = SettingsNavigator.generalTab
  /// The server pane the Servers tab shows next; it clears it once shown.
  public private(set) var serverRequest: ServerSettingsRequest?
  /// The host and harness the Harnesses pane shows next; it clears it once shown.
  public private(set) var harnessFocus: HarnessSettingsFocus?
  /// Whether a Mac window shows its Settings page over its content. iPhone and iPad present
  /// their Settings screen themselves.
  public private(set) var isPresented = false
  /// Settings search takes the keyboard; its field clears this once it has.
  public var focusesSearch = false
  /// The panes the shown server's settings offer, once they have shown (``hasServerPanes``).
  public private(set) var serverPanes: [ServerSettingsPane] = []
  /// Whether a server's settings have shown and said which panes they offer.
  public private(set) var hasServerPanes = false

  /// The server whose settings the user last selected.
  var settingsServerURL: String?
  var indexedSettingsAccount: SettingsSearchAccount?

  /// Records the panes the shown server's settings offer, for Settings search.
  /// - Parameter panes: The panes.
  public func recordServerPanes(_ panes: [ServerSettingsPane]) {
    if serverPanes != panes { serverPanes = panes }
    if !hasServerPanes { hasServerPanes = true }
  }

  /// Creates a navigator on General.
  public init() {}

  /// Moves Settings to `destination`; the caller shows it.
  /// - Parameter destination: The tab or server pane.
  public func show(_ destination: SettingsDestination) {
    switch destination {
    case .tab(let id):
      select(id)
    case .server(let url, let pane):
      select(Self.serversTab)
      serverRequest = ServerSettingsRequest(url: url, pane: pane)
    case .harness(let url, let focus):
      select(Self.serversTab)
      serverRequest = ServerSettingsRequest(url: url, pane: .harnesses)
      harnessFocus = focus
    case .search:
      focusesSearch = true
    }
  }

  /// Asks the Harnesses pane for a host and harness, without moving Settings.
  /// - Parameter focus: The host and harness.
  func focusHarness(_ focus: HarnessSettingsFocus) {
    harnessFocus = focus
  }

  /// Takes the pending host and harness, clearing them.
  /// - Returns: The focus, if one is pending.
  public func takeHarnessFocus() -> HarnessSettingsFocus? {
    guard let focus = harnessFocus else { return nil }
    harnessFocus = nil
    return focus
  }

  /// Takes the pending server request, clearing it.
  /// - Returns: The request, if one is pending.
  public func takeServerRequest() -> ServerSettingsRequest? {
    guard let request = serverRequest else { return nil }
    serverRequest = nil
    return request
  }

  private func select(_ id: String) {
    if tab != id { tab = id }
  }
}

#if os(macOS)
  extension SettingsNavigator {
    /// Shows the window's Settings page, at `destination` or where it last was.
    /// - Parameter destination: The tab or server pane to show, if any.
    public func open(_ destination: SettingsDestination? = nil) {
      if let destination { show(destination) }
      if !isPresented { isPresented = true }
    }

    /// Goes back to the window's content.
    public func close() {
      if isPresented { isPresented = false }
    }
  }
#endif

/// Opens Settings at a destination. The app sets it where it has Settings to show.
public struct OpenSettingsDestinationAction {
  private let open: @MainActor (SettingsDestination) -> Void

  /// Creates the action.
  /// - Parameter open: Moves to the destination and shows the window.
  public init(_ open: @escaping @MainActor (SettingsDestination) -> Void) {
    self.open = open
  }

  /// Opens Settings at `destination`.
  @MainActor public func callAsFunction(_ destination: SettingsDestination) {
    open(destination)
  }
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

#if os(macOS)
  extension OpenSettingsDestinationAction {
    /// Shows a window's Settings page at the destination.
    /// - Parameter navigator: The window's navigator.
    /// - Returns: The action.
    @MainActor public static func settingsPage(_ navigator: SettingsNavigator) -> Self {
      Self { destination in navigator.open(destination) }
    }
  }
#endif

// MARK: - Settings Page Host

#if os(macOS)
  /// Covers a workspace with its Settings page, retaining its tabs, scroll offsets and drafts.
  public final class SettingsPageHost: NativeLayoutView {
    private let navigator: SettingsNavigator
    private let screen = SettingsScreenPresenter()
    private let appearancePresenter = AppearanceSettingsPresenter()
    private let takeover = SettingsWindowTakeover()
    private let presentation = NativeObservation()
    private let navigation = NativeObservation()
    private var content: NSView?
    private var displayedPage: NSView?
    private var context = NativeViewContext()
    private let makePage: @MainActor (NativeViewContext) -> NSView
    private let updatePage: @MainActor (NSView, NativeViewContext) -> Void

    /// Builds the page only when Settings opens. The host keeps the workspace mounted underneath.
    public init(
      navigator: SettingsNavigator,
      page: @escaping @MainActor (NativeViewContext) -> NSView,
      update: @escaping @MainActor (NSView, NativeViewContext) -> Void = { _, _ in }
    ) {
      self.navigator = navigator
      makePage = page
      updatePage = update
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
      content = view
      view.isHidden = displayedPage != nil
      addSubview(view, positioned: .below, relativeTo: displayedPage)
      presentation.bind { [navigator] in
        navigator.isPresented
      } update: { [weak self] in
        self?.present($0)
      }
    }

    /// A shortcut or deep link changing the underlying page leaves Settings.
    public func leaveOnNavigation<Place: Equatable>(_ read: @escaping @MainActor () -> Place) {
      var previous = read()
      navigation.bind(read) { [navigator] current in
        if current != previous { navigator.close() }
        previous = current
      }
    }

    private func present(_ shown: Bool) {
      guard shown != (displayedPage != nil) else { return }
      if shown {
        addSubview(takeover)
        content?.isHidden = true
        let page = makePage(context)
        displayedPage = page
        addSubview(page)
      } else {
        content?.isHidden = false
        displayedPage?.removeFromSuperview()
        displayedPage = nil
        takeover.removeFromSuperview()
      }
      setAccessibilityChildren([shown ? displayedPage : content].compactMap { $0 })
      needsLayout = true
    }

    public override func arrange(in rect: CGRect) {
      content?.place(in: rect)
      displayedPage?.place(in: rect)
    }
  }

  /// Gives Settings the title bar and keyboard while its page covers the workspace.
  final class SettingsWindowTakeover: NSView {
    static let title = "Settings"
    private weak var covered: NSWindow?
    private weak var previousResponder: NSResponder?
    /// The title and subtitle (a session's status) the covered content last gave the window.
    private var coveredTitle = ""
    private var coveredSubtitle = ""
    /// The toolbars this hid, and whether each saved its own configuration.
    private var hiddenToolbars: [(toolbar: NSToolbar, autosaves: Bool)] = []
    private var observations: [NSKeyValueObservation] = []

    override func viewWillMove(toWindow newWindow: NSWindow?) {
      if covered !== newWindow { handBack() }
      super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      // `NSView.window` is `unowned(unsafe)`; it is read while AppKit attaches the view.
      guard let window = unsafe self.window, covered == nil else { return }
      covered = window
      previousResponder = window.firstResponder
      window.makeFirstResponder(nil)
      (coveredTitle, coveredSubtitle) = (window.title, window.subtitle)
      keepTitle(of: window)
      hideToolbar(of: window)
      // The covered content still names the window and swaps its toolbar as it changes.
      observations = [
        window.observe(\.title) { [weak self] window, _ in
          MainActor.assumeIsolated { self?.keepTitle(of: window) }
        },
        window.observe(\.subtitle) { [weak self] window, _ in
          MainActor.assumeIsolated { self?.keepTitle(of: window) }
        },
        window.observe(\.toolbar) { [weak self] window, _ in
          MainActor.assumeIsolated { self?.hideToolbar(of: window) }
        },
      ]
    }

    /// Titles the window Settings, with no subtitle, remembering what the content called it.
    private func keepTitle(of window: NSWindow) {
      if window.title != Self.title {
        coveredTitle = window.title
        window.title = Self.title
      }
      if !window.subtitle.isEmpty {
        coveredSubtitle = window.subtitle
        window.subtitle = ""
      }
    }

    /// Hides the window's toolbar, leaving the title bar. Its hidden state is not saved: a
    /// quit from Settings must not start the next launch without a toolbar.
    private func hideToolbar(of window: NSWindow) {
      guard let toolbar = window.toolbar, toolbar.isVisible else { return }
      hiddenToolbars.append((toolbar, toolbar.autosavesConfiguration))
      toolbar.autosavesConfiguration = false
      toolbar.isVisible = false
    }

    /// Gives the window back: its own title, the toolbars this hid, and the keyboard to the
    /// view that had it, if that view is still in the window.
    func handBack() {
      observations = []
      guard let window = covered else { return }
      covered = nil
      window.title = coveredTitle
      window.subtitle = coveredSubtitle
      for (toolbar, autosaves) in hiddenToolbars {
        toolbar.isVisible = true
        toolbar.autosavesConfiguration = autosaves
      }
      hiddenToolbars = []
      guard let view = previousResponder as? NSView, unsafe view.window === window else { return }
      window.makeFirstResponder(view)
    }
  }
#endif
