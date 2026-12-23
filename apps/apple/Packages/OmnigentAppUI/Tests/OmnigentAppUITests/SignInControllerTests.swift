import Foundation
import Observation
import OmnigentCoreFFI
import OmnigentStores
import OmnigentTestSupport
import Testing

@testable import OmnigentAppUI
@testable import OmnigentAuthUI
@testable import OmnigentServices

/// An accounts-mode server on a loopback root, as `omnigent server` with
/// `OMNIGENT_AUTH_PROVIDER=accounts` answers.
nonisolated private let accountsRoutes: [String: HttpResponse] = [
  "/.well-known/omnigent.json": .json(#"{"manifest_version":1,"auth":{"mode":"accounts"}}"#),
  "/v1/info": .json(#"{"single_user":false,"accounts_enabled":true,"login_url":"/login"}"#),
  "/auth/login": .json(#"{"token":"tok-loop","expires_in":3600,"user":{"id":"u1"}}"#),
  "/v1/me": .json(#"{"user_id":"u1"}"#),
  "/v1/sessions": .json(#"{"object":"list","data":[],"has_more":false}"#),
]

nonisolated private let serverURL = "http://127.0.0.1:6797"

/// A controller over a fresh core, as one app launch has. Launches share `secureStore` (the
/// Keychain) and `defaults`.
private func launch(
  secureStore: InMemorySecureStore, defaults: UserDefaults,
  routes: [String: HttpResponse] = accountsRoutes
) throws -> SignInController {
  try SignInController(
    store: accountsStore(secureStore: secureStore, routes: routes), defaults: defaults)
}
func accountsStore(
  secureStore: InMemorySecureStore, routes: [String: HttpResponse] = accountsRoutes
) throws -> ConnectionStore {
  let core = try ClientCore(
    http: FakeHttpTransport(routes: routes), streams: FakeEventStreamTransport(),
    sockets: FakeWebSocketTransport(), clock: SystemClock(), scheduler: TaskScheduler(),
    secureStore: secureStore, entropy: FixedEntropySource(),
    config: HostConfig(urlPolicy: .development, oidcRedirect: .none))
  return ConnectionStore(core: core)
}

private func waitUntil(
  _ description: String, timeout: Duration = .seconds(10), _ condition: () -> Bool
) async throws {
  let deadline = ContinuousClock.now + timeout
  while !condition() {
    guard ContinuousClock.now < deadline else {
      Issue.record("timed out waiting for \(description)")
      return
    }
    try await Task.sleep(for: .milliseconds(10))
  }
}

@Suite("Sign-in controller")
struct SignInControllerTests {
  @Test(
    "A password sign-in is restored on the next launch without the password",
    .timeLimit(.minutes(1)))
  func passwordSignInIsRestored() async throws {
    let suite = "ai.omnigent.appui.tests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let secureStore = InMemorySecureStore()

    let first = try launch(secureStore: secureStore, defaults: defaults)
    #expect(first.state.screen == .serverPicker(banner: nil))
    var firstScreen: AuthScreen?
    // Sample the first screen synchronously, before connect can receive any core events.
    withObservationTracking {
      _ = first.lastServerUrl
    } onChange: {
      MainActor.assumeIsolated { firstScreen = first.state.screen }
    }
    await first.connectNow(serverURL)
    #expect(firstScreen == .discovering(serverUrl: serverURL))
    guard case .password = first.state.screen else {
      Issue.record("A completed discovery must present its password form.")
      return
    }
    first.actions.submitCredentials(AccountCredentials(username: "ada", password: "pw"))
    try await waitUntil("the sign-in to finish") {
      first.store.isSignedIn && first.method == nil
    }
    #expect(first.flowError == nil, "\(String(describing: first.flowError))")
    #expect(RememberedAccounts(defaults: defaults).user(for: serverURL) == "u1")

    // The next launch restores the account from the saved credential.
    let second = try launch(secureStore: secureStore, defaults: defaults)
    await second.connectNow(serverURL)
    try await waitUntil("the restored connection") { second.store.isSignedIn }
    #expect(second.store.connectedServer?.userId == "u1")
    #expect(second.flowError == nil, "\(String(describing: second.flowError))")
  }

  @Test(
    "Signing in and restoring both report the signed-in server once, from the call's result",
    .timeLimit(.minutes(1)))
  func signedInIsReportedForSignInAndRestore() async throws {
    let suite = "ai.omnigent.appui.tests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let secureStore = InMemorySecureStore()

    let first = try launch(secureStore: secureStore, defaults: defaults)
    var firstReports: [String] = []
    first.onSignedIn = { firstReports.append($0.baseUrl) }
    await first.connectNow(serverURL)
    #expect(firstReports.isEmpty, "a sign-in-required connect reported a signed-in server")
    try await waitUntil("the password form") {
      if case .signInRequired = first.store.phase { return true }
      return false
    }
    first.actions.submitCredentials(AccountCredentials(username: "ada", password: "pw"))
    try await waitUntil("the sign-in report") { !firstReports.isEmpty }
    #expect(firstReports.count == 1)

    let second = try launch(secureStore: secureStore, defaults: defaults)
    var secondReports: [String] = []
    second.onSignedIn = { secondReports.append($0.baseUrl) }
    await second.connectNow(serverURL)
    // The restore is reported when connectNow returns, before the phase event may have landed.
    #expect(secondReports.count == 1)
  }

  @Test(
    "A saved sign-in the server no longer takes brings back the form and says why",
    .timeLimit(.minutes(1)))
  func refusedSavedSignIn() async throws {
    let suite = "ai.omnigent.appui.tests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let secureStore = InMemorySecureStore()

    let first = try launch(secureStore: secureStore, defaults: defaults)
    await first.connectNow(serverURL)
    try await waitUntil("the password form") {
      if case .signInRequired = first.store.phase { return true }
      return false
    }
    first.actions.submitCredentials(AccountCredentials(username: "ada", password: "pw"))
    try await waitUntil("the sign-in to finish") {
      first.store.isSignedIn && first.method == nil
    }

    var routes = accountsRoutes
    routes["/v1/me"] = .json(#"{"detail":"Token revoked"}"#, status: 401)
    let second = try launch(secureStore: secureStore, defaults: defaults, routes: routes)
    await second.connectNow(serverURL)
    // The core asks for sign-in rather than failing the connection, so the reason shows here.
    #expect(second.flowError != nil)
    try await waitUntil("the password form again") {
      if case .signInRequired = second.store.phase { return true }
      return false
    }
    #expect(!second.store.isSignedIn)
  }
}

#if os(macOS)
  /// A Databricks workspace serving Omnigent at its API mount, with its OAuth endpoints.
  nonisolated private let workspaceRoutes: [String: HttpResponse] = [
    "/oidc/.well-known/openid-configuration": .json(TestWorkspace.discovery),
    "/oidc/v1/token": .json(
      #"{"access_token":"access-1","refresh_token":"refresh-1","token_type":"Bearer","#
        + #""expires_in":3600}"#),
    "/api/2.0/omnigent/v1/info": .json(#"{"single_user":false,"accounts_enabled":false}"#),
    "/api/2.0/omnigent/v1/me": .json(#"{"user_id":"ada"}"#),
    "/api/2.0/omnigent/v1/sessions": .json(#"{"object":"list","data":[],"has_more":false}"#),
  ]

  /// The system browser, faked: records the page it was asked to open and, like a browser
  /// after the user signs in, requests the redirect with a code and the page's state.
  @MainActor
  private final class FakeBrowser {
    private(set) var opened: [URL] = []
    private(set) var redirectError: (any Error)?

    func open(_ url: URL) -> Bool {
      opened.append(url)
      let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
      guard let redirect = items.first(where: { $0.name == "redirect_uri" })?.value,
        let state = items.first(where: { $0.name == "state" })?.value,
        let callback = URL(string: "\(redirect)/?code=abc&state=\(state)")
      else { return false }
      Task {
        do {
          let session = URLSession(configuration: .ephemeral)
          defer { session.finishTasksAndInvalidate() }
          _ = try await session.data(from: callback)
        } catch {
          redirectError = error
        }
      }
      return true
    }
  }

  @Suite("Databricks sign-in on the Mac")
  struct DatabricksLoopbackSignInTests {
    @Test(
      "The published client's localhost redirect is received on a loopback port",
      .timeLimit(.minutes(1)))
    func loopbackSignIn() async throws {
      let suite = "ai.omnigent.appui.tests.\(UUID().uuidString)"
      let defaults = try #require(UserDefaults(suiteName: suite))
      defer { defaults.removePersistentDomain(forName: suite) }
      let core = try ClientCore(
        http: FakeHttpTransport(routes: workspaceRoutes), streams: FakeEventStreamTransport(),
        sockets: FakeWebSocketTransport(), clock: SystemClock(), scheduler: TaskScheduler(),
        secureStore: InMemorySecureStore(), entropy: FixedEntropySource(),
        config: HostConfig(
          urlPolicy: .development, oidcRedirect: .none,
          databricks: DatabricksOAuthSettings(clientId: "omnigent", redirectUrl: "http://localhost")
        ))
      let browser = FakeBrowser()
      let controller = SignInController(
        store: ConnectionStore(core: core), opener: ExternalURLOpener { browser.open($0) },
        defaults: defaults)

      await controller.connectNow(TestWorkspace.url)
      try await waitUntil("the workspace sign-in") {
        if case .signInRequired = controller.store.phase { return true }
        return false
      }
      controller.actions.startBrowserSignIn(
        .databricksWorkspace(workspaceHost: TestWorkspace.host))
      try await waitUntil("the sign-in to finish") {
        controller.store.isSignedIn && controller.method == nil
      }

      #expect(controller.flowError == nil, "\(String(describing: controller.flowError))")
      #expect(browser.redirectError == nil, "\(String(describing: browser.redirectError))")
      #expect(controller.store.connectedServer?.userId == "ada")
      let opened = try #require(browser.opened.first)
      #expect(
        opened.host() == TestWorkspace.host && opened.path() == "/oidc/v1/authorize")
      let redirect = URLComponents(url: opened, resolvingAgainstBaseURL: false)?.queryItems?
        .first { $0.name == "redirect_uri" }?.value
      #expect(redirect?.hasPrefix("http://localhost:") == true, "\(redirect ?? "none")")
    }

    /// The workspace's sign-in offered, its browser step answered by `opens`.
    private func offered(opens: Bool) async throws -> SignInController {
      let core = try ClientCore(
        http: FakeHttpTransport(routes: workspaceRoutes), streams: FakeEventStreamTransport(),
        sockets: FakeWebSocketTransport(), clock: SystemClock(), scheduler: TaskScheduler(),
        secureStore: InMemorySecureStore(), entropy: FixedEntropySource(),
        config: HostConfig(
          urlPolicy: .development, oidcRedirect: .none,
          databricks: DatabricksOAuthSettings(clientId: "omnigent", redirectUrl: "http://localhost")
        ))
      let controller = SignInController(
        store: ConnectionStore(core: core), opener: ExternalURLOpener { _ in opens },
        defaults: try scratchDefaults())
      await controller.connectNow(TestWorkspace.url)
      try await waitUntil("the workspace sign-in") {
        if case .signInRequired = controller.store.phase { return true }
        return false
      }
      return controller
    }

    @Test("A browser that won't open ends the sign-in and says so", .timeLimit(.minutes(1)))
    func browserRefuses() async throws {
      let controller = try await offered(opens: false)
      controller.actions.startBrowserSignIn(
        .databricksWorkspace(workspaceHost: TestWorkspace.host))
      try await waitUntil("the failure") { controller.flowError != nil }
      #expect(!controller.store.isSignedIn)
    }

    @Test("Cancel while the browser is out brings the sign-in back", .timeLimit(.minutes(1)))
    func cancelWhileWaiting() async throws {
      let controller = try await offered(opens: true)
      controller.actions.startBrowserSignIn(
        .databricksWorkspace(workspaceHost: TestWorkspace.host))
      try await waitUntil("the sign-in to start") { controller.method != nil }
      try await Task.sleep(for: .milliseconds(100))
      controller.actions.cancel()
      try await waitUntil("the sign-in to come back") {
        if case .signInRequired = controller.store.phase { return controller.method == nil }
        return false
      }
      #expect(controller.flowError == nil)
    }
  }
#endif

#if os(macOS)
  @Suite("Keychain fallback without a team")
  struct KeychainModeSelectionTests {
    @Test("Fallback credentials live in the app's Application Support, outside the Keychain")
    func credentialDirectory() {
      let directory = KeychainModeSelection.credentialDirectory("LocalCredentials")
      #expect(directory.lastPathComponent == "LocalCredentials")
      #expect(directory.path.hasPrefix(URL.applicationSupportDirectory.path))
    }

    @Test("An ad-hoc signed test runner has no team, so it would fall back to files")
    func adHocBuildHasNoTeam() {
      #expect(!KeychainModeSelection.hasTeamIdentifier())
    }

    @Test("Without the entitlement a Mac build without a team keeps credentials in files")
    func unentitledBuildUsesFiles() {
      let choice = KeychainModeSelection.current()
      if let directory = choice.credentialDirectory {
        #expect(choice.fallbackReason?.contains(directory.path) == true)
      } else {
        #expect(choice.fallbackReason == nil)
      }
    }
  }
#endif

#if os(iOS)
  import OmnigentPlatform

  @MainActor @Suite(.timeLimit(.minutes(1)))
  struct PhoneRelayPairingTests {
    @Test("A local pairing failure names the Mac without blaming the remote server")
    func localConnectionFailure() async throws {
      let signIn = try launch(secureStore: InMemorySecureStore(), defaults: scratchDefaults())
      let message = "The connection to your Mac timed out."
      signIn.pairedConnect = { _ in throw CoreError.Transport(kind: .offline, message: message) }
      await signIn.connectNow("https://team.example.com")
      #expect(signIn.flowError == SignInError(category: .transport, message: message))
    }

    @Test("Confirming a sharing code opens the Mac workspace and clears direct sign-in restoration")
    func confirmedWorkspace() async throws {
      let routes = try PhoneRelayRoutes(defaults: scratchDefaults())
      let session = try ServerSession(connection: accountsStore(secureStore: InMemorySecureStore()))
      var saved: URL? = URL(string: "https://previous.example")
      await session.signIn.connectNow("https://previous.example")
      session.signIn.onServerChange = { saved = $0 }
      let controller = PhoneRelayPairingController(routes: routes)
      var opened: PhoneRelayLink?
      let controls = controller.actions(for: session) { opened = $0 }
      let server = try #require(URL(string: "https://team.example.com"))
      let link = try PhoneRelayLink(
        serverURL: server, host: "desk.local", port: 443,
        key: PhoneRelayLink.generateKey(), sharesAccount: true)
      let scanned = try controls.readCameraCode(link.qrText)
      #expect(opened == nil)
      let offer = try #require(scanned)
      try offer.connect()
      #expect(opened == link)
      let first = try #require(controller.pairing(for: server))
      #expect(controller.pairing(for: server.appending(path: "other")) == nil)
      try offer.connect()
      let rescanned = try #require(controller.pairing(for: server))
      #expect(rescanned.id != first.id)
      #expect(rescanned.link == first.link)
      #expect(saved == nil)
      #expect(session.signIn.lastServerUrl == nil)
      #expect(routes.isPaired(serverURL: server))
    }

    @Test("Forgetting a Mac pairing disconnects all scenes for its origin")
    func forgetAcrossScenes() async throws {
      let origin = "https://team.example.com"
      let url = try #require(URL(string: origin))
      let routes = try PhoneRelayRoutes(defaults: scratchDefaults())
      try routes.install(
        PhoneRelayLink(
          serverURL: url, host: "desk.local", port: 443, key: PhoneRelayLink.generateKey()))
      let controller = PhoneRelayPairingController(routes: routes)
      func scene(_ server: String) async throws -> ServerSession {
        let store = try accountsStore(secureStore: InMemorySecureStore())
        await store.connect(serverURL: server)
        _ = try #require(await store.signIn(username: "user", password: "test"))
        try await waitUntil("the fixture to sign in") { store.isSignedIn }
        return ServerSession(connection: store)
      }
      let first = try await scene(origin)
      let second = try await scene(origin)
      let other = try await scene("https://other.example.com")
      let controls = controller.actions(for: first) { _ in }
      _ = controller.actions(for: second) { _ in }
      _ = controller.actions(for: other) { _ in }
      controls.forget(origin)
      try await waitUntil("both scenes to disconnect") {
        !first.connection.isSignedIn && !second.connection.isSignedIn
      }
      #expect(other.connection.isSignedIn)
      #expect(!routes.isPaired(serverURL: url))
    }
  }
#endif
