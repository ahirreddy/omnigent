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
  private struct Wired {
    let container: ConversationContainer
    let store: ConversationStore
    let opened: Opened
    let sheets: SessionLivenessSheets
  }
  private let base = "/v1/sessions/conv_a"
  private func wired(
    _ srv: AppServer = threeSessionServer(), conn: ConnectionStore? = nil,
    cfg: SessionSettings? = nil, routes: ConversationTabRoutes? = nil, terms: TerminalStore? = nil,
    files: WorkspaceBrowserModel? = nil, rev: @escaping @MainActor () -> Int = { 0 },
    split: Bool = false, splits: TerminalSplitRegistry? = nil
  ) async throws -> Wired {
    let storeConn = if let conn { conn } else { try await signedInStore(srv, listLoaded: true) }
    let store = ConversationStore(sessionID: "conv_a", core: try req(storeConn.core))
    store.setHeader(
      Fix.header(id: "conv_a", settings: cfg ?? Fix.settings(), permission: 4), rev: 1)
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
    let claude = Fix.settings(
      agentID: "ag_claude", harness: "claude-native", hostID: "box", hostOnline: false)
    let item = try await wired(srv, cfg: claude)
    let cont = item.container
    func setHdr(
      host: String? = "host", online: Bool = true, bound: Bool = true, status: TurnStatus = .idle
    ) {
      let cfg = Fix.settings(
        agentID: "ag_claude", harness: "claude-native", hostID: host, hostOnline: online,
        runnerBound: bound)
      item.store.setHeader(Fix.header(id: "conv_a", settings: cfg, status: status))
    }
    var (live, resLive) = (SessionLivenessActions(), SessionLivenessActions())
    cont.addHostMoves(to: &live, sheets: item.sheets)
    let route = try req(live.switchHost)
    if case .switchHost(let cur) = route.kind { #expect(cur == "box") } else { Issue.record("sw") }
    var choice = HostMoveChoice(hostID: "mac", workspace: "/work")
    let hosts = try await route.actions.loadHosts().get()
    let listing = try await route.actions.browse("mac", nil).get()
    let miss = try? await route.actions.browse("nowhere", nil).get()
    let (moved, noHome) = await (route.actions.submit(choice), route.actions.home("nowhere"))
    chk(
      live.resume == nil, hosts.map(\.id) == ["mac", "box"], miss == nil, noHome == nil,
      listing.folders.map(\.name) == ["src"], moved == .moved, srv.count("POST", runners) == 1)
    setHdr(host: nil, online: false, bound: false)
    cont.addHostMoves(to: &resLive, sheets: item.sheets)
    let resRoute = try req(resLive.resume)
    cont.composerActions.send()
    chk(resLive.switchHost == nil, item.sheets.shown == .resume, item.sheets.sendsDraftOnResume)
    (choice.branch, choice.baseBranch) = ("feature", "main")
    let (outcome, launch) = try await (resRoute.actions.submit(choice), srv.lastPost(runners))
    chk(outcome == .moved, !item.sheets.sendsDraftOnResume, "\(launch)".contains("feature"))
    setHdr()
    let (signInPages, linkPath) = (Opened(), "\(base)/sign-in-link")
    var copy = cont
    copy.signInOpener = signInPages.opener
    srv.err(linkPath, "no", 500)
    if case .failed = await copy.openSignIn() {} else { Issue.record("expected failed") }
    srv.json(linkPath, #"{"pending":false}"#)
    let notPending = await copy.openSignIn()
    srv.json(linkPath, #"{"pending":true,"url":"https://login.example/x","code":"ABCD"}"#)
    let signInRes = await copy.openSignIn()
    signInPages.succeeds = false
    let refused = await copy.openSignIn()
    cont.actions.retryFailedTurn?(errorRow())
    chk(
      notPending == .notPending, signInRes == .opened(code: "ABCD"), item.opened.urls.isEmpty,
      signInPages.urls.map(\.absoluteString) == ["https://login.example/x"],
      refused == .failed("The browser did not open https://login.example/x."),
      !srv.has("POST", events))
    cont.actions.retryFailedTurn?(errorRow(.continue))
    await wait { srv.has("POST", events) }
    cont.composerActions.interrupt?()
    await wait { srv.count("POST", events) >= 2 }
    _ = (setHdr(status: .running), cont.actions.retryFailedTurn?(errorRow(.resume)))
    let missing = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).txt")
    cont.composerActions.addAttachments?([.file(url: missing)])
    await wait { cont.failures.count >= 2 }
    chk(
      cont.failures.first == "Wait for the current turn to finish before retrying.",
      cont.failures.last?.contains(missing.lastPathComponent) == true)
    cont.composerActions.dismissDeliveryError?()
  }
  @Test func forkingRoutedRowsMentionsChangedFilesAndMCP() async throws {
    let (srv, mcpPath) = (threeSessionServer(), "/v1/mcp-registry/services")
    let row = sessionRow("conv_a", host: "mac", workspace: "/w", updatedAt: 9).replacingOccurrences(
      of: "\"host_id\"", with: "\"agent_id\":\"ag_claude\",\"host_id\"")
    _ = (srv.list("/v1/sessions", [row]), srv.info(#""enabled_connections":["mcp"]"#))
    srv.routeGet([
      "/v1/agents/agent": #"{"mcp_servers":[{"name":"search","transport":"registry"}]}"#,
      "/v1/hosts/host/mcp-servers":
        #"{"mcp_servers":[{"name":"chrome-devtools","harness":"codex"}]}"#,
      mcpPath: #"{"data":[{"id":"search","title":"Search","auth":"oauth","connected":false}]}"#,
    ])
    srv.post(
      "\(base)/fork", #"{"id":"conv_f","status":"idle","created_at":5,"permission_level":4}"#, 201)
    var (sideChats, sessions) = ([] as [String], [] as [String])
    let routes = ConversationTabRoutes(
      openHarness: {}, openTerminal: { _ in }, openSideChat: { id, _ in sideChats.append(id) },
      openNewSideChat: nil, openSession: { sessions.append($0) })
    let data = SampleWorkspaceDataSource()
    let (workspace, rev) = (WorkspaceBrowserModel(source: data), RevisionSource())
    let item = try await wired(
      srv, cfg: Fix.settings(harness: "codex-native"), routes: routes, files: workspace,
      rev: { rev.revision })
    let cont = item.container
    let forkable = cont.forkable(ConversationActions())
    chk(forkable.forkFrom != nil, forkable.forkToRecover != nil, cont.forkSession != nil)
    _ = try await (cont.forkSession?(), Task.sleep(for: .milliseconds(30)))
    let choices = ForkChoices(agentID: "ag_claude", directory: "/w", start: false, hostID: "mac")
    _ = (cont.forkActions.selectionChanged?(choices.selection), cont.forkActions.forkWith(choices))
    await wait { item.opened.sessions == ["conv_f"] }
    cont.forkActions.cancel()
    let routed = cont.routed(ConversationActions())
    _ = (routed.openSideChat?(errorRow()), routed.openChild?("conv_child"))
    _ = (routed.openSession?("conv_b"), cont.toolRoutes.showPullRequests())
    _ = (cont.toolRoutes.showGoal(), cont.toolRoutes.report("A problem"))
    let search = ConversationContainer.mentionSearch(workspace)
    let found = try await search("")
    chk(
      sideChats == ["e"], sessions == ["conv_child", "conv_b"], !found.isEmpty,
      cont.failures == ["A problem"])
    await #expect(throws: CoreError.self) { try await search("nowhere/at/all") }
    let screen = openWin(cont.makeView(), 1000, 600)
    defer { screen.close() }
    await screen.pause()
    let before = data.requests.count { $0.hasPrefix("changes") }
    rev.revision += 1
    await screen.wait { data.requests.count { $0.hasPrefix("changes") } > before }
    let mcpCont = mod(cont) { $0.signInOpener = item.opened.opener }
    let mcp = mcpCont.composerExtras.mcp
    func panel() -> McpServersPanelState? {
      ComposerAdapter.mcpPanel(item.store, server: mcpCont.server)
    }
    await mcp.watch?()
    #expect(panel()?.rows.map(\.name) == ["chrome-devtools", "search"])
    mcp.perform?(try req(panel()?.rows.last?.action))
    await wait { item.opened.urls.count == 1 }
    srv.json(
      mcpPath, #"{"data":[{"id":"search","title":"Search","auth":"oauth","connected":true}]}"#)
    await mcp.watch?()
    let connected = panel()?.rows.last
    item.store.offlineChanged(true)
    chk(
      item.opened.urls.first?.path == "/settings/mcp", connected?.account == "Connected",
      connected?.action == nil, panel()?.rows.isEmpty == true, panel()?.scopeID == nil)
  }
  @Test func unlistedChildRecoveryAndAbandonedLookup() async throws {
    let (srv, path) = (threeSessionServer(), "/v1/sessions/conv_side")
    srv.json(
      path,
      #"{"id":"conv_side","parent_session_id":"conv_a","status":"idle","created_at":1,"agent_id":"ag_child","permission_level":1,"host_id":"mac"}"#
    )
    srv.data("\(path)/items", [])
    let streams = FakeEventStreamTransport()
    let conn = try await signedInStore(srv, streams: streams, listLoaded: true)
    let session = ServerSession(connection: conn, opener: ExternalURLOpener { _ in true })
    session.keepOpen(["conv_side"])
    let conv = try req(conn.openConversation("conv_side"))
    defer { session.keepOpen([]) }
    let childStream = { streams.openedStreams.first { $0.request.url.contains("\(path)/stream") } }
    await wait { childStream() != nil }
    sendHeartbeat(to: try req(childStream()))
    await wait { conv.isHydrated && conv.header?.id == "conv_side" }
    let chat = try req(
      connectedView(session, WindowSelection(.session("conv_a"))).chat(
        "conv_side", in: "conv_a", sideChatOf: "conv_a"))
    let recover = try req(chat.forkable(ConversationActions()).forkToRecover)
    recover(true)
    await wait { chat.forkFlow.context != nil }
    chk(
      chat.summary == nil, chat.forkFlow.context?.source.id == "conv_side",
      chat.forkFlow.context?.kind == .anotherDirectory)
    _ = (chat.forkFlow.cancel(), srv.err(path, "Read access revoked", 403), recover(false))
    await wait { !chat.failures.isEmpty }
    chk(chat.forkFlow.context == nil, !srv.has("POST", "\(base)/fork"))
    for cancel in [true, false] {
      let (flow, gate) = (ForkFlow(), RouteGate())
      var current = true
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
      await wait { gate.arrivals == 1 }
      await resolve()
      if cancel { flow.cancel() } else { current = false }
      gate.release()
      await lookup.value
      #expect(gate.arrivals == 1)
    }
  }
  @Test func terminalSplitOffersActionsAndAgentDown() async throws {
    let (srv, termPath) = (threeSessionServer(), "\(base)/resources/terminals")
    _ = (srv.json("\(base)/agent", #"{"terminals":["zsh","bash"]}"#), srv.list(termPath, []))
    srv.post(
      termPath, #"{"id":"terminal_zsh_1","type":"terminal","metadata":{"running":true}}"#, 201)
    let (defs, conn) = (try scratchDefaults(), try await signedInStore(srv))
    let terms = TerminalStore(
      terminals: SessionTerminalsStore(sessionID: "conv_a", core: try req(conn.core)))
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
      splits: TerminalSplitRegistry(defaults: defs))
    let (cont, offCont) = (item.container, mod(item.container) { $0.offersTerminalSplit = false })
    var reported: [String] = []
    let controls = try req(cont.terminalSplitControls(isRegularWidth: true) { reported.append($0) })
    let panes = controls.panes
    chk(
      controls.shells == ["zsh", "bash"],
      cont.terminalSplitControls(isRegularWidth: false) { _ in } == nil,
      offCont.terminalSplitControls(isRegularWidth: true) { _ in } == nil,
      ConversationContainer.splitShells(["zsh", "bash"], preferred: "bash") == ["bash", "zsh"],
      ConversationContainer.splitShells(["zsh"], preferred: "fish") == ["zsh"])
    controls.split(.columns, "bash")
    await wait { panes.state != nil }
    chk(
      panes.state?.layout.keys == [.agent, .shell("terminal_zsh_1")],
      panes.state?.focused == .shell("terminal_zsh_1"),
      "\(try srv.lastPost(termPath))".contains("bash"),
      PreferredTerminal.stored(in: defs) == "bash", reported.isEmpty)
    setTerms([agent, shell], .ready(terminal: agent.terminal))
    controls.close(.shell("terminal_zsh_1"))
    #expect(panes.closingShell == "terminal_zsh_1")
    panes.closingShell = nil
    _ = (panes.split(with: "terminal_gone", axis: .rows), controls.close(.shell("terminal_gone")))
    let keysAfterClose = panes.state?.layout.keys
    setTerms([shell], .unavailable)
    chk(
      keysAfterClose == [.agent, .shell("terminal_zsh_1")],
      cont.terminalSplitPanes(isRegularWidth: true) == nil,
      cont.keptTerminalSplit(isRegularWidth: true) === panes, cont.state.terminalKeepsPanes)
    item.store.setHeader(Fix.header(id: "conv_a", settings: claude, permission: 1))
    let droppedPerm = cont.keptTerminalSplit(isRegularWidth: true) == nil
    setTerms([agent], .ready(terminal: agent.terminal))
    let blockedControls = cont.terminalSplitControls(isRegularWidth: true) { _ in } == nil
    item.store.setHeader(Fix.header(id: "conv_a", settings: claude, permission: 4))
    setTerms([], .unavailable)
    chk(droppedPerm, blockedControls, cont.keptTerminalSplit(isRegularWidth: true) == nil)
  }
  @Test func composerAdapterQueueFilesHarnessAndPreferences() async throws {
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
    comp.text = "before"
    _ = (comp.quote("selected"), extras.quotes.editLead?(0, "lead"), extras.quotes.remove?(0))
    _ = (extras.attachMention?("src/a.swift"), extras.removeMention?("src/a.swift"))
    chk(
      editedTexts == ["edited"], comp.queue.items.isEmpty, comp.quotes.isEmpty, comp.text == "lead",
      comp.mentions.isEmpty, extras.recallPrevious?() == "last")
    try await withTempDir("composer-attach") { dir in
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      let readable = dir.appending(path: "notes.txt")
      try Data("hello".utf8).write(to: readable)
      let fails = await ComposerAdapter.add(
        [.file(url: dir.appending(path: "missing.txt")), .file(url: readable)], to: comp)
      chk(fails.count == 1, comp.attachments.items.contains { $0.filename == "notes.txt" })
    }
    let codex = Fix.settings(harness: "codex-native", wrapper: "codex-native-ui")
    let claude = Fix.settings(harness: "claude-native", wrapper: "claude-code-native-ui")
    let codexApp = Fix.section("approval", details: [("mode", "approve-for-me")])
    let store = try await Fix.store(header: Fix.header(settings: codex))
    store.composer.configuration = Fix.configuration(harness: codex.harness, wrapper: codex.wrapper)
    store.setSections([codexApp])
    let codexMode = store.composer.approvalModeMenu?.selected
    store.setHeader(Fix.header(settings: claude))
    let clearedMenu = store.composer.approvalModeMenu == nil
    let cfgRev = store.composer.configurationRevision
    store.composer.configuration = Fix.configuration(
      harness: claude.harness, wrapper: claude.wrapper)
    store.setSections([codexApp, Fix.section("permission", details: [("mode", "acceptEdits")])])
    chk(
      codexMode == "approve-for-me", clearedMenu, cfgRev == 1,
      store.composer.approvalModeMenu?.selected == "acceptEdits")
    let defs = try scratchDefaults()
    var val = StoredComposerPreferences(submitWithCommandReturn: true, alwaysSteer: false)
    var changes: [StoredComposerPreferences] = []
    let reader = ComposerPreferencesReader(
      preferences: NativeValue(
        get: { val },
        set: {
          val = $0
          changes.append($0)
        }), defaults: defs)
    defer { withExtendedLifetime(reader) {} }
    #expect(changes == [.init(submitWithCommandReturn: false, alwaysSteer: true)])
    defs.set(true, forKey: ComposerPreferences.submitWithCommandReturnKey)
    await wait { val.submitWithCommandReturn }
    defs.set(false, forKey: ComposerPreferences.alwaysSteerKey)
    await wait { !val.alwaysSteer }
    #expect(changes.count == 3)
  }
}

@Suite("Conversation routes, transcript and goals", .timeLimit(.minutes(1)))
struct ConversationRoutesAndGoalsTests {
  private let goalPath = "/v1/sessions/conv/codex_goal"
  private let cWrap = "claude-code-native-ui"
  @Observable fileprivate final class GoalPlace {
    var summary = Fix.summary("conv", title: "Conversation")
    var selectedStore: ConversationStore?
    let health = ConnectionHealth()
  }
  private final class GoalHost: NativeSlot {
    private let (obs, changes) = (OmnigentAppUI.SessionGoalObservation(), NativeObservation())
    init(store: ConversationStore, place: GoalPlace) {
      super.init(frame: .zero)
      attachmentDidChange = { [weak self] attached in
        guard let self else { return }
        guard attached else {
          _ = (changes.cancel(), obs.stop())
          return
        }
        changes.observe { [weak self] in
          guard let self else { return }
          let src = place.selectedStore ?? store
          let presenter = SessionGoalPresenter(
            conversation: src, summary: place.summary, isPresented: .constant(false),
            health: place.health, report: { _ in })
          obs.update(presenter, in: mod(NativeViewContext(view: self)) { $0.windowIsActive = true })
          content = NSTextField(labelWithString: src.tools.goal?.objective ?? "No goal")
        }
      }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
  }
  private func makeGoal(_ objective: String, canPause: Bool = false) -> SessionGoal {
    .init(
      objective: objective, status: "active", tokenBudget: nil, tokensUsed: 0, timeUsedSeconds: 0,
      canPause: canPause, canResume: false)
  }
  private func obs(_ src: String, _ seq: Int64, _ goal: SessionGoal?)
    -> OmnigentCoreFFI.SessionGoalObservation
  { .init(source: src, reportedAt: seq, goal: goal) }
  private func goalServer() -> AppServer {
    run(AppServer()) {
      $0.routeAll([
        "GET \(goalPath)": #"{"available":true,"goal":null}"#,
        "PUT \(goalPath)":
          #"{"goal":{"thread_id":"t","objective":"Ship it","status":"active","token_budget":40000,"tokens_used":1200,"time_used_seconds":180}}"#,
        "DELETE \(goalPath)": #"{"cleared":true}"#,
        "PATCH /v1/sessions/conv": #"{"id":"conv","status":"idle","created_at":1,"labels":{}}"#,
      ])
    }
  }
  private func goalStore(
    _ conn: ConnectionStore, harness: String = "codex-native", wrapper: String = "codex-native-ui"
  ) throws -> ConversationStore {
    let store = ConversationStore(sessionID: "conv", core: try req(conn.core))
    let hdr = Fix.header(settings: Fix.settings(harness: harness, wrapper: wrapper))
    store.apply(
      revision: 1,
      change: .init(
        rows: [], header: hdr, sections: [Fix.section("collaboration", summary: "Plan")]))
    store.hydrated()
    return store
  }
  @Test func modePanelRoutesAndIncrementalTranscript() async throws {
    let (groups, route) = (Groups(), ConversationModeRoute())
    let (rebuilt, alone) = (ConversationModeRoute(), ConversationModeRoute())
    (route.remembered, route.mode, rebuilt.remembered) = (
      groups.viewChoice("s"), .terminal, groups.viewChoice("s")
    )
    chk(
      route.mode == .terminal, groups.viewMode("s") == .terminal, rebuilt.mode == .terminal,
      groups.viewMode("other") == .chat)
    rebuilt.mode = .chat
    route.mode(groups.viewChoice("s"), .constant(route)).value = .terminal
    alone.mode(nil, .constant(alone)).value = .terminal
    let (pRoute, untouched) = (ConversationPanelRoute(), ConversationPanelRoute())
    func shown(_ def: WorkspacePanelDefault, sheet: Bool) -> Bool {
      pRoute.isShown(default: def, isSheet: sheet, .constant(pRoute)).value
    }
    chk(
      route.mode == .terminal, groups.viewMode("s") == .terminal, alone.mode == .terminal,
      shown(.open, sheet: false), !shown(.open, sheet: true))
    pRoute.isShown = true
    let openChoice = (pRoute.choice, shown(.collapsed, sheet: true))
    (pRoute.isShown, untouched.isShown) = (false, false)
    let defs = try scratchDefaults()
    func panel(_ id: String, viewer: String = "viewer", srv: String = "https://example.com")
      -> ConversationPanelRoute
    {
      run(ConversationPanelRoute()) {
        $0.remember(
          sessionID: id, account: .init(server: srv, viewerID: viewer, confirmedSingleUser: false),
          defaults: defs)
      }
    }
    let (first, second) = (panel("first"), panel("second"))
    (first.isShown, first.preferredWidth) = (true, 730.5)
    (second.isShown, second.preferredWidth) = (true, 215)
    second.isShown = false
    let (reopened, hidden) = (panel("first", srv: "https://example.com/"), panel("second"))
    hidden.startsShown(true)
    chk(
      openChoice.0 == .open, openChoice.1, pRoute.choice == .collapsed, untouched.choice == nil,
      !shown(.open, sheet: false), reopened.isShown, reopened.preferredWidth == 730.5,
      !hidden.isShown, hidden.preferredWidth == 215,
      panel("first", viewer: "other").preferredWidth == nil,
      !panel("first", srv: "https://other.example.com").isShown)
    let history = (0..<8_000).map { Fix.row("r\($0)", "row \($0)") }
    let streamStore = try await Fix.store(rows: history)
    var converted = 0
    let reader = ConversationAdapter.liveRows(
      streamStore,
      projection: ConversationRowsProjection {
        converted += 1
        return UIRow($0)
      })
    chk(reader.read().rows.count == history.count, converted == 8_000)
    for tick in 1...12 {
      let tail = Fix.row("r7999", "stream \(tick)", role: .assistant)
      streamStore.patch(
        .update(index: 0, row: Fix.row("r0", "edit \(tick)")), .update(index: 7_999, row: tail)
      ).patch([])
      let shown = reader.read().rows
      chk(shown == streamStore.displayRows.map(UIRow.init), shown.last?.text == tail.text)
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
      _ = (live.read(), store.showSending("follow up"))
      let initial = try req(live.read().rows.last)
      store.patch(.insert(index: 0, row: Fix.row("other", "another follow up")))
      let afterOther = live.read().rows.last
      store.patch(.insert(index: 1, row: Fix.row("accepted", "follow up")))
      let settled = live.read().rows
      chk(
        (initial.awaitingAgentSince != nil) == unread, afterOther == initial,
        settled.map(\.id) == ["other", "accepted"], state(store).rows == settled,
        settled.allSatisfy { $0.awaitingAgentSince == nil })
    }
    let (orig, upd) = (Fix.row("b", "before"), Fix.row("b", "after"))
    let (store, proj) = (try await Fix.store(rows: [orig]), ConversationRowsProjection())
    let reader = ConversationAdapter.liveRows(store, projection: proj)
    _ = (reader.read(), store.showSending("sent"))
    let sentTexts = reader.read().rows.map(\.text)
    store.patch(
      .insert(index: 0, row: Fix.row("a", "earlier")),
      .update(index: 1, row: Fix.row("b", "edited"))
    ).patch(.insert(index: 2, row: Fix.row("echo", "sent"))).patch(.remove(id: "a"))
    let afterRemove = reader.read().rows
    store.patch(Array(repeating: .update(index: 0, row: upd), count: 600))
    let resumed = reader.read()
    store.reset(revision: store.revision, rows: [orig], header: nil, sections: [], decisions: [])
    let reset = reader.read()
    let rebound = ConversationAdapter.liveRows(try await Fix.store(rows: [upd]), projection: proj)
      .read()
    let screen = ConversationAdapter.screenState(store, summary: nil)
    let screenHit = notifies(
      { _ = ConversationAdapter.screenState(store, summary: nil) },
      { store.historyPagingChanged(hasOlder: true, isLoading: true) })
    let loading = reader.applyingHistory(to: screen)
    let histHit = notifies(
      { _ = reader.applyingHistory(to: screen) },
      { store.historyPagingChanged(hasOlder: false, isLoading: false) })
    let done = reader.applyingHistory(to: screen)
    chk(
      sentTexts == ["before", "sent"], afterRemove == store.displayRows.map(UIRow.init),
      afterRemove.map(\.id) == ["b", "echo"], resumed.rows.first?.text == "after",
      reset.rows.map(\.text) == ["before"], reset.revision != resumed.revision,
      rebound.rows.map(\.text) == ["after"], rebound.revision != reset.revision, !screenHit,
      loading.hasMoreHistory, loading.isLoadingHistory, histHit, !done.hasMoreHistory,
      !done.isLoadingHistory, done.historyReads == loading.historyReads + 1,
      done.historyReads == state(store).historyReads,
      LiveTranscriptRows(read: reader.read).applyingHistory(to: loading) == loading)
    let lifeStore = try await Fix.store()
    autoreleasepool {
      let src = ConversationAdapter.liveRows(lifeStore)
      #expect(lifeStore.rowChangeReaders.allObjects.isEmpty)
      _ = src.read()
      autoreleasepool {
        let peer = ConversationAdapter.liveRows(lifeStore)
        _ = peer.read()
        lifeStore.patch(.insert(index: 0, row: Fix.row("r", "first")))
        let firstTxt = peer.read().rows.first?.text
        lifeStore.patch(.update(index: 0, row: Fix.row("r", "edited")))
        chk(firstTxt == "first", src.read().rows == peer.read().rows)
      }
      withExtendedLifetime(src) { #expect(lifeStore.rowChangeReaders.allObjects.count == 1) }
    }
    #expect(lifeStore.rowChangeReaders.allObjects.isEmpty)
  }
  @Test func managedGoalPlanModeAndReportedGoalLifecycle() async throws {
    let srv = goalServer()
    let conn = try await signedInStore(srv)
    let store = try goalStore(conn)
    var (dismissed, reported, extras) = (0, [] as [String], ComposerExtraActions())
    let goalActs = SessionToolsAdapter.goalActions(
      store, summary: nil, dismiss: { dismissed += 1 }, report: { _ in })
    goalActs.submit("Ship it", 40_000)
    await wait { dismissed == 1 }
    chk(srv.count("PUT", goalPath) == 1, store.tools.goal?.objective == "Ship it")
    goalActs.clear?()
    await wait { dismissed == 2 }
    SessionToolsAdapter.add(
      to: &extras, store: store, summary: nil,
      routes: .init(
        openSession: { _ in }, openNewSideChat: nil, showPullRequests: {}, showGoal: {},
        report: { reported.append($0) }))
    let toggle = try req(extras.togglePlan)
    chk(store.tools.goal == nil, extras.isPlanOn, extras.setGoal != nil)
    toggle()
    await wait { srv.has("PATCH", "/v1/sessions/conv") }
    let modeBody = try srv.lastPatch("/v1/sessions/conv")["collaboration_mode"] as? String
    await wait { !store.tools.isBusy }
    _ = (srv.err("/v1/sessions/conv", method: "PATCH", "no", 500), toggle())
    await wait { !reported.isEmpty }
    chk(modeBody == "default", reported.first?.hasPrefix("Could not exit Plan mode") == true)
    let (getsBefore, place) = (srv.count("GET", goalPath), GoalPlace())
    let claude = try goalStore(conn, harness: "claude-native", wrapper: cWrap)
    let screen = openWin(GoalHost(store: claude, place: place), 400, 300)
    defer { screen.close() }
    let fixGoal = makeGoal("Ship the fix")
    func setObs(_ seq: Int64, _ goal: SessionGoal?) {
      place.summary.goalObservation = obs("claude-native", seq, goal)
    }
    setObs(1, fixGoal)
    await screen.wait { claude.tools.goal == fixGoal }
    chk(
      try screen.shows("Ship the fix"),
      SidebarAdapter.rowInfo(place.summary, isOwned: true).goal?.objective == fixGoal.objective,
      SessionToolsAdapter.goalSheet(claude, summary: place.summary)?.goal?.objective
        == fixGoal.objective,
      SessionToolsAdapter.goalActions(claude, summary: place.summary, dismiss: {}, report: { _ in })
        .clear != nil)
    setObs(2, nil)
    await screen.wait { claude.tools.goal == nil }
    chk(
      try screen.shows("No goal"), SidebarAdapter.rowInfo(place.summary, isOwned: true).goal == nil,
      srv.count("GET", goalPath) == getsBefore)
    setObs(3, fixGoal)
    await screen.wait { claude.tools.goal == fixGoal }
    let other = try goalStore(conn, harness: "claude-native", wrapper: cWrap)
    (place.summary.goalObservation, place.selectedStore) = (nil, other)
    await screen.pause()
    chk(!other.tools.isGoalLoaded, try screen.shows("No goal"), !(try screen.shows("Ship the fix")))
    place.summary.id = "another-session"
    _ = await (setObs(4, fixGoal), screen.pause())
    let (list, sidePlace) = (conn.sessionList, GoalPlace())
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
    let liveStore = try req(conn.conversation(sidePlace.summary.id))
    let liveGoal = { live.row(liveStore.sessionID, false)?.info.goal?.objective }
    let initLive = liveGoal()
    liveStore.tools.observeGoal(first)
    let afterSame = changed.withLock { $0 }
    await liveStore.tools.clearGoal()
    let (afterClear, clearedGoal) = (changed.withLock { $0 }, liveGoal())
    sidePlace.summary.goalObservation = obs("codex-native", 2, goal)
    list.apply(.upsert(sessions: [sidePlace.summary]))
    let (swStore, old) = (try goalStore(conn), obs("codex-native", 2, goal))
    let orig = mod(try req(swStore.header)) { $0.goalObservation = old }
    swStore.setHeader(orig)
    let matchedGoal = swStore.tools.goal
    var next = mod(orig) { $0.settings = Fix.settings(harness: "claude-native", wrapper: cWrap) }
    _ = (swStore.setHeader(next), swStore.tools.observeGoal(old))
    let stale = mod(
      Fix.summary(
        swStore.sessionID,
        configuration: Fix.configuration(harness: "claude-native", wrapper: cWrap))
    ) { $0.goalObservation = old }
    let swCleared = (swStore.tools.goal == nil, !swStore.tools.isGoalLoaded)
    next.goalObservation = obs("claude-native", 1, goal)
    swStore.reset(revision: 4, rows: [], header: next, sections: [], decisions: [])
    chk(
      !other.tools.isGoalLoaded, initLive == goal.objective, !afterSame, afterClear,
      clearedGoal == nil, liveGoal() == goal.objective, matchedGoal == goal, swCleared.0,
      swCleared.1, SidebarAdapter.rowInfo(stale, isOwned: true).goal == nil,
      SessionToolsAdapter.goalSheet(swStore, summary: stale)?.goal?.objective == goal.objective,
      swStore.tools.lastGoalObservation?.source == "claude-native")
  }
}
