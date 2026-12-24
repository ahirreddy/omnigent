import AppKit
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentTestSupport
import OmnigentUIComponents
import OmnigentViewTesting
import OmnigentViewTextReading
import Testing

@testable import OmnigentAppUI

private let task =
  #"{"id":"t1","name":"Standup","prompt":"Summarize","rrule":"FREQ=DAILY;BYHOUR=9;BYMINUTE=0","agent_id":"ag_claude","timezone":"UTC","state":"active","next_run_at":"2099-11-05T09:00:00Z"}"#

/// A server with one automation and its agents and hosts.
private func automationsServer() -> AppServer {
  let server = newSessionServer()
  server.route("/v1/scheduled-tasks", method: "GET", .json(#"{"scheduled_tasks":[\#(task)]}"#))
  server.route("/v1/scheduled-tasks/t1/runs", .json(#"{"runs":[]}"#))
  return server
}

/// The Automations page, through its controls.
@MainActor
@Suite("Automations page", .serialized, .timeLimit(.minutes(1)))
struct AutomationsScreenTests {
  private final class Opened {
    var sessions: [String] = []
  }

  private func page(
    _ server: AppServer = automationsServer(),
    info: String =
      #"{"single_user":true,"automations_enabled":true,"features":{"automations_v2":true}}"#
  ) async throws -> (OffscreenWindow<NSView>, Opened) {
    SystemSideEffects.install()
    let connection = try await signedInStore(server)
    server.route("/v1/info", .json(info))
    _ = await connection.pages?.loadOffered()
    let opened = Opened()
    let defaults = try scratchDefaults()
    let key = AutomationsIntroPresenter.seenKey(
      baseURL: connection.connectedServer?.baseUrl, userID: connection.connectedServer?.userId)
    defaults.set(true, forKey: try #require(key))
    let screen = OffscreenWindow(
      AutomationsAdapter(
        connection: connection, open: { opened.sessions.append($0) }, defaults: defaults
      ).makeView(in: .init()), width: 900, height: 1100)
    try await settle(screen, untilShowing: "Standup")
    // The page reads the agents and hosts after the list; a new draft starts from them.
    try await settle(screen, until: "the agents and hosts") {
      connection.pages?.automationCatalog.value != nil
    }
    return (screen, opened)
  }

  // In reading order: the guide's button, New, the tabs, the filter, then the row's menu, the
  // last control while no templates show.
  private static let newButton = 1
  private static let editorMarker = "Advanced settings"  // Only the editor shows it.

  /// The editor's Create or Save changes: its last control, once the form can be saved.
  private func sheetSave<Content>(_ screen: OffscreenWindow<Content>) throws -> CGPoint {
    let save = try #require(screen.controlFrames.last)
    return CGPoint(x: save.midX, y: save.midY)
  }

  /// The row's menu button, wherever the header puts the list.
  private func rowMenu<Content>(_ screen: OffscreenWindow<Content>) throws -> CGPoint {
    guard let frame = screen.controlFrames.last else {
      throw OffscreenWindowError.notFound("the row's menu")
    }
    return CGPoint(x: frame.midX, y: frame.midY)
  }

  /// A point on the row's card, left of its menu.
  private func row<Content>(_ screen: OffscreenWindow<Content>) throws -> CGPoint {
    CGPoint(x: 300, y: try rowMenu(screen).y)
  }

  private func typeAFullDraft<Content>(_ screen: OffscreenWindow<Content>) throws {
    let name = try #require(
      screen.allViews.compactMap { $0 as? NSTextField }.first {
        $0.placeholderString == "Name your automation"
      })
    try screen.click(name)
    try screen.type("Report")
    let prompt = try #require(
      screen.allViews.compactMap { $0 as? NSTextField }.first {
        $0.placeholderString == "What should the agent do each run?"
      })
    try screen.click(prompt)
    try screen.type("Do it")
    screen.settle(0.05)
  }

  @Test("New automation: Create manually sends what's typed, on the first online host")
  func creating() async throws {
    let server = automationsServer()
    server.route("/v1/scheduled-tasks", method: "POST", .json(task, status: 201))
    let (screen, _) = try await page(server)
    defer { screen.close() }
    try screen.clickControl(at: Self.newButton)
    try await settle(screen, untilShowing: Self.editorMarker)
    try typeAFullDraft(screen)
    try screen.click(try sheetSave(screen))
    try await settle(screen, until: "the create") {
      !server.requests("POST", "/v1/scheduled-tasks").isEmpty
    }
    let body = try #require(try server.posted("/v1/scheduled-tasks").first)
    #expect(body["name"] as? String == "Report")
    #expect(body["prompt"] as? String == "Do it")
    #expect(body["host_id"] as? String == "mac")
    #expect(body["agent_id"] as? String == "ag_claude")
    try await settle(screen, until: "the sheet to close") {
      (try? screen.shows(Self.editorMarker)) == false
    }
    #expect(try !screen.shows(Self.editorMarker), "the sheet closes once saved")
  }

  @Test("A refused save stays in the sheet and says why")
  func aRefusedSave() async throws {
    let server = automationsServer()
    server.route(
      "/v1/scheduled-tasks", method: "POST", .json(#"{"detail":"bad schedule"}"#, status: 400))
    let (screen, _) = try await page(server)
    defer { screen.close() }
    try screen.clickControl(at: Self.newButton)
    try await settle(screen, untilShowing: Self.editorMarker)
    try typeAFullDraft(screen)
    try screen.click(try sheetSave(screen))
    try await settle(screen, untilShowing: "bad schedule", contains: true)
    #expect(try screen.shows(Self.editorMarker))
  }

  @Test("A row's menu pauses, runs and deletes it")
  func rowMenu() async throws {
    let server = automationsServer()
    server.route("/v1/scheduled-tasks/t1/pause", method: "POST", .json(task))
    server.route(
      "/v1/scheduled-tasks/t1/run", method: "POST",
      .json(#"{"triggered":true,"id":"t1"}"#, status: 202))
    server.route("/v1/scheduled-tasks/t1", method: "DELETE", .json(#"{"deleted":true,"id":"t1"}"#))
    server.route("/v1/scheduled-tasks/t1", method: "PATCH", .json(task))
    let (screen, _) = try await page(server)
    defer { screen.close() }
    for (title, method, path) in [
      ("Pause", "PATCH", "/v1/scheduled-tasks/t1"),
      ("Run now", "POST", "/v1/scheduled-tasks/t1/run"),
    ] {
      try screen.choose(title, in: menu(screen, at: try rowMenu(screen), offering: title))
      try await settle(screen, until: title) { !server.requests(method, path).isEmpty }
      try await pause(screen, .milliseconds(100))
    }
    try screen.choose("Delete", in: menu(screen, at: try rowMenu(screen), offering: "Delete"))
    try await settle(screen, until: "the delete") {
      !server.requests("DELETE", "/v1/scheduled-tasks/t1").isEmpty
    }
  }

  @Test("A row's Edit opens it; saving sends the change to it")
  func editing() async throws {
    let server = automationsServer()
    server.route("/v1/scheduled-tasks/t1", method: "PATCH", .json(task))
    let (screen, _) = try await page(server)
    defer { screen.close() }
    try screen.choose("Edit", in: menu(screen, at: try rowMenu(screen), offering: "Edit"))
    try await settle(screen, untilShowing: "Save changes")
    try screen.clickControl(at: screen.controlFrames.count - 1)
    try await settle(screen, until: "the save") {
      !server.requests("PATCH", "/v1/scheduled-tasks/t1").isEmpty
    }
    #expect(try server.patched("/v1/scheduled-tasks/t1").first?["name"] as? String == "Standup")
  }

  @Test("A row opens its run history; Back returns")
  func detail() async throws {
    let server = automationsServer()
    server.route(
      "/v1/scheduled-tasks/t1/runs",
      .json(
        #"{"runs":[{"id":"r1","scheduled_task_id":"t1","status":"succeeded","scheduled_at":50,"fired_at":50,"finished_at":152,"conversation_id":"c2"},{"id":"r2","scheduled_task_id":"t1","status":"failed","scheduled_at":10,"error_code":"no_online_host"}]}"#
      ))
    let (screen, opened) = try await page(server)
    defer { screen.close() }
    try screen.click(try row(screen))
    try await settle(screen, untilShowing: "1m 42s")
    #expect(try screen.shows("Host \u{00B7} None of your hosts was online."))
    // Its controls: Back, Edit, Delete, Run, Pause, Configuration, then the run's row.
    #expect(try !screen.shows("Cost limit per run"), "folded, as the web's")
    try screen.clickControl(at: 5)
    try await settle(screen, untilShowing: "Cost limit per run")
    try screen.clickControl(at: 6)
    try await settle(screen, until: "the run's session") { !opened.sessions.isEmpty }
    #expect(opened.sessions == ["c2"], "the run opens its session")
    try screen.clickControl(at: 0)
    try await settle(screen, untilShowing: "Your automations")
  }
}

extension AutomationsScreenTests {
  @Test("The editor offers what the server does: sandbox, projects and an agent change's note")
  func editorContext() async throws {
    let server = automationsServer()
    server.route(
      "/v1/hosts/mac/harnesses/claude-native/model-options",
      .json(
        #"{"models":[{"id":"listed","model":"listed","displayName":"Listed"},{"id":"hidden","model":"hidden","hidden":true}]}"#
      ))
    server.route("/v1/sessions/projects", .json(#"[{"id":"p1","name":"Alpha"}]"#))
    let connection = try await signedInStore(server)
    server.route(
      "/v1/info",
      .json(
        #"{"single_user":true,"automations_enabled":true,"managed_sandboxes_enabled":true,"scheduled_task_projects":true,"features":{"automations_v2":true}}"#
      ))
    let pages = try #require(connection.pages)
    _ = await pages.loadOffered()
    await pages.loadAutomations()
    await pages.loadAutomationCatalog()
    await pages.loadAutomationProjects()
    await pages.loadAutomationModels(agentID: "ag_claude", hostID: "mac")
    var draft = AutomationDraftState()
    draft.agentID = "ag_claude"
    draft.hostID = "mac"
    let saved = try #require(pages.automations.value?.first)

    var context = AutomationEditorMapping.context(
      pages: pages,
      inputs: AutomationEditorMapping.Inputs(draft: draft, sessionLink: "", saveError: "Nope"))
    #expect(context.sandboxLabel == "New Sandbox")
    #expect(context.hosts.map(\.id) == ["mac", "box"])
    #expect(context.supportsProjects)
    #expect(context.anchoredScheduling)
    #expect(context.error == "Nope")
    #expect(context.overrides?.models.map(\.name) == ["Listed"], "a hidden model isn't offered")
    #expect(!context.hasContinuingSession)

    draft.agentID = "ag_codex"
    context = AutomationEditorMapping.context(
      pages: pages,
      inputs: AutomationEditorMapping.Inputs(draft: draft, saved: saved, sessionLink: ""))
    #expect(context.isEditing)
    // Codex takes a model; its modes need a server that stores them per harness.
    #expect(context.overrides?.takesModel == true)
    #expect(context.overrides?.permissionModes.isEmpty == true)
    #expect(context.agentNote == "Future runs use Codex; past runs keep the agent they ran with")
  }
}

// MARK: - Sandbox Models

private let previewPath = "/v1/sandbox-providers/modal/harnesses/claude-native/model-options"

/// An automation on a new sandbox lists that sandbox's models, as the web's
/// `useScheduledHarnessSettings` does.
@MainActor
@Suite("Automation models on a new sandbox", .serialized, .timeLimit(.minutes(1)))
struct AutomationSandboxModelsTests {
  private func pages(provider capabilities: String, preview: String? = nil) async throws
    -> (PagesStore, AppServer)
  {
    let server = newSessionServer()
    if let preview { server.route(previewPath, .json(preview)) }
    let connection = try await signedInStore(server)
    server.route(
      "/v1/info",
      .json(
        #"{"single_user":true,"automations_enabled":true,"managed_sandboxes_enabled":true,"sandbox_provider":"modal","sandbox_provider_capabilities":{"modal":\#(capabilities)}}"#
      ))
    let pages = try #require(connection.pages)
    _ = await pages.loadOffered()
    await pages.loadAutomationCatalog()
    return (pages, server)
  }

  private func sandboxDraft() -> AutomationDraftState {
    var draft = AutomationDraftState()
    draft.agentID = "ag_claude"
    draft.runsInSandbox = true
    return draft
  }

  private func context(_ pages: PagesStore, _ draft: AutomationDraftState)
    -> AutomationEditorContext
  {
    AutomationEditorMapping.context(
      pages: pages, inputs: AutomationEditorMapping.Inputs(draft: draft, sessionLink: ""))
  }

  @Test("A gateway catalog lists its models for the agent, with each model's own efforts")
  func gatewayCatalog() async throws {
    let (pages, server) = try await pages(
      provider: #"{"default_models":true}"#,
      preview:
        #"{"configured":false,"status":"ready","models":[{"id":"gw-fast","model":"gw-fast","displayName":"Gateway Fast","supportedReasoningEfforts":[{"reasoningEffort":"low"},{"reasoningEffort":"high"}]}]}"#
    )
    var draft = sandboxDraft()
    let source = try #require(AutomationModelSource.of(draft, pages: pages))
    await source.load(pages)
    let read = try #require(server.requests("GET", previewPath).first)
    #expect(URLComponents(string: read.url)?.queryItems?.first?.value == "ag_claude")
    draft.model = "gw-fast"
    let shown = context(pages, draft)
    #expect(shown.overrides?.models.map(\.name) == ["Gateway Fast"])
    #expect(shown.overrides?.efforts.map(\.id) == ["low", "high"], "not Claude Code's ladder")
    #expect(shown.blocker == nil)
    #expect(AutomationEditorMapping.sendsOverrides(pages: pages, draft: draft))
  }

  @Test("A harness no sandbox model serves blocks Save and says why")
  func unsupported() async throws {
    let (pages, _) = try await pages(
      provider: #"{"default_models":true}"#,
      preview:
        #"{"configured":false,"status":"unsupported","error":"No gateway route serves Claude.","models":[]}"#
    )
    let draft = sandboxDraft()
    await AutomationModelSource.of(draft, pages: pages)?.load(pages)
    let shown = context(pages, draft)
    #expect(shown.blocker == "No gateway route serves Claude.")
    #expect(shown.overrides?.catalogMessage == nil, "the blocker says it once")
  }
}

// MARK: - Worktree

/// Random worktree asks the pinned host whether the folder is a Git repository, as the web's
/// `useHostWorktrees`, and saves `HEAD` as the automation's base branch.
@MainActor
@Suite("Automations: random worktree", .serialized, .timeLimit(.minutes(1)))
struct AutomationWorktreeTests {
  private func connected(offline: Set<String> = []) async throws -> (ConnectionStore, PagesStore) {
    let server = newSessionServer(offline: offline)
    server.route(
      "/v1/hosts/mac/worktrees",
      .json(#"{"data":[{"path":"/work","branch":"main","is_main":true}]}"#))
    server.route("/v1/hosts/box/worktrees", .json(#"{"data":[]}"#))
    let connection = try await signedInStore(server)
    let pages = try #require(connection.pages)
    await pages.loadAutomationCatalog()
    return (connection, pages)
  }

  private func draft(host: String, workspace: String) -> AutomationDraftState {
    var draft = AutomationDraftState(name: "Nightly", agentID: "ag_claude")
    draft.hostID = host
    draft.workspace = workspace
    return draft
  }

  @Test("A repository folder offers it; another folder, an offline host or none says why")
  func check() async throws {
    let (connection, pages) = try await connected(offline: ["box"])
    func check(_ draft: AutomationDraftState) async -> AutomationWorktreeCheck {
      await AutomationsMapping.worktreeCheck(
        AutomationsMapping.worktreeQuery(draft, pages: pages), creation: connection.creation())
    }
    #expect(await check(draft(host: "mac", workspace: "/work")) == .repository)
    #expect(await check(draft(host: "box", workspace: "/work")) == .hostOffline)
    #expect(
      AutomationsMapping.worktreeQuery(draft(host: "mac", workspace: ""), pages: pages) == nil)
    var sandbox = draft(host: "mac", workspace: "/work")
    sandbox.runsInSandbox = true
    #expect(await check(sandbox) == .notRepository)

    let (online, onlinePages) = try await connected()
    let plain = AutomationsMapping.worktreeQuery(
      draft(host: "box", workspace: "/notes"), pages: onlinePages)
    #expect(
      await AutomationsMapping.worktreeCheck(plain, creation: online.creation()) == .notRepository)
  }
}
