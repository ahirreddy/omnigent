import AppKit
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentTestSupport
import OmnigentViewTesting
import OmnigentViewTextReading
import Testing
import UniformTypeIdentifiers

@testable import OmnigentAppUI
@testable import OmnigentStores
@testable import OmnigentUIComponents

nonisolated private final class AutoHydratingStreams: EventStreamTransport, Sendable {
  func openStream(request: HttpRequest, sink: ByteSink) throws(TransportError) -> any StreamHandle {
    sink.response(status: 200, headers: [.init(name: "Content-Type", value: "text/event-stream")])
    sink.chunk(bytes: TestJSON.sse("session.heartbeat", #"{"type":"session.heartbeat"}"#))
    return FakeStreamHandle()
  }
}

@Suite("Connected window", .serialized, .timeLimit(.minutes(1))) struct ConnectedAppTests {
  private func openWindow(
    _ sess: ServerSession, _ sel: WindowSelection, ctx: TabWindowContext = .init()
  ) -> Screen {
    openWin(
      ServerRootView(
        session: sess, selection: sel.binding, openInNewWindow: nil, tabContext: ctx,
        serverSwitching: nil
      ).makeView(), 1200, 800)
  }
  private func connectedAppServer() -> ScriptedServer {
    let srv = newSessionServer()
    let approval =
      #"{"elicitation_id":"dec_design","method":"elicitation/create","params":{"mode":"form","message":"Apply the sample design?\n\nUse the simpler session list.","requestedSchema":{}}}"#
    let designOpen = TestJSON.session(
      "conv_design",
      #""title":"Native mobile design","updated_at":30,"host_id":"mac","workspace":"/work/design","pending_elicitations_count":1,"pending_elicitations":[\#(approval)]"#
    )
    let designResolved = TestJSON.session(
      "conv_design",
      #""title":"Native mobile design","updated_at":30,"host_id":"mac","workspace":"/work/design","pending_elicitations_count":0,"pending_elicitations":[]"#
    )
    let question = TestJSON.session(
      "conv_question",
      #""title":"Choose the first release","updated_at":20,"host_id":"mac","workspace":"/work/question""#
    )
    let notes =
      #"{"id":"conv_notes","title":"Project notes","status":"idle","created_at":1,"updated_at":10,"host_id":"mac","workspace":"/work/notes","permission_level":1}"#
    srv.list("/v1/sessions", [designOpen, question, notes])
    srv.json("/v1/sessions/conv_design", designOpen)
    srv.json("/v1/sessions/conv_question", question)
    srv.json("/v1/sessions/conv_notes", notes)
    srv.list("/v1/sessions/conv_design/items", [])
    srv.list("/v1/sessions/conv_question/items", [])
    srv.list(
      "/v1/sessions/conv_notes/items",
      [
        #"{"id":"notes_1","type":"message","role":"assistant","status":"completed","content":[{"type":"output_text","text":"This shared session is read-only."}],"created_at":10}"#
      ])
    srv.fail(
      "/v1/sessions/conv_design/events", method: "POST", status: 409,
      detail: "Respond to the pending request before sending a message.")
    srv.route("/v1/sessions/conv_design/elicitations/dec_design/resolve", "POST") { _ in
      srv.json("/v1/sessions/conv_design", designResolved)
      srv.route("/v1/sessions/conv_design/events", "POST") { _ in
        srv.list(
          "/v1/sessions/conv_design/items",
          [
            #"{"id":"msg_ship","type":"message","role":"user","status":"completed","content":[{"type":"input_text","text":"ship it"}],"created_at":31}"#
          ])
        return .json(#"{"queued":true,"item_id":"msg_ship"}"#)
      }
      return .json("{}")
    }
    return srv
  }
  @Test func navigationPagesBannersPendingRequestSplitAndApproval() async throws {
    let (sess, sel) = (
      try await signedInSession(connectedAppServer(), streams: AutoHydratingStreams()),
      WindowSelection()
    )
    let (screen, tabs) = (openWindow(sess, sel), sess.tabs)
    defer { screen.close() }
    try await screen.expectShows(
      "Native mobile design", "Project notes", "Local Omnigent", "What should we build?")
    chk(sel.page == .newSession)
    let rows = screen.allViews.filter { String(describing: type(of: $0)) == "ListTableRowView" }
    try screen.click(try req(rows.last))
    await screen.wait {
      sel.page == .session("conv_notes") && sess.connection.conversations["conv_notes"] != nil
    }
    try await screen.expectShows("This shared session is read-only.")
    tabs.open(.newTab)
    await screen.wait { tabs.current?.tabs.count == 2 }
    let chosen = tabs.current?.selectedID
    for page in [Dest.session("conv_question"), .session("conv_notes")] {
      sel.page = page
      await screen.wait { tabs.page == page }
    }
    chk(
      tabs.current?.tabs.count == 2, tabs.current?.selectedID == chosen,
      sess.openSessionIDs.contains("conv_notes"))
    sel.page = .newSession
    try await screen.expectShows("What should we build?")
    sess.connection.issues.append(
      CoreIssue(id: 1, scope: .connection, error: .InvalidState(message: "The disk is on fire")))
    try await screen.expectShows("The disk is on fire")
    sess.connection.dismissIssues()
    await screen.wait("hide") { (try? screen.shows("The disk is on fire")) == false }
    try chk(screen.shows("What should we build?"))
    for (page, heading) in [
      (Dest.inbox, "Inbox Unavailable"), (.canvas, "Canvas Unavailable"),
      (.automations, "Automations Unavailable"), (.usage, "Usage Unavailable"),
    ] {
      sel.page = page
      try await screen.expectShows(heading)
      chk(tabs.page == page, tabs.current == nil)
    }
    sel.page = .session("conv_design")
    try await screen.expectShows("Apply the sample design?", "1 request needs you")
    let conv = try req(sess.connection.conversations["conv_design"])
    await screen.wait { (screen.window.firstResponder as? NSTextView)?.isEditable == true }
    try screen.type("ship it")
    await screen.wait { conv.composer.text == "ship it" }
    try screen.press(keyCode: 36, characters: "\r")
    try await screen.expectShows("Respond to the pending request before sending a message.")
    let store = try req(tabs.current)
    let inbox = store.open(.inbox).id
    store.show(inbox, in: .trailing)
    try await screen.expectShows("Inbox")
    chk(conv.decisions.cards.count == 1, conv.composer.text == "ship it", store.splitState != nil)
    store.close(inbox)
    await screen.wait { store.splitState == nil }
    let keyDown = try TestEvents.key(
      characters: "\r", keyCode: 36, modifiers: .command, window: screen.activeWindow)
    #expect(screen.activeWindow.performKeyEquivalent(with: keyDown))
    await screen.wait { conv.decisions.cards.isEmpty }
    conv.composer.text = ""
    try screen.type("ship it")
    await screen.wait { conv.composer.text == "ship it" }
    try screen.press(keyCode: 36, characters: "\r")
    await screen.wait { conv.composer.text.isEmpty }
    try await screen.expectShows("ship it")
    tabs.removeSessions(["conv_design", "conv_notes", "conv_question"])
    await screen.wait { sel.page == .newSession }
    try await screen.expectShows("What should we build?")
    chk(tabs.groups["conv_design"] == nil)
  }
  @Test func windowRestorationRenderTallyAndSessionGrids() async throws {
    try await withTempDir("connected-restore") { folder in
      let (winID, sid) = (UUID(), "conv_a")
      let mkCtx = {
        TabWindowContext(
          window: winID, persistence: TabPersistence(directory: folder, debounce: .milliseconds(1)))
      }
      do {
        let (sess, sel) = (
          try await signedInSession(threeSessionServer()), WindowSelection(.session(sid))
        )
        let screen = openWindow(sess, sel, ctx: mkCtx())
        defer { screen.close() }
        await screen.wait { sess.tabs.current != nil }
        sess.tabs.open(.newTab)
        let srv = try req(sess.connection.connectedServer)
        await screen.wait {
          TabPersistence(directory: folder).claim(
            window: winID, server: srv.baseUrl, viewerID: srv.userId) == .session(sid)
        }
      }
      let (sess, sel) = (try await signedInSession(threeSessionServer()), WindowSelection())
      let screen = openWindow(sess, sel, ctx: mkCtx())
      defer { screen.close() }
      await screen.wait { sel.page == .session(sid) }
      #expect(sess.tabs.current?.tabs.map(\.content) == [chat(sid), .newTab])
    }
    #if DEBUG
      let sess = try await signedInSession(threeSessionServer())
      let screen = openWindow(sess, WindowSelection(.session("conv_a")))
      defer { screen.close() }
      await screen.pause(.milliseconds(200))
      let grp = sess.tabs.group("conv_a")
      let cid = try req(grp.tabs.first).id
      grp.open(.sideChatSession(parentID: "conv_a", childID: "conv_b"))
      await screen.wait { sess.connection.conversations["conv_b"] != nil }.pause(.milliseconds(300))
      let renders = RenderTally.recording {
        grp.select(cid)
        screen.settle(0)
      }
      chk(grp.selectedID == cid, renders["screen", default: 0] <= 1)
    #endif
    let defs = try scratchDefaults()
    let mkGroups: (String?) -> Groups = { acct in
      applying(Groups()) {
        $0.gridLibrary = SessionGridLibrary(defaults: defs)
        if let acct { $0.useGrids(account: acct) }
      }
    }
    let tabs = mkGroups(nil)
    tabs.show(.session("a"))
    tabs.gridSplit("b", beside: "a", edge: .right)
    #expect(tabs.savedGrids.isEmpty)
    tabs.useGrids(account: "v1")
    tabs.setViewMode(.terminal, for: "a")
    tabs.gridSplit("b", beside: "a", edge: .right)
    let id = try req(tabs.currentGrid?.id)
    tabs.focusGridCell("a")
    tabs.focusGridCell("b")
    tabs.renameGrid(id, to: "  Investigation  ")
    let rest = mkGroups("v2")
    let v2Empty = rest.savedGrids.isEmpty
    rest.useGrids(account: "v1")
    rest.show(.grid(id))
    let restName = rest.currentGrid?.name
    rest.stepGridCell(1)
    tabs.focusGridCell("a")
    chk(
      tabs.currentGrid?.sessions == ["a", "b"], v2Empty,
      restName == "Investigation", rest.viewMode("a") == .terminal, rest.currentSessionID == "b")
    tabs.useGrids(account: "v3")
    tabs.show(.session("a"))
    for (sid, ref, edge) in [("b", "a", TabPaneEdge.left), ("c", "a", .above), ("d", "c", .below)] {
      tabs.gridSplit(sid, beside: ref, edge: edge)
    }
    tabs.moveGridCell("a", beside: "b", edge: nil)
    let swapped = tabs.currentGrid?.sessions
    tabs.focusGridCell("d")
    tabs.removeSessions(["d"])
    let afterDel = tabs.currentSessionID
    tabs.removeGridCell("c")
    tabs.moveGridCell("a", beside: "b", edge: .below)
    let rowTree = PaneLayout.split(axis: .rows, ratio: 0.5, first: .pane("b"), second: .pane("a"))
    let finalLayout = tabs.currentGrid?.layout
    tabs.removeGridCell("b")
    chk(
      swapped == ["a", "c", "d", "b"], afterDel == "c", finalLayout == rowTree,
      tabs.page == .session("a"), tabs.savedGrids.isEmpty)
  }
}

@Suite("New session screen", .serialized, .timeLimit(.minutes(1))) struct NewSessionScreenTests {
  private static let newRow =
    #"{"id":"conv_new","status":"idle","created_at":1,"agent_id":"ag_claude","host_id":"mac","permission_level":4}"#
  private func isolatedForm() throws -> NewSessionForm {
    try applying(NewSessionForm()) { $0.preferences = try scratchDefaults() }
  }
  @Test func defaultsMenusErrorsAndOfflineHosts() async throws {
    let srv = applying(newSessionServer()) {
      $0.list(
        "/v1/sessions", [sessionRow("conv_a", host: "mac", workspace: "/work/recent", updatedAt: 5)]
      )
      $0.json("/v1/sessions/conv_new", Self.newRow)
      $0.post("/v1/sessions/conv_new/events", #"{"queued":false}"#, 202)
    }
    SystemSideEffects.reset()
    let (conn, opened, form) = (
      try await signedInStore(srv, listLoaded: true), Opened(), try isolatedForm()
    )
    let screen = openWin(
      NewSessionContainer(connection: conn, form: form) { opened.sessions.append($0) }.makeView(),
      900, 700)
    defer { screen.close() }
    func send(_ cnt: Int) async throws -> [String: Any] {
      let editor: NSTextView = try req(screen.view(visible: false) { $0.isEditable })
      try screen.click(editor)
      if editor.string.isEmpty { try screen.type("hello") }
      try screen.press(keyCode: 36, characters: "\r")
      await screen.wait { srv.hits("/v1/sessions", "POST") == cnt }
      return try srv.lastBody("POST", "/v1/sessions")
    }
    try await screen.wait {
      srv.has("GET", "/v1/hosts/mac/filesystem") && !form.folder.isEmpty
        && (screen.window.firstResponder as? NSTextView)?.isEditable == true
    }.expectShows("mac", "recent")
    let first = try await send(1)
    await screen.wait { opened.sessions == ["conv_new"] }
    try await screen.pick("Full access", from: "composer-approval-mode")
      .pick("Codex", from: "composer-configuration")
      .wait { (try? screen.center(of: "composer-model-menu")) != nil }
      .pick("codex-native-fast", from: "composer-model-menu").pause()
    let second = try await send(2)
    await screen.wait { opened.sessions.count == 2 }
    let hostsBefore = srv.hits("/v1/hosts", "GET")
    try await screen.pick("Connect new host\u{2026}", from: "composer-host")
      .expectShows("Run this on the machine the agents should work on:")
    try screen.click(try screen.center(of: "Done", idOnly: false))
    await screen.wait { srv.hits("/v1/hosts", "GET") > hostsBefore }
    opened.sessions = []
    srv.fail("/v1/sessions", method: "POST", status: 422, detail: "folder is not allowed")
    _ = try await send(3)
    try await screen.expectShows("folder is not allowed")
    srv.post("/v1/sessions", Self.newRow, 201)
    srv.fail("/v1/sessions/conv_new/events", method: "POST", status: 422, detail: "nope")
    _ = try await send(4)
    try await screen.expectShows("Message not sent")
    try screen.click(try screen.center(of: "composer-delivery-error-dismiss", idOnly: false))
    await screen.wait { opened.sessions == ["conv_new"] }
    let offline = newSessionServer(offline: ["mac", "box"])
    let offConn = try await signedInStore(offline)
    let offForm = try isolatedForm()
    let offScreen = openWin(
      NewSessionContainer(connection: offConn, form: offForm) { _ in }.makeView(), 900, 700)
    defer { offScreen.close() }
    await offScreen.wait { (offScreen.window.firstResponder as? NSTextView)?.isEditable == true }
    try offScreen.type("hello")
    try offScreen.press(keyCode: 36, characters: "\r")
    try await Task.sleep(for: .milliseconds(60))
    chk(
      first["workspace"] as? String == "/work/recent", first["agent_id"] as? String == "ag_claude",
      "\(try srv.lastBody("POST", "/v1/sessions/conv_new/events"))".contains("hello"),
      (second["terminal_launch_args"] as? [String])?.first == "--permission-mode",
      second["agent_id"] as? String == "ag_codex",
      second["model_override"] as? String == "codex-native-fast",
      !offline.has("POST", "/v1/sessions"))
  }
  @Test func formWiringWorktreeSeedAndRepositoryProject() async throws {
    let srv = newSessionServer()
    srv.routeAll([
      "/v1/info":
        #"{"single_user":true,"accounts_enabled":false,"agent_install":true,"managed_sandboxes_enabled":true,"sandbox_providers":["modal"],"default_sandbox_provider":"modal","features":{"sandbox_profiles":true,"project_repository_creation":true}}"#,
      "/v1/projects/p1": #"{"id":"p1","name":"Alpha","config":{"workspace":"/alpha"}}"#,
      "POST /v1/hosts/mac/repositories/clone": #"{"object":"repository","path":"/Users/me/app"}"#,
      "POST /v1/projects": #"{"id":"p9","object":"project","name":"Garden"}"#,
    ])
    let (conn, form) = (try await signedInStore(srv), try isolatedForm())
    let creation = try req(conn.creation())
    await form.load(creation)
    form.sandboxes = conn.sandboxes()
    conn.sessionList.projects = [ProjectSummary(id: "p1", name: "Alpha", icon: nil)]
    let cont = NewSessionContainer(connection: conn, form: form) { _ in }
    let opts = cont.optionActions(creation)
    opts.selectFolder?("/work")
    opts.selectWorktree?(.new(branch: "feature", base: ""))
    try req(opts.selectProject)("Alpha")
    await wait { form.folder == "/alpha" }
    let (repo, profile) = (
      SandboxRepoChoice(url: "https://github.com/acme/app"),
      SandboxProfileOption(id: "p1", name: "Profile", revision: "1")
    )
    opts.repositories?.setRepos([repo])
    opts.profiles?.select(profile)
    let hostExtras = cont.extraActions(creation)
    form.isSandbox = true
    let (sandExtras, acts) = (cont.extraActions(creation), cont.actions(creation))
    acts.addAttachments?([.data(Data([1]), suggestedName: "a.png", contentType: .png)])
    let wts = CreationLoad<[HostWorktree]>.loaded([
      .init(path: "/r", branch: "main", isMain: true),
      .init(path: "/r-wt", branch: "wt", isMain: false),
    ])
    let defs = WorktreeDefaults(alwaysUse: true, base: " main ", makeBranch: { "wt-1" })
    let fresh = NewSessionAdapter.seededWorktree(
      .none, folder: "/r", isRepository: NewSessionAdapter.isRepository(wts), defaults: defs,
      previous: nil)
    let kept = NewSessionAdapter.seededWorktree(
      .none, folder: "/r", isRepository: true, defaults: defs,
      previous: WorktreeSeed(folder: "/r", branch: "old"))
    let view = connectedView(
      ServerSession(connection: conn, opener: OmnigentAppUI.ExternalURLOpener { _ in true }),
      WindowSelection())
    let projActs = view.repositoryProjectActions()
    var draft = ProjectRepositoryDraft()
    (draft.targetID, draft.fromRepository, draft.url, draft.destination) = (
      "mac", true, "https://github.com/org/app", "~/app"
    )
    #expect(await projActs.create?("Garden", nil, draft) == nil)
    let (clone, cfg) = try (
      srv.lastBody("POST", "/v1/hosts/mac/repositories/clone"),
      req(try srv.lastBody("POST", "/v1/projects")["config"] as? [String: Any])
    )
    chk(
      form.selection.git?.branchName == "feature", form.project?.name == "Alpha",
      form.sandbox.repos == [repo], form.sandbox.profile == profile,
      hostExtras.createAgent != nil, sandExtras.createAgent == nil,
      form.attachmentChips(creation).map(\.title) == ["a.png"],
      fresh.choice == .new(branch: "wt-1", base: "main"), kept.choice == .none,
      view.newProjectRunChoices.map(\.id) == ["mac", "box", "__sandbox__:modal"],
      projActs.cloneDestination?("https://github.com/org/app.git") == "~/app",
      projActs.problem?("", "main") == "Add the repository this branch belongs to.",
      clone["path"] as? String == "~/app", cfg["workspace"] as? String == "/Users/me/app")
  }
}

@Suite("Sidebar actions", .serialized, .timeLimit(.minutes(1))) struct SidebarActionsTests {
  private let pathA = "/v1/sessions/conv_a"
  private let project = SessionProject(
    id: "p1", name: "Alpha", sessionIds: [], projectID: "p1", icon: nil)
  private func summary(_ sess: ServerSession, _ id: String = "conv_a") throws
    -> OmnigentUIComponents.SessionSummary
  { .init(try req(sess.connection.sessionList.session(id))) }
  private func archivedRow(_ id: String) -> String {
    sessionRow(id, host: "mac", workspace: "/work/\(id)", updatedAt: 30, archived: true)
  }
  @Test func navigationFiltersDropsArchiveDeleteForkAndProjects() async throws {
    defer { UserDefaults.standard.removeObject(forKey: SidebarDisplayDefaults.key) }
    let srv = threeSessionServer()
    srv.del(pathA, #"{"deleted":true}"#)
    srv.del("/v1/sessions/conv_c", #"{"deleted":true}"#)
    srv.fail("/v1/sessions/conv_b", method: "DELETE", status: 422, detail: "no")
    let (sess, sel) = (try await signedInSession(srv), WindowSelection(.session("conv_a")))
    let (view, list, browser) = (connectedView(sess, sel), sess.connection.sessionList, Opened())
    let (nav, opener) = (
      view.navigation(from: "conv_a"), view.serverLinkOpener(browser.opener, openSettings: nil)
    )
    chk(
      applying(sel) { _ in nav.nextSession?() }.page == .session("conv_b"),
      applying(sel) { _ in nav.previousSession?() }.page == .session("conv_c"))
    view.setDisplay(view.sidebarModel.display.with(show: .archived))
    chk(list.filter == .archived, SidebarDisplayDefaults.load().show == .archived)
    view.setQuickFilter(nil)
    for (raw, expected) in [
      ("\(localBase)/c/conv_b", Dest.session("conv_b")), ("\(localBase)/usage", .usage),
      ("\(localBase)/", nil),
    ] {
      _ = await opener.open(try reqURL(raw))
      #expect(sel.page == expected)
    }
    _ = await opener.open(try reqURL("https://example.com/"))
    let rowA = try summary(sess)
    view.drop(rowA, .move(to: project, unpin: true))
    await wait { srv.hits(pathA, "PATCH") == 2 }
    let moveEdits = try srv.bodies("PATCH", pathA)
    for (drop, cnt) in [(SidebarDropAction.pin(slotOf: nil), 3), (.unpin, 4)] {
      view.drop(rowA, drop)
      await wait { srv.hits(pathA, "PATCH") == cnt }
    }
    let acts = view.sessionListActions
    acts.rename?(rowA, "Renamed")
    acts.setUnread?(rowA, true)
    acts.stop?(rowA)
    await wait {
      srv.hits(pathA, "PATCH") == 5 && list.unreadIDs.contains("conv_a")
        && srv.has("POST", "\(pathA)/events")
    }
    srv.patch(pathA, archivedRow("conv_a"))
    for id in ["conv_a", "conv_b", "conv_c"] { sess.tabs.showChat(id) }
    view.edit(.archive(["conv_a"], true))
    await wait { sess.tabs.groups["conv_a"] == nil }
    let archTrue = try srv.lastBody("PATCH", pathA)["archived"] as? Bool == true
    view.sidebarActions.undo?(try req(view.sidebarModel.undo?.banner))
    await wait { srv.hits(pathA, "PATCH") == 7 }
    sess.tabs.showChat("conv_a")
    acts.delete?(try summary(sess, "conv_b"))
    acts.delete?(rowA)
    acts.deleteWithBranch?(try summary(sess, "conv_c"), true)
    await wait {
      list.editError != nil && sess.tabs.groups["conv_a"] == nil
        && sess.tabs.groups["conv_c"] == nil
    }
    chk(
      browser.urls == [URL(string: "https://example.com/")],
      moveEdits.first?["project_id"] as? String == "p1",
      try srv.lastBody("PATCH", pathA)["archived"] as? Bool == false, archTrue,
      sess.tabs.groups["conv_b"] != nil, srv.has("DELETE", "/v1/sessions/conv_c"))
  }
  @Test func refusedDropsArchiveRetryForkProjectsAndDefaults() async throws {
    let (rSrv, pathW) = (threeSessionServer(), "/v1/sessions/conv_w")
    let wtRow =
      #"{"id":"conv_w","status":"idle","created_at":1,"updated_at":40,"host_id":"mac","workspace":"/wt","permission_level":4,"git_branch":"feature","agent_id":"ag_claude"}"#
    let noAgent = sessionRow("conv_no", host: "mac", workspace: "/w", updatedAt: 10)
    rSrv.list(
      "/v1/sessions",
      [sessionRow("conv_a", host: "mac", workspace: "/work/a", updatedAt: 30), wtRow, noAgent])
    rSrv.routeAll([
      pathW: wtRow, "/v1/sessions/conv_no": noAgent,
      "PATCH /v1/projects/p1": #"{"id":"p1","name":"Renamed"}"#,
      "DELETE /v1/projects/p1": #"{"deleted":true}"#, "PUT /v1/projects/order": "{}",
    ])
    rSrv.fail(pathA, method: "PATCH", status: 422, detail: "nope")
    rSrv.post(
      "\(pathW)/fork", #"{"id":"conv_f","status":"idle","created_at":5,"permission_level":4}"#, 201)
    rSrv.post("/v1/projects", #"{"id":"p2","name":"Beta"}"#, 201)
    let rSess = try await signedInSession(rSrv)
    let (rView, rList) = (connectedView(rSess, WindowSelection()), rSess.connection.sessionList)
    for (act, title) in [
      (SidebarDropAction.move(to: project, unpin: true), "Could Not Move the Session"),
      (.pin(slotOf: nil), "Could Not Pin the Session"), (.unpin, "Could Not Unpin the Session"),
    ] {
      rView.drop(try summary(rSess), act)
      await wait(title) { rList.editRetry != nil }
      #expect(rList.editRetry?.title == title)
      rList.dismissEditError()
    }
    let gate = rSrv.hold(pathA, method: "PATCH")
    defer { gate.release() }
    for id in ["conv_w", "conv_a"] { rSess.tabs.showChat(id) }
    rView.edit(.archive(["conv_a"], true))
    await wait { gate.arrivals == 1 && !rList.visible.contains { $0.id == "conv_a" } }
    #expect(rSess.tabs.page == .session("conv_w"))
    gate.release()
    await wait { rList.editRetry != nil }
    chk(
      rList.editRetry?.title == "Could Not Archive the Session",
      rSess.tabs.page == .session("conv_a"))
    rSrv.patch(pathA, archivedRow("conv_a"))
    rList.editRetry?.run()
    await wait { rSess.tabs.groups["conv_a"] == nil }
    rView.beginSidebarFork("conv_w")
    await wait { rView.sidebarModel.fork.viewState != nil }
    rView.sidebarForkActions.forkWith(
      ForkChoices(agentID: "ag_claude", directory: "/wt", start: false, hostID: "mac"))
    await wait { rSess.tabs.groups["conv_f"] != nil }
    rView.beginSidebarFork("conv_no")
    let pActs = rView.sidebarActions
    pActs.createProject?("Beta", nil, try summary(rSess, "conv_w"))
    pActs.renameProject?(project, "Renamed", nil)
    pActs.reorderProjects?([project])
    pActs.setProjectSort?(.manual)
    pActs.deleteProject?(project)
    await wait {
      rSrv.has("POST", "/v1/projects") && rSrv.has("PATCH", "/v1/projects/p1")
        && rSrv.has("PUT", "/v1/projects/order") && rSrv.has("DELETE", "/v1/projects/p1")
    }
    rSrv.json(
      "/v1/info", #"{"single_user":true,"accounts_enabled":false,"archive_worktree_cleanup":true}"#)
    _ = await rSess.connection.pages?.loadOffered()
    let key = GitPreferences.deleteWorktreesOnArchiveKey
    UserDefaults.standard.removeObject(forKey: key)
    defer { UserDefaults.standard.removeObject(forKey: key) }
    rView.requestArchive(["conv_w"], archived: true)
    let archReq = try req(rView.sidebarModel.archiveRequest)
    rView.archiveAnswered(archReq, delete: true, remember: true)
    await wait { (try? rSrv.lastBody("PATCH", pathW)["delete_worktree"] as? Bool) == true }
    let (defs, opts) = (
      try scratchDefaults(), Disp(show: .mine, groupBy: .harness, details: [.branch])
    )
    SidebarDisplayDefaults.save(opts, defs)
    let switching = ServerSwitching(
      servers: try ["\(localBase)/", localBase, "https://omni.example.com"].map { try reqURL($0) },
      organizationServers: [try reqURL("https://OMNI.example.com/")], switchTo: { _ in },
      addServer: {})
    chk(
      rList.editError?.message == "This session has no agent to fork.",
      archReq.worktreeSessionIDs == ["conv_w"], UserDefaults.standard.string(forKey: key) == "true",
      SidebarDisplayDefaults.load(defs) == opts,
      switching.choices.map(\.id) == [localBase, "https://omni.example.com"],
      switching.choices.map(\.isOrganization) == [false, true])
  }
}

@Suite("Sidebar state memo") struct SidebarStateMemoTests {
  private static let (plain, byStatus) = (Disp(), Disp(groupBy: .status))
  private static func makeList(_ count: Int = 6) -> SessionListStore {
    let projects = (0..<3).map { ProjectSummary(id: "p\($0)", name: "Project \($0)", icon: nil) }
    let rows = (0..<count).map { idx in
      Fix.summary(
        "s\(idx)", title: "Fix #\(idx)", updatedAt: Int64(10_000 - idx), workspace: "/src/r\(idx)",
        permission: 4, editable: true, createdAt: Int64(5_000 - idx), owner: "me",
        projectID: idx % 3 == 2 ? nil : "p\(idx % 3)")
    }
    return applying(SessionListStore()) {
      ($0.viewerID, $0.projects) = ("me", projects)
      $0.apply(.reset(sessions: rows))
    }
  }
  @Test func memoParityCachingInvalidationAndLiveRows() {
    let (list, memo) = (Self.makeList(), SidebarStateMemo())
    let state: (SessionListStore, Disp) -> SidebarViewState = {
      memo.state(list: $0, display: $1, server: nil)
    }
    let fresh: (SessionListStore, Disp) -> SidebarViewState = {
      SidebarAdapter.state(list: $0, display: $1, server: nil)
    }
    func row(_ idx: Int, _ edit: (inout OmnigentCoreFFI.SessionSummary) -> Void)
      -> SessionListChange
    { .upsert(sessions: [modifying(list.session("s\(idx)") ?? Fix.summary("s\(idx)"), edit)]) }
    for disp in [Self.plain, Self.byStatus, .init(show: .mine)] {
      let (cur, subMemo) = (Self.makeList(), SidebarStateMemo())
      for edit in [
        { cur.apply(row(1) { $0.preview = "new" }) },
        { cur.apply(row(2) { $0.updatedAt = 20_000 }) },
        { cur.apply(row(3) { $0.status = .running }) }, { cur.searchText = "#1" },
      ] {
        edit()
        let (kept, live) = (
          subMemo.state(list: cur, display: disp, server: nil), SidebarAdapter.live(cur)
        )
        chk(kept == fresh(cur, disp), live.counts() == kept.counts)
      }
    }
    _ = state(list, Self.plain)
    list.paging.pagingChanged(hasMore: true, isLoading: true)
    let paged = state(list, Self.plain)
    let read = { _ = state(list, Self.plain) }
    chk(
      paged.paging.hasMore, paged.paging.isLoading, memo.builds == 1,
      !observationNotifies(read) { list.apply(row(2) { $0.title = "Renamed" }) },
      observationNotifies(read) { list.apply(row(4) { $0.isPinned = true }) },
      state(list, Self.plain) == fresh(list, Self.plain))
    let (list2, live) = (Self.makeList(4), SidebarAdapter.live(list))
    let read2 = { _ = state(list2, Self.byStatus) }
    read2()
    chk(
      !observationNotifies(read2) { list.apply(row(1) { $0.status = .running }) },
      observationNotifies(read2) {
        list2.apply(
          .upsert(sessions: [modifying(list2.session("s1") ?? Fix.summary("s1")) { $0.status = .running }]
          ))
      },
      !observationNotifies({ _ = live.filterCount(.needsResponse) }, when: { list.unreadIDs = ["s0"] }),
      observationNotifies({ _ = live.inboxBadge() }, when: { list.unreadIDs = [] }),
      !observationNotifies({ _ = live.row("s1", true) }, when: { list.apply(row(2) { $0.preview = "other" }) }),
      observationNotifies({ _ = live.row("s1", true) }, when: { list.apply(row(1) { $0.preview = "mine" }) }),
      live.row("s1", true)?.session.preview == "mine", live.row("gone", true) == nil)
    let dirMemo = SidebarStateMemo()
    let dir: (Bool) -> [SessionProject] = {
      dirMemo.state(list: list2, display: Self.byStatus, server: nil, hasProjectDirectory: $0)
        .projects
    }
    var filters = SidebarSessionFilters()
    filters.status = "Draft"
    let draftMemo = SidebarStateMemo()
    let readFilt = {
      draftMemo.state(list: list2, display: Self.plain, savedFilters: filters, server: nil)
    }
    chk(
      dir(false).isEmpty, !dir(true).isEmpty, dirMemo.builds == 2,
      observationNotifies({ _ = readFilt() }, when: { list2.setDraft("s0", true) }),
      filters.matching(readFilt()).map(\.id) == ["s0"],
      observationNotifies({ _ = readFilt() }, when: { list2.setDraft("s0", false) }),
      filters.matching(readFilt()).isEmpty)
  }
}
