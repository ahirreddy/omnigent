import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import Testing

@testable import OmnigentUIComponents

typealias DecisionCard = OmnigentUIComponents.DecisionCard
typealias SessionSummary = OmnigentUIComponents.SessionSummary

#if os(macOS)
  import AppKit
  import Observation
  import OmnigentViewTesting
#endif

// swiftlint:disable discouraged_optional_boolean discouraged_optional_collection function_parameter_count

nonisolated func reqURL(_ text: String) throws -> URL { try #require(URL(string: text)) }
nonisolated func tempURL(_ name: String = UUID().uuidString) -> URL {
  FileManager.default.temporaryDirectory.appending(path: name)
}

nonisolated private func scratchSuite(_ prefix: String) throws -> (UserDefaults, String) {
  let suite = "omnigent.test.\(prefix).\(UUID().uuidString)"
  let defs = try #require(UserDefaults(suiteName: suite))
  defs.removePersistentDomain(forName: suite)
  return (defs, suite)
}
nonisolated func makeScratchDefaults(_ prefix: String = "test") throws -> UserDefaults {
  try scratchSuite(prefix).0
}
nonisolated func withScratchDefaults<Result>(
  _ prefix: String = "test", _ body: (UserDefaults) throws -> Result
) throws -> Result {
  let (defs, suite) = try scratchSuite(prefix)
  defer { defs.removePersistentDomain(forName: suite) }
  return try body(defs)
}
@MainActor func withScratchDefaults<Result>(
  _ prefix: String = "test", _ body: (UserDefaults) async throws -> Result
) async throws -> Result {
  let (defs, suite) = try scratchSuite(prefix)
  defer { defs.removePersistentDomain(forName: suite) }
  return try await body(defs)
}

enum PreviewData {
  private static let sessionID = "sess_7Hq2"
  static let now = Date(timeIntervalSince1970: 1_793_520_000)
  static let models = [
    ModelOption(
      id: "gpt-5.2-codex", model: "gpt-5.2-codex", displayName: "GPT-5.2 Codex",
      defaultReasoningEffort: "medium", supportedReasoningEfforts: ["low", "medium", "high"],
      isDefault: true),
    ModelOption(
      id: "gpt-5.2", model: "gpt-5.2", displayName: "GPT-5.2",
      supportedReasoningEfforts: ["minimal", "low", "medium", "high"]),
    ModelOption(id: "o4-mini", displayName: "o4-mini", hidden: true),
  ]
  static let header = SessionHeader(
    id: sessionID, title: "Refactor token refresh and add tests", status: .running,
    permissionLevel: 3,
    settings: SessionSettings(
      agentId: "agent_codex", harness: "codex-native", wrapper: "codex-native-ui",
      modelOverride: .value(value: "gpt-5.2-codex"), baseModel: "gpt-5.2",
      reasoningEffort: .value(value: "high"), modelOptions: models, hostId: "host_mbp",
      hostOnline: true, runnerOnline: true, runnerBound: true, routingMode: "on"))
  static let patch = "--- a\n+++ b\n@@ -1,3 +1,4 @@\n-a\n-b\n-c\n+w\n+x\n+y\n+z"
  static func card(
    _ id: String, title: String = "Approval requested", detail: String,
    kind: DecisionKind = .approval, permissions: PermissionOptions = PermissionOptions(),
    phase: String? = nil, policyName: String? = nil, acceptsFeedback: Bool = false,
    answered: Bool = false, mirrored: Bool = false
  ) -> DecisionCard {
    DecisionCard(
      id: id, carryingSessionId: sessionID, targetSessionId: mirrored ? "sess_c1" : sessionID,
      title: title, detail: detail, kind: kind, permissions: permissions, phase: phase,
      policyName: policyName, acceptsFeedback: acceptsFeedback, answered: answered)
  }
  static let approval = card(
    "elic_approve", detail: "Edit 3 files in auth.",
    permissions: .init(
      allowAllEdits: true, permissionDirectories: ["/workspace/omnigent/client-core"],
      rememberLabel: "Edit",
      files: [.init(path: "auth/refresh.rs", kind: nil, linesAdded: 42, linesRemoved: 7)]),
    policyName: "Edit files", acceptsFeedback: true)
  static let codexCommand = card(
    "elic_codex", detail: "Run the auth test suite.",
    permissions: .init(
      command: .init(
        command: "cargo test -p omnigent-core auth", cwd: "/workspace/omnigent",
        reason: "Verify fix"), execPolicyAmendment: ["cargo", "test"],
      persistModes: [.session, .always]))
  static let planReview = card(
    "elic_plan", title: "Review the plan", detail: "",
    permissions: .init(allowAllEdits: true, allowAutoMode: true, plan: "## Plan\n1. Fix"),
    acceptsFeedback: true)
  private static let choice = card(
    "elic_choice", title: "Response requested", detail: "Which branch?",
    kind: .choice(answerKey: "branch", options: ["main", "auth-refresh"]))
  private static let form = card(
    "elic_form", title: "Response requested", detail: "PR details.",
    kind: .form(fields: [.init(key: "title", title: "PR title", kind: .text, maxLength: 72)]))
  static let claudeBash = card(
    "elic_bash", detail: "Claude wants to call **Bash**",
    permissions: .init(rememberLabel: "Bash"), acceptsFeedback: true)
  static let decisions = [
    approval, codexCommand,
    card(
      "elic_agy", detail: "Run a terminal command.",
      permissions: .init(
        antigravity: .init(actionDescription: "Run npm install", alwaysAllowPattern: "npm install")),
      phase: "agy_permission", mirrored: true), planReview, choice, form,
    card(
      "elic_page", title: "Action required", detail: "Review payment.",
      kind: .externalPage(url: "https://payments.example.com/checkout/123")),
    card(
      "elic_url", detail: "Authorize MCP.",
      kind: .unsupported(reason: "Confirm online.", externalUrl: "https://example.com/oauth")),
    card("elic_done", detail: "Delete report.md?", answered: true),
  ]
  static let dockDecisions = [codexCommand, approval, claudeBash, choice, planReview, form]
  private static func section(
    _ id: String, _ title: String, _ summary: String, _ rows: [(String, String, String)]
  ) -> EventSection {
    EventSection(
      id: id, title: title, summary: summary,
      details: rows.map { DetailSection(id: $0.0, title: $0.1, text: $0.2) })
  }
  static let conversation = ConversationViewState(
    revision: 42, header: header, rows: [], decisions: [codexCommand, choice],
    sections: [
      section(
        "usage", "Usage", "84200 context tokens",
        [
          ("context_tokens", "Context tokens", "84200"),
          ("context_window", "Context window", "128000"),
          ("total_cost_usd", "Total cost (USD)", "0.42"),
        ]),
      section(
        "todos", "Tasks", "2 of 4 complete",
        [
          ("todo-0", "Completed: Read refresh.rs", "Read refresh.rs"),
          ("todo-1", "Completed: Coalesce", "Coalesce"),
          ("todo-2", "In Progress: Fix test", "Fix test"),
          ("todo-3", "Pending: Update web", "Update web"),
        ]),
    ], hasMoreHistory: true, connectionStatus: "Connected")
  private static func summary(
    _ id: String, _ title: String, status: SessionListStatus = .idle, hoursAgo: Double,
    agent: String = "Codex", pinned: Bool = false, readOnly: Bool = false, failure: String? = nil,
    attention: SessionAttentionState? = nil
  ) -> SessionSummary {
    SessionSummary(
      id: id, title: title, preview: "", status: status, isReadOnly: readOnly,
      updatedAt: Int64(now.timeIntervalSince1970 - hoursAgo * 3600),
      workspace: "/workspace/omnigent", agentName: agent, isPinned: pinned, isArchived: false,
      failureMessage: failure, attention: attention)
  }
  static let sessions: [SessionSummary] = [
    summary("sess_p1", "Release checklist", status: .needsResponse, hoursAgo: 1.5, pinned: true),
    summary(sessionID, "Refactor token refresh", status: .running, hoursAgo: 0.1),
    summary(
      "sess_a2", "Fix flaky SSE", status: .needsResponse, hoursAgo: 0.6, agent: "Claude Code"),
    summary("sess_a3", "Nightly bump", hoursAgo: 2, failure: "Invalid API key"),
    summary("sess_a4", "Design review", hoursAgo: 5, agent: "Pi", readOnly: true),
    summary("sess_y1", "Port query", hoursAgo: 27, attention: .unread),
    summary("sess_w1", "Memory growth", hoursAgo: 80, agent: "Antigravity"),
    summary("sess_m1", "Onboarding doc", hoursAgo: 24 * 12),
    summary("sess_o1", "WASM spike", hoursAgo: 24 * 60),
  ]
  static let sessionList = SessionListViewState(
    sessions: sessions, filter: .all, unreadIds: ["sess_a2", "sess_y1"],
    attentionCounts: ["sess_a2": 1, "sess_p1": 1],
    filterCounts: [.all: 9, .running: 1, .needsResponse: 2, .archived: 4], now: now)
  private static let projects = [
    SessionProject(id: "proj_gitspoke", name: "Gitspoke", sessionIds: ["sess_a2", "sess_y1"]),
    SessionProject(id: "proj_omni", name: "Omni", sessionIds: ["sess_w1"]),
  ]
  static let rowInfo: [String: SessionRowInfo] = [
    sessionID: .init(harness: "codex-native", repo: "omnigent", branch: "auth-refresh"),
    "sess_a2": .init(harness: "claude-native"), "sess_a3": .init(harness: "codex-native"),
    "sess_a4": .init(harness: "pi", isShared: true),
    "sess_y1": .init(harness: "codex-native", hasDraft: true),
    "sess_w1": .init(harness: "antigravity"),
    "sess_m1": .init(harness: "claude-native", isDisconnected: true),
  ]
  static let sidebar = SidebarViewState(
    list: sessionList, rowInfo: rowInfo, projects: projects, inboxCount: 2,
    servers: [
      .init(id: "dbx", name: "workspace-prod", url: "https://workspace.example.com"),
      .init(id: "local", name: "Local server", url: "http://127.0.0.1:6767"),
    ], currentServerID: "dbx")
  static let hosts = ComposerHosts(
    hosts: [
      .init(id: "host_cloud", name: "Cloud sandbox", kind: .cloud, isOnline: true),
      .init(id: "host_mbp", name: "Example MacBook", kind: .machine, isOnline: true),
      .init(id: "host_ci", name: "CI runner", kind: .machine, isOnline: false),
    ], selectedID: "host_mbp")
  static let slashCommands = [
    SlashCommand(name: "review", description: "Review changes", isSkill: true),
    SlashCommand(name: "compact", description: "Summarize"),
  ]
  static func childSection(
    _ id: String, title: String, state: AgentTreeActivity, agent: String? = nil,
    startedAgo: Int = 120
  ) -> EventSection {
    let rows =
      [("state", "State", state.rawValue)] + (agent.map { [("agent", "Agent", $0)] } ?? []) + [
        ("started", "Started", "\(Int(now.timeIntervalSince1970) - startedAgo)"),
        ("id", "Session ID", id),
      ]
    return EventSection(
      id: "child-\(id)", title: title, summary: state.title,
      details: rows.map { DetailSection(id: $0.0, title: $0.1, text: $0.2) }, sessionId: id)
  }
  static let subagentCommand = DecisionCard(
    id: "elic_child_cmd", carryingSessionId: sessionID, targetSessionId: "sess_c3",
    title: "Approval requested", detail: "Run migration check.", kind: .approval,
    permissions: .init(
      command: .init(
        command: "cargo run -p omnigent-cli -- migrate --check", cwd: "/workspace/omnigent",
        reason: "Confirm schema"), persistModes: [.session]))
  static var subagentConversation: ConversationViewState {
    var state = conversation
    state.sections += [
      childSection("sess_c1", title: "Write auth tests", state: .working, agent: "tester"),
      childSection("sess_c3", title: "Check migrations", state: .working, agent: "Codex"),
      childSection("sess_c2", title: "Review patch", state: .done, agent: "reviewer"),
    ]
    (state.decisions, state.header.status) = ([subagentCommand], .running)
    state.revision += 1
    return state
  }
  private static func boardCard(
    _ id: String, _ title: String, _ lane: ProjectBoardLane, _ attn: SessionAttentionState = .idle,
    _ ago: Double, members: [String] = [], unread: Bool = false, reqs: Int = 0, fail: String? = nil
  ) -> ProjectBoardCard {
    ProjectBoardCard(
      session: summary(id, title, hoursAgo: ago, failure: fail, attention: attn),
      info: SessionRowInfo(harness: "codex-native"), memberIDs: members, lane: lane,
      isUnread: unread, requests: reqs, preview: title)
  }
  static var boardState: ProjectBoardViewState {
    let proj = SessionProject(
      id: "proj_docs", name: "Docs site", sessionIds: [], projectID: "proj_docs")
    var state = ProjectBoardViewState(
      project: proj,
      columns: [
        .init(
          lane: .draft, cards: [boardCard("board_draft", "Write migration guide", .draft, .idle, 3)]
        ),
        .init(
          lane: .needsAttention,
          cards: [
            boardCard(
              "board_approval", "Fix flaky SSE reconnect test", .needsAttention, .needsYou, 0.4,
              reqs: 2),
            boardCard(
              "board_failed", "Nightly dependency bump", .needsAttention, .failed, 2,
              fail: "Invalid API key"),
          ]),
        .init(
          lane: .working,
          cards: [
            boardCard(
              "board_working", "Refactor token refresh", .working, .working, 0.05,
              members: ["board_working", "board_nested_a", "board_nested_b"])
          ]),
        .init(
          lane: .unread,
          cards: [
            boardCard("board_unread", "Port session query", .unread, .unread, 1, unread: true)
          ]),
        .init(lane: .done, cards: [boardCard("board_done", "Add screenshots", .done, .idle, 26)]),
      ])
    (state.details, state.projects, state.now) = (
      [.updated, .environment, .repo, .branch], [proj] + projects, now
    )
    return state
  }
  static var workflows: WorkflowsViewState {
    var (draft, theirs, yours, shared) = (
      WorkflowRowState(id: "wf_release", name: "Draft release notes", description: "D."),
      WorkflowRowState(id: "wf_oncall", name: "On-call handoff", description: "Handoff."),
      WorkflowListState(), WorkflowListState()
    )
    (draft.isDraft, theirs.sharedBy, yours.hasAny, shared.hasAny, shared.rows) = (
      true, "Ada Lovelace", true, true, [theirs]
    )
    yours.rows = [
      .init(id: "wf_triage", name: "Triage flaky tests", description: "Rerun."), draft,
      .init(id: "wf_review", name: "Review a pull request", description: "Read."),
    ]
    var state = WorkflowsViewState(yours: yours, shared: shared)
    state.offersAutomations = true
    return state
  }
  static var workflowDetail: WorkflowDetailState {
    let steps = [
      WorkflowStepState(id: "explore", number: 1, name: "Explore", row: 0, halfColumn: 0),
      WorkflowStepState(id: "file", number: 2, name: "Fix", row: 1, halfColumn: 0),
    ]
    let graph = WorkflowGraphState(
      steps: steps, edges: [.init(from: "explore", to: "file")], rows: 2, columns: 1)
    func run(
      _ id: String, _ sid: String, _ title: String, _ ago: TimeInterval, _ glyph: StepState,
      _ label: String, stop: Bool = false, archived: Bool = false
    ) -> WorkflowRunRowState {
      var item = WorkflowRunRowState(
        id: id, sessionID: sid, title: title, startedAt: now.addingTimeInterval(-ago), glyph: glyph,
        stateLabel: label)
      item.control = stop ? .stop : nil
      (item.steps, item.graph, item.isArchived) = (steps, graph, archived)
      return item
    }
    var state = WorkflowDetailState(
      id: "wf_triage", name: "Triage flaky tests", description: "Rerun.")
    (state.canRun, state.share, state.offersAutomations, state.graph, state.hasMoreRuns) = (
      true, .enabled, true, graph, true
    )
    state.runs = .loaded([
      run("run_1", sessionID, "Triage upload", 1_800, .running, "1 of 2 done", stop: true),
      run("run_3", "s_done", "Triage login", 90_000, .done, "Done", archived: true),
    ])
    return state
  }
}

enum ComposerSamples {
  private static func modes(
    _ title: String, _ rows: [(String, String, String, String, ApprovalRisk)], selected: String?
  ) -> ApprovalModes {
    ApprovalModes(
      title: title,
      options: rows.map {
        .init(id: $0.0, label: $0.1, detail: $0.2, harnessLabel: $0.3, risk: $0.4)
      },
      selectedID: selected)
  }
  static func codexModes(selected: String? = "approve-for-me") -> ApprovalModes {
    modes(
      "Codex approvals",
      [
        (
          "ask-for-approval", "Auto-edit", "Edits in workspace; asks for network",
          "Ask for approval", .autoEdit
        ),
        (
          "approve-for-me", "Auto-approve", "Asks only for unsafe actions", "Approve for me",
          .autoApprove
        ),
        ("full-access", "Full access", "Edits any file without asking", "Full Access", .fullAccess),
      ], selected: selected)
  }
  static func claudeModes(selected: String? = "default") -> ApprovalModes {
    modes(
      "Claude Code approvals",
      [
        ("default", "Ask first", "Asks before edits", "Manual", .ask),
        ("acceptEdits", "Auto-edit", "Applies file edits", "Accept edits", .autoEdit),
        ("plan", "Plan only", "Plans and reads", "Plan", .readOnly),
        ("auto", "Auto-approve", "Runs without asking", "Auto", .autoApprove),
      ], selected: selected)
  }
  static let codexConfiguration = ComposerConfiguration(
    harness: "codex-native", agentName: "Codex",
    harnessChoices: [
      .init(id: "agent_codex", name: "Codex", harness: "codex-native"),
      .init(id: "agent_claude", name: "Claude Code", harness: "claude-native"),
      .init(
        id: "agent_pi", name: "Pi", harness: "pi-native",
        unavailableReason: "Authentication required."),
    ], selectedAgentId: "agent_codex", modelOptions: PreviewData.models, selectedModelId: nil,
    selectedEffort: "high")
  static let context = ExecutionContext(
    agent: "Codex", harness: "codex-native", host: "Mac Studio", isHostOnline: true,
    server: "Omnigent (team)", directory: "/Users/example/src/omnigent", branch: "auth-refresh",
    sandbox: "None (runs on the host)")
  static var idle: ComposerViewState {
    ComposerViewState(
      configuration: codexConfiguration,
      hosts: ComposerHosts(hosts: PreviewData.hosts.hosts, selectedID: "host_mbp", isLocked: true),
      approvalModes: codexModes(), tray: ComposerTray(pullRequest: "#2041", contextFraction: 0.38),
      slashCommands: PreviewData.slashCommands, context: context, canSteer: true)
  }
  static var running: ComposerViewState {
    var state = idle
    state.isRunning = true
    state.tray?.contextFraction = 0.66
    state.queue = [
      .init(id: "q1", text: "Update the changelog"),
      .init(id: "q2", text: "Run auth tests", state: .failed(message: "The host is offline.")),
    ]
    return state
  }
}

@MainActor final class TabSpy {
  var calls: [String] = []
  init() {
    #if os(macOS)
      SystemSideEffects.reset()
    #endif
  }
  func take() -> [String] {
    defer { calls.removeAll() }
    return calls
  }
  private func rec(_ name: String) -> @MainActor () -> Void { { [self] in calls.append(name) } }
  private func rec<Value>(_ name: String) -> @MainActor (Value) -> Void {
    { [self] in calls.append("\(name) \($0)") }
  }
  var actions: TabActions {
    var acts = basicActions
    (
      acts.reopenClosed, acts.reopenTab, acts.moveToNewWindow, acts.setSplitFraction,
      acts.renameSession
    ) =
      (rec("reopen"), rec("reopen"), rec("new window"), rec("fraction"), rec("rename"))
    (acts.showInPane, acts.focusPane, acts.setViewMode) = (
      { [self] in calls.append("show \($0) \($1.rawValue)") },
      { [self] in calls.append("focus \($0.rawValue)") },
      { [self] in calls.append("view \($0) \($1.rawValue)") }
    )
    return acts
  }
  var newTabActions: NewTabPageActions {
    NewTabPageActions(
      newSideChat: rec("side chat"),
      newTerminal: { [self] in calls.append("terminal \($0 ?? "-")") },
      openBrowser: rec("browser"), openRemoteBrowser: rec("remote"))
  }
  var basicActions: TabActions {
    TabActions(
      select: rec("select"), close: rec("close"), newTab: rec("new tab"),
      move: { [self] in calls.append("move \($0) \($1)") },
      setPinned: { [self] in calls.append("pin \($0) \($1)") }, duplicate: rec("duplicate"),
      closeOthers: rec("close others"), closeToRight: rec("close right"))
  }
}

enum TabFixture {
  static func tab(
    _ id: String, _ kind: TabKind = .chat, status: TabStatus = .none, isPinned: Bool = false,
    isClosable: Bool = true, pane: TabPane? = nil
  ) -> TabItemState {
    var tab = TabItemState(
      id: id, kind: kind, title: id.capitalized, status: status, isPinned: isPinned)
    (tab.isClosable, tab.pane) = (isClosable, pane)
    return tab
  }
  static var pair: TabsState { TabsState(tabs: [tab("one"), tab("two")], selectedID: "one") }
}

enum FamilyFixture {
  static let familyID = "coord"
  private static let family = SessionFamilyInfo(
    id: familyID, representativeID: "coord", representativeTitle: "Coordinator")
  static func member(
    _ id: String, _ title: String, updatedAt: Int64, family: SessionFamilyInfo = family,
    isPinned: Bool = false, attention: SessionAttentionState? = nil
  ) -> SessionSummary {
    let isNested = family.representativeID.map { $0 != id } ?? false
    return SessionSummary(
      id: id, title: title, updatedAt: updatedAt, isPinned: isPinned, canPin: !isNested,
      attention: attention, isNestedMember: isNested, family: family)
  }
  static var coordinator: SessionSummary { member("coord", "Coordinator", updatedAt: 500) }
  static var implementation: SessionSummary { member("impl", "Implementation", updatedAt: 900) }
  static var review: SessionSummary { member("review", "Review", updatedAt: 300) }
  static let solo = SessionSummary(id: "solo", title: "Solo", updatedAt: 700)
  static let created: [String: Int64] = ["coord": 100, "impl": 200, "review": 300, "solo": 50]
  static var sessions: [SessionSummary] { [implementation, solo, coordinator, review] }
  static func state(_ sessions: [SessionSummary] = sessions) -> SidebarViewState {
    var state = SidebarViewState(list: SessionListViewState(sessions: sessions))
    state.rowInfo = created.mapValues { SessionRowInfo(createdAt: $0) }
    return state
  }
  static var pinnedState: SidebarViewState {
    let pinned = SessionFamilyInfo(
      id: familyID, representativeID: "coord", representativeTitle: "Coordinator", isPinned: true,
      pinnedAt: "1700000000000")
    return state([
      member("coord", "Coordinator", updatedAt: 500, family: pinned, isPinned: true),
      member("impl", "Implementation", updatedAt: 900, family: pinned), solo,
      member("review", "Review", updatedAt: 300, family: pinned),
    ])
  }
  static func ids(_ sessions: [SessionSummary]) -> [String] { sessions.map(\.id) }
}

#if os(macOS)
  @MainActor final class SidebarHarness: NativeSlot {
    private let observation = NativeObservation()
    init(in context: NativeViewContext = .init(), build: @escaping @MainActor () -> SidebarView) {
      super.init(frame: .zero)
      observation.observe { [weak self] in
        guard let self else { return }
        let next = build()
        if let content {
          next.update(content, in: context)
        } else {
          content = next.makeView(in: context)
        }
      }
    }
    convenience init(
      spy: SidebarSpy, actions: SidebarActions? = nil, isPeek: Bool = false,
      in context: NativeViewContext = .init()
    ) {
      let sel = NativeValue(get: { spy.selection }, set: { spy.selection = $0 })
      let search = NativeValue(get: { spy.search }, set: { spy.search = $0 })
      self.init(in: context.setting(\.isSidebarPeek, isPeek)) {
        SidebarView(
          state: spy.state, selection: sel, searchText: search, actions: actions ?? spy.actions)
      }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
  }

  @MainActor @Observable final class SidebarSpy {
    var calls: [String] = []
    var selection: SidebarDestination?
    var search = ""
    var state: SidebarViewState
    var (deletesSourceAutomations, offersMute) = (false, false)
    var mutedUnseen: Set<String> = []
    init(_ state: SidebarViewState) {
      self.state = state
      for key in [
        SidebarNavigationOrder.collapsedSectionsKey, SidebarNavigationOrder.expandedProjectsKey,
      ] { UserDefaults.standard.removeObject(forKey: key) }
      SystemSideEffects.reset()
    }
    func take() -> [String] {
      defer { calls.removeAll() }
      return calls
    }
    private func rec(_ name: String) -> @MainActor () -> Void { { [self] in calls.append(name) } }
    private func recID(_ name: String) -> @MainActor (SessionSummary) -> Void {
      { [self] in calls.append("\(name) \($0.id)") }
    }
    private func recProj(_ name: String) -> @MainActor (SessionProject) -> Void {
      { [self] in calls.append("\(name) \($0.id)") }
    }
    var sessionActions: SessionListActions {
      var acts = SessionListActions(
        setPinned: { [self] in calls.append("pin \($0.id) \($1)") },
        setArchived: { [self] in calls.append("archive \($0.id) \($1)") },
        rename: { [self] in calls.append("rename \($0.id) \($1)") },
        setUnread: { [self] in calls.append("unread \($0.id) \($1)") }, share: recID("share"),
        fork: recID("fork"),
        moveToProject: { [self] in calls.append("move \($0.id) \($1?.id ?? "none")") },
        stop: recID("stop"), delete: recID("delete"), leave: recID("leave"),
        openInNewWindow: recID("window"),
        webURL: { URL(string: "https://example.test/s/\($0.id)") },
        newSession: rec("new session"), retry: rec("retry"))
      (acts.openInSplit, acts.deletesSourceAutomations) = (recID("split"), deletesSourceAutomations)
      if offersMute {
        acts.setMuted = { [self] in calls.append("mute \($0.id) \($1)") }
        acts.hasUnseenWhileMuted = { [self] in mutedUnseen.contains($0) }
      }
      return acts
    }
    var actions: SidebarActions {
      var acts = SidebarActions(
        sessions: sessionActions, setDisplay: { [self] in calls.append("display \($0.show)") },
        setQuickFilter: { [self] in calls.append("filter \($0?.rawValue ?? "none")") },
        switchServer: { [self] in calls.append("server \($0.id)") }, addServer: rec("add server"),
        openServerSettings: rec("server settings"),
        undo: { [self] in calls.append("undo \($0.id)") }, dismissUndo: rec("dismiss undo"),
        viewArchived: rec("view archived"))
      (
        acts.deleteProject, acts.newSessionInProject, acts.openProjectSettings,
        acts.loadProjectPage, acts.signOut, acts.loadMoreSessions
      ) = (
        recProj("delete project"), recProj("new in"), recProj("project settings"),
        recProj("load project"), rec("sign out"), rec("load more")
      )
      acts.createProject = { [self] in calls.append("create \($0) \($1 ?? "-") \($2?.id ?? "-")") }
      acts.renameProject = { [self] in calls.append("rename project \($0.id) \($1) \($2 ?? "-")") }
      acts.dropSession = { [self] in calls.append("drop \($0.id) \($1)") }
      acts.setProjectSort = { [self] in calls.append("project sort \($0)") }
      acts.setGroupSort = { [self] in calls.append("sort \($0.key) \($1)") }
      acts.setArchivedMany = { [self] in
        calls.append("archive many \($0.map(\.id).joined(separator: ",")) \($1)")
      }
      acts.moveMany = { [self] in
        calls.append("move many \($0.map(\.id).joined(separator: ",")) \($1?.id ?? "none")")
      }
      acts.reorderProjects = { [self] in
        calls.append("reorder \($0.map(\.id).joined(separator: ","))")
      }
      acts.reorderGroup = { [self] in calls.append("order \($0.key) \($1.joined(separator: ","))") }
      acts.setFamilyCollapsed = { [self] key, collapsed in
        if collapsed {
          state.collapsedFamilies.insert(key)
        } else {
          state.collapsedFamilies.remove(key)
        }
      }
      return acts
    }
  }

  enum SidebarFixture {
    static let (beta, gamma) = (
      SessionSummary(id: "beta", title: "Beta"), SessionSummary(id: "gamma", title: "Gamma")
    )
    static var state: SidebarViewState {
      SidebarViewState(
        list: SessionListViewState(sessions: [
          SessionSummary(id: "pinned", title: "Pinned one", isPinned: true), beta, gamma,
        ]))
    }
    static let (pinnedRow, betaRow, gammaRow) = (6, 10, 11)
  }

  @MainActor final class PullRequestSpy {
    var calls: [String] = []
    var opened: [URL] = []
    var (linkFinished, commentFinished):
      ((@MainActor (Bool) -> Void)?, (@MainActor (Bool) -> Void)?) = (nil, nil)
    var open: @MainActor (URL) -> Void { { [self] in opened.append($0) } }
    func take() -> [String] {
      defer { calls.removeAll() }
      return calls
    }
    private func rec(_ name: String) -> @MainActor () -> Void { { [self] in calls.append(name) } }
    private func rec<Value>(_ name: String) -> @MainActor (Value) -> Void {
      { [self] in calls.append("\(name) \($0)") }
    }
    var actions: PullRequestPanelActions {
      var acts = PullRequestPanelActions()
      (acts.select, acts.showList, acts.unlink, acts.refresh) = (
        rec("select"), rec("show list"), rec("unlink"), rec("refresh")
      )
      acts.link = { [self] address, done in
        calls.append("link \(address)")
        linkFinished = done
      }
      (
        acts.loadLabels, acts.loadReviewers, acts.loadMergeMethods, acts.merge,
        acts.disableAutoMerge, acts.dismissError
      ) = (
        rec("load labels"), rec("load reviewers"), rec("load methods"), rec("merge"),
        rec("disable auto-merge"), rec("dismiss error")
      )
      acts.setLabel = { [self] in calls.append("label \($0) \($1)") }
      acts.setReviewer = { [self] in calls.append("reviewer \($0) \($1)") }
      acts.comment = { [self] text, done in
        calls.append("comment \(text)")
        commentFinished = done
      }
      return acts
    }
    var extras: PullRequestPanelExtras {
      var extras = PullRequestPanelExtras()
      extras.actions = actions
      return extras
    }
  }

  enum PullRequestFixture {
    static let (url, otherURL) = (
      "https://example.test/acme/app/pull/7", "https://example.test/acme/app/pull/8"
    )
    static var two: [PullRequestSummary] {
      [summary(), summary(id: "8", number: 8, url: otherURL)]
    }
    static func summary(
      id: String = "7", number: Int = 7, status: PullRequestSummary.Status = .open,
      url: String = Self.url, detail: String? = nil
    ) -> PullRequestSummary {
      PullRequestSummary(
        id: id, number: number, title: "Add the sidebar", repo: "acme/app", url: url,
        status: status, detail: detail)
    }
    static var detail: PullRequestDetailViewState {
      PullRequestDetailViewState(
        detail: PullRequestDetail(
          number: 7, title: "Add the sidebar", url: url, status: .open,
          condition: PullRequestCondition(.ready), author: nil, baseRef: nil, headRef: nil,
          headSha: nil, baseSha: nil, body: nil,
          checks: PullRequestChecks(
            passing: 0, failing: 0, pending: 0, cancelled: 0, skipped: 0, total: 0, partial: false,
            runs: []), checksSupported: true, comments: [], commentsPartial: false,
          timelineEvents: [], timelinePartial: false, reviewers: nil, labels: nil,
          mergeStateStatus: nil, reportsMergeState: false, autoMergeMethod: nil,
          headRepositoryUrl: nil),
        capabilities: PullRequestCapabilities(
          labelEditing: false, merging: false, commentPosting: false, reviewerEditing: false,
          detailsEditing: false, attachmentUploads: false, reviewThreads: false,
          reviewThreadReplies: false, reviewThreadCreation: false, commitHistory: false,
          lineCounts: false, linkedPrDiff: false, accountSwitching: false,
          baseRemoteSelection: false, mergeAsAccount: false), numberPrefix: "#",
        context: "acme/app: sidebar to main", providerName: "GitHub")
    }
  }

  @MainActor enum SandboxFixture {
    private static let ops = [
      SandboxStatusState.Operation(id: "wake", title: "Wake", help: "Brings the sandbox back."),
      SandboxStatusState.Operation(
        id: "stop", title: "Stop Agent", help: "Ends the agent\u{2019}s process.",
        isDestructive: true),
    ]
    static func state(
      _ mark: SandboxStatusState.Mark, _ summary: String,
      operations: [SandboxStatusState.Operation] = ops
    ) -> SandboxStatusState {
      SandboxStatusState(
        mark: mark, title: "Modal Sandbox", summary: summary, operations: operations)
    }
    static var running: SandboxStatusState {
      var state = state(.running, "Running")
      (state.host, state.runner) = (.online, .online)
      return state
    }
    static func actions(_ log: HostLog, refusal: String? = nil) -> SandboxStatusActions {
      SandboxStatusActions { id in
        log.add(id)
        return refusal
      }
    }
  }
#endif

nonisolated extension OmnigentCoreFFI.DetailSection {
  init(id: String, title: String, text: String) {
    self.init(id: id, title: title, text: text, isCode: false)
  }
}
nonisolated extension OmnigentCoreFFI.Attachment {
  init(
    id: String, kind: AttachmentKind, title: String, reference: String? = nil,
    mimeType: String? = nil, isEmbedded: Bool = false, _: Void = ()
  ) {
    self.init(
      id: id, kind: kind, title: title, reference: reference, mimeType: mimeType,
      isEmbedded: isEmbedded)
  }
}
nonisolated extension OmnigentCoreFFI.QuestionReply {
  init(answer: String) { self.init(question: nil, answer: answer) }
}
nonisolated extension PermissionOptions {
  init(
    allowAllEdits: Bool = false, allowAutoMode: Bool = false, permissionDirectories: [String] = [],
    rememberLabel: String? = nil, plan: String? = nil, command: CommandApproval? = nil,
    execPolicyAmendment: [String]? = nil, persistModes: [PersistMode] = [],
    antigravity: AntigravityPermission? = nil, files: [DecisionFileChange] = [],
    suggestions: [PermissionSuggestion] = [], nativeDelivery: NativeDelivery? = nil
  ) {
    self.init(
      allowAllEdits: allowAllEdits, allowAutoMode: allowAutoMode,
      permissionDirectories: permissionDirectories, rememberLabel: rememberLabel, plan: plan,
      command: command, execPolicyAmendment: execPolicyAmendment, persistModes: persistModes,
      antigravity: antigravity, fileChanges: files, suggestions: suggestions, planModes: [],
      nativeDelivery: nativeDelivery)
  }
}
nonisolated extension OmnigentUIComponents.DecisionCard {
  init(
    id: String, carryingSessionId: String, targetSessionId: String? = nil, title: String,
    detail: String, kind: DecisionKind, permissions: PermissionOptions = PermissionOptions(),
    phase: String? = nil, policyName: String? = nil, acceptsFeedback: Bool = false,
    answered: Bool = false, message: String? = nil, toolInput: String? = nil
  ) {
    self.init(
      OmnigentCoreFFI.DecisionCard(
        id: id, carryingSessionId: carryingSessionId,
        targetSessionId: targetSessionId ?? carryingSessionId, title: title, detail: detail,
        message: message, toolInput: toolInput, kind: kind, permissions: permissions, phase: phase,
        policyName: policyName, acceptsFeedback: acceptsFeedback, answered: answered,
        agentKeepsWorking: false))
  }
}
nonisolated extension FormOption {
  init(value: String, label: String, preview: String = "") {
    self.init(value: value, label: label, detail: "", preview: preview)
  }
}
nonisolated extension FormField {
  init(
    key: String, title: String, detail: String = "", kind: FieldKind, required: Bool = true,
    options: [FormOption] = [], allowsCustom: Bool = false, isSecret: Bool = false,
    exactText: Bool = false, maxLength: UInt64? = nil, format: TextFormat? = nil,
    defaultValue: ElicitationValue? = nil, acceptsNotes: Bool = false
  ) {
    self.init(
      key: key, title: title, detail: detail, kind: kind, required: required, options: options,
      allowsCustom: allowsCustom, isSecret: isSecret, exactText: exactText, minimum: nil,
      maximum: nil, minLength: nil, maxLength: maxLength, minItems: nil, maxItems: nil,
      format: format, defaultValue: defaultValue, acceptsNotes: acceptsNotes)
  }
}
nonisolated extension FormProblem {
  init(message: String, fieldKey: String? = nil) { self.init(fieldKey: fieldKey, message: message) }
}
nonisolated extension OmnigentCoreFFI.EventSection {
  init(id: String, title: String, summary: String, sessionId: String?) {
    self.init(id: id, title: title, summary: summary, details: [], sessionId: sessionId)
  }
}
nonisolated extension CreationHost {
  init(hostId: String, name: String, status: String) {
    self.init(
      hostId: hostId, name: name, status: status, sandboxProvider: nil, configuredHarnesses: nil,
      isAvailable: status == "online")
  }
}
nonisolated extension CreationAgent {
  init(id: String, name: String, harness: String? = nil, description: String? = nil) {
    self.init(id: id, name: name, harness: harness, description: description, pickerSection: .agent)
  }
}
nonisolated extension CreationSelection {
  init(hostId: String, agentId: String) {
    self.init(hostId: hostId, agentId: agentId, workspace: "", model: nil)
  }
}
nonisolated extension SlashCommand {
  init(
    name: String, prefix: String = "/", description: String = "", isSkill: Bool = false,
    _: Void = ()
  ) { self.init(name: name, prefix: prefix, description: description, isSkill: isSkill) }
}
nonisolated extension ReplyQuote { init(text: String) { self.init(before: "", text: text) } }
nonisolated extension AgentTreeNode {
  init(
    id: String, parentID: String? = nil, depth: Int = 0, name: String,
    role: AgentTreeRole = .generic, activity: AgentTreeActivity = .idle,
    statusLabel: String = "Idle", statusDetail: String? = nil, isSettled: Bool = false,
    preview: String? = nil, routedModel: String? = nil, childCount: Int = 0
  ) {
    self.init(
      AgentNode(
        sessionId: id, parentId: parentID, depth: UInt32(max(0, depth)), name: name, role: role,
        activity: activity, statusLabel: statusLabel, statusDetail: statusDetail,
        isSettled: isSettled, preview: preview, routedModel: routedModel,
        childCount: UInt32(max(0, childCount)), isSideChat: false, harness: nil))
  }
}
nonisolated extension TaskRow {
  init(
    id: String, number: Int, name: String, state: TaskState, stateLabel: String,
    detail: TaskDetailLine? = nil, endedAt: Date? = nil, runningSince: Date? = nil,
    action: TaskMenuItem? = nil, markerRowID: String? = nil, dependsOn: [String] = []
  ) {
    self.init(
      id: id, number: UInt32(max(0, number)), name: name, state: state, stateLabel: stateLabel,
      native: false, detail: detail, goal: nil,
      endedAt: endedAt.map { Int64($0.timeIntervalSince1970) },
      startedAt: runningSince.map { Int64($0.timeIntervalSince1970) },
      countsUp: runningSince != nil, action: action?.kind, actionTitle: action?.title,
      markerId: markerRowID, failedNames: [], dependsOnNames: dependsOn, pendingNames: [],
      history: [])
  }
}
nonisolated extension TasksView {
  init(
    planName: String? = nil, updatedAt: Date? = nil, summary: String, counts: [TaskCountLine] = [],
    paused: String? = nil, canStop: Bool = false, canContinue: Bool = false, fromPlan: Bool = false,
    rows: [TaskRowState]
  ) {
    self.init(
      planName: planName, workflowId: nil, fromPlan: fromPlan, native: rows.allSatisfy(\.native),
      updatedAt: updatedAt.map { Int64($0.timeIntervalSince1970) }, summary: summary,
      finished: UInt32(rows.count { $0.state == .done }), preview: nil, counts: counts,
      paused: paused, canStop: canStop, stopping: false, canContinue: canContinue, rows: rows)
  }
}
nonisolated extension InboxSuggestion {
  init(
    kindLabel: String, title: String, body: String, links: [InboxLink] = [], actions: [String] = [],
    sourceTitle: String = "its session", dismissChoices: [InboxDismissChoice] = [],
    isAdvisor: Bool = false
  ) {
    self.init(
      AgentInboxItemRecord(
        id: "", sourceSessionId: "", agentId: "", kind: "", kindLabel: kindLabel, title: title,
        bodyMd: body, preview: "", links: links,
        actions: actions.map { InboxActionRecord(label: $0, prompt: "") }, charts: [],
        isUnread: true, isOpen: true, createdAt: 0),
      sourceTitle: sourceTitle, dismissChoices: dismissChoices, isAdvisor: isAdvisor)
    self.record.kindLabel = kindLabel
  }
}
nonisolated extension AutomationFailureRecord {
  init(automationID: String, name: String, reason: String) {
    self.init(taskId: automationID, taskName: name, runId: "", reason: reason, at: 0)
  }
}
nonisolated extension ReviewComment {
  init(id: String, author: String, date: Date?, body: String, url: URL?, hidden: Bool) {
    self.init(
      publication: nil, id: id, author: author, body: body, createdAt: date?.formatted(.iso8601),
      url: url?.absoluteString, minimized: hidden)
  }
}
nonisolated extension PullRequestReviewThreadState {
  init(id: String, lineLabel: String, comments: [PullRequestReviewCommentRow]) {
    self.init(
      thread: ReviewThread(
        id: id, path: "", side: nil, line: nil, startLine: nil, startSide: nil, originalLine: nil,
        originalStartLine: nil, onFile: true, resolved: false, outdated: false,
        canChangeResolution: false, canReply: false, diffHunk: "",
        comments: ReviewCommentPage(
          comments: comments, hasMore: false, nextCursor: nil, warning: nil)))
    self.lineLabelOverride = lineLabel
  }
}
nonisolated extension PullRequestTimelineEvent {
  init(
    id: String, kind: TimelineEventKind, author: String, date: Date?, sha: String?,
    message: String?, url: URL?
  ) {
    self.init(
      id: id, kind: kind, author: author, createdAt: date?.formatted(.iso8601),
      url: url?.absoluteString, sha: sha, message: message)
  }
}
nonisolated extension DefaultPolicyRecord {
  init(
    id: String, name: String, detail: String = "", isEnabled: Bool = true, isReadOnly: Bool = false
  ) { self.init(id: id, name: name, handler: detail, enabled: isEnabled, fromConfig: isReadOnly) }
}
nonisolated extension McpServiceRecord {
  init(
    id: String, name: String, detail: String = "", isConnected: Bool, tools: [String] = [],
    acceptsToken: Bool = false, canDisconnect: Bool = false
  ) {
    self.init(
      id: id, title: name, description: detail.isEmpty ? nil : detail, connected: isConnected,
      tools: tools, acceptsToken: acceptsToken, canDisconnect: canDisconnect,
      connectsInBrowser: false)
  }
}
nonisolated extension ProviderConnectionRecord {
  init(id: String, name: String = "", isConnected: Bool, account: String? = nil) {
    self.init(provider: id, connected: isConnected, account: account)
  }
}
nonisolated extension PolicyParam {
  init(
    id: String, kind: PolicyParamKind, detail: String? = nil, defaultValue: String = "",
    options: [String] = []
  ) {
    self.init(
      key: id, kind: kind, description: detail, defaultValue: defaultValue, options: options,
      required: false)
  }
}
nonisolated extension SessionLiveness.Signals {
  init(runnerOnline: Bool?, hostOnline: Bool?, hostID: String?) {
    self.init(
      sandbox: SandboxSignals(
        launch: nil, profile: nil, hostSandbox: nil, hostId: hostID, hostOnline: hostOnline,
        runnerOnline: runnerOnline, hostResumable: false, turnActive: false, canEdit: true,
        isOwner: true))
  }
}
nonisolated extension AutomationRow {
  init(
    id: String, name: String, scheduleText: String, nextRunText: String? = nil,
    isPaused: Bool = false
  ) {
    self.init(
      Automation(
        id: id, name: name, prompt: "", workflowId: nil, workflowDetails: nil, rrule: "",
        scheduleText: scheduleText, agentId: "", timezone: "", continuesSession: false,
        state: isPaused ? .paused : .active, nextRunAt: nil, lastRunAt: nil, lastRunStatus: nil,
        lastRunSessionId: nil, updatedAt: 0, modelOverride: nil, reasoningEffort: nil,
        permissionMode: nil, sessionId: nil, hostId: nil, workspace: nil, baseBranch: nil,
        runsInSandbox: false, projectId: nil, isTrigger: false, mcpServices: [], maxCostUsd: nil,
        sourceSessionId: nil, sharedWithMe: false, ownerName: "", shareable: false), now: .now)
    self.nextRunText = nextRunText
  }
}
nonisolated extension WorkflowRowState {
  init(id: String, name: String, description: String) {
    self.init(
      SavedWorkflow(
        id: id, name: name, description: description, isDraft: false, sharedWithMe: false,
        ownerDisplayName: nil, shareable: false, createdAt: 0, updatedAt: 0))
  }
}
nonisolated extension WorkflowStepState {
  init(
    id: String, number: Int, name: String, goal: String? = nil, row: Int = 0, halfColumn: Int = 0
  ) {
    self.init(
      step: PlanStep(id: id, name: name, goal: goal, dependsOn: []),
      node: StepNode(
        id: id, number: UInt32(clamping: number), row: UInt32(clamping: row),
        halfColumn: UInt32(clamping: halfColumn)))
  }
}
nonisolated extension WorkflowGraphState {
  init(steps: [WorkflowStepState], edges: [StepEdge], rows: Int, columns: Int) {
    self.init(steps: [])
    self.steps = steps
    self.layout = StepsLayout(
      nodes: steps.map(\.node), edges: edges, rows: UInt32(clamping: rows),
      columns: UInt32(clamping: columns))
  }
}
nonisolated extension UsageSessionRow {
  init(id: String, title: String, model: String, harness: String, updatedAt: Date, costUSD: Double)
  {
    self.init(
      SessionUsage(
        id: id, title: title, createdAt: 0, updatedAt: Int64(updatedAt.timeIntervalSince1970),
        costUsd: costUSD, models: model.isEmpty ? [] : [.init(model: model, costUsd: costUSD)],
        harness: harness))
  }
}
nonisolated extension ForkHost {
  init(id: String, name: String, unavailableReason: String? = nil) {
    self.init(hostId: id, name: name, unavailableReason: unavailableReason)
  }
}

// swiftlint:enable discouraged_optional_boolean discouraged_optional_collection function_parameter_count
