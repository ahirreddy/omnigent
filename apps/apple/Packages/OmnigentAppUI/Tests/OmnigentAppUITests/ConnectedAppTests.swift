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

@MainActor @Suite("Connected window", .serialized, .timeLimit(.minutes(1)))
struct ConnectedAppTests {
  private typealias Screen = OffscreenWindow<NSView>
  private func openWindow(
    session: ServerSession, selection: WindowSelection,
    context: TabWindowContext = TabWindowContext()
  ) -> Screen {
    let root = ServerRootView(
      session: session, selection: selection.binding, openInNewWindow: nil, tabContext: context,
      serverSwitching: nil)
    return OffscreenWindow(root.makeView(in: .init()), width: 1200, height: 800)
  }
  private func waitForComposer(_ screen: Screen, pending: Bool) async {
    await settle(screen, until: "editor focus") {
      ((try? screen.shows("Apply the sample design?")) == true) == pending
        && (screen.window.firstResponder as? NSTextView)?.isEditable == true
    }
  }

  @Test func navigationPagesBannersPendingRequestSplitAndApproval() async throws {
    let session = try await connectedDemo()
    let selection = WindowSelection()
    let screen = openWindow(session: session, selection: selection)
    defer { screen.close() }
    let tabs = session.tabs
    for text in [
      "Native mobile design", "Choose the first release", "Project notes", "Offline demo",
    ] { try await settle(screen, untilShowing: text, contains: true) }
    let rows = screen.allViews.filter { String(describing: type(of: $0)) == "ListTableRowView" }
    try screen.click(try #require(rows.last))
    await settle(screen, until: "open") {
      selection.page == .session("demo-notes")
        && session.connection.conversations["demo-notes"] != nil
    }
    #expect(tabs.current?.tabs.map(\.content) == [.chat(sessionID: "demo-notes")])
    #expect(session.openSessionIDs.contains("demo-notes"))
    for text in [
      "You can read this session but not send.", "This shared session is read-only.",
    ] { try await settle(screen, untilShowing: text) }
    tabs.open(.newTab)
    await settle(screen, until: "new tab") { tabs.current?.tabs.count == 2 }
    let chosen = tabs.current?.selectedID
    selection.page = .session("demo-question")
    await settle(screen, until: "question") { tabs.page == .session("demo-question") }
    #expect(tabs.current?.tabs.map(\.content) == [.chat(sessionID: "demo-question")])
    selection.page = .session("demo-notes")
    await settle(screen, until: "notes") { tabs.page == .session("demo-notes") }
    #expect(tabs.current?.tabs.count == 2 && tabs.current?.selectedID == chosen)
    selection.page = .newSession
    try await settle(screen, untilShowing: "What should we build?")
    #expect(tabs.page == .newSession && tabs.current == nil)
    let err = CoreError.InvalidState(message: "The disk is on fire")
    session.connection.issues.append(CoreIssue(id: 1, scope: .connection, error: err))
    try await settle(screen, untilShowing: "The disk is on fire")
    session.connection.dismissIssues()
    await settle(screen, until: "dismissed") { (try? screen.shows("The disk is on fire")) == false }
    let showsHome = try screen.shows("What should we build?")
    #expect(showsHome)
    for (page, heading) in [
      (SidebarDestination.inbox, "2 need you"), (.canvas, "Canvas is not enabled on this server"),
      (.automations, "Couldn’t load automations."), (.usage, "Failed to load usage data"),
    ] {
      selection.page = page
      try await settle(screen, untilShowing: heading)
      let visible = try screen.shows(heading)
      #expect(tabs.page == page && tabs.current == nil && visible)
    }
    selection.page = .session("demo-design")
    for marker in [
      "Apply the sample design?", "Help me make the mobile session screen easier to scan.",
      "1 request needs you",
    ] { try await settle(screen, untilShowing: marker) }
    await waitForComposer(screen, pending: true)
    let conv = try #require(session.connection.conversations["demo-design"])
    #expect(conv.decisions.cards.count == 1)
    try screen.type("ship it")
    await settle(screen, until: "keys") { conv.composer.text == "ship it" }
    try screen.press(keyCode: 36, characters: "\r")
    try await settle(
      screen, untilShowing: "Respond to the pending request before sending a message.")
    #expect(conv.composer.text == "ship it")
    let store = try #require(tabs.current)
    let inbox = store.open(.inbox)
    store.show(inbox.id, in: .trailing)
    try await settle(screen, untilShowing: "Inbox")
    #expect(store.splitState != nil)
    store.close(inbox.id)
    await settle(screen, until: "split close") { store.splitState == nil }
    let win = screen.activeWindow
    let keyDown = try #require(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: .command,
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber,
        context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false,
        keyCode: 36))
    let handled = win.performKeyEquivalent(with: keyDown)
    screen.settle(0.02)
    #expect(handled)
    await settle(screen, until: "answer") { conv.decisions.cards.isEmpty }
    await waitForComposer(screen, pending: false)
    conv.composer.text = ""
    try screen.type("ship it")
    await settle(screen, until: "typed") { conv.composer.text == "ship it" }
    try screen.press(keyCode: 36, characters: "\r")
    await settle(screen, until: "sent") { conv.composer.text.isEmpty }
    try await settle(screen, untilShowing: "ship it")
    tabs.removeSessions(["demo-design"])
    await settle(screen, until: "page clear") { selection.page != .session("demo-design") }
    let noSelection = try screen.shows("No Session Selected")
    #expect(tabs.groups["demo-design"] == nil && noSelection)
  }

  @Test func windowRestorationAndRenderTally() async throws {
    try await withTempDir("connected-restore") { folder in
      let winID = UUID()
      let demo = "demo-design"
      let makeCtx = {
        TabWindowContext(
          window: winID, persistence: TabPersistence(directory: folder, debounce: .milliseconds(1)))
      }
      do {
        let session = try await connectedDemo()
        let selection = WindowSelection(.session(demo))
        let screen = openWindow(session: session, selection: selection, context: makeCtx())
        defer { screen.close() }
        await settle(screen, until: "tabs") { session.tabs.current != nil }
        session.tabs.open(.newTab)
        let chat = try #require(session.tabs.current?.tabs.first?.id)
        session.tabs.current?.select(chat)
        selection.page = .inbox
        await settle(screen, until: "inbox") { session.tabs.page == .inbox }
        selection.page = .session(demo)
        let server = try #require(session.connection.connectedServer?.baseUrl)
        await settle(screen, until: "saved") {
          let saved = TabPersistence(directory: folder)
          let tabs = saved.savedTabs(session: demo, server: server, for: UUID())
          return saved.claim(window: winID, server: server) == .session(demo)
            && tabs?.tabs.map(\.content) == [.chat(sessionID: demo), .newTab]
            && tabs?.selectedID == chat
        }
      }
      let session = try await connectedDemo()
      let selection = WindowSelection()
      let screen = openWindow(session: session, selection: selection, context: makeCtx())
      defer { screen.close() }
      await settle(screen, until: "saved page") { selection.page != nil }
      #expect(selection.page == .session(demo))
      #expect(session.tabs.current?.tabs.map(\.content) == [.chat(sessionID: demo), .newTab])
      #expect(session.tabs.current?.selected?.content == .chat(sessionID: demo))
    }
    #if DEBUG
      let renderSession = try await signedInSession(threeSessionServer())
      let renderScreen = openWindow(
        session: renderSession, selection: WindowSelection(.session("conv_a")))
      defer { renderScreen.close() }
      await pause(renderScreen, .milliseconds(200))
      let group = renderSession.tabs.group("conv_a")
      let chat = try #require(group.tabs.first)
      group.open(.sideChatSession(parentID: "conv_a", childID: "conv_b"))
      await settle(renderScreen, until: "side chat") {
        renderSession.connection.conversations["conv_b"] != nil
      }
      await pause(renderScreen, .milliseconds(300))
      let renders = RenderTally.recording {
        group.select(chat.id)
        renderScreen.settle(0)
      }
      #expect(group.selectedID == chat.id && renders["screen", default: 0] <= 1)
    #endif
  }

  @Test func sessionGridFocusPersistenceAndArrangement() throws {
    func makeGroups(_ defaults: UserDefaults, account: String? = nil) -> SessionTabGroups {
      let groups = SessionTabGroups()
      groups.gridLibrary = SessionGridLibrary(defaults: defaults)
      if let account { groups.useGrids(account: account) }
      return groups
    }
    let defaults = try scratchDefaults()
    let tabs = makeGroups(defaults)
    tabs.show(.session("a"))
    tabs.gridSplit("b", beside: "a", edge: .right)
    #expect(tabs.savedGrids.isEmpty)
    tabs.useGrids(account: "viewer-one")
    tabs.setViewMode(.terminal, for: "a")
    tabs.gridSplit("b", beside: "a", edge: .right)
    let id = try #require(tabs.currentGrid?.id)
    #expect(tabs.currentGrid?.sessions == ["a", "b"] && tabs.currentSessionID == "b")
    #expect(tabs.liveSessionIDs.isSuperset(of: ["a", "b"]))
    tabs.shownPanel.value = true
    tabs.focusGridCell("a")
    #expect(tabs.currentSessionID == "a" && tabs.shownPanel.value)
    tabs.shownPanel.value = false
    tabs.focusGridCell("b")
    #expect(tabs.shownPanel.value)
    tabs.focusGridCell("a")
    #expect(!tabs.shownPanel.value)
    tabs.renameGrid(id, to: "  Investigation  ")
    let restored = makeGroups(defaults, account: "viewer-two")
    #expect(restored.savedGrids.isEmpty)
    restored.useGrids(account: "viewer-one")
    restored.show(.grid(id))
    #expect(restored.currentGrid?.name == "Investigation" && restored.currentSessionID == "a")
    #expect(restored.viewMode("a") == .terminal)
    restored.stepGridCell(1)
    #expect(restored.currentSessionID == "b")
    tabs.useGrids(account: "viewer-three")
    tabs.show(.session("a"))
    for (sess, beside, edge) in [
      ("b", "a", TabPaneEdge.left), ("c", "a", .above), ("d", "c", .below),
      ("e", "a", .right),
    ] { tabs.gridSplit(sess, beside: beside, edge: edge) }
    #expect(tabs.currentGrid?.sessions == ["b", "c", "d", "a"])
    tabs.moveGridCell("a", beside: "b", edge: nil)
    #expect(tabs.currentGrid?.sessions == ["a", "c", "d", "b"])
    tabs.focusGridCell("d")
    tabs.shownPanel.value = true
    tabs.removeSessions(["d"])
    #expect(tabs.currentSessionID == "c" && tabs.shownPanel.value)
    #expect(tabs.currentGrid?.lastActive == "c" && tabs.currentGrid?.sessions == ["a", "c", "b"])
    tabs.removeGridCell("c")
    #expect(tabs.currentSessionID == "b" && tabs.shownPanel.value)
    #expect(tabs.currentGrid?.lastActive == "b")
    tabs.moveGridCell("a", beside: "b", edge: .below)
    let rowTree = PaneLayout.split(
      axis: .rows, ratio: 0.5, first: .pane("b"), second: .pane("a"))
    #expect(tabs.currentGrid?.layout == rowTree)
    tabs.removeGridCell("b")
    #expect(tabs.page == .session("a") && tabs.savedGrids.isEmpty)
    #expect(!tabs.history.back.contains { if case .grid = $0 { true } else { false } })
    #expect(tabs.group("b").tabs.first?.content == .chat(sessionID: "b"))
  }
}

@MainActor @Suite("New session screen", .serialized, .timeLimit(.minutes(1)))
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
    let row = sessionRow("conv_a", host: "mac", workspace: "/work/recent", updatedAt: 5)
    srv.routeGet([
      "/v1/sessions": #"{"object":"list","data":[\#(row)],"has_more":false}"#,
      "/v1/sessions/conv_new": Self.newRow,
    ])
    srv.post("/v1/sessions/conv_new/events", #"{"queued":false}"#, 202)
    return srv
  }
  private func editable(_ screen: OffscreenWindow<NSView>) throws -> NSTextView {
    try #require(screen.allViews.compactMap { $0 as? NSTextView }.first { $0.isEditable })
  }
  private func typeAndStart(
    _ screen: OffscreenWindow<NSView>, _ srv: AppServer, count: Int
  ) async throws -> [String: Any] {
    let editor = try editable(screen)
    try screen.click(editor)
    if editor.string.isEmpty { try screen.type("hello") }
    try screen.press(keyCode: 36, characters: "\r")
    await settle(screen, until: "post \(count)") { srv.count("POST", "/v1/sessions") == count }
    return try #require(try srv.posted("/v1/sessions").last)
  }
  private func pick(
    _ title: String, from id: String, in screen: OffscreenWindow<NSView>
  ) async throws {
    let popup = try await menu(screen, at: try center(of: id, in: screen), offering: title)
    try screen.choose(title, in: popup)
  }

  @Test func defaultsMenusConnectHostErrorsAndOfflineHosts() async throws {
    let srv = startableServer()
    SystemSideEffects.install()
    SystemSideEffects.reset()
    let conn = try await signedInStore(srv, listLoaded: true)
    let opened = Opened()
    let form = try isolatedForm()
    let view = NewSessionContainer(connection: conn, form: form) { opened.sessions.append($0) }
    let screen = OffscreenWindow(view.makeView(in: .init()), width: 900, height: 700)
    defer { screen.close() }
    await settle(screen, until: "fs") { srv.has("GET", "/v1/hosts/mac/filesystem") }
    await settle(screen, until: "ready") {
      !form.folder.isEmpty && (screen.window.firstResponder as? NSTextView)?.isEditable == true
    }
    try await settle(screen, untilShowing: "recent")
    let showsMac = try screen.shows("mac")
    let showsRecent = try screen.shows("recent")
    #expect(showsMac && showsRecent)
    let first = try await typeAndStart(screen, srv, count: 1)
    await settle(screen, until: "open") { opened.sessions.count == 1 }
    let event = try #require(try srv.posted("/v1/sessions/conv_new/events").first)
    let shown = try screen.shownText()
    #expect(first["workspace"] as? String == "/work/recent" && first["host_id"] as? String == "mac")
    #expect(first["agent_id"] as? String == "ag_claude" && opened.sessions == ["conv_new"])
    #expect("\(event)".contains("hello") && shown.contains { $0.contains("What should we build?") })
    #expect(!shown.contains { $0.contains("hello") })
    try await pick("Full access", from: "composer-approval-mode", in: screen)
    try await settle(screen, untilShowing: "Full access")
    let second = try await typeAndStart(screen, srv, count: 2)
    let args = second["terminal_launch_args"] as? [String]
    #expect(args?.first == "--permission-mode" && args?.count == 2)
    await settle(screen, until: "second") { opened.sessions.count == 2 }
    try await pick("Codex", from: "composer-configuration", in: screen)
    await settle(screen, until: "model menu") {
      (try? center(of: "composer-model-menu", in: screen)) != nil
    }
    try await pick("codex-native-fast", from: "composer-model-menu", in: screen)
    await pause(screen)
    let third = try await typeAndStart(screen, srv, count: 3)
    await settle(screen, until: "third") { opened.sessions.count == 3 }
    #expect(third["agent_id"] as? String == "ag_codex")
    #expect(third["model_override"] as? String == "codex-native-fast")
    try await pick("Connect new host\u{2026}", from: "composer-host", in: screen)
    try await settle(screen, untilShowing: "Run this on the machine the agents should work on:")
    let showsThisMac = try screen.shows("Use This Mac")
    #expect(!showsThisMac)
    let hostsBefore = srv.count("GET", "/v1/hosts")
    try click("Done", in: screen)
    await settle(screen, until: "hosts reload") { srv.count("GET", "/v1/hosts") > hostsBefore }
    opened.sessions = []
    srv.post("/v1/sessions", #"{"detail":"folder is not allowed"}"#, 422)
    _ = try await typeAndStart(screen, srv, count: 4)
    try await settle(screen, untilShowing: "folder is not allowed")
    let editor = try editable(screen)
    #expect(editor.string == "hello" && opened.sessions.isEmpty)
    srv.post("/v1/sessions", Self.newRow, 201)
    srv.post("/v1/sessions/conv_new/events", #"{"detail":"nope"}"#, 422)
    _ = try await typeAndStart(screen, srv, count: 5)
    try await settle(screen, untilShowing: "Message not sent")
    #expect(opened.sessions.isEmpty && editor.string == "hello")
    try click("composer-delivery-error-dismiss", in: screen)
    await settle(screen, until: "dismiss open") { opened.sessions == ["conv_new"] }
    srv.post("/v1/sessions", #"{"detail":"gateway"}"#, 502)
    _ = try await typeAndStart(screen, srv, count: 6)
    try await Task.sleep(for: .milliseconds(150))
    try screen.press(keyCode: 36, characters: "\r")
    try await Task.sleep(for: .milliseconds(60))
    #expect(srv.count("POST", "/v1/sessions") == 6 && opened.sessions == ["conv_new"])
    let offline = newSessionServer(offline: ["mac", "box"])
    SystemSideEffects.reset()
    let offView = NewSessionContainer(
      connection: try await signedInStore(offline), form: try isolatedForm()
    ) { _ in }
    let offScreen = OffscreenWindow(offView.makeView(in: .init()), width: 900, height: 700)
    defer { offScreen.close() }
    await settle(offScreen, until: "focus") {
      (offScreen.window.firstResponder as? NSTextView)?.isEditable == true
    }
    try offScreen.type("hello")
    try offScreen.press(keyCode: 36, characters: "\r")
    try await Task.sleep(for: .milliseconds(60))
    let offShown = try offScreen.shownText()
    #expect(!offline.has("POST", "/v1/sessions"))
    #expect(offShown.contains { $0.contains("host") || $0.contains("Connect") })
  }

  @Test func formWiringWorkflowStartWorktreeSeedAndRepositoryProject() async throws {
    let srv = newSessionServer()
    srv.routeGet([
      "/v1/info":
        #"{"single_user":true,"accounts_enabled":false,"agent_install":true,"managed_sandboxes_enabled":true,"sandbox_providers":["modal"],"default_sandbox_provider":"modal","features":{"sandbox_profiles":true}}"#,
      "/v1/projects/p1": #"{"id":"p1","name":"Alpha","config":{"workspace":"/alpha"}}"#,
    ])
    let conn = try await signedInStore(srv)
    let creation = try #require(conn.creation())
    let form = try isolatedForm()
    await form.load(creation)
    form.sandboxes = conn.sandboxes()
    conn.sessionList.projects = [ProjectSummary(id: "p1", name: "Alpha", icon: nil)]
    let container = NewSessionContainer(connection: conn, form: form) { _ in }
    let opts = container.optionActions(creation)
    opts.selectFolder?("/work")
    opts.selectWorktree?(.new(branch: "feature", base: ""))
    #expect(form.selection.git?.branchName == "feature")
    let selectProject = try #require(opts.selectProject)
    selectProject("Alpha")
    await eventually("defaults") { form.folder == "/alpha" }
    #expect(form.project?.name == "Alpha")
    selectProject(nil)
    #expect(form.project == nil)
    selectProject("Gone")
    #expect(form.project == nil)
    let repo = SandboxRepoChoice(url: "https://github.com/acme/app")
    let profile = SandboxProfileOption(id: "p1", name: "Profile", revision: "1")
    opts.repositories?.setRepos([repo])
    opts.profiles?.select(profile)
    let extras = container.extraActions(creation)
    #expect(form.sandbox.repos == [repo] && form.sandbox.profile == profile)
    #expect(extras.createAgent != nil && extras.importAgentBundle != nil)
    form.isSandbox = true
    let sandExtras = container.extraActions(creation)
    let acts = container.actions(creation)
    acts.addAttachments?([.data(Data([1]), suggestedName: "a.png", contentType: .png)])
    acts.acknowledgeUncertainDelivery?()
    #expect(sandExtras.createAgent == nil && sandExtras.importAgentBundle == nil)
    #expect(form.attachmentChips(creation).map(\.title) == ["a.png"] && creation.phase == .editing)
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
      wfForm.isSandbox = sandbox
      wfForm.workflow = NewSessionWorkflow(launch: launch)
      var sel = wfForm.selection
      let start = wfForm.workflowStart(text: text, selection: &sel)
      #expect(expTitle == nil || start.title == expTitle)
      #expect(expMsg.isEmpty ? start.message.isEmpty : start.message.contains(expMsg))
      #expect(wfForm.workflow?.plannerDraft == expDraft && sel.workflowId == expWF)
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
        choice, folder: folder, isRepository: NewSessionAdapter.isRepository(wts),
        defaults: defs, previous: prev)
    }
    let fresh = seed()
    let existing = NewSessionWorktreeChoice.existing(.init(path: "/r-wt", branch: "wt"))
    let earlier = WorktreeSeed(folder: "/r", branch: "worktree-old")
    let kept = seed(prev: earlier)
    #expect(fresh.choice == .new(branch: "worktree-abcd1234", base: "main"))
    #expect(fresh.seed == WorktreeSeed(folder: "/r", branch: "worktree-abcd1234"))
    #expect(seed(existing).choice == existing && kept.choice == .none && kept.seed == earlier)
    #expect(seed(folder: "/s", prev: earlier).seed?.folder == "/s")
  }

  @Test func newProjectRepositoryChoicesAndClone() async throws {
    func opened(_ features: String, sandboxes: Bool = false) async throws
      -> (ConnectedServerView, AppServer)
    {
      let srv = threeSessionServer()
      let managed =
        sandboxes ? #","managed_sandboxes_enabled":true,"sandbox_providers":["modal"]"# : ""
      srv.routeGet([
        "/v1/info":
          #"{"single_user":true,"accounts_enabled":false,"features":{\#(features)}\#(managed)}"#,
        "/v1/hosts":
          #"{"hosts":[{"host_id":"mac","name":"Mac","status":"online"},{"host_id":"off","name":"Old","status":"offline"}]}"#,
      ])
      srv.routePost([
        "/v1/hosts/mac/repositories/clone": #"{"object":"repository","path":"/Users/me/app"}"#,
        "/v1/hosts/mac/directories": #"{"object":"directory","path":"/Users/me/Garden"}"#,
        "/v1/projects": #"{"id":"p9","object":"project","name":"Garden"}"#,
      ])
      let session = try await signedInSession(srv)
      _ = await session.connection.pages?.loadOffered()
      await session.connection.creation()?.loadCatalog()
      return (connectedView(session, WindowSelection()), srv)
    }
    let (view, srv) = try await opened(#""project_repository_creation":true"#, sandboxes: true)
    let acts = view.repositoryProjectActions()
    let picker = try #require(acts.repositoryPicker)
    let state = picker([SandboxRepoChoice(url: "https://github.com/org/app", branch: "main")])
    #expect(view.newProjectRunChoices.map(\.id) == ["mac", "__sandbox__:modal"])
    #expect(view.newProjectRunChoices.last?.isSandbox == true && acts.create != nil)
    #expect(state.maxRepos == 1 && state.repos.map(\.branch) == ["main"])
    #expect(acts.cloneDestination?("https://github.com/org/app.git") == "~/app")
    #expect(acts.problem?("", "main") == "Add the repository this branch belongs to.")
    var draft = ProjectRepositoryDraft()
    draft.targetID = "mac"
    draft.fromRepository = true
    draft.url = "https://github.com/org/app"
    draft.destination = "~/app"
    #expect(await acts.create?("Garden", nil, draft) == nil)
    let clone = try #require(try srv.posted("/v1/hosts/mac/repositories/clone").last)
    let proj = try #require(try srv.posted("/v1/projects").last)
    let cfg = try #require(proj["config"] as? [String: Any])
    #expect(clone["path"] as? String == "~/app" && cfg["workspace"] as? String == "/Users/me/app")
    #expect(cfg["host_id"] as? String == "mac")
    let (plain, _) = try await opened("")
    #expect(plain.newProjectRunChoices.isEmpty && plain.repositoryProjectActions().create == nil)
  }
}

@MainActor @Suite("Sidebar actions", .serialized, .timeLimit(.minutes(1)))
struct SidebarActionsTests {
  private let pathA = "/v1/sessions/conv_a"
  private let project = SessionProject(
    id: "p1", name: "Alpha", sessionIds: [], projectID: "p1", icon: nil)
  private func opened(_ srv: AppServer = threeSessionServer()) async throws
    -> (ConnectedServerView, ServerSession)
  {
    let session = try await signedInSession(srv)
    return (connectedView(session, WindowSelection()), session)
  }
  private func summary(_ session: ServerSession, _ id: String = "conv_a") throws
    -> OmnigentUIComponents.SessionSummary
  { OmnigentUIComponents.SessionSummary(try #require(session.connection.sessionList.session(id))) }
  private func pinLabel(_ edit: [String: Any]) -> String? {
    (edit["labels"] as? [String: Any])?["omnigent.pinned"] as? String
  }
  private func archivedRow(_ id: String) -> String {
    sessionRow(id, host: "mac", workspace: "/work/\(id)", updatedAt: 30, archived: true)
  }

  @Test func navigationFiltersLinksDropsMenuArchiveAndDelete() async throws {
    defer { UserDefaults.standard.removeObject(forKey: SidebarDisplayDefaults.key) }
    let srv = threeSessionServer()
    srv.routeAll([
      (pathA, "DELETE", #"{"deleted":true}"#),
      ("/v1/sessions/conv_c", "DELETE", #"{"deleted":true}"#),
    ])
    srv.json("/v1/sessions/conv_b", "DELETE", #"{"detail":"no"}"#, 422)
    let session = try await signedInSession(srv)
    let sel = WindowSelection(.session("conv_a"))
    let view = connectedView(session, sel)
    let list = session.connection.sessionList
    func edits(_ id: String = "conv_a") throws -> [[String: Any]] {
      try srv.patched("/v1/sessions/\(id)")
    }
    let nav = view.navigation(from: "conv_a")
    nav.nextSession?()
    #expect(sel.page == .session("conv_b"))
    nav.previousSession?()
    #expect(sel.page == .session("conv_c"))
    view.setDisplay(view.sidebarModel.display.with(show: .archived))
    #expect(list.filter == .archived && SidebarDisplayDefaults.load().show == .archived)
    view.setQuickFilter(nil)
    #expect(list.filter == .all && view.sidebarModel.display.show == .all)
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
    _ = await opener.open(try testURL("\(localBase)/settings/git"))
    _ = await opener.open(try testURL("https://example.com/"))
    #expect(browser.urls.count == 2 && browser.urls.last == URL(string: "https://example.com/"))
    let rowA = try summary(session, "conv_a")
    view.drop(rowA, .move(to: project, unpin: true))
    await eventually("move") { srv.count("PATCH", pathA) == 2 }
    let moveEdits = try edits()
    #expect(moveEdits.first?["project_id"] as? String == "p1")
    #expect(pinLabel(moveEdits.last ?? [:])?.isEmpty == true)
    for (drop, expEmpty, cnt) in [
      (SidebarDropAction.pin(slotOf: nil), false, 3), (.unpin, true, 4),
    ] {
      view.drop(rowA, drop)
      await eventually("drop \(cnt)") { srv.count("PATCH", pathA) == cnt }
      let lastEdit = try edits().last ?? [:]
      #expect(pinLabel(lastEdit)?.isEmpty == expEmpty)
    }
    view.drop(rowA, .none)
    view.drop(rowA, .pin(slotOf: "conv_b"))
    try await Task.sleep(for: .milliseconds(80))
    let before = srv.count("PATCH", pathA)
    let acts = view.sessionListActions
    acts.rename?(rowA, "Renamed")
    acts.setUnread?(rowA, true)
    acts.moveToProject?(rowA, project)
    acts.stop?(rowA)
    await eventually("acts") {
      srv.count("PATCH", pathA) == before + 2 && list.unreadIDs.contains("conv_a")
        && srv.has("POST", "\(pathA)/events")
    }
    let actEdits = try edits()
    #expect(actEdits.contains { $0["title"] as? String == "Renamed" })
    #expect(actEdits.contains { $0["project_id"] as? String == "p1" })
    srv.patch(pathA, archivedRow("conv_a"))
    let beforeArch = srv.count("PATCH", pathA)
    for id in ["conv_a", "conv_b", "conv_c"] { session.tabs.showChat(id) }
    view.edit(.archive(["conv_a"], true))
    #expect(view.sidebarModel.undo?.banner?.kind == .archived(count: 1))
    await eventually("arch leave") { session.tabs.groups["conv_a"] == nil }
    let arch = try #require(try edits().last)
    #expect(arch["archived"] as? Bool == true)
    view.sidebarActions.undo?(try #require(view.sidebarModel.undo?.banner))
    await eventually("undo") { srv.count("PATCH", pathA) == beforeArch + 2 }
    let restored = try edits().last
    #expect(restored?["archived"] as? Bool == false && view.sidebarModel.undo == nil)
    session.tabs.showChat("conv_a")
    acts.delete?(try summary(session, "conv_b"))
    await eventually("refused del") { list.editError != nil }
    #expect(session.tabs.groups["conv_b"] != nil)
    acts.delete?(rowA)
    acts.deleteWithBranch?(try summary(session, "conv_c"), true)
    await eventually("deleted") {
      session.tabs.groups["conv_a"] == nil && session.tabs.groups["conv_c"] == nil
    }
    #expect(session.tabs.groups["conv_b"] != nil && srv.has("DELETE", "/v1/sessions/conv_c"))
  }

  @Test func refusedDropsAndArchivesRetry() async throws {
    let srv = threeSessionServer()
    srv.patch(pathA, #"{"detail":"nope"}"#, 422)
    let (view, session) = try await opened(srv)
    let list = session.connection.sessionList
    for (idx, (act, title)) in [
      (SidebarDropAction.move(to: project, unpin: true), "Could Not Move the Session"),
      (.ungroup(unpin: true), "Could Not Move the Session"),
      (.pin(slotOf: nil), "Could Not Pin the Session"), (.unpin, "Could Not Unpin the Session"),
    ].enumerated() {
      view.drop(try summary(session), act)
      await eventually(title) { list.editRetry != nil }
      #expect(list.editRetry?.title == title && srv.count("PATCH", pathA) == idx + 1)
      if idx == 3 {
        let sent = srv.count("PATCH", pathA)
        list.editRetry?.run()
        await eventually("retried") { srv.count("PATCH", pathA) == sent + 1 }
      }
      list.dismissEditError()
    }
    let gate = srv.hold(pathA, method: "PATCH")
    defer { gate.release() }
    session.tabs.showChat("conv_b")
    session.tabs.showChat("conv_a")
    view.edit(.archive(["conv_a"], true))
    #expect(view.sidebarModel.undo != nil)
    await eventually("write") { gate.arrivals == 1 }
    #expect(session.tabs.page == .session("conv_b"))
    await eventually("hidden") { !list.visible.contains { $0.id == "conv_a" } }
    gate.release()
    await eventually("arch retry") { list.editRetry != nil }
    #expect(list.editRetry?.title == "Could Not Archive the Session")
    #expect(list.editError?.message.contains("nope") == true && view.sidebarModel.undo == nil)
    #expect(session.tabs.groups["conv_a"] != nil && session.tabs.page == .session("conv_a"))
    srv.patch(pathA, archivedRow("conv_a"))
    list.editRetry?.run()
    await eventually("retried arch") { session.tabs.groups["conv_a"] == nil }
    #expect(list.editError == nil && view.sidebarModel.undo?.banner?.kind == .archived(count: 1))
    let multi = threeSessionServer()
    multi.patch(pathA, archivedRow("conv_a"))
    multi.patch("/v1/sessions/conv_b", #"{"detail":"nope"}"#, 422)
    multi.patch("/v1/sessions/conv_c", archivedRow("conv_c"))
    let (mView, mSession) = try await opened(multi)
    let mList = mSession.connection.sessionList
    for id in ["conv_a", "conv_b", "conv_c"] { mSession.tabs.showChat(id) }
    mView.edit(.archive(["conv_a", "conv_b", "conv_c"], true))
    #expect(mView.sidebarModel.undo?.banner?.kind == .archived(count: 3))
    await eventually("partial") { mList.editRetry != nil }
    #expect(mSession.tabs.groups["conv_a"] == nil && mSession.tabs.groups["conv_b"] != nil)
    #expect(mSession.tabs.groups["conv_c"] == nil && mView.sidebarModel.undo == nil)
    multi.patch("/v1/sessions/conv_b", archivedRow("conv_b"))
    mList.editRetry?.run()
    await eventually("retry b") { mSession.tabs.groups["conv_b"] == nil }
    #expect(multi.count("PATCH", pathA) == 1 && multi.count("PATCH", "/v1/sessions/conv_b") == 2)
    #expect(mView.sidebarModel.undo?.banner?.kind == .archived(count: 1))
  }

  @Test func worktreeForkProjectMenuAndAdapterDefaults() async throws {
    let srv = threeSessionServer()
    let pathW = "/v1/sessions/conv_w"
    let wtRow =
      #"{"id":"conv_w","status":"idle","created_at":1,"updated_at":40,"host_id":"mac","workspace":"/wt","permission_level":4,"git_branch":"feature","agent_id":"ag_claude"}"#
    let noAgent = sessionRow("conv_no", host: "mac", workspace: "/w", updatedAt: 10)
    srv.routeAll([
      (
        "/v1/sessions", "GET", #"{"object":"list","data":[\#(wtRow),\#(noAgent)],"has_more":false}"#
      ),
      (pathW, nil, wtRow), ("/v1/sessions/conv_no", nil, noAgent),
      ("/v1/projects/p1", "PATCH", #"{"id":"p1","name":"Renamed"}"#),
      ("/v1/projects/p1", "DELETE", #"{"deleted":true}"#), ("/v1/projects/order", "PUT", "{}"),
    ])
    srv.post(
      "\(pathW)/fork", #"{"id":"conv_f","status":"idle","created_at":5,"permission_level":4}"#, 201)
    srv.post("/v1/projects", #"{"id":"p2","name":"Beta"}"#, 201)
    let (view, session) = try await opened(srv)
    view.beginSidebarFork("conv_w")
    await eventually("fork sheet") { view.sidebarForkPresented.wrappedValue }
    view.sidebarForkActions.forkWith(
      ForkChoices(agentID: "ag_claude", directory: "/wt", start: false, hostID: "mac"))
    await eventually("fork tab") { session.tabs.groups["conv_f"] != nil }
    view.beginSidebarFork("conv_no")
    let forkErr = session.connection.sessionList.editError?.message
    #expect(forkErr == "This session has no agent to fork.")
    let acts = view.sidebarActions
    acts.createProject?("Beta", nil, try summary(session, "conv_w"))
    acts.createProject?("Gamma", nil, nil)
    acts.renameProject?(project, "Renamed", nil)
    acts.reorderProjects?([project])
    acts.setProjectSort?(.manual)
    acts.setProjectSort?(.alphabetical)
    acts.deleteProject?(project)
    await eventually("projects") {
      srv.count("POST", "/v1/projects") == 2
        && (try? srv.patched(pathW).last?["project_id"] as? String) == "p2"
        && srv.has("PATCH", "/v1/projects/p1") && srv.has("PUT", "/v1/projects/order")
        && srv.has("DELETE", "/v1/projects/p1")
    }
    srv.json("/v1/info", #"{"single_user":true,"archive_worktree_cleanup":true}"#)
    _ = await session.connection.pages?.loadOffered()
    let key = GitPreferences.deleteWorktreesOnArchiveKey
    UserDefaults.standard.removeObject(forKey: key)
    defer { UserDefaults.standard.removeObject(forKey: key) }
    view.requestArchive(["conv_w"], archived: true)
    let req = try #require(view.sidebarModel.archiveRequest)
    let beforeArch = srv.count("PATCH", pathW)
    view.archiveAnswered(req, delete: true, remember: true)
    await eventually("arch") { srv.count("PATCH", pathW) == beforeArch + 1 }
    let arch = try #require(try srv.patched(pathW).last)
    #expect(req.worktreeSessionIDs == ["conv_w"])
    #expect(UserDefaults.standard.string(forKey: key) == "true")
    #expect(arch["archived"] as? Bool == true && arch["delete_worktree"] as? Bool == true)
    let defaults = try scratchDefaults()
    let opts = SessionDisplayOptions(show: .mine, groupBy: .harness, details: [.branch])
    #expect(SidebarDisplayDefaults.load(defaults) == SessionDisplayOptions())
    SidebarDisplayDefaults.save(opts, defaults)
    #expect(SidebarDisplayDefaults.load(defaults) == opts)
    defaults.set(Data("nope".utf8), forKey: SidebarDisplayDefaults.key)
    #expect(SidebarDisplayDefaults.load(defaults) == SessionDisplayOptions())
    let servers = try ["\(localBase)/", localBase, "https://omni.example.com"].map(testURL)
    let org = [try testURL("https://OMNI.example.com/")]
    let switching = ServerSwitching(
      servers: servers, organizationServers: org, switchTo: { _ in }, addServer: {})
    #expect(switching.choices.map(\.id) == [localBase, "https://omni.example.com"])
    #expect(switching.choices.map(\.isOrganization) == [false, true])
  }
}

@MainActor @Suite("Sidebar state memo and benchmarks")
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
      ConversationFixtures.summary(
        "s\(idx)", title: "Fix the cache #\(idx)", updatedAt: Int64(10_000 - idx),
        workspace: "/Users/me/src/repo\(idx % 9)", agentName: "mock-model", permission: 4,
        editable: true, createdAt: Int64(5_000 - idx), owner: "me",
        projectID: idx % 5 == 4 ? nil : "p\(idx % 6)")
    }
  }
  static func list(_ count: Int) -> SessionListStore {
    let list = SessionListStore()
    list.viewerID = "me"
    list.projects = projects
    list.apply(.reset(sessions: sessions(count)))
    return list
  }
  private static func state(
    _ memo: SidebarStateMemo, _ list: SessionListStore, _ disp: SessionDisplayOptions = plain
  ) -> SidebarViewState { memo.state(list: list, display: disp, server: nil) }
  private static func fresh(
    _ list: SessionListStore, _ disp: SessionDisplayOptions = plain
  ) -> SidebarViewState { SidebarAdapter.state(list: list, display: disp, server: nil) }
  private static func row(
    _ idx: Int, _ edit: (inout OmnigentCoreFFI.SessionSummary) -> Void
  ) -> SessionListChange {
    var item = sample[idx]
    edit(&item)
    return .upsert(sessions: [item])
  }
  private static func needsRow(_ idx: Int, _ pending: UInt32) -> SessionListChange {
    row(idx) {
      $0.status = .needsResponse
      $0.pendingRequests = pending
    }
  }
  private static func obs(_ read: () -> Void, _ edit: () -> Void) -> Bool {
    observationNotifies(read, when: edit)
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
    ("pin", { $0.apply(row(6) { $0.isPinned = true }) }), ("search", { $0.searchText = "#1" }),
    ("clear", { $0.searchText = "" }), ("filter", { $0.filter = .running }),
    ("all", { $0.filter = .all }), ("remove", { $0.apply(.remove(ids: ["s7"])) }),
    ("projects", { $0.projects = Array(projects.prefix(2)) }),
    ("page", { $0.paging.pagingChanged(hasMore: true, isLoading: false) }),
  ]

  @Test func memoParityCachingSwitchAndLiveRows() {
    for disp in [
      Self.plain, Self.byStatus, SessionDisplayOptions(groupBy: .updated),
      SessionDisplayOptions(groupBy: .created), SessionDisplayOptions(groupBy: .harness),
      SessionDisplayOptions(sortBy: .created), SessionDisplayOptions(show: .mine),
    ] {
      let list = Self.list(8)
      let memo = SidebarStateMemo()
      for change in Self.ownChanges + Self.moves {
        change.apply(list)
        let kept = Self.state(memo, list, disp)
        let live = SidebarAdapter.live(list)
        #expect(kept == Self.fresh(list, disp) && live.counts() == kept.counts)
        for item in kept.list.sessions { #expect(live.row(item.id, true) == kept.rowContent(item)) }
      }
    }
    let list = Self.list(8)
    let memo = SidebarStateMemo()
    let first = Self.state(memo, list)
    list.apply(.upsert(sessions: [Self.sample[3]]))
    #expect(Self.state(memo, list) == first && memo.builds == 1)
    for (more, loading) in [(true, false), (true, true), (false, false)] {
      list.paging.pagingChanged(hasMore: more, isLoading: loading)
      let paged = Self.state(memo, list)
      #expect(paged.paging.hasMore == more && paged.paging.isLoading == loading)
    }
    #expect(memo.builds == 1 && Self.state(memo, list) == first)
    let read = { _ = Self.state(memo, list) }
    for change in Self.ownChanges { #expect(!Self.obs(read) { change.apply(list) }) }
    #expect(Self.state(memo, list).list.sessions.contains { $0.title == "Renamed" })
    #expect(memo.builds == 1 + Self.ownChanges.count { $0.step != "draft" })
    for change in Self.moves { #expect(Self.obs(read) { change.apply(list) }) }
    let byStatusCount = Self.state(memo, list, Self.byStatus).list.sessions.count
    let beforeSwitch = memo.builds
    let secondList = Self.list(4)
    let readSecond = { _ = Self.state(memo, secondList, Self.byStatus) }
    readSecond()
    #expect(byStatusCount == 7 && memo.builds == beforeSwitch + 1)
    #expect(!Self.obs(readSecond) { list.apply(Self.row(2) { $0.status = .running }) })
    readSecond()
    #expect(memo.builds == beforeSwitch + 1)
    #expect(Self.obs(readSecond) { secondList.apply(Self.row(1) { $0.status = .running }) })
    #expect(Self.state(memo, secondList, Self.byStatus).list.sessions.count == 4)
    #expect(memo.builds == beforeSwitch + 2)
    secondList.apply(.reset(sessions: Self.sessions(4)))
    let live = SidebarAdapter.live(secondList)
    let run = { _ = live.filterCount(.running) }
    let needs = { _ = live.filterCount(.needsResponse) }
    let inbox = { _ = live.inboxBadge() }
    func both(_ first: () -> Void, _ second: () -> Void, _ edit: () -> Void) -> Bool {
      Self.obs(
        {
          first()
          second()
        }, edit)
    }
    #expect(!both(inbox, needs) { secondList.apply(Self.row(1) { $0.status = .running }) })
    #expect(live.filterCount(.running) == 1)
    #expect(Self.obs(run) { secondList.apply(Self.row(1) { $0.status = .idle }) })
    #expect(!both(run, needs) { secondList.unreadIDs = ["s2"] } && live.inboxBadge() == "1")
    #expect(Self.obs(inbox) { secondList.unreadIDs = [] })
    #expect(Self.obs(needs) { secondList.apply(Self.needsRow(2, 1)) })
    #expect(live.filterCount(.needsResponse) == 1 && live.inboxBadge() == "1")
    secondList.apply(.reset(sessions: Self.sessions(4)))
    secondList.unreadIDs = []
    let shown = { _ = live.row("s1", true) }
    let noDraft = { _ = live.row("s1", false) }
    let readCnt = { _ = live.counts() }
    #expect(live.row("gone", true) == nil)
    #expect(!Self.obs(shown) { secondList.apply(Self.row(2) { $0.preview = "Other" }) })
    #expect(Self.obs(shown) { secondList.apply(Self.row(1) { $0.preview = "Mine" }) })
    #expect(live.row("s1", true)?.session.preview == "Mine")
    #expect(!Self.obs(noDraft) { secondList.setDraft("s1", true) })
    #expect(live.row("s1", false)?.info.hasDraft == false)
    #expect(live.row("s1", true)?.info.hasDraft == true)
    #expect(Self.obs(shown) { secondList.setDraft("s1", false) })
    #expect(!Self.obs(shown) { secondList.unreadIDs = ["s2"] })
    #expect(Self.obs(shown) { secondList.unreadIDs = ["s1", "s2"] })
    #expect(live.row("s1", true)?.isUnread == true)
    #expect(!Self.obs(readCnt) { secondList.apply(Self.row(2) { $0.preview = "Again" }) })
    #expect(Self.obs(readCnt) { secondList.apply(Self.needsRow(1, 2)) })
    #expect(live.row("s1", true)?.requests == 2 && live.row("s2", true)?.requests == nil)
    #expect(live.counts() == SidebarCounts(inbox: 3, filters: [.running: 0, .needsResponse: 1]))
  }

  @Test func directoryDraftGroupingAndLiveInvalidation() {
    let list = Self.list(8)
    let dirMemo = SidebarStateMemo()
    func dir(_ avail: Bool) -> [SessionProject] {
      dirMemo.state(list: list, display: Self.byStatus, server: nil, hasProjectDirectory: avail)
        .projects
    }
    #expect(dir(false).isEmpty && !dir(true).isEmpty && !dir(true).isEmpty)
    #expect(dirMemo.builds == 2 && dir(false).isEmpty)
    let draftMemo = SidebarStateMemo()
    var filters = SidebarSessionFilters()
    filters.status = "Draft"
    let readFilt = {
      draftMemo.state(list: list, display: Self.plain, savedFilters: filters, server: nil)
    }
    let readFiltVoid = { _ = readFilt() }
    for hasDraft in [true, false] {
      #expect(Self.obs(readFiltVoid) { list.setDraft("s1", hasDraft) })
      let state = readFilt()
      #expect(filters.matching(state).map(\.id) == (hasDraft ? ["s1"] : []))
      #expect(draftMemo.builds == 1 && state == Self.fresh(list, state.display))
    }
    list.apply(Self.row(1) { $0.status = .running })
    #expect(!Self.obs(readFiltVoid) { list.setDraft("s1", true) })
    #expect(filters.matching(readFilt()).isEmpty)
    list.apply(.reset(sessions: Self.sample))
    list.setDraft("s1", false)
    let statusMemo = SidebarStateMemo()
    let readStatus = { _ = Self.state(statusMemo, list, Self.byStatus) }
    readStatus()
    func told(_ step: String) -> Bool {
      Self.obs(readStatus) { Self.ownChanges.first { $0.step == step }?.apply(list) }
    }
    #expect(!told("preview") && !told("title") && told("unread") && told("draft") && told("status"))
    #expect(!Self.obs(readStatus) { list.setDraft("s3", true) } && told("request"))
    #expect(!Self.obs(readStatus) { list.apply(Self.needsRow(3, 1)) })
    func dated(_ ago: Int64 = 60) -> [OmnigentCoreFFI.SessionSummary] {
      let now = Int64(Date().timeIntervalSince1970)
      var rows = Self.sessions(3)
      rows[0].updatedAt = now
      rows[1].updatedAt = now - ago
      rows[2].updatedAt = now - 40 * 86_400
      return rows
    }
    let datedList = Self.list(3)
    let older = dated(10 * 86_400)[1]
    var talks = dated()[1]
    talks.preview = "A new message"
    for disp in [
      SessionDisplayOptions(groupBy: .updated), Self.plain,
      SessionDisplayOptions(groupBy: .harness),
    ] {
      datedList.apply(.reset(sessions: dated()))
      let memo = SidebarStateMemo()
      let readDisp = { _ = Self.state(memo, datedList, disp) }
      readDisp()
      let place = datedList.placementRevision
      if disp.groupBy == .updated {
        #expect(!Self.obs(readDisp) { datedList.apply(.upsert(sessions: [talks])) })
      }
      let hit = Self.obs(readDisp) { datedList.apply(.upsert(sessions: [older])) }
      #expect(hit == (disp.groupBy == .updated) && datedList.placementRevision == place)
      #expect(Self.state(memo, datedList, disp) == Self.fresh(datedList, disp))
    }
  }

  @Test("benchmark: sidebar state for 650 sessions", .enabled(if: isEnabled))
  func sidebarState() {
    let rows = Self.sessions(650)
    let list = Self.list(650)
    let memo = SidebarStateMemo()
    _ = Self.state(memo, list)
    let clock = ContinuousClock()
    func per(_ body: (Int) -> Void) -> Duration {
      clock.measure { for idx in 0..<20 { body(idx) } } / 20
    }
    let times = [
      per { _ in _ = Self.fresh(list) }, per { _ in _ = Self.state(memo, list) },
      per { _ in list.apply(.upsert(sessions: [rows[10]])) },
      per { idx in
        var row = rows[10]
        row.updatedAt = Int64(20_000 + idx)
        list.apply(.upsert(sessions: [row]))
      },
      per { _ in _ = list.needsResponse },
    ]
    print("bench 650: \(times)")
  }
}
