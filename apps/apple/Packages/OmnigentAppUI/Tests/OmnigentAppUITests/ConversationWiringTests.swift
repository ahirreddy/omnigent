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

@MainActor @Observable private final class RevisionSource { var revision = 0 }

@MainActor @Suite("Conversation wiring", .serialized, .timeLimit(.minutes(1)))
struct ConversationWiringTests {
  private typealias Fix = ConversationFixtures
  private let base = "/v1/sessions/conv_a"
  private func wired(
    _ srv: AppServer = threeSessionServer(), conn: ConnectionStore? = nil,
    cfg: SessionSettings? = nil, routes: ConversationTabRoutes? = nil,
    terms: TerminalStore? = nil, files: WorkspaceBrowserModel? = nil,
    rev: @escaping @MainActor () -> Int = { 0 }, split: Bool = false,
    splits: TerminalSplitRegistry? = nil
  ) async throws -> (
    container: ConversationContainer, store: ConversationStore, opened: Opened,
    sheets: SessionLivenessSheets
  ) {
    SystemSideEffects.install()
    let storeConn = if let conn { conn } else { try await signedInStore(srv, listLoaded: true) }
    let store = ConversationStore(sessionID: "conv_a", core: try #require(storeConn.core))
    let hdr = Fix.header(id: "conv_a", settings: cfg ?? Fix.settings(), permission: 4)
    store.apply(revision: 1, change: .init(rows: [], header: hdr, sections: []))
    let (opened, sheets) = (Opened(), SessionLivenessSheets())
    let cont = ConversationContainer(
      conversation: store, summary: storeConn.sessionList.session("conv_a"), terminals: terms,
      workspace: files, panel: nil, changedFilesRevision: rev, navigation: SessionCommandActions(),
      opener: opened.opener, openSession: { opened.sessions.append($0) }, retry: {},
      server: storeConn.connectedServer, tabRoutes: routes,
      makeForkStore: { storeConn.makeForkStore() }, offersTerminalSplit: split,
      terminalSplits: try splits ?? TerminalSplitRegistry(defaults: scratchDefaults()),
      failureList: ConversationFailures(), forkFlow: ForkFlow(), livenessSheets: sheets)
    return (cont, store, opened, sheets)
  }
  private func errorRow(_ rec: FailureRecovery? = nil) -> OmnigentUIComponents.Row {
    let act = Activity(
      kind: .error, title: "Response error", summary: "", status: "failed", details: [],
      isFailure: true, recovery: rec)
    return .init(Fix.row("e", "", role: .tool, activity: act, createdAt: 1))
  }

  @Test func hostSwitchResumeSignInRetryAndComposerControls() async throws {
    let srv = threeSessionServer()
    let runners = "/v1/hosts/mac/runners"
    let events = "\(base)/events"
    srv.post(runners, #"{"runner_id":"r2"}"#, 201)
    srv.post(events, #"{"queued":false}"#, 202)
    let claude = Fix.settings(
      agentID: "ag_claude", harness: "claude-native", hostID: "box", hostOnline: false)
    let item = try await wired(srv, cfg: claude)
    let cont = item.container
    func setHdr(
      _ rev: UInt64, host: String? = "host", online: Bool = true, bound: Bool = true,
      status: TurnStatus = .idle
    ) {
      let cfg = Fix.settings(
        agentID: "ag_claude", harness: "claude-native", hostID: host, hostOnline: online,
        runnerBound: bound)
      let hdr = Fix.header(id: "conv_a", settings: cfg, status: status)
      item.store.apply(revision: rev, change: .init(rows: [], header: hdr, sections: []))
    }
    var live = SessionLivenessActions()
    cont.addHostMoves(to: &live, sheets: item.sheets)
    let route = try #require(live.switchHost)
    if case .switchHost(let cur) = route.kind { #expect(cur == "box") } else { Issue.record("sw") }
    let hosts = try await route.actions.loadHosts().get()
    let listing = try await route.actions.browse("mac", nil).get()
    let miss = try? await route.actions.browse("nowhere", nil).get()
    var choice = HostMoveChoice(hostID: "mac", workspace: "/work")
    let moved = await route.actions.submit(choice)
    #expect(live.resume == nil && hosts.map(\.id) == ["mac", "box"] && miss == nil)
    let missingHome = await route.actions.home("nowhere")
    #expect(missingHome == nil && listing.folders.map(\.name) == ["src"])
    #expect(moved == .moved && srv.count("POST", runners) == 1)
    setHdr(2, host: nil, online: false, bound: false)
    var resLive = SessionLivenessActions()
    cont.addHostMoves(to: &resLive, sheets: item.sheets)
    let resRoute = try #require(resLive.resume)
    cont.composerActions.send()
    #expect(resLive.switchHost == nil && item.sheets.shown == .resume)
    #expect(item.sheets.sendsDraftOnResume)
    choice.branch = "feature"
    choice.baseBranch = "main"
    let outcome = await resRoute.actions.submit(choice)
    let launch = try #require(try srv.posted(runners).last)
    #expect(outcome == .moved && !item.sheets.sendsDraftOnResume && "\(launch)".contains("feature"))
    setHdr(3)
    let signInPages = Opened()
    var copy = cont
    copy.signInOpener = signInPages.opener
    let linkPath = "\(base)/sign-in-link"
    srv.json(linkPath, #"{"detail":"no"}"#, 500)
    if case .failed = await copy.openSignIn() {} else { Issue.record("expected failed") }
    srv.json(linkPath, #"{"pending":false}"#)
    #expect(await copy.openSignIn() == .notPending)
    srv.json(linkPath, #"{"pending":true,"url":"https://login.example/x","code":"ABCD"}"#)
    let signInResult = await copy.openSignIn()
    #expect(signInResult == .opened(code: "ABCD") && item.opened.urls.isEmpty)
    #expect(signInPages.urls.map(\.absoluteString) == ["https://login.example/x"])
    signInPages.succeeds = false
    #expect(await copy.openSignIn() == .failed("The browser did not open https://login.example/x."))
    cont.actions.retryFailedTurn?(errorRow())
    #expect(!srv.has("POST", events))
    cont.actions.retryFailedTurn?(errorRow(.continue))
    await eventually("retry") { srv.has("POST", events) }
    cont.composerActions.interrupt?()
    await eventually("stop") { srv.count("POST", events) >= 2 }
    setHdr(4, status: .running)
    cont.actions.retryFailedTurn?(errorRow(.resume))
    #expect(cont.failures == ["Wait for the current turn to finish before retrying."])
    let missing = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).txt")
    cont.composerActions.addAttachments?([.file(url: missing)])
    await eventually("attach err") { cont.failures.count >= 2 }
    #expect(cont.failures.last?.contains(missing.lastPathComponent) == true)
    cont.composerActions.dismissDeliveryError?()
  }

  @Test func forkingRoutedRowsMentionsChangedFilesAndMCP() async throws {
    let srv = threeSessionServer()
    let mcpPath = "/v1/mcp-registry/services"
    let row = sessionRow("conv_a", host: "mac", workspace: "/w", updatedAt: 9)
      .replacingOccurrences(of: "\"host_id\"", with: "\"agent_id\":\"ag_claude\",\"host_id\"")
    srv.routeGet([
      "/v1/sessions": #"{"object":"list","data":[\#(row)],"has_more":false}"#,
      "/v1/agents/agent": #"{"mcp_servers":[{"name":"search","transport":"registry"}]}"#,
      "/v1/hosts/host/mcp-servers":
        #"{"mcp_servers":[{"name":"chrome-devtools","harness":"codex"}]}"#,
      "/v1/info": #"{"single_user":true,"accounts_enabled":false,"enabled_connections":["mcp"]}"#,
      mcpPath: #"{"data":[{"id":"search","title":"Search","auth":"oauth","connected":false}]}"#,
    ])
    srv.post(
      "\(base)/fork", #"{"id":"conv_f","status":"idle","created_at":5,"permission_level":4}"#, 201)
    var sideChats: [String] = []
    var sessions: [String] = []
    let routes = ConversationTabRoutes(
      openHarness: {}, openTerminal: { _ in }, openSideChat: { id, _ in sideChats.append(id) },
      openNewSideChat: nil, openSession: { sessions.append($0) })
    let data = SampleWorkspaceDataSource()
    let workspace = WorkspaceBrowserModel(source: data)
    let rev = RevisionSource()
    let item = try await wired(
      srv, cfg: Fix.settings(harness: "codex-native"), routes: routes, files: workspace,
      rev: { rev.revision })
    let cont = item.container
    let forkable = cont.forkable(ConversationActions())
    #expect(forkable.forkFrom != nil && forkable.forkToRecover != nil && cont.forkSession != nil)
    cont.forkSession?()
    try await Task.sleep(for: .milliseconds(30))
    let choices = ForkChoices(agentID: "ag_claude", directory: "/w", start: false, hostID: "mac")
    cont.forkActions.selectionChanged?(choices.selection)
    cont.forkActions.forkWith(choices)
    await eventually("fork") { item.opened.sessions == ["conv_f"] }
    cont.forkActions.cancel()
    let routed = cont.routed(ConversationActions())
    routed.openSideChat?(errorRow())
    routed.openChild?("conv_child")
    routed.openSession?("conv_b")
    cont.toolRoutes.showPullRequests()
    cont.toolRoutes.showGoal()
    cont.toolRoutes.report("A problem")
    let search = ConversationContainer.mentionSearch(workspace)
    let found = try await search("")
    #expect(sideChats == ["e"] && sessions == ["conv_child", "conv_b"] && !found.isEmpty)
    #expect(cont.failures == ["A problem"])
    await #expect(throws: CoreError.self) { try await search("nowhere/at/all") }
    let screen = OffscreenWindow(cont.makeView(in: .init()), width: 1000, height: 600)
    defer { screen.close() }
    await pause(screen)
    let before = data.requests.count { $0.hasPrefix("changes") }
    rev.revision += 1
    await settle(screen, until: "changes") {
      data.requests.count { $0.hasPrefix("changes") } > before
    }
    var mcpCont = cont
    mcpCont.signInOpener = item.opened.opener
    let mcp = mcpCont.extras.mcp
    await mcp.watch?()
    func panel() -> McpServersPanelState? {
      ComposerAdapter.mcpPanel(item.store, server: mcpCont.server)
    }
    #expect(panel()?.rows.map(\.name) == ["chrome-devtools", "search"])
    mcp.perform?(try #require(panel()?.rows.last?.action))
    await eventually("mcp sign in") { item.opened.urls.count == 1 }
    #expect(item.opened.urls.first?.path == "/settings/mcp")
    srv.json(
      mcpPath, #"{"data":[{"id":"search","title":"Search","auth":"oauth","connected":true}]}"#)
    await mcp.watch?()
    #expect(panel()?.rows.last?.account == "Connected" && panel()?.rows.last?.action == nil)
    item.store.offlineChanged(true)
    #expect(panel()?.rows.isEmpty == true && panel()?.scopeID == nil)
  }

  @Test func unlistedChildRecoveryAndAbandonedLookup() async throws {
    let srv = threeSessionServer()
    let path = "/v1/sessions/conv_side"
    srv.routeGet([
      path:
        #"{"id":"conv_side","parent_session_id":"conv_a","status":"idle","created_at":1,"agent_id":"ag_child","permission_level":1,"host_id":"mac"}"#,
      "\(path)/items": #"{"data":[],"has_more":false}"#,
    ])
    let streams = FakeEventStreamTransport()
    let conn = try await signedInStore(srv, streams: streams, listLoaded: true)
    let session = ServerSession(connection: conn, opener: ExternalURLOpener { _ in true })
    session.keepOpen(["conv_side"])
    let conv = try #require(conn.openConversation("conv_side"))
    defer { session.keepOpen([]) }
    func childStream() -> OpenedEventStream? {
      streams.openedStreams.first { $0.request.url.contains("\(path)/stream") }
    }
    await eventually("stream") { childStream() != nil }
    sendHeartbeat(to: try #require(childStream()))
    await eventually("header") { conv.isHydrated && conv.header?.id == "conv_side" }
    let chat = try #require(
      connectedView(session, WindowSelection(.session("conv_a")))
        .chat("conv_side", in: "conv_a", sideChatOf: "conv_a"))
    let recover = try #require(chat.forkable(ConversationActions()).forkToRecover)
    recover(true)
    await eventually("recovery") { chat.forkFlow.context != nil }
    #expect(chat.summary == nil && chat.forkFlow.context?.source.id == "conv_side")
    #expect(chat.forkFlow.context?.kind == .anotherDirectory)
    chat.forkFlow.cancel()
    srv.json(path, #"{"detail":"Read access revoked"}"#, 403)
    recover(false)
    await eventually("fail") { !chat.failures.isEmpty }
    #expect(chat.forkFlow.context == nil && !srv.has("POST", "\(base)/fork"))
    for cancel in [true, false] {
      let flow = ForkFlow()
      var current = true
      let gate = RouteGate()
      defer { gate.release() }
      let resolve: @MainActor () async -> Void = {
        await flow.resolveRecoverySource(
          "conv_src", isCurrent: { current },
          load: { _ in
            await gate.pass()
            return .failure(.InvalidUrl(message: "No access"))
          }, report: { Issue.record("old: \($0)") }, use: { _ in Issue.record("old source") })
      }
      let lookup = Task { await resolve() }
      await eventually("lookup") { gate.arrivals == 1 }
      await resolve()
      if cancel { flow.cancel() } else { current = false }
      gate.release()
      await lookup.value
      #expect(gate.arrivals == 1)
    }
  }

  @Test func terminalSplitOffersActionsAndAgentDown() async throws {
    let srv = threeSessionServer()
    let termPath = "\(base)/resources/terminals"
    srv.routeGet([
      "\(base)/agent": #"{"terminals":["zsh","bash"]}"#,
      termPath: #"{"object":"list","data":[],"has_more":false}"#,
    ])
    srv.post(
      termPath, #"{"id":"terminal_zsh_1","type":"terminal","metadata":{"running":true}}"#, 201)
    let defaults = try scratchDefaults()
    let conn = try await signedInStore(srv)
    let terms = TerminalStore(
      terminals: SessionTerminalsStore(sessionID: "conv_a", core: try #require(conn.core)))
    let agent = TerminalRow(terminal: Fix.terminal("terminal_agent", isAgent: true), status: .idle)
    let shell = TerminalRow(terminal: Fix.terminal("terminal_zsh_1"), status: .idle)
    func setTerms(_ rows: [TerminalRow], _ harness: HarnessTerminal) {
      terms.terminals.apply(terminals: rows, harness: harness)
    }
    setTerms([agent], .ready(terminal: agent.terminal))
    await terms.terminals.loadDeclaredTerminalNames()
    let claude = Fix.settings(harness: "claude-native")
    let item = try await wired(
      srv, conn: conn, cfg: claude, terms: terms, split: true,
      splits: TerminalSplitRegistry(defaults: defaults))
    let cont = item.container
    var offCont = cont
    offCont.offersTerminalSplit = false
    var reported: [String] = []
    let controls = try #require(
      cont.terminalSplitControls(isRegularWidth: true) { reported.append($0) })
    let panes = controls.panes
    #expect(controls.shells == ["zsh", "bash"])
    #expect(cont.terminalSplitControls(isRegularWidth: false) { _ in } == nil)
    #expect(offCont.terminalSplitControls(isRegularWidth: true) { _ in } == nil)
    #expect(
      ConversationContainer.splitShells(["zsh", "bash"], preferred: "bash") == ["bash", "zsh"])
    #expect(ConversationContainer.splitShells(["zsh"], preferred: "fish") == ["zsh"])
    controls.split(.columns, "bash")
    await eventually("split") { panes.state != nil }
    let termBody = try srv.posted(termPath).last
    #expect(panes.state?.layout.keys == [.agent, .shell("terminal_zsh_1")])
    #expect(panes.state?.focused == .shell("terminal_zsh_1"))
    #expect("\(String(describing: termBody))".contains("bash"))
    #expect(PreferredTerminal.stored(in: defaults) == "bash" && reported.isEmpty)
    setTerms([agent, shell], .ready(terminal: agent.terminal))
    controls.close(.shell("terminal_zsh_1"))
    #expect(panes.closingShell == "terminal_zsh_1")
    panes.closingShell = nil
    panes.split(with: "terminal_gone", axis: .rows)
    controls.close(.shell("terminal_gone"))
    #expect(panes.state?.layout.keys == [.agent, .shell("terminal_zsh_1")])
    setTerms([shell], .unavailable)
    #expect(cont.terminalSplitPanes(isRegularWidth: true) == nil)
    #expect(cont.keptTerminalSplit(isRegularWidth: true) === panes && cont.state.terminalKeepsPanes)
    func setPerm(_ rev: UInt64, _ perm: Int64) {
      let hdr = Fix.header(id: "conv_a", settings: claude, permission: perm)
      item.store.apply(revision: rev, change: .init(rows: [], header: hdr, sections: []))
    }
    setPerm(2, 1)
    #expect(cont.keptTerminalSplit(isRegularWidth: true) == nil)
    setTerms([agent], .ready(terminal: agent.terminal))
    #expect(cont.terminalSplitControls(isRegularWidth: true) { _ in } == nil)
    setPerm(3, 4)
    setTerms([], .unavailable)
    #expect(cont.keptTerminalSplit(isRegularWidth: true) == nil)
  }

  @Test func composerAdapterQueueFilesHarnessAndPreferences() async throws {
    let comp = try await Fix.store().composer
    let extras = ComposerAdapter.extras(
      comp, isRunning: { true }, reconnect: {}, prompts: { ["last"] })
    comp.text = "first"
    extras.queueDraft?()
    let queued = QueuedMessage(
      id: String(try #require(comp.queue.items.first).id), text: "", state: .queued, files: [],
      mentions: [])
    extras.editQueued?(queued, "edited")
    #expect(comp.queue.items.map(\.text) == ["edited"])
    extras.removeQueued?(queued)
    comp.text = "before"
    comp.quote("selected")
    extras.quotes.editLead?(0, "lead")
    extras.quotes.remove?(0)
    extras.attachMention?("src/a.swift")
    extras.removeMention?("src/a.swift")
    #expect(comp.queue.items.isEmpty && comp.quotes.isEmpty && comp.text == "lead")
    #expect(comp.mentions.isEmpty && extras.recallPrevious?() == "last")
    try await withTempDir("composer-attach") { dir in
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      let readable = dir.appending(path: "notes.txt")
      try Data("hello".utf8).write(to: readable)
      let fails = await ComposerAdapter.add(
        [.file(url: dir.appending(path: "missing.txt")), .file(url: readable)], to: comp)
      #expect(fails.count == 1 && comp.attachments.items.contains { $0.filename == "notes.txt" })
    }
    let codex = Fix.settings(harness: "codex-native", wrapper: "codex-native-ui")
    let codexApp = Fix.section("approval", details: [("mode", "approve-for-me")])
    let store = try await Fix.store(header: Fix.header(settings: codex))
    store.composer.configuration = Fix.configuration(harness: codex.harness, wrapper: codex.wrapper)
    store.apply(revision: 2, change: .init(rows: [], header: nil, sections: [codexApp]))
    #expect(store.composer.approvalModeMenu?.selected == "approve-for-me")
    let claude = Fix.settings(harness: "claude-native", wrapper: "claude-code-native-ui")
    store.apply(
      revision: 3, change: .init(rows: [], header: Fix.header(settings: claude), sections: nil))
    #expect(store.composer.approvalModeMenu == nil && store.composer.configurationRevision == 1)
    store.composer.configuration = Fix.configuration(
      harness: claude.harness, wrapper: claude.wrapper)
    let perms = Fix.section("permission", details: [("mode", "acceptEdits")])
    store.apply(revision: 4, change: .init(rows: [], header: nil, sections: [codexApp, perms]))
    #expect(store.composer.approvalModeMenu?.selected == "acceptEdits")
    let defaults = try scratchDefaults()
    var val = StoredComposerPreferences(submitWithCommandReturn: true, alwaysSteer: false)
    var changes: [StoredComposerPreferences] = []
    let prefVal = NativeValue(
      get: { val },
      set: {
        val = $0
        changes.append($0)
      })
    let reader = ComposerPreferencesReader(preferences: prefVal, defaults: defaults)
    defer { withExtendedLifetime(reader) {} }
    #expect(changes == [.init(submitWithCommandReturn: false, alwaysSteer: true)])
    defaults.set(true, forKey: ComposerPreferences.submitWithCommandReturnKey)
    await eventually("submit key") { val.submitWithCommandReturn }
    defaults.set(false, forKey: ComposerPreferences.alwaysSteerKey)
    await eventually("steer") { !val.alwaysSteer }
    #expect(changes.count == 3)
  }
}

@MainActor @Suite("Conversation routes, transcript and goals", .timeLimit(.minutes(1)))
struct ConversationRoutesAndGoalsTests {
  private typealias Fix = ConversationFixtures
  private let goalPath = "/v1/sessions/conv/codex_goal"
  private let cWrap = "claude-code-native-ui"

  @Observable fileprivate final class GoalPlace {
    var summary = Fix.summary("conv", title: "Conversation")
    var selectedStore: ConversationStore?
    let health = ConnectionHealth()
  }
  private final class GoalHost: NativeSlot {
    private let obs = OmnigentAppUI.SessionGoalObservation()
    private let changes = NativeObservation()
    init(store: ConversationStore, place: GoalPlace) {
      super.init(frame: .zero)
      attachmentDidChange = { [weak self] attached in
        guard let self else { return }
        if !attached {
          changes.cancel()
          obs.stop()
          return
        }
        changes.observe { [weak self] in
          guard let self else { return }
          let src = place.selectedStore ?? store
          let presenter = SessionGoalPresenter(
            conversation: src, summary: place.summary, isPresented: .constant(false),
            health: place.health, report: { _ in })
          var ctx = NativeViewContext(view: self)
          ctx.windowIsActive = true
          obs.update(presenter, in: ctx)
          content = NSTextField(labelWithString: src.tools.goal?.objective ?? "No goal")
        }
      }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
  }

  private func patch(_ store: ConversationStore, _ ops: [RowOp]) {
    store.apply(revision: store.revision + 1, change: .init(rows: ops, header: nil, sections: nil))
  }
  private func makeGoal(_ objective: String, canPause: Bool = false) -> SessionGoal {
    .init(
      objective: objective, status: "active", tokenBudget: nil, tokensUsed: 0, timeUsedSeconds: 0,
      canPause: canPause, canResume: false)
  }
  private func obs(
    _ src: String, _ seq: Int64, _ goal: SessionGoal?
  ) -> OmnigentCoreFFI.SessionGoalObservation {
    .init(source: src, reportedAt: seq, goal: goal)
  }
  private func goalServer() -> AppServer {
    let srv = AppServer()
    srv.routeAll([
      (goalPath, "GET", #"{"available":true,"goal":null}"#),
      (
        goalPath, "PUT",
        #"{"goal":{"thread_id":"t","objective":"Ship it","status":"active","token_budget":40000,"tokens_used":1200,"time_used_seconds":180}}"#
      ),
      (goalPath, "DELETE", #"{"cleared":true}"#),
      ("/v1/sessions/conv", "PATCH", #"{"id":"conv","status":"idle","created_at":1,"labels":{}}"#),
    ])
    return srv
  }
  private func goalStore(
    _ conn: ConnectionStore, harness: String = "codex-native", wrapper: String = "codex-native-ui"
  ) throws -> ConversationStore {
    let store = ConversationStore(sessionID: "conv", core: try #require(conn.core))
    let header = Fix.header(settings: Fix.settings(harness: harness, wrapper: wrapper))
    let plan = Fix.section("collaboration", summary: "Plan")
    store.apply(revision: 1, change: .init(rows: [], header: header, sections: [plan]))
    store.hydrated()
    return store
  }

  @Test func modePanelRoutesAndIncrementalTranscript() async throws {
    let groups = SessionTabGroups()
    let route = ConversationModeRoute()
    route.remembered = groups.viewChoice("s")
    route.mode = .terminal
    let rebuilt = ConversationModeRoute()
    rebuilt.remembered = groups.viewChoice("s")
    #expect(route.mode == .terminal && groups.viewMode("s") == .terminal)
    #expect(rebuilt.mode == .terminal && groups.viewMode("other") == .chat)
    rebuilt.mode = .chat
    route.mode(groups.viewChoice("s"), .constant(route)).value = .terminal
    let alone = ConversationModeRoute()
    alone.mode(nil, .constant(alone)).value = .terminal
    #expect(route.mode == .terminal && groups.viewMode("s") == .terminal && alone.mode == .terminal)
    let pRoute = ConversationPanelRoute()
    func shown(_ def: WorkspacePanelDefault, sheet: Bool) -> Bool {
      pRoute.isShown(default: def, isSheet: sheet, .constant(pRoute)).value
    }
    #expect(shown(.open, sheet: false) && !shown(.open, sheet: true))
    pRoute.isShown = true
    #expect(pRoute.choice == .open && shown(.collapsed, sheet: true))
    pRoute.isShown = false
    let untouched = ConversationPanelRoute()
    untouched.isShown = false
    #expect(pRoute.choice == .collapsed && untouched.choice == nil && !shown(.open, sheet: false))
    let defaults = try scratchDefaults()
    func panel(_ id: String, viewer: String = "viewer", srv: String = "https://example.com")
      -> ConversationPanelRoute
    {
      let item = ConversationPanelRoute()
      item.remember(
        sessionID: id, account: .init(server: srv, viewerID: viewer, confirmedSingleUser: false),
        defaults: defaults)
      return item
    }
    let first = panel("first")
    first.isShown = true
    first.preferredWidth = 730.5
    let second = panel("second")
    second.isShown = true
    second.preferredWidth = 215
    second.isShown = false
    let reopened = panel("first", srv: "https://example.com/")
    let hidden = panel("second")
    hidden.startsShown(true)
    #expect(reopened.isShown && reopened.preferredWidth == 730.5 && !hidden.isShown)
    #expect(hidden.preferredWidth == 215 && panel("first", viewer: "other").preferredWidth == nil)
    #expect(!panel("first", srv: "https://other.example.com").isShown)
    let history = (0..<8_000).map { Fix.row("r\($0)", "row \($0)") }
    let streamStore = try await Fix.store(rows: history)
    var converted = 0
    let reader = ConversationAdapter.liveRows(
      streamStore,
      projection: ConversationRowsProjection {
        converted += 1
        return OmnigentUIComponents.Row($0)
      })
    #expect(reader.read().rows.count == history.count && converted == 8_000)
    for tick in 1...12 {
      let tail = Fix.row("r7999", "stream \(tick)", role: .assistant)
      patch(
        streamStore,
        [.update(index: 0, row: Fix.row("r0", "edit \(tick)")), .update(index: 7_999, row: tail)])
      patch(streamStore, [])
      let shown = reader.read().rows
      #expect(shown == streamStore.displayRows.map(OmnigentUIComponents.Row.init))
      #expect(shown.last?.text == tail.text)
    }
    #expect(converted - history.count == 24)
  }

  @Test func unreadFollowUpsResetLifetimeAndPaging() async throws {
    func state(_ store: ConversationStore) -> ConversationViewState {
      ConversationAdapter.state(store, summary: nil)
    }
    for (harness, wrapper, running, unread) in [
      ("claude-native", "", true, true), ("codex-native", "", true, true),
      ("claude-sdk", "native-claude", true, true), ("claude-native", "", false, false),
      ("claude-sdk", "", true, false),
    ] {
      let cfg = Fix.settings(harness: harness, wrapper: wrapper.isEmpty ? nil : wrapper)
      let store = try await Fix.store(
        header: Fix.header(settings: cfg, status: running ? .running : .idle))
      let live = ConversationAdapter.liveRows(store)
      _ = live.read()
      _ = store.showSending("follow up")
      let initial = try #require(live.read().rows.last)
      #expect((initial.awaitingAgentSince != nil) == unread && state(store).rows == [initial])
      patch(store, [.insert(index: 0, row: Fix.row("other", "another follow up"))])
      #expect(live.read().rows.last == initial)
      patch(store, [.insert(index: 1, row: Fix.row("accepted", "follow up"))])
      let settled = live.read().rows
      #expect(settled.map(\.id) == ["other", "accepted"] && state(store).rows == settled)
      #expect(settled.allSatisfy { $0.awaitingAgentSince == nil })
    }
    let orig = Fix.row("b", "before")
    let upd = Fix.row("b", "after")
    let store = try await Fix.store(rows: [orig])
    let proj = ConversationRowsProjection()
    let reader = ConversationAdapter.liveRows(store, projection: proj)
    _ = reader.read()
    _ = store.showSending("sent")
    #expect(reader.read().rows.map(\.text) == ["before", "sent"])
    patch(
      store,
      [
        .insert(index: 0, row: Fix.row("a", "earlier")),
        .update(index: 1, row: Fix.row("b", "edited")),
      ])
    patch(store, [.insert(index: 2, row: Fix.row("echo", "sent"))])
    patch(store, [.remove(id: "a")])
    #expect(reader.read().rows == store.displayRows.map(OmnigentUIComponents.Row.init))
    #expect(reader.read().rows.map(\.id) == ["b", "echo"])
    patch(store, Array(repeating: .update(index: 0, row: upd), count: 600))
    let resumed = reader.read()
    store.reset(revision: store.revision, rows: [orig], header: nil, sections: [], decisions: [])
    let reset = reader.read()
    let rebound = ConversationAdapter.liveRows(try await Fix.store(rows: [upd]), projection: proj)
      .read()
    #expect(resumed.rows.first?.text == "after" && reset.rows.map(\.text) == ["before"])
    #expect(reset.revision != resumed.revision && rebound.rows.map(\.text) == ["after"])
    #expect(rebound.revision != reset.revision)
    let screen = ConversationAdapter.screenState(store, summary: nil)
    let screenHit = observationNotifies(
      { _ = ConversationAdapter.screenState(store, summary: nil) },
      when: { store.historyPagingChanged(hasOlder: true, isLoading: true) })
    let loading = reader.applyingHistory(to: screen)
    let histHit = observationNotifies(
      { _ = reader.applyingHistory(to: screen) },
      when: { store.historyPagingChanged(hasOlder: false, isLoading: false) })
    let done = reader.applyingHistory(to: screen)
    #expect(!screenHit && loading.hasMoreHistory && loading.isLoadingHistory && histHit)
    #expect(!done.hasMoreHistory && !done.isLoadingHistory)
    #expect(done.historyReads == loading.historyReads + 1)
    #expect(done.historyReads == state(store).historyReads)
    #expect(LiveTranscriptRows(read: reader.read).applyingHistory(to: loading) == loading)
    let lifeStore = try await Fix.store()
    autoreleasepool {
      let src = ConversationAdapter.liveRows(lifeStore)
      #expect(lifeStore.rowChangeReaders.allObjects.isEmpty)
      _ = src.read()
      autoreleasepool {
        let peer = ConversationAdapter.liveRows(lifeStore)
        _ = peer.read()
        patch(lifeStore, [.insert(index: 0, row: Fix.row("r", "first"))])
        #expect(peer.read().rows.first?.text == "first")
        patch(lifeStore, [.update(index: 0, row: Fix.row("r", "edited"))])
        #expect(src.read().rows == peer.read().rows)
      }
      withExtendedLifetime(src) { #expect(lifeStore.rowChangeReaders.allObjects.count == 1) }
    }
    #expect(lifeStore.rowChangeReaders.allObjects.isEmpty)
  }

  @Test func managedGoalPlanModeAndReportedGoalLifecycle() async throws {
    let srv = goalServer()
    let conn = try await signedInStore(srv)
    let store = try goalStore(conn)
    var dismissed = 0
    let goalActs = SessionToolsAdapter.goalActions(
      store, summary: nil, dismiss: { dismissed += 1 }, report: { _ in })
    goalActs.submit("Ship it", 40_000)
    await eventually("save") { dismissed == 1 }
    #expect(srv.count("PUT", goalPath) == 1 && store.tools.goal?.objective == "Ship it")
    goalActs.clear?()
    await eventually("clear") { dismissed == 2 }
    #expect(store.tools.goal == nil)
    var reported: [String] = []
    var extras = ComposerExtraActions()
    SessionToolsAdapter.add(
      to: &extras, store: store, summary: nil,
      routes: .init(
        openSession: { _ in }, openNewSideChat: nil, showPullRequests: {}, showGoal: {},
        report: { reported.append($0) }))
    let toggle = try #require(extras.togglePlan)
    #expect(extras.isPlanOn && extras.setGoal != nil)
    toggle()
    await eventually("plan") { srv.has("PATCH", "/v1/sessions/conv") }
    let body = try #require(try srv.patched("/v1/sessions/conv").first)
    #expect(body["collaboration_mode"] as? String == "default")
    await eventually("settled") { !store.tools.isBusy }
    srv.patch("/v1/sessions/conv", #"{"detail":"no"}"#, 500)
    toggle()
    await eventually("report") { !reported.isEmpty }
    #expect(reported.first?.hasPrefix("Could not exit Plan mode") == true)
    let getsBefore = srv.count("GET", goalPath)
    let claude = try goalStore(conn, harness: "claude-native", wrapper: cWrap)
    let place = GoalPlace()
    let screen = OffscreenWindow(GoalHost(store: claude, place: place), width: 400, height: 300)
    defer { screen.close() }
    let fixGoal = makeGoal("Ship the fix")
    func setObs(_ seq: Int64, _ goal: SessionGoal?) {
      place.summary.goalObservation = obs("claude-native", seq, goal)
    }
    setObs(1, fixGoal)
    await settle(screen, until: "reported") { claude.tools.goal == fixGoal }
    let showsFix = try screen.shows("Ship the fix")
    let hasClear =
      SessionToolsAdapter.goalActions(claude, summary: place.summary, dismiss: {}, report: { _ in })
      .clear != nil
    let rowGoal = SidebarAdapter.rowInfo(place.summary, isOwned: true).goal?.objective
    let sheetGoal = SessionToolsAdapter.goalSheet(claude, summary: place.summary)?.goal?.objective
    #expect(showsFix && rowGoal == fixGoal.objective && sheetGoal == fixGoal.objective && hasClear)
    setObs(2, nil)
    await settle(screen, until: "cleared") { claude.tools.goal == nil }
    let showsNo = try screen.shows("No goal")
    #expect(showsNo && SidebarAdapter.rowInfo(place.summary, isOwned: true).goal == nil)
    #expect(srv.count("GET", goalPath) == getsBefore)
    setObs(3, fixGoal)
    await settle(screen, until: "again") { claude.tools.goal == fixGoal }
    let other = try goalStore(conn, harness: "claude-native", wrapper: cWrap)
    place.summary.goalObservation = nil
    place.selectedStore = other
    await pause(screen)
    let showsEmpty = try screen.shows("No goal")
    let showsOld = try screen.shows("Ship the fix")
    #expect(!other.tools.isGoalLoaded && showsEmpty && !showsOld)
    place.summary.id = "another-session"
    setObs(4, fixGoal)
    await pause(screen)
    #expect(!other.tools.isGoalLoaded)
    let list = conn.sessionList
    let sidePlace = GoalPlace()
    let goal = makeGoal("Check the index", canPause: true)
    let first = obs("codex-native", 1, goal)
    sidePlace.summary.goalObservation = first
    list.apply(.upsert(sessions: [sidePlace.summary]))
    let live = SidebarAdapter.live(list)
    let changed = Mutex(false)
    withObservationTracking {
      _ = live.row(sidePlace.summary.id, false)
    } onChange: {
      changed.withLock { $0 = true }
    }
    let liveStore = try #require(conn.conversation(sidePlace.summary.id))
    func liveGoal() -> String? { live.row(liveStore.sessionID, false)?.info.goal?.objective }
    #expect(liveGoal() == goal.objective)
    liveStore.tools.observeGoal(first)
    #expect(!changed.withLock { $0 })
    await liveStore.tools.clearGoal()
    #expect(changed.withLock { $0 } && liveGoal() == nil)
    sidePlace.summary.goalObservation = obs("codex-native", 2, goal)
    list.apply(.upsert(sessions: [sidePlace.summary]))
    #expect(liveGoal() == goal.objective)
    let swStore = try goalStore(conn)
    var orig = try #require(swStore.header)
    let old = obs("codex-native", 2, goal)
    orig.goalObservation = old
    swStore.apply(revision: 2, change: .init(rows: [], header: orig, sections: nil))
    #expect(swStore.tools.goal == goal)
    var next = orig
    next.settings = Fix.settings(harness: "claude-native", wrapper: cWrap)
    swStore.apply(revision: 3, change: .init(rows: [], header: next, sections: nil))
    swStore.tools.observeGoal(old)
    var stale = Fix.summary(
      swStore.sessionID, configuration: Fix.configuration(harness: "claude-native", wrapper: cWrap))
    stale.goalObservation = old
    #expect(swStore.tools.goal == nil && !swStore.tools.isGoalLoaded)
    #expect(SidebarAdapter.rowInfo(stale, isOwned: true).goal == nil)
    next.goalObservation = obs("claude-native", 1, goal)
    swStore.reset(revision: 4, rows: [], header: next, sections: [], decisions: [])
    let sheet = SessionToolsAdapter.goalSheet(swStore, summary: stale)
    #expect(sheet?.goal?.objective == goal.objective)
    #expect(swStore.tools.lastGoalObservation?.source == "claude-native")
  }
}
