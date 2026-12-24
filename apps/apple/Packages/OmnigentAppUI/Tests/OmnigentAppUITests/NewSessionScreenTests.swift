import AppKit
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentTestSupport
import OmnigentUIComponents
import OmnigentViewTesting
import OmnigentViewTextReading
import Testing
import UniformTypeIdentifiers

@testable import OmnigentAppUI
@testable import OmnigentStores

/// The real page in an offscreen window: what is typed and picked is what starts.
@MainActor
@Suite("New session screen", .serialized, .timeLimit(.minutes(1)))
struct NewSessionScreenTests {

  private func startableServer() -> AppServer {
    let server = newSessionServer()
    let row = sessionRow("conv_a", host: "mac", workspace: "/work/recent", updatedAt: 5)
    server.route(
      "/v1/sessions", method: "GET", .json(#"{"object":"list","data":[\#(row)],"has_more":false}"#))
    server.route(
      "/v1/sessions/conv_new",
      .json(
        #"{"id":"conv_new","status":"idle","created_at":1,"agent_id":"ag_claude","host_id":"mac","permission_level":4}"#
      ))
    server.route(
      "/v1/sessions/conv_new/events", method: "POST", .json(#"{"queued":false}"#, status: 202))
    return server
  }

  private final class Opened {
    var sessions: [String] = []
  }

  private func page(
    _ server: AppServer, width: CGFloat = 900, defaults: UserDefaults = .standard
  ) async throws -> (OffscreenWindow<NSView>, Opened) {
    SystemSideEffects.reset()
    let connection = try await signedInStore(server)
    try await eventually("the session list") { connection.sessionList.isLoaded }
    let opened = Opened()
    let form = try isolatedForm()
    var context = NativeViewContext()
    context.settingsDefaults = defaults
    let screen = OffscreenWindow(
      NewSessionContainer(connection: connection, form: form) {
        opened.sessions.append($0)
      }.makeView(in: context),
      width: width, height: 700)
    try await settle(screen, until: "the folder listing") {
      !server.requests("GET", "/v1/hosts/mac/filesystem").isEmpty
    }
    try await settle(screen, until: "the recent folder, and the composer with the keyboard") {
      !form.folder.isEmpty && (screen.window.firstResponder as? NSTextView)?.isEditable == true
    }
    return (screen, opened)
  }

  private func typeAndStart(
    _ screen: OffscreenWindow<NSView>, _ server: AppServer
  ) async throws -> [String: Any] {
    // A menu chosen before this may have taken the keyboard; a person clicks the field first.
    let composer = try #require(screen.allViews.first { ($0 as? NSTextView)?.isEditable == true })
    try screen.click(composer)
    try screen.type("hello")
    try screen.press(keyCode: 36, characters: "\r")
    try await settle(screen, until: "the create") {
      !server.requests("POST", "/v1/sessions").isEmpty
    }
    return try #require(try server.posted("/v1/sessions").first)
  }

  @Test("Typing and pressing Return creates the session in the recent folder and opens it")
  func typeAndReturnStarts() async throws {
    let server = startableServer()
    let (screen, opened) = try await page(server)
    defer { screen.close() }
    try await settle(screen, untilShowing: "recent")
    #expect(try screen.shows("mac"), "the host is in the composer")
    #expect(try screen.shows("recent"), "the folder comes from the most recent session")
    let body = try await typeAndStart(screen, server)
    #expect(body["workspace"] as? String == "/work/recent")
    #expect(body["host_id"] as? String == "mac")
    #expect(body["agent_id"] as? String == "ag_claude")
    try await settle(screen, until: "the session opens") { !opened.sessions.isEmpty }
    #expect(opened.sessions == ["conv_new"])
    let message = try #require(try server.posted("/v1/sessions/conv_new/events").first)
    #expect(String(describing: message).contains("hello"))
    let shown = try screen.shownText()
    #expect(shown.contains { $0.contains("What should we build?") }, "\(shown)")
    #expect(!shown.contains { $0.contains("hello") }, "the composer is empty for the next session")
  }

  @Test("The agent, model and mode picked in their menus are what the request sends")
  func pickedInMenusIsSent() async throws {
    let server = startableServer()
    let (screen, _) = try await page(server)
    defer { screen.close() }
    try screen.choose(
      "Codex",
      in: try await menu(
        screen, at: try center(of: "composer-configuration", in: screen), onceOffering: "Codex"))
    // Codex's models are read once it is chosen: its Model menu shows when they arrive.
    try await settle(screen, until: "the Model menu") {
      (try? center(of: "composer-model-menu", in: screen)) != nil
    }
    try screen.choose(
      "codex-native-fast",
      in: try await menu(
        screen, at: try center(of: "composer-model-menu", in: screen),
        onceOffering: "codex-native-fast"))
    try await pause(screen)
    let body = try await typeAndStart(screen, server)
    #expect(body["agent_id"] as? String == "ag_codex")
    #expect(body["model_override"] as? String == "codex-native-fast")
  }

  @Test("An approval mode picked in the chip is shown and sent")
  func pickedModeIsSent() async throws {
    let server = startableServer()
    let (screen, _) = try await page(server)
    defer { screen.close() }
    try screen.choose(
      "Full access",
      in: try await menu(
        screen, at: try center(of: "composer-approval-mode", in: screen),
        onceOffering: "Full access"))
    try await settle(screen, untilShowing: "Full access")
    #expect(try screen.shows("Full access"))
    let body = try await typeAndStart(screen, server)
    #expect((body["terminal_launch_args"] as? [String])?.first == "--permission-mode")
    #expect((body["terminal_launch_args"] as? [String])?.count == 2)
  }

  @Test("A first message that fails says so, and Dismiss opens the session that was created")
  func aFailedFirstMessageOpensOnDismiss() async throws {
    let server = startableServer()
    server.route(
      "/v1/sessions/conv_new/events", method: "POST", .json(#"{"detail":"nope"}"#, status: 422))
    let (screen, opened) = try await page(server)
    defer { screen.close() }
    _ = try await typeAndStart(screen, server)
    try await settle(screen, untilShowing: "Message not sent")
    #expect(try screen.shows("Message not sent"))
    #expect(opened.sessions.isEmpty, "the user must see the failure first")
    let editors = screen.drawnViews.compactMap { $0 as? NSTextView }
    #expect(editors.map(\.string).contains("hello"), "the words aren't lost")

    try click("composer-delivery-error-dismiss", in: screen)
    try await settle(screen, until: "the session opens") { !opened.sessions.isEmpty }
    #expect(opened.sessions == ["conv_new"])
  }

  @Test("A refused create shows the server's reason, opens nothing and keeps the words")
  func aRefusedCreateStays() async throws {
    let server = startableServer()
    server.route(
      "/v1/sessions", method: "POST", .json(#"{"detail":"folder is not allowed"}"#, status: 422))
    let (screen, opened) = try await page(server)
    defer { screen.close() }
    _ = try await typeAndStart(screen, server)
    try await settle(screen, untilShowing: "folder is not allowed")
    #expect(try screen.shows("folder is not allowed"))
    let editors = screen.drawnViews.compactMap { $0 as? NSTextView }
    let field = try #require(editors.first { $0.isEditable })
    #expect(field.string == "hello")
    #expect(opened.sessions.isEmpty)
    #expect(server.requests("POST", "/v1/sessions").count == 1)
  }

  @Test("A create whose answer is lost isn't repeated by pressing Return again")
  func aLostAnswerBlocksAnotherStart() async throws {
    let server = startableServer()
    server.route("/v1/sessions", method: "POST", .json(#"{"detail":"gateway"}"#, status: 502))
    let (screen, opened) = try await page(server)
    defer { screen.close() }
    _ = try await typeAndStart(screen, server)
    try await Task.sleep(for: .milliseconds(150))
    try screen.press(keyCode: 36, characters: "\r")
    try await Task.sleep(for: .milliseconds(60))
    #expect(server.requests("POST", "/v1/sessions").count == 1, "creation is never repeated")
    #expect(opened.sessions.isEmpty)
  }

  @Test("Offline hosts: the page offers Connect instead of starting")
  func noHostOnline() async throws {
    let server = newSessionServer(offline: ["mac", "box"])
    SystemSideEffects.reset()
    let connection = try await signedInStore(server)
    let screen = OffscreenWindow(
      NewSessionContainer(connection: connection, form: try isolatedForm()) { _ in }.makeView(
        in: .init()), width: 900,
      height: 700)
    defer { screen.close() }
    try await settle(screen, until: "the composer to take the keyboard") {
      (screen.window.firstResponder as? NSTextView)?.isEditable == true
    }
    try screen.type("hello")
    try screen.press(keyCode: 36, characters: "\r")
    try await Task.sleep(for: .milliseconds(60))
    #expect(server.requests("POST", "/v1/sessions").isEmpty)
    let shown = try screen.shownText()
    #expect(shown.contains { $0.contains("host") || $0.contains("Connect") }, "\(shown)")
  }
}

// MARK: - Container

/// The page's menus and sheets in its window, and what its controls do to the form.
@MainActor
@Suite("New session page wiring", .serialized, .timeLimit(.minutes(1)))
struct NewSessionContainerTests {

  /// The page in a window, its catalog read.
  private func page(
    _ server: AppServer, useThisMachine: UseThisMachineAction? = nil
  ) async throws -> OffscreenWindow<NSView> {
    SystemSideEffects.install()
    SystemSideEffects.reset()
    let row = sessionRow("conv_a", host: "mac", workspace: "/work/recent", updatedAt: 5)
    server.route(
      "/v1/sessions", method: "GET", .json(#"{"object":"list","data":[\#(row)],"has_more":false}"#))
    let connection = try await signedInStore(server)
    try await eventually("the session list") { connection.sessionList.isLoaded }
    let container = NewSessionContainer(connection: connection, form: try isolatedForm()) { _ in }
    var context = NativeViewContext()
    context.useThisMachine = useThisMachine
    let screen = OffscreenWindow(container.makeView(in: context), width: 900, height: 700)
    try await settle(screen, until: "the folder listing") {
      !server.requests("GET", "/v1/hosts/mac/filesystem").isEmpty
    }
    try await pause(screen, .milliseconds(150))
    return screen
  }

  /// The container's actions over a form and catalog already read.
  private func wired(_ server: AppServer = newSessionServer()) async throws -> WiredPage {
    let connection = try await signedInStore(server)
    let creation = try #require(connection.creation())
    let form = try isolatedForm()
    await form.load(creation)
    let opened = OpenedSessions()
    let container = NewSessionContainer(connection: connection, form: form) {
      opened.ids.append($0)
    }
    return WiredPage(
      connection: connection, creation: creation, form: form, container: container, opened: opened)
  }

  @Test("Connect a Host opens its sheet with the server's command, and Done reads the hosts again")
  func connectHost() async throws {
    let server = newSessionServer()
    let screen = try await page(server)
    defer { screen.close() }
    try screen.choose(
      "Connect new host\u{2026}",
      in: menu(
        screen, at: try center(of: "composer-host", in: screen),
        offering: "Connect new host\u{2026}"))
    try await settle(screen, untilShowing: "Run this on the machine the agents should work on:")
    #expect(!(try screen.shows("Use This Mac")), "only where the edition can run hosts")
    let before = server.requests("GET", "/v1/hosts").count
    try click("Done", in: screen)
    try await settle(screen, until: "the catalog read") {
      server.requests("GET", "/v1/hosts").count > before
    }
  }

  @Test("A worktree choice goes into the request; a project's defaults fill the form")
  func worktreeAndProject() async throws {
    let server = newSessionServer()
    server.route(
      "/v1/projects/p1", .json(#"{"id":"p1","name":"Alpha","config":{"workspace":"/alpha"}}"#))
    let page = try await wired(server)
    let actions = page.container.optionActions(page.creation)
    actions.selectFolder?("/work")
    actions.selectWorktree?(.new(branch: "feature", base: ""))
    #expect(page.form.selection.git?.branchName == "feature")

    page.connection.sessionList.projects = [ProjectSummary(id: "p1", name: "Alpha", icon: nil)]
    let select = try #require(page.container.optionActions(page.creation).selectProject)
    select("Alpha")
    try await eventually("the defaults") { page.form.folder == "/alpha" }
    #expect(page.form.project?.name == "Alpha")
    select(nil)
    #expect(page.form.project == nil)
    select("Gone")
    #expect(page.form.project == nil, "a name no longer listed clears the project")
  }

  @Test("A new sandbox offers no custom agent; a server that installs agents offers Import")
  func agentRowsFollowTheServer() async throws {
    let server = newSessionServer()
    server.route(
      "/v1/info",
      .json(#"{"single_user":true,"accounts_enabled":false,"agent_install":true}"#))
    let page = try await wired(server)
    let extras = page.container.extraActions(page.creation)
    #expect(extras.createAgent != nil)
    #expect(extras.importAgentBundle != nil)
    page.form.isSandbox = true
    let onSandbox = page.container.extraActions(page.creation)
    #expect(onSandbox.createAgent == nil)
    #expect(onSandbox.importAgentBundle == nil)
  }
}

/// What the page opened.
@MainActor
private final class OpenedSessions {
  var ids: [String] = []
}

/// A page's actions and the stores they act on.
@MainActor
private struct WiredPage {
  let connection: ConnectionStore
  let creation: CreationStore
  let form: NewSessionForm
  let container: NewSessionContainer
  let opened: OpenedSessions
}

// MARK: - Wiring

/// The new-session page's remaining actions.
@MainActor
@Suite("New session wiring", .serialized, .timeLimit(.minutes(1)))
struct NewSessionWiringTests {
  private struct Page {
    let creation: CreationStore
    let form: NewSessionForm
    let container: NewSessionContainer
    let connection: ConnectionStore
  }

  private func page(_ server: AppServer = newSessionServer()) async throws -> Page {
    let connection = try await signedInStore(server)
    let creation = try #require(connection.creation())
    let form = try isolatedForm()
    await form.load(creation)
    return Page(
      creation: creation, form: form,
      container: NewSessionContainer(connection: connection, form: form) { _ in },
      connection: connection)
  }

  @Test("Dropping a file stages it, and acknowledging an unclear start clears it")
  func attachAndAcknowledge() async throws {
    let page = try await page()
    let actions = page.container.actions(page.creation)
    actions.addAttachments?([.data(Data([1]), suggestedName: "a.png", contentType: .png)])
    #expect(page.form.attachmentChips(page.creation).map(\.title) == ["a.png"])
    actions.acknowledgeUncertainDelivery?()
    #expect(page.creation.phase == .editing)
  }

  @Test("The repository and profile pickers change what a sandbox start sends")
  func sandboxPickers() async throws {
    let server = newSessionServer()
    server.route(
      "/v1/info",
      .json(
        #"{"single_user":true,"accounts_enabled":false,"managed_sandboxes_enabled":true,"sandbox_providers":["modal"],"default_sandbox_provider":"modal","features":{"sandbox_profiles":true}}"#
      ))
    let page = try await page(server)
    page.form.sandboxes = page.connection.sandboxes()
    let options = page.container.optionActions(page.creation)
    let chosen = SandboxRepoChoice(url: "https://github.com/acme/app")
    options.repositories?.setRepos([chosen])
    #expect(page.form.sandbox.repos == [chosen])
    let profile = SandboxProfileOption(id: "p1", name: "Profile", revision: "1")
    options.profiles?.select(profile)
    #expect(page.form.sandbox.profile == profile)
  }
}

// MARK: - Workflow Start

@MainActor
struct NewSessionWorkflowStartTests {
  private let target = WorkflowLaunchTarget(
    id: "0123456789abcdef0123456789abcdef", name: "Triage", description: "")

  @Test("A planning chat on a host sends nothing and keeps its prompt for the chat")
  func planOnHost() {
    let form = NewSessionForm()
    form.workflow = NewSessionWorkflow(launch: .plan(target, prompt: "Draft the plan."))
    var selection = form.selection
    let start = form.workflowStart(text: "Draft the plan.", selection: &selection)
    #expect(start.title == "Plan workflow: Triage")
    #expect(start.message.isEmpty)
    #expect(form.workflow?.plannerDraft == "Draft the plan.")
  }

  @Test("A planning chat in a sandbox sends its prompt once the sandbox is up")
  func planInSandbox() {
    let form = NewSessionForm()
    form.isSandbox = true
    form.workflow = NewSessionWorkflow(launch: .plan(target, prompt: "Draft the plan."))
    var selection = form.selection
    let start = form.workflowStart(text: "Draft the plan.", selection: &selection)
    #expect(start.message == "Draft the plan.")
    #expect(form.workflow?.plannerDraft == nil)
  }

  @Test("A run sends its request and files the session under its workflow")
  func run() {
    let form = NewSessionForm()
    form.workflow = NewSessionWorkflow(launch: .run(target))
    var selection = form.selection
    let start = form.workflowStart(text: "", selection: &selection)
    #expect(selection.workflowId == target.id)
    #expect(start.message.contains("run the saved workflow"))
    #expect(form.workflow?.plannerDraft == nil)
  }
}

// MARK: - Worktree Seed

@MainActor
struct NewSessionWorktreeSeedTests {
  private static let repository = CreationLoad<[HostWorktree]>.loaded([
    HostWorktree(path: "/r", branch: "main", isMain: true),
    HostWorktree(path: "/r-wt", branch: "wt", isMain: false),
  ])

  private func seed(
    _ choice: NewSessionWorktreeChoice = .none, folder: String = "/r",
    worktrees: CreationLoad<[HostWorktree]> = repository, alwaysUse: Bool = true,
    previous: WorktreeSeed? = nil
  ) -> (choice: NewSessionWorktreeChoice, seed: WorktreeSeed?) {
    NewSessionAdapter.seededWorktree(
      choice, folder: folder, isRepository: NewSessionAdapter.isRepository(worktrees),
      defaults: WorktreeDefaults(
        alwaysUse: alwaysUse, base: " main ", makeBranch: { "worktree-abcd1234" }),
      previous: previous)
  }

  @Test func aGitFolderStartsOnAFreshBranchFromTheDefaultBase() {
    let result = seed()
    #expect(result.choice == .new(branch: "worktree-abcd1234", base: "main"))
    #expect(result.seed == WorktreeSeed(folder: "/r", branch: "worktree-abcd1234"))
  }

  @Test func theUsersOwnChoiceStandsAndAFolderIsSeededOnce() {
    let existing = NewSessionWorktreeChoice.existing(
      NewSessionWorktreeOption(path: "/r-wt", branch: "wt"))
    #expect(seed(existing).choice == existing)
    let earlier = WorktreeSeed(folder: "/r", branch: "worktree-old")
    let kept = seed(previous: earlier)
    #expect(kept.choice == NewSessionWorktreeChoice.none)
    #expect(kept.seed == earlier)
    #expect(seed(folder: "/s", previous: earlier).seed?.folder == "/s")
  }
}

// MARK: - New Project Repository

/// New project from a repository (`project_repository_creation`): where it can run, and that
/// a host clones the repository before the project names the checkout.
@MainActor
@Suite("New project from a repository", .serialized, .timeLimit(.minutes(1)))
struct NewProjectRepositoryTests {
  private func opened(features: String, sandboxes: Bool = false) async throws -> (
    ConnectedServerView, AppServer
  ) {
    let server = threeSessionServer()
    let managed =
      sandboxes ? #","managed_sandboxes_enabled":true,"sandbox_providers":["modal"]"# : ""
    server.route(
      "/v1/info",
      .json(#"{"single_user":true,"accounts_enabled":false,"features":{\#(features)}\#(managed)}"#))
    server.route(
      "/v1/hosts",
      .json(
        #"{"hosts":[{"host_id":"mac","name":"Mac","status":"online"},{"host_id":"off","name":"Old","status":"offline"}]}"#
      ))
    server.route(
      "/v1/hosts/mac/repositories/clone", method: "POST",
      .json(#"{"object":"repository","path":"/Users/me/app"}"#))
    server.route(
      "/v1/hosts/mac/directories", method: "POST",
      .json(#"{"object":"directory","path":"/Users/me/Garden"}"#))
    server.route(
      "/v1/projects", method: "POST", .json(#"{"id":"p9","object":"project","name":"Garden"}"#))
    let session = try await signedInSession(server)
    _ = await session.connection.pages?.loadOffered()
    await session.connection.creation()?.loadCatalog()
    return (connectedView(session, WindowSelection()), server)
  }

  @Test("It runs on online hosts, then the sandboxes; without the feature on none")
  func choices() async throws {
    let (view, _) = try await opened(
      features: #""project_repository_creation":true"#, sandboxes: true)
    #expect(view.newProjectRunChoices.map(\.id) == ["mac", "__sandbox__:modal"])
    #expect(view.newProjectRunChoices.last?.isSandbox == true)
    #expect(view.repositoryProjectActions().create != nil)
    // The repository comes from the web's picker: one, from GitHub or a URL.
    let picker = try #require(view.repositoryProjectActions().repositoryPicker)
    let state = picker([SandboxRepoChoice(url: "https://github.com/org/app", branch: "main")])
    #expect(state.maxRepos == 1)
    #expect(state.repos.map(\.branch) == ["main"])

    let (plain, _) = try await opened(features: "")
    #expect(plain.newProjectRunChoices.isEmpty)
    #expect(plain.repositoryProjectActions().create == nil)
  }

  @Test("A host clones the repository, and the project names the checkout")
  func clonesThenCreates() async throws {
    let (view, server) = try await opened(features: #""project_repository_creation":true"#)
    let actions = view.repositoryProjectActions()
    #expect(actions.cloneDestination?("https://github.com/org/app.git") == "~/app")
    #expect(actions.problem?("", "main") == "Add the repository this branch belongs to.")
    var draft = ProjectRepositoryDraft()
    draft.targetID = "mac"
    draft.fromRepository = true
    draft.url = "https://github.com/org/app"
    draft.destination = "~/app"
    let failure = await actions.create?("Garden", nil, draft)
    #expect(failure == nil)
    let clone = try #require(try server.posted("/v1/hosts/mac/repositories/clone").last)
    #expect(clone["path"] as? String == "~/app")
    let project = try #require(try server.posted("/v1/projects").last)
    let config = try #require(project["config"] as? [String: Any])
    #expect(config["workspace"] as? String == "/Users/me/app")
    #expect(config["host_id"] as? String == "mac")
  }
}
