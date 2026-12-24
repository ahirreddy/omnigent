import Foundation
public import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

// Sample data for a project's board: a card in every lane, a family card, and the empty board.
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

  /// The sample board, its composer and quick view drawn from sample data.
  /// - Parameters:
  ///   - state: The board.
  ///   - context: The appearance of the page.
  ///   - open: Opens a card's session.
  /// - Returns: The page.
  static func projectBoard(
    _ state: ProjectBoardViewState = boardState, in context: NativeViewContext = .init(),
    open: @escaping @MainActor (String) -> Void
  ) -> NativeView {
    var actions = ProjectBoardActions(open: open)
    actions.quickView = { _ in }
    actions.setFilter = { _ in }
    actions.accepts = { from, to in
      (from == .unread && to == .done) || (from == .done && to == .unread)
    }
    actions.drop = { _, _ in }
    actions.setUnread = { _, _ in }
    actions.toggleComposer = {}
    actions.sessions = SessionListActions(
      setArchived: { _, _ in }, rename: { _, _ in }, setUnread: { _, _ in },
      fork: { _ in }, moveToProject: { _, _ in }, delete: { _ in })
    var projectActions = SidebarActions(sessions: actions.sessions)
    projectActions.openProjectSettings = { _ in }
    projectActions.renameProject = { _, _, _ in }
    projectActions.deleteProject = { _ in }
    return ProjectBoardView(
      state: state, actions: actions, projectActions: projectActions,
      composer: {
        NewSessionPage(
          draft: .local(""), composer: Self.startComposer,
          actions: ComposerActions(send: {}),
          isFloating: true
        ).makeView(in: context)
      },
      quickView: { _ in
        let preview = NativeStack(spacing: Theme.Spacing.medium, alignment: .center)
        preview.appendSpace()
        preview.append(contentIcon(TabKind.chat.systemImage, size: 32))
        preview.append(contentLabel("Session", font: context.font(.headline)))
        preview.append(contentLabel("The session's chat shows here.", font: context.font(.callout)))
        preview.appendSpace()
        return preview
      }
    ).makeView(in: context)
  }
}

// MARK: - PreviewData+Extensions

extension PreviewData {
  /// An extension's page whose bundle the server no longer has.
  static let extensionPage = ExtensionPageState(
    title: "Hello Extension", phase: .failed("Extension script failed to load (404)"))

  /// The sidebar entry of the example extension.
  static let extensionEntry = SidebarExtensionEntry(
    id: "example.hello-page.nav", label: "Hello Extension", icon: "puzzle",
    extensionID: "example.hello-page", route: "hello")
}

// MARK: - PreviewData+Pages

extension PreviewData {
  /// Automations: an active pair and a paused one.
  static var automations: AutomationsViewState {
    var paused = AutomationRow(
      id: "t3", name: "News digest", scheduleText: "Every day at 7:30 AM", isPaused: true)
    paused.lastRunSessionID = sessionID
    let rows = [
      AutomationRow(
        id: "t1", name: "Follow-up monitor", scheduleText: "Weekdays at 9:00 AM",
        nextRunText: "in 3 hours"),
      AutomationRow(
        id: "t2", name: "PR sweep", scheduleText: "Every 2 hours at :15",
        nextRunText: "in 48 mins"),
      paused,
    ]
    return AutomationsViewState(rows: rows, hasAny: true)
  }

  /// A month of spend.
  static var usage: UsageViewState {
    let days = (0..<14).map { offset in
      DailyCost(
        day: "2026-10-\(18 + offset)",
        costUsd: Double((offset * 37) % 11) * 0.42 + 0.3)
    }
    return UsageViewState(
      totalText: "$31.84", daily: days,
      byHarness: [
        CostShare(name: "claude-code", costUsd: 22.1),
        CostShare(name: "codex", costUsd: 9.74),
      ],
      byModel: [
        CostShare(name: "claude-opus-4", costUsd: 18.2),
        CostShare(name: "gpt-5-codex", costUsd: 9.74),
        CostShare(name: "claude-sonnet-4", costUsd: 3.9),
      ],
      sessions: sessions.prefix(4).enumerated().map { index, session in
        UsageSessionRow(
          id: session.id, title: session.title, model: "claude-opus-4", harness: "claude-code",
          updatedAt: now.addingTimeInterval(TimeInterval(-3_600 * (index + 1))),
          costUSD: Double(4 - index) * 2.5)
      })
  }

  /// Formats a sample cost.
  static func cost(_ value: Double) -> String { formatCostUsd(costUsd: value) }
}

extension PreviewData {
  /// A Canvas board of `sessions` on a grid, with one project board.
  static func canvas(_ sessions: [OmnigentUIComponents.SessionSummary]) -> CanvasViewState {
    let cards = sessions.prefix(12).enumerated().map { index, session in
      CanvasCard(
        id: session.id, title: session.title, state: CanvasCard.State(session.attention),
        workspace: session.workspace.isEmpty ? "No working directory" : session.workspace,
        left: (index % 4) * 320, top: (index / 4) * 160)
    }
    return CanvasViewState(
      boards: [
        CanvasBoard(id: "main", name: "Main"),
        CanvasBoard(id: "p1", name: "Docs", icon: "\u{1F4DA}"),
      ],
      activeBoard: "main", cards: Array(cards))
  }
}

extension CanvasCard.State {
  /// The card state for a sidebar attention state.
  public init(_ attention: SessionAttentionState) {
    switch attention {
    case .needsYou: self = .needsYou
    case .failed: self = .failed
    case .working: self = .running
    case .unread: self = .unread
    case .idle: self = .idle
    }
  }
}

// MARK: - PreviewData+Shell

// Sample data for the web-structured shell: sidebar, session page extras, composer controls,
// the new-session page, the Inbox, Share and Fork.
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

  static let codexModes = ComposerSamples.codexModes()

  static let claudeModes = ComposerSamples.claudeModes()

  static let slashCommands = [
    SlashCommand(name: "review", description: "Review the current changes", isSkill: true),
    SlashCommand(name: "compact", description: "Summarize the conversation"),
    SlashCommand(name: "model", description: "Change the model"),
    SlashCommand(name: "test", description: "Run the test suite", isSkill: true),
  ]

  static let mentionPaths = [
    "apps/",
    "client-core/",
    "client-core/crates/omnigent-core/src/auth/refresh.rs",
    "client-core/crates/omnigent-core/src/auth/tests.rs",
    "apps/apple/README.md",
  ]

  static var sessionComposer: ComposerViewState {
    var state = composerRunning
    state.hosts = ComposerHosts(hosts: hosts.hosts, selectedID: "host_mbp", isLocked: true)
    state.approvalModes = codexModes
    state.tray = ComposerTray(
      directory: "/Users/ahir/src/omnigent", branch: "auth-refresh", pullRequest: "#20001536",
      contextFraction: 0.66)
    state.slashCommands = slashCommands
    state.mentionCandidates = mentionPaths
    state.queue = [QueuedMessage(id: "q1", text: "Also update the changelog when you're done")]
    state.context = ComposerSamples.context
    state.canSteer = true
    return state
  }

  static var idleSessionComposer: ComposerViewState {
    var state = sessionComposer
    state.isRunning = false
    state.queue = []
    state.placeholder = "Send a message\u{2026}"
    return state
  }

  static var startComposer: ComposerViewState {
    ComposerViewState(
      configuration: ComposerConfiguration(
        harness: "claude-native", modelOptions: models, selectedModelId: nil, selectedEffort: nil),
      placeholder: "Describe a task to start a new session\u{2026}", hosts: hosts,
      approvalModes: claudeModes,
      tray: ComposerTray(directory: "/Users/ahir/src/universe"),
      slashCommands: slashCommands, purpose: .start, context: ComposerSamples.start.context)
  }

  // MARK: Inbox

  // One request each for sess_a2 and sess_p1, the two sessions the sidebar counts.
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

  // MARK: Share and fork

  static let share = ShareViewState(
    generalAccess: "Restricted", workspaceFiles: true,
    grants: [
      ShareGrant(id: "g1", principal: "ankit@example.com", role: .edit),
      ShareGrant(id: "g2", principal: "sam.lee@example.com", role: .read),
    ], link: URL(string: "https://omnigent.example.com/c/sess_7Hq2"))

  static let fork = ForkViewState(
    id: "fork1", kind: .fromMessage(rowID: "item_a1"), agents: catalog.agents,
    agentID: "agent_codex",
    directory: "/Users/ahir/src/omnigent",
    recentDirectories: ["/Users/ahir/src/omnigent", "/Users/ahir/src/web"])
}

extension PreviewData {
  static var serverSettings: ServerSettingsViewState {
    ServerSettingsViewState(
      servers: servers,
      harnesses: [
        ServerHarness(id: "h1", name: "Claude Code", harness: "claude-native", isEnabled: true),
        ServerHarness(id: "h2", name: "Codex", harness: "codex-native", isEnabled: true),
        ServerHarness(
          id: "h3", name: "Cursor", harness: "cursor-native", isEnabled: false,
          note: "Needs sign-in on 1 host"),
        ServerHarness(id: "h4", name: "Pi", harness: "pi", isEnabled: true),
      ],
      mcpServices: [
        MCPServiceRow(
          id: "m1", name: "GitHub", detail: "Issues and pull requests", isConnected: true,
          tools: ["search", "create_issue"], canDisconnect: true),
        MCPServiceRow(id: "m2", name: "Linear", isConnected: false, connectsInBrowser: true),
      ],
      connections: [
        ProviderConnectionRow(id: "github", name: "GitHub", isConnected: true, account: "ahir"),
        ProviderConnectionRow(id: "databricks", name: "Databricks", isConnected: false),
      ],
      members: [
        ServerMember(
          id: "ahir@example.com", detail: "Last signed in today", isAdmin: true,
          canResetPassword: true),
        ServerMember(
          id: "ankit@example.com", detail: "Never signed in", isAdmin: false,
          canResetPassword: true, canRemove: true),
      ],
      policies: [
        ServerSettingRow(id: "p1", name: "Ask before pushing", detail: "omnigent.policies.ask"),
        ServerSettingRow(
          id: "p2", name: "Limit tool calls", detail: "omnigent.policies.limit", isReadOnly: true),
      ],
      sharing: SharingViewState(
        mode: "on",
        modeChoices: [
          SettingChoice(id: "on", title: "Anyone can share"),
          SettingChoice(id: "off", title: "Sharing off"),
        ],
        modeEditable: true, publicSharing: true, publicSharingEditable: true),
      archived: sessions.filter(\.isPinned),
      importHosts: [SettingChoice(id: "h1", title: "ahir-mbp")],
      importSources: [SettingChoice(id: "all", title: "All harnesses")], isAdmin: true)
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

  /// The session composer with `state`'s sub-agents in play counted in its tray, as the app
  /// puts them there.
  static func composer(counting state: ConversationViewState) -> ComposerViewState {
    var composer = sessionComposer
    composer.tray?.indicators.subagents = SubagentGroup(state: state)?.tally ?? []
    return composer
  }

  /// A child's own transcript, opened from the parent: it routes back.
  static var childConversation: ConversationViewState {
    var state = conversation
    state.header = SessionHeader(
      id: "sess_c1", title: "Write auth tests", status: .running,
      settings: SessionSettings(harness: "claude-native", parentId: sessionID))
    state.sections = []
    state.decisions = []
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
        .init(from: "explore", to: "rerun"), .init(from: "explore", to: "history"),
        .init(from: "rerun", to: "file"), .init(from: "history", to: "file"),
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
