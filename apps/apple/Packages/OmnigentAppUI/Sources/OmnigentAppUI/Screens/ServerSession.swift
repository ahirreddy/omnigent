public import Foundation
public import Observation
import OmnigentAuthUI
import OmnigentCoreFFI
public import OmnigentPlatform
public import OmnigentRemoteBrowser
public import OmnigentServices
public import OmnigentStores
public import OmnigentTerminalStores
public import OmnigentUIComponents
public import OmnigentWorkspaceUI
import os

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

enum AppPlatform {
  #if os(macOS)
    static let isMac = true
    static func sandboxChrome(
      core: ClientCore?, paired: PairedSandboxChrome?
    ) -> (chrome: (any SandboxChromeTransport)?, provider: String?) {
      let sandbox = core.flatMap { MacSandboxChrome.installed(core: $0) }
      return (sandbox, sandbox?.provider)
    }
    static func authOptions(in context: NativeViewContext) -> AuthViewOptions {
      var options = AuthViewOptions()
      (options.accent, options.openURL) = (context.controlAccent, context.openURL)
      options.locale = context.locale
      options.direction = context.isRightToLeft ? .rightToLeft : .leftToRight
      return options
    }
  #else
    static let isMac = false
    static func sandboxChrome(
      core: ClientCore?, paired: PairedSandboxChrome?
    ) -> (chrome: (any SandboxChromeTransport)?, provider: String?) { (paired, nil) }
    static func authOptions(in context: NativeViewContext) -> AuthViewOptions {
      context.phoneAuthOptions
    }
  #endif
}

/// One server connection on screen.
@Observable
public final class ServerSession {
  /// The connection and its stores.
  public let connection: ConnectionStore
  let forkRequests: ForkRequests
  /// Sign-in for `connection`.
  public let signIn: SignInController
  /// Terminal surfaces of open sessions.
  public private(set) var terminalStores: [String: TerminalStore] = [:]
  /// Workspace browsers (Files, Changes, documents) of open sessions.
  public private(set) var workspaces: [String: WorkspaceBrowserModel] = [:]
  /// The right panel's server data (panel features, pull requests) of open sessions.
  public private(set) var panels: [String: SessionPanelStore] = [:]
  /// The Tasks tab's journals of open sessions.
  public private(set) var sessionTasks: [String: SessionTasksStore] = [:]
  /// The window's tabs, per session, and the page it shows.
  public let tabs = SessionTabGroups()
  /// The Browser design tools' requests on their way to this window's sessions.
  public let designOutbox: DesignRequestOutbox
  let sideChatDrafts = SideChatDrafts()
  let nestedComposerDrafts = NestedComposerDrafts()
  let forkedSideChats = ForkedSideChats()
  /// Messages that `?message=` links ask the transcript to scroll to.
  public let transcriptFocus = TranscriptFocus()
  /// The approval request an `/approve/…` link opened, shown as a sheet until closed.
  public var approvalLink: ApprovalLinkRequest?
  /// Sessions whose conversation, terminals and workspace are open.
  public private(set) var openSessionIDs: Set<String> = []
  /// The terminal names each session's agent declares, once read.
  public private(set) var declaredTerminals: [String: [String]] = [:]
  /// Remote browser tabs; `nil` when this build has no remote browser connector.
  public let remoteBrowsers: RemoteBrowserTabs?
  let remoteBrowsersForced: Bool
  var remoteBrowserUnavailable = false
  var remoteBrowserOfferAccount: String?
  var sandboxChromeProvider: String?
  var sandboxChromeHosts: Set<String> = []
  private let remoteBrowserSignIn = NativeObservation()
  /// Runs on the core's offline demo server (``demo()``).
  public private(set) var isDemo = false
  @ObservationIgnored private var pendingFiles: [String: (path: String, offset: UInt64?)] = [:]
  /// Wraps an existing store.
  public init(
    connection: ConnectionStore, opener: ExternalURLOpener = .system,
    remoteBrowser: (any RemoteBrowserConnecting)? = nil,
    pairedSandbox: PairedSandboxChrome? = nil,
    designOutboxStorage: DesignOutboxStorage? = nil
  ) {
    self.connection = connection
    forkRequests = ForkRequests(presentsBanners: true) { [weak connection] in
      connection?.accountKey
    }
    designOutbox = DesignRequestOutbox(connection: connection, storage: designOutboxStorage)
    let paging = connection.sessionList.paging
    paging.savedOpenFolders = { account in
      SidebarNavigationOrder.adoptLegacyDisclosures(for: account)
      return SidebarNavigationOrder.expandedProjects(account: account)
    }
    paging.restoreOpenFolders(for: connection.sessionListAccountID)
    signIn = SignInController(store: connection, opener: opener)
    // Remote tabs are offered once the server says so, unless a connector or default forces them.
    let forced = remoteBrowser != nil || RemoteBrowserAvailability.forced()
    remoteBrowsersForced = forced
    let sandbox = AppPlatform.sandboxChrome(core: connection.core, paired: pairedSandbox)
    sandboxChromeProvider = sandbox.provider
    remoteBrowsers =
      (remoteBrowser
      ?? RemoteBrowserAvailability.connector(core: connection.core, sandbox: sandbox.chrome))
      .map { RemoteBrowserTabs(connector: $0, offered: forced) }
    // An SSH viewer can stay alive while its tab is hidden, even across a fresh sign-in.
    remoteBrowserSignIn.bind(
      { connection.signedInGeneration },
      update: { [weak self] _ in
        guard let self else { return }
        remoteBrowsers?.detachAll()
        if !remoteBrowsersForced { remoteBrowsers?.backend = nil }
        (remoteBrowserUnavailable, remoteBrowserOfferAccount) = (false, nil)
        sandboxChromeHosts.removeAll()
      })
    tabs.stopSideChat = { [weak connection, weak tabs] childID in
      guard let connection else { return false }
      let stop: @MainActor () async -> Bool = {
        let stopped = await connection.sessionList.stop(childID)
        if !stopped {
          tabs?.sideChatStopFailure =
            connection.sessionList.lastError?.message ?? "Could not close the side chat."
        }
        return stopped
      }
      if let composer = connection.openConversation(childID)?.composer {
        return await composer.stopSideChat(using: stop)
      }
      return await stop()
    }
  }
  /// A session over the live host services.
  public static func live(keychain: KeychainModeSelection.Choice) -> ServerSession {
    let connection = ConnectionStore(
      services: .live(
        keychainMode: keychain.mode, credentialDirectory: keychain.credentialDirectory),
      config: .app(databricks: DatabricksOAuthSettings.bundled()))
    connection.draftArchive = ComposerDraftArchive.shared
    return ServerSession(connection: connection, designOutboxStorage: .shared)
  }
  /// A session over the core's offline demo server.
  public static func demo() throws -> ServerSession {
    let session = ServerSession(connection: try PreviewData.demoStore())
    session.isDemo = true
    return session
  }
  /// The demo server's address, which a demo window connects to when nothing else is bound.
  public static let demoServerURL = PreviewData.demoServerURL
  /// Opens `sessionID`: its conversation (stream and history), terminal list and workspace.
  public func open(_ sessionID: String) {
    // `conversation(_:)` returns nil only when the core failed to start (`connection.issues`).
    guard connection.conversation(sessionID) != nil else { return }
    openSessionIDs.insert(sessionID)
    changingStores(of: sessionID) {
      if terminalStores[sessionID] == nil, let terminals = connection.terminals(sessionID) {
        terminalStores[sessionID] = TerminalStore(terminals: terminals)
      }
      if workspaces[sessionID] == nil, let workspace = connection.workspace(sessionID) {
        workspaces[sessionID] = WorkspaceBrowserModel(source: workspace)
      }
      if let pending = pendingFiles.removeValue(forKey: sessionID) {
        openFile(pending.path, at: pending.offset, in: sessionID)
      }
      if panels[sessionID] == nil, let panel = connection.makePanelStore(sessionID) {
        // A local review comment written in the Changes tab goes to this session's composer.
        let composer = connection.conversation(sessionID)?.composer
        panel.attachReviewComment = { [weak composer] in composer?.attachReviewComment($0) }
        panel.detachReviewComment = { [weak composer] in composer?.detachReviewComment($0) }
        panels[sessionID] = panel
      }
      if sessionTasks[sessionID] == nil {
        sessionTasks[sessionID] = connection.tasks(
          sessionID, sharingFeaturesWith: panels[sessionID])
      }
    }
    Task { await loadDeclaredTerminalNames([sessionID]) }
  }
  /// Shows a workspace file in `sessionID`'s right panel, now or once the session opens.
  public func openFile(_ path: String, at offset: UInt64?, in sessionID: String) {
    guard let workspace = workspaces[sessionID] else {
      pendingFiles[sessionID] = (path, offset)
      return
    }
    Task {
      await workspace.open(.file(path: path, line: nil))
      guard let offset, case .loaded(let file) = workspace.file, file.path == path,
        case .text(let preview) = file.preview,
        let line = lineAtCharacter(text: preview.text, offset: offset)
      else { return }
      workspace.reveal(line: line)
    }
  }
  /// Closes `sessionID`: its stream, terminal attaches and workspace browser.
  public func close(_ sessionID: String) {
    connection.closeConversation(sessionID)
    forkedSideChats.sessionClosed(sessionID)
    openSessionIDs.remove(sessionID)
    changingStores(of: sessionID) {
      if let terminals = terminalStores.removeValue(forKey: sessionID) {
        for id in terminals.controllers.keys { terminals.close(id) }
      }
      if let workspace = workspaces[sessionID], !workspace.unsavedPaths.isEmpty {
        saveThenDrop(workspace, of: sessionID)
      } else {
        workspaces[sessionID] = nil
      }
      (panels[sessionID], sessionTasks[sessionID]) = (nil, nil)
    }
  }
  private func saveThenDrop(_ workspace: WorkspaceBrowserModel, of sessionID: String) {
    Task { [weak self] in
      let unsaved = await workspace.saveAll()
      guard let self, unsaved.isEmpty, !openSessionIDs.contains(sessionID),
        workspaces[sessionID] === workspace
      else { return }
      changingStores(of: sessionID) { self.workspaces[sessionID] = nil }
    }
  }
  /// A session's terminal surfaces.
  public func terminals(of sessionID: String) -> TerminalStore? {
    readStores(of: sessionID).terminals
  }
  /// A session's workspace browser.
  public func workspace(of sessionID: String) -> WorkspaceBrowserModel? {
    readStores(of: sessionID).workspace
  }
  /// A session's right panel data.
  public func panel(of sessionID: String) -> SessionPanelStore? { readStores(of: sessionID).panel }
  /// A session's Tasks tab journal.
  public func tasks(of sessionID: String) -> SessionTasksStore? { readStores(of: sessionID).tasks }
  private func readStores(of sessionID: String) -> SessionStores {
    access(keyPath: \.[storesOf: sessionID])
    return self[storesOf: sessionID]
  }
  private struct SessionStores {
    let terminals: TerminalStore?
    let workspace: WorkspaceBrowserModel?
    let panel: SessionPanelStore?
    let tasks: SessionTasksStore?
  }
  private subscript(storesOf sessionID: String) -> SessionStores {
    SessionStores(
      terminals: _terminalStores[sessionID], workspace: _workspaces[sessionID],
      panel: _panels[sessionID], tasks: _sessionTasks[sessionID])
  }
  private subscript(declaredTerminalsOf sessionID: String) -> DeclaredTerminals {
    _declaredTerminals[sessionID].map(DeclaredTerminals.names) ?? .unknown
  }
  private func changingStores(of sessionID: String, _ change: () -> Void) {
    withMutation(keyPath: \.[storesOf: sessionID], change)
  }
  /// Opens and closes sessions so exactly `wanted` are open.
  public func keepOpen(_ wanted: Set<String>) {
    for id in openSessionIDs.subtracting(wanted) { close(id) }
    for id in wanted.subtracting(openSessionIDs) { open(id) }
  }
  /// The terminal New Terminal starts while the agent's declared names are unknown.
  public static let defaultTerminalName = "Shell"
  /// The terminal names `sessionID`'s agent declares, for New Terminal and the new-tab page.
  public func declaredTerminalNames(in sessionID: String) -> DeclaredTerminals {
    access(keyPath: \.[declaredTerminalsOf: sessionID])
    return self[declaredTerminalsOf: sessionID]
  }
  /// Reads the declared terminal names of sessions not read yet.
  public func loadDeclaredTerminalNames(_ sessionIDs: [String]) async {
    for id in sessionIDs where declaredTerminals[id] == nil {
      guard let terminals = connection.terminals(id) else { continue }
      if !terminals.knowsDeclaredTerminalNames { await terminals.loadDeclaredTerminalNames() }
      if terminals.knowsDeclaredTerminalNames {
        withMutation(keyPath: \.[declaredTerminalsOf: id]) {
          declaredTerminals[id] = terminals.declaredTerminalNames
        }
      }
    }
  }
  /// Whether the connection is signed in.
  public var isSignedIn: Bool { connection.isSignedIn }
  /// Whether the app shows the server's sessions rather than sign-in.
  public var showsSessions: Bool { connection.showsSessions }
  /// Reconnect: reopens the streams when signed in.
  public func reconnect() {
    if isSignedIn {
      connection.foreground()
    } else if connection.isOffline || connection.health.reachability.isDisrupted {
      signIn.reconnect()
    }
  }
  /// The connected server's canonical URL.
  public var connectedURL: URL? { connection.connectedServer.flatMap { URL(string: $0.baseUrl) } }
  /// The files with unsaved edits in this window's workspaces, by path.
  public var unsavedFilePaths: [String] { workspaces.values.flatMap(\.unsavedPaths).sorted() }
  /// Saves every unsaved edit in this window's workspaces.
  @discardableResult
  public func saveUnsavedFiles() async -> [String] {
    var unsaved: [String] = []
    for workspace in workspaces.values { unsaved += await workspace.saveAll() }
    return unsaved.sorted()
  }
  /// Discards every unsaved edit in this window's workspaces.
  public func discardUnsavedFiles() {
    for workspace in workspaces.values { workspace.discardAll() }
  }
}

/// The terminals a session's agent declares.
public enum DeclaredTerminals: Hashable, Sendable {
  case unknown
  case names([String])
  var choices: [String] {
    switch self {
    case .unknown: [ServerSession.defaultTerminalName]
    case .names(let names): names
    }
  }
}

struct AutomaticReconnect {
  let session: ServerSession
  var paths: @MainActor () -> AsyncStream<NetworkPath> = { NetworkPathMonitor.paths() }
  static func waitsForTheApp(_ connection: ConnectionStore) -> Bool {
    switch connection.health.reachability {
    case .offline, .unreachable: true
    default: false
    }
  }
  static func delay(attempt: Int) -> Duration {
    .seconds(min(30, 1 << min(max(attempt, 1), 5)))
  }
  static func isConnecting(_ connection: ConnectionStore) -> Bool {
    switch connection.phase {
    case .discovering, .connecting, .signingIn, .awaitingBrowserLogin: true
    case .disconnected, .signInRequired, .connected, .failed: false
    }
  }
  fileprivate func retryWhileUnreachable() async {
    var attempt = 0
    while !Task.isCancelled {
      attempt += 1
      guard (try? await Task.sleep(for: Self.delay(attempt: attempt))) != nil,
        Self.waitsForTheApp(session.connection)
      else { return }
      if !Self.isConnecting(session.connection) { session.reconnect() }
    }
  }
  fileprivate func reconnectWhenTheNetworkReturns() async {
    var previous: NetworkPath?
    for await path in paths() {
      defer { previous = path }
      guard path.isReturn(after: previous), session.showsSessions else { continue }
      // A link that looks live may have died with the old network; foreground replaces silent ones.
      if !Self.isConnecting(session.connection) { session.reconnect() }
    }
  }
}

final class ServerReconnectWatch {
  private let reachability = NativeObservation()
  private var paths: Task<Void, Never>?
  private var retry: Task<Void, Never>?
  func start(_ reconnect: AutomaticReconnect) {
    guard paths == nil else { return }
    paths = Task { await reconnect.reconnectWhenTheNetworkReturns() }
    reachability.bind {
      AutomaticReconnect.waitsForTheApp(reconnect.session.connection)
    } update: {
      [weak self] needed in
      self?.retry?.cancel()
      self?.retry = needed ? Task { await reconnect.retryWhileUnreachable() } : nil
    }
  }
  func stop() {
    reachability.cancel()
    paths?.cancel()
    retry?.cancel()
    (paths, retry) = (nil, nil)
  }
  isolated deinit { stop() }
}

/// What a window or scene shows for its ``ServerSession``.
public struct ServerRootView {
  fileprivate let session: ServerSession
  @NativeValue fileprivate var selection: SidebarDestination?
  fileprivate let isWindowFocused: Bool
  fileprivate let openInNewWindow: (@MainActor (String) -> Void)?
  fileprivate let tabContext: TabWindowContext
  fileprivate let serverSwitching: ServerSwitching?
  /// Creates the root.
  public init(
    session: ServerSession, selection: NativeValue<SidebarDestination?>,
    isWindowFocused: Bool = true, openInNewWindow: (@MainActor (String) -> Void)? = nil,
    tabContext: TabWindowContext = TabWindowContext(), serverSwitching: ServerSwitching? = nil
  ) {
    (self.session, _selection, self.isWindowFocused) = (session, selection, isWindowFocused)
    (self.openInNewWindow, self.tabContext) = (openInNewWindow, tabContext)
    self.serverSwitching = serverSwitching
  }
  /// Installs the active workspace or its sign-in screen.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let host = ServerRootHost(frame: .zero)
    host.apply(self, in: context)
    return host
  }
  /// Updates scene inputs while preserving the mounted workspace.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? ServerRootHost)?.apply(self, in: context)
  }
}

private final class ServerRootHost: NativeSlot {
  private let route = NativeObservation()
  private let signIn = NativeObservation()
  private let brand = NativeObservation()
  private let reconnect = ServerReconnectWatch()
  private var branding: ServerBrandingEnvironment?
  private var approvals: ApprovalLinkPresentation?
  private var imports: ImportReviewPresenter?
  private var input: ServerRootView?
  private var context = NativeViewContext()
  private var attached = false
  override init(frame: CGRect) {
    super.init(frame: frame)
    attachmentDidChange = { [weak self] visible in self?.mounted(visible) }
  }
  private func mounted(_ visible: Bool) {
    guard attached != visible else { return }
    attached = visible
    if let input, visible {
      reconnect.start(AutomaticReconnect(session: input.session))
      if input.session.showsSessions { present() }
    } else {
      reconnect.stop()
      imports?.stop()
      approvals = nil
    }
  }
  func apply(_ root: ServerRootView, in values: NativeViewContext) {
    let session = root.session
    if input?.session !== session {
      reconnect.stop()
      imports?.stop()
      branding = ServerBrandingEnvironment(connection: session.connection)
      imports = ImportReviewPresenter(connection: session.connection)
      (approvals, content) = (nil, nil)
    }
    (input, context) = (root, values)
    context.presentationAnchor = self
    if attached { reconnect.start(AutomaticReconnect(session: session)) }
    route.bind {
      session.showsSessions
    } update: { [weak self] connected in
      if connected { self?.showWorkspace(root) } else { self?.showAuthentication(root) }
    }
  }
  private func showAuthentication(_ root: ServerRootView) {
    brand.cancel()
    imports?.stop()
    approvals = nil
    context.workspaceCommands?(nil)
    let options = AppPlatform.authOptions(in: context)
    let signIn = root.session.signIn
    (content as? AuthView)?.options = options
    self.signIn.start {
      AuthFlowView(state: signIn.state, actions: signIn.actions, validator: .app)
    } deliver: { [weak self] auth in
      guard let self else { return }
      if let view = content as? AuthView {
        auth.update(view)
      } else {
        content = auth.makeView(options: options).named("auth.flow")
      }
    }
  }
  private func showWorkspace(_ root: ServerRootView) {
    signIn.cancel()
    if content is AuthView { content = nil }
    brand.start { [context, branding] in
      var values = context
      branding?.update(&values)
      return values
    } deliver: { [weak self] values in
      guard let self else { return }
      let workspace = ConnectedServerView(
        session: root.session, selection: root.$selection,
        isWindowFocused: root.isWindowFocused, openInNewWindow: root.openInNewWindow,
        tabContext: root.tabContext, serverSwitching: root.serverSwitching)
      self.mount(workspace, in: values)
      if self.attached { self.present() }
    }
  }
  private func present() {
    guard let input else { return }
    if approvals == nil {
      let session = input.session
      approvals = ApprovalLinkPresentation(session: session) { [weak self] sessionID in
        Task { [weak self] in
          let destination = await session.showLinkedSession(sessionID)
          guard self?.input?.session === session else { return }
          self?.input?.selection = destination
        }
      }
    }
    approvals?.update(in: context)
    imports?.update(in: context)
  }
}

@MainActor @Observable
final class ServerBrandingEnvironment {
  let connection: ConnectionStore
  private var logo: Data?
  @ObservationIgnored private var requestedPath: String?
  @ObservationIgnored private var load: Task<Void, Never>?
  init(connection: ConnectionStore) { self.connection = connection }
  isolated deinit { load?.cancel() }
  func update(_ context: inout NativeViewContext) {
    let branding = connection.pages?.offered?.branding
    let path = branding?.logoMain
    if requestedPath != path || (path != nil && load == nil && connection.core != nil) {
      requestedPath = path
      load?.cancel()
      logo = nil
      load = path.flatMap { path in
        connection.core.map { core in
          Task { [weak self] in
            do {
              let image = Data(try await core.brandingLogo(path: path))
              if !Task.isCancelled { self?.logo = image }
            } catch  where !Task.isCancelled {
              Logger(subsystem: "ai.omnigent.app", category: "branding").error(
                "Could not read the server's logo: \(error.localizedDescription, privacy: .public)")
            } catch {}
          }
        }
      }
    }
    context.appBranding = Self.appBranding(branding, logo: logo)
  }
  static func appBranding(_ branding: ServerBranding?, logo: Data?) -> AppBranding? {
    branding.map { AppBranding(appName: $0.appName, logo: logo, poweredBy: $0.poweredBy) }
  }
}

struct ConnectionIssuesBanner {
  let connection: ConnectionStore
  var retry: (@MainActor () -> Void)?
  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let status = ObservedContent {
      Self.status(connection.health)
    } render: {
      $0.map { ConnectionStatusBanner(state: $0, retry: retry).makeView(in: context) }
    }
    let issue = ObservedContent { () -> String? in
      let issues = Self.shownIssues(connection)
      guard let issue = issues.last else { return nil }
      return issues.count > 1
        ? "\(issue.error.message) (\(issues.count) problems)" : issue.error.message
    } render: {
      $0.map {
        TabFailureBanner(message: $0, dismiss: connection.dismissIssues)
          .makeView(in: context, identifier: "connection.issue", buttonID: "issues.dismiss")
      }
    }
    return NativeStack(views: [status, issue]).named("connection.issues")
  }
  static func status(_ health: ConnectionHealth) -> ConnectionBannerState? {
    if health.showsReconnected { return .reconnected }
    switch health.visibleDisruption {
    case .online, .offline, nil: return nil
    case .reconnecting(let reason, _): return .reconnecting(detail: ConnectionReason.text(reason))
    case .unreachable(let error): return .unreachable(detail: ConnectionReason.text(error))
    }
  }
  static func showsOutage(_ health: ConnectionHealth) -> Bool {
    switch health.visibleDisruption {
    case .reconnecting, .unreachable: true
    case .online, .offline, nil: false
    }
  }
  static func shownIssues(_ connection: ConnectionStore) -> [CoreIssue] {
    connection.issues.filter { !$0.error.isConnectivityProblem }
  }
}

struct TabFailureBanner {
  let message: String
  let dismiss: @MainActor () -> Void
  func makeView(
    in context: NativeViewContext, identifier: String = "tab-failure",
    buttonID: String = "tab-failure.dismiss"
  ) -> NativeView {
    let line = NativeStack(
      .horizontal, spacing: 10, insets: .init(horizontal: 12, vertical: 6), alignment: .center)
    line.backdrop = ThemeBackdrop(.bar, in: context)
    line.append(
      contentCaption(
        message, symbol: "exclamationmark.triangle", in: context,
        color: .errorRed, selectable: true), share: 1)
    line.append(ContentAction("Dismiss", in: context, action: dismiss).named(buttonID))
    return line.named(identifier)
  }
}

struct DeviceUIFeatureSheet {
  let pages: PagesStore
  func makeView(in context: NativeViewContext) -> NativeView {
    let content = ObservedContent {
      let section = context.formSection()
      for feature in LocalUIFeature.allCases {
        guard let server = pages.featureDefault(feature) else { continue }
        let value = NativeValue(
          get: { pages.override(for: feature) }, set: { pages.setOverride($0, for: feature) })
        section.append(
          context.formChoice(
            feature.title, selection: value,
            options: [
              (.automatic, "Automatic (\(server.enabled ? "On" : "Off"))"),
              (.enabled, "On"), (.disabled, "Off"),
            ], identifier: "feature-\(feature.rawValue)"))
      }
      let canReset = LocalUIFeature.allCases.contains { pages.override(for: $0) != .automatic }
      let reset = ContentAction("Reset all to Automatic", in: context.enabled(canReset)) {
        pages.clearUIFeatureOverrides()
      }
      let note = context.formDetail(
        "Automatic follows this server. Your choices apply on this device.")
      return NativeStack(
        spacing: 12, insets: .init(16), views: [section, note, reset.named("reset-ui-features")])
    }
    return NativeScrollPane(content: content)
  }
}

extension SessionListStore {
  func title(of id: String) -> String? { sessionWithoutActivity(id)?.title }
}
