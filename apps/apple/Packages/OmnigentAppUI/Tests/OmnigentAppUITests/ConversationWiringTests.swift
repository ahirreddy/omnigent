import AppKit
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentTestSupport
import OmnigentUIComponents
import OmnigentViewTesting
import OmnigentViewTextReading
import OmnigentWorkspaceUI
import Testing

@testable import OmnigentAppUI
@testable import OmnigentStores
@testable import OmnigentTerminalStores

/// What the conversation's controls do to the session, with the header a test gives it.
@MainActor
@Suite("Conversation wiring", .serialized, .timeLimit(.minutes(1)))
struct ConversationWiringTests {
  final class Opened {
    var urls: [URL] = []
    var sessions: [String] = []
    var succeeds = true
  }

  struct Wired {
    let container: ConversationContainer
    let store: ConversationStore
    let opened: Opened
    let server: AppServer
    let sheets: SessionLivenessSheets
  }

  /// The owner's session `conv_a`, on a machine the server knows, with `settings`.
  func wired(
    _ server: AppServer = threeSessionServer(), settings: OmnigentCoreFFI.SessionSettings? = nil,
    tabRoutes: ConversationTabRoutes? = nil
  ) async throws -> Wired {
    SystemSideEffects.install()
    let connection = try await signedInStore(server)
    try await eventually("the list") { connection.sessionList.isLoaded }
    let store = ConversationStore(sessionID: "conv_a", core: try #require(connection.core))
    let header = SessionHeader(
      id: "conv_a", title: "A", status: .idle, readOnly: false, archived: false,
      workspaceFilesAllowed: true, permissionLevel: 4, failureMessage: nil,
      settings: settings ?? ConversationFixtures.settings())
    store.apply(revision: 1, change: TranscriptChange(rows: [], header: header, sections: []))
    let opened = Opened()
    let sheets = SessionLivenessSheets()
    let container = ConversationContainer(
      conversation: store, summary: connection.sessionList.session("conv_a"), terminals: nil,
      workspace: nil, panel: nil, changedFilesRevision: { 0 }, navigation: SessionCommandActions(),
      opener: OmnigentAppUI.ExternalURLOpener { url in
        opened.urls.append(url)
        return opened.succeeds
      },
      openSession: { opened.sessions.append($0) }, retry: {},
      server: connection.connectedServer, tabRoutes: tabRoutes,
      makeForkStore: { connection.makeForkStore() }, failureList: ConversationFailures(),
      forkFlow: ForkFlow(), livenessSheets: sheets)
    return Wired(
      container: container, store: store, opened: opened, server: server, sheets: sheets)
  }

  private func settings(hostID: String?, hostOnline: Bool, runnerBound: Bool)
    -> OmnigentCoreFFI.SessionSettings
  {
    OmnigentCoreFFI.SessionSettings(
      agentId: "ag_claude", harness: "claude-native", wrapper: nil, modelOverride: .notReported,
      baseModel: nil, reasoningEffort: .notReported, modelOptions: [], hostId: hostID,
      hostOnline: hostOnline, runnerOnline: false, runnerBound: runnerBound, hostResumable: nil,
      parentId: nil, sideChatSourceId: nil, routingMode: nil)
  }

  private func row(recovery: OmnigentCoreFFI.FailureRecovery?) -> OmnigentUIComponents.Row {
    let activity = OmnigentCoreFFI.Activity(
      kind: .error, title: "Response error", summary: "", status: "failed", details: [],
      isFailure: true, recovery: recovery)
    return OmnigentUIComponents.Row(
      OmnigentCoreFFI.Row(
        id: "e", role: .tool, text: "", isStreaming: false, activity: activity, attachments: [],
        callId: nil, responseId: nil, interrupted: false, author: nil, agent: nil, createdAt: 1,
        isEphemeral: false, isActivityOnly: false))
  }

  @Test("Switch Host lists the hosts, browses them and moves the session")
  func switchingHost() async throws {
    let server = threeSessionServer()
    server.route(
      "/v1/hosts/mac/runners", method: "POST", .json(#"{"runner_id":"r2"}"#, status: 201))
    let wired = try await wired(
      server, settings: settings(hostID: "box", hostOnline: false, runnerBound: true))
    var live = SessionLivenessActions()
    wired.container.addHostMoves(to: &live, sheets: SessionLivenessSheets())
    let route = try #require(live.switchHost)
    #expect(live.resume == nil)
    if case .switchHost(let current) = route.kind {
      #expect(current == "box")
    } else {
      Issue.record("the route must be Switch Host")
    }

    let hosts = try await route.actions.loadHosts().get()
    #expect(hosts.map(\.id) == ["mac", "box"])
    #expect(await route.actions.home("nowhere") == nil, "no home starts the directory empty")
    let listing = try await route.actions.browse("mac", nil).get()
    #expect(listing.folders.map(\.name) == ["src"])
    #expect((try? await route.actions.browse("nowhere", nil).get()) == nil)

    let outcome = await route.actions.submit(HostMoveChoice(hostID: "mac", workspace: "/work"))
    #expect(outcome == .moved)
    #expect(!server.requests("POST", "/v1/hosts/mac/runners").isEmpty)
  }

  @Test("A send into a session on no machine opens Resume, and the draft goes once it starts")
  func resumingSendsTheDraft() async throws {
    let server = threeSessionServer()
    server.route(
      "/v1/hosts/mac/runners", method: "POST", .json(#"{"runner_id":"r2"}"#, status: 201))
    let wired = try await wired(
      server, settings: settings(hostID: nil, hostOnline: false, runnerBound: false))
    let sheets = wired.sheets
    var live = SessionLivenessActions()
    wired.container.addHostMoves(to: &live, sheets: sheets)
    let route = try #require(live.resume)
    #expect(live.switchHost == nil)

    wired.container.composerActions.send()
    #expect(sheets.shown == .resume)
    #expect(sheets.sendsDraftOnResume)

    var choice = HostMoveChoice(hostID: "mac", workspace: "/work")
    choice.branch = "feature"
    choice.baseBranch = "main"
    #expect(await route.actions.submit(choice) == .moved)
    #expect(!sheets.sendsDraftOnResume, "the draft went")
    let launch = try #require(try server.posted("/v1/hosts/mac/runners").last)
    #expect("\(launch)".contains("feature"))
  }

  @Test("Open Sign-In Link opens the waiting page and shows its code; or says it's over")
  func signInLink() async throws {
    let server = threeSessionServer()
    let wired = try await wired(server)
    let signInPages = Opened()
    var container = wired.container
    container.signInOpener = OmnigentAppUI.ExternalURLOpener { url in
      signInPages.urls.append(url)
      return signInPages.succeeds
    }
    let open = container.openSignIn

    server.route("/v1/sessions/conv_a/sign-in-link", .json(#"{"detail":"no"}"#, status: 500))
    if case .failed = await open() {} else { Issue.record("a failed read must say so") }

    server.route("/v1/sessions/conv_a/sign-in-link", .json(#"{"pending":false}"#))
    #expect(await open() == .notPending)

    server.route(
      "/v1/sessions/conv_a/sign-in-link",
      .json(#"{"pending":true,"url":"https://login.example/x","code":"ABCD"}"#))
    #expect(await open() == .opened(code: "ABCD"))
    #expect(signInPages.urls.map(\.absoluteString) == ["https://login.example/x"])
    #expect(wired.opened.urls.isEmpty, "the in-app links opener must not get a sign-in page")

    signInPages.succeeds = false
    #expect(await open() == .failed("The browser did not open https://login.example/x."))
  }

}

extension ConversationWiringTests {
  @Test("Retry on a failed turn waits for a running one, or asks to carry on")
  func retryingATurn() async throws {
    let server = threeSessionServer()
    server.route(
      "/v1/sessions/conv_a/events", method: "POST", .json(#"{"queued":false}"#, status: 202))
    let wired = try await wired(server)
    let actions = wired.container.actions
    actions.retryFailedTurn?(row(recovery: nil))
    #expect(server.requests("POST", "/v1/sessions/conv_a/events").isEmpty, "nothing to recover")

    actions.retryFailedTurn?(row(recovery: .continue))
    try await eventually("the retry") {
      !server.requests("POST", "/v1/sessions/conv_a/events").isEmpty
    }
    wired.store.apply(
      revision: 2,
      change: TranscriptChange(
        rows: [],
        header: SessionHeader(
          id: "conv_a", title: "A", status: .running, readOnly: false, archived: false,
          permissionLevel: 4, failureMessage: nil, settings: ConversationFixtures.settings()),
        sections: []))
    actions.retryFailedTurn?(row(recovery: .resume))
    #expect(wired.container.failures == ["Wait for the current turn to finish before retrying."])
  }

  @Test("Stop reaches the session; a file that can't be read is reported; a bad chip is ignored")
  func composerControls() async throws {
    let server = threeSessionServer()
    server.route(
      "/v1/sessions/conv_a/events", method: "POST", .json(#"{"queued":false}"#, status: 202))
    let wired = try await wired(server)
    let actions = wired.container.composerActions
    actions.interrupt?()
    try await eventually("the stop") {
      !server.requests("POST", "/v1/sessions/conv_a/events").isEmpty
    }
    let missing = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).txt")
    actions.addAttachments?([.file(url: missing)])
    try await eventually("the report") { !wired.container.failures.isEmpty }
    #expect(wired.container.failures.first?.contains(missing.lastPathComponent) == true)
    actions.dismissDeliveryError?()
  }

  @Test("Fork from a message opens the sheet at that message; forking opens the copy")
  func forkingFromAMessage() async throws {
    let server = threeSessionServer()
    let source = sessionRow("conv_a", host: "mac", workspace: "/w", updatedAt: 9)
    server.route(
      "/v1/sessions", method: "GET",
      .json(
        #"{"object":"list","data":[\#(source.replacingOccurrences(of: "\"host_id\"", with: "\"agent_id\":\"ag_claude\",\"host_id\""))],"has_more":false}"#
      ))
    server.route(
      "/v1/sessions/conv_a/fork", method: "POST",
      .json(#"{"id":"conv_f","status":"idle","created_at":5,"permission_level":4}"#, status: 201))
    let wired = try await wired(server)
    let forkable = wired.container.forkable(ConversationActions())
    #expect(forkable.forkFrom != nil)
    #expect(forkable.forkToRecover != nil)
    #expect(wired.container.forkSession != nil)

    wired.container.forkSession?()
    try await Task.sleep(for: .milliseconds(30))
    let actions = wired.container.forkActions
    let choices = ForkChoices(agentID: "ag_claude", directory: "/w", start: false, hostID: "mac")
    actions.selectionChanged?(choices.selection)
    actions.forkWith(choices)
    try await eventually("the copy") { wired.opened.sessions == ["conv_f"] }
    actions.cancel()
  }

  @Test("A row's side question and a sub-agent open as tabs where tabs route them")
  func routedRows() async throws {
    final class Routed {
      var sideChats: [String] = []
      var sessions: [String] = []
    }
    let routed = Routed()
    let routes = ConversationTabRoutes(
      openHarness: {}, openTerminal: { _ in },
      openSideChat: { id, _ in routed.sideChats.append(id) },
      openNewSideChat: nil, openSession: { routed.sessions.append($0) })
    let wired = try await wired(tabRoutes: routes)
    let actions = wired.container.routed(ConversationActions())
    actions.openSideChat?(row(recovery: nil))
    actions.openChild?("conv_child")
    actions.openSession?("conv_b")
    #expect(routed.sideChats == ["e"])
    #expect(routed.sessions == ["conv_child", "conv_b"])
    wired.container.toolRoutes.showPullRequests()
    wired.container.toolRoutes.showGoal()
    wired.container.toolRoutes.report("A problem")
    #expect(wired.container.failures == ["A problem"])
  }

  @Test("The @ menu lists the browsed folder, and deeper paths for a filter")
  func mentionSearch() async throws {
    let workspace = WorkspaceBrowserModel(source: SampleWorkspaceDataSource())
    let search = ConversationContainer.mentionSearch(workspace)
    #expect(try await !search("").isEmpty)
    await #expect(throws: CoreError.self) { try await search("nowhere/at/all") }
  }
}

// MARK: - More Actions

/// The connection's count of file changes, moved from outside the container.
@MainActor
@Observable
private final class RevisionSource {
  var revision = 0
}

extension ConversationWiringTests {
  @Test("A file change the agent made refreshes the changed files the panel shows")
  func changedFilesRefresh() async throws {
    let wired = try await wired()
    let data = SampleWorkspaceDataSource()
    let workspace = WorkspaceBrowserModel(source: data)
    let source = RevisionSource()
    let store = wired.store
    // Nothing above the container renders for the count: the container follows it by itself.
    let screen = OffscreenWindow(
      ConversationContainer(
        conversation: store, summary: nil, terminals: nil, workspace: workspace, panel: nil,
        changedFilesRevision: { source.revision }, navigation: SessionCommandActions(),
        opener: ExternalURLOpener { _ in true }, openSession: { _ in }, retry: {}, server: nil,
        tabRoutes: nil, makeForkStore: { nil }, failureList: ConversationFailures(),
        forkFlow: ForkFlow(), livenessSheets: SessionLivenessSheets()
      ).makeView(in: .init()), width: 1000, height: 600)
    defer { screen.close() }
    try await pause(screen)
    let before = data.requests.count(where: { $0.hasPrefix("changes") })
    source.revision += 1
    try await settle(screen, until: "the changes") {
      data.requests.count(where: { $0.hasPrefix("changes") }) > before
    }
  }
}

extension ConversationWiringTests {
  @Test(
    "Recovery from a child absent from the list forks the displayed child, under its own grants")
  func unlistedChildRecovery() async throws {
    let server = threeSessionServer()
    let child = "conv_side"
    let path = "/v1/sessions/\(child)"
    let record =
      #"{"id":"conv_side","parent_session_id":"conv_a","status":"idle","created_at":1,"agent_id":"ag_child","permission_level":1,"host_id":"mac"}"#
    server.route(path, .json(record))
    server.route(path + "/items", .json(#"{"data":[],"has_more":false}"#))
    let streams = FakeEventStreamTransport()
    let connection = try await signedInStore(server, streams: streams)
    try await eventually("the session list") { connection.sessionList.isLoaded }
    let session = ServerSession(connection: connection, opener: ExternalURLOpener { _ in true })
    session.keepOpen([child])
    let conversation = try #require(connection.openConversation(child))
    defer { session.keepOpen([]) }
    try await eventually("the child stream") {
      streams.openedStreams.contains { $0.request.url.contains(path + "/stream") }
    }
    let opened = try #require(
      streams.openedStreams.first { $0.request.url.contains(path + "/stream") })
    opened.sink.response(
      status: 200, headers: [HttpHeader(name: "Content-Type", value: "text/event-stream")])
    opened.sink.chunk(
      bytes: Data(#"event: session.heartbeat\#ndata: {"type":"session.heartbeat"}\#n\#n"#.utf8))
    try await eventually("the child transcript header") {
      conversation.isHydrated && conversation.header?.id == child
    }
    let view = connectedView(session, WindowSelection(.session("conv_a")))
    let chat = try #require(view.chat(child, in: "conv_a", sideChatOf: "conv_a"))
    #expect(chat.summary == nil)
    let recover = try #require(chat.forkable(ConversationActions()).forkToRecover)
    recover(true)
    try await eventually("the child's recovery form") { chat.forkFlow.context != nil }
    #expect(chat.forkFlow.context?.source.id == child)
    #expect(chat.forkFlow.context?.kind == .anotherDirectory)
    chat.forkFlow.cancel()
    server.route(path, .json(#"{"detail":"Read access revoked"}"#, status: 403))
    recover(false)
    try await eventually("the failed child lookup") { !chat.failures.isEmpty }
    #expect(chat.forkFlow.context == nil)
    #expect(try server.posted("/v1/sessions/conv_a/fork").isEmpty)
  }

  @Test(
    "A pending source lookup belongs to its original form and account", arguments: [true, false])
  func abandonSourceLookup(cancel: Bool) async throws {
    let flow = ForkFlow()
    var isCurrent = true
    let gate = RouteGate()
    defer { gate.release() }
    let resolve: @MainActor () async -> Void = {
      await flow.resolveRecoverySource(
        "conv_src", isCurrent: { isCurrent },
        load: { _ in
          await gate.pass()
          return .failure(.InvalidUrl(message: "No access"))
        },
        report: { Issue.record("Reported an old lookup: \($0)") },
        use: { _ in Issue.record("Opened the old source") })
    }
    let lookup = Task { await resolve() }
    try await eventually("the source lookup") { gate.arrivals == 1 }
    await resolve()
    if cancel { flow.cancel() } else { isCurrent = false }
    gate.release()
    await lookup.value
    #expect(gate.arrivals == 1)
  }
}

// MARK: - Terminal Split

/// The split Terminal view's actions (`splittable_terminal_view_ui`): who gets them, and what
/// Split Right and Close Pane ask the server for.
extension ConversationWiringTests {
  private struct SplitPage {
    let container: ConversationContainer
    let terminals: TerminalStore
    let server: AppServer
    let defaults: UserDefaults
  }

  private func splitRow(_ id: String, isAgent: Bool) -> TerminalRow {
    TerminalRow(
      terminal: TerminalResource(
        id: id, sessionId: "conv_a", terminalName: isAgent ? "agent" : "zsh", sessionKey: id,
        running: true, environment: nil, directAttachUrl: nil, isAgentTerminal: isAgent,
        displayLabel: isAgent ? "Agent" : "zsh"),
      status: .idle)
  }

  private func splitServer() -> AppServer {
    let server = threeSessionServer()
    server.route("/v1/sessions/conv_a/agent", .json(#"{"terminals":["zsh","bash"]}"#))
    server.route(
      "/v1/sessions/conv_a/resources/terminals",
      .json(#"{"object":"list","data":[],"has_more":false}"#))
    server.route(
      "/v1/sessions/conv_a/resources/terminals", method: "POST",
      .json(#"{"id":"terminal_zsh_1","type":"terminal","metadata":{"running":true}}"#, status: 201))
    return server
  }

  /// `conv_a` in Terminal view with its agent's pane up, for a viewer at `permission`.
  private func splitPage(permission: Int64 = 4, offered: Bool = true) async throws -> SplitPage {
    let server = splitServer()
    let session = try await signedInSession(server)
    // Stores of their own, so the core's reads for an open session replace neither the header
    // nor the terminal list the test gives them.
    let core = try #require(session.connection.core)
    let store = ConversationStore(sessionID: "conv_a", core: core)
    let header = SessionHeader(
      id: "conv_a", title: "A", status: .idle, readOnly: false, archived: false,
      permissionLevel: permission, failureMessage: nil,
      settings: ConversationFixtures.settings(harness: "claude-native"))
    store.apply(revision: 1, change: TranscriptChange(rows: [], header: header, sections: []))
    let terminals = TerminalStore(terminals: SessionTerminalsStore(sessionID: "conv_a", core: core))
    let agent = splitRow("terminal_agent", isAgent: true)
    terminals.terminals.apply(terminals: [agent], harness: .ready(terminal: agent.terminal))
    await terminals.terminals.loadDeclaredTerminalNames()
    let suite = "terminal-split-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defaults.removePersistentDomain(forName: suite)
    let container = ConversationContainer(
      conversation: store, summary: nil, terminals: terminals, workspace: nil, panel: nil,
      changedFilesRevision: { 0 }, navigation: SessionCommandActions(),
      opener: OmnigentAppUI.ExternalURLOpener { _ in true }, openSession: { _ in }, retry: {},
      offersTerminalSplit: offered, terminalSplits: TerminalSplitRegistry(defaults: defaults),
      failureList: ConversationFailures(), forkFlow: ForkFlow(),
      livenessSheets: SessionLivenessSheets())
    return SplitPage(container: container, terminals: terminals, server: server, defaults: defaults)
  }

  @Test("The Terminal view splits for its owner where the server offers it, at regular width")
  func terminalSplitOffered() async throws {
    let page = try await splitPage()
    let controls = try #require(
      page.container.terminalSplitControls(isRegularWidth: true) { _ in })
    #expect(controls.shells == ["zsh", "bash"])
    #expect(page.container.terminalSplitControls(isRegularWidth: false) { _ in } == nil)
    let viewer = try await splitPage(permission: 1)
    #expect(viewer.container.terminalSplitControls(isRegularWidth: true) { _ in } == nil)
    let off = try await splitPage(offered: false)
    #expect(off.container.terminalSplitControls(isRegularWidth: true) { _ in } == nil)
    let shells = ConversationContainer.splitShells(["zsh", "bash"], preferred: "bash")
    #expect(shells == ["bash", "zsh"])
    #expect(ConversationContainer.splitShells(["zsh"], preferred: "fish") == ["zsh"])
  }

  @Test("Split Right starts the chosen shell beside the agent's pane and remembers it")
  func terminalSplitRight() async throws {
    let page = try await splitPage()
    var reported: [String] = []
    let controls = try #require(
      page.container.terminalSplitControls(isRegularWidth: true) { reported.append($0) })
    controls.split(.columns, "bash")
    try await eventually("the split") { controls.panes.state != nil }
    #expect(controls.panes.state?.layout.keys == [.agent, .shell("terminal_zsh_1")])
    #expect(controls.panes.state?.focused == .shell("terminal_zsh_1"))
    let body = try page.server.posted("/v1/sessions/conv_a/resources/terminals").last
    #expect(String(describing: body).contains("bash"))
    #expect(PreferredTerminal.stored(in: page.defaults) == "bash")
    #expect(reported.isEmpty)

    // A listed shell asks before it ends; one the list no longer holds just goes.
    let agent = splitRow("terminal_agent", isAgent: true)
    page.terminals.terminals.apply(
      terminals: [agent, splitRow("terminal_zsh_1", isAgent: false)],
      harness: .ready(terminal: agent.terminal))
    controls.close(.shell("terminal_zsh_1"))
    #expect(controls.panes.closingShell == "terminal_zsh_1")
    controls.panes.closingShell = nil
    controls.panes.split(with: "terminal_gone", axis: .rows)
    controls.close(.shell("terminal_gone"))
    #expect(controls.panes.state?.layout.keys == [.agent, .shell("terminal_zsh_1")])
  }

  @Test("A split keeps its shell panes while the agent's terminal is down, as the web's")
  func terminalSplitKeptWhileAgentIsDown() async throws {
    let page = try await splitPage()
    let panes = page.container.terminalSplits.panes(of: "conv_a")
    panes.split(with: "terminal_zsh_1", axis: .columns)
    let shell = splitRow("terminal_zsh_1", isAgent: false)
    page.terminals.terminals.apply(terminals: [shell], harness: .unavailable)
    #expect(page.container.terminalSplitPanes(isRegularWidth: true) == nil)
    #expect(page.container.keptTerminalSplit(isRegularWidth: true) === panes)
    #expect(page.container.state.terminalKeepsPanes)
    // With no shell of the split left running, the stopped state shows alone.
    page.terminals.terminals.apply(terminals: [], harness: .unavailable)
    #expect(page.container.keptTerminalSplit(isRegularWidth: true) == nil)
    let viewer = try await splitPage(permission: 1)
    viewer.terminals.terminals.apply(terminals: [shell], harness: .unavailable)
    #expect(viewer.container.keptTerminalSplit(isRegularWidth: true) == nil)
  }
}

// MARK: - MCP Panel Adapter

extension ConversationWiringTests {
  @Test("A session registry sign-in refreshes its account and offline sessions offer no actions")
  func mcpSignInRefresh() async throws {
    let server = threeSessionServer()
    server.route(
      "/v1/agents/agent", .json(#"{"mcp_servers":[{"name":"search","transport":"registry"}]}"#))
    server.route(
      "/v1/hosts/host/mcp-servers",
      .json(#"{"mcp_servers":[{"name":"chrome-devtools","harness":"codex"}]}"#))
    server.route(
      "/v1/info",
      .json(#"{"single_user":true,"accounts_enabled":false,"enabled_connections":["mcp"]}"#))
    let services = "/v1/mcp-registry/services"
    server.route(
      services,
      .json(#"{"data":[{"id":"search","title":"Search","auth":"oauth","connected":false}]}"#))
    let wired = try await wired(
      server, settings: ConversationFixtures.settings(harness: "codex-native"))
    var container = wired.container
    let opened = Opened()
    container.signInOpener = OmnigentAppUI.ExternalURLOpener { url in
      opened.urls.append(url)
      return opened.succeeds
    }
    let actions = container.extras.mcp
    await actions.watch?()
    func panel() -> McpServersPanelState? {
      ComposerAdapter.mcpPanel(wired.store, server: container.server)
    }
    #expect(panel()?.rows.map(\.name) == ["chrome-devtools", "search"])
    let signIn = try #require(panel()?.rows.last?.action)
    actions.perform?(signIn)
    try await eventually("the account sign-in opens") { opened.urls.count == 1 }
    #expect(opened.urls.first?.path == "/settings/mcp")
    server.route(
      services,
      .json(#"{"data":[{"id":"search","title":"Search","auth":"oauth","connected":true}]}"#))
    await actions.watch?()
    #expect(panel()?.rows.last?.account == "Connected" && panel()?.rows.last?.action == nil)
    wired.store.offlineChanged(true)
    #expect(panel()?.rows.isEmpty == true && panel()?.scopeID == nil)
  }
}

// MARK: - Composer Adapter

@MainActor
@Suite("Composer adapter integration")
struct ComposerAdapterIntegrationTests {
  private typealias Fixtures = ConversationFixtures

  @Test("Queue edits, mentions, quotes, and file attachment errors flow through the adapter")
  func queueMentionsQuotesAndFiles() async throws {
    let composer = try await Fixtures.store().composer
    let extras = ComposerAdapter.extras(
      composer, isRunning: { true }, reconnect: {}, prompts: { ["last"] })
    composer.text = "first"
    extras.queueDraft?()
    let item = try #require(composer.queue.items.first)
    let message = QueuedMessage(id: String(item.id), text: "", state: .queued, files: [], mentions: [])
    extras.editQueued?(message, "edited")
    #expect(composer.queue.items.map(\.text) == ["edited"])
    extras.removeQueued?(message)
    #expect(composer.queue.items.isEmpty)

    composer.text = "before"
    composer.quote("selected")
    extras.quotes.editLead?(0, "lead")
    extras.quotes.remove?(0)
    #expect(composer.quotes.isEmpty && composer.text == "lead")

    extras.attachMention?("src/a.swift")
    extras.removeMention?("src/a.swift")
    #expect(composer.mentions.isEmpty)
    #expect(extras.recallPrevious?() == "last")

    let directory = FileManager.default.temporaryDirectory
      .appending(path: UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let readable = directory.appending(path: "notes.txt")
    try Data("hello".utf8).write(to: readable)
    let failures = await ComposerAdapter.add(
      [.file(url: directory.appending(path: "missing.txt")), .file(url: readable)], to: composer)
    #expect(failures.count == 1)
    #expect(composer.attachments.items.contains { $0.filename == "notes.txt" })
  }

  @Test("Switching a live terminal clears the old approval menu and follows its own report")
  func newHarnessMode() async throws {
    let codex = Fixtures.settings(harness: "codex-native", wrapper: "codex-native-ui")
    let codexApproval = Fixtures.section("approval", details: [("mode", "approve-for-me")])
    let store = try await Fixtures.store(header: Fixtures.header(settings: codex))
    store.composer.configuration = Fixtures.configuration(
      harness: codex.harness, wrapper: codex.wrapper)
    store.apply(revision: 2, change: .init(rows: [], header: nil, sections: [codexApproval]))
    #expect(store.composer.approvalModeMenu?.selected == "approve-for-me")
    let claude = Fixtures.settings(harness: "claude-native", wrapper: "claude-code-native-ui")
    store.apply(
      revision: 3, change: .init(rows: [], header: Fixtures.header(settings: claude), sections: nil)
    )
    #expect(store.composer.approvalModeMenu == nil && store.composer.configurationRevision == 1)
    store.composer.configuration = Fixtures.configuration(
      harness: claude.harness, wrapper: claude.wrapper)
    let permission = Fixtures.section("permission", details: [("mode", "acceptEdits")])
    store.apply(
      revision: 4, change: .init(rows: [], header: nil, sections: [codexApproval, permission]))
    #expect(store.composer.approvalModeMenu?.selected == "acceptEdits")
  }

  @Test("Mount reads the selected suite and only changed composer settings publish")
  func storedPreferences() async throws {
    let defaults = try scratchDefaults()
    var value = StoredComposerPreferences(submitWithCommandReturn: true, alwaysSteer: false)
    var changes: [StoredComposerPreferences] = []
    let reader = ComposerPreferencesReader(
      preferences: NativeValue(
        get: { value },
        set: {
          value = $0
          changes.append($0)
        }), defaults: defaults)
    defer { withExtendedLifetime(reader) {} }
    #expect(changes == [.init(submitWithCommandReturn: false, alwaysSteer: true)])
    defaults.set(true, forKey: ComposerPreferences.submitWithCommandReturnKey)
    try await eventually("the submit key preference") { value.submitWithCommandReturn }
    defaults.set(false, forKey: ComposerPreferences.alwaysSteerKey)
    try await eventually("the steer preference") { !value.alwaysSteer }
    #expect(changes.count == 3)
  }
}
