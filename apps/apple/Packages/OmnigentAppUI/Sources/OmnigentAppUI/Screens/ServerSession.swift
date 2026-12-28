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
import os

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif
enum AppPlatform {
  #if os(macOS)
    static let isMac = true
    static func sandboxChrome(core: ClientCore?, paired: PairedSandboxChrome?) -> (
      chrome: (any SandboxChromeTransport)?, provider: String?
    ) {
      let sandbox = core.flatMap { MacSandboxChrome.installed(core: $0) }
      return (sandbox, sandbox?.provider)
    }
    static func authOptions(in context: ViewContext) -> AuthViewOptions {
      var opt = AuthViewOptions()
      (opt.accent, opt.openURL, opt.locale) = (
        context.controlAccent, context.openURL, context.locale
      )
      opt.direction = context.isRightToLeft ? .rightToLeft : .leftToRight
      return opt
    }
  #else
    static let isMac = false
    static func sandboxChrome(core: ClientCore?, paired: PairedSandboxChrome?) -> (
      chrome: (any SandboxChromeTransport)?, provider: String?
    ) { (paired, nil) }
    static func authOptions(in context: ViewContext) -> AuthViewOptions { context.phoneAuthOptions }
  #endif
}
/// One server connection on screen.
@Observable public final class ServerSession {
  /// The connection and its stores.
  public let connection: ConnectionStore
  let forkRequests: ForkRequests
  /// Sign-in for `connection`.
  public let signIn: SignInController
  /// Terminal surfaces of open sessions.
  public private(set) var terminalStores: [String: TerminalStore] = [:]
  /// Workspace stores (directory listing, media, search, changes) of open sessions.
  public private(set) var workspaces: [String: WorkspaceStore] = [:]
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
  private let remoteBrowserSignIn = Watch()
  @ObservationIgnored private var _webPages: EmbeddedWebPagesHost?
  /// Shared WebKit SPA host for secondary server pages (lazily started on first use).
  var webPages: EmbeddedWebPagesHost {
    if let existing = _webPages { return existing }
    let resolved =
      SupervisionConnections.shared.existingWebPages(for: connection)
      ?? EmbeddedWebPagesHost(session: self)
    SupervisionConnections.shared.registerWebPages(resolved, for: connection)
    _webPages = resolved
    return resolved
  }
  /// Wraps an existing store.
  public init(
    connection: ConnectionStore, opener: ExternalURLOpener = .system,
    remoteBrowser: (any RemoteBrowserConnecting)? = nil, pairedSandbox: PairedSandboxChrome? = nil,
    designOutboxStorage: DesignOutboxStorage? = nil
  ) {
    self.connection = connection
    forkRequests = ForkRequests(presentsBanners: true) { [weak connection] in connection?.accountKey
    }
    designOutbox = DesignRequestOutbox(connection: connection, storage: designOutboxStorage)
    let paging = connection.sessionList.paging
    paging.savedOpenFolders = { account in
      SidebarNavigationOrder.adoptLegacyDisclosures(for: account)
      return SidebarNavigationOrder.expandedProjects(account: account)
    }
    paging.restoreOpenFolders(for: connection.sessionListAccountID)
    signIn = SignInController(store: connection, opener: opener)
    let sandbox = AppPlatform.sandboxChrome(core: connection.core, paired: pairedSandbox)
    (remoteBrowsersForced, sandboxChromeProvider) = (
      remoteBrowser != nil || RemoteBrowserAvailability.forced(), sandbox.provider
    )
    let forced = remoteBrowsersForced
    remoteBrowsers =
      (remoteBrowser
      ?? RemoteBrowserAvailability.connector(core: connection.core, sandbox: sandbox.chrome)).map {
        RemoteBrowserTabs(connector: $0, offered: forced)
      }
    remoteBrowserSignIn.bind(
      { connection.signedInGeneration },
      update: { [weak self] _ in
        guard let self else { return }
        _webPages?.reset()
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
  var usesTabbedWebWorkspace: Bool {
    connection.isSignedIn
      && !(connection.isOffline && connection.health.visibleDisruption == .offline)
  }
  func canBrowseFiles(in sessionID: String) -> Bool {
    connection.openConversation(sessionID)?.header?.workspaceFilesAllowed != false
      && workspace(of: sessionID)?.environmentIsAbsent != true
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
  /// Opens `sessionID`: its conversation (stream and history), terminal list and workspace.
  public func open(_ sessionID: String) {
    guard connection.conversation(sessionID) != nil else { return }
    openSessionIDs.insert(sessionID)
    changingStores(of: sessionID) {
      if terminalStores[sessionID] == nil, let terminals = connection.terminals(sessionID) {
        terminalStores[sessionID] = TerminalStore(terminals: terminals)
      }
      if workspaces[sessionID] == nil, let workspace = connection.workspace(sessionID) {
        workspaces[sessionID] = workspace
      }
      if panels[sessionID] == nil, let panel = connection.makePanelStore(sessionID) {
        panels[sessionID] = panel
      }
      if sessionTasks[sessionID] == nil {
        sessionTasks[sessionID] = connection.tasks(
          sessionID, sharingFeaturesWith: panels[sessionID])
      }
    }
    Task { await loadDeclaredTerminalNames([sessionID]) }
  }
  /// Shows a workspace file in `sessionID`'s split workspace tab.
  public func openFile(_ path: String, at offset: UInt64?, in sessionID: String) {
    tabs.openWorkspaceBeside(
      .workspaceFiles(sessionID: sessionID, path: path), in: sessionID,
      supportsSplit: AppPlatform.isMac)
  }
  /// Closes `sessionID`: its stream, terminal attaches and workspace store.
  public func close(_ sessionID: String) {
    connection.closeConversation(sessionID)
    forkedSideChats.sessionClosed(sessionID)
    openSessionIDs.remove(sessionID)
    changingStores(of: sessionID) {
      if let terminals = terminalStores.removeValue(forKey: sessionID) {
        for id in terminals.controllers.keys { terminals.close(id) }
      }
      (workspaces[sessionID], panels[sessionID], sessionTasks[sessionID]) = (nil, nil, nil)
    }
  }
  /// A session's terminal surfaces.
  public func terminals(of sessionID: String) -> TerminalStore? {
    readStores(of: sessionID).terminals
  }
  /// A session's workspace store.
  public func workspace(of sessionID: String) -> WorkspaceStore? {
    readStores(of: sessionID).workspace
  }
  /// A session's right panel data.
  public func panel(of sessionID: String) -> SessionPanelStore? { readStores(of: sessionID).panel }
  /// A session's Tasks tab journal.
  public func tasks(of sessionID: String) -> SessionTasksStore? { readStores(of: sessionID).tasks }
  private typealias SessionStores = (
    terminals: TerminalStore?, workspace: WorkspaceStore?, panel: PanelStore?,
    tasks: SessionTasksStore?
  )
  private func readStores(of sessionID: String) -> SessionStores {
    access(keyPath: \.[storesOf: sessionID])
    return self[storesOf: sessionID]
  }
  private subscript(storesOf sessionID: String) -> SessionStores {
    (
      _terminalStores[sessionID], _workspaces[sessionID], _panels[sessionID],
      _sessionTasks[sessionID]
    )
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
  static let defaultTerminalName = "Shell"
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
}
/// The terminals a session's agent declares.
public enum DeclaredTerminals: Hashable, Sendable {
  case unknown
  case names([String])
  var choices: [String] {
    if case .names(let names) = self { names } else { [ServerSession.defaultTerminalName] }
  }
}
private final class ServerReconnectWatch {
  private let reachability = Watch()
  private var paths, retry: Task<Void, Never>?
  isolated deinit { stop() }
  func start(_ session: ServerSession) {
    guard paths == nil else { return }
    let isConnecting: @MainActor () -> Bool = {
      switch session.connection.phase {
      case .discovering, .connecting, .signingIn, .awaitingBrowserLogin: true
      case .disconnected, .signInRequired, .connected, .failed: false
      }
    }
    let waitsForApp: @MainActor () -> Bool = {
      switch session.connection.health.reachability {
      case .offline, .unreachable: true
      default: false
      }
    }
    paths = Task {
      var previous: NetworkPath?
      for await path in NetworkPathMonitor.paths() {
        defer { previous = path }
        if path.isReturn(after: previous), session.showsSessions, !isConnecting() {
          session.reconnect()
        }
      }
    }
    reachability.bind(waitsForApp) { [weak self] needed in
      self?.retry?.cancel()
      self?.retry =
        needed
        ? Task {
          var attempt = 0
          while !Task.isCancelled {
            attempt += 1
            let delay = Duration.seconds(min(30, 1 << min(max(attempt, 1), 5)))
            guard (try? await Task.sleep(for: delay)) != nil, waitsForApp() else { return }
            if !isConnecting() { session.reconnect() }
          }
        } : nil
    }
  }
  func stop() {
    reachability.cancel()
    paths?.cancel()
    retry?.cancel()
    (paths, retry) = (nil, nil)
  }
}
/// What a window or scene shows for its ``ServerSession``.
public struct ServerRootView {
  fileprivate let session: ServerSession
  @NativeValue fileprivate var selection: NavTarget?
  fileprivate let isWindowFocused: Bool
  fileprivate let openInNewWindow: IDAction?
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
  private let (route, signIn, brand) = (Watch(), Watch(), Watch())
  private let (reconnect, brandingLogo) = (ServerReconnectWatch(), NativeValue<Data?>.local(nil))
  private var (brandingPath, brandingLoad): (String?, Task<Void, Never>?) = (nil, nil)
  private var (approvals, imports): (ApprovalLinkPresentation?, ImportReviewPresenter?) = (nil, nil)
  private var (input, context, attached): (ServerRootView?, ViewContext, Bool) = (
    nil, .init(), false
  )
  override init(frame: CGRect) {
    super.init(frame: frame)
    attachmentDidChange = { [weak self] visible in
      guard let self, attached != visible else { return }
      attached = visible
      if let input, visible {
        reconnect.start(input.session)
        if input.session.showsSessions { present() }
      } else {
        reconnect.stop()
        imports?.stop()
        approvals = nil
      }
    }
  }
  isolated deinit { brandingLoad?.cancel() }
  func apply(_ root: ServerRootView, in values: ViewContext) {
    let session = root.session
    if input?.session !== session {
      reconnect.stop()
      imports?.stop()
      brandingLoad?.cancel()
      (brandingPath, brandingLoad, brandingLogo.value) = (nil, nil, nil)
      (imports, approvals, content) = (
        ImportReviewPresenter(connection: session.connection), nil, nil
      )
    }
    (input, context, context.presentationAnchor) = (root, values, self)
    if attached { reconnect.start(session) }
    route.bind(
      key: ObjectIdentifier(session),
      { session.showsSessions },
      update: { [weak self] connected in
        guard let self else { return }
        if connected {
          showWorkspace(root)
          return
        }
        brand.cancel()
        imports?.stop()
        approvals = nil
        context.workspaceCommands?(nil)
        let (options, signIn) = (AppPlatform.authOptions(in: context), root.session.signIn)
        (content as? AuthScreenHost)?.update(options: options, in: context)
        self.signIn.start(
          key: ObjectIdentifier(signIn),
          { AuthFlowView(state: signIn.state, actions: signIn.actions, validator: .app) },
          deliver: { [weak self] auth in
            guard let self else { return }
            if let host = content as? AuthScreenHost {
              auth.update(host.authView)
            } else {
              let view = auth.makeView(options: options)
              view.identify("auth.flow")
              content = AuthScreenHost(authView: view, in: context)
            }
          })
      })
  }
  private func showWorkspace(_ root: ServerRootView) {
    signIn.cancel()
    if content is AuthScreenHost { content = nil }
    let connection = root.session.connection
    brand.start(key: ObjectIdentifier(connection)) { [weak self, context] in
      var values = context
      guard let self else { return values }
      let branding = connection.pages?.offered?.branding
      let path = branding?.logoMain
      if brandingPath != path || (path != nil && brandingLoad == nil && connection.core != nil) {
        brandingLoad?.cancel()
        (brandingPath, brandingLogo.value) = (path, nil)
        brandingLoad = path.flatMap { path in
          connection.core.map { core in
            Task { [weak self] in
              do {
                let image = Data(try await core.brandingLogo(path: path))
                if !Task.isCancelled { self?.brandingLogo.value = image }
              } catch  where !Task.isCancelled {
                Logger(subsystem: "ai.omnigent.app", category: "branding").error(
                  "Could not read the server's logo: \(error.localizedDescription, privacy: .public)"
                )
              } catch {}
            }
          }
        }
      }
      values.appBranding = branding.map {
        AppBranding(appName: $0.appName, logo: brandingLogo.value, poweredBy: $0.poweredBy)
      }
      return values
    } deliver: { [weak self] values in
      guard let self else { return }
      mount(
        ConnectedServerView(
          session: root.session, selection: root.$selection, isWindowFocused: root.isWindowFocused,
          openInNewWindow: root.openInNewWindow, tabContext: root.tabContext,
          serverSwitching: root.serverSwitching), in: values)
      if attached { present() }
    }
  }
  private func present() {
    guard let input else { return }
    if approvals == nil {
      let session = input.session
      approvals = ApprovalLinkPresentation(session: session) { [weak self] sessionID in
        Task { [weak self] in
          let destination = await session.showLinkedSession(sessionID)
          if self?.input?.session === session { self?.input?.selection = destination }
        }
      }
    }
    approvals?.update(in: context)
    imports?.update(in: context)
  }
}
private final class AuthScreenHost: NativeLayoutView {
  let authView: AuthView
  private let backdrop: ThemeBackdrop
  #if os(macOS)
    private weak var titledWindow: NSWindow?
    private var savedTransparency = false
    private var savedSeparator: NSTitlebarSeparatorStyle = .automatic
    private var pendingTitlebar: Task<Void, Never>?
  #endif
  init(authView: AuthView, in context: ViewContext) {
    (self.authView, backdrop) = (authView, ThemeBackdrop(.canvas, in: context))
    super.init(frame: .zero)
    addSubview(backdrop)
    addSubview(authView)
  }
  func update(options: AuthViewOptions, in context: ViewContext) {
    backdrop.configure(.canvas, in: context)
    authView.options = options
  }
  #if os(macOS)
    isolated deinit { pendingTitlebar?.cancel() }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
      if newWindow == nil {
        pendingTitlebar?.cancel()
        pendingTitlebar = nil
        if let win = titledWindow {
          if win.toolbar == nil {
            win.titlebarAppearsTransparent = savedTransparency
            win.titlebarSeparatorStyle = savedSeparator
          }
          titledWindow = nil
        }
      }
      super.viewWillMove(toWindow: newWindow)
    }
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      pendingTitlebar?.cancel()
      pendingTitlebar = nil
      guard let win = unsafe window, titledWindow !== win, win.toolbar == nil else { return }
      // Defer past `NSWindow.setContentViewController` so AppKit finishes ordering `contentView`
      // behind `NSTitlebarContainerView` before toggling titlebar transparency.
      pendingTitlebar = Task { @MainActor [weak self, weak win] in
        guard let self, let win, !Task.isCancelled,
          unsafe self.window === win, self.titledWindow !== win, win.toolbar == nil
        else { return }
        (self.titledWindow, self.savedTransparency, self.savedSeparator) = (
          win, win.titlebarAppearsTransparent, win.titlebarSeparatorStyle
        )
        (win.titlebarAppearsTransparent, win.titlebarSeparatorStyle) = (true, .none)
      }
    }
  #endif
}
struct ConnectionIssuesBanner {
  let connection: ConnectionStore
  var retry: VoidAction?
  func makeView(in context: ViewContext = .init()) -> NativeView {
    let status = ObservedContent {
      Self.status(connection.health)
    } render: {
      $0.map { ConnectionStatusBanner(state: $0, retry: retry).makeView(in: context) }
    }
    let issue = ObservedContent { () -> String? in
      let issues = connection.issues.filter { !$0.error.isConnectivityProblem }
      guard let issue = issues.last else { return nil }
      return issues.count > 1
        ? "\(issue.error.message) (\(issues.count) problems)" : issue.error.message
    } render: {
      $0.map {
        TabFailureBanner(message: $0, dismiss: connection.dismissIssues).makeView(
          in: context, identifier: "connection.issue", buttonID: "issues.dismiss")
      }
    }
    return NativeStack(views: [status, issue]).named("connection.issues")
  }
  static func status(_ health: ConnectionHealth) -> ConnectionBannerState? {
    if health.showsReconnected { return .reconnected }
    return switch health.visibleDisruption {
    case .online, .offline, nil: nil
    case .reconnecting(let reason, _): .reconnecting(detail: ConnectionReason.text(reason))
    case .unreachable(let error): .unreachable(detail: ConnectionReason.text(error))
    }
  }
  static func showsOutage(_ health: ConnectionHealth) -> Bool {
    switch health.visibleDisruption {
    case .reconnecting, .unreachable: true
    case .online, .offline, nil: false
    }
  }
}
struct TabFailureBanner {
  let message: String
  let dismiss: VoidAction
  func makeView(
    in context: ViewContext, identifier: String = "tab-failure",
    buttonID: String = "tab-failure.dismiss"
  ) -> NativeView {
    let dismissButton = ContentAction("Dismiss", in: context, action: dismiss)
    #if os(macOS)
      dismissButton.refusesFirstResponder = true
    #endif
    let line = NativeStack.filling(
      .horizontal, spacing: 10, insets: .init(horizontal: 12, vertical: 6),
      fill: contentCaption(
        message, symbol: "exclamationmark.triangle", in: context, color: .errorRed, selectable: true
      ), tail: [dismissButton.named(buttonID)])
    line.backdrop = ThemeBackdrop(.bar, in: context)
    return line.named(identifier)
  }
}
struct DeviceUIFeatureSheet {
  let pages: PagesStore
  func makeView(in context: ViewContext) -> NativeView {
    NativeScrollPane(
      content: ObservedContent {
        let section = context.formSection()
        for feature in LocalUIFeature.allCases {
          guard let server = pages.featureDefault(feature) else { continue }
          section.append(
            context.formChoice(
              feature.title,
              selection: NativeValue(
                get: { pages.override(for: feature) }, set: { pages.setOverride($0, for: feature) }),
              options: [
                (.automatic, "Automatic (\(server.enabled ? "On" : "Off"))"), (.enabled, "On"),
                (.disabled, "Off"),
              ], identifier: "feature-\(feature.rawValue)"))
        }
        let canReset = LocalUIFeature.allCases.contains { pages.override(for: $0) != .automatic }
        return NativeStack(
          spacing: 12, insets: .init(16),
          views: [
            section,
            context.formDetail("Automatic follows this server. Your choices apply on this device."),
            ContentAction("Reset all to Automatic", in: context.enabled(canReset)) {
              pages.clearUIFeatureOverrides()
            }.named("reset-ui-features"),
          ])
      })
  }
}
extension ListStore { func title(of id: String) -> String? { sessionWithoutActivity(id)?.title } }

/// Servers whose desktop onboarding just connected this Mac as a host.
@MainActor @Observable public final class ImportReviewRequests {
  /// The app's requests.
  public static let shared = ImportReviewRequests()
  private var servers: Set<String> = []
  /// Asks `serverURL`'s window for the review.
  public func request(_ serverURL: String) { servers.insert(ServerChoice.normalizedID(serverURL)) }
  /// Whether `serverURL`'s window owes a review.
  public func isRequested(_ serverURL: String) -> Bool {
    servers.contains(ServerChoice.normalizedID(serverURL))
  }
  /// The review was shown.
  public func done(_ serverURL: String) { servers.remove(ServerChoice.normalizedID(serverURL)) }
}
final class ImportReviewPresenter {
  let connection: ConnectionStore
  private let (requests, phase) = (Watch(), Watch())
  private var (sheet, load, store): (NativeSheet?, Task<Void, Never>?, ImportReviewStore?) = (
    nil, nil, nil
  )
  init(connection: ConnectionStore) { self.connection = connection }
  isolated deinit { load?.cancel() }
  func update(in context: ViewContext) {
    requests.bind(
      key: ObjectIdentifier(connection),
      { [connection] () -> String? in
        guard let server = connection.connectedServer?.baseUrl,
          connection.pages?.offered?.importReview == true,
          ImportReviewRequests.shared.isRequested(server)
        else { return nil }
        return server
      },
      update: { [weak self] server in
        guard let self, let server, sheet == nil else { return }
        guard let host = connection.sessionList.thisMachineHostID(),
          UserDefaults.standard.object(forKey: "omnigent:imports-reviewed:\(host)") == nil
        else {
          ImportReviewRequests.shared.done(server)
          return
        }
        guard let review = connection.importReview(hostID: host) else { return }
        store = review
        sheet = context.presentSheet(
          "Your setup is ready", size: CGSize(width: 520, height: 520), showsDone: false,
          onDismiss: { [weak self, weak review] in
            guard let self, let review, store === review else { return }
            sheet = nil
            stopReview()
            UserDefaults.standard.set(
              Date.now.ISO8601Format(), forKey: "omnigent:imports-reviewed:\(host)")
            ImportReviewRequests.shared.done(server)
          },
          content: { [phase] values in
            let slot = Slot()
            phase.bind { () -> ImportReviewPhase in
              switch review.phase {
              case .connecting: .connecting
              case .checking: .checking
              case .failed(let message): .failed(message)
              case .loaded(let report):
                .loaded(
                  hostName: report.hostName,
                  harnesses: report.harnesses.map {
                    ImportReviewHarnessState(
                      id: $0.harness, label: $0.label, credential: $0.credential,
                      mcpServers: $0.mcpServers, skills: $0.skills, plugins: $0.plugins,
                      notices: $0.notices)
                  })
              }
            } update: { [weak slot] latest in
              slot?.mount(
                ImportReviewView(
                  phase: latest,
                  seeMore: context.openSettingsAt.map { open in
                    {
                      values.dismiss()
                      open(.server(url: server, pane: .harnesses))
                    }
                  }, confirm: values.dismiss), in: values)
            }
            return slot
          })
        if sheet != nil { load = Task { await review.load() } } else { stopReview() }
      })
  }
  private func stopReview() {
    phase.cancel()
    load?.cancel()
    (load, store) = (nil, nil)
  }
  func stop() {
    requests.cancel()
    stopReview()
    sheet?.dismiss()
    sheet = nil
  }
}
