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

@Suite("Inbox page", .serialized, .timeLimit(.minutes(1)))
struct InboxScreenTests {
  private static let refusal = "You have read-only access to this session."
  private static let resolvePath = "/v1/sessions/conv_a/elicitations/req/resolve"
  private static let pathU = "/v1/sessions/conv_u"
  private func openPage(_ conn: ConnectionStore) throws -> (Screen, Opened) {
    let opened = Opened()
    let adapter = InboxTriageAdapter(
      connection: conn, open: { opened.sessions.append($0) },
      openFile: { path, _, _ in opened.files.append(path) }, defaults: try scratchDefaults())
    UserDefaults.standard.removeObject(forKey: InboxFeedsPolling.seenCommentsKey(conn))
    return (openWin(adapter.makeView()), opened)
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
    srv.put("\(Self.pathU)/read-state", "{}", 204)
    return srv
  }
  private func serverPage(_ srv: AppServer) async throws -> (Screen, Opened, ConnectionStore) {
    let conn = try await signedInStore(srv, listLoaded: true)
    let (screen, opened) = try openPage(conn)
    return (screen, opened, conn)
  }
  private func rows(in screen: Screen) -> [NSButton] {
    screen.allViews.compactMap { $0 as? NSButton }.filter {
      !$0.isHiddenOrHasHiddenAncestor && $0.accessibilityIdentifier().hasPrefix("inbox-toggle-")
    }.sorted {
      $0.convert($0.bounds, to: screen.host).minY < $1.convert($1.bounds, to: screen.host).minY
    }
  }
  private func rowMenu(_ idx: Int, offering title: String, in screen: Screen) throws -> NSMenu {
    let btn = try #require(rows(in: screen).dropFirst(idx).first)
    let menu = try #require(try screen.contextMenu(of: btn))
    guard menuTitles(menu).contains(title) else { throw OffscreenWindowError.notFound(title) }
    return menu
  }
  private func openRequestSession(_ srv: AppServer, elicitation: String) async throws
    -> (ConnectionStore, ConversationStore)
  {
    srv.json(
      "/v1/sessions/conv_a",
      #"{"id":"conv_a","status":"idle","created_at":1,"permission_level":4,"pending_elicitations":[\#(elicitation)]}"#
    )
    srv.data("/v1/sessions/conv_a/items", [])
    srv.post(Self.resolvePath)
    let streams = FakeEventStreamTransport()
    let conn = try await signedInStore(srv, streams: streams)
    await wait { conn.sessionList.session("conv_a") != nil }
    let conv = try #require(conn.conversation("conv_a"))
    sendHeartbeat(to: await streams.waitForOpenedStream())
    await wait { conv.decisions.cards.map(\.id) == ["req"] }
    return (conn, conv)
  }

  @Test func demoOpenAnswerAndFormValidation() async throws {
    let sess = try await connectedDemo()
    let (demoScreen, opened) = try openPage(sess.connection)
    defer { demoScreen.close() }
    try await demoScreen.expectShows("Apply the sample design?")
    try demoScreen.choose("Open session", in: rowMenu(0, offering: "Open session", in: demoScreen))
    #expect(opened.sessions == ["demo-design"])
    let demoConv = try #require(sess.connection.conversations["demo-question"])
    await demoScreen.wait { !demoConv.decisions.pending.isEmpty }.pause()
    try demoScreen.click(try #require(rows(in: demoScreen).last))
    try await demoScreen.expectShows("Approvals first").clickText("Approvals first")
      .wait { demoConv.decisions.pending.isEmpty }
    let srv = threeSessionServer()
    let schema =
      #"{"elicitation_id":"req","params":{"mode":"form","message":"Name the change","requestedSchema":{"type":"object","required":["title"],"properties":{"title":{"type":"string","title":"Title","maxLength":5}}}}}"#
    let (conn, conv) = try await openRequestSession(srv, elicitation: schema)
    let (screen, _) = try openPage(conn)
    defer { screen.close() }
    try await screen.expectShows("Name the change")
    let rev: NSButton = try #require(
      screen.view { $0.accessibilityIdentifier().hasPrefix("inbox-decision-review-") })
    try screen.click(rev)
    let titleField: () -> NSTextField? = {
      screen.view(visible: false) { $0.isEditable && $0.placeholderString == "Title" }
    }
    let submit: () -> NSButton? = {
      screen.view { $0.accessibilityIdentifier() == "inbox-decision-form-submit-req" }
    }
    await screen.wait { titleField() != nil }
    let (fld, problem) = (try #require(titleField()), "Title allows at most 5 characters.")
    screen.activeWindow.makeFirstResponder(fld)
    try await screen.send("Too long").expectShows(problem)
    chk(submit()?.isEnabled == false, !srv.has("POST", Self.resolvePath))
    screen.activeWindow.makeFirstResponder(fld)
    fld.currentEditor()?.selectAll(nil)
    try await screen.send("Fix").waitHidden(problem).wait { submit()?.isEnabled == true }
    try screen.click(try #require(submit()))
    await screen.wait { srv.has("POST", Self.resolvePath) }
    let answers = try srv.posted(Self.resolvePath)
    chk(answers.count == 1, "\(answers)".contains("Fix"))
    let perms = PermissionOptions(
      allowAllEdits: false, allowAutoMode: false, permissionDirectories: [], rememberLabel: nil,
      plan: nil, command: nil, execPolicyAmendment: nil, persistModes: [], antigravity: nil,
      fileChanges: [])
    let card = DecisionCard(
      id: "req", carryingSessionId: "conv_a", targetSessionId: "conv_a", title: "Title",
      detail: "Run it", message: nil, toolInput: nil, kind: .approval, permissions: perms,
      phase: nil, policyName: nil, acceptsFeedback: false, answered: false)
    srv.err(Self.resolvePath, method: "POST", "no", 404)
    conv.decisions.replace([])
    conv.decisions.replace([card])
    await conv.decisions.resolve(card, with: .approve)
    if case .failed(let msg) = ConversationAdapter.decisionPhases(conv.decisions)["req"] {
      #expect(!msg.isEmpty)
    } else {
      Issue.record("missing failure")
    }
    srv.post(Self.resolvePath)
    let gate = srv.hold(Self.resolvePath, method: "POST")
    defer { gate.release() }
    conv.decisions.replace([])
    conv.decisions.replace([card])
    let approved = DecisionPhase.answered(summary: "Approved")
    func decisionRows() -> [InboxItem] {
      InboxTriageMapping.state(connection: conn, readRevisions: [:]).items.filter {
        $0.decision != nil
      }
    }
    let answer = Task { await conv.decisions.resolve(card, with: .approve) }
    await wait { gate.arrivals == 1 }
    chk(
      ConversationAdapter.decisionPhases(conv.decisions) == ["req": approved],
      ConversationAdapter.state(conv, summary: nil).pendingDecisions.isEmpty,
      decisionRows().map(\.phase) == [approved], decisionRows().first?.isUnresolved == false)
    gate.release()
    await answer.value
    chk(
      ConversationAdapter.decisionPhases(conv.decisions) == ["req": approved],
      decisionRows().map(\.phase) == [approved], srv.count("POST", Self.resolvePath) == 3)
    conv.decisions.replace([])
    chk(ConversationAdapter.decisionPhases(conv.decisions).isEmpty, decisionRows().isEmpty)
  }

  @Test func replyCommentOpenMarkReadAndBulkAdvisor() async throws {
    let srv = inboxServer()
    srv.err("\(Self.pathU)/events", method: "POST", "refused", 403)
    let (screen, opened, conn) = try await serverPage(srv)
    defer { screen.close() }
    try await screen.expectShows("Unread work · ", "All 24 tests pass.", "bob@x: Why is this here?")
    func focusReply() throws {
      let fld: NSTextField = try #require(
        screen.view(visible: false) { $0.placeholderString?.hasPrefix("Reply to") == true })
      screen.window.makeFirstResponder(fld)
    }
    func sendReply() throws {
      let btn: NSButton = try #require(
        screen.view { $0.accessibilityIdentifier().hasPrefix("inbox-send-") })
      try screen.click(btn)
    }
    try focusReply()
    try await screen.send("ship it").pause()
    try sendReply()
    try await screen.expectShows(Self.refusal)
    try focusReply()
    try await screen.send("ship it!").waitHidden(Self.refusal)
    srv.post("\(Self.pathU)/events", #"{"queued":false}"#, 202)
    try sendReply()
    try await screen.expectShows("Reply sent to Unread work")
    #expect("\(try srv.lastPost("\(Self.pathU)/events"))".contains("ship it!"))
    let commentRow = try #require(rows(in: screen).dropFirst(1).first)
    let cid = commentRow.accessibilityIdentifier().dropFirst("inbox-toggle-".count)
    try screen.click(commentRow)
    try await screen.pause().clickText("inbox-open-\(cid)").pause()
    try screen.choose("Mark as read", in: rowMenu(0, offering: "Mark as read", in: screen))
    await screen.wait { srv.has("PUT", "\(Self.pathU)/read-state") }
    let bulkSrv = inboxServer()
    let (bulkScreen, _, bulkConn) = try await serverPage(bulkSrv)
    defer { bulkScreen.close() }
    try await bulkScreen.expectShows("bob@x: Why is this here?")
    let items = InboxTriageMapping.state(connection: bulkConn, readRevisions: [:]).items
    let markBulk = try #require(
      InboxTriageAdapter(connection: bulkConn, open: { _ in }).actions.markAllRead)
    await markBulk(items.filter(\.canMarkInBulk), .all, false)
    let feedSrv = AppServer()
    let (itemID, advisor) = ("0123456789abcdef0123456789abcdef", "fedcba9876543210fedcba9876543210")
    let item =
      #"{"id":"\#(itemID)","user_id":"local","source_session_id":"s1","agent_id":"\#(advisor)","kind":"reminder","title":"Renew the certificate","body_md":"> It expires Friday","links":[],"actions":[{"label":"Renew","prompt":"Renew the certificate"}],"media":[],"primary_link":null,"topic":"t","dedupe_key":"v1:x","status":"unread","resolution":"none","feedback_text":null,"created_at":10,"resolved_at":null,"expires_at":null,"resolution_action":null}"#
    feedSrv.routeGet([
      "/v1/info":
        #"{"single_user":true,"accounts_enabled":false,"inbox_items_available":true,"inbox_mark_all_read":true,"proactive_agent_available":true}"#,
      "/v1/proactive-agent/settings":
        #"{"workspace_enabled":true,"user_enabled":true,"enabled":true,"can_manage_workspace":true,"agent_id":"\#(advisor)"}"#,
      "/v1/inbox/items": #"{"data":[\#(item)],"next_cursor":null,"unread_count":20}"#,
      "/v1/inbox/items/mark-read":
        #"{"marked_ids":["\#(itemID)"],"next_cursor":null,"unread_count":19}"#,
    ])
    let feedConn = try await signedInStore(feedSrv)
    let pages = try #require(feedConn.pages)
    await pages.refreshInboxFeeds()
    let targets = InboxFeedsMapping.items(feedConn).filter { $0.suggestion?.isAdvisor == true }
    let markFeed = try #require(
      InboxTriageAdapter(connection: feedConn, open: { _ in }).actions.markAllRead)
    await markFeed(targets, .advisor, true)
    let posted = try feedSrv.posted("/v1/inbox/items/mark-read")
    chk(
      opened.files == ["a.rs"], opened.sessions == ["conv_c"],
      conn.pages?.seenCommentIDs.contains("c1") == true,
      bulkSrv.has("PUT", "\(Self.pathU)/read-state"),
      bulkConn.pages?.seenCommentIDs.contains("c1") == true, targets.count == 1, posted.count == 1,
      posted.first?["agent_id"] as? String == advisor, pages.feeds.unreadCount == 19,
      pages.feeds.items.first?.isUnread == false)
  }
}

@Suite("Automations page", .serialized, .timeLimit(.minutes(1)))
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
  private func page(_ srv: AppServer) async throws -> (Screen, Opened) {
    let conn = try await signedInStore(srv)
    srv.info(#""automations_enabled":true,"features":{"automations_v2":true}"#)
    _ = await conn.pages?.loadOffered()
    let (opened, defs) = (Opened(), try scratchDefaults())
    let key = AutomationsIntroPresenter.seenKey(
      baseURL: conn.connectedServer?.baseUrl, userID: conn.connectedServer?.userId)
    defs.set(true, forKey: try #require(key))
    let adapter = AutomationsAdapter(
      connection: conn, open: { opened.sessions.append($0) }, defaults: defs)
    let screen = openWin(adapter.makeView(), 900, 1100)
    try await screen.expectShows("Standup").wait { conn.pages?.automationCatalog.value != nil }
    return (screen, opened)
  }

  @Test func createEditMenuActionsAndDetail() async throws {
    let srv = server()
    srv.err(Self.tasks, method: "POST", "bad schedule", 400)
    let runs =
      #"{"runs":[{"id":"r1","scheduled_task_id":"t1","status":"succeeded","scheduled_at":50,"fired_at":50,"finished_at":152,"conversation_id":"c2"},{"id":"r2","scheduled_task_id":"t1","status":"failed","scheduled_at":10,"error_code":"no_online_host"}]}"#
    srv.routeAll([
      ("\(Self.taskOne)/pause", "POST", Self.task), (Self.taskOne, "PATCH", Self.task),
      (Self.taskOne, "DELETE", #"{"deleted":true,"id":"t1"}"#), ("\(Self.taskOne)/runs", nil, runs),
    ])
    srv.post("\(Self.taskOne)/run", #"{"triggered":true,"id":"t1"}"#, 202)
    let (screen, opened) = try await page(srv)
    defer { screen.close() }
    try await screen.tapCtrl(1).expectShows(Self.editorMarker)
    for (holder, text) in [
      ("Name your automation", "Report"), ("What should the agent do each run?", "Do it"),
    ] {
      let fld: NSTextField = try #require(
        screen.view(visible: false) { $0.placeholderString == holder })
      try screen.click(fld)
      try screen.send(text)
    }
    screen.settle(0.05)
    try screen.click(try screen.lastControl())
    try await screen.expectShows("bad schedule").check(Self.editorMarker)
    srv.post(Self.tasks, Self.task, 201)
    try screen.click(try screen.lastControl())
    await screen.wait { srv.count("POST", Self.tasks) == 2 }.waitHidden(Self.editorMarker)
    let body = try srv.lastPost(Self.tasks)
    chk(
      body["name"] as? String == "Report", body["prompt"] as? String == "Do it",
      body["host_id"] as? String == "mac", body["agent_id"] as? String == "ag_claude")
    try screen.click(CGPoint(x: 300, y: try screen.lastControl().y))
    try await screen.expectShows("1m 42s")
      .check("Host \u{00B7} None of your hosts was online.").check("Cost limit per run", false)
      .tapCtrl(5).expectShows("Cost limit per run").tapCtrl(6)
      .wait { opened.sessions == ["c2"] }.tapCtrl(0).expectShows("Your automations")
      .pick("Edit", at: try screen.lastControl()).expectShows("Save changes")
      .tapCtrl(screen.controlFrames.count - 1).wait { srv.has("PATCH", Self.taskOne) }
      .waitHidden("Save changes")
    #expect(try srv.lastPatch(Self.taskOne)["name"] as? String == "Standup")
    for (title, method, path, count) in [
      ("Pause", "PATCH", Self.taskOne, 2), ("Run now", "POST", "\(Self.taskOne)/run", 1),
      ("Delete", "DELETE", Self.taskOne, 1),
    ] {
      try await screen.pick(title, at: try screen.lastControl())
        .wait { srv.count(method, path) >= count }.pause(.milliseconds(80))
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
    func ctx(_ draft: AutomationDraftState, saved: Automation? = nil, err: String? = nil)
      -> AutomationEditorContext
    {
      AutomationEditorMapping.context(
        pages: pages, inputs: .init(draft: draft, saved: saved, sessionLink: "", saveError: err))
    }
    let first = ctx(state, err: "Nope")
    state.agentID = "ag_codex"
    let editing = ctx(state, saved: saved)
    var sandbox = AutomationDraftState(agentID: "ag_claude")
    sandbox.runsInSandbox = true
    await AutomationModelSource.of(sandbox, pages: pages)?.load(pages)
    let read = try #require(srv.requests("GET", Self.preview).first)
    sandbox.model = "gw-fast"
    let ready = ctx(sandbox)
    let sendsOverrides = AutomationEditorMapping.sendsOverrides(pages: pages, draft: sandbox)
    (sandbox.agentID, sandbox.model) = ("ag_codex", "")
    await AutomationModelSource.of(sandbox, pages: pages)?.load(pages)
    let unsup = ctx(sandbox)
    chk(
      first.sandboxLabel == "New Sandbox", first.hosts.map(\.id) == ["mac", "box"],
      first.supportsProjects, first.anchoredScheduling, first.error == "Nope",
      first.overrides?.models.map(\.name) == ["Listed"], !first.hasContinuingSession,
      editing.isEditing, editing.overrides?.takesModel == true,
      editing.overrides?.permissionModes.isEmpty == true,
      editing.agentNote == "Future runs use Codex; past runs keep the agent they ran with",
      URLComponents(string: read.url)?.queryItems?.first?.value == "ag_claude",
      ready.overrides?.models.map(\.name) == ["Gateway Fast"], ready.blocker == nil,
      ready.overrides?.efforts.map(\.id) == ["low", "high"], sendsOverrides,
      unsup.blocker == "No gateway route serves Codex.", unsup.overrides?.catalogMessage == nil)
    let wtSrv = newSessionServer(offline: ["box"])
    wtSrv.data("/v1/hosts/mac/worktrees", [#"{"path":"/work","branch":"main","is_main":true}"#])
    wtSrv.data("/v1/hosts/box/worktrees", [])
    let wtConn = try await signedInStore(wtSrv)
    let wtPages = try #require(wtConn.pages)
    await wtPages.loadAutomationCatalog()
    func wtCheck(_ host: String, _ path: String, sandbox: Bool = false) async
      -> AutomationWorktreeCheck
    {
      var item = AutomationDraftState(name: "Nightly", agentID: "ag_claude")
      (item.hostID, item.workspace, item.runsInSandbox) = (host, path, sandbox)
      return await AutomationsMapping.worktreeCheck(
        AutomationsMapping.worktreeQuery(item, pages: wtPages), creation: wtConn.creation())
    }
    var emptyPath = AutomationDraftState(name: "Nightly", agentID: "ag_claude")
    emptyPath.hostID = "mac"
    #expect(AutomationsMapping.worktreeQuery(emptyPath, pages: wtPages) == nil)
    for (host, path, sand, exp) in [
      ("mac", "/work", false, AutomationWorktreeCheck.repository),
      ("box", "/work", false, .hostOffline), ("mac", "/work", true, .notRepository),
    ] { #expect(await wtCheck(host, path, sandbox: sand) == exp) }
    wtSrv.data("/v1/hosts/mac/worktrees", [])
    #expect(await wtCheck("mac", "/notes") == .notRepository)
  }
}

@Suite("Server settings", .serialized, .timeLimit(.minutes(1)))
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
        #"{"object":"list","data":[{"handler":"a.b","kind":"factory","name":"Ask","description":"Asks","params_schema":{"type":"object","properties":{}}}],"has_more":false}"#,
      Self.mcp:
        #"{"data":[{"id":"docs","title":"Docs","auth":"bearer","connected":false},{"id":"empty","title":"Empty","auth":"bearer","connected":true},{"id":"bad","title":"Bad","auth":"bearer","connected":true}],"has_more":false}"#,
      "/v1/connections/github/status": #"{"enabled":true,"connected":true,"login":"octocat"}"#,
      "/v1/hosts": #"{"hosts":[{"host_id":"h1","name":"Mac","status":"online"}]}"#,
      "/v1/harnesses": #"{"data":[{"id":"claude-native","label":"Claude"}]}"#,
      "/v1/agents": #"{"data":[],"has_more":false}"#,
      "/v1/sessions": #"{"object":"list","data":[\#(row)],"has_more":false}"#,
      Self.old: row, "/v1/sharing": share,
      Self.pol:
        #"{"object":"list","data":[{"id":"p1","name":"Ask","handler":"a.b","enabled":true}],"has_more":false}"#,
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
    srv.err("\(Self.mcp)/bad/test", method: "POST", "no", 500)
    return srv
  }
  private func openPage(_ srv: AppServer, also other: ConnectionStore? = nil) async throws
    -> (Screen, SettingsNavigator, ConnectionStore)
  {
    let conn = try await signedInStore(srv)
    srv.routeGet(["/v1/info": Self.info, "/v1/me": #"{"user_id":"ada","is_admin":true}"#])
    let nav = SettingsNavigator()
    let cont = ServerSettingsContainer(
      connections: { [conn] + (other.map { [$0] } ?? []) },
      opener: ExternalURLOpener { _ in true }, navigator: nav, openSession: { _, _ in })
    let screen = openWin(cont.makeView())
    await screen.pause(.milliseconds(100))
    return (screen, nav, conn)
  }
  private func show(
    _ pane: ServerSettingsPane, url: String? = nil, nav: SettingsNavigator, screen: Screen
  ) async {
    nav.show(.server(url: url, pane: pane))
    await screen.pause(.milliseconds(150))
  }

  @Test func coldSearchAndAllPanesWiring() async throws {
    let srv = server()
    srv.post(
      "/auth/invite",
      #"{"token":"tok","register_url":"http://x/register?invite=tok","expires_at":1700000000,"is_admin":true}"#
    )
    let (conn, otherSrv) = (try await signedInStore(srv), server())
    let other = try await signedInStore(otherSrv)
    srv.routeGet(["/v1/info": Self.info, "/v1/me": #"{"user_id":"ada","is_admin":true}"#])
    let (otherReads, nav) = (otherSrv.count("GET", "/v1/me"), SettingsNavigator())
    func panes(_ list: [ConnectionStore]) -> [ServerSettingsPane] {
      ServerSettingsContainer.searchablePanes(navigator: nav, connections: list)
    }
    chk(panes([conn]).contains(.archived), !panes([conn]).contains(.members))
    await ServerSettingsContainer.loadSearchPanes(navigator: nav, connections: [conn, other])
    chk(
      panes([conn]).contains(.members), otherSrv.count("GET", "/v1/me") == otherReads,
      !panes([other]).contains(.members), panes([]).isEmpty)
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
    await wait {
      store.mcpServices.value != nil && store.connections.value != nil
        && store.importHosts.value != nil && store.members.value != nil
        && store.policies.value != nil && store.policyRegistry.value != nil
        && store.sharing.value != nil && store.archived.value != nil
    }
    let shown = ServerSettingsAdapter.state(store, servers: [])
    let docs = try #require(shown.mcpServices.first { $0.id == "docs" })
    #expect(await acts.connectMCP?(docs, "secret") == true)
    for (svcID, exp) in [
      ("docs", "Tools: read, write"), ("empty", "Connected; no tools listed."),
      ("bad", "Test failed: "),
    ] {
      let svc = try #require(shown.mcpServices.first { $0.id == svcID })
      #expect(await acts.testMCP?(svc)?.hasPrefix(exp) == true)
    }
    acts.disconnectMCP?(docs)
    acts.openInBrowser?(.mcp)
    let pwOK = await acts.changePassword?("old-password", "new-password-1")
    let signOut = try #require(acts.signOut)
    signOut()
    acts.openSession?("conv_old")
    let bob = try #require(shown.members.first)
    let resetPW = await acts.resetPassword?(bob)
    acts.removeMember?(bob)
    let inviteLink = await acts.invite?(true)
    let entry = try #require(store.policyRegistry.value?.first)
    let addedOK = await acts.addPolicy?(entry, "New", [:])
    let added = try srv.lastPost(Self.pol)
    let gone = PolicyTemplate(id: "gone", name: "Gone", detail: "", suggestedName: "", params: [])
    let goneOK = await acts.addPolicy?(gone, "x", [:])
    let polRow = try #require(shown.policies.first)
    acts.setPolicyEnabled?(polRow, false)
    await wait { srv.has("PATCH", "\(Self.pol)/p1") }
    let toggled = try srv.lastPatch("\(Self.pol)/p1")
    acts.deletePolicy?(polRow)
    acts.changeSharing?(.publicSharing(true))
    acts.unarchive?(["conv_old"])
    acts.loadMoreArchived?()
    acts.delete?(["conv_old"])
    await wait {
      srv.has("DELETE", "\(Self.mcp)/docs/connection") && srv.has("DELETE", Self.bob)
        && srv.has("DELETE", "\(Self.pol)/p1") && srv.has("PUT", "/v1/sharing")
        && srv.has("PATCH", Self.old) && srv.has("DELETE", Self.old)
    }
    chk(
      shown.errorMessage == nil, shown.mcpServices.map(\.id) == ["docs", "empty", "bad"],
      shown.members.map(\.id) == ["bob@example.com"], shown.policies.map(\.id) == ["p1"],
      shown.connections.first?.id == "github", shown.importHosts.map(\.id) == ["h1"],
      shown.sharing?.mode == "on", shown.archived.map(\.id) == ["conv_old"],
      srv.count("PUT", "\(Self.mcp)/docs/connection") == 1, pwOK == true,
      srv.count("POST", "/auth/users/me/password") == 1, web == [.mcp], signedOut == 1,
      opened == ["conv_old"], resetPW == "fresh", inviteLink != nil,
      srv.count("POST", "/auth/invite") == 1, addedOK == true, added["name"] as? String == "New",
      goneOK == false, toggled["enabled"] as? Bool == false)
  }

  @Test func containerSidebarRequestsMultiServerAndSignOut() async throws {
    let srv = server()
    let (screen, nav, conn) = try await openPage(srv)
    defer { screen.close() }
    try await screen.expectShows("Signed in as")
    #expect(!srv.has("GET", Self.mcp))
    func rowPoint(_ title: String) async throws -> CGPoint {
      func row() -> (NSTableView, Int)? {
        guard let list: NSTableView = screen.view(visible: false) else { return nil }
        return (0..<list.numberOfRows).first {
          list.rowView(atRow: $0, makeIfNecessary: false).map {
            (try? screen.shownText(under: $0).contains(title)) == true
          } ?? false
        }.map { (list, $0) }
      }
      await screen.wait(title) { row() != nil }
      let (list, idx) = try #require(row())
      let frame = list.convert(list.rect(ofRow: idx), to: screen.activeWindow.contentView)
      return CGPoint(x: frame.midX, y: frame.midY)
    }
    try screen.click(try await rowPoint(ServerSettingsPane.mcp.title))
    try await screen.expectShows("Docs").check("Signed in as", false)
    #expect(srv.has("GET", Self.mcp))
    for (pane, path) in [
      (ServerSettingsPane.harnesses, "/v1/harnesses"), (.customAgents, "/v1/agents"),
    ] {
      await show(pane, nav: nav, screen: screen)
      await screen.wait { srv.has("GET", path) }
    }
    await show(.account, nav: nav, screen: screen)
    #expect(nav.serverRequest == nil)
    try await screen.expectShows("Signed in as")
    SystemSideEffects.answer(alert: .alertSecondButtonReturn, for: screen.window)
    let signOut = try #require(
      screen.drawnViews.lazy.compactMap { $0 as? NSButton }.first {
        !$0.isHiddenOrHasHiddenAncestor && $0.isEnabled
          && [$0.accessibilityIdentifier(), $0.accessibilityLabel(), $0.title].contains("Sign Out…")
      })
    signOut.scrollToVisible(signOut.bounds)
    screen.settle(0.02)
    try screen.click(signOut)
    await screen.wait("sign out", timeout: .seconds(15)) { !conn.isSignedIn }
    let otherSrv = server()
    let other = try await signedInStore(otherSrv, url: "http://127.0.0.1:7777")
    otherSrv.routeGet(["/v1/info": Self.info, "/v1/me": #"{"user_id":"ada","is_admin":false}"#])
    let (multiScreen, multiNav, multiConn) = try await openPage(server(), also: other)
    defer { multiScreen.close() }
    func hasMembers() -> Bool {
      ServerSettingsContainer.searchablePanes(navigator: multiNav, connections: [multiConn, other])
        .contains(.members)
    }
    await multiScreen.wait("members", hasMembers)
    #expect(!otherSrv.has("GET", Self.mcp))
    await show(.mcp, url: "HTTP://127.0.0.1:7777/", nav: multiNav, screen: multiScreen)
    await multiScreen.wait { otherSrv.has("GET", Self.mcp) }
    let foundURL = ServerSettingsContainer.searchServerURL(
      navigator: multiNav, connections: [multiConn, other])
    chk(foundURL == other.connectedServer?.baseUrl, !hasMembers())
  }

  @Test func navigatorAndPhoneSettingsRouter() throws {
    typealias Nav = SettingsNavigator
    let nav = Nav()
    let req = run(nav) { $0.show(.server(url: "https://a.example.com", pane: .importSessions)) }
      .takeServerRequest()
    chk(
      Nav().tab == Nav.generalTab, nav.tab == Nav.serversTab, req?.url == "https://a.example.com",
      req?.pane == .importSessions, nav.takeServerRequest() == nil,
      run(nav) { $0.show(.tab(Nav.terminalTab)) }.tab == Nav.terminalTab,
      nav.serverRequest == nil)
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
      chk(route.serverURL == expURL, route.page == expPage)
    }
    let router = PhoneSettingsRouter()
    router.sceneServer = { localBase }
    let openAt = try #require(router.openAt)
    openAt(.server(url: nil, pane: .archived))
    chk(router.isPresented, router.path.isEmpty)
    for _ in 0..<2 { router.screenAppeared() }
    let taken = router.navigator.takeServerRequest()
    chk(
      router.path == [.server(.archived)], taken?.url == localBase, taken?.pane == nil,
      run(router) { $0.appearance.open?() }.isPresented, router.path == [.app(.appearance)],
      run(router) { $0.screen.open?() }.path.isEmpty,
      run(router) { $0.notifications.open?() }.path == [.app(.notifications)],
      router.navigator.takeServerRequest()?.url == localBase)
  }
}
