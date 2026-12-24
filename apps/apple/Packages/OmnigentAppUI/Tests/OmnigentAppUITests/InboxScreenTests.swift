import AppKit
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentTestSupport
import OmnigentUIComponents
import OmnigentViewTesting
import OmnigentViewTextReading
import Testing

@testable import OmnigentAppUI
@testable import OmnigentStores

@MainActor @Suite("Inbox page", .serialized, .timeLimit(.minutes(1)))
struct InboxScreenTests {
  private typealias Screen = OffscreenWindow<NSView>
  private static let refusal = "You have read-only access to this session."
  private static let resolvePath = "/v1/sessions/conv_a/elicitations/req/resolve"
  private static let pathU = "/v1/sessions/conv_u"
  private func openPage(_ conn: ConnectionStore) throws -> (Screen, Opened) {
    let opened = Opened()
    let adapter = InboxTriageAdapter(
      connection: conn, open: { opened.sessions.append($0) },
      openFile: { path, _, _ in opened.files.append(path) }, defaults: try scratchDefaults())
    UserDefaults.standard.removeObject(forKey: adapter.seenCommentsKey)
    return (OffscreenWindow(adapter.makeView(in: .init()), width: 1000, height: 800), opened)
  }
  private func inboxServer() -> AppServer {
    let srv = newSessionServer()
    srv.routeGet([
      "/v1/sessions":
        #"{"object":"list","data":[{"id":"conv_u","title":"Unread work","status":"idle","created_at":1,"updated_at":50,"permission_level":4,"viewer_read":{"last_seen":10,"unread":false},"viewer_last_seen":10},{"id":"conv_c","title":"Commented","status":"idle","created_at":1,"updated_at":5,"permission_level":4,"comments_count":1,"viewer_last_seen":5}],"has_more":false,"last_id":"conv_c"}"#,
      "\(Self.pathU)/items":
        #"{"data":[{"id":"i1","type":"message","role":"assistant","content":[{"type":"output_text","text":"All 24 tests pass."}]}],"has_more":false}"#,
      "/v1/sessions/conv_c/comments":
        #"[{"id":"c1","conversation_id":"conv_c","path":"a.rs","start_index":0,"end_index":1,"body":"Why is this here?","status":"draft","created_at":3,"updated_at":3,"created_by":"bob@x"}]"#,
      Self.pathU:
        #"{"id":"conv_u","title":"Unread work","status":"idle","created_at":1,"updated_at":50,"permission_level":4}"#,
    ])
    srv.post("\(Self.pathU)/events", #"{"queued":false}"#, 202)
    srv.json("\(Self.pathU)/read-state", "PUT", "{}", 204)
    return srv
  }
  private func serverPage(_ srv: AppServer) async throws -> (Screen, Opened, ConnectionStore) {
    SystemSideEffects.install()
    let conn = try await signedInStore(srv, listLoaded: true)
    let (screen, opened) = try openPage(conn)
    return (screen, opened, conn)
  }
  private func view<ViewType: NSView>(
    _ screen: Screen, visible: Bool = true, _ match: (ViewType) -> Bool
  ) -> ViewType? {
    screen.allViews.compactMap { $0 as? ViewType }.first {
      (!visible || !$0.isHiddenOrHasHiddenAncestor) && match($0)
    }
  }
  private func rows(in screen: Screen) -> [NSButton] {
    screen.allViews.compactMap { $0 as? NSButton }.filter {
      !$0.isHiddenOrHasHiddenAncestor && $0.accessibilityIdentifier().hasPrefix("inbox-toggle-")
    }.sorted {
      $0.convert($0.bounds, to: screen.host).minY < $1.convert($1.bounds, to: screen.host).minY
    }
  }
  private func rowMenu(_ index: Int, offering title: String, in screen: Screen) throws -> NSMenu {
    let target = try #require(rows(in: screen).dropFirst(index).first)
    let menu = try #require(try screen.contextMenu(of: target))
    guard menuTitles(menu).contains(title) else { throw OffscreenWindowError.notFound(title) }
    return menu
  }
  private func openRequestSession(_ srv: AppServer, elicitation: String) async throws
    -> (ConnectionStore, ConversationStore)
  {
    srv.routeGet([
      "/v1/sessions/conv_a":
        #"{"id":"conv_a","status":"idle","created_at":1,"permission_level":4,"pending_elicitations":[\#(elicitation)]}"#,
      "/v1/sessions/conv_a/items": #"{"data":[],"has_more":false}"#,
    ])
    srv.post(Self.resolvePath, "{}")
    SystemSideEffects.install()
    let streams = FakeEventStreamTransport()
    let conn = try await signedInStore(srv, streams: streams)
    await eventually("list") { conn.sessionList.session("conv_a") != nil }
    let conv = try #require(conn.conversation("conv_a"))
    sendHeartbeat(to: await streams.waitForOpenedStream())
    await eventually("request") { conv.decisions.cards.map(\.id) == ["req"] }
    return (conn, conv)
  }

  @Test func demoOpenAnswerAndFormValidation() async throws {
    let session = try await connectedDemo()
    let (demoScreen, opened) = try openPage(session.connection)
    defer { demoScreen.close() }
    try await settle(demoScreen, untilShowing: "Apply the sample design?", contains: true)
    try demoScreen.choose("Open session", in: rowMenu(0, offering: "Open session", in: demoScreen))
    #expect(opened.sessions == ["demo-design"])
    let conv = try #require(session.connection.conversations["demo-question"])
    await settle(demoScreen, until: "request") { !conv.decisions.pending.isEmpty }
    await pause(demoScreen)
    try demoScreen.click(try #require(rows(in: demoScreen).last))
    try await settle(demoScreen, untilShowing: "Approvals first")
    try click("Approvals first", in: demoScreen)
    await settle(demoScreen, until: "answer") { conv.decisions.pending.isEmpty }
    let srv = threeSessionServer()
    let schema =
      #"{"elicitation_id":"req","params":{"mode":"form","message":"Name the change","requestedSchema":{"type":"object","required":["title"],"properties":{"title":{"type":"string","title":"Title","maxLength":5}}}}}"#
    let (conn, _) = try await openRequestSession(srv, elicitation: schema)
    let (screen, _) = try openPage(conn)
    defer { screen.close() }
    try await settle(screen, untilShowing: "Name the change", contains: true)
    let rev: NSButton = try #require(
      view(screen) { $0.accessibilityIdentifier().hasPrefix("inbox-decision-review-") })
    try screen.click(rev)
    func focusTitle() async throws -> NSTextField {
      let lookup: () -> NSTextField? = {
        view(screen, visible: false) { $0.isEditable && $0.placeholderString == "Title" }
      }
      await settle(screen, until: "Title") { lookup() != nil }
      let fld = try #require(lookup())
      screen.activeWindow.makeFirstResponder(fld)
      return fld
    }
    let submit: () -> NSButton? = {
      view(screen) { $0.accessibilityIdentifier() == "inbox-decision-form-submit-req" }
    }
    let problem = "Title allows at most 5 characters."
    _ = try await focusTitle()
    try screen.type("Too long")
    try await settle(screen, untilShowing: problem)
    #expect(submit()?.isEnabled == false && !srv.has("POST", Self.resolvePath))
    try await focusTitle().currentEditor()?.selectAll(nil)
    try screen.type("Fix")
    await settle(screen, until: "clear") { (try? screen.shows(problem)) == false }
    await settle(screen, until: "enabled") { submit()?.isEnabled == true }
    try screen.click(try #require(submit()))
    await settle(screen, until: "posted") { srv.has("POST", Self.resolvePath) }
    let answers = try srv.posted(Self.resolvePath)
    #expect(answers.count == 1 && "\(answers)".contains("Fix"))
    let refused = try await signedInStore(threeSessionServer())
    let refusedConv = try #require(refused.conversation("conv_a"))
    let perms = PermissionOptions(
      allowAllEdits: false, allowAutoMode: false, permissionDirectories: [], rememberLabel: nil,
      plan: nil, command: nil, execPolicyAmendment: nil, persistModes: [], antigravity: nil,
      fileChanges: [])
    let card = DecisionCard(
      id: "req", carryingSessionId: "conv_a", targetSessionId: "conv_a", title: "Title",
      detail: "Run it", message: nil, toolInput: nil, kind: .approval, permissions: perms,
      phase: nil, policyName: nil, acceptsFeedback: false, answered: false)
    refusedConv.decisions.replace([card])
    await refusedConv.decisions.resolve(card, with: .approve)
    if case .failed(let msg) = ConversationAdapter.decisionPhases(refusedConv.decisions)["req"] {
      #expect(!msg.isEmpty)
    } else {
      Issue.record("missing failure")
    }
    let holdSrv = threeSessionServer()
    let gate = holdSrv.hold(Self.resolvePath, method: "POST")
    defer { gate.release() }
    let (holdConn, holdConv) = try await openRequestSession(
      holdSrv, elicitation: #"{"elicitation_id":"req","params":{"message":"Approve?"}}"#)
    let req = try #require(holdConv.decisions.cards.first)
    let approved = DecisionPhase.answered(summary: "Approved")
    func decisionRows() -> [InboxItem] {
      InboxTriageMapping.state(connection: holdConn, readRevisions: [:]).items.filter {
        $0.decision != nil
      }
    }
    let answer = Task { await holdConv.decisions.resolve(req, with: .approve) }
    await eventually("sent") { gate.arrivals == 1 }
    #expect(ConversationAdapter.decisionPhases(holdConv.decisions) == ["req": approved])
    #expect(ConversationAdapter.state(holdConv, summary: nil).pendingDecisions.isEmpty)
    #expect(
      decisionRows().map(\.phase) == [approved] && decisionRows().first?.isUnresolved == false)
    gate.release()
    await answer.value
    #expect(ConversationAdapter.decisionPhases(holdConv.decisions) == ["req": approved])
    #expect(
      decisionRows().map(\.phase) == [approved] && holdSrv.count("POST", Self.resolvePath) == 1)
    holdConv.decisions.replace([])
    #expect(
      ConversationAdapter.decisionPhases(holdConv.decisions).isEmpty && decisionRows().isEmpty)
  }

  @Test func replyCommentOpenMarkReadAndBulkAdvisor() async throws {
    let srv = inboxServer()
    srv.post("\(Self.pathU)/events", #"{"detail":"refused"}"#, 403)
    let (screen, opened, conn) = try await serverPage(srv)
    defer { screen.close() }
    for marker in ["Unread work · ", "All 24 tests pass.", "bob@x: Why is this here?"] {
      try await settle(screen, untilShowing: marker, contains: true)
    }
    func focusReply() throws {
      let fld: NSTextField = try #require(
        view(screen, visible: false) { $0.placeholderString?.hasPrefix("Reply to") == true })
      screen.window.makeFirstResponder(fld)
    }
    func sendReply() throws {
      let btn: NSButton = try #require(
        view(screen) { $0.accessibilityIdentifier().hasPrefix("inbox-send-") })
      try screen.click(btn)
    }
    try focusReply()
    try screen.type("ship it")
    await pause(screen)
    try sendReply()
    try await settle(screen, untilShowing: Self.refusal, contains: true)
    try focusReply()
    try screen.type("ship it!")
    await settle(screen, until: "clear") {
      (try? screen.shownText().contains { $0.contains(Self.refusal) }) == false
    }
    srv.post("\(Self.pathU)/events", #"{"queued":false}"#, 202)
    try sendReply()
    try await settle(screen, untilShowing: "Reply sent to Unread work")
    let bodies = try srv.posted("\(Self.pathU)/events")
    #expect("\(bodies.last ?? [:])".contains("ship it!"))
    let commentRow = try #require(rows(in: screen).dropFirst(1).first)
    let cid = commentRow.accessibilityIdentifier().dropFirst("inbox-toggle-".count)
    try screen.click(commentRow)
    await pause(screen)
    try click("inbox-open-\(cid)", in: screen)
    await pause(screen)
    #expect(opened.files == ["a.rs"] && opened.sessions == ["conv_c"])
    #expect(conn.pages?.seenCommentIDs.contains("c1") == true)
    try screen.choose("Mark as read", in: rowMenu(0, offering: "Mark as read", in: screen))
    await settle(screen, until: "read") { srv.has("PUT", "\(Self.pathU)/read-state") }
    let bulkSrv = inboxServer()
    let (bulkScreen, _, bulkConn) = try await serverPage(bulkSrv)
    defer { bulkScreen.close() }
    try await settle(bulkScreen, untilShowing: "bob@x: Why is this here?")
    let items = InboxTriageMapping.state(connection: bulkConn, readRevisions: [:]).items
    let markBulk = try #require(
      InboxTriageAdapter(connection: bulkConn, open: { _ in }).actions.markAllRead)
    await markBulk(items.filter(\.canMarkInBulk), .all, false)
    #expect(bulkSrv.has("PUT", "\(Self.pathU)/read-state"))
    #expect(bulkConn.pages?.seenCommentIDs.contains("c1") == true)
    let feedSrv = AppServer()
    let itemID = "0123456789abcdef0123456789abcdef"
    let advisor = "fedcba9876543210fedcba9876543210"
    let item =
      #"{"id":"\#(itemID)","user_id":"local","source_session_id":"s1","agent_id":"\#(advisor)","kind":"reminder","title":"Renew the certificate","body_md":"> It expires Friday","links":[],"actions":[{"label":"Renew","prompt":"Renew the certificate"}],"media":[],"primary_link":null,"topic":"t","dedupe_key":"v1:x","status":"unread","resolution":"none","feedback_text":null,"created_at":10,"resolved_at":null,"expires_at":null,"resolution_action":null}"#
    feedSrv.routeGet([
      "/v1/info":
        #"{"single_user":true,"accounts_enabled":false,"inbox_items_available":true,"inbox_mark_all_read":true,"proactive_agent_available":true}"#,
      "/v1/proactive-agent/settings":
        #"{"workspace_enabled":true,"user_enabled":true,"enabled":true,"can_manage_workspace":true,"agent_id":"\#(advisor)"}"#,
      "/v1/inbox/items": #"{"data":[\#(item)],"next_cursor":null,"unread_count":20}"#,
    ])
    feedSrv.json(
      "/v1/inbox/items/mark-read",
      #"{"marked_ids":["\#(itemID)"],"next_cursor":null,"unread_count":19}"#)
    let feedConn = try await signedInStore(feedSrv)
    let pages = try #require(feedConn.pages)
    await pages.refreshInboxFeeds()
    let targets = InboxFeedsMapping.items(feedConn).filter { $0.suggestion?.isAdvisor == true }
    let markFeed = try #require(
      InboxTriageAdapter(connection: feedConn, open: { _ in }).actions.markAllRead)
    await markFeed(targets, .advisor, true)
    let posted = try feedSrv.posted("/v1/inbox/items/mark-read")
    #expect(targets.count == 1 && posted.count == 1)
    #expect(posted.first?["agent_id"] as? String == advisor)
    #expect(pages.feeds.unreadCount == 19 && pages.feeds.items.first?.isUnread == false)
  }
}

@MainActor @Suite("Automations page", .serialized, .timeLimit(.minutes(1)))
struct AutomationsScreenTests {
  private static let tasks = "/v1/scheduled-tasks"
  private static let taskOne = "/v1/scheduled-tasks/t1"
  private static let task =
    #"{"id":"t1","name":"Standup","prompt":"Summarize","rrule":"FREQ=DAILY;BYHOUR=9;BYMINUTE=0","agent_id":"ag_claude","timezone":"UTC","state":"active","next_run_at":"2099-11-05T09:00:00Z"}"#
  private static let editorMarker = "Advanced settings"
  private static let preview = "/v1/sandbox-providers/modal/harnesses/claude-native/model-options"
  private func server() -> AppServer {
    let srv = newSessionServer()
    srv.routeGet([
      Self.tasks: #"{"scheduled_tasks":[\#(Self.task)]}"#, "\(Self.taskOne)/runs": #"{"runs":[]}"#,
    ])
    return srv
  }
  private func page(_ srv: AppServer) async throws -> (OffscreenWindow<NSView>, Opened) {
    SystemSideEffects.install()
    let conn = try await signedInStore(srv)
    srv.json(
      "/v1/info",
      #"{"single_user":true,"automations_enabled":true,"features":{"automations_v2":true}}"#)
    _ = await conn.pages?.loadOffered()
    let opened = Opened()
    let defaults = try scratchDefaults()
    let key = AutomationsIntroPresenter.seenKey(
      baseURL: conn.connectedServer?.baseUrl, userID: conn.connectedServer?.userId)
    defaults.set(true, forKey: try #require(key))
    let adapter = AutomationsAdapter(
      connection: conn, open: { opened.sessions.append($0) }, defaults: defaults)
    let screen = OffscreenWindow(adapter.makeView(in: .init()), width: 900, height: 1100)
    try await settle(screen, untilShowing: "Standup")
    await settle(screen, until: "catalog") { conn.pages?.automationCatalog.value != nil }
    return (screen, opened)
  }
  private func lastControl<Content>(_ screen: OffscreenWindow<Content>) throws -> CGPoint {
    let frame = try #require(screen.controlFrames.last)
    return CGPoint(x: frame.midX, y: frame.midY)
  }

  @Test func createEditMenuActionsAndDetail() async throws {
    let srv = server()
    srv.post(Self.tasks, #"{"detail":"bad schedule"}"#, 400)
    let runs =
      #"{"runs":[{"id":"r1","scheduled_task_id":"t1","status":"succeeded","scheduled_at":50,"fired_at":50,"finished_at":152,"conversation_id":"c2"},{"id":"r2","scheduled_task_id":"t1","status":"failed","scheduled_at":10,"error_code":"no_online_host"}]}"#
    srv.routeAll([
      ("\(Self.taskOne)/pause", "POST", Self.task), (Self.taskOne, "PATCH", Self.task),
      (Self.taskOne, "DELETE", #"{"deleted":true,"id":"t1"}"#), ("\(Self.taskOne)/runs", nil, runs),
    ])
    srv.post("\(Self.taskOne)/run", #"{"triggered":true,"id":"t1"}"#, 202)
    let (screen, opened) = try await page(srv)
    defer { screen.close() }
    try screen.clickControl(at: 1)
    try await settle(screen, untilShowing: Self.editorMarker)
    for (holder, text) in [
      ("Name your automation", "Report"), ("What should the agent do each run?", "Do it"),
    ] {
      let fld = try #require(
        screen.allViews.compactMap { $0 as? NSTextField }.first { $0.placeholderString == holder })
      try screen.click(fld)
      try screen.type(text)
    }
    screen.settle(0.05)
    try screen.click(try lastControl(screen))
    try await settle(screen, untilShowing: "bad schedule", contains: true)
    let stillOpen = try screen.shows(Self.editorMarker)
    #expect(stillOpen)
    srv.post(Self.tasks, Self.task, 201)
    try screen.click(try lastControl(screen))
    await settle(screen, until: "create") { srv.count("POST", Self.tasks) == 2 }
    let body = try #require(try srv.posted(Self.tasks).last)
    #expect(body["name"] as? String == "Report" && body["prompt"] as? String == "Do it")
    #expect(body["host_id"] as? String == "mac" && body["agent_id"] as? String == "ag_claude")
    await settle(screen, until: "close") { (try? screen.shows(Self.editorMarker)) == false }
    try screen.click(CGPoint(x: 300, y: try lastControl(screen).y))
    try await settle(screen, untilShowing: "1m 42s")
    let hostErr = try screen.shows("Host \u{00B7} None of your hosts was online.")
    let costFolded = try !screen.shows("Cost limit per run")
    #expect(hostErr && costFolded)
    try screen.clickControl(at: 5)
    try await settle(screen, untilShowing: "Cost limit per run")
    try screen.clickControl(at: 6)
    await settle(screen, until: "run session") { opened.sessions == ["c2"] }
    try screen.clickControl(at: 0)
    try await settle(screen, untilShowing: "Your automations")
    let editMenu = try await menu(screen, at: try lastControl(screen), offering: "Edit")
    try screen.choose("Edit", in: editMenu)
    try await settle(screen, untilShowing: "Save changes")
    try screen.clickControl(at: screen.controlFrames.count - 1)
    await settle(screen, until: "edit") { srv.has("PATCH", Self.taskOne) }
    let edited = try srv.patched(Self.taskOne).first
    #expect(edited?["name"] as? String == "Standup")
    await settle(screen, until: "edit close") { (try? screen.shows("Save changes")) == false }
    for (title, method, path, count) in [
      ("Pause", "PATCH", Self.taskOne, 2), ("Run now", "POST", "\(Self.taskOne)/run", 1),
      ("Delete", "DELETE", Self.taskOne, 1),
    ] {
      let popup = try await menu(screen, at: try lastControl(screen), offering: title)
      try screen.choose(title, in: popup)
      await settle(screen, until: title) { srv.count(method, path) >= count }
      await pause(screen, .milliseconds(80))
    }
  }

  @Test func editorContextSandboxModelsAndWorktree() async throws {
    let srv = server()
    srv.routeGet([
      "/v1/hosts/mac/harnesses/claude-native/model-options":
        #"{"models":[{"id":"listed","model":"listed","displayName":"Listed"},{"id":"hidden","model":"hidden","hidden":true}]}"#,
      "/v1/sessions/projects": #"[{"id":"p1","name":"Alpha"}]"#,
      Self.preview:
        #"{"configured":false,"status":"ready","models":[{"id":"gw-fast","model":"gw-fast","displayName":"Gateway Fast","supportedReasoningEfforts":[{"reasoningEffort":"low"},{"reasoningEffort":"high"}]}]}"#,
      "/v1/sandbox-providers/modal/harnesses/codex-native/model-options":
        #"{"configured":false,"status":"unsupported","error":"No gateway route serves Codex.","models":[]}"#,
    ])
    let conn = try await signedInStore(srv)
    srv.json(
      "/v1/info",
      #"{"single_user":true,"automations_enabled":true,"managed_sandboxes_enabled":true,"sandbox_provider":"modal","sandbox_provider_capabilities":{"modal":{"default_models":true}},"scheduled_task_projects":true,"features":{"automations_v2":true}}"#
    )
    let pages = try #require(conn.pages)
    _ = await pages.loadOffered()
    await pages.loadAutomations()
    await pages.loadAutomationCatalog()
    await pages.loadAutomationProjects()
    await pages.loadAutomationModels(agentID: "ag_claude", hostID: "mac")
    var state = AutomationDraftState(agentID: "ag_claude")
    state.hostID = "mac"
    let saved = try #require(pages.automations.value?.first)
    func ctx(_ state: AutomationDraftState, saved: Automation? = nil, err: String? = nil)
      -> AutomationEditorContext
    {
      AutomationEditorMapping.context(
        pages: pages, inputs: .init(draft: state, saved: saved, sessionLink: "", saveError: err))
    }
    let first = ctx(state, err: "Nope")
    #expect(first.sandboxLabel == "New Sandbox" && first.hosts.map(\.id) == ["mac", "box"])
    #expect(first.supportsProjects && first.anchoredScheduling && first.error == "Nope")
    #expect(first.overrides?.models.map(\.name) == ["Listed"] && !first.hasContinuingSession)
    state.agentID = "ag_codex"
    let editing = ctx(state, saved: saved)
    #expect(editing.isEditing && editing.overrides?.takesModel == true)
    #expect(editing.overrides?.permissionModes.isEmpty == true)
    #expect(editing.agentNote == "Future runs use Codex; past runs keep the agent they ran with")
    var sandbox = AutomationDraftState(agentID: "ag_claude")
    sandbox.runsInSandbox = true
    await AutomationModelSource.of(sandbox, pages: pages)?.load(pages)
    let read = try #require(srv.requests("GET", Self.preview).first)
    sandbox.model = "gw-fast"
    let ready = ctx(sandbox)
    #expect(URLComponents(string: read.url)?.queryItems?.first?.value == "ag_claude")
    #expect(ready.overrides?.models.map(\.name) == ["Gateway Fast"] && ready.blocker == nil)
    #expect(ready.overrides?.efforts.map(\.id) == ["low", "high"])
    #expect(AutomationEditorMapping.sendsOverrides(pages: pages, draft: sandbox))
    sandbox.agentID = "ag_codex"
    sandbox.model = ""
    await AutomationModelSource.of(sandbox, pages: pages)?.load(pages)
    let unsup = ctx(sandbox)
    #expect(unsup.blocker == "No gateway route serves Codex.")
    #expect(unsup.overrides?.catalogMessage == nil)
    let wtSrv = newSessionServer(offline: ["box"])
    wtSrv.routeGet([
      "/v1/hosts/mac/worktrees": #"{"data":[{"path":"/work","branch":"main","is_main":true}]}"#,
      "/v1/hosts/box/worktrees": #"{"data":[]}"#,
    ])
    let wtConn = try await signedInStore(wtSrv)
    let wtPages = try #require(wtConn.pages)
    await wtPages.loadAutomationCatalog()
    func wtCheck(
      _ host: String, _ path: String, sandbox: Bool = false
    ) async -> AutomationWorktreeCheck {
      var item = AutomationDraftState(name: "Nightly", agentID: "ag_claude")
      item.hostID = host
      item.workspace = path
      item.runsInSandbox = sandbox
      return await AutomationsMapping.worktreeCheck(
        AutomationsMapping.worktreeQuery(item, pages: wtPages), creation: wtConn.creation())
    }
    var emptyPath = AutomationDraftState(name: "Nightly", agentID: "ag_claude")
    emptyPath.hostID = "mac"
    #expect(await wtCheck("mac", "/work") == .repository)
    #expect(await wtCheck("box", "/work") == .hostOffline)
    #expect(AutomationsMapping.worktreeQuery(emptyPath, pages: wtPages) == nil)
    #expect(await wtCheck("mac", "/work", sandbox: true) == .notRepository)
    wtSrv.json("/v1/hosts/mac/worktrees", #"{"data":[]}"#)
    #expect(await wtCheck("mac", "/notes") == .notRepository)
  }
}

@MainActor @Suite("Server settings", .serialized, .timeLimit(.minutes(1)))
struct ServerSettingsTests {
  private static let mcp = "/v1/mcp-registry/services"
  private static let bob = "/auth/users/bob@example.com"
  private static let pol = "/v1/policies"
  private static let old = "/v1/sessions/conv_old"
  private static let info =
    #"{"single_user":false,"accounts_enabled":true,"login_url":"/auth/login","enabled_connections":["mcp","github"],"archive_worktree_cleanup":true,"agent_install":true,"agent_detail":true,"agent_config_edit":true}"#

  private func server() -> AppServer {
    let srv = AppServer()
    let row = sessionRow("conv_old", host: "h1", workspace: "/w", updatedAt: 5, archived: true)
    let share =
      #"{"object":"sharing","sharing_mode":"on","editable":true,"options":["on","off"],"public_sharing_enabled":false,"public_sharing_editable":true,"default_public_sessions":"off","default_public_sessions_editable":true,"default_public_sessions_options":["off","all"]}"#
    srv.routeGet([
      "/auth/users":
        #"{"users":[{"id":"bob@example.com","is_admin":false,"created_at":1700000000.5}]}"#,
      "/v1/policy-registry":
        #"{"object":"list","data":[{"handler":"a.b","kind":"factory","name":"Ask","description":"Asks","params_schema":{"type":"object","properties":{}}}]}"#,
      Self.mcp:
        #"{"data":[{"id":"docs","title":"Docs","auth":"bearer","connected":false},{"id":"empty","title":"Empty","auth":"bearer","connected":true},{"id":"bad","title":"Bad","auth":"bearer","connected":true}],"has_more":false}"#,
      "/v1/connections/github/status": #"{"enabled":true,"connected":true,"login":"octocat"}"#,
      "/v1/hosts": #"{"hosts":[{"host_id":"h1","name":"Mac","status":"online"}]}"#,
      "/v1/harnesses": #"{"data":[{"id":"claude-native","label":"Claude"}]}"#,
      "/v1/agents": #"{"data":[],"has_more":false}"#,
      "/v1/sessions": #"{"object":"list","data":[\#(row)],"has_more":false}"#,
      Self.old: row, "/v1/sharing": share,
      Self.pol:
        #"{"object":"list","data":[{"id":"p1","name":"Ask","handler":"a.b","enabled":true}]}"#,
    ])
    srv.routePost([
      "\(Self.bob)/reset": #"{"id":"bob@example.com","new_password":"fresh"}"#,
      "/auth/users/me/password": "{}",
      Self.pol: #"{"id":"p2","name":"New","handler":"a.b","enabled":true}"#,
      "\(Self.mcp)/docs/test": #"{"tools":["read","write"]}"#,
      "\(Self.mcp)/empty/test": #"{"tools":[]}"#,
    ])
    srv.routeAll([
      (Self.bob, "DELETE", "{}"),
      ("\(Self.pol)/p1", "PATCH", #"{"id":"p1","name":"Ask","handler":"a.b","enabled":false}"#),
      ("\(Self.pol)/p1", "DELETE", "{}"), ("/v1/sharing", "PUT", share),
      ("\(Self.mcp)/docs/connection", "PUT", #"{"connected":true}"#),
      ("\(Self.mcp)/docs/connection", "DELETE", #"{"connected":false}"#),
      (Self.old, "DELETE", "{}"), (Self.old, "PATCH", "{}"),
    ])
    srv.post("\(Self.mcp)/bad/test", #"{"detail":"no"}"#, 500)
    return srv
  }
  private func openPage(
    _ srv: AppServer, also other: ConnectionStore? = nil
  ) async throws -> (OffscreenWindow<NSView>, SettingsNavigator, ConnectionStore) {
    SystemSideEffects.install()
    let conn = try await signedInStore(srv)
    srv.routeGet(["/v1/info": Self.info, "/v1/me": #"{"user_id":"ada","is_admin":true}"#])
    let nav = SettingsNavigator()
    let cont = ServerSettingsContainer(
      connections: { [conn] + (other.map { [$0] } ?? []) },
      opener: ExternalURLOpener { _ in true }, navigator: nav, openSession: { _, _ in })
    let screen = OffscreenWindow(cont.makeView(), width: 1000, height: 800)
    await pause(screen, .milliseconds(100))
    return (screen, nav, conn)
  }
  private func show(
    _ pane: ServerSettingsPane, url: String? = nil, nav: SettingsNavigator,
    screen: OffscreenWindow<NSView>
  ) async {
    nav.show(.server(url: url, pane: pane))
    await pause(screen, .milliseconds(150))
  }

  @Test func coldSearchAndAllPanesWiring() async throws {
    let srv = server()
    let invite =
      #"{"token":"tok","register_url":"http://x/register?invite=tok","expires_at":1700000000,"is_admin":true}"#
    srv.post("/auth/invite", invite)
    let conn = try await signedInStore(srv)
    let otherSrv = server()
    let other = try await signedInStore(otherSrv)
    srv.routeGet(["/v1/info": Self.info, "/v1/me": #"{"user_id":"ada","is_admin":true}"#])
    let otherReads = otherSrv.count("GET", "/v1/me")
    let nav = SettingsNavigator()
    func panes(_ list: [ConnectionStore]) -> [ServerSettingsPane] {
      ServerSettingsContainer.searchablePanes(navigator: nav, connections: list)
    }
    #expect(panes([conn]).contains(.archived) && !panes([conn]).contains(.members))
    await ServerSettingsContainer.loadSearchPanes(navigator: nav, connections: [conn, other])
    #expect(panes([conn]).contains(.members) && otherSrv.count("GET", "/v1/me") == otherReads)
    #expect(!panes([other]).contains(.members) && panes([]).isEmpty)
    srv.json("/v1/me", #"{"user_id":"ada","is_admin":false}"#)
    await ServerSettingsContainer.loadSearchPanes(navigator: nav, connections: [conn])
    #expect(!panes([conn]).contains(.members))
    srv.json("/v1/me", #"{"user_id":"ada","is_admin":true}"#)
    let store = try #require(conn.serverSettings())
    var web: [ServerSettingsPane] = []
    var signedOut = 0
    var opened: [String] = []
    let acts = ServerSettingsWiring(
      store: store, connection: conn, openSession: { opened.append($0) },
      openWebSettings: { web.append($0) }, signOut: { _ in signedOut += 1 }
    ).actions()
    await store.loadInfo()
    for pane in ServerSettingsPane.allCases { acts.load?(pane) }
    await eventually("panes") {
      store.mcpServices.value != nil && store.connections.value != nil
        && store.importHosts.value != nil && store.members.value != nil
        && store.policies.value != nil && store.policyRegistry.value != nil
        && store.sharing.value != nil && store.archived.value != nil
    }
    let shown = ServerSettingsAdapter.state(store, servers: [])
    #expect(shown.errorMessage == nil && shown.mcpServices.map(\.id) == ["docs", "empty", "bad"])
    #expect(shown.members.map(\.id) == ["bob@example.com"] && shown.policies.map(\.id) == ["p1"])
    #expect(shown.connections.first?.id == "github" && shown.importHosts.map(\.id) == ["h1"])
    #expect(shown.sharing?.mode == "on" && shown.archived.map(\.id) == ["conv_old"])
    let docs = try #require(shown.mcpServices.first { $0.id == "docs" })
    #expect(await acts.connectMCP?(docs, "secret") == true)
    #expect(srv.count("PUT", "\(Self.mcp)/docs/connection") == 1)
    for (svcID, exp) in [
      ("docs", "Tools: read, write"), ("empty", "Connected; no tools listed."),
      ("bad", "Test failed: "),
    ] {
      let svc = try #require(shown.mcpServices.first { $0.id == svcID })
      #expect(await acts.testMCP?(svc)?.hasPrefix(exp) == true)
    }
    acts.disconnectMCP?(docs)
    acts.openInBrowser?(.mcp)
    #expect(await acts.changePassword?("old-password", "new-password-1") == true)
    let signOut = try #require(acts.signOut)
    signOut()
    acts.openSession?("conv_old")
    #expect(srv.count("POST", "/auth/users/me/password") == 1 && web == [.mcp])
    #expect(signedOut == 1 && opened == ["conv_old"])
    let bob = try #require(shown.members.first)
    #expect(await acts.resetPassword?(bob) == "fresh")
    acts.removeMember?(bob)
    let inviteLink = await acts.invite?(true)
    #expect(inviteLink != nil && srv.count("POST", "/auth/invite") == 1)
    let entry = try #require(store.policyRegistry.value?.first)
    let addedOK = await acts.addPolicy?(entry, "New", [:])
    let added = try srv.posted(Self.pol).first
    let gone = PolicyTemplate(id: "gone", name: "Gone", detail: "", suggestedName: "", params: [])
    #expect(addedOK == true && added?["name"] as? String == "New")
    #expect(await acts.addPolicy?(gone, "x", [:]) == false)
    let polRow = try #require(shown.policies.first)
    acts.setPolicyEnabled?(polRow, false)
    await eventually("toggle") { srv.has("PATCH", "\(Self.pol)/p1") }
    let toggled = try srv.patched("\(Self.pol)/p1").first
    #expect(toggled?["enabled"] as? Bool == false)
    acts.deletePolicy?(polRow)
    acts.changeSharing?(.publicSharing(true))
    acts.unarchive?(["conv_old"])
    acts.loadMoreArchived?()
    acts.delete?(["conv_old"])
    await eventually("mutations") {
      srv.has("DELETE", "\(Self.mcp)/docs/connection") && srv.has("DELETE", Self.bob)
        && srv.has("DELETE", "\(Self.pol)/p1") && srv.has("PUT", "/v1/sharing")
        && srv.has("PATCH", Self.old) && srv.has("DELETE", Self.old)
    }
  }

  @Test func containerSidebarRequestsMultiServerAndSignOut() async throws {
    let srv = server()
    let (screen, nav, conn) = try await openPage(srv)
    defer { screen.close() }
    try await settle(screen, untilShowing: "Signed in as")
    #expect(!srv.has("GET", Self.mcp))
    func rowPoint(_ title: String) async throws -> CGPoint {
      func row() -> (NSTableView, Int)? {
        guard let list = screen.allViews.lazy.compactMap({ $0 as? NSTableView }).first else {
          return nil
        }
        return (0..<list.numberOfRows).first {
          list.rowView(atRow: $0, makeIfNecessary: false).map {
            (try? screen.shownText(under: $0).contains(title)) == true
          } ?? false
        }.map { (list, $0) }
      }
      await settle(screen, until: title) { row() != nil }
      let (list, idx) = try #require(row())
      let frame = list.convert(list.rect(ofRow: idx), to: screen.activeWindow.contentView)
      return CGPoint(x: frame.midX, y: frame.midY)
    }
    try screen.click(try await rowPoint(ServerSettingsPane.mcp.title))
    try await settle(screen, untilShowing: "Docs")
    let hidden = try !screen.shows("Signed in as")
    #expect(srv.has("GET", Self.mcp) && hidden)
    for (pane, path) in [
      (ServerSettingsPane.harnesses, "/v1/harnesses"), (.customAgents, "/v1/agents"),
    ] {
      await show(pane, nav: nav, screen: screen)
      await settle(screen, until: path) { srv.has("GET", path) }
    }
    await show(.account, nav: nav, screen: screen)
    #expect(nav.serverRequest == nil)
    try await settle(screen, untilShowing: "Signed in as", contains: true)
    SystemSideEffects.answer(alert: .alertSecondButtonReturn, for: screen.window)
    let signOut = try #require(
      screen.drawnViews.lazy.compactMap { $0 as? NSButton }.first {
        !$0.isHiddenOrHasHiddenAncestor && $0.isEnabled
          && [$0.accessibilityIdentifier(), $0.accessibilityLabel(), $0.title].contains("Sign Out…")
      })
    signOut.scrollToVisible(signOut.bounds)
    screen.settle(0.02)
    try screen.click(signOut)
    await settle(screen, until: "sign out", timeout: .seconds(15)) { !conn.isSignedIn }
    let otherSrv = server()
    let other = try await signedInStore(otherSrv, url: "http://127.0.0.1:7777")
    otherSrv.routeGet(["/v1/info": Self.info, "/v1/me": #"{"user_id":"ada","is_admin":false}"#])
    let (multiScreen, multiNav, multiConn) = try await openPage(server(), also: other)
    defer { multiScreen.close() }
    func hasMembers() -> Bool {
      ServerSettingsContainer.searchablePanes(navigator: multiNav, connections: [multiConn, other])
        .contains(.members)
    }
    await settle(multiScreen, until: "members", hasMembers)
    #expect(!otherSrv.has("GET", Self.mcp))
    await show(.mcp, url: "HTTP://127.0.0.1:7777/", nav: multiNav, screen: multiScreen)
    await settle(multiScreen, until: "other mcp") { otherSrv.has("GET", Self.mcp) }
    let foundURL = ServerSettingsContainer.searchServerURL(
      navigator: multiNav, connections: [multiConn, other])
    #expect(foundURL == other.connectedServer?.baseUrl && !hasMembers())
  }

  @Test func navigatorAndPhoneSettingsRouter() throws {
    typealias Nav = SettingsNavigator
    let nav = Nav()
    #expect(nav.tab == Nav.generalTab)
    nav.show(.server(url: "https://a.example.com", pane: .importSessions))
    let req = nav.takeServerRequest()
    #expect(nav.tab == Nav.serversTab && req?.url == "https://a.example.com")
    #expect(req?.pane == .importSessions && nav.takeServerRequest() == nil)
    nav.show(.tab(Nav.terminalTab))
    #expect(nav.tab == Nav.terminalTab && nav.serverRequest == nil)
    let cases: [(SettingsDestination, String?, String?, PhoneSettingsRoute.Page?)] = [
      (.tab(Nav.appearanceTab), localBase, localBase, .app(.appearance)),
      (.tab(Nav.notificationsTab), localBase, localBase, .app(.notifications)),
      (.tab(Nav.terminalTab), localBase, localBase, .app(.terminal)),
      (.tab(Nav.generalTab), localBase, localBase, nil),
      (.tab(Nav.serversTab), localBase, localBase, nil), (.tab("Phone"), localBase, localBase, nil),
      (
        .server(url: "https://b.example.com", pane: .importSessions), localBase,
        "https://b.example.com", .server(.importSessions)
      ),
      (.server(url: nil, pane: nil), localBase, localBase, nil),
      (.server(url: nil, pane: .git), nil, nil, .server(.git)),
    ]
    for (dest, scene, expURL, expPage) in cases {
      let route = PhoneSettingsRoute(dest, sceneServer: scene)
      #expect(route.serverURL == expURL && route.page == expPage)
    }
    let router = PhoneSettingsRouter()
    router.sceneServer = { localBase }
    let openAt = try #require(router.openAt)
    openAt(.server(url: nil, pane: .archived))
    #expect(router.isPresented && router.path.isEmpty)
    router.screenAppeared()
    router.screenAppeared()
    let taken = router.navigator.takeServerRequest()
    #expect(router.path == [.server(.archived)] && taken?.url == localBase && taken?.pane == nil)
    router.appearance.open?()
    #expect(router.isPresented && router.path == [.app(.appearance)])
    router.screen.open?()
    #expect(router.path.isEmpty)
    router.notifications.open?()
    let notifReq = router.navigator.takeServerRequest()
    #expect(router.path == [.app(.notifications)] && notifReq?.url == localBase)
  }
}
