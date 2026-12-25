import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import Testing

@testable import OmnigentUIComponents

typealias DecisionCard = OmnigentUIComponents.DecisionCard
typealias SessionSummary = OmnigentUIComponents.SessionSummary
typealias Row = OmnigentUIComponents.Row
typealias Attachment = OmnigentCoreFFI.Attachment
typealias Ctx = NativeViewContext
typealias PData = PreviewData
typealias Loc = SourceLocation
nonisolated var stdDefs: UserDefaults { .standard }
func nval<T>(_ val: T) -> NativeValue<T> { .local(val) }
#if os(macOS)
  import AppKit
  import Observation
  import OmnigentViewTesting
#endif
// swiftlint:disable discouraged_optional_boolean discouraged_optional_collection function_parameter_count
nonisolated func chk(_ conds: Bool..., loc: Loc = #_sourceLocation) {
  for cond in conds { #expect(cond, sourceLocation: loc) }
}
nonisolated func req<T>(_ val: T?, _ msg: Comment? = nil, loc: Loc = #_sourceLocation) throws -> T {
  try #require(val, msg, sourceLocation: loc)
}
nonisolated func also<T>(_ act: () throws -> Void, _ val: @autoclosure () throws -> T) rethrows -> T
{
  try act()
  return try val()
}
nonisolated func reqURL(_ text: String) throws -> URL { try req(URL(string: text)) }
nonisolated func exURL(_ path: String) throws -> URL { try reqURL("https://example.com/\(path)") }
nonisolated func tempURL(_ name: String = UUID().uuidString) -> URL {
  FileManager.default.temporaryDirectory.appending(path: name)
}
nonisolated func rep(_ str: String, _ cnt: Int) -> String { String(repeating: str, count: cnt) }
nonisolated func rng(_ loc: Int, _ len: Int) -> NSRange { NSRange(location: loc, length: len) }
nonisolated func pos(_ xPos: CGFloat, _ yPos: CGFloat) -> CGPoint { CGPoint(x: xPos, y: yPos) }
nonisolated func dim(_ wid: CGFloat, _ hgt: CGFloat) -> CGSize { CGSize(width: wid, height: hgt) }
nonisolated func box(_ xPos: CGFloat, _ yPos: CGFloat, _ wid: CGFloat, _ hgt: CGFloat) -> CGRect {
  CGRect(x: xPos, y: yPos, width: wid, height: hgt)
}
nonisolated func epoch(_ sec: TimeInterval) -> Date { Date(timeIntervalSince1970: sec) }
nonisolated func attr(_ str: String) -> AttributedString { AttributedString(str) }
nonisolated func evtSec(
  _ id: String, _ title: String = "", _ sum: String = "", _ rows: (String, String, String)...
) -> EventSection {
  .init(
    id: id, title: title, summary: sum,
    details: rows.map { DetailSection(id: $0.0, title: $0.1, text: $0.2) })
}
@MainActor func ctx<T>(_ path: WritableKeyPath<Ctx, T>, _ val: T) -> Ctx {
  Ctx().setting(path, val)
}
nonisolated private func scratchSuite(_ prefix: String) throws -> (UserDefaults, String) {
  let suite = "omnigent.test.\(prefix).\(UUID().uuidString)"
  let defs = try req(UserDefaults(suiteName: suite))
  return also({ defs.removePersistentDomain(forName: suite) }, (defs, suite))
}
nonisolated func makeDefs(_ prefix: String = "test") throws -> UserDefaults {
  try scratchSuite(prefix).0
}
nonisolated func withDefs<Res>(_ prefix: String = "test", _ body: (UserDefaults) throws -> Res)
  throws -> Res
{
  let (defs, suite) = try scratchSuite(prefix)
  defer { defs.removePersistentDomain(forName: suite) }
  return try body(defs)
}
@MainActor func withDefs<Res>(_ prefix: String = "test", _ body: (UserDefaults) async throws -> Res)
  async throws -> Res
{
  let (defs, suite) = try scratchSuite(prefix)
  defer { defs.removePersistentDomain(forName: suite) }
  return try await body(defs)
}
enum PreviewData {
  private static let sid = "sess_7Hq2"
  static let now = epoch(1_793_520_000)
  static let models = [
    ModelOption(
      id: "gpt-5.2-codex", model: "gpt-5.2-codex", displayName: "GPT-5.2 Codex",
      defaultReasoningEffort: "medium", supportedReasoningEfforts: ["low", "medium", "high"],
      isDefault: true),
    .init(
      id: "gpt-5.2", model: "gpt-5.2", displayName: "GPT-5.2",
      supportedReasoningEfforts: ["minimal", "low", "medium", "high"]),
    .init(id: "o4-mini", displayName: "o4-mini", hidden: true),
  ]
  static let header = SessionHeader(
    id: sid, title: "Refactor token refresh and add tests", status: .running, permissionLevel: 3,
    settings: .init(
      agentId: "agent_codex", harness: "codex-native", wrapper: "codex-native-ui",
      modelOverride: .value(value: "gpt-5.2-codex"), baseModel: "gpt-5.2",
      reasoningEffort: .value(value: "high"), modelOptions: models, hostId: "host_mbp",
      hostOnline: true, runnerOnline: true, runnerBound: true, routingMode: "on"))
  static let patch = "--- a\n+++ b\n@@ -1,3 +1,4 @@\n-a\n-b\n-c\n+w\n+x\n+y\n+z"
  static func card(
    _ id: String, title: String = "Approval requested", detail: String,
    kind: DecisionKind = .approval, permissions: PermissionOptions = .init(), phase: String? = nil,
    policyName: String? = nil, acceptsFeedback: Bool = false, answered: Bool = false,
    mirrored: Bool = false
  ) -> DecisionCard {
    .init(
      id: id, carryingSessionId: sid, targetSessionId: mirrored ? "sess_c1" : sid, title: title,
      detail: detail, kind: kind, permissions: permissions, phase: phase, policyName: policyName,
      acceptsFeedback: acceptsFeedback, answered: answered)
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
    "elic_bash", detail: "Claude wants to call **Bash**", permissions: .init(rememberLabel: "Bash"),
    acceptsFeedback: true)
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
  static let conversation = ConversationViewState(
    revision: 42, header: header, rows: [], decisions: [codexCommand, choice],
    sections: [
      evtSec(
        "usage", "Usage", "84200 context tokens", ("context_tokens", "Context tokens", "84200"),
        ("context_window", "Context window", "128000"),
        ("total_cost_usd", "Total cost (USD)", "0.42")),
      evtSec(
        "todos", "Tasks", "2 of 4 complete",
        ("todo-0", "Completed: Read refresh.rs", "Read refresh.rs"),
        ("todo-1", "Completed: Coalesce", "Coalesce"),
        ("todo-2", "In Progress: Fix test", "Fix test"),
        ("todo-3", "Pending: Update web", "Update web")),
    ], hasMoreHistory: true, connectionStatus: "Connected")
  private static func sum(
    _ id: String, _ title: String, status: SessionListStatus = .idle, ago: Double,
    agt: String = "Codex", pin: Bool = false, readOnly: Bool = false, fail: String? = nil,
    attn: SessionAttentionState? = nil
  ) -> SessionSummary {
    .init(
      id: id, title: title, preview: "", status: status, isReadOnly: readOnly,
      updatedAt: Int64(now.timeIntervalSince1970 - ago * 3600), workspace: "/workspace/omnigent",
      agentName: agt, isPinned: pin, isArchived: false, failureMessage: fail, attention: attn)
  }
  static let sessions: [SessionSummary] = [
    sum("sess_p1", "Release checklist", status: .needsResponse, ago: 1.5, pin: true),
    sum(sid, "Refactor token refresh", status: .running, ago: 0.1),
    sum("sess_a2", "Fix flaky SSE", status: .needsResponse, ago: 0.6, agt: "Claude Code"),
    sum("sess_a3", "Nightly bump", ago: 2, fail: "Invalid API key"),
    sum("sess_a4", "Design review", ago: 5, agt: "Pi", readOnly: true),
    sum("sess_y1", "Port query", ago: 27, attn: .unread),
    sum("sess_w1", "Memory growth", ago: 80, agt: "Antigravity"),
    sum("sess_m1", "Onboarding doc", ago: 24 * 12), sum("sess_o1", "WASM spike", ago: 24 * 60),
  ]
  static let sessionList = SessionListViewState(
    sessions: sessions, filter: .all, unreadIds: ["sess_a2", "sess_y1"],
    attentionCounts: ["sess_a2": 1, "sess_p1": 1],
    filterCounts: [.all: 9, .running: 1, .needsResponse: 2, .archived: 4], now: now)
  private static let projects = [
    SessionProject(id: "proj_gitspoke", name: "Gitspoke", sessionIds: ["sess_a2", "sess_y1"]),
    .init(id: "proj_omni", name: "Omni", sessionIds: ["sess_w1"]),
  ]
  static let rowInfo: [String: SessionRowInfo] = [
    sid: .init(harness: "codex-native", repo: "omnigent", branch: "auth-refresh"),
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
    .init(name: "compact", description: "Summarize"),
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
    return .init(
      id: "child-\(id)", title: title, summary: state.title,
      details: rows.map { DetailSection(id: $0.0, title: $0.1, text: $0.2) }, sessionId: id)
  }
  static let subagentCommand = DecisionCard(
    id: "elic_child_cmd", carryingSessionId: sid, targetSessionId: "sess_c3",
    title: "Approval requested", detail: "Run migration check.", kind: .approval,
    permissions: .init(
      command: .init(
        command: "cargo run -p omnigent-cli -- migrate --check", cwd: "/workspace/omnigent",
        reason: "Confirm schema"), persistModes: [.session]))
  static var subagentConversation: ConversationViewState {
    var cur = conversation
    cur.sections += [
      childSection("sess_c1", title: "Write auth tests", state: .working, agent: "tester"),
      childSection("sess_c3", title: "Check migrations", state: .working, agent: "Codex"),
      childSection("sess_c2", title: "Review patch", state: .done, agent: "reviewer"),
    ]
    (cur.decisions, cur.header.status, cur.revision) = (
      [subagentCommand], .running, cur.revision + 1
    )
    return cur
  }
  private static func boardCard(
    _ id: String, _ title: String, _ lane: ProjectBoardLane, _ attn: SessionAttentionState = .idle,
    _ ago: Double, members: [String] = [], unread: Bool = false, reqs: Int = 0, fail: String? = nil
  ) -> ProjectBoardCard {
    .init(
      session: sum(id, title, ago: ago, fail: fail, attn: attn),
      info: .init(harness: "codex-native"), memberIDs: members, lane: lane, isUnread: unread,
      requests: reqs, preview: title)
  }
  static var boardState: ProjectBoardViewState {
    let proj = SessionProject(
      id: "proj_docs", name: "Docs site", sessionIds: [], projectID: "proj_docs")
    let cards = [
      boardCard("board_draft", "Write migration guide", .draft, .idle, 3),
      boardCard(
        "board_approval", "Fix flaky SSE reconnect test", .needsAttention, .needsYou, 0.4, reqs: 2),
      boardCard(
        "board_failed", "Nightly dependency bump", .needsAttention, .failed, 2,
        fail: "Invalid API key"),
      boardCard(
        "board_working", "Refactor token refresh", .working, .working, 0.05,
        members: ["board_working", "board_nested_a", "board_nested_b"]),
      boardCard("board_unread", "Port session query", .unread, .unread, 1, unread: true),
      boardCard("board_done", "Add screenshots", .done, .idle, 26),
    ]
    let cols = ProjectBoardLane.allCases.map { lane in
      ProjectBoardColumn(lane: lane, cards: cards.filter { $0.lane == lane })
    }
    var cur = ProjectBoardViewState(project: proj, columns: cols)
    cur.details = [.updated, .environment, .repo, .branch]
    (cur.projects, cur.now) = ([proj] + projects, now)
    return cur
  }
  static var workflows: WorkflowsViewState {
    var draft = WorkflowRowState(id: "wf_release", name: "Draft release notes", description: "D.")
    var theirs = WorkflowRowState(id: "wf_oncall", name: "On-call handoff", description: "Handoff.")
    var (yours, shared) = (WorkflowListState(), WorkflowListState())
    (draft.isDraft, theirs.sharedBy, yours.hasAny) = (true, "Ada Lovelace", true)
    (shared.hasAny, shared.rows) = (true, [theirs])
    yours.rows = [
      .init(id: "wf_triage", name: "Triage flaky tests", description: "Rerun."), draft,
      .init(id: "wf_review", name: "Review a pull request", description: "Read."),
    ]
    var cur = WorkflowsViewState(yours: yours, shared: shared)
    return also({ cur.offersAutomations = true }, cur)
  }
  static var workflowDetail: WorkflowDetailState {
    let steps = [
      WorkflowStepState(id: "explore", number: 1, name: "Explore", row: 0, halfColumn: 0),
      .init(id: "file", number: 2, name: "Fix", row: 1, halfColumn: 0),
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
      (item.control, item.steps, item.graph) = (stop ? .stop : nil, steps, graph)
      return also({ item.isArchived = archived }, item)
    }
    var cur = WorkflowDetailState(
      id: "wf_triage", name: "Triage flaky tests", description: "Rerun.")
    (cur.canRun, cur.share, cur.offersAutomations) = (true, .enabled, true)
    (cur.graph, cur.hasMoreRuns) = (graph, true)
    cur.runs = .loaded([
      run("run_1", sid, "Triage upload", 1_800, .running, "1 of 2 done", stop: true),
      run("run_3", "s_done", "Triage login", 90_000, .done, "Done", archived: true),
    ])
    return cur
  }
}
enum ComposerSamples {
  private static func modes(
    _ title: String, _ rows: [(String, String, String, String, ApprovalRisk)], selected: String?
  ) -> ApprovalModes {
    let opts = rows.map {
      ApprovalModeOption(id: $0.0, label: $0.1, detail: $0.2, harnessLabel: $0.3, risk: $0.4)
    }
    return .init(title: title, options: opts, selectedID: selected)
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
    ], selectedAgentId: "agent_codex", modelOptions: PData.models, selectedModelId: nil,
    selectedEffort: "high")
  static let context = ExecutionContext(
    agent: "Codex", harness: "codex-native", host: "Mac Studio", isHostOnline: true,
    server: "Omnigent (team)", directory: "/Users/example/src/omnigent", branch: "auth-refresh",
    sandbox: "None (runs on the host)")
  static var idle: ComposerViewState {
    .init(
      configuration: codexConfiguration,
      hosts: ComposerHosts(hosts: PData.hosts.hosts, selectedID: "host_mbp", isLocked: true),
      approvalModes: codexModes(), tray: .init(pullRequest: "#2041", contextFraction: 0.38),
      slashCommands: PData.slashCommands, context: context, canSteer: true)
  }
  static var running: ComposerViewState {
    var cur = idle
    cur.isRunning = true
    cur.tray?.contextFraction = 0.66
    cur.queue = [
      .init(id: "q1", text: "Update the changelog"),
      .init(id: "q2", text: "Run auth tests", state: .failed(message: "The host is offline.")),
    ]
    return cur
  }
}
@MainActor final class TabSpy {
  private let log = ActionLog()
  var calls: [String] {
    get { log.entries }
    set { log.entries = newValue }
  }
  init() {
    #if os(macOS)
      Side.reset()
    #endif
  }
  func take() -> [String] { log.take() }
  #if os(macOS)
    func got(_ want: [String], loc: Loc = #_sourceLocation) -> UIStep {
      .exp(self.take() == want, loc)
    }
  #endif
  var actions: TabActions {
    var acts = basicActions
    (acts.reopenClosed, acts.reopenTab) = (log.tap("reopen"), log.tap("reopen"))
    (acts.moveToNewWindow, acts.setSplitFraction) = (log.tap("new window"), log.tap("fraction"))
    acts.renameSession = log.tap("rename")
    acts.showInPane = { [log] in log.add("show \($0) \($1.rawValue)") }
    acts.focusPane = { [log] in log.add("focus \($0.rawValue)") }
    acts.setViewMode = { [log] in log.add("view \($0) \($1.rawValue)") }
    return acts
  }
  var newTabActions: NewTabPageActions {
    .init(
      newSideChat: log.tap("side chat"), newTerminal: { [log] in log.add("terminal \($0 ?? "-")") },
      openBrowser: log.tap("browser"), openRemoteBrowser: log.tap("remote"))
  }
  var basicActions: TabActions {
    .init(
      select: log.tap("select"), close: log.tap("close"), newTab: log.tap("new tab"),
      move: { [log] in log.add("move \($0) \($1)") },
      setPinned: { [log] in log.add("pin \($0) \($1)") }, duplicate: log.tap("duplicate"),
      closeOthers: log.tap("close others"), closeToRight: log.tap("close right"))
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
  static var pair: TabsState { .init(tabs: [tab("one"), tab("two")], selectedID: "one") }
}
enum FamilyFixture {
  static let familyID = "coord"
  private static let fam = SessionFamilyInfo(
    id: familyID, representativeID: "coord", representativeTitle: "Coordinator")
  static func member(
    _ id: String, _ title: String, updatedAt: Int64, family: SessionFamilyInfo = fam,
    isPinned: Bool = false, attention: SessionAttentionState? = nil
  ) -> SessionSummary {
    let nested = family.representativeID.map { $0 != id } ?? false
    return .init(
      id: id, title: title, updatedAt: updatedAt, isPinned: isPinned, canPin: !nested,
      attention: attention, isNestedMember: nested, family: family)
  }
  static var coordinator: SessionSummary { member("coord", "Coordinator", updatedAt: 500) }
  static var implementation: SessionSummary { member("impl", "Implementation", updatedAt: 900) }
  static var review: SessionSummary { member("review", "Review", updatedAt: 300) }
  static let solo = SessionSummary(id: "solo", title: "Solo", updatedAt: 700)
  static let created: [String: Int64] = ["coord": 100, "impl": 200, "review": 300, "solo": 50]
  static var sessions: [SessionSummary] { [implementation, solo, coordinator, review] }
  static func state(_ sessions: [SessionSummary] = sessions) -> SidebarViewState {
    var cur = SidebarViewState(list: SessionListViewState(sessions: sessions))
    return also({ cur.rowInfo = created.mapValues { SessionRowInfo(createdAt: $0) } }, cur)
  }
  static var pinnedState: SidebarViewState {
    let pin = SessionFamilyInfo(
      id: familyID, representativeID: "coord", representativeTitle: "Coordinator", isPinned: true,
      pinnedAt: "1700000000000")
    return state([
      member("coord", "Coordinator", updatedAt: 500, family: pin, isPinned: true),
      member("impl", "Implementation", updatedAt: 900, family: pin), solo,
      member("review", "Review", updatedAt: 300, family: pin),
    ])
  }
  static func ids(_ sessions: [SessionSummary]) -> [String] { sessions.map(\.id) }
}
#if os(macOS)
  @MainActor final class SidebarHarness: NativeSlot {
    private let obs = NativeObservation()
    init(in context: Ctx = .init(), build: @escaping @MainActor () -> SidebarView) {
      super.init(frame: .zero)
      obs.observe { [weak self] in
        guard let self else { return }
        let next = build()
        if let content { next.update(content, in: context) }
        if content == nil { content = next.makeView(in: context) }
      }
    }
    convenience init(
      spy: SidebarSpy, actions: SidebarActions? = nil, isPeek: Bool = false, in env: Ctx = .init()
    ) {
      let sel = NativeValue(get: { spy.selection }, set: { spy.selection = $0 })
      let srch = NativeValue(get: { spy.search }, set: { spy.search = $0 })
      let acts = actions ?? spy.actions
      self.init(in: env.setting(\.isSidebarPeek, isPeek)) {
        SidebarView(state: spy.state, selection: sel, searchText: srch, actions: acts)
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
      typealias Ord = SidebarNavigationOrder
      for key in [Ord.collapsedSectionsKey, Ord.expandedProjectsKey] {
        stdDefs.removeObject(forKey: key)
      }
      Side.reset()
    }
    func take() -> [String] { also({ calls.removeAll() }, calls) }
    func got(_ want: [String], loc: Loc = #_sourceLocation) -> UIStep {
      .exp(self.take() == want, loc)
    }
    func none(loc: Loc = #_sourceLocation) -> UIStep { .exp(self.calls.isEmpty, loc) }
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
        webURL: { URL(string: "https://example.test/s/\($0.id)") }, newSession: rec("new session"),
        retry: rec("retry"))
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
      acts.deleteProject = recProj("delete project")
      acts.newSessionInProject = recProj("new in")
      acts.openProjectSettings = recProj("project settings")
      acts.loadProjectPage = recProj("load project")
      (acts.signOut, acts.loadMoreSessions) = (rec("sign out"), rec("load more"))
      acts.createProject = { [self] in calls.append("create \($0) \($1 ?? "-") \($2?.id ?? "-")") }
      acts.renameProject = { [self] in calls.append("rename project \($0.id) \($1) \($2 ?? "-")") }
      acts.dropSession = { [self] in calls.append("drop \($0.id) \($1)") }
      acts.setProjectSort = { [self] in calls.append("project sort \($0)") }
      acts.setGroupSort = { [self] in calls.append("sort \($0.key) \($1)") }
      func ids(_ list: [String]) -> String { list.joined(separator: ",") }
      acts.reorderGroup = { [self] in calls.append("order \($0.key) \(ids($1))") }
      acts.setArchivedMany = { [self] in calls.append("archive many \(ids($0.map(\.id))) \($1)") }
      acts.moveMany = { [self] in calls.append("move many \(ids($0.map(\.id))) \($1?.id ?? "none")")
      }
      acts.reorderProjects = { [self] in calls.append("reorder \(ids($0.map(\.id)))") }
      acts.setFamilyCollapsed = { [self] key, col in
        if col { state.collapsedFamilies.insert(key) } else { state.collapsedFamilies.remove(key) }
      }
      return acts
    }
  }
  enum SidebarFixture {
    static let beta = SessionSummary(id: "beta", title: "Beta")
    static let gamma = SessionSummary(id: "gamma", title: "Gamma")
    static var state: SidebarViewState {
      let pin = SessionSummary(id: "pinned", title: "Pinned one", isPinned: true)
      return .init(list: .init(sessions: [pin, beta, gamma]))
    }
    static let (pinnedRow, betaRow, gammaRow) = (6, 10, 11)
  }
  @MainActor final class PullRequestSpy {
    private let log = ActionLog()
    var calls: [String] {
      get { log.entries }
      set { log.entries = newValue }
    }
    var opened: [URL] = []
    var (linkFinished, commentFinished):
      ((@MainActor (Bool) -> Void)?, (@MainActor (Bool) -> Void)?) = (nil, nil)
    var open: @MainActor (URL) -> Void { { [self] in opened.append($0) } }
    func take() -> [String] { log.take() }
    func got(_ want: [String], loc: Loc = #_sourceLocation) -> UIStep {
      .exp(self.take() == want, loc)
    }
    var actions: PullRequestPanelActions {
      var acts = PullRequestPanelActions()
      (acts.select, acts.showList, acts.unlink, acts.refresh) = (
        log.tap("select"), log.tap("show list"), log.tap("unlink"), log.tap("refresh")
      )
      (acts.loadLabels, acts.loadReviewers, acts.loadMergeMethods, acts.merge) = (
        log.tap("load labels"), log.tap("load reviewers"), log.tap("load methods"), log.tap("merge")
      )
      acts.disableAutoMerge = log.tap("disable auto-merge")
      acts.dismissError = log.tap("dismiss error")
      acts.setLabel = { [log] in log.add("label \($0) \($1)") }
      acts.setReviewer = { [log] in log.add("reviewer \($0) \($1)") }
      acts.link = { [self] in (linkFinished, _) = ($1, log.add("link \($0)")) }
      acts.comment = { [self] in (commentFinished, _) = ($1, log.add("comment \($0)")) }
      return acts
    }
    var extras: PullRequestPanelExtras {
      var ext = PullRequestPanelExtras()
      return also({ ext.actions = actions }, ext)
    }
  }
  enum PullRequestFixture {
    typealias Sum = PullRequestSummary
    static let url = "https://example.test/acme/app/pull/7"
    static let otherURL = "https://example.test/acme/app/pull/8"
    static var two: [Sum] { [summary(), summary(id: "8", number: 8, url: otherURL)] }
    static func summary(
      id: String = "7", number: Int = 7, status: PullRequestSummary.Status = .open,
      url: String = Self.url, detail: String? = nil
    ) -> PullRequestSummary {
      .init(
        id: id, number: number, title: "Add the sidebar", repo: "acme/app", url: url,
        status: status, detail: detail)
    }
    static var detail: PullRequestDetailViewState {
      .init(
        detail: PullRequestDetail(
          number: 7, title: "Add the sidebar", url: url, status: .open, condition: .init(.ready),
          author: nil, baseRef: nil, headRef: nil, headSha: nil, baseSha: nil, body: nil,
          checks: .init(
            passing: 0, failing: 0, pending: 0, cancelled: 0, skipped: 0, total: 0, partial: false,
            runs: []), checksSupported: true, comments: [], commentsPartial: false,
          timelineEvents: [], timelinePartial: false, reviewers: nil, labels: nil,
          mergeStateStatus: nil, reportsMergeState: false, autoMergeMethod: nil,
          headRepositoryUrl: nil),
        capabilities: .init(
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
      .init(
        id: "stop", title: "Stop Agent", help: "Ends the agent\u{2019}s process.",
        isDestructive: true),
    ]
    static func state(
      _ mark: SandboxStatusState.Mark, _ summary: String,
      operations: [SandboxStatusState.Operation] = ops
    ) -> SandboxStatusState {
      .init(mark: mark, title: "Modal Sandbox", summary: summary, operations: operations)
    }
    static var running: SandboxStatusState {
      var cur = state(.running, "Running")
      return also({ (cur.host, cur.runner) = (.online, .online) }, cur)
    }
    static func actions(_ log: HostLog, refusal: String? = nil) -> SandboxStatusActions {
      .init { val in also({ log.add(val) }, refusal) }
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
    detail: String, kind: DecisionKind, permissions: PermissionOptions = .init(),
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
        isUnread: true, isOpen: true, createdAt: 0), sourceTitle: sourceTitle,
      dismissChoices: dismissChoices, isAdvisor: isAdvisor)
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
