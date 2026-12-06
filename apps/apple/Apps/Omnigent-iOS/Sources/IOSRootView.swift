import OSLog
import OmnigentAppUI
import OmnigentAuthUI
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentServices
import OmnigentStores
import OmnigentUIComponents
import SwiftUI

/// The iPhone and iPad root: the same assembly as the Mac windows, one per scene. The split view
/// collapses to a stack on compact width. The last server is reconnected on launch; an iPad
/// window opened with a ``PhoneWindowRequest`` connects to its server instead.
struct IOSRootView: View {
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
        isDemo: Self.isDemoLaunch)
    } catch {
      Logger(subsystem: "ai.omnigent.ios", category: "app").error(
        "Tabs will not be saved: \(error.localizedDescription, privacy: .public)")
      return nil
    }
  }()

  /// What opened this window; `nil` for the first window and those the system opens.
  let request: PhoneWindowRequest?

  @State private var directSession: ServerSession?
  @State private var demoLoadError: String?
  @State private var pairedSession: ServerSession?
  @State private var pairing: ConfirmedPhonePairing?
  private var session: ServerSession? { pairedSession ?? directSession }
  private var confirmedPairing: ConfirmedPhonePairing? {
    pairing.flatMap { PhoneRelayPairingController.shared.pairing(for: $0.link.serverURL) }
  }
  @State private var selection: SidebarDestination?
  /// The server the launch is reconnecting to, until that connect returns: links to it wait
  /// for it, links to another server supersede it.
  @State private var restoringServer: URL?
  /// The launch is reconnecting to the last server and the core has not reported progress yet.
  @State private var isRestoring = false
  /// The scene has been on screen, so leaving the background later is a return.
  @State private var hasBeenActive = false
  @State private var serverCommandRelay = FocusedActionsRelay<ServerCommandActions>()
  /// The scene's stable id, so iPad windows each restore their own page.
  @SceneStorage("omnigent.tabs.window") private var windowID = ""
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.openWindow) private var openWindow
  @Environment(\.supportsMultipleWindows) private var supportsMultipleWindows

  var body: some View {
    Group {
      // Until a launch reconnect reports progress, the server list would flash before the app.
      if let demoLoadError {
        ContentUnavailableView(
          "Offline demo unavailable", systemImage: "exclamationmark.triangle",
          description: Text(demoLoadError))
      } else if let pairing, confirmedPairing?.id != pairing.id {
        ProgressView("Opening Mac workspace…")
      } else if let pairing, let pairedSession, !pairedSession.isSignedIn {
        pairedConnectionStatus(pairedSession, pairing: pairing)
      } else if let session, !(isRestoring && session.signIn.state.phase == .disconnected) {
        // Read state marks a session seen only while the scene is on screen.
        ServerRootView(
          session: session, selection: $selection, isWindowFocused: scenePhase == .active,
          openInNewWindow: openInNewWindow(session),
          tabContext: TabWindowContext(
            window: UUID(uuidString: windowID) ?? UUID(), persistence: Self.tabPersistence,
            browser: IOSBrowser.tabs),
          serverSwitching: session.isDemo ? nil : serverSwitching(session)
        )
        .id(ObjectIdentifier(session))
      } else {
        ProgressView()
      }
    }
    .shortWindowsStayCompact()
    .onChange(of: scenePhase, initial: true) { previous, phase in
      // Back from the background: streams reopen and reconcile. A launch, even one that starts
      // in the background to open a link, is not a return; the first connect opens the streams.
      // Offline, the return tries the server again.
      if SceneReturn.isReturn(from: previous, to: phase, hasBeenActive: hasBeenActive),
        session?.showsSessions == true
      {
        session?.reconnect()
      }
      if phase == .active, !hasBeenActive { hasBeenActive = true }
      // iOS may end a backgrounded app without notice: save the tabs and drafts now.
      if phase == .background, previous != .background {
        Self.tabPersistence?.flush()
        ComposerDraftArchive.shared?.flush()
        saveUnsavedFiles()
      }
    }
    // Inside the supervision, so settings links reach its Settings screen.
    .phoneDeepLinks(
      session: session, restoringServer: restoringServer, selection: $selection,
      knownServers: knownServers, switchServer: { switchServer(to: $0) },
      launchLink: request == nil ? Self.launchLink : nil
    )
    .phoneSupervision(
      PhoneAppDelegate.supervision, session: session, selection: $selection,
      scenePhase: scenePhase,
      onPair: { link in
        guard !Self.isDemoLaunch else { return }
        selectPairing(PhoneRelayPairingController.shared.pairing(for: link.serverURL))
      }
    )
    .onChange(of: confirmedPairing?.id) {
      guard pairing?.id != confirmedPairing?.id else { return }
      selectPairing(confirmedPairing)
    }
    .task(id: pairing?.id) {
      guard let pairing, let pairedSession else { return }
      await pairedSession.signIn.connectNow(pairing.link.serverURL.absoluteString)
    }
    .task { await start() }
    .focusedSceneValue(\.serverCommands, serverCommandRelay.publish(session.map(serverCommands)))
    #if DEBUG
      // Measurement hooks (docs/performance.md): a session as its deep link opens it (without
      // the system's "Open in" prompt), New Session, and back to the session list.
      .perfHooks(["open", "newsession", "list"]) { hook in
        switch hook {
        case "open": if let id = PerfDriver.requestedSession() { selection = .session(id) }
        case "list": selection = nil
        default: selection = .newSession
        }
      }
    #endif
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

  private func start() async {
    guard session == nil else { return }
    let isNewWindow = UUID(uuidString: windowID) == nil
    if isNewWindow {
      windowID = (request?.window ?? UUID()).uuidString
    }
    if isNewWindow, let sessionID = request?.sessionID { selection = .session(sessionID) }
    if Self.isDemoLaunch {
      do {
        let demo = try ServerSession.demo()
        directSession = demo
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
      isRestoring = true
      restoringServer = URL(string: server)
      await session.signIn.connectNow(server)
      isRestoring = false
      restoringServer = nil
    }
    #if DEBUG
      if request == nil { runLaunchChecks(session) }
    #endif
  }

  @ViewBuilder private func pairedConnectionStatus(
    _ session: ServerSession, pairing: ConfirmedPhonePairing
  ) -> some View {
    let problem: String? =
      switch session.signIn.state.phase {
      case .failed(_, let error): error.message
      case .signInRequired: "Sign in on your Mac and start sharing the workspace again."
      default: session.signIn.flowError?.message
      }
    if let problem {
      ContentUnavailableView {
        Label("Mac workspace unavailable", systemImage: "laptopcomputer")
      } description: {
        Text(problem)
      } actions: {
        Button("Retry") { session.signIn.connect(pairing.link.serverURL.absoluteString) }
        Button("Disconnect") { disconnectPairing() }
      }
    } else {
      ProgressView("Opening Mac workspace…")
    }
  }

  private func selectPairing(
    _ next: ConfirmedPhonePairing?, opening destination: SidebarDestination? = nil
  ) {
    guard pairing?.id != next?.id else { return }
    pairedSession?.connection.disconnect()
    pairedSession = next.map(ServerSession.paired)
    pairing = next
    selection = destination
  }

  private func disconnectPairing() {
    guard let pairing, let origin = PhoneRelayLink.origin(for: pairing.link.serverURL) else {
      return
    }
    PhoneRelayPairingController.shared.disconnect(origin)
    selectPairing(nil)
  }

  /// Debug builds launched with `-OmnigentOpenURL <link>` open the link as the system would,
  /// without its "Open in" prompt, for simulator checks.
  private static var launchLink: URL? {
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
    session.signIn.onServerChange = { url in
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
    session.signIn.forgetServer = { url in
      var recents = defaults.stringArray(forKey: Self.recentServersKey) ?? []
      recents.removeAll { $0 == url }
      defaults.set(recents, forKey: Self.recentServersKey)
      session.signIn.directory = ServerDirectory(recentServers: recents)
    }
  }
}

// MARK: Servers and windows

extension IOSRootView {
  /// The servers the user connected to, most recent first: the sidebar's switcher and the
  /// servers deep links open without asking.
  var knownServers: [URL] {
    directSession?.signIn.directory.recentServers.compactMap(URL.init(string:)) ?? []
  }

  /// The sidebar's server menu: recents, Connect to New Server (the server list, where a recent
  /// server can also be forgotten) and, with accounts, Sign Out.
  func serverSwitching(_ session: ServerSession) -> ServerSwitching {
    ServerSwitching(
      servers: knownServers, switchTo: { switchServer(to: $0) }, addServer: { changeServer() })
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
      actions.changeServer = { changeServer() }
    }
    if case .connected(server: let account) = session.signIn.state.phase, account.canSignOut {
      let signIn = session.signIn.actions
      actions.signOut = { signIn.signOut() }
    }
    if session.isSignedIn {
      let selection = $selection
      actions.newSession = { selection.wrappedValue = .newSession }
    }
    if supportsMultipleWindows {
      let openWindow = openWindow
      let server = session.connectedURL?.absoluteString
      actions.newWindow = { openWindow(value: PhoneWindowRequest(serverURL: server)) }
    }
    return actions
  }

  /// iPad's Open in New Window: a window on this server showing the session. `nil` on iPhone.
  func openInNewWindow(_ session: ServerSession) -> (@MainActor (String) -> Void)? {
    guard supportsMultipleWindows else { return nil }
    let openWindow = openWindow
    return { sessionID in
      openWindow(
        value: PhoneWindowRequest(
          serverURL: session.connectedURL?.absoluteString, sessionID: sessionID))
    }
  }
}
