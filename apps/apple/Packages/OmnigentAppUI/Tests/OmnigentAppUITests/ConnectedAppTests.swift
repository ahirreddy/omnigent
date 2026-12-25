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

@Suite("Connected window", .serialized, .timeLimit(.minutes(1)))
struct ConnectedAppTests {
  private func openWindow(
    _ sess: ServerSession, _ sel: WindowSelection, ctx: TabWindowContext = .init()
  ) -> Screen {
    let root = ServerRootView(
      session: sess, selection: sel.binding, openInNewWindow: nil, tabContext: ctx,
      serverSwitching: nil)
    return openWin(root.makeView(), 1200, 800)
  }
  private func waitForComposer(_ screen: Screen, pending: Bool) async {
    await screen.wait("editor") {
      ((try? screen.shows("Apply the sample design?")) == true) == pending
        && (screen.window.firstResponder as? NSTextView)?.isEditable == true
    }
  }

  @Test func navigationPagesBannersPendingRequestSplitAndApproval() async throws {
    let (sess, sel) = (try await connectedDemo(), WindowSelection())
    let (screen, tabs) = (openWindow(sess, sel), sess.tabs)
    defer { screen.close() }
    try await screen.expectShows(
      "Native mobile design", "Choose the first release", "Project notes", "Offline demo")
    let rows = screen.allViews.filter { String(describing: type(of: $0)) == "ListTableRowView" }
    try screen.click(try #require(rows.last))
    await screen.wait {
      sel.page == .session("demo-notes") && sess.connection.conversations["demo-notes"] != nil
    }
    chk(
      tabs.current?.tabs.map(\.content) == [chat("demo-notes")],
      sess.openSessionIDs.contains("demo-notes"))
    try await screen.expectShows(
      "You can read this session but not send.", "This shared session is read-only.")
    tabs.open(.newTab)
    await screen.wait { tabs.current?.tabs.count == 2 }
    let chosen = tabs.current?.selectedID
    func go(_ page: SidebarDestination) async {
      sel.page = page
      await screen.wait { tabs.page == page }
    }
    await go(.session("demo-question"))
    #expect(tabs.current?.tabs.map(\.content) == [chat("demo-question")])
    await go(.session("demo-notes"))
    chk(tabs.current?.tabs.count == 2, tabs.current?.selectedID == chosen)
    sel.page = .newSession
    try await screen.expectShows("What should we build?")
    chk(tabs.page == .newSession, tabs.current == nil)
    let err = CoreError.InvalidState(message: "The disk is on fire")
    sess.connection.issues.append(CoreIssue(id: 1, scope: .connection, error: err))
    try await screen.expectShows("The disk is on fire")
    sess.connection.dismissIssues()
    try await screen.waitHidden("The disk is on fire").check("What should we build?")
    for (page, heading) in [
      (SidebarDestination.inbox, "2 need you"), (.canvas, "Canvas is not enabled on this server"),
      (.automations, "Couldn’t load automations."), (.usage, "Failed to load usage data"),
    ] {
      sel.page = page
      try await screen.expectShows(heading)
      chk(tabs.page == page, tabs.current == nil)
    }
    sel.page = .session("demo-design")
    try await screen.expectShows(
      "Apply the sample design?", "Help me make the mobile session screen easier to scan.",
      "1 request needs you")
    await waitForComposer(screen, pending: true)
    let conv = try #require(sess.connection.conversations["demo-design"])
    #expect(conv.decisions.cards.count == 1)
    try await screen.send("ship it").wait { conv.composer.text == "ship it" }.ret()
      .expectShows("Respond to the pending request before sending a message.")
    let store = try #require(tabs.current)
    let inbox = store.open(.inbox).id
    store.show(inbox, in: .trailing)
    try await screen.expectShows("Inbox")
    chk(conv.composer.text == "ship it", store.splitState != nil)
    store.close(inbox)
    await screen.wait { store.splitState == nil }
    let keyDown = try #require(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: .command,
        timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: screen.activeWindow.windowNumber, context: nil, characters: "\r",
        charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
    #expect(screen.activeWindow.performKeyEquivalent(with: keyDown))
    screen.settle(0.02)
    await screen.wait { conv.decisions.cards.isEmpty }
    await waitForComposer(screen, pending: false)
    conv.composer.text = ""
    try await screen.send("ship it").wait { conv.composer.text == "ship it" }.ret()
      .wait { conv.composer.text.isEmpty }.expectShows("ship it")
    tabs.removeSessions(["demo-design"])
    try await screen.wait { sel.page != .session("demo-design") }.check("No Session Selected")
    #expect(tabs.groups["demo-design"] == nil)
  }

  @Test func windowRestorationAndRenderTally() async throws {
    try await withTempDir("connected-restore") { folder in
      let (winID, demo) = (UUID(), "demo-design")
      let mkCtx = {
        TabWindowContext(
          window: winID, persistence: TabPersistence(directory: folder, debounce: .milliseconds(1)))
      }
      do {
        let (sess, sel) = (try await connectedDemo(), WindowSelection(.session(demo)))
        let screen = openWindow(sess, sel, ctx: mkCtx())
        defer { screen.close() }
        await screen.wait { sess.tabs.current != nil }
        sess.tabs.open(.newTab)
        let cid = try #require(sess.tabs.current?.tabs.first?.id)
        sess.tabs.current?.select(cid)
        sel.page = .inbox
        await screen.wait { sess.tabs.page == .inbox }
        sel.page = .session(demo)
        let srvURL = try #require(sess.connection.connectedServer?.baseUrl)
        await screen.wait {
          let saved = TabPersistence(directory: folder)
          let got = saved.savedTabs(session: demo, server: srvURL, for: UUID())
          return saved.claim(window: winID, server: srvURL) == .session(demo)
            && got?.tabs.map(\.content) == [chat(demo), .newTab] && got?.selectedID == cid
        }
      }
      let (sess, sel) = (try await connectedDemo(), WindowSelection())
      let screen = openWindow(sess, sel, ctx: mkCtx())
      defer { screen.close() }
      await screen.wait { sel.page != nil }
      chk(
        sel.page == .session(demo), sess.tabs.current?.selected?.content == chat(demo),
        sess.tabs.current?.tabs.map(\.content) == [chat(demo), .newTab])
    }
    #if DEBUG
      let sess = try await signedInSession(threeSessionServer())
      let screen = openWindow(sess, WindowSelection(.session("conv_a")))
      defer { screen.close() }
      await screen.pause(.milliseconds(200))
      let grp = sess.tabs.group("conv_a")
      let cid = try #require(grp.tabs.first).id
      grp.open(.sideChatSession(parentID: "conv_a", childID: "conv_b"))
      await screen.wait { sess.connection.conversations["conv_b"] != nil }.pause(.milliseconds(300))
      let renders = RenderTally.recording {
        grp.select(cid)
        screen.settle(0)
      }
      chk(grp.selectedID == cid, renders["screen", default: 0] <= 1)
    #endif
  }

  @Test func sessionGridFocusPersistenceAndArrangement() throws {
    func mkGroups(_ defs: UserDefaults, account: String? = nil) -> SessionTabGroups {
      let grp = SessionTabGroups()
      grp.gridLibrary = SessionGridLibrary(defaults: defs)
      if let account { grp.useGrids(account: account) }
      return grp
    }
    let defs = try scratchDefaults()
    let tabs = mkGroups(defs)
    #expect(tabs.visit(.session("a")).grid("b", "a", .right).savedGrids.isEmpty)
    tabs.useGrids(account: "viewer-one")
    tabs.setViewMode(.terminal, for: "a")
    let id = try #require(tabs.grid("b", "a", .right).currentGrid?.id)
    chk(
      tabs.currentGrid?.sessions == ["a", "b"], tabs.currentSessionID == "b",
      tabs.liveSessionIDs.isSuperset(of: ["a", "b"]))
    tabs.shownPanel.value = true
    chk(tabs.focus("a").currentSessionID == "a", tabs.shownPanel.value)
    tabs.shownPanel.value = false
    chk(tabs.focus("b").shownPanel.value, !tabs.focus("a").shownPanel.value)
    tabs.renameGrid(id, to: "  Investigation  ")
    let rest = mkGroups(defs, account: "viewer-two")
    chk(
      rest.savedGrids.isEmpty,
      run(rest) { $0.useGrids(account: "viewer-one") }.visit(.grid(id)).currentGrid?.name
        == "Investigation",
      rest.currentSessionID == "a", rest.viewMode("a") == .terminal,
      run(rest) { $0.stepGridCell(1) }.currentSessionID == "b")
    tabs.useGrids(account: "viewer-three")
    tabs.show(.session("a"))
    for (sess, ref, edge) in [
      ("b", "a", TabPaneEdge.left), ("c", "a", .above), ("d", "c", .below), ("e", "a", .right),
    ] { tabs.gridSplit(sess, beside: ref, edge: edge) }
    chk(
      tabs.currentGrid?.sessions == ["b", "c", "d", "a"],
      tabs.moveCell("a", "b").currentGrid?.sessions == ["a", "c", "d", "b"])
    tabs.focus("d").shownPanel.value = true
    let rowTree = PaneLayout.split(axis: .rows, ratio: 0.5, first: .pane("b"), second: .pane("a"))
    chk(
      tabs.drop(["d"]).currentSessionID == "c", tabs.shownPanel.value,
      tabs.currentGrid?.lastActive == "c", tabs.currentGrid?.sessions == ["a", "c", "b"],
      tabs.dropCell("c").currentSessionID == "b", tabs.shownPanel.value,
      tabs.currentGrid?.lastActive == "b",
      tabs.moveCell("a", "b", .below).currentGrid?.layout == rowTree,
      tabs.dropCell("b").page == .session("a"), tabs.savedGrids.isEmpty,
      !tabs.history.back.contains { if case .grid = $0 { true } else { false } },
      tabs.group("b").tabs.first?.content == chat("b"))
  }
}

@Suite("New session screen", .serialized, .timeLimit(.minutes(1)))
struct NewSessionScreenTests {
  private static let newRow =
    #"{"id":"conv_new","status":"idle","created_at":1,"agent_id":"ag_claude","host_id":"mac","permission_level":4}"#
  private func isolatedForm() throws -> NewSessionForm {
    let form = NewSessionForm()
    form.preferences = try scratchDefaults()
    return form
  }
  private func startableServer() -> AppServer {
    let srv = newSessionServer()
    srv.list(
      "/v1/sessions", [sessionRow("conv_a", host: "mac", workspace: "/work/recent", updatedAt: 5)])
    srv.json("/v1/sessions/conv_new", Self.newRow)
    srv.post("/v1/sessions/conv_new/events", #"{"queued":false}"#, 202)
    return srv
  }
  private func editable(_ screen: Screen) throws -> NSTextView {
    try #require(screen.view(visible: false) { ($0 as NSTextView).isEditable })
  }
  private func typeAndStart(_ screen: Screen, _ srv: AppServer, _ cnt: Int) async throws
    -> [String: Any]
  {
    let ed = try editable(screen)
    try screen.click(ed)
    if ed.string.isEmpty { try screen.send("hello") }
    try await screen.ret().wait { srv.count("POST", "/v1/sessions") == cnt }
    return try srv.lastPost("/v1/sessions")
  }

  @Test func defaultsMenusConnectHostErrorsAndOfflineHosts() async throws {
    let srv = startableServer()
    SystemSideEffects.reset()
    let conn = try await signedInStore(srv, listLoaded: true)
    let (opened, form) = (Opened(), try isolatedForm())
    let view = NewSessionContainer(connection: conn, form: form) { opened.sessions.append($0) }
    let screen = openWin(view.makeView(), 900, 700)
    defer { screen.close() }
    try await screen.wait {
      srv.has("GET", "/v1/hosts/mac/filesystem") && !form.folder.isEmpty
        && (screen.window.firstResponder as? NSTextView)?.isEditable == true
    }.expectShows("mac", "recent")
    let first = try await typeAndStart(screen, srv, 1)
    await screen.wait { opened.sessions.count == 1 }
    let (event, shown) = (try srv.lastPost("/v1/sessions/conv_new/events"), try screen.shownText())
    chk(
      first["workspace"] as? String == "/work/recent", first["host_id"] as? String == "mac",
      first["agent_id"] as? String == "ag_claude", opened.sessions == ["conv_new"],
      "\(event)".contains("hello"), shown.contains { $0.contains("What should we build?") },
      !shown.contains { $0.contains("hello") })
    try await screen.pick("Full access", from: "composer-approval-mode").expectShows("Full access")
    let args = try await typeAndStart(screen, srv, 2)["terminal_launch_args"] as? [String]
    chk(args?.first == "--permission-mode", args?.count == 2)
    try await screen.wait { opened.sessions.count == 2 }
      .pick("Codex", from: "composer-configuration")
      .wait { (try? screen.center(of: "composer-model-menu")) != nil }
      .pick("codex-native-fast", from: "composer-model-menu").pause()
    let third = try await typeAndStart(screen, srv, 3)
    await screen.wait { opened.sessions.count == 3 }
    chk(
      third["agent_id"] as? String == "ag_codex",
      third["model_override"] as? String == "codex-native-fast")
    let hostsBefore = srv.count("GET", "/v1/hosts")
    try await screen.pick("Connect new host\u{2026}", from: "composer-host")
      .expectShows("Run this on the machine the agents should work on:")
      .check("Use This Mac", false).clickText("Done")
      .wait { srv.count("GET", "/v1/hosts") > hostsBefore }
    opened.sessions = []
    srv.err("/v1/sessions", method: "POST", "folder is not allowed", 422)
    _ = try await typeAndStart(screen, srv, 4)
    try await screen.expectShows("folder is not allowed")
    let ed = try editable(screen)
    chk(ed.string == "hello", opened.sessions.isEmpty)
    srv.post("/v1/sessions", Self.newRow, 201)
    srv.err("/v1/sessions/conv_new/events", method: "POST", "nope", 422)
    _ = try await typeAndStart(screen, srv, 5)
    try await screen.expectShows("Message not sent")
    chk(opened.sessions.isEmpty, ed.string == "hello")
    try await screen.clickText("composer-delivery-error-dismiss")
      .wait { opened.sessions == ["conv_new"] }
    srv.err("/v1/sessions", method: "POST", "gateway", 502)
    _ = try await typeAndStart(screen, srv, 6)
    try await Task.sleep(for: .milliseconds(150))
    try screen.ret()
    try await Task.sleep(for: .milliseconds(60))
    chk(srv.count("POST", "/v1/sessions") == 6, opened.sessions == ["conv_new"])
    let offline = newSessionServer(offline: ["mac", "box"])
    SystemSideEffects.reset()
    let offView = NewSessionContainer(
      connection: try await signedInStore(offline), form: try isolatedForm()
    ) { _ in }
    let offScreen = openWin(offView.makeView(), 900, 700)
    defer { offScreen.close() }
    try await offScreen.wait {
      (offScreen.window.firstResponder as? NSTextView)?.isEditable == true
    }
    .send("hello").ret()
    try await Task.sleep(for: .milliseconds(60))
    let offShown = try offScreen.shownText()
    chk(
      !offline.has("POST", "/v1/sessions"),
      offShown.contains { $0.contains("host") || $0.contains("Connect") })
  }

  @Test func formWiringWorkflowStartWorktreeSeedAndRepositoryProject() async throws {
    let srv = newSessionServer()
    srv.routeGet([
      "/v1/info":
        #"{"single_user":true,"accounts_enabled":false,"agent_install":true,"managed_sandboxes_enabled":true,"sandbox_providers":["modal"],"default_sandbox_provider":"modal","features":{"sandbox_profiles":true}}"#,
      "/v1/projects/p1": #"{"id":"p1","name":"Alpha","config":{"workspace":"/alpha"}}"#,
    ])
    let (conn, form) = (try await signedInStore(srv), try isolatedForm())
    let creation = try #require(conn.creation())
    await form.load(creation)
    form.sandboxes = conn.sandboxes()
    conn.sessionList.projects = [ProjectSummary(id: "p1", name: "Alpha", icon: nil)]
    let cont = NewSessionContainer(connection: conn, form: form) { _ in }
    let opts = cont.optionActions(creation)
    opts.selectFolder?("/work")
    opts.selectWorktree?(.new(branch: "feature", base: ""))
    #expect(form.selection.git?.branchName == "feature")
    let selectProject = try #require(opts.selectProject)
    selectProject("Alpha")
    await wait { form.folder == "/alpha" }
    #expect(form.project?.name == "Alpha")
    for name in [nil, "Gone"] as [String?] {
      selectProject(name)
      #expect(form.project == nil)
    }
    let repo = SandboxRepoChoice(url: "https://github.com/acme/app")
    let profile = SandboxProfileOption(id: "p1", name: "Profile", revision: "1")
    opts.repositories?.setRepos([repo])
    opts.profiles?.select(profile)
    let extras = cont.extraActions(creation)
    form.isSandbox = true
    let (sandExtras, acts) = (cont.extraActions(creation), cont.actions(creation))
    acts.addAttachments?([.data(Data([1]), suggestedName: "a.png", contentType: .png)])
    acts.acknowledgeUncertainDelivery?()
    chk(
      form.sandbox.repos == [repo], form.sandbox.profile == profile, extras.createAgent != nil,
      extras.importAgentBundle != nil, sandExtras.createAgent == nil,
      sandExtras.importAgentBundle == nil, form.attachmentChips(creation).map(\.title) == ["a.png"],
      creation.phase == .editing)
    let target = WorkflowLaunchTarget(
      id: "0123456789abcdef0123456789abcdef", name: "Triage", description: "")
    let prompt = "Draft the plan."
    let wfCases: [(Bool, WorkflowLaunch, String, String?, String, String?, String?)] = [
      (false, .plan(target, prompt: prompt), prompt, "Plan workflow: Triage", "", prompt, nil),
      (true, .plan(target, prompt: prompt), prompt, nil, prompt, nil, nil),
      (false, .run(target), "", nil, "run the saved workflow", nil, target.id),
    ]
    for (sandbox, launch, text, expTitle, expMsg, expDraft, expWF) in wfCases {
      let wfForm = NewSessionForm()
      (wfForm.isSandbox, wfForm.workflow) = (sandbox, NewSessionWorkflow(launch: launch))
      var sel = wfForm.selection
      let start = wfForm.workflowStart(text: text, selection: &sel)
      chk(
        expTitle == nil || start.title == expTitle, wfForm.workflow?.plannerDraft == expDraft,
        expMsg.isEmpty ? start.message.isEmpty : start.message.contains(expMsg),
        sel.workflowId == expWF)
    }
    let wts = CreationLoad<[HostWorktree]>.loaded([
      HostWorktree(path: "/r", branch: "main", isMain: true),
      HostWorktree(path: "/r-wt", branch: "wt", isMain: false),
    ])
    let defs = WorktreeDefaults(
      alwaysUse: true, base: " main ", makeBranch: { "worktree-abcd1234" })
    func seed(
      _ choice: NewSessionWorktreeChoice = .none, folder: String = "/r", prev: WorktreeSeed? = nil
    ) -> (choice: NewSessionWorktreeChoice, seed: WorktreeSeed?) {
      NewSessionAdapter.seededWorktree(
        choice, folder: folder, isRepository: NewSessionAdapter.isRepository(wts), defaults: defs,
        previous: prev)
    }
    let fresh = seed()
    let existing = NewSessionWorktreeChoice.existing(.init(path: "/r-wt", branch: "wt"))
    let earlier = WorktreeSeed(folder: "/r", branch: "worktree-old")
    let kept = seed(prev: earlier)
    chk(
      fresh.choice == .new(branch: "worktree-abcd1234", base: "main"),
      fresh.seed == WorktreeSeed(folder: "/r", branch: "worktree-abcd1234"),
      seed(existing).choice == existing, kept.choice == .none, kept.seed == earlier,
      seed(folder: "/s", prev: earlier).seed?.folder == "/s")
  }

  @Test func newProjectRepositoryChoicesAndClone() async throws {
    func opened(_ features: String, sandboxes: Bool = false) async throws
      -> (ConnectedServerView, AppServer)
    {
      let srv = threeSessionServer()
      let extra =
        sandboxes ? #","managed_sandboxes_enabled":true,"sandbox_providers":["modal"]"# : ""
      srv.routeGet([
        "/v1/info":
          #"{"single_user":true,"accounts_enabled":false,"features":{\#(features)}\#(extra)}"#,
        "/v1/hosts":
          #"{"hosts":[{"host_id":"mac","name":"Mac","status":"online"},{"host_id":"off","name":"Old","status":"offline"}]}"#,
      ])
      srv.routePost([
        "/v1/hosts/mac/repositories/clone": #"{"object":"repository","path":"/Users/me/app"}"#,
        "/v1/hosts/mac/directories": #"{"object":"directory","path":"/Users/me/Garden"}"#,
        "/v1/projects": #"{"id":"p9","object":"project","name":"Garden"}"#,
      ])
      let sess = try await signedInSession(srv)
      _ = await sess.connection.pages?.loadOffered()
      await sess.connection.creation()?.loadCatalog()
      return (connectedView(sess, WindowSelection()), srv)
    }
    let (view, srv) = try await opened(#""project_repository_creation":true"#, sandboxes: true)
    let acts = view.repositoryProjectActions()
    let picker = try #require(acts.repositoryPicker)
    let state = picker([
      SandboxRepoChoice(url: "https://github.com/org/app", branch: "main")
    ])
    var draft = ProjectRepositoryDraft()
    (draft.targetID, draft.fromRepository) = ("mac", true)
    (draft.url, draft.destination) = ("https://github.com/org/app", "~/app")
    #expect(await acts.create?("Garden", nil, draft) == nil)
    let clone = try srv.lastPost("/v1/hosts/mac/repositories/clone")
    let cfg = try #require(try srv.lastPost("/v1/projects")["config"] as? [String: Any])
    let (plain, _) = try await opened("")
    chk(
      view.newProjectRunChoices.map(\.id) == ["mac", "__sandbox__:modal"],
      view.newProjectRunChoices.last?.isSandbox == true, acts.create != nil, state.maxRepos == 1,
      state.repos.map(\.branch) == ["main"],
      acts.cloneDestination?("https://github.com/org/app.git") == "~/app",
      acts.problem?("", "main") == "Add the repository this branch belongs to.",
      clone["path"] as? String == "~/app", cfg["workspace"] as? String == "/Users/me/app",
      cfg["host_id"] as? String == "mac", plain.newProjectRunChoices.isEmpty,
      plain.repositoryProjectActions().create == nil)
  }
}

@Suite("Sidebar actions", .serialized, .timeLimit(.minutes(1)))
struct SidebarActionsTests {
  private let pathA = "/v1/sessions/conv_a"
  private let project = SessionProject(
    id: "p1", name: "Alpha", sessionIds: [], projectID: "p1", icon: nil)
  private func opened(_ srv: AppServer = threeSessionServer()) async throws
    -> (ConnectedServerView, ServerSession)
  {
    let sess = try await signedInSession(srv)
    return (connectedView(sess, WindowSelection()), sess)
  }
  private func summary(_ sess: ServerSession, _ id: String = "conv_a") throws
    -> OmnigentUIComponents.SessionSummary
  { OmnigentUIComponents.SessionSummary(try #require(sess.connection.sessionList.session(id))) }
  private func pinLabel(_ edit: [String: Any]) -> String? {
    (edit["labels"] as? [String: Any])?["omnigent.pinned"] as? String
  }
  private func archivedRow(_ id: String) -> String {
    sessionRow(id, host: "mac", workspace: "/work/\(id)", updatedAt: 30, archived: true)
  }

  @Test func navigationFiltersLinksDropsMenuArchiveAndDelete() async throws {
    defer { UserDefaults.standard.removeObject(forKey: SidebarDisplayDefaults.key) }
    let srv = threeSessionServer()
    srv.del(pathA, #"{"deleted":true}"#)
    srv.del("/v1/sessions/conv_c", #"{"deleted":true}"#)
    srv.err("/v1/sessions/conv_b", method: "DELETE", "no", 422)
    let (sess, sel) = (try await signedInSession(srv), WindowSelection(.session("conv_a")))
    let (view, list) = (connectedView(sess, sel), sess.connection.sessionList)
    let nav = view.navigation(from: "conv_a")
    chk(
      run(sel) { _ in nav.nextSession?() }.page == .session("conv_b"),
      run(sel) { _ in nav.previousSession?() }.page == .session("conv_c"))
    view.setDisplay(view.sidebarModel.display.with(show: .archived))
    chk(list.filter == .archived, SidebarDisplayDefaults.load().show == .archived)
    view.setQuickFilter(nil)
    chk(list.filter == .all, view.sidebarModel.display.show == .all)
    view.setDisplay(view.sidebarModel.display.with(show: .archived))
    view.setDisplay(view.sidebarModel.display.with(show: .all))
    #expect(list.filter == .all)
    let browser = Opened()
    let opener = view.serverLinkOpener(browser.opener, openSettings: nil)
    for (raw, expected) in [
      ("\(localBase)/c/conv_b", SidebarDestination.session("conv_b")),
      ("\(localBase)/c/conv_c?message=m1", .session("conv_c")), ("\(localBase)/usage", .usage),
      ("\(localBase)/", nil),
    ] {
      _ = await opener.open(try testURL(raw))
      #expect(sel.page == expected)
    }
    for raw in ["\(localBase)/settings/git", "https://example.com/"] {
      _ = await opener.open(try testURL(raw))
    }
    chk(browser.urls.count == 2, browser.urls.last == URL(string: "https://example.com/"))
    let rowA = try summary(sess, "conv_a")
    view.drop(rowA, .move(to: project, unpin: true))
    await wait { srv.count("PATCH", pathA) == 2 }
    let moveEdits = try srv.patched(pathA)
    chk(
      moveEdits.first?["project_id"] as? String == "p1",
      pinLabel(moveEdits.last ?? [:])?.isEmpty == true)
    for (drop, expEmpty, cnt) in [
      (SidebarDropAction.pin(slotOf: nil), false, 3), (.unpin, true, 4),
    ] {
      view.drop(rowA, drop)
      await wait { srv.count("PATCH", pathA) == cnt }
      #expect(pinLabel(try srv.lastPatch(pathA))?.isEmpty == expEmpty)
    }
    view.drop(rowA, .none)
    view.drop(rowA, .pin(slotOf: "conv_b"))
    try await Task.sleep(for: .milliseconds(80))
    let (before, acts) = (srv.count("PATCH", pathA), view.sessionListActions)
    acts.rename?(rowA, "Renamed")
    acts.setUnread?(rowA, true)
    acts.moveToProject?(rowA, project)
    acts.stop?(rowA)
    await wait {
      srv.count("PATCH", pathA) == before + 2 && list.unreadIDs.contains("conv_a")
        && srv.has("POST", "\(pathA)/events")
    }
    let actEdits = try srv.patched(pathA)
    chk(
      actEdits.contains { $0["title"] as? String == "Renamed" },
      actEdits.contains { $0["project_id"] as? String == "p1" })
    srv.patch(pathA, archivedRow("conv_a"))
    let beforeArch = srv.count("PATCH", pathA)
    for id in ["conv_a", "conv_b", "conv_c"] { sess.tabs.showChat(id) }
    view.edit(.archive(["conv_a"], true))
    #expect(view.sidebarModel.undo?.banner?.kind == .archived(count: 1))
    await wait { sess.tabs.groups["conv_a"] == nil }
    #expect(try srv.lastPatch(pathA)["archived"] as? Bool == true)
    view.sidebarActions.undo?(try #require(view.sidebarModel.undo?.banner))
    await wait { srv.count("PATCH", pathA) == beforeArch + 2 }
    let restored = try srv.lastPatch(pathA)
    chk(restored["archived"] as? Bool == false, view.sidebarModel.undo == nil)
    sess.tabs.showChat("conv_a")
    acts.delete?(try summary(sess, "conv_b"))
    await wait { list.editError != nil }
    #expect(sess.tabs.groups["conv_b"] != nil)
    acts.delete?(rowA)
    acts.deleteWithBranch?(try summary(sess, "conv_c"), true)
    await wait { sess.tabs.groups["conv_a"] == nil && sess.tabs.groups["conv_c"] == nil }
    chk(sess.tabs.groups["conv_b"] != nil, srv.has("DELETE", "/v1/sessions/conv_c"))
  }

  @Test func refusedDropsAndArchivesRetry() async throws {
    let srv = threeSessionServer()
    srv.err(pathA, method: "PATCH")
    let (view, sess) = try await opened(srv)
    let list = sess.connection.sessionList
    for (idx, (act, title)) in [
      (SidebarDropAction.move(to: project, unpin: true), "Could Not Move the Session"),
      (.ungroup(unpin: true), "Could Not Move the Session"),
      (.pin(slotOf: nil), "Could Not Pin the Session"), (.unpin, "Could Not Unpin the Session"),
    ].enumerated() {
      view.drop(try summary(sess), act)
      await wait(title) { list.editRetry != nil }
      chk(list.editRetry?.title == title, srv.count("PATCH", pathA) == idx + 1)
      if idx == 3 {
        let sent = srv.count("PATCH", pathA)
        list.editRetry?.run()
        await wait { srv.count("PATCH", pathA) == sent + 1 }
      }
      list.dismissEditError()
    }
    let gate = srv.hold(pathA, method: "PATCH")
    defer { gate.release() }
    for id in ["conv_b", "conv_a"] { sess.tabs.showChat(id) }
    view.edit(.archive(["conv_a"], true))
    #expect(view.sidebarModel.undo != nil)
    await wait { gate.arrivals == 1 }
    #expect(sess.tabs.page == .session("conv_b"))
    await wait { !list.visible.contains { $0.id == "conv_a" } }
    gate.release()
    await wait { list.editRetry != nil }
    chk(
      list.editRetry?.title == "Could Not Archive the Session", view.sidebarModel.undo == nil,
      list.editError?.message.contains("nope") == true, sess.tabs.groups["conv_a"] != nil,
      sess.tabs.page == .session("conv_a"))
    srv.patch(pathA, archivedRow("conv_a"))
    list.editRetry?.run()
    await wait { sess.tabs.groups["conv_a"] == nil }
    chk(list.editError == nil, view.sidebarModel.undo?.banner?.kind == .archived(count: 1))
    let multi = threeSessionServer()
    multi.patch(pathA, archivedRow("conv_a"))
    multi.err("/v1/sessions/conv_b", method: "PATCH")
    multi.patch("/v1/sessions/conv_c", archivedRow("conv_c"))
    let (mView, mSess) = try await opened(multi)
    let mList = mSess.connection.sessionList
    for id in ["conv_a", "conv_b", "conv_c"] { mSess.tabs.showChat(id) }
    mView.edit(.archive(["conv_a", "conv_b", "conv_c"], true))
    #expect(mView.sidebarModel.undo?.banner?.kind == .archived(count: 3))
    await wait { mList.editRetry != nil }
    chk(
      mSess.tabs.groups["conv_a"] == nil, mSess.tabs.groups["conv_b"] != nil,
      mSess.tabs.groups["conv_c"] == nil, mView.sidebarModel.undo == nil)
    multi.patch("/v1/sessions/conv_b", archivedRow("conv_b"))
    mList.editRetry?.run()
    await wait { mSess.tabs.groups["conv_b"] == nil }
    chk(
      multi.count("PATCH", pathA) == 1, multi.count("PATCH", "/v1/sessions/conv_b") == 2,
      mView.sidebarModel.undo?.banner?.kind == .archived(count: 1))
  }

  @Test func worktreeForkProjectMenuAndAdapterDefaults() async throws {
    let (srv, pathW) = (threeSessionServer(), "/v1/sessions/conv_w")
    let wtRow =
      #"{"id":"conv_w","status":"idle","created_at":1,"updated_at":40,"host_id":"mac","workspace":"/wt","permission_level":4,"git_branch":"feature","agent_id":"ag_claude"}"#
    let noAgent = sessionRow("conv_no", host: "mac", workspace: "/w", updatedAt: 10)
    srv.list("/v1/sessions", [wtRow, noAgent])
    srv.routeAll([
      (pathW, nil, wtRow), ("/v1/sessions/conv_no", nil, noAgent),
      ("/v1/projects/p1", "PATCH", #"{"id":"p1","name":"Renamed"}"#),
      ("/v1/projects/p1", "DELETE", #"{"deleted":true}"#), ("/v1/projects/order", "PUT", "{}"),
    ])
    srv.post(
      "\(pathW)/fork", #"{"id":"conv_f","status":"idle","created_at":5,"permission_level":4}"#, 201)
    srv.post("/v1/projects", #"{"id":"p2","name":"Beta"}"#, 201)
    let (view, sess) = try await opened(srv)
    view.beginSidebarFork("conv_w")
    await wait { view.sidebarModel.fork.viewState != nil }
    view.sidebarForkActions.forkWith(
      ForkChoices(agentID: "ag_claude", directory: "/wt", start: false, hostID: "mac"))
    await wait { sess.tabs.groups["conv_f"] != nil }
    view.beginSidebarFork("conv_no")
    #expect(sess.connection.sessionList.editError?.message == "This session has no agent to fork.")
    let acts = view.sidebarActions
    acts.createProject?("Beta", nil, try summary(sess, "conv_w"))
    acts.createProject?("Gamma", nil, nil)
    acts.renameProject?(project, "Renamed", nil)
    acts.reorderProjects?([project])
    acts.setProjectSort?(.manual)
    acts.setProjectSort?(.alphabetical)
    acts.deleteProject?(project)
    await wait {
      srv.count("POST", "/v1/projects") == 2
        && (try? srv.lastPatch(pathW)["project_id"] as? String) == "p2"
        && srv.has("PATCH", "/v1/projects/p1") && srv.has("PUT", "/v1/projects/order")
        && srv.has("DELETE", "/v1/projects/p1")
    }
    srv.info(#""archive_worktree_cleanup":true"#)
    _ = await sess.connection.pages?.loadOffered()
    let key = GitPreferences.deleteWorktreesOnArchiveKey
    UserDefaults.standard.removeObject(forKey: key)
    defer { UserDefaults.standard.removeObject(forKey: key) }
    view.requestArchive(["conv_w"], archived: true)
    let (req, beforeArch) = (
      try #require(view.sidebarModel.archiveRequest), srv.count("PATCH", pathW)
    )
    view.archiveAnswered(req, delete: true, remember: true)
    await wait { srv.count("PATCH", pathW) == beforeArch + 1 }
    let arch = try srv.lastPatch(pathW)
    let defs = try scratchDefaults()
    let opts = SessionDisplayOptions(show: .mine, groupBy: .harness, details: [.branch])
    let switching = ServerSwitching(
      servers: try ["\(localBase)/", localBase, "https://omni.example.com"].map(testURL),
      organizationServers: [try testURL("https://OMNI.example.com/")], switchTo: { _ in },
      addServer: {})
    chk(
      req.worktreeSessionIDs == ["conv_w"], UserDefaults.standard.string(forKey: key) == "true",
      arch["archived"] as? Bool == true, arch["delete_worktree"] as? Bool == true,
      SidebarDisplayDefaults.load(defs) == SessionDisplayOptions(),
      run(defs) { SidebarDisplayDefaults.save(opts, $0) }.object(
        forKey: SidebarDisplayDefaults.key) != nil,
      SidebarDisplayDefaults.load(defs) == opts,
      run(defs) { $0.set(Data("nope".utf8), forKey: SidebarDisplayDefaults.key) }.data(
        forKey: SidebarDisplayDefaults.key) != nil,
      SidebarDisplayDefaults.load(defs) == SessionDisplayOptions(),
      switching.choices.map(\.id) == [localBase, "https://omni.example.com"],
      switching.choices.map(\.isOrganization) == [false, true])
  }
}

@Suite("Sidebar state memo and benchmarks")
struct SidebarBenchmarks {
  nonisolated static let isEnabled = ProcessInfo.processInfo.environment["OMNIGENT_BENCH"] != nil
  private typealias Change = (step: String, apply: (SessionListStore) -> Void)
  private static let plain = SessionDisplayOptions()
  private static let byStatus = SessionDisplayOptions(groupBy: .status)
  private static let sample = sessions(8)
  static let projects = (0..<6).map {
    ProjectSummary(id: "p\($0)", name: "Project \($0)", icon: nil)
  }
  static func sessions(_ count: Int) -> [OmnigentCoreFFI.SessionSummary] {
    (0..<count).map { idx in
      Fix.summary(
        "s\(idx)", title: "Fix the cache #\(idx)", updatedAt: Int64(10_000 - idx),
        workspace: "/Users/me/src/repo\(idx % 9)", agentName: "mock-model", permission: 4,
        editable: true, createdAt: Int64(5_000 - idx), owner: "me",
        projectID: idx % 5 == 4 ? nil : "p\(idx % 6)")
    }
  }
  static func list(_ count: Int) -> SessionListStore {
    let list = SessionListStore()
    (list.viewerID, list.projects) = ("me", projects)
    list.apply(.reset(sessions: sessions(count)))
    return list
  }
  private func state(
    _ memo: SidebarStateMemo, _ list: SessionListStore, _ disp: SessionDisplayOptions = Self.plain
  ) -> SidebarViewState { memo.state(list: list, display: disp, server: nil) }
  private func fresh(_ list: SessionListStore, _ disp: SessionDisplayOptions = Self.plain)
    -> SidebarViewState
  { SidebarAdapter.state(list: list, display: disp, server: nil) }
  private static func row(
    _ idx: Int, _ edit: (inout OmnigentCoreFFI.SessionSummary) -> Void
  ) -> SessionListChange {
    var item = sample[idx]
    edit(&item)
    return .upsert(sessions: [item])
  }
  private static func needsRow(_ idx: Int, _ pending: UInt32) -> SessionListChange {
    row(idx) { ($0.status, $0.pendingRequests) = (.needsResponse, pending) }
  }
  private static let ownChanges: [Change] = [
    ("preview", { $0.apply(row(3) { $0.preview = "A new message" }) }),
    (
      "goal",
      {
        $0.apply(
          row(3) { $0.goalObservation = .init(source: "codex-native", reportedAt: 1, goal: nil) })
      }
    ),
    ("title", { $0.apply(row(3) { $0.title = "Renamed" }) }), ("unread", { $0.unreadIDs = ["s2"] }),
    ("draft", { $0.setDraft("s1", true) }),
    ("status", { $0.apply(row(3) { $0.status = .running }) }),
    ("request", { $0.apply(needsRow(3, 2)) }),
  ]
  private static let moves: [Change] = [
    ("reorder", { $0.apply(row(5) { $0.updatedAt = 20_000 }) }),
    ("pin", { $0.apply(row(6) { $0.isPinned = true }) }),
    ("search", { $0.searchText = "#1" }), ("clear", { $0.searchText = "" }),
    ("filter", { $0.filter = .running }), ("all", { $0.filter = .all }),
    ("remove", { $0.apply(.remove(ids: ["s7"])) }),
    ("projects", { $0.projects = Array(projects.prefix(2)) }),
    ("page", { $0.paging.pagingChanged(hasMore: true, isLoading: false) }),
  ]

  @Test func memoParityCachingSwitchAndLiveRows() {
    for disp in [
      Self.plain, Self.byStatus, .init(groupBy: .updated), .init(groupBy: .created),
      .init(groupBy: .harness), .init(sortBy: .created), .init(show: .mine),
    ] {
      let (list, memo) = (Self.list(8), SidebarStateMemo())
      for change in Self.ownChanges + Self.moves {
        change.apply(list)
        let (kept, live) = (state(memo, list, disp), SidebarAdapter.live(list))
        chk(kept == fresh(list, disp), live.counts() == kept.counts)
        for item in kept.list.sessions { #expect(live.row(item.id, true) == kept.rowContent(item)) }
      }
    }
    let (list, memo) = (Self.list(8), SidebarStateMemo())
    let first = state(memo, list)
    list.apply(.upsert(sessions: [Self.sample[3]]))
    chk(state(memo, list) == first, memo.builds == 1)
    for (more, loading) in [(true, false), (true, true), (false, false)] {
      list.paging.pagingChanged(hasMore: more, isLoading: loading)
      let paged = state(memo, list)
      chk(paged.paging.hasMore == more, paged.paging.isLoading == loading)
    }
    chk(memo.builds == 1, state(memo, list) == first)
    let read = { _ = state(memo, list) }
    for change in Self.ownChanges { #expect(!notifies(read) { change.apply(list) }) }
    chk(
      state(memo, list).list.sessions.contains { $0.title == "Renamed" },
      memo.builds == 1 + Self.ownChanges.count { $0.step != "draft" })
    for change in Self.moves { #expect(notifies(read) { change.apply(list) }) }
    let byStatusCnt = state(memo, list, Self.byStatus).list.sessions.count
    let (beforeSw, list2) = (memo.builds, Self.list(4))
    let read2 = { _ = state(memo, list2, Self.byStatus) }
    read2()
    chk(
      byStatusCnt == 7, memo.builds == beforeSw + 1,
      !notifies(read2) { list.apply(Self.row(2) { $0.status = .running }) })
    read2()
    chk(
      memo.builds == beforeSw + 1,
      notifies(read2) { list2.apply(Self.row(1) { $0.status = .running }) },
      state(memo, list2, Self.byStatus).list.sessions.count == 4, memo.builds == beforeSw + 2)
    list2.apply(.reset(sessions: Self.sessions(4)))
    let live = SidebarAdapter.live(list2)
    let (run, needs, inbox) = (
      { _ = live.filterCount(.running) }, { _ = live.filterCount(.needsResponse) },
      { _ = live.inboxBadge() }
    )
    func obs(_ reads: [() -> Void], _ edit: () -> Void) -> Bool {
      notifies({ for rdr in reads { rdr() } }, edit)
    }
    chk(
      !obs([inbox, needs]) { list2.apply(Self.row(1) { $0.status = .running }) },
      live.filterCount(.running) == 1,
      obs([run]) { list2.apply(Self.row(1) { $0.status = .idle }) },
      !obs([run, needs]) { list2.unreadIDs = ["s2"] }, live.inboxBadge() == "1",
      obs([inbox]) { list2.unreadIDs = [] }, obs([needs]) { list2.apply(Self.needsRow(2, 1)) },
      live.filterCount(.needsResponse) == 1, live.inboxBadge() == "1")
    list2.apply(.reset(sessions: Self.sessions(4)))
    list2.unreadIDs = []
    let (shown, noDraft, readCnt) = (
      { _ = live.row("s1", true) }, { _ = live.row("s1", false) }, { _ = live.counts() }
    )
    chk(
      live.row("gone", true) == nil,
      !obs([shown]) { list2.apply(Self.row(2) { $0.preview = "Other" }) },
      obs([shown]) { list2.apply(Self.row(1) { $0.preview = "Mine" }) },
      live.row("s1", true)?.session.preview == "Mine",
      !obs([noDraft]) { list2.setDraft("s1", true) },
      live.row("s1", false)?.info.hasDraft == false, live.row("s1", true)?.info.hasDraft == true,
      obs([shown]) { list2.setDraft("s1", false) }, !obs([shown]) { list2.unreadIDs = ["s2"] },
      obs([shown]) { list2.unreadIDs = ["s1", "s2"] }, live.row("s1", true)?.isUnread == true,
      !obs([readCnt]) { list2.apply(Self.row(2) { $0.preview = "Again" }) },
      obs([readCnt]) { list2.apply(Self.needsRow(1, 2)) }, live.row("s1", true)?.requests == 2,
      live.row("s2", true)?.requests == nil,
      live.counts() == SidebarCounts(inbox: 3, filters: [.running: 0, .needsResponse: 1]))
  }

  @Test func directoryDraftGroupingAndLiveInvalidation() {
    let (list, dirMemo, draftMemo) = (Self.list(8), SidebarStateMemo(), SidebarStateMemo())
    func dir(_ avail: Bool) -> [SessionProject] {
      dirMemo.state(list: list, display: Self.byStatus, server: nil, hasProjectDirectory: avail)
        .projects
    }
    chk(
      dir(false).isEmpty, !dir(true).isEmpty, !dir(true).isEmpty, dirMemo.builds == 2,
      dir(false).isEmpty)
    var filters = SidebarSessionFilters()
    filters.status = "Draft"
    let readFilt = {
      draftMemo.state(list: list, display: Self.plain, savedFilters: filters, server: nil)
    }
    let readVoid = { _ = readFilt() }
    for hasDraft in [true, false] {
      #expect(notifies(readVoid) { list.setDraft("s1", hasDraft) })
      let cur = readFilt()
      chk(
        filters.matching(cur).map(\.id) == (hasDraft ? ["s1"] : []), draftMemo.builds == 1,
        cur == fresh(list, cur.display))
    }
    list.apply(Self.row(1) { $0.status = .running })
    chk(!notifies(readVoid) { list.setDraft("s1", true) }, filters.matching(readFilt()).isEmpty)
    list.apply(.reset(sessions: Self.sample))
    list.setDraft("s1", false)
    let statusMemo = SidebarStateMemo()
    let readStatus = { _ = state(statusMemo, list, Self.byStatus) }
    readStatus()
    func told(_ step: String) -> Bool {
      notifies(readStatus) { Self.ownChanges.first { $0.step == step }?.apply(list) }
    }
    chk(
      !told("preview"), !told("title"), told("unread"), told("draft"), told("status"),
      !notifies(readStatus) { list.setDraft("s3", true) }, told("request"),
      !notifies(readStatus) { list.apply(Self.needsRow(3, 1)) })
    func dated(_ ago: Int64 = 60) -> [OmnigentCoreFFI.SessionSummary] {
      let now = Int64(Date().timeIntervalSince1970)
      var rows = Self.sessions(3)
      (rows[0].updatedAt, rows[1].updatedAt, rows[2].updatedAt) = (
        now, now - ago, now - 40 * 86_400
      )
      return rows
    }
    let (datedList, older) = (Self.list(3), dated(10 * 86_400)[1])
    var talks = dated()[1]
    talks.preview = "A new message"
    for disp in [SessionDisplayOptions(groupBy: .updated), Self.plain, .init(groupBy: .harness)] {
      datedList.apply(.reset(sessions: dated()))
      let memo = SidebarStateMemo()
      let readDisp = { _ = state(memo, datedList, disp) }
      readDisp()
      let place = datedList.placementRevision
      if disp.groupBy == .updated {
        #expect(!notifies(readDisp) { datedList.apply(.upsert(sessions: [talks])) })
      }
      let hit = notifies(readDisp) { datedList.apply(.upsert(sessions: [older])) }
      chk(
        hit == (disp.groupBy == .updated), datedList.placementRevision == place,
        state(memo, datedList, disp) == fresh(datedList, disp))
    }
  }

  @Test("benchmark: sidebar state for 650 sessions", .enabled(if: isEnabled))
  func sidebarState() {
    let (rows, list, memo, clock) = (
      Self.sessions(650), Self.list(650), SidebarStateMemo(), ContinuousClock()
    )
    _ = state(memo, list)
    func per(_ body: (Int) -> Void) -> Duration {
      clock.measure { for idx in 0..<20 { body(idx) } } / 20
    }
    let times = [
      per { _ in _ = fresh(list) }, per { _ in _ = state(memo, list) },
      per { _ in list.apply(.upsert(sessions: [rows[10]])) },
      per { idx in
        var item = rows[10]
        item.updatedAt = Int64(20_000 + idx)
        list.apply(.upsert(sessions: [item]))
      }, per { _ in _ = list.needsResponse },
    ]
    print("bench 650: \(times)")
  }
}
