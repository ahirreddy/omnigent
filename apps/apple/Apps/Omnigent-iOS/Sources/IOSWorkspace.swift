import OSLog
import Observation
import OmnigentAppUI
import OmnigentAuthUI
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentServices
import OmnigentStores
import OmnigentUIComponents
import UIKit

/// Connection and restoration state owned by one scene.
@Observable final class IOSWorkspace {
  static let lastServerKey = "omnigent.lastServer"
  static let recentServersKey = "omnigent.recentServers"
  static let isDemoLaunch = ProcessInfo.processInfo.arguments.contains("-OmnigentDemo")

  /// Saves each session's tabs and each scene's page; `nil` when Application Support is
  /// unavailable.
  static let tabPersistence: TabPersistence? = {
    do {
      // UI tests pass `-OmnigentTabsDirectory <path>` to start without saved tabs.
      if let directory = UserDefaults.standard.string(forKey: "OmnigentTabsDirectory") {
        return TabPersistence(directory: URL(filePath: directory))
      }
      return try TabPersistence.applicationSupport(
        bundleID: Bundle.main.bundleIdentifier ?? "ai.omnigent.ios",
        isDemo: IOSWorkspace.isDemoLaunch)
    } catch {
      Logger(subsystem: "ai.omnigent.ios", category: "app").error(
        "Tabs will not be saved: \(error.localizedDescription, privacy: .public)")
      return nil
    }
  }()

  /// What opened this window; `nil` for the first window and those the system opens.
  let request: PhoneWindowRequest?

  private let windowID: UUID
  private var directSession: ServerSession?
  private(set) var demoLoadError: String?
  private(set) var pairedSession: ServerSession?
  private(set) var pairing: ConfirmedPhonePairing?
  private var pairingTask: Task<Void, Never>?
  private let pairingChanges = NativeObservation()
  var session: ServerSession? { pairedSession ?? directSession }
  var selection: SidebarDestination? {
    get { tabRestoration.navigation.selection }
    set { tabRestoration.navigation.selection = newValue }
  }

  var selectionBinding: NativeValue<SidebarDestination?> {
    let navigation = tabRestoration.navigation
    return NativeValue(get: { navigation.selection }, set: { navigation.selection = $0 })
  }

  private(set) var restoringServer: URL?
  private(set) var hasBeenActive = false
  private(set) var phase = SceneReturn.Phase.inactive
  private let tabRestoration = WindowTabRestoration()
  var tabContext: TabWindowContext {
    TabWindowContext(window: windowID, persistence: Self.tabPersistence, browser: IOSBrowser.tabs)
  }
  var restorationActivity: NSUserActivity {
    let url = session?.targetURL ?? restoringServer
    return PhoneWindowRequest(window: windowID, serverURL: url?.absoluteString).activity(
      restoring: true)
  }

  init(request: PhoneWindowRequest?) {
    self.request = request
    windowID = request?.window ?? UUID()
    if let id = request?.sessionID { selection = .session(id) }
  }

  func transition(to next: SceneReturn.Phase) {
    let previous = phase
    guard previous != next else { return }
    phase = next
    if SceneReturn.isReturn(from: previous, to: next, hasBeenActive: hasBeenActive),
      session?.showsSessions == true
    {
      session?.reconnect()
    }
    if next == .active { hasBeenActive = true }
    if next == .background {
      Self.tabPersistence?.flush()
      ComposerDraftArchive.shared?.flush()
      saveUnsavedFiles()
    }
  }

  func disconnect() {
    tabRestoration.stop()
    pairingChanges.cancel()
    pairingTask?.cancel()
  }

  /// iOS may end a backgrounded app: saves the scene's unsaved file edits, asking for the time
  /// the saves need.
  private func saveUnsavedFiles() {
    guard let session, !session.unsavedFilePaths.isEmpty else { return }
    let application = UIApplication.shared
    let task = application.beginBackgroundTask(withName: "Save unsaved files")
    Task {
      await session.saveUnsavedFiles()
      if task != .invalid { application.endBackgroundTask(task) }
    }
  }

  func start() async {
    guard session == nil else { return }
    pairingChanges.bind { [weak self] in
      self?.confirmedPairing?.id
    } update: { [weak self] current in
      guard let self, pairing?.id != current else { return }
      selectPairing(confirmedPairing)
    }
    if Self.isDemoLaunch {
      do {
        let demo = try ServerSession.demo()
        directSession = demo
        restoreTabs(in: demo)
        await demo.signIn.connectNow(ServerSession.demoServerURL)
        #if DEBUG
          if request == nil { runLaunchChecks(demo) }
        #endif
      } catch {
        demoLoadError = error.localizedDescription
      }
      return
    }
    let session = ServerSession.live(keychain: KeychainModeSelection.current())
    bindRecents(session)
    self.directSession = session
    restoreTabs(in: session)
    let defaults = UserDefaults.standard
    // An empty value at launch means there is no server to restore.
    let server =
      request?.serverURL
      ?? defaults.string(forKey: Self.lastServerKey).flatMap { $0.isEmpty ? nil : $0 }
    if let server, let url = URL(string: server),
      let confirmed = PhoneRelayPairingController.shared.pairing(for: url)
    {
      selectPairing(confirmed, opening: selection)
    } else if let server, let url = URL(string: server),
      !PhoneRelayRoutes.shared.isPaired(serverURL: url)
    {
      restoringServer = url
      await session.signIn.connectNow(server)
      restoringServer = nil
    }
    #if DEBUG
      if request == nil { runLaunchChecks(session) }
    #endif
  }

  var confirmedPairing: ConfirmedPhonePairing? {
    pairing.flatMap { PhoneRelayPairingController.shared.pairing(for: $0.link.serverURL) }
  }

  func pair(_ link: PhoneRelayLink) {
    guard !Self.isDemoLaunch else { return }
    selectPairing(PhoneRelayPairingController.shared.pairing(for: link.serverURL))
  }

  private func selectPairing(
    _ next: ConfirmedPhonePairing?, opening destination: SidebarDestination? = nil
  ) {
    guard pairing?.id != next?.id else { return }
    pairing = next
    selection = destination
    openPairing(next)
  }

  func retryPairing() {
    guard let pairing, pairing.id == confirmedPairing?.id, pairedSession?.isSignedIn == false else {
      return
    }
    openPairing(pairing)
  }

  // A late failure from the old core must not replace the next attempt’s progress or workspace.
  private func openPairing(_ next: ConfirmedPhonePairing?) {
    pairingTask?.cancel()
    pairingTask = nil
    pairedSession?.connection.disconnect()
    pairedSession = next.map(ServerSession.paired)
    if let session { restoreTabs(in: session) }
    if let next, let pairedSession {
      pairingTask = Task {
        guard !Task.isCancelled else { return }
        await pairedSession.signIn.connectNow(next.link.serverURL.absoluteString)
      }
    }
  }

  func disconnectPairing() {
    guard let pairing, let origin = PhoneRelayLink.origin(for: pairing.link.serverURL) else {
      return
    }
    PhoneRelayPairingController.shared.disconnect(origin)
    selectPairing(nil)
  }

  /// Debug builds launched with `-OmnigentOpenURL <link>` open the link as the system would,
  /// without its "Open in" prompt, for simulator checks.
  static var launchLink: URL? {
    #if DEBUG
      UserDefaults.standard.string(forKey: "OmnigentOpenURL").flatMap(URL.init(string:))
    #else
      nil
    #endif
  }

  #if DEBUG
    /// Debug builds launched with `-OmnigentOpenWindow <session>` open the session in a new iPad
    /// window, for simulator checks.
    private func runLaunchChecks(_ session: ServerSession) {
      if let sessionID = UserDefaults.standard.string(forKey: "OmnigentOpenWindow") {
        openInNewWindow(session)?(sessionID)
      }
    }
  #endif

  /// Keeps the recent servers (the sign-in list and the sidebar's switcher) and the server the
  /// next launch reconnects to.
  private func bindRecents(_ session: ServerSession) {
    let defaults = UserDefaults.standard
    session.signIn.directory = ServerDirectory(
      recentServers: defaults.stringArray(forKey: Self.recentServersKey) ?? [])
    session.signIn.onServerChange = { [weak self, weak session] url in
      guard let self, let session else { return }
      guard let url else {
        defaults.removeObject(forKey: Self.lastServerKey)
        selection = nil
        return
      }
      defaults.set(url.absoluteString, forKey: Self.lastServerKey)
      var recents = defaults.stringArray(forKey: Self.recentServersKey) ?? []
      recents.removeAll { $0 == url.absoluteString }
      recents.insert(url.absoluteString, at: 0)
      defaults.set(Array(recents.prefix(10)), forKey: Self.recentServersKey)
      session.signIn.directory = ServerDirectory(recentServers: recents)
    }
    session.signIn.forgetServer = { [weak session] url in
      guard let session else { return }
      var recents = defaults.stringArray(forKey: Self.recentServersKey) ?? []
      recents.removeAll { $0 == url }
      defaults.set(recents, forKey: Self.recentServersKey)
      session.signIn.directory = ServerDirectory(recentServers: recents)
    }
  }
}

// MARK: Servers and windows

extension IOSWorkspace {
  /// Keep one observer per scene across connection status screens and layout changes.
  private func restoreTabs(in session: ServerSession) {
    tabRestoration.start(session: session, context: tabContext)
  }

  /// The servers the user connected to, most recent first: the sidebar's switcher and the
  /// servers deep links open without asking.
  var knownServers: [URL] {
    directSession?.signIn.directory.recentServers.compactMap(URL.init(string:)) ?? []
  }

  /// The sidebar's server menu: recents, Connect to New Server (the server list, where a recent
  /// server can also be forgotten) and, with accounts, Sign Out.
  func serverSwitching(_ session: ServerSession) -> ServerSwitching {
    ServerSwitching(
      servers: knownServers, switchTo: { [weak self] in self?.switchServer(to: $0) },
      addServer: { [weak self] in self?.changeServer() })
  }

  /// Moves this scene to `url`, unless it is already signed in there.
  func switchServer(to url: URL) {
    guard let session, !session.isDemo else { return }
    if session.isSignedIn, ServerSession.sameServer(session.connectedURL, url) { return }
    if let confirmed = PhoneRelayPairingController.shared.pairing(for: url) {
      selectPairing(confirmed)
      return
    }
    disconnectPairing()
    guard let directSession else { return }
    directSession.connection.disconnect()
    selection = nil
    directSession.signIn.connect(url.absoluteString)
  }

  /// Leaves the server for the server list, which the next launch shows too.
  func changeServer() {
    guard !Self.isDemoLaunch else { return }
    disconnectPairing()
    guard let session = directSession else { return }
    session.connection.disconnect()
    selection = nil
    UserDefaults.standard.removeObject(forKey: Self.lastServerKey)
  }

  /// The hardware-keyboard menus' Reconnect, Change Server and Sign Out.
  func serverCommands(_ session: ServerSession) -> ServerCommandActions {
    var actions = ServerCommandActions()
    var failedServer: String?
    if case .failed(let serverURL, _) = session.connection.phase { failedServer = serverURL }
    if let server = session.connectedURL?.absoluteString ?? failedServer {
      actions.reconnect = { Task { await session.signIn.connectNow(server) } }
    }
    if session.targetURL != nil || failedServer != nil {
      actions.changeServer = { [weak self] in self?.changeServer() }
    }
    if case .connected(server: let account) = session.signIn.state.phase, account.canSignOut {
      let signIn = session.signIn.actions
      actions.signOut = { signIn.signOut() }
    }
    if session.isSignedIn {
      let selection = selectionBinding
      actions.newSession = { selection.value = .newSession }
    }
    if UIApplication.shared.supportsMultipleScenes {
      let server = session.connectedURL?.absoluteString
      actions.newWindow = { PhoneWindowRequest(serverURL: server).activate() }
    }
    return actions
  }

  /// New windows remain unavailable on a single-window device.
  func openInNewWindow(_ session: ServerSession) -> (@MainActor (String) -> Void)? {
    guard UIApplication.shared.supportsMultipleScenes else { return nil }
    return { sessionID in
      PhoneWindowRequest(serverURL: session.connectedURL?.absoluteString, sessionID: sessionID)
        .activate()
    }
  }
}
