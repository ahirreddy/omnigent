public import Foundation
public import Observation
public import OmnigentAuthUI
public import OmnigentCoreFFI
import OmnigentServices
public import OmnigentStores

/// Drives the sign-in UI for one ``ConnectionStore``.
@Observable
public final class SignInController {
  private var pendingConnection: (id: UUID, server: String)?

  /// The store this controller signs in.
  public let store: ConnectionStore
  /// The servers the picker offers.
  public var directory = ServerDirectory()
  /// The last server the user tried, kept on cancel and failure to prefill the picker.
  public private(set) var lastServerUrl: String?
  /// A one-off informational message, for example after signing out.
  public internal(set) var notice: String?
  /// A failure outside the core's phase, shown on the sign-in screen.
  public internal(set) var flowError: SignInError?
  /// The sign-in this controller started, while it runs.
  public internal(set) var method: SignInOption?
  /// Whether the accounts screen signs in or creates an account.
  public internal(set) var accountForm = AccountForm.signIn
  /// The server being signed in to, when it has no administrator yet.
  public internal(set) var unclaimedServer: ServerIdentity?
  /// An invite link that opened the app: Create Account opens with it until signed in.
  public internal(set) var inviteLink: String?
  /// This Mac's local server for "Get started locally"; `nil` where it cannot run.
  @ObservationIgnored public var localSetup: (any LocalSetupSource)?

  @ObservationIgnored var pairedConnect: (@MainActor (String) async throws -> ConnectedServer)?
  @ObservationIgnored var pairedDisconnect: (@MainActor () -> Void)?

  /// Removes a server from the recents.
  @ObservationIgnored public var forgetServer: @MainActor (String) -> Void = { _ in }
  /// Called after a connect resolved the canonical server.
  @ObservationIgnored public var onServerChange: @MainActor (URL?) -> Void = { _ in }
  /// Called once a connect, restore or sign-in reaches a signed-in server.
  @ObservationIgnored public var onSignedIn: @MainActor (ConnectedServer) -> Void = { _ in }

  @ObservationIgnored let opener: ExternalURLOpener
  @ObservationIgnored let accounts: RememberedAccounts
  @ObservationIgnored var browserTask: Task<Void, Never>?
  @ObservationIgnored var challenge: OidcChallenge?
  @ObservationIgnored var listener: LoopbackRedirectListener?
  @ObservationIgnored var makeListener: @MainActor () -> LoopbackRedirectListener = {
    AppPlatform.isMac
      ? LoopbackRedirectListener()
      : LoopbackRedirectListener(successMessage: "Signed in. You can return to Omnigent.")
  }
  @ObservationIgnored var databricksLoopbackPage = LoopbackPage.platformDefault
  @ObservationIgnored var authenticateInSheet: AuthenticateInSheet = SignInController.systemSheet()

  /// Creates a controller.
  public init(
    store: ConnectionStore, opener: ExternalURLOpener = .system,
    defaults: UserDefaults = .standard
  ) {
    self.store = store
    self.opener = opener
    accounts = RememberedAccounts(defaults: defaults)
  }

  /// Everything the sign-in UI renders.
  public var state: AuthViewState {
    AuthViewState(
      phase: phase, server: unclaimedServer, directory: directory, lastServerUrl: lastServerUrl,
      notice: notice, accountForm: accountForm, localSetup: localSetup?.state,
      inviteLink: inviteLink)
  }

  /// The actions the sign-in UI calls.
  public var actions: AuthActions {
    AuthActions(
      connect: { [weak self] in self?.connect($0) },
      submitCredentials: { [weak self] in self?.submit($0) },
      startBrowserSignIn: { [weak self] in self?.startBrowserSignIn($0) },
      cancel: { [weak self] in self?.cancel() },
      signOut: { [weak self] in self?.signOut() },
      retry: { [weak self] in self?.retry() },
      forgetServer: { [weak self] url in
        // A server removed from the app takes this device's saved copy of it along.
        self?.store.forgetSavedServer(url)
        self?.forgetServer(url)
      },
      createAccount: { [weak self] in self?.createAccount($0) },
      showAccountForm: { [weak self] in self?.showAccountForm($0) },
      inviteToken: { inviteTokenFromLink(text: $0) },
      checkServer: { [weak self] in await self?.checkServer($0) ?? .unreachable },
      localSetup: localSetup?.actions(connect: { [weak self] in self?.connect($0) }))
  }

  private var phase: SignInPhase {
    let phase = SignInPhase(store.phase, method: method)
    guard let flowError else {
      if case .disconnected = phase, let pendingConnection {
        return .discovering(serverUrl: pendingConnection.server)
      }
      return phase
    }
    switch phase {
    case .signInRequired(let baseUrl, let serverName, let mode, let methods, let reason):
      return .signInRequired(
        baseUrl: baseUrl, serverName: serverName, mode: mode, methods: methods,
        reason: reason ?? flowError)
    case .disconnected:
      return .failed(serverUrl: lastServerUrl ?? "", error: flowError)
    // A sign-in that failed after the server accepted it (for example saving the credential)
    // leaves the core's phase at signing in; show the failure instead of a spinner.
    case .signingIn(let baseUrl, _) where browserTask == nil && method == nil:
      return .failed(serverUrl: baseUrl, error: flowError)
    default:
      return phase
    }
  }

  /// Starts this Mac's server and connects to it, when it is the server last used.
  public func resumeLocalServer() {
    guard let localSetup, let last = directory.recentServers.first,
      LocalInstall.isLocalInstall(last)
    else { return }
    localSetup.actions(connect: { [weak self] in self?.connect($0) }).start()
  }

  /// Connects to `serverURL` as typed.
  public func connect(_ serverURL: String) {
    var trimmed = serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
    inviteLink = nil
    // A pasted invite link connects to its server and opens Create Account with it.
    if let server = Self.inviteServer(trimmed) {
      inviteLink = trimmed
      trimmed = server
    }
    lastServerUrl = trimmed
    notice = nil
    flowError = nil
    method = nil
    accountForm = inviteLink == nil ? .signIn : .register
    unclaimedServer = nil
    Task { await connectNow(trimmed) }
  }

  /// Connects and waits for the outcome.
  public func connectNow(_ serverURL: String) async {
    guard let core = store.core else {
      flowError = store.issues.last.map { SignInError($0.error) }
      return
    }
    let attempt = UUID()
    pendingConnection = (attempt, serverURL)
    defer { if pendingConnection?.id == attempt { pendingConnection = nil } }
    lastServerUrl = serverURL
    SidebarLoadSignposts.mark("connect")
    flowError = nil
    do {
      if let pairedConnect {
        let server = try await pairedConnect(serverURL)
        guard pendingConnection?.id == attempt, !Task.isCancelled else { return }
        signedInHere(server)
        await store.eventsSentSoFarApplied()
        return
      }
      let phase = try await core.connect(
        serverUrl: serverURL, expectedUserId: accounts.user(for: serverURL))
      guard pendingConnection?.id == attempt else { return }
      resolved(phase)
      // The result can precede the store's phase. Keep the picker closed until the UI has it.
      await store.eventsSentSoFarApplied()
    } catch {
      guard pendingConnection?.id == attempt else { return }
      let failure = thrownByCore(error)
      // A newer connect replaced this one; its own outcome is what the user sees.
      if case .InvalidState = failure, store.phase != .disconnected { return }
      // The core moves the phase to `failed` with this error; keep it visible if it did not.
      if case .failed = store.phase { return }
      // The local handshake can fail before the Mac makes any server request.
      if pairedConnect != nil, case .Transport(_, let message) = failure {
        flowError = SignInError(category: .transport, message: message)
        return
      }
      flowError = SignInError(failure)
    }
  }

  private func resolved(_ phase: ConnectionPhase) {
    let baseUrl: String
    switch phase {
    case .connected(let server):
      baseUrl = server.baseUrl
      accounts.remember(server)
      if let url = URL(string: baseUrl) { onServerChange(url) }
      signedInHere(server)
      return
    case .signInRequired(let url, _, _, _, _):
      baseUrl = url
      let needsSetup = store.core?.needsAccountSetup() ?? false
      unclaimedServer = needsSetup ? ServerIdentity(baseUrl: url, needsSetup: true) : nil
      accountForm = needsSetup ? .createAdmin : inviteLink == nil ? .signIn : .register
    default:
      return
    }
    if let url = URL(string: baseUrl) { onServerChange(url) }
  }

  private func submit(_ credentials: AccountCredentials) {
    runPasswordAuth {
      await self.store.signIn(username: credentials.username, password: credentials.password)
    }
  }

  func runPasswordAuth(_ authenticate: @escaping @MainActor () async -> ConnectedServer?) {
    flowError = nil
    notice = nil
    method = .password
    Task {
      await finishSignIn(authenticate)
      method = nil
    }
  }

  func finishSignIn(_ authenticate: @MainActor () async -> ConnectedServer?) async {
    let before = store.issues.count
    signedIn(await authenticate(), issuesBefore: before)
  }

  func signedIn(_ server: ConnectedServer?, issuesBefore: Int) {
    if let server {
      accounts.remember(server)
      signedInHere(server)
    } else {
      recordIssue(since: issuesBefore)
    }
  }

  private func retry() {
    if let lastServerUrl { connect(lastServerUrl) }
  }

  /// Connects again to the last server tried, as Retry on the failure screen does.
  public func reconnect() { retry() }

  func leaveForPairedWorkspace() {
    pendingConnection = nil
    stopBrowserSignIn()
    store.disconnect()
    lastServerUrl = nil
    method = nil
    flowError = nil
    onServerChange(nil)
  }

  private func signOut() {
    if let pairedDisconnect {
      pairedDisconnect()
      return
    }
    let host = store.connectedServer.map { ServerIdentity.hostLabel($0.baseUrl) }
    if let server = store.connectedServer { accounts.forget(server.baseUrl) }
    Task {
      // The sign-out's own failure, not the issues its events report on the way (a revoke the
      // server refused still signs out).
      if let failure = await store.signOut() {
        flowError = SignInError(failure)
      } else {
        notice = host.map { "You\u{2019}re signed out of \($0)." } ?? "You\u{2019}re signed out."
      }
    }
  }

  private func cancel() {
    pendingConnection = nil
    let wasSigningIn = browserTask != nil
    stopBrowserSignIn()
    flowError = nil
    method = nil
    switch store.phase {
    case .signingIn where wasSigningIn: notice = "Sign-in was cancelled."
    case .connected: return
    default:
      store.disconnect()
      onServerChange(nil)
    }
  }

  // MARK: Accounts

  func createAccount(_ request: AccountCreationRequest) {
    let invite: String? =
      if case .invited(let token) = request.kind { token } else { nil }
    runPasswordAuth {
      await self.store.createAccount(
        invite: invite, username: request.credentials.username,
        password: request.credentials.password)
    }
  }

  /// Opens Create Account with `link`, an invite to the server this controller connects to.
  public func openInvite(_ link: String) {
    inviteLink = link
    flowError = nil
    if store.connectedServer == nil { accountForm = .register }
  }

  nonisolated static func inviteServer(_ text: String) -> String? {
    guard inviteTokenFromLink(text: text) != nil, var components = URLComponents(string: text),
      components.scheme != nil, components.path.hasSuffix("/register")
    else { return nil }
    components.path.removeLast("/register".count)
    components.query = nil
    components.fragment = nil
    return components.string
  }

  func showAccountForm(_ form: AccountForm) {
    flowError = nil
    accountForm = form
  }

  func checkServer(_ serverURL: String) async -> ServerReachability {
    guard let core = store.core else { return .unreachable }
    do {
      let discovery = try await core.discoverServer(serverUrl: serverURL)
      // A 404 manifest still discovers; without a version or auth mode nothing says Omnigent.
      if discovery.serverVersion == nil && discovery.authMode == nil { return .reachable }
      return .omnigent(name: discovery.serverName)
    } catch {
      switch thrownByCore(error) {
      case .HttpStatus, .Decode: return .reachable
      default: return .unreachable
      }
    }
  }

  func signedInHere(_ server: ConnectedServer) {
    inviteLink = nil
    localSetup?.didSignIn(to: server.baseUrl)
    onSignedIn(server)
  }
}

/// This Mac's local server, as "Get started locally" uses it.
public protocol LocalSetupSource: AnyObject {
  var state: LocalSetupState { get }
  func actions(connect: @escaping @MainActor (String) -> Void) -> LocalSetupActions
  func didSignIn(to baseUrl: String)
}

// MARK: - Browser

// The platform half of each browser sign-in: the loopback listener and system browser (macOS,
// OIDC and Databricks), the sign-in sheet for a registered scheme, a Databricks HTTPS callback or
// a Databricks loopback redirect (iOS), and the browser-ticket page. The core runs the protocol;
// failures become the screen's banner.
extension SignInController {
  enum LoopbackPage {
    case systemBrowser
    case sheet

    static var platformDefault: Self { AppPlatform.isMac ? .systemBrowser : .sheet }
  }

  static let unmatchedCallbackScheme = "ai.omnigent.loopback-sign-in"

  typealias AuthenticateInSheet =
    @MainActor (URL, WebAuthenticationCallback) async throws(WebAuthenticationError) -> URL

  static func systemSheet() -> AuthenticateInSheet {
    let presenter = WebAuthenticationPresenter()
    return { url, callback throws(WebAuthenticationError) in
      try await presenter.authenticate(
        url: url, callback: callback, anchorProvider: KeyWindowAnchorProvider())
    }
  }

  func startBrowserSignIn(_ option: SignInOption) {
    stopBrowserSignIn()
    flowError = nil
    notice = nil
    method = option
    browserTask = Task { [weak self] in
      await self?.runBrowserSignIn(option)
      self?.browserTask = nil
      self?.method = nil
    }
  }

  private func runBrowserSignIn(_ option: SignInOption) async {
    switch option {
    case .loopbackBrowser(let path):
      await loopbackSignIn(path: path)
    case .browser(let redirectUri):
      await sheetSignIn(redirectUri: redirectUri)
    case .browserTicket:
      await ticketSignIn()
    case .password:
      flowError = SignInError(category: .other, message: "Use the password form to sign in.")
    case .databricksWorkspace:
      await databricksSignIn()
    }
  }

  static func signInPage(_ address: String, of owner: String) throws(WebAuthenticationError) -> URL
  {
    guard let url = URL(string: address) else {
      throw .failed(message: "\(owner) sign-in page is not a URL: \(address)")
    }
    return url
  }

  private func recordIssue(since before: Int) {
    if store.issues.count > before, let issue = store.issues.last {
      flowError = SignInError(issue.error)
    }
  }

  private func handleSheetError(_ error: WebAuthenticationError) {
    switch error {
    case .cancelled: notice = "Sign-in was cancelled."
    case .failed(let message): flowError = SignInError(category: .oidc, message: message)
    }
  }

  private func databricksSignIn() async {
    if databricksUsesLoopback {
      await databricksLoopbackSignIn()
      return
    }
    let before = store.issues.count
    guard let challenge = store.beginDatabricksSignIn() else {
      recordIssue(since: before)
      return
    }
    await runSheetSignIn(
      address: challenge.authorizeUrl, owner: "The workspace",
      callback: .https(host: challenge.callbackHost, path: challenge.callbackPath),
      cancel: { store.cancelDatabricksSignIn(challenge) },
      complete: { await completeDatabricks(challenge, callbackURL: $0) })
  }

  private func runSheetSignIn(
    address: String, owner: String, callback: WebAuthenticationCallback,
    cancel: @MainActor () -> Void, complete: @MainActor (URL) async -> Void
  ) async {
    do {
      let url = try Self.signInPage(address, of: owner)
      await complete(try await authenticateInSheet(url, callback))
    } catch {
      cancel()
      handleSheetError(error)
    }
  }

  private var databricksUsesLoopback: Bool {
    guard case .signInRequired(_, _, _, let methods, _) = store.phase else { return false }
    return methods.contains { method in
      if case .databricksWorkspace(_, let loopback, _, _) = method { loopback } else { false }
    }
  }

  func beginDatabricks(
    port: UInt16, listener: LoopbackRedirectListener
  ) -> DatabricksChallenge? {
    let before = store.issues.count
    if let challenge = store.beginDatabricksSignIn(loopbackPort: port) { return challenge }
    listener.cancel()
    recordIssue(since: before)
    return nil
  }

  private func databricksLoopbackSignIn() async {
    let listener = makeListener()
    self.listener = listener
    let port: UInt16
    do {
      port = try Self.loopbackPort(of: try await listener.start(path: "/", host: "localhost"))
    } catch {
      listener.cancel()
      flowError = Self.listenerError(error)
      return
    }
    guard let challenge = beginDatabricks(port: port, listener: listener) else { return }
    switch databricksLoopbackPage {
    case .systemBrowser:
      await runLoopbackBrowserSignIn(
        authorizeURL: challenge.authorizeUrl, listener: listener,
        cancel: { store.cancelDatabricksSignIn(challenge) },
        complete: { await completeDatabricks(challenge, callbackURL: $0) })
    case .sheet:
      await databricksInSheet(challenge, listener: listener)
    }
  }

  private func runLoopbackBrowserSignIn(
    authorizeURL: String, listener: LoopbackRedirectListener,
    cancel: @MainActor () -> Void, complete: @MainActor (URL) async -> Void
  ) async {
    guard await openInBrowser(authorizeURL) else {
      cancel()
      listener.cancel()
      return
    }
    do {
      await complete(try await listener.waitForCallback())
    } catch {
      cancel()
      if error != .cancelled { flowError = Self.listenerError(error) }
    }
  }

  private func databricksInSheet(
    _ challenge: DatabricksChallenge, listener: LoopbackRedirectListener
  ) async {
    let page: URL
    do {
      page = try Self.signInPage(challenge.authorizeUrl, of: "The workspace")
    } catch {
      listener.cancel()
      store.cancelDatabricksSignIn(challenge)
      handleSheetError(error)
      return
    }
    let outcome = await Self.firstOf(
      listener: listener, sheet: authenticateInSheet, page: page,
      callback: .customScheme(Self.unmatchedCallbackScheme))
    if case .redirect(let callback) = outcome {
      await completeDatabricks(challenge, callbackURL: callback)
      return
    }
    store.cancelDatabricksSignIn(challenge)
    switch outcome {
    case .redirect, .listenerEnded(.cancelled): return
    case .listenerEnded(let error): flowError = Self.listenerError(error)
    case .sheetEnded(let error):
      if error != .cancelled || !Task.isCancelled { handleSheetError(error) }
    case .sheetReturned(let url):
      flowError = SignInError(
        category: .oidc, message: "The sign-in sheet returned an unexpected page: \(url)")
    }
  }

  enum LoopbackSheetOutcome: Equatable {
    case redirect(URL)
    case listenerEnded(LoopbackRedirectError)
    case sheetEnded(WebAuthenticationError)
    case sheetReturned(URL)
  }

  static func firstOf(
    listener: LoopbackRedirectListener, sheet: @escaping AuthenticateInSheet, page: URL,
    callback: WebAuthenticationCallback
  ) async -> LoopbackSheetOutcome {
    await withTaskGroup(of: LoopbackSheetOutcome.self) { group in
      group.addTask {
        do throws(LoopbackRedirectError) {
          return .redirect(try await listener.waitForCallback())
        } catch {
          return .listenerEnded(error)
        }
      }
      group.addTask {
        do throws(WebAuthenticationError) {
          return .sheetReturned(try await sheet(page, callback))
        } catch {
          return .sheetEnded(error)
        }
      }
      let first = await group.next() ?? .listenerEnded(.cancelled)
      group.cancelAll()
      return first
    }
  }

  private func completeDatabricks(_ challenge: DatabricksChallenge, callbackURL: URL) async {
    await finishSignIn { await store.completeDatabricksSignIn(challenge, callbackURL: callbackURL) }
  }

  private func loopbackSignIn(path: String) async {
    guard AppPlatform.isMac else {
      flowError = SignInError(
        category: .other, message: "Loopback sign-in is only available on macOS (path \(path)).")
      return
    }
    let listener = makeListener()
    self.listener = listener
    let redirect: URL
    do {
      redirect = try await listener.start(path: path)
    } catch {
      flowError = Self.listenerError(error)
      return
    }
    guard let challenge = begin(redirectURI: redirect.absoluteString) else { return }
    await runLoopbackBrowserSignIn(
      authorizeURL: challenge.authorizeUrl, listener: listener,
      cancel: { store.cancelBrowserSignIn(challenge) },
      complete: { await complete(challenge, callbackURL: $0) })
  }

  private func sheetSignIn(redirectUri: String) async {
    guard let challenge = begin(redirectURI: redirectUri) else { return }
    await runSheetSignIn(
      address: challenge.authorizeUrl, owner: "The server's",
      callback: .customScheme(challenge.callbackScheme),
      cancel: { store.cancelBrowserSignIn(challenge) },
      complete: { await complete(challenge, callbackURL: $0) })
  }

  private func ticketSignIn() async {
    let before = store.issues.count
    await store.beginBrowserTicketSignIn()
    guard let login = store.browserLogin else {
      recordIssue(since: before)
      return
    }
    guard await openInBrowser(login.loginUrl) else { return }
    method = nil
    while store.browserLogin != nil {
      guard (try? await Task.sleep(for: .milliseconds(100))) != nil else { return }
    }
    if case .connected(let server) = store.phase {
      signedIn(server, issuesBefore: store.issues.count)
    }
  }

  private func begin(redirectURI: String) -> OidcChallenge? {
    let before = store.issues.count
    guard let challenge = store.beginBrowserSignIn(redirectURI: redirectURI) else {
      recordIssue(since: before)
      return nil
    }
    self.challenge = challenge
    return challenge
  }

  private func complete(_ challenge: OidcChallenge, callbackURL: URL) async {
    await finishSignIn {
      let server = await store.completeBrowserSignIn(challenge, callbackURL: callbackURL)
      self.challenge = nil
      return server
    }
  }

  private func openInBrowser(_ address: String) async -> Bool {
    guard let url = URL(string: address), await opener.open(url) else {
      flowError = SignInError(
        category: .other, message: "Could not open the sign-in page in your browser: \(address)")
      return false
    }
    return true
  }

  func stopBrowserSignIn() {
    browserTask?.cancel()
    browserTask = nil
    listener?.cancel()
    listener = nil
    if let challenge {
      store.cancelBrowserSignIn(challenge)
      self.challenge = nil
    }
  }

  static func loopbackPort(of redirect: URL) throws(LoopbackRedirectError) -> UInt16 {
    guard let port = redirect.port.flatMap({ UInt16(exactly: $0) }) else {
      throw .failed(message: "The sign-in listener has no port: \(redirect.absoluteString)")
    }
    return port
  }

  static func listenerError(_ error: LoopbackRedirectError) -> SignInError {
    let detail =
      switch error {
      case .failed(let message): message
      case .cancelled: "The sign-in was cancelled."
      case .alreadyStarted, .notStarted, .alreadyWaiting:
        "The sign-in listener is busy (\(error))."
      }
    return SignInError(
      category: .oidc, message: "Could not receive the browser sign-in: \(detail)")
  }
}
