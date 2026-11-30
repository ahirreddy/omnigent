import AppKit
import OmnigentCoreFFI
import OmnigentStores
import OmnigentTestSupport
import OmnigentUIComponents
import OmnigentViewTesting
import SwiftUI
import Testing

@testable import OmnigentAppUI

@MainActor
struct ProjectSettingsAdapterTests {
  private func catalog(sandboxes: Bool = false) -> OmnigentCoreFFI.CreationCatalog {
    OmnigentCoreFFI.CreationCatalog(
      hosts: [
        CreationHost(
          hostId: "mac", name: "Mac", status: "online", sandboxProvider: nil,
          configuredHarnesses: nil, isAvailable: true),
        CreationHost(
          hostId: "box", name: "Box", status: "offline", sandboxProvider: nil,
          configuredHarnesses: nil, isAvailable: false),
      ],
      agents: [
        OmnigentCoreFFI.CreationAgent(
          id: "claude", name: "Claude Code", harness: "claude-native", description: nil,
          supportsCreation: true, pickerSection: .harness, isPrimaryHarness: true, pickerRank: 0)
      ],
      managedSandboxes: sandboxes)
  }

  private let models = [
    ModelChoice(
      id: "opus", model: "opus", displayName: nil, description: nil, hidden: nil, isDefault: true,
      defaultReasoningEffort: nil,
      supportedReasoningEfforts: [
        ReasoningChoice(reasoningEffort: "low", description: nil),
        ReasoningChoice(reasoningEffort: "high", description: nil),
      ], title: "Opus", value: "opus"),
    ModelChoice(
      id: "old", model: "old", displayName: nil, description: nil, hidden: true, isDefault: nil,
      defaultReasoningEffort: nil, supportedReasoningEfforts: nil, title: "Old", value: "old"),
  ]

  private static let empty = ProjectSettings(
    hostId: nil, workspace: nil, useWorktree: nil, baseBranch: nil, agentId: nil, model: nil,
    effort: nil)

  private func state(_ draft: ProjectSettingsDraft, sandboxes: Bool = false)
    -> ProjectSettingsViewState
  {
    ProjectSettingsAdapter.state(
      projectName: "Alpha", settings: .loaded(Self.empty),
      catalog: .loaded(catalog(sandboxes: sandboxes)), models: .loaded(models), draft: draft)
  }

  @Test func storedDefaultsFillTheFields() {
    let stored = ProjectSettings(
      hostId: "mac", workspace: "/repo", useWorktree: nil, baseBranch: "main", agentId: "claude",
      model: "opus", effort: "high")
    let draft = ProjectSettingsAdapter.draft(stored, alwaysUseWorktree: true)
    #expect(draft.hostID == "mac" && draft.workspace == "/repo" && draft.baseBranch == "main")
    // An unset worktree choice follows Settings › Git.
    #expect(draft.useWorktree)
    #expect(draft.agentID == "claude" && draft.model == "opus" && draft.effort == "high")
  }

  @Test func hostsAreOnlineOnesPlusTheSandboxAndAMissingStoredOne() {
    var draft = ProjectSettingsDraft()
    #expect(state(draft).browsableHost == nil)
    draft.hostID = "mac"
    #expect(state(draft).browsableHost?.id == "mac")
    draft.hostID = "box"
    let offline = state(draft, sandboxes: true)
    #expect(offline.hosts.map(\.id) == [projectSandboxHostChoice(), "mac", "box"])
    #expect(offline.hosts.last?.title == "box (unavailable)")
    #expect(offline.hostTakesFolder && offline.browsableHost == nil)
    draft.hostID = projectSandboxHostChoice()
    let sandbox = state(draft, sandboxes: true)
    #expect(!sandbox.hostTakesFolder && sandbox.browsableHost == nil)
    #expect(!state(ProjectSettingsDraft()).hosts.contains { $0.id == projectSandboxHostChoice() })
  }

  @Test("Agent choices follow only the selected host's reports and retain a saved agent")
  func agentReadiness() async throws {
    let server = newSessionServer()
    server.route(
      "/v1/hosts",
      .json(
        """
        {"hosts":[{"host_id":"mac","name":"Mac","status":"online",
        "configured_harnesses":{"claude-native":true,"codex-native":"binary-missing"}},
        {"host_id":"box","name":"Box","status":"online",
        "configured_harnesses":{"codex-native":"cli-unresponsive"}},
        {"host_id":"off","name":"Off","status":"offline",
        "configured_harnesses":{"claude-native":false}}]}
        """))
    let creation = try #require(try await signedInStore(server).creation())
    await creation.loadCatalog()
    let catalog = try #require(creation.catalog.value)
    func choices(_ host: String?, hiding: Bool = false, selected: String? = nil)
      -> [ProjectSettingsChoice]
    {
      ProjectSettingsAdapter.agentChoices(
        catalog: catalog, hostID: host, selectedID: selected, hideUnconfigured: hiding)
    }
    let ready = ProjectSettingsChoice(id: "ag_claude", title: "Claude")
    let missing = ProjectSettingsChoice(
      id: "ag_codex", title: "Codex (Not installed)", isDisabled: true)
    #expect(choices("mac") == [ready, missing])
    #expect(choices("mac", hiding: true) == [ready])
    #expect(choices("mac", hiding: true, selected: "ag_codex") == [ready, missing])
    #expect(
      choices("box") == [
        ready, ProjectSettingsChoice(id: "ag_codex", title: "Codex (CLI not responding)"),
      ])
    for host in [nil, "off", "missing"] as [String?] {
      #expect(choices(host) == [ready, ProjectSettingsChoice(id: "ag_codex", title: "Codex")])
    }
    var draft = ProjectSettingsDraft()
    draft.hostID = "mac"
    draft.agentID = "retired"
    let project = ProjectSettingsAdapter.state(
      projectName: "Alpha", settings: .loaded(Self.empty), catalog: .loaded(catalog), models: .idle,
      draft: draft)
    #expect(project.agents.last?.id == "retired")
    #expect(ProjectSettingsAdapter.settings(draft, state: project).agentId == "retired")
  }

  @Test func modelAndEffortFollowTheAgentAndModel() {
    var draft = ProjectSettingsDraft()
    #expect(!state(draft).showsModel && !state(draft).showsEffort)
    draft.agentID = "claude"
    let chosen = state(draft)
    #expect(chosen.showsModel && chosen.models.map(\.id) == ["opus"])
    // With no model chosen, the default model's efforts are offered.
    #expect(chosen.showsEffort && chosen.efforts.map(\.id) == ["low", "high"])
    draft.model = "retired"
    draft.effort = "max"
    let stored = state(draft)
    #expect(stored.models.last?.id == "retired")
    #expect(stored.efforts.map(\.id) == ["low", "high", "max"])
  }

  @Test func savingDropsFieldsTheSheetDoesNotShow() {
    var draft = ProjectSettingsDraft()
    draft.workspace = "/repo"
    draft.model = "opus"
    draft.effort = "high"
    let saved = ProjectSettingsAdapter.settings(draft, state: state(draft))
    #expect(saved.workspace == nil && saved.model == nil && saved.effort == nil)
    draft.hostID = "mac"
    draft.agentID = "claude"
    let kept = ProjectSettingsAdapter.settings(draft, state: state(draft))
    #expect(kept.workspace == "/repo" && kept.model == "opus" && kept.effort == "high")
    #expect(ProjectSettingsAdapter.modelHost(draft, catalog: catalog()) == "mac")
    draft.hostID = "box"
    #expect(ProjectSettingsAdapter.modelHost(draft, catalog: catalog()) == "mac")
  }

  private struct MountedSettings: View {
    let view: ConnectedServerView
    let flow: ProjectSettingsFlow

    var body: some View { view.projectSettingsSheet(flow) }
  }

  @Test("Project settings browses the selected host and saves only the confirmed folder")
  func projectFolderBrowser() async throws {
    let server = newSessionServer()
    let route = "/v1/hosts/box/filesystem/srv"
    server.route(
      "/v1/projects/p1",
      .json(#"{"id":"p1","name":"Alpha","config":{"host_id":"box","workspace":"/srv"}}"#))
    server.route(
      route,
      .json(#"{"data":[{"name":"repo","path":"/srv/repo","type":"directory"}],"has_more":false}"#))
    let view = try await connectedView(signedInSession(server), WindowSelection())
    view.openProjectSettings(
      SessionProject(id: "p1", name: "Alpha", sessionIds: [], projectID: "p1", icon: nil))
    let flow = try #require(view.sidebarModel.projectSettings)
    let screen = OffscreenWindow(MountedSettings(view: view, flow: flow), width: 700, height: 700)
    defer { screen.close() }
    try await settle(screen, untilShowing: "Browse…")

    let browse = "project-settings-workspace-browse"
    try screen.click(try center(of: browse, in: screen))
    try await settle(screen, until: "the folder on the selected host") {
      !server.requests("GET", route).isEmpty
    }
    try pressShortcut(screen, keyCode: 53, characters: "\u{1b}", modifiers: [])
    try await settle(screen, until: "the browser to close") { screen.window.attachedSheet == nil }
    #expect(flow.draft.workspace == "/srv")
    #expect(server.requests("PATCH", "/v1/projects/p1").isEmpty)

    try screen.click(try center(of: browse, in: screen))
    try await settle(screen, until: "the folder listing") {
      screen.allViews.contains { ($0 as? NSTableView)?.numberOfRows == 1 }
    }
    let table = try #require(screen.allViews.compactMap { $0 as? NSTableView }.first)
    let row = table.convert(table.rect(ofRow: 0), to: screen.activeWindow.contentView)
    try screen.click(CGPoint(x: row.minX + 40, y: row.midY))
    try screen.click(try center(of: "folder-browser-choose", in: screen))
    try await settle(screen, until: "the chosen folder") { flow.draft.workspace == "/srv/repo" }
    #expect(await flow.save())
    let saved = try #require(
      try server.patched("/v1/projects/p1").last?["config"] as? [String: Any])
    #expect(saved["host_id"] as? String == "box")
    #expect(saved["workspace"] as? String == "/srv/repo")
  }
}
