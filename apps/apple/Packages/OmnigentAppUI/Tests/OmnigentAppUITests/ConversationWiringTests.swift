import AppKit
import Foundation
import Observation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentTestSupport
import OmnigentUIComponents
import OmnigentViewTesting
import OmnigentViewTextReading
import OmnigentWorkspaceUI
import Synchronization
import Testing

@testable import OmnigentAppUI
@testable import OmnigentStores
@testable import OmnigentTerminalStores

@Observable private final class RevisionSource { var revision = 0 }

@Suite("Conversation wiring", .serialized, .timeLimit(.minutes(1))) struct ConversationWiringTests {
  private let base = "/v1/sessions/conv_a"
  private func setHeader(_ store: ConversationStore, _ hdr: SessionHeader, rev: UInt64? = nil) {
    store.apply(
      revision: rev ?? store.revision + 1, change: .init(rows: [], header: hdr, sections: nil))
  }
  private struct Wired {
    let container: ConversationContainer
    let store: ConversationStore
    let opened: Opened
    let sheets: SessionLivenessSheets
  }
  private func wired(
    _ srv: ScriptedServer = threeSessionServer(), conn: ConnectionStore? = nil,
    cfg: SessionSettings? = nil, routes: ConversationTabRoutes? = nil, terms: TerminalStore? = nil,
    files: WorkspaceBrowserModel? = nil, rev: @escaping @MainActor () -> Int = { 0 },
    split: Bool = false, splits: TerminalSplitRegistry? = nil
  ) async throws -> Wired {
    let storeConn = if let conn { conn } else { try await signedInStore(srv, listLoaded: true) }
    let store = ConversationStore(sessionID: "conv_a", core: try req(storeConn.core))
    setHeader(
      store, Fix.header(id: "conv_a", settings: cfg ?? Fix.settings(), permission: 4), rev: 1)
    let (opened, sheets) = (Opened(), SessionLivenessSheets())
    let cont = ConversationContainer(
      conversation: store, summary: storeConn.sessionList.session("conv_a"), terminals: terms,
      workspace: files, panel: nil, changedFilesRevision: rev, navigation: SessionCommandActions(),
      opener: opened.opener, openSession: { opened.sessions.append($0) }, retry: {},
      server: storeConn.connectedServer, tabRoutes: routes,
      makeForkStore: { storeConn.makeForkStore() }, offersTerminalSplit: split,
      terminalSplits: try splits ?? TerminalSplitRegistry(defaults: scratchDefaults()),
      failureList: ConversationFailures(), forkFlow: ForkFlow(), livenessSheets: sheets)
    return Wired(container: cont, store: store, opened: opened, sheets: sheets)
  }
  private func errorRow(_ rec: FailureRecovery? = nil) -> UIRow {
    .init(
      Fix.row(
        "e", "", role: .tool,
        activity: .init(
          kind: .error, title: "Response error", summary: "", status: "failed", details: [],
          isFailure: true, recovery: rec), createdAt: 1))
  }
  @Test func hostSwitchResumeSignInRetryAndComposerControls() async throws {
    let (srv, runners, events) = (threeSessionServer(), "/v1/hosts/mac/runners", "\(base)/events")
    srv.post(runners, #"{"runner_id":"r2"}"#, 201)
    srv.post(events, #"{"queued":false}"#, 202)
    let item = try await wired(
      srv,
      cfg: Fix.settings(
        agentID: "ag_claude", harness: "claude-native", hostID: "box", hostOnline: false))
    let cont = item.container
    var (live, resLive) = (SessionLivenessActions(), SessionLivenessActions())
    cont.addHostMoves(to: &live, sheets: item.sheets)
    let route = try req(live.switchHost)
    var choice = HostMoveChoice(hostID: "mac", workspace: "/work")
    let (hosts, listing, moved) = try await (
      route.actions.loadHosts().get(), route.actions.browse("mac", nil).get(),
      route.actions.submit(choice)
    )
    setHeader(
      item.store,
      Fix.header(
        id: "conv_a",
        settings: Fix.settings(
          agentID: "ag_claude", harness: "claude-native", hostID: nil, hostOnline: false,
          runnerBound: false)))
    cont.addHostMoves(to: &resLive, sheets: item.sheets)
    let resRoute = try req(resLive.resume)
    cont.composerActions.send()
    (choice.branch, choice.baseBranch) = ("feature", "main")
    let (resOut, launch) = try await (
      resRoute.actions.submit(choice), srv.lastBody("POST", runners)
    )
    setHeader(
      item.store, Fix.header(id: "conv_a", settings: Fix.settings(harness: "claude-native")))
    let (signInPages, linkPath) = (Opened(), "\(base)/sign-in-link")
    let copy = mod(cont) { $0.signInOpener = signInPages.opener }
    srv.json(linkPath, #"{"pending":false}"#)
    let notPending = await copy.openSignIn()
    srv.json(linkPath, #"{"pending":true,"url":"https://login.example/x","code":"ABCD"}"#)
    let signInRes = await copy.openSignIn()
    signInPages.succeeds = false
    let refused = await copy.openSignIn()
    cont.actions.retryFailedTurn?(errorRow(.continue))
    await wait { srv.has("POST", events) }
    cont.composerActions.interrupt?()
    await wait { srv.hits(events, "POST") >= 2 }
    setHeader(item.store, Fix.header(id: "conv_a", settings: Fix.settings(), status: .running))
    cont.actions.retryFailedTurn?(errorRow(.resume))
    let missing = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).txt")
    cont.composerActions.addAttachments?([.file(url: missing)])
    await wait { cont.failures.count >= 2 }
    chk(
      live.resume == nil, hosts.map(\.id) == ["mac", "box"], listing.folders.map(\.name) == ["src"],
      moved == .moved, resLive.switchHost == nil, item.sheets.shown == .resume, resOut == .moved,
      !item.sheets.sendsDraftOnResume, "\(launch)".contains("feature"), notPending == .notPending,
      signInRes == .opened(code: "ABCD"),
      signInPages.urls.map(\.absoluteString) == ["https://login.example/x"],
      refused == .failed("The browser did not open https://login.example/x."),
      cont.failures.first == "Wait for the current turn to finish before retrying.",
      cont.failures.last?.contains(missing.lastPathComponent) == true)
  }
  @Test func forkingRoutesMentionsChangedFilesMCPAndChildRecovery() async throws {
    let (srv, mcpPath, sidePath) = (
      threeSessionServer(), "/v1/mcp-registry/services", "/v1/sessions/conv_side"
    )
    let row = sessionRow("conv_a", host: "mac", workspace: "/w", updatedAt: 9).replacingOccurrences(
      of: "\"host_id\"", with: "\"agent_id\":\"ag_claude\",\"host_id\"")
    srv.list("/v1/sessions", [row])
    srv.json(
      "/v1/info", #"{"single_user":true,"accounts_enabled":false,"enabled_connections":["mcp"]}"#)
    srv.routeAll([
      "/v1/agents/agent": #"{"mcp_servers":[{"name":"search","transport":"registry"}]}"#,
      "/v1/hosts/host/mcp-servers":
        #"{"mcp_servers":[{"name":"chrome-devtools","harness":"codex"}]}"#,
      mcpPath: #"{"data":[{"id":"search","title":"Search","auth":"oauth","connected":false}]}"#,
      sidePath:
        #"{"id":"conv_side","parent_session_id":"conv_a","status":"idle","created_at":1,"agent_id":"ag_child","permission_level":1,"host_id":"mac"}"#,
      "\(sidePath)/items": #"{"data":[],"has_more":false}"#,
    ])
    srv.post(
      "\(base)/fork", #"{"id":"conv_f","status":"idle","created_at":5,"permission_level":4}"#, 201)
    var (sideChats, sessions) = ([String](), [String]())
    let routes = ConversationTabRoutes(
      openHarness: {}, openTerminal: { _ in }, openSideChat: { id, _ in sideChats.append(id) },
      openNewSideChat: nil, openSession: { sessions.append($0) })
    let data = SampleWorkspaceDataSource()
    let (workspace, rev, streams) = (
      WorkspaceBrowserModel(source: data), RevisionSource(), FakeEventStreamTransport()
    )
    let conn = try await signedInStore(srv, streams: streams, listLoaded: true)
    let item = try await wired(
      srv, conn: conn, cfg: Fix.settings(harness: "codex-native"), routes: routes, files: workspace,
      rev: { rev.revision })
    let cont = item.container
    cont.forkActions.forkWith(
      ForkChoices(agentID: "ag_claude", directory: "/w", start: false, hostID: "mac"))
    await wait { item.opened.sessions == ["conv_f"] }
    let routed = cont.routed(ConversationActions())
    routed.openSideChat?(errorRow())
    routed.openChild?("conv_child")
    cont.toolRoutes.report("A problem")
    let search = ConversationContainer.mentionSearch(workspace)
    let screen = openWin(cont.makeView(), 1000, 600)
    defer { screen.close() }
    await screen.pause()
    let before = data.requests.count { $0.hasPrefix("changes") }
    rev.revision += 1
    await screen.wait { data.requests.count { $0.hasPrefix("changes") } > before }
    let mcpCont = mod(cont) { $0.signInOpener = item.opened.opener }
    let mcp = mcpCont.composerExtras.mcp
    let panel = { ComposerAdapter.mcpPanel(item.store, server: mcpCont.server) }
    await mcp.watch?()
    #expect(panel()?.rows.map(\.name) == ["chrome-devtools", "search"])
    mcp.perform?(try req(panel()?.rows.last?.action))
    await wait { item.opened.urls.count == 1 }
    srv.json(
      mcpPath, #"{"data":[{"id":"search","title":"Search","auth":"oauth","connected":true}]}"#)
    await mcp.watch?()
    let connected = panel()?.rows.last
    item.store.offlineChanged(true)
    let session = ServerSession(
      connection: conn, opener: OmnigentAppUI.ExternalURLOpener { _ in true })
    session.keepOpen(["conv_side"])
    let conv = try req(conn.openConversation("conv_side"))
    defer { session.keepOpen([]) }
    let childStream = {
      streams.openedStreams.first { $0.request.url.contains("\(sidePath)/stream") }
    }
    await wait { childStream() != nil }
    let sink = try req(childStream()).sink
    sink.response(status: 200, headers: [.init(name: "Content-Type", value: "text/event-stream")])
    sink.chunk(bytes: TestJSON.sse("session.heartbeat", #"{"type":"session.heartbeat"}"#))
    await wait { conv.isHydrated && conv.header?.id == "conv_side" }
    let chatView = try req(
      connectedView(session, WindowSelection(.session("conv_a"))).chat(
        "conv_side", in: "conv_a", sideChatOf: "conv_a"))
    try req(chatView.forkable(ConversationActions()).forkToRecover)(true)
    await wait { chatView.forkFlow.context != nil }
    chk(
      sideChats == ["e"], sessions == ["conv_child"], !(try await search("")).isEmpty,
      cont.failures == ["A problem"], item.opened.urls.first?.path == "/settings/mcp",
      connected?.account == "Connected", panel()?.rows.isEmpty == true,
      chatView.forkFlow.context?.source.id == "conv_side",
      chatView.forkFlow.context?.kind == .anotherDirectory)
    await #expect(throws: CoreError.self) { try await search("nowhere/at/all") }
  }
  @Test func terminalSplitAndComposerAdapterWiring() async throws {
    let (srv, termPath) = (threeSessionServer(), "\(base)/resources/terminals")
    srv.json("\(base)/agent", #"{"terminals":["zsh","bash"]}"#)
    srv.list(termPath, [])
    srv.post(
      termPath, #"{"id":"terminal_zsh_1","type":"terminal","metadata":{"running":true}}"#, 201)
    let (defs, conn) = (try scratchDefaults(), try await signedInStore(srv))
    let terms = TerminalStore(
      terminals: SessionTerminalsStore(sessionID: "conv_a", core: try req(conn.core)))
    let (agent, shell) = (
      TerminalRow(terminal: Fix.terminal("terminal_agent", isAgent: true), status: .idle),
      TerminalRow(terminal: Fix.terminal("terminal_zsh_1"), status: .idle)
    )
    terms.terminals.apply(terminals: [agent], harness: .ready(terminal: agent.terminal))
    await terms.terminals.loadDeclaredTerminalNames()
    let claude = Fix.settings(harness: "claude-native")
    let item = try await wired(
      srv, conn: conn, cfg: claude, terms: terms, split: true,
      splits: TerminalSplitRegistry(defaults: defs))
    let cont = item.container
    let controls = try req(cont.terminalSplitControls(isRegularWidth: true) { _ in })
    controls.split(.columns, "bash")
    await wait { controls.panes.state != nil }
    terms.terminals.apply(terminals: [agent, shell], harness: .ready(terminal: agent.terminal))
    controls.close(.shell("terminal_zsh_1"))
    let closingOK = controls.panes.closingShell == "terminal_zsh_1"
    terms.terminals.apply(terminals: [shell], harness: .unavailable)
    let keptDown = cont.keptTerminalSplit(isRegularWidth: true) === controls.panes
    setHeader(item.store, Fix.header(id: "conv_a", settings: claude, permission: 1))
    let comp = try await Fix.store().composer
    let extras = ComposerAdapter.extras(
      comp, isRunning: { true }, reconnect: {}, prompts: { ["last"] })
    comp.text = "first"
    extras.queueDraft?()
    let queued = QueuedMessage(
      id: String(try req(comp.queue.items.first).id), text: "", state: .queued, files: [],
      mentions: [])
    extras.editQueued?(queued, "edited")
    let editedTexts = comp.queue.items.map(\.text)
    extras.removeQueued?(queued)
    comp.quote("sel")
    extras.quotes.editLead?(0, "lead")
    extras.quotes.remove?(0)
    let codex = Fix.settings(harness: "codex-native", wrapper: "codex-native-ui")
    let modeStore = try await Fix.store(header: Fix.header(settings: codex))
    modeStore.composer.configuration = Fix.config(harness: codex.harness, wrapper: codex.wrapper)
    modeStore.apply(
      revision: 2,
      change: .init(
        rows: [], header: nil,
        sections: [Fix.section("approval", details: [("mode", "approve-for-me")])]))
    let codexMode = modeStore.composer.approvalModeMenu?.selected
    setHeader(
      modeStore,
      Fix.header(settings: Fix.settings(harness: "claude-native", wrapper: "claude-code-native-ui"))
    )
    var val = StoredComposerPreferences(submitWithCommandReturn: true, alwaysSteer: false)
    let reader = ComposerPreferencesReader(
      preferences: NativeValue(get: { val }, set: { val = $0 }), defaults: defs)
    defer { withExtendedLifetime(reader) {} }
    defs.set(true, forKey: ComposerPreferences.submitWithCommandReturnKey)
    await wait { val.submitWithCommandReturn }
    chk(
      controls.shells == ["zsh", "bash"],
      cont.terminalSplitControls(isRegularWidth: false) { _ in } == nil,
      ConversationContainer.splitShells(["zsh", "bash"], preferred: "bash") == ["bash", "zsh"],
      controls.panes.state?.layout.keys == [.agent, .shell("terminal_zsh_1")],
      PreferredTerminal.stored(in: defs) == "bash", closingOK, keptDown,
      cont.keptTerminalSplit(isRegularWidth: true) == nil, editedTexts == ["edited"],
      comp.queue.items.isEmpty, comp.text == "lead", extras.recallPrevious?() == "last",
      codexMode == "approve-for-me", modeStore.composer.approvalModeMenu == nil)
  }
}

@Suite("Conversation routes, transcript and goals", .timeLimit(.minutes(1)))
struct ConversationRoutesAndGoalsTests {
  private let goalPath = "/v1/sessions/conv/codex_goal"
  private let cWrap = "claude-code-native-ui"
  private func goalStore(_ conn: ConnectionStore) throws -> ConversationStore {
    let store = ConversationStore(sessionID: "conv", core: try req(conn.core))
    store.apply(
      revision: 1,
      change: .init(
        rows: [],
        header: Fix.header(
          settings: Fix.settings(harness: "codex-native", wrapper: "codex-native-ui")),
        sections: [Fix.section("collaboration", summary: "Plan")]))
    store.hydrated()
    return store
  }
  @Test func modePanelRoutesTranscriptPagingAndGoals() async throws {
    let (groups, route, defs) = (Groups(), ConversationModeRoute(), try scratchDefaults())
    (route.remembered, route.mode) = (groups.viewChoice("s"), .terminal)
    let panel: (String, String, String) -> ConversationPanelRoute = { id, viewer, srv in
      run(ConversationPanelRoute()) {
        $0.remember(
          sessionID: id, account: .init(server: srv, viewerID: viewer, confirmedSingleUser: false),
          defaults: defs)
      }
    }
    let first = panel("first", "viewer", "https://example.com")
    (first.isShown, first.preferredWidth) = (true, 730.5)
    let reopened = panel("first", "viewer", "https://example.com/")
    let streamStore = try await Fix.store(rows: (0..<20).map { Fix.row("r\($0)", "row \($0)") })
    var converted = 0
    let reader = ConversationAdapter.liveRows(
      streamStore,
      projection: ConversationRowsProjection {
        converted += 1
        return UIRow($0)
      })
    _ = reader.read()
    streamStore.apply(
      revision: 2,
      change: .init(
        rows: [
          .update(index: 0, row: Fix.row("r0", "edit")),
          .update(index: 19, row: Fix.row("r19", "tail")),
        ],
        header: nil, sections: nil))
    let updated = reader.read().rows
    for (harness, running, unread) in [
      ("claude-native", true, true), ("claude-native", false, false), ("claude-sdk", true, false),
    ] {
      let store = try await Fix.store(
        header: Fix.header(
          settings: Fix.settings(harness: harness), status: running ? .running : .idle))
      let live = ConversationAdapter.liveRows(store)
      _ = live.read()
      _ = store.showSending("follow up")
      let initial = try req(live.read().rows.last)
      store.apply(
        revision: 2,
        change: .init(
          rows: [.insert(index: 0, row: Fix.row("accepted", "follow up"))], header: nil,
          sections: nil))
      chk(
        (initial.awaitingAgentSince != nil) == unread,
        live.read().rows.allSatisfy { $0.awaitingAgentSince == nil })
    }
    let screen = ConversationAdapter.screenState(streamStore, summary: nil)
    let screenHit = notifies(
      { _ = ConversationAdapter.screenState(streamStore, summary: nil) },
      { streamStore.historyPagingChanged(hasOlder: true, isLoading: true) })
    let loading = reader.applyingHistory(to: screen)
    let histHit = notifies(
      { _ = reader.applyingHistory(to: screen) },
      { streamStore.historyPagingChanged(hasOlder: false, isLoading: false) })
    let done = reader.applyingHistory(to: screen)
    let lifeStore = try await Fix.store()
    autoreleasepool {
      let src = ConversationAdapter.liveRows(lifeStore)
      _ = src.read()
      withExtendedLifetime(src) { #expect(lifeStore.rowChangeReaders.allObjects.count == 1) }
    }
    chk(
      groups.viewMode("s") == .terminal, reopened.isShown, reopened.preferredWidth == 730.5,
      !panel("first", "other", "https://example.com").isShown,
      updated == streamStore.displayRows.map(UIRow.init), converted == 22, !screenHit,
      loading.hasMoreHistory, histHit, !done.hasMoreHistory,
      done.historyReads == loading.historyReads + 1, lifeStore.rowChangeReaders.allObjects.isEmpty)
  }
  @Test func managedGoalPlanModeAndLifecycle() async throws {
    let srv = run(ScriptedServer()) {
      $0.routeAll([
        "GET \(goalPath)": #"{"available":true,"goal":null}"#,
        "PUT \(goalPath)":
          #"{"goal":{"thread_id":"t","objective":"Ship it","status":"active","token_budget":40000,"tokens_used":1200,"time_used_seconds":180}}"#,
        "DELETE \(goalPath)": #"{"cleared":true}"#,
        "PATCH /v1/sessions/conv": #"{"id":"conv","status":"idle","created_at":1,"labels":{}}"#,
      ])
    }
    let conn = try await signedInStore(srv)
    let store = try goalStore(conn)
    var (dismissed, reported, extras) = (0, [String](), ComposerExtraActions())
    let goalActs = SessionToolsAdapter.goalActions(
      store, summary: nil, dismiss: { dismissed += 1 }, report: { _ in })
    goalActs.submit("Ship it", 40_000)
    await wait { dismissed == 1 }
    let submitted = store.tools.goal?.objective
    goalActs.clear?()
    await wait { dismissed == 2 }
    SessionToolsAdapter.add(
      to: &extras, store: store, summary: nil,
      routes: .init(
        openSession: { _ in }, openNewSideChat: nil, showPullRequests: {}, showGoal: {},
        report: { reported.append($0) }))
    let toggle = try req(extras.togglePlan)
    toggle()
    await wait { srv.has("PATCH", "/v1/sessions/conv") }
    let modeBody = try srv.lastBody("PATCH", "/v1/sessions/conv")["collaboration_mode"] as? String
    await wait { !store.tools.isBusy }
    srv.fail("/v1/sessions/conv", method: "PATCH", status: 500, detail: "no")
    toggle()
    await wait { !reported.isEmpty }
    let goal = SessionGoal(
      objective: "Ship the fix", status: "active", tokenBudget: nil, tokensUsed: 0,
      timeUsedSeconds: 0, canPause: false, canResume: false)
    let old = OmnigentCoreFFI.SessionGoalObservation(
      source: "codex-native", reportedAt: 2, goal: goal)
    var summary = Fix.summary("conv", title: "Conv")
    summary.goalObservation = old
    conn.sessionList.apply(.upsert(sessions: [summary]))
    let (live, swStore) = (SidebarAdapter.live(conn.sessionList), try goalStore(conn))
    let orig = mod(try req(swStore.header)) { $0.goalObservation = old }
    swStore.apply(revision: 2, change: .init(rows: [], header: orig, sections: nil))
    let matchedGoal = swStore.tools.goal
    var next = mod(orig) { $0.settings = Fix.settings(harness: "claude-native", wrapper: cWrap) }
    swStore.apply(revision: 3, change: .init(rows: [], header: next, sections: nil))
    swStore.tools.observeGoal(old)
    let swCleared = swStore.tools.goal == nil && !swStore.tools.isGoalLoaded
    let stale = mod(
      Fix.summary("conv", config: Fix.config(harness: "claude-native", wrapper: cWrap))
    ) {
      $0.goalObservation = old
    }
    next.goalObservation = .init(source: "claude-native", reportedAt: 1, goal: goal)
    swStore.reset(revision: 4, rows: [], header: next, sections: [], decisions: [])
    chk(
      submitted == "Ship it", store.tools.goal == nil, extras.isPlanOn, extras.setGoal != nil,
      modeBody == "default", reported.first?.hasPrefix("Could not exit Plan mode") == true,
      live.row("conv", false)?.info.goal?.objective == goal.objective, matchedGoal == goal,
      swCleared, SidebarAdapter.rowInfo(stale, isOwned: true).goal == nil,
      SessionToolsAdapter.goalSheet(swStore, summary: stale)?.goal?.objective == goal.objective,
      swStore.tools.lastGoalObservation?.source == "claude-native")
  }
}
