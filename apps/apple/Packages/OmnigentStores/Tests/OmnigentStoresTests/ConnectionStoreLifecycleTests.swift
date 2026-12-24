import Foundation
import OmnigentCoreFFI
import OmnigentTestSupport
import Security
import Testing

@testable import OmnigentServices
@testable import OmnigentStores

@MainActor
@Suite("Connecting and signing in", .timeLimit(.minutes(1)))
struct ConnectionStoreLifecycleTests {
  private let address = "http://127.0.0.1:6767"
  private let manifestPath = "/.well-known/omnigent.json"

  /// An accounts server with no administrator yet.
  private func accountsServer(needsSetup: Bool = true) -> RouteServer {
    let server = RouteServer()
    server.route(manifestPath, .json(#"{"manifest_version":1,"auth":{"mode":"accounts"}}"#))
    server.route(
      "/v1/info",
      .json(#"{"single_user":false,"accounts_enabled":true,"needs_setup":\#(needsSetup)}"#))
    return server
  }

  private func tokenResponse() -> HttpResponse {
    .json(#"{"token":"tok-admin","expires_in":3600,"user":{"id":"admin"}}"#)
  }

  @Test("Discovery trims the address and reports each state")
  func discovery() async throws {
    let store = try disconnectedStore(RouteServer())
    #expect(store.state.serverURL == nil)
    #expect(!store.isConnected)
    #expect(store.discovery == nil)
    await store.discover(serverURL: "  \(address)\n")
    #expect(store.isConnected)
    #expect(store.state.serverURL == store.discovery?.baseUrl)
    #expect(store.errorMessage == nil)
    #expect(!store.isLoading)
  }

  @Test("A failed discovery keeps the address and the reason, and doesn't connect")
  func failedDiscovery() async throws {
    let server = RouteServer()
    server.fail(manifestPath)
    let store = try disconnectedStore(server)
    await store.connect(serverURL: address)
    #expect(store.errorMessage != nil)
    #expect(store.state.serverURL == address)
    #expect(!store.isConnected)
    #expect(!store.isSignedIn)
    #expect(store.connectedServer == nil)
    #expect(server.requests(to: "/v1/me").isEmpty)
  }

  @Test("While discovery runs the store reads loading; a newer request drops the older answer")
  func discoverySupersede() async throws {
    let server = RouteServer()
    let gate = server.hold(manifestPath)
    let store = try disconnectedStore(server)
    let older = Task { await store.discover(serverURL: address) }
    try await eventually("discovery to start") { gate.arrivals == 1 }
    #expect(store.isLoading)
    #expect(store.state.serverURL == address)
    store.reset()
    #expect(store.state == .idle)
    gate.release()
    await older.value
    #expect(store.state == .idle, "the abandoned answer doesn't come back")
  }

  @Test("A refused connection is an issue the user can dismiss")
  func connectFailure() async throws {
    let server = RouteServer()
    server.dropConnection("/v1/info")
    let store = try disconnectedStore(server)
    await store.connect(serverURL: address)
    #expect(!store.isSignedIn)
    #expect(store.issues.count == 1, "\(store.issues)")
    #expect(store.issues.first?.scope == .connection)
    store.dismissIssues()
    #expect(store.issues.isEmpty)
  }

  @Test("The first administrator signs in by creating the account")
  func firstAdministrator() async throws {
    let server = accountsServer()
    server.route("/auth/setup", tokenResponse())
    server.route("/v1/me", .json(#"{"user_id":"admin"}"#))
    let store = try disconnectedStore(server)
    await store.connect(serverURL: address)
    let created = await store.createAccount(invite: nil, username: "admin", password: "pw")
    #expect(created?.userId == "admin")
    #expect(server.requests(to: "/auth/setup", method: "POST").count == 1)
    #expect(store.issues.isEmpty, "\(store.issues)")
  }

  @Test("A wrong password records the failure and leaves the user signed out")
  func passwordSignIn() async throws {
    let server = accountsServer(needsSetup: false)
    server.route("/auth/login", .json(#"{"error":"bad credentials"}"#, status: 401))
    let store = try disconnectedStore(server)
    await store.connect(serverURL: address)
    #expect(await store.signIn(username: "bob", password: "wrong") == nil)
    #expect(store.issues.last?.scope == .connection)
    #expect(!store.isSignedIn)

    server.route("/auth/login", tokenResponse())
    server.route("/v1/me", .json(#"{"user_id":"admin"}"#))
    #expect(await store.signIn(username: "bob", password: "right")?.userId == "admin")
    try await eventually("the signed-in phase") { store.isSignedIn }
  }

  @Test("Signing out leaves the signed-in state")
  func signingOut() async throws {
    let store = try await connectedStore(RouteServer())
    await store.signOut()
    try await eventually("the sign-out") { !store.isSignedIn }
    #expect(store.connectedServer == nil)
  }

  @Test("Opening a conversation twice shares one store; closing drops its stores")
  func conversationLifetime() async throws {
    let store = try await connectedStore(RouteServer())
    let first = try #require(store.conversation("conv_a"))
    #expect(store.conversation("conv_a") === first)
    let workspace = try #require(store.workspace("conv_a"))
    #expect(store.workspace("conv_a") === workspace)
    #expect(store.workspace("conv_a", environmentID: "other") !== workspace)
    let terminals = try #require(store.terminals("conv_a"))
    #expect(store.terminals("conv_a") === terminals)

    store.closeConversation("conv_a")
    #expect(store.conversations["conv_a"] == nil)
    #expect(store.workspaceStores["conv_a"] == nil)
    #expect(store.terminalStores["conv_a"] == nil)
    #expect(store.conversation("conv_a") !== first)
  }
}

// MARK: - ConnectionStoreAuthTests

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

/// Signing in to a Databricks workspace, and naming how a server signs in.
@MainActor
@Suite("Workspace sign-in", .timeLimit(.minutes(1)))
struct ConnectionStoreAuthTests {
  private func workspaceStore() async throws -> ConnectionStore {
    let core = try ClientCore(
      http: FakeHttpTransport(routes: workspaceRoutes), streams: FakeEventStreamTransport(),
      sockets: FakeWebSocketTransport(), clock: SystemClock(), scheduler: TaskScheduler(),
      secureStore: InMemorySecureStore(), entropy: FixedEntropySource(),
      config: HostConfig(
        urlPolicy: .development, oidcRedirect: .none,
        databricks: DatabricksOAuthSettings(clientId: "omnigent", redirectUrl: "http://localhost")))
    let store = ConnectionStore(core: core)
    await store.connect(serverURL: TestWorkspace.url)
    try await eventually("the sign-in request") {
      if case .signInRequired = store.phase { return true }
      return false
    }
    return store
  }

  private func redirect(_ challenge: DatabricksChallenge) throws -> URL {
    let authorize = try #require(URLComponents(string: challenge.authorizeUrl))
    let state = authorize.queryItems?.first { $0.name == "state" }?.value ?? ""
    return try #require(
      URL(string: "http://localhost:8123\(challenge.callbackPath)?code=abc&state=\(state)"))
  }

  @Test("A finished sign-in connects to the workspace and forgets the challenge")
  func completes() async throws {
    let store = try await workspaceStore()
    let challenge = try #require(store.beginDatabricksSignIn(loopbackPort: 8123))
    #expect(store.databricksChallenge == challenge)

    let server = await store.completeDatabricksSignIn(
      challenge, callbackURL: try redirect(challenge))
    #expect(server?.userId == "ada")
    #expect(store.databricksChallenge == nil)
  }

  @Test("A callback that doesn't match is recorded and asks for the sign-in again")
  func badCallback() async throws {
    let store = try await workspaceStore()
    let challenge = try #require(store.beginDatabricksSignIn(loopbackPort: 8123))
    store.dismissIssues()
    let forged = try #require(
      URL(string: "http://localhost:8123\(challenge.callbackPath)?code=abc&state=forged"))
    #expect(await store.completeDatabricksSignIn(challenge, callbackURL: forged) == nil)
    #expect(store.issues.count == 1)
    #expect(store.databricksChallenge == nil)
    #expect(!store.isSignedIn)
  }

  @Test("Closing the sheet abandons the sign-in; its callback can't finish later")
  func cancels() async throws {
    let store = try await workspaceStore()
    let challenge = try #require(store.beginDatabricksSignIn(loopbackPort: 8123))
    store.cancelDatabricksSignIn(challenge)
    #expect(store.databricksChallenge == nil)
    store.dismissIssues()
    #expect(
      await store.completeDatabricksSignIn(challenge, callbackURL: try redirect(challenge)) == nil)
    #expect(!store.isSignedIn)
  }

  @Test("A newer sign-in stays when an older one is abandoned")
  func olderAttempt() async throws {
    let store = try await workspaceStore()
    let older = try #require(store.beginDatabricksSignIn(loopbackPort: 8123))
    let newer = try #require(store.beginDatabricksSignIn(loopbackPort: 8123))
    #expect(older.attemptId != newer.attemptId)
    store.cancelDatabricksSignIn(older)
    #expect(store.databricksChallenge == newer)
  }
}

// MARK: - ConnectionStartupTests

/// A core that can't start leaves a store that says why, rather than one that crashes the app.
@MainActor
@Suite("A core that fails to start", .timeLimit(.minutes(1)))
struct ConnectionStartupTests {
  /// The real services, except a random generator that fails, which stops the core starting.
  private func servicesWithoutEntropy() -> HostServices {
    let live = HostServices.live()
    return HostServices(
      http: live.http, eventStreams: live.eventStreams, webSockets: live.webSockets,
      clock: live.clock, scheduler: live.scheduler, secureStore: InMemorySecureStore(),
      entropy: SystemEntropySource(fill: { _ in errSecNotAvailable }),
      settings: live.settings, managedPreferences: live.managedPreferences)
  }

  @Test("The failure shows on the connection, and connecting reports it instead of trying")
  func startupFails() async throws {
    let store = ConnectionStore(services: servicesWithoutEntropy())

    #expect(store.core == nil)
    let issue = try #require(store.issues.last)
    guard case .failed(let serverURL, let error) = store.phase else {
      Issue.record("expected a failed phase, got \(store.phase)")
      return
    }
    #expect(serverURL.isEmpty)
    #expect(error.message == issue.error.message)
    #expect(store.conversation("conv_a") == nil)

    await store.discover(serverURL: " http://127.0.0.1:6767 ")
    #expect(store.state == .failed(serverURL: "http://127.0.0.1:6767", message: error.message))
  }
}

// MARK: - SignOutTests

/// What one account's data does when the sign-in ends.
@MainActor
@Suite("Ending a sign-in", .timeLimit(.minutes(1)))
struct SignOutTests {
  private let address = "http://127.0.0.1:6767"

  private func serverWithSession() -> RouteServer {
    let server = RouteServer()
    server.route(
      "/v1/sessions",
      .json(
        #"{"object":"list","has_more":false,"data":[{"id":"conv_a","title":"Private","status":"idle","created_at":1,"updated_at":2}]}"#
      ))
    return server
  }

  /// An accounts server the user can sign in to with a password.
  private func accountsServer() -> RouteServer {
    let server = serverWithSession()
    server.route(
      "/.well-known/omnigent.json", .json(#"{"manifest_version":1,"auth":{"mode":"accounts"}}"#))
    server.route(
      "/v1/info", .json(#"{"single_user":false,"accounts_enabled":true,"needs_setup":false}"#))
    server.route(
      "/auth/login",
      .json(#"{"token":"tok","expires_in":3600,"user":{"id":"local"}}"#))
    return server
  }

  private func server(user: String) -> ConnectedServer {
    ConnectedServer(
      baseUrl: address, serverName: nil, userId: user, accountId: user, mode: .accounts)
  }

  private func listed(_ store: ConnectionStore) async throws {
    try await eventually("the list") { store.sessionList.session("conv_a") != nil }
  }

  private func expectNoRowsLeft(_ store: ConnectionStore) {
    let list = store.sessionList
    #expect(list.visible.isEmpty)
    #expect(list.sessionsByID.isEmpty)
    #expect(list.needsResponse.isEmpty)
    #expect(!list.isLoaded)
    #expect(list.viewerID == nil)
    #expect(list.unreadIDs.isEmpty)
    #expect(list.draftSessionIDs.isEmpty)
  }

  @Test("Signing out takes the account's sessions and open conversations away")
  func signOutForgetsTheAccount() async throws {
    let store = try disconnectedStore(accountsServer())
    await store.connect(serverURL: address)
    #expect(await store.signIn(username: "bob", password: "pw") != nil)
    try await listed(store)
    #expect(store.conversation("conv_a") != nil)
    #expect(store.workspace("conv_a") != nil)
    #expect(store.terminals("conv_a") != nil)
    let form = try #require(store.creation())
    form.stageAttachment(PendingAttachment(filename: "a", mediaType: nil, data: Data()))
    store.apply(.unreadChanged(sessionIds: ["conv_a"]))
    store.sessionList.setDraft("conv_a", true)

    await store.signOut()
    try await eventually("the sign-out") {
      if case .signInRequired = store.phase { return true }
      return false
    }
    expectNoRowsLeft(store)
    #expect(store.conversations.isEmpty)
    #expect(store.workspaceStores.isEmpty)
    #expect(store.terminalStores.isEmpty)
    #expect(store.creation()?.attachments.isEmpty == true, "the form starts over")
  }

  @Test("Disconnecting takes the rows off the screen and keeps open sessions for the next connect")
  func disconnectKeepsOpenSessions() async throws {
    let server = serverWithSession()
    let streams = FakeEventStreamTransport()
    let store = try await connectedStore(server, streams: streams)
    try await listed(store)
    let conversation = try #require(store.conversation("conv_a"))
    _ = await streams.waitForOpenedStream()

    store.disconnect()
    try await eventually("the disconnect") { store.phase == .disconnected }
    expectNoRowsLeft(store)
    #expect(store.conversation("conv_a") === conversation)

    await store.connect(serverURL: address)
    try await listed(store)
    #expect(store.sessionList.viewerID == "local")
    #expect(store.conversation("conv_a") === conversation)
    try await eventually("the stream to reopen") { streams.openedStreams.count == 2 }
  }

  @Test("A different account signing in never sees the last account's rows")
  func anotherAccount() async throws {
    let store = try await connectedStore(serverWithSession())
    try await listed(store)
    #expect(store.conversation("conv_a") != nil)
    store.apply(.connectionChanged(phase: .connected(server: server(user: "someone-else"))))
    #expect(store.sessionList.session("conv_a") == nil)
    #expect(store.conversations.isEmpty)
    #expect(store.sessionList.viewerID == "someone-else")
  }

  @Test("After a disconnect a different account still doesn't inherit open conversations")
  func anotherAccountAfterDisconnect() async throws {
    let store = try await connectedStore(serverWithSession())
    try await listed(store)
    #expect(store.conversation("conv_a") != nil)
    store.disconnect()
    try await eventually("the disconnect") { store.phase == .disconnected }
    store.apply(.connectionChanged(phase: .connected(server: server(user: "someone-else"))))
    #expect(store.conversations.isEmpty)
  }

  @Test("The same account connecting again keeps its rows and open conversations on screen")
  func sameAccount() async throws {
    let store = try await connectedStore(serverWithSession())
    try await listed(store)
    let conversation = try #require(store.conversation("conv_a"))
    store.apply(.connectionChanged(phase: .connecting(baseUrl: address)))
    store.apply(.connectionChanged(phase: .connected(server: server(user: "local"))))
    #expect(store.sessionList.session("conv_a") != nil)
    #expect(store.conversation("conv_a") === conversation)
  }

  @Test("The server ending the sign-in asks for it again and says why")
  func expiredOnARead() async throws {
    let server = accountsServer()
    let store = try disconnectedStore(server)
    await store.connect(serverURL: address)
    #expect(await store.signIn(username: "bob", password: "pw") != nil)
    try await listed(store)

    server.route("/v1/sessions", .json(#"{"detail":"expired"}"#, status: 401))
    store.refreshSessions()
    try await eventually("the sign-in request") {
      if case .signInRequired = store.phase { return true }
      return false
    }
    guard case .signInRequired(_, _, _, _, let reason) = store.phase else { return }
    #expect(reason?.requiresSignIn == true, "\(String(describing: reason))")
    #expect(store.sessionList.session("conv_a") != nil, "the same user may sign straight back in")
  }

  @Test("Signing back in after expiry reopens the conversation left open")
  func expiredThenBack() async throws {
    let server = accountsServer()
    let streams = FakeEventStreamTransport()
    let store = try disconnectedStore(server, streams: streams)
    await store.connect(serverURL: address)
    #expect(await store.signIn(username: "bob", password: "pw") != nil)
    try await listed(store)
    let conversation = try #require(store.conversation("conv_a"))
    _ = await streams.waitForOpenedStream()

    server.route("/v1/sessions", .json(#"{"detail":"expired"}"#, status: 401))
    store.refreshSessions()
    try await eventually("the sign-in request") {
      if case .signInRequired = store.phase { return true }
      return false
    }

    server.route(
      "/v1/sessions", .json(#"{"object":"list","has_more":false,"data":[]}"#))
    #expect(await store.signIn(username: "bob", password: "pw") != nil)
    try await eventually("the signed-in phase") { store.isSignedIn }
    #expect(store.conversation("conv_a") === conversation)
    try await eventually("the stream to reopen") { streams.openedStreams.count == 2 }
  }
}
