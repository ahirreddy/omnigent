public import Foundation
public import Observation
public import OmnigentAuthUI
public import OmnigentCoreFFI
import OmnigentPlatform
public import OmnigentServices
public import OmnigentStores
import Security

#if os(macOS)
  public import OmnigentDesktop
#else
  import UIKit
#endif
/// Drives the sign-in UI for one ``ConnectionStore``.
@Observable public final class SignInController {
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
  private var unclaimedServer: ServerIdentity?
  /// An invite link that opened the app: Create Account opens with it until signed in.
  public internal(set) var inviteLink: String?
  /// This Mac's local server for "Get started locally"; `nil` where it cannot run.
  @ObservationIgnored public var localSetup: (any LocalSetupSource)?
  @ObservationIgnored var pairedConnect: (@MainActor (String) async throws -> ConnectedServer)?
  @ObservationIgnored var pairedDisconnect: VoidAction?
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
  @ObservationIgnored private let webAuthPresenter: WebAuthenticationPresenter
  @ObservationIgnored var authenticateInSheet: AuthenticateInSheet
  /// Creates a controller.
  public init(
    store: ConnectionStore, opener: ExternalURLOpener = .system, defaults: UserDefaults = .standard
  ) {
    let presenter = WebAuthenticationPresenter()
    (self.store, self.opener, accounts) = (store, opener, RememberedAccounts(defaults: defaults))
    self.webAuthPresenter = presenter
    self.authenticateInSheet = Self.systemSheet(presenter: presenter)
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
      submitCredentials: { [weak self] creds in
        self?.runPasswordAuth {
          await self?.store.signIn(username: creds.username, password: creds.password)
        }
      }, startBrowserSignIn: { [weak self] in self?.startBrowserSignIn($0) },
      cancel: { [weak self] in self?.cancel() }, signOut: { [weak self] in self?.signOut() },
      retry: { [weak self] in self?.retry() },
      forgetServer: { [weak self] url in
        self?.store.forgetSavedServer(url)
        self?.forgetServer(url)
      }, createAccount: { [weak self] in self?.createAccount($0) },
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
    case .disconnected: return .failed(serverUrl: lastServerUrl ?? "", error: flowError)
    case .signingIn(let baseUrl, _) where browserTask == nil && method == nil:
      return .failed(serverUrl: baseUrl, error: flowError)
    default: return phase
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
    var trimmed = serverURL.trimmedText
    inviteLink = nil
    if let server = Self.inviteServer(trimmed) { (inviteLink, trimmed) = (trimmed, server) }
    (lastServerUrl, notice, flowError, method) = (trimmed, nil, nil, nil)
    (accountForm, unclaimedServer) = (inviteLink == nil ? .signIn : .register, nil)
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
    (lastServerUrl, flowError) = (serverURL, nil)
    SidebarLoadSignposts.mark("connect")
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
      await store.eventsSentSoFarApplied()
    } catch {
      guard pendingConnection?.id == attempt else { return }
      let failure = thrownByCore(error)
      if case .InvalidState = failure, store.phase != .disconnected { return }
      if case .failed = store.phase { return }
      if pairedConnect != nil, case .Transport(_, let message) = failure {
        flowError = SignInError(category: .transport, message: message)
        return
      }
      flowError = SignInError(failure)
    }
  }
  private func resolved(_ phase: ConnectionPhase) {
    switch phase {
    case .connected(let server):
      accounts.remember(server)
      if let url = URL(string: server.baseUrl) { onServerChange(url) }
      signedInHere(server)
    case .signInRequired(let url, _, _, _, _):
      let needsSetup = store.core?.needsAccountSetup() ?? false
      unclaimedServer = needsSetup ? ServerIdentity(baseUrl: url, needsSetup: true) : nil
      accountForm = needsSetup ? .createAdmin : inviteLink == nil ? .signIn : .register
      if let parsed = URL(string: url) { onServerChange(parsed) }
    default: break
    }
  }
  func runPasswordAuth(_ authenticate: @escaping @MainActor () async -> ConnectedServer?) {
    (flowError, notice, method) = (nil, nil, .password)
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
  private func retry() { if let lastServerUrl { connect(lastServerUrl) } }
  /// Connects again to the last server tried, as Retry on the failure screen does.
  public func reconnect() { retry() }
  func leaveForPairedWorkspace() {
    pendingConnection = nil
    stopBrowserSignIn()
    store.disconnect()
    (lastServerUrl, method, flowError) = (nil, nil, nil)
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
      if let failure = await store.signOut() {
        flowError = SignInError(failure)
      } else {
        notice = host.map { "You\u{2019}re signed out of \($0)." } ?? "You\u{2019}re signed out."
      }
    }
  }
  private func cancel() {
    let wasSigningIn = browserTask != nil
    pendingConnection = nil
    stopBrowserSignIn()
    (flowError, method) = (nil, nil)
    switch store.phase {
    case .signingIn where wasSigningIn: notice = "Sign-in was cancelled."
    case .connected: return
    default:
      store.disconnect()
      onServerChange(nil)
    }
  }
  func createAccount(_ request: AccountCreationRequest) {
    let invite: String? = if case .invited(let token) = request.kind { token } else { nil }
    runPasswordAuth {
      await self.store.createAccount(
        invite: invite, username: request.credentials.username,
        password: request.credentials.password)
    }
  }
  /// Opens Create Account with `link`, an invite to the server this controller connects to.
  public func openInvite(_ link: String) {
    (inviteLink, flowError) = (link, nil)
    if store.connectedServer == nil { accountForm = .register }
  }
  nonisolated static func inviteServer(_ text: String) -> String? {
    guard inviteTokenFromLink(text: text) != nil, var components = URLComponents(string: text),
      components.scheme != nil, components.path.hasSuffix("/register")
    else { return nil }
    components.path.removeLast("/register".count)
    (components.query, components.fragment) = (nil, nil)
    return components.string
  }
  func showAccountForm(_ form: AccountForm) { (flowError, accountForm) = (nil, form) }
  func checkServer(_ serverURL: String) async -> ServerReachability {
    guard let core = store.core else { return .unreachable }
    do {
      let discovery = try await core.discoverServer(serverUrl: serverURL)
      return discovery.serverVersion == nil && discovery.authMode == nil
        ? .reachable : .omnigent(name: discovery.serverName)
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
  enum LoopbackPage {
    case systemBrowser, sheet
    static var platformDefault: Self { AppPlatform.isMac ? .systemBrowser : .sheet }
  }
  static let unmatchedCallbackScheme = "ai.omnigent.loopback-sign-in"
  typealias AuthenticateInSheet =
    @MainActor (URL, WebAuthenticationCallback) async throws(WebAuthenticationError) -> URL
  static func systemSheet(
    presenter: WebAuthenticationPresenter = WebAuthenticationPresenter()
  ) -> AuthenticateInSheet {
    return { url, callback throws(WebAuthenticationError) in
      try await presenter.authenticate(
        url: url, callback: callback, anchorProvider: KeyWindowAnchorProvider())
    }
  }
  func startBrowserSignIn(_ option: SignInOption) {
    stopBrowserSignIn()
    (flowError, notice, method) = (nil, nil, option)
    browserTask = Task { [weak self] in
      if let self {
        switch option {
        case .loopbackBrowser(let path):
          guard AppPlatform.isMac else {
            flowError = SignInError(
              category: .other,
              message: "Loopback sign-in is only available on macOS (path \(path)).")
            break
          }
          let listener = makeListener()
          self.listener = listener
          let redirect: URL
          do throws(LoopbackRedirectError) { redirect = try await listener.start(path: path) } catch
          {
            flowError = Self.listenerError(error)
            break
          }
          if let challenge = begin(redirectURI: redirect.absoluteString) {
            await runLoopbackBrowserSignIn(
              authorizeURL: challenge.authorizeUrl, listener: listener,
              cancel: { store.cancelBrowserSignIn(challenge) },
              complete: { await complete(challenge, callbackURL: $0) })
          }
        case .browser(let redirectUri):
          if let challenge = begin(redirectURI: redirectUri) {
            await runSheetSignIn(
              address: challenge.authorizeUrl, owner: "The server's",
              callback: .customScheme(challenge.callbackScheme),
              cancel: { store.cancelBrowserSignIn(challenge) },
              complete: { await complete(challenge, callbackURL: $0) })
          }
        case .browserTicket:
          let before = store.issues.count
          await store.beginBrowserTicketSignIn()
          if let login = store.browserLogin {
            if await openInBrowser(login.loginUrl) {
              method = nil
              while store.browserLogin != nil {
                guard (try? await Task.sleep(for: .milliseconds(100))) != nil else { break }
              }
              if store.browserLogin == nil, case .connected(let server) = store.phase {
                signedIn(server, issuesBefore: store.issues.count)
              }
            }
          } else {
            recordIssue(since: before)
          }
        case .password:
          flowError = SignInError(category: .other, message: "Use the password form to sign in.")
        case .databricksWorkspace: await databricksSignIn()
        }
      }
      self?.browserTask = nil
      self?.method = nil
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
    let usesLoopback: Bool =
      if case .signInRequired(_, _, _, let methods, _) = store.phase {
        methods.contains {
          if case .databricksWorkspace(_, let loopback, _, _) = $0 { loopback } else { false }
        }
      } else { false }
    if usesLoopback {
      #if os(iOS)
        let backgroundAssertion = OAuthBackgroundAssertion()
        backgroundAssertion.begin(name: "Omnigent OAuth loopback")
        defer { backgroundAssertion.end() }
      #endif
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
      if databricksLoopbackPage == .systemBrowser {
        await runLoopbackBrowserSignIn(
          authorizeURL: challenge.authorizeUrl, listener: listener,
          cancel: { store.cancelDatabricksSignIn(challenge) },
          complete: { await completeDatabricks(challenge, callbackURL: $0) })
        return
      }
      let page: URL
      do { page = try Self.signInPage(challenge.authorizeUrl, of: "The workspace") } catch {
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
      return
    }
    guard let challenge = trackIssue({ store.beginDatabricksSignIn() }) else { return }
    await runSheetSignIn(
      address: challenge.authorizeUrl, owner: "The workspace",
      callback: .https(host: challenge.callbackHost, path: challenge.callbackPath),
      cancel: { store.cancelDatabricksSignIn(challenge) },
      complete: { await completeDatabricks(challenge, callbackURL: $0) })
  }
  private func runSheetSignIn(
    address: String, owner: String, callback: WebAuthenticationCallback, cancel: VoidAction,
    complete: @MainActor (URL) async -> Void
  ) async {
    do {
      await complete(
        try await authenticateInSheet(try Self.signInPage(address, of: owner), callback))
    } catch {
      cancel()
      handleSheetError(error)
    }
  }
  func beginDatabricks(port: UInt16, listener: LoopbackRedirectListener) -> DatabricksChallenge? {
    if let challenge = trackIssue({ store.beginDatabricksSignIn(loopbackPort: port) }) {
      return challenge
    }
    listener.cancel()
    return nil
  }
  private func runLoopbackBrowserSignIn(
    authorizeURL: String, listener: LoopbackRedirectListener, cancel: VoidAction,
    complete: @MainActor (URL) async -> Void
  ) async {
    guard await openInBrowser(authorizeURL) else {
      cancel()
      listener.cancel()
      return
    }
    do { await complete(try await listener.waitForCallback()) } catch {
      cancel()
      if error != .cancelled { flowError = Self.listenerError(error) }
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
        } catch { return .listenerEnded(error) }
      }
      group.addTask {
        do throws(WebAuthenticationError) {
          return .sheetReturned(try await sheet(page, callback))
        } catch { return .sheetEnded(error) }
      }
      let first = await group.next() ?? .listenerEnded(.cancelled)
      group.cancelAll()
      return first
    }
  }
  private func completeDatabricks(_ challenge: DatabricksChallenge, callbackURL: URL) async {
    await finishSignIn { await store.completeDatabricksSignIn(challenge, callbackURL: callbackURL) }
  }
  private func trackIssue<Value>(_ run: () -> Value?) -> Value? {
    let before = store.issues.count
    if let value = run() { return value }
    recordIssue(since: before)
    return nil
  }
  private func begin(redirectURI: String) -> OidcChallenge? {
    guard let challenge = trackIssue({ store.beginBrowserSignIn(redirectURI: redirectURI) }) else {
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
    webAuthPresenter.cancel()
    listener?.cancel()
    (browserTask, listener) = (nil, nil)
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
      case .alreadyStarted, .notStarted, .alreadyWaiting: "The sign-in listener is busy (\(error))."
      }
    return SignInError(category: .oidc, message: "Could not receive the browser sign-in: \(detail)")
  }
}
/// This Mac's local server, as "Get started locally" uses it.
public protocol LocalSetupSource: AnyObject {
  var state: LocalSetupState { get }
  func actions(connect: @escaping @MainActor (String) -> Void) -> LocalSetupActions
  func didSignIn(to baseUrl: String)
}
/// Opens a URL in the user's default browser, outside the app.
public struct ExternalURLOpener {
  /// Opens `url`; returns whether the system accepted it.
  public var open: @MainActor (URL) async -> Bool
  /// Creates an opener.
  public init(open: @escaping @MainActor (URL) async -> Bool) { self.open = open }
  /// Uses the supplied in-app browser for web pages when the preference is enabled.
  public func preferringInApp(_ enabled: Bool, openPage: @escaping @MainActor (URL) -> Void) -> Self
  {
    guard enabled else { return self }
    return Self { url in
      guard Self.opensInApp(url) else { return await open(url) }
      openPage(url)
      return true
    }
  }
  static func opensInApp(_ url: URL) -> Bool {
    ["http", "https"].contains(url.scheme?.lowercased() ?? "")
  }
  /// The system browser.
  public static let system = Self { url in
    do {
      try await OmnigentPlatform.ExternalURLOpener.open(url)
      return true
    } catch { return false }
  }
}
struct RememberedAccounts {
  static let defaultsKey = "omnigent.accountsUsers"
  let defaults: UserDefaults
  func user(for serverURL: String) -> String? { users()[Self.key(serverURL)] }
  func remember(_ server: ConnectedServer) {
    guard case .accounts = server.mode else { return }
    var users = users()
    users[Self.key(server.baseUrl)] = server.userId
    defaults.set(users, forKey: Self.defaultsKey)
  }
  func forget(_ serverURL: String) {
    var users = users()
    users[Self.key(serverURL)] = nil
    defaults.set(users, forKey: Self.defaultsKey)
  }
  private func users() -> [String: String] {
    defaults.dictionary(forKey: Self.defaultsKey) as? [String: String] ?? [:]
  }
  private static func key(_ serverURL: String) -> String {
    normalizedServerURL(serverURL.trimmedText)
  }
}
/// Recently connected server URLs, kept in `UserDefaults`, newest first.
@Observable public final class RecentServers {
  /// The `UserDefaults` key storing recent server URL strings.
  public static let defaultsKey = "omnigent.recentServers"
  private static let leftAtChooserKey = "omnigent.leftAtServerChooser"
  /// Maximum number of recent servers retained.
  public static let limit = 10
  /// Valid recent server URLs, newest first.
  public private(set) var urls: [URL] = []
  /// Stored entries that could not be parsed as URLs with a scheme.
  public private(set) var rejectedEntries: [String] = []
  /// Backing defaults store.
  @ObservationIgnored public let defaults: UserDefaults
  /// Reads saved recent server URLs from `defaults`.
  public init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    for entry in defaults.stringArray(forKey: Self.defaultsKey) ?? [] {
      if let url = URL(string: entry), url.scheme != nil {
        urls.append(url)
      } else {
        rejectedEntries.append(entry)
      }
    }
  }
  /// Recent server addresses as strings, newest first.
  public var rawURLs: [String] { urls.map(\.absoluteString) }
  /// Prepends `url`, removing any prior occurrence and capping at ``limit``.
  public func record(_ url: URL) {
    urls = Array(([url] + urls.filter { $0 != url }).prefix(Self.limit))
    save()
  }
  /// Removes `url` from the recent list.
  public func forget(_ url: URL) {
    urls.removeAll { $0 == url }
    save()
  }
  /// Removes entries matching `rawURL` from the recent list.
  public func forget(_ rawURL: String) {
    let parsed = URL(string: rawURL)
    urls.removeAll { $0 == parsed || $0.absoluteString == rawURL }
    save()
  }
  #if os(macOS)
    /// Records whether the user left the app at the server chooser.
    public func rememberLastWindow(in registry: ServerWindowRegistry) {
      let last =
        registry.entries.first { $0.id.instance == registry.keyWindow } ?? registry.entries.last
      defaults.set(last?.id.serverURL == nil, forKey: Self.leftAtChooserKey)
    }
    /// The single saved workspace window to reopen on cold launch, if any.
    public func savedWorkspace(in tabs: TabPersistence?) -> ServerWindowID? {
      guard !defaults.bool(forKey: Self.leftAtChooserKey), let server = urls.first,
        server.query == nil, server.fragment == nil,
        let instance = tabs?.savedWorkspace(for: server, defaults: defaults)
      else { return nil }
      let id = ServerWindowID(instance: instance, serverURL: server)
      return (try? id.origin) == nil ? nil : id
    }
  #endif
  private func save() { defaults.set(urls.map(\.absoluteString), forKey: Self.defaultsKey) }
}
nonisolated func normalizedServerURL(_ url: String) -> String {
  var value = url.lowercased()
  while value.hasSuffix("/") { value.removeLast() }
  return value
}
nonisolated extension String {
  var trimmedText: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
extension ServerURLValidator {
  /// Live URL check using the core's normalizer and this build's HTTP/HTTPS policy.
  public static let app = Self { raw in
    #if DEBUG
      let policy = UrlPolicy.development
    #else
      let policy = UrlPolicy.release
    #endif
    do { return .success(try normalizeServerUrl(serverUrl: raw, policy: policy)) } catch {
      return .failure(ServerURLRejection(message: thrownByCore(error).message))
    }
  }
}
nonisolated func thrownByCore(_ error: any Error) -> CoreError {
  error as? CoreError ?? .InvalidState(message: String(describing: error))
}
extension DatabricksOAuthSettings {
  /// The Databricks workspace OAuth client this build carries, or `nil` when the bundle has none.
  public static func bundled(_ bundle: Bundle = .main) -> Self? {
    guard let clientID = bundle.object(forInfoDictionaryKey: "DatabricksOAuthClientID") as? String,
      let redirect = bundle.object(forInfoDictionaryKey: "DatabricksOAuthRedirectURL") as? String,
      !clientID.isEmpty, !redirect.isEmpty
    else { return nil }
    return Self(clientId: clientID, redirectUrl: redirect)
  }
}
/// Where this build stores credentials.
public enum KeychainModeSelection {
  /// The chosen storage, and why when it is not the default.
  public struct Choice: Sendable, Equatable {
    /// The Keychain to use when ``credentialDirectory`` is nil.
    public var mode: KeychainStorageMode
    /// For a build without a team: keep credentials in files here instead of the Keychain.
    public var credentialDirectory: URL?
    /// Set when the build fell back to credential files.
    public var fallbackReason: String?
  }
}
extension KeychainModeSelection.Choice {
  fileprivate static let `default` = Self(
    mode: .dataProtection, credentialDirectory: nil, fallbackReason: nil)
}
#if os(macOS)
  /// "Get started locally" over the app's ``LocalServerManager``.
  public final class LocalServerSetup: LocalSetupSource {
    static let logLines = 12
    private let manager: LocalServerManager
    private let showLogs: VoidAction?
    private(set) var pendingHost: String?
    /// Creates the setup, or `nil` when this edition cannot run local processes.
    public init?(manager: LocalServerManager, showLogs: (@MainActor () -> Void)? = nil) {
      guard manager.capability.isAvailable else { return nil }
      (self.manager, self.showLogs) = (manager, showLogs)
      if manager.cli == .notChecked { Task { await manager.refreshCLI() } }
    }
    /// The CLI and server as the setup screens show them.
    public var state: LocalSetupState {
      var state = Self.state(
        cli: manager.cli, server: manager.server,
        log: manager.serverLog.lines.suffix(Self.logLines).map(\.text))
      state.install = Self.install(manager.cliInstall)
      return state
    }
    nonisolated static func install(_ install: LocalCLIInstallState) -> LocalSetupState.Install {
      if case .failed(let reason) = install {
        .failed(reason)
      } else {
        install == .installing ? .installing : .idle
      }
    }
    /// The setup screens' actions.
    public func actions(connect: @escaping @MainActor (String) -> Void) -> LocalSetupActions {
      LocalSetupActions(
        start: { [weak self] in self?.start(connect: connect) },
        recheckCLI: { [weak manager] in if let manager { Task { await manager.refreshCLI() } } },
        hostAfterSignIn: { [weak self] in self?.pendingHost = $0 }, showLogs: showLogs,
        installCLI: { [weak manager] in if let manager { Task { await manager.installCLI() } } })
    }
    /// Hosts for `baseUrl` when the user chose this Mac for it before signing in.
    public func didSignIn(to baseUrl: String) {
      guard let url = URL(string: baseUrl) else { return }
      guard let pending = pendingHost, Self.sameServer(pending, baseUrl) else {
        Task { await manager.resumeHost(serverURL: url) }
        return
      }
      pendingHost = nil
      ImportReviewRequests.shared.request(baseUrl)
      Task { await manager.startHost(serverURL: url) }
    }
    private func start(connect: @escaping IDAction) {
      if let endpoint = manager.server.endpoint {
        connect(endpoint.url.absoluteString)
        return
      }
      let manager = manager
      Task {
        await manager.startServer(trigger: .window)
        if let endpoint = manager.server.endpoint { connect(endpoint.url.absoluteString) }
      }
    }
    nonisolated static func state(cli: LocalCLIState, server: LocalServerStatus, log: [String])
      -> LocalSetupState
    {
      let cliState: LocalSetupState.CLI =
        switch cli {
        case .notChecked, .checking: .checking
        case .found: .found
        case .missing(let error): .missing(error.message)
        }
      let serverState: LocalSetupState.Server =
        switch server {
        case .running(let endpoint, _): .running(url: endpoint.url.absoluteString)
        case .stopped: .stopped
        case .unavailable, .crashed(_, nil): .failed(server.summary)
        case .checking, .starting, .stopping, .crashed: .busy(server.summary)
        case .failed(let error): .failed(error.message)
        }
      return LocalSetupState(cli: cliState, server: serverState, log: log)
    }
    nonisolated static func sameServer(_ lhs: String, _ rhs: String) -> Bool {
      func origin(_ url: String) -> String? {
        guard let components = URLComponents(string: url), let host = components.host else {
          return nil
        }
        return "\(components.scheme ?? "")://\(host.lowercased()):\(components.port ?? -1)"
      }
      return origin(lhs).map { $0 == origin(rhs) } ?? false
    }
  }
  extension KeychainModeSelection {
    /// Picks the storage for this build.
    public static func current() -> Choice {
      #if DEBUG
        let (kind, folder) = ("Debug build", "DebugCredentials")
      #else
        guard !hasTeamIdentifier() else { return .default }
        let (kind, folder) = ("locally signed build", "LocalCredentials")
      #endif
      return choice(
        probed: SecItemDelete(
          [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "ai.omnigent.keychain-probe",
            kSecAttrAccount as String: "probe", kSecUseDataProtectionKeychain as String: true,
          ] as CFDictionary), kind: kind, folder: folder)
    }
    static func choice(probed status: OSStatus, kind: String, folder: String) -> Choice {
      guard status == errSecMissingEntitlement else { return .default }
      let directory = credentialDirectory(folder)
      return Choice(
        mode: .dataProtection, credentialDirectory: directory,
        fallbackReason:
          "This \(kind) is not entitled to the data-protection keychain (OSStatus \(status)); "
          + "credentials are kept in files only you can read, in \(directory.path), so they "
          + "survive rebuilds. Team-signed builds use the keychain.")
    }
    static func credentialDirectory(_ folder: String) -> URL {
      URL.applicationSupportDirectory.appending(
        path: Bundle.main.bundleIdentifier ?? "ai.omnigent", directoryHint: .isDirectory
      ).appending(path: folder, directoryHint: .isDirectory)
    }
    static func hasTeamIdentifier() -> Bool {
      var (code, staticCode, info): (SecCode?, SecStaticCode?, CFDictionary?) = (nil, nil, nil)
      guard unsafe SecCodeCopySelf([], &code) == errSecSuccess, let code,
        unsafe SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
        unsafe SecCodeCopySigningInformation(
          staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
        let team = (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
      else { return false }
      return !team.isEmpty
    }
  }
#else
  private final class OAuthBackgroundAssertion {
    private let application: UIApplication
    private var taskID: UIBackgroundTaskIdentifier = .invalid
    private var ended = false

    init(application: UIApplication = .shared) {
      self.application = application
    }

    func begin(name: String) {
      ended = false
      taskID = application.beginBackgroundTask(withName: name) { [weak self] in
        self?.end()
      }
    }

    func end() {
      guard !ended else { return }
      ended = true
      let id = taskID
      taskID = .invalid
      if id != .invalid { application.endBackgroundTask(id) }
    }
  }
  extension KeychainModeSelection {
    /// Picks the storage for this build.
    public static func current() -> Choice { .default }
  }
#endif
