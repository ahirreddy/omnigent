import enum OmnigentCoreFFI.AttentionState
import enum OmnigentCoreFFI.BoardLane
import enum OmnigentCoreFFI.DecisionKind
import enum OmnigentCoreFFI.PersistMode
import enum OmnigentCoreFFI.StepState
import enum OmnigentCoreFFI.TurnStatus
import struct OmnigentCoreFFI.CommandApproval
import struct OmnigentCoreFFI.DetailSection
import struct OmnigentCoreFFI.EventSection
import struct OmnigentCoreFFI.PermissionOptions
import struct OmnigentCoreFFI.SessionHeader
import struct OmnigentCoreFFI.SlashCommand
import struct OmnigentCoreFFI.StepEdge
import Foundation

@testable import OmnigentUIComponents

// Sample data for a project's board: a card in every lane, a family card, and the empty board.
// swiftlint:disable function_parameter_count
extension PreviewData {
  static let boardProject = SessionProject(
    id: "proj_docs", name: "Docs site", sessionIds: [], projectID: "proj_docs")

  private static func boardCard(
    _ id: String, _ title: String, lane: ProjectBoardLane,
    attention: SessionAttentionState = .idle, hoursAgo: Double, preview: String? = nil,
    info: SessionRowInfo = SessionRowInfo(), members: [String] = [], isUnread: Bool = false,
    requests: Int = 0, failure: String? = nil
  ) -> ProjectBoardCard {
    let session = summary(
      id, title, preview: "", hoursAgo: hoursAgo, failure: failure, attention: attention)
    return ProjectBoardCard(
      session: session, info: info, memberIDs: members, lane: lane, isUnread: isUnread,
      requests: requests, preview: preview)
  }

  /// A board with work in every lane.
  static var boardState: ProjectBoardViewState {
    let columns = [
      ProjectBoardColumn(
        lane: .draft,
        cards: [
          boardCard(
            "board_draft", "Write the migration guide", lane: .draft, hoursAgo: 3,
            preview: "Outlined the three breaking changes. The examples wait on the final names.",
            info: SessionRowInfo(harness: "claude-native", repo: "docs", hasDraft: true))
        ]),
      ProjectBoardColumn(
        lane: .needsAttention,
        cards: [
          boardCard(
            "board_approval", "Fix flaky SSE reconnect test", lane: .needsAttention,
            attention: .needsYou, hoursAgo: 0.4,
            preview: "The retry timer races the reconnect. I need approval to run the suite.",
            info: SessionRowInfo(
              harness: "claude-native", environment: "Managed sandbox", repo: "omnigent",
              branch: "sse-retry"),
            requests: 2),
          boardCard(
            "board_failed", "Nightly dependency bump", lane: .needsAttention,
            attention: .failed, hoursAgo: 2,
            preview: "Bumped 14 crates. The provider rejected the request.",
            info: SessionRowInfo(harness: "codex-native", environment: "CI runner"),
            failure: "Invalid API key"),
        ]),
      ProjectBoardColumn(
        lane: .working,
        cards: [
          boardCard(
            "board_working", "Refactor token refresh and add tests", lane: .working,
            attention: .working, hoursAgo: 0.05,
            info: SessionRowInfo(
              harness: "codex-native", environment: "This Mac", repo: "omnigent",
              branch: "auth-refresh"),
            members: ["board_working", "board_nested_a", "board_nested_b"])
        ]),
      ProjectBoardColumn(
        lane: .unread,
        cards: [
          boardCard(
            "board_unread", "Port session query to Rust", lane: .unread, attention: .unread,
            hoursAgo: 1, preview: "Done. All 24 tests pass and the Swift copy is gone.",
            info: SessionRowInfo(harness: "codex-native", repo: "omnigent"), isUnread: true)
        ]),
      ProjectBoardColumn(
        lane: .done,
        cards: [
          boardCard(
            "board_done", "Add dark mode screenshots", lane: .done, hoursAgo: 26,
            preview: "Captured light and dark for every page. They are in the docs folder.",
            info: SessionRowInfo(harness: "pi", repo: "docs")),
          boardCard(
            "board_spike", "Spike: WASM build of the core", lane: .done, hoursAgo: 24 * 6,
            preview: "The wasm32 check passes.",
            info: SessionRowInfo(harness: "antigravity")),
        ]),
    ]
    var state = ProjectBoardViewState(project: boardProject, columns: columns)
    state.details = [.updated, .environment, .repo, .branch]
    state.projects = [boardProject] + projects
    state.now = now
    return state
  }

  /// A project with no sessions yet.
  static var emptyBoardState: ProjectBoardViewState {
    var state = ProjectBoardViewState(project: boardProject)
    state.projects = [boardProject]
    state.now = now
    return state
  }
}

// MARK: - PreviewData+Shell

extension PreviewData {
  // MARK: Sidebar

  static let projects = [
    SessionProject(id: "proj_gitspoke", name: "Gitspoke", sessionIds: ["sess_a2", "sess_y1"]),
    SessionProject(id: "proj_omni", name: "Omni", sessionIds: ["sess_w1"]),
  ]

  static let rowInfo: [String: SessionRowInfo] = [
    sessionID: SessionRowInfo(
      harness: "codex-native", environment: "Ahir's MacBook Pro", repo: "omnigent",
      branch: "auth-refresh"),
    "sess_a2": SessionRowInfo(
      harness: "claude-native", environment: "Managed sandbox", repo: "universe"),
    "sess_a3": SessionRowInfo(harness: "codex-native", environment: "CI runner"),
    "sess_a4": SessionRowInfo(harness: "pi", isShared: true),
    "sess_y1": SessionRowInfo(harness: "codex-native", hasDraft: true),
    "sess_w1": SessionRowInfo(harness: "antigravity", environment: "runner"),
    "sess_m1": SessionRowInfo(harness: "claude-native", isDisconnected: true),
  ]

  static let servers = [
    ServerChoice(id: "dbx", name: "workspace-prod", url: "https://workspace.example.com"),
    ServerChoice(id: "local", name: "Local server", url: "http://127.0.0.1:6767"),
    ServerChoice(
      id: "staging", name: "Staging", url: "https://staging.omnigent.dev", isConnected: false),
  ]

  static let sidebar = SidebarViewState(
    list: sessionList, rowInfo: rowInfo, projects: projects, inboxCount: 2, servers: servers,
    currentServerID: "dbx")

  // MARK: Session page

  static let pullRequests = [
    PullRequestSummary(
      id: "pr1", number: 20_001_536, title: "Coalesce token refreshes",
      repo: "omnigent-ai/omnigent",
      url: "https://github.com/omnigent-ai/omnigent/pull/20001536", status: .running),
    PullRequestSummary(
      id: "pr2", number: 19_998_120, title: "Add expiry tests", repo: "omnigent-ai/omnigent",
      url: "https://github.com/omnigent-ai/omnigent/pull/19998120", status: .merged),
  ]

  static let agentInfo = AgentInfo(
    name: "Codex", tools: ["shell", "apply_patch", "web_search", "github"],
    policies: ["No network to package registries", "Ask before pushing"])

  static var timestamps: [String: Date] {
    var result: [String: Date] = [:]
    for (index, row) in rows.enumerated() {
      result[row.id] = now.addingTimeInterval(TimeInterval(-3_600 + index * 90))
    }
    return result
  }

  static var shellConversation: ConversationViewState {
    var state = conversation
    state.timestamps = timestamps
    state.turnDurations = ["resp_1": 106]
    state.summary = sessions.first { $0.id == sessionID }
    state.projectName = "Omni"
    state.pullRequests = pullRequests
    state.agentInfo = agentInfo
    state.terminal = .ready
    state.viewerName = "Ahir"
    return state
  }

  // MARK: Composer

  static let hosts = ComposerHosts(
    hosts: [
      ComposerHost(id: "host_cloud", name: "Databricks sandbox", kind: .cloud, isOnline: true),
      ComposerHost(id: "host_mbp", name: "Ahir's MacBook Pro", kind: .machine, isOnline: true),
      ComposerHost(id: "host_ci", name: "CI runner", kind: .machine, isOnline: false),
    ], selectedID: "host_mbp")

  static let claudeModes = ComposerSamples.claudeModes()

  static let slashCommands = [
    SlashCommand(name: "review", description: "Review the current changes", isSkill: true),
    SlashCommand(name: "compact", description: "Summarize the conversation"),
    SlashCommand(name: "model", description: "Change the model"),
    SlashCommand(name: "test", description: "Run the test suite", isSkill: true),
  ]

  // MARK: Inbox

  static var inbox: InboxViewState {
    var state = InboxViewState(
      items: [
        InboxItem(
          id: "in1", kind: .approval, sessionId: "sess_a2",
          sessionTitle: "Fix flaky SSE reconnect test",
          preview: "Run the auth test suite.", date: now.addingTimeInterval(-600),
          decision: request(codexCommand, in: "sess_a2")),
        InboxItem(
          id: "in2", kind: .question, sessionId: "sess_p1", sessionTitle: "Release checklist",
          preview: "Which branch should I push to?", date: now.addingTimeInterval(-5_400),
          decision: request(choice, in: "sess_p1")),
        InboxItem(
          id: "in3", kind: .comment, sessionId: "sess_a4",
          sessionTitle: "Design review: inspector layout",
          preview: "sam.lee: Can we keep the Info tab?", date: now.addingTimeInterval(-90_000)),
        InboxItem(
          id: "in4", kind: .unread, sessionId: "sess_y1",
          sessionTitle: "Port session query to Rust",
          preview: "Done. 24 tests ported.", date: now.addingTimeInterval(-300_000), isUnread: false
        ),
      ], now: now)
    state.needsYouCount = 2
    return state
  }
}

// MARK: - PreviewData+Subagents

extension PreviewData {
  /// A `child-<id>` section shaped like the core's (`state`, `goal`, `activity`, `agent`,
  /// `started`, `id` details).
  static func childSection(
    _ id: String, title: String, state: AgentTreeActivity, agent: String? = nil,
    goal: String? = nil, activity: String? = nil, error: String? = nil, startedAgo: Int = 120
  ) -> EventSection {
    var details = [DetailSection(id: "state", title: "State", text: state.rawValue)]
    func add(_ key: String, _ label: String, _ value: String?) {
      if let value { details.append(DetailSection(id: key, title: label, text: value)) }
    }
    add("goal", "Goal", goal)
    add("activity", "Latest", activity)
    add("agent", "Agent", agent)
    add("error", "Error", error)
    let started = Int(now.timeIntervalSince1970) - startedAgo
    details.append(DetailSection(id: "started", title: "Started", text: "\(started)"))
    details.append(DetailSection(id: "id", title: "Session ID", text: id))
    return EventSection(
      id: "child-\(id)", title: title, summary: state.title, details: details, sessionId: id)
  }

  /// The blocked child's request, mirrored into the parent.
  static let subagentCommand = DecisionCard(
    id: "elic_child_cmd", carryingSessionId: sessionID, targetSessionId: "sess_c3",
    title: "Approval requested", detail: "Run the migration check.",
    kind: .approval,
    permissions: PermissionOptions(
      command: CommandApproval(
        command: "cargo run -p omnigent-cli -- migrate --check", cwd: "/workspace/omnigent",
        reason: "Confirm the schema is current"),
      persistModes: [.session]))

  /// A parent with three sub-agents: one running, one blocked on a request, one done.
  static var subagentConversation: ConversationViewState {
    var state = shellConversation
    state.sections.removeAll { $0.id.hasPrefix("child-") }
    state.sections += [
      childSection(
        "sess_c1", title: "Write auth tests", state: .working, agent: "tester",
        goal: "Cover expiry and concurrent refresh in auth/tests.rs.",
        activity: "Running cargo test -p omnigent-core auth", startedAgo: 260),
      childSection(
        "sess_c3", title: "Check migrations", state: .working, agent: "Codex",
        goal: "Make sure the session schema migration is current.",
        activity: "Waiting for approval to run the migration check", startedAgo: 140),
      childSection(
        "sess_c2", title: "Review patch", state: .done, agent: "reviewer",
        goal: "Review the refresh patch for races.",
        activity: "No blocking issues. Two naming nits.", startedAgo: 900),
    ]
    state.decisions = [subagentCommand]
    state.header.status = .running
    state.revision += 1
    return state
  }
}

// MARK: - PreviewData+Workflows

extension PreviewData {
  /// The Workflows page: three of the caller's, a draft among them, and one shared with them.
  static var workflows: WorkflowsViewState {
    var draft = WorkflowRowState(
      id: "wf_release", name: "Draft release notes",
      description: "Collect the merged pull requests since the last tag and draft the notes.")
    draft.isDraft = true
    var yours = WorkflowListState()
    yours.hasAny = true
    yours.rows = [
      WorkflowRowState(
        id: "wf_triage", name: "Triage flaky tests",
        description:
          "Rerun the suite a few times, file an issue for each flaky test, and fix the clear ones. Give it: the test suite."
      ),
      draft,
      WorkflowRowState(
        id: "wf_review", name: "Review a pull request",
        description: "Read the change, run its tests, and leave review comments."),
    ]
    var theirs = WorkflowRowState(
      id: "wf_oncall", name: "On-call handoff",
      description: "Summarize the week's incidents and open follow-ups.")
    theirs.sharedBy = "Ada Lovelace"
    var shared = WorkflowListState()
    shared.hasAny = true
    shared.rows = [theirs]
    var state = WorkflowsViewState(yours: yours, shared: shared)
    state.offersAutomations = true
    return state
  }

  /// A workflow's steps: explore, then two at once, then a pull request.
  static func workflowGraph(states: [String: StepState] = [:]) -> WorkflowGraphState {
    func step(
      _ id: String, _ number: Int, _ name: String, _ goal: String?, at place: (row: Int, half: Int)
    ) -> WorkflowStepState {
      var step = WorkflowStepState(
        id: id, number: number, name: name, goal: goal, row: place.row, halfColumn: place.half)
      step.goalPreview = goal.map { $0.replacingOccurrences(of: "**", with: "") }
      step.state = states[id]
      return step
    }
    return WorkflowGraphState(
      steps: [
        step(
          "explore", 1, "Explore the failing tests", "**Inputs:** the test suite and CI history.",
          at: (0, 1)),
        step("rerun", 2, "Rerun the suite", nil, at: (1, 0)),
        step(
          "history", 3, "Check the history",
          "**What it does:** finds when each test began failing.",
          at: (1, 2)),
        step(
          "file", 4, "File issues and fix", "**Outputs:** one issue per flaky test, and a PR.",
          at: (2, 1)),
      ],
      edges: [
        StepEdge(from: "explore", to: "rerun"), StepEdge(from: "explore", to: "history"),
        StepEdge(from: "rerun", to: "file"), StepEdge(from: "history", to: "file"),
      ],
      rows: 3, columns: 2)
  }

  /// A workflow's page: its saved plan, an automation, a running run with a run below it, and
  /// a finished one.
  static var workflowDetail: WorkflowDetailState {
    var state = WorkflowDetailState(
      id: "wf_triage", name: "Triage flaky tests",
      description:
        "Rerun the suite a few times, file an issue for each flaky test, and fix the clear ones. Give it: the test suite."
    )
    state.canRun = true
    state.share = .enabled
    state.offersAutomations = true
    state.graph = workflowGraph()
    var automation = WorkflowAutomationRowState(
      id: "t1", name: "Nightly triage", isPaused: false,
      schedule: "Every day at 2:00 AM \u{00B7} Next run in 6 hours")
    automation.lastRun = "Last run 18 hours ago"
    state.automations = .loaded([automation])
    state.runs = .loaded(workflowRuns)
    state.hasMoreRuns = true
    return state
  }

  /// The page's runs.
  static var workflowRuns: [WorkflowRunRowState] {
    let graph = workflowGraph(states: [
      "explore": .done, "rerun": .running, "history": .done, "file": .waiting,
    ])
    var running = WorkflowRunRowState(
      id: "run_1", sessionID: sessionID, title: "Triage the upload tests",
      startedAt: now.addingTimeInterval(-1_800), glyph: .running, stateLabel: "2 of 4 done")
    running.control = .stop
    running.steps = graph.steps
    running.graph = graph
    running.startedBy = WorkflowRunStarterState(sessionID: "s_nightly", title: "Nightly triage")
    var nested = WorkflowRunRowState(
      id: "run_2", sessionID: "s_nested", title: "Review the fix",
      startedAt: now.addingTimeInterval(-900), glyph: .needsInput, stateLabel: "Waiting for you")
    nested.isWaiting = true
    nested.workflowLinkID = "wf_review"
    var descendants = WorkflowDescendantsState(
      label: "Ran 2 workflows", startsOpen: true, rows: [nested])
    descendants.hasMore = true
    running.descendants = descendants
    let doneGraph = workflowGraph(states: [
      "explore": .done, "rerun": .done, "history": .done, "file": .done,
    ])
    var done = WorkflowRunRowState(
      id: "run_3", sessionID: "s_done", title: "Triage the login tests",
      startedAt: now.addingTimeInterval(-90_000), glyph: .done, stateLabel: "Done")
    done.steps = doneGraph.steps
    done.graph = doneGraph
    done.isArchived = true
    return [running, done]
  }
}

// swiftlint:enable function_parameter_count
