public import Foundation
public import Observation
public import OmnigentCoreFFI

/// Conversation surface view state for one session.
nonisolated public struct ConversationViewState: Hashable, Sendable {
  /// Monotonic published change revision.
  public var revision: UInt64
  /// Session metadata header.
  public var header: SessionHeader
  /// Chronological rows (transcript and activity-only).
  public var rows: [Row]
  /// Pending or locally answered decision cards.
  public var decisions: [DecisionCard]
  /// Per-card UI decision phase keyed by card id.
  public var decisionPhases: [String: DecisionPhase]
  /// Session metadata sections (usage, plan, children, etc.).
  public var sections: [EventSection]
  /// Whether older history pages exist.
  public var hasMoreHistory: Bool
  /// Whether an older history page is loading.
  public var isLoadingHistory: Bool
  /// Completed older-history reads counter.
  public var historyReads = 0
  /// Whether the first hydration read is in flight.
  public var isHydrating = false
  /// Local send counter triggering scroll-to-bottom.
  public var sendCount = 0
  /// Session-level error message.
  public var errorMessage: String?
  /// Live stream status line when not live.
  public var connectionStatus: String?
  /// Terminal mode status; `.none` hides the switch.
  public var terminal: TerminalStatus
  /// Whether split Terminal keeps shell panes while the agent terminal is down.
  public var terminalKeepsPanes = false
  /// Per-row timestamp overrides keyed by row id.
  public var timestamps: [String: Date]
  /// Assistant turn durations keyed by response id.
  public var turnDurations: [String: TimeInterval]
  /// Start time of the running turn, when known.
  public var turnStartedAt: Date?
  /// Sidebar session summary for title menu actions.
  public var summary: SessionSummary?
  /// Project name displayed under the title.
  public var projectName: String?
  /// Whether the session is shared with other users.
  public var isShared: Bool
  /// Signed-in viewer display name.
  public var viewerName: String?
  /// Linked or created pull requests.
  public var pullRequests: [PullRequestSummary]
  /// Pull request references linkable in transcript prose.
  public var chatPullRequestReferences = ChatPullRequestReferences()
  /// Agent tools and policies for the Info popover.
  public var agentInfo: AgentInfo?
  /// Reason sharing is unavailable, if any.
  public var shareUnavailableReason: String?
  /// Precomputed transcript status when rows are read live.
  public var transcriptStatus: TranscriptStatus?
  /// Active approval mode label matching the composer chip.
  public var approvalModeTitle: String?
  /// Active effort label matching the composer chip.
  public var effortTitle: String?
  /// Managed sandbox status for the titlebar control.
  public var sandbox: SandboxStatusState?
  /// Agent browser target chip state.
  public var browserTarget: BrowserTargetState?
  /// Creates conversation view state.
  public init(
    revision: UInt64 = 0, header: SessionHeader, rows: [Row] = [],
    decisions: [DecisionCard] = [], decisionPhases: [String: DecisionPhase] = [:],
    sections: [EventSection] = [], hasMoreHistory: Bool = false, isLoadingHistory: Bool = false,
    errorMessage: String? = nil, connectionStatus: String? = nil, terminal: TerminalStatus = .none,
    timestamps: [String: Date] = [:], turnDurations: [String: TimeInterval] = [:],
    summary: SessionSummary? = nil, projectName: String? = nil, isShared: Bool = false,
    viewerName: String? = nil, pullRequests: [PullRequestSummary] = [],
    agentInfo: AgentInfo? = nil, shareUnavailableReason: String? = nil, turnStartedAt: Date? = nil
  ) {
    (self.revision, self.header, self.rows, self.decisions) = (revision, header, rows, decisions)
    (self.decisionPhases, self.sections) = (decisionPhases, sections)
    (self.hasMoreHistory, self.isLoadingHistory) = (hasMoreHistory, isLoadingHistory)
    (self.errorMessage, self.connectionStatus) = (errorMessage, connectionStatus)
    (self.terminal, self.timestamps, self.turnDurations) = (terminal, timestamps, turnDurations)
    (self.summary, self.projectName, self.isShared) = (summary, projectName, isShared)
    (self.viewerName, self.pullRequests, self.agentInfo) = (viewerName, pullRequests, agentInfo)
    (self.shareUnavailableReason, self.turnStartedAt) = (shareUnavailableReason, turnStartedAt)
  }
  /// Whether terminal mode is available.
  public var terminalAvailable: Bool { terminal != .none }
  /// Current UI phase for `card`.
  public func phase(of card: DecisionCard) -> DecisionPhase {
    decisionPhases[card.id] ?? (card.answered ? .answered(summary: "Response sent") : .pending)
  }
  /// Unanswered decision cards in order.
  public var pendingDecisions: [DecisionCard] {
    decisions.filter { !$0.answered && !phase(of: $0).isAnswered }
  }
  var blockingDecisions: [DecisionCard] { pendingDecisions.filter { !$0.agentKeepsWorking } }
  /// Rows shown in the main transcript.
  public var transcriptRows: [Row] { rows.filter { !$0.isActivityOnly } }
  var lifecycleRows: [Row] { rows.filter(\.isActivityOnly) }
  /// Finds the section with `id`.
  public func section(_ id: String) -> EventSection? { sections.first { $0.id == id } }
}
/// Terminal mode state for a session.
nonisolated public enum TerminalStatus: Hashable, Sendable {
  case none
  case startingUp(stage: String?)
  case ready, sandboxOffline, harnessNotRunning, resuming
}
/// Summary row for one pull request in the right panel.
nonisolated public struct PullRequestSummary: Hashable, Sendable, Identifiable {
  /// Pull request status badge case.
  public enum Status: String, Hashable, Sendable, CaseIterable {
    case conflicts, failing, ready, running, open, draft, merged, closed, unknown
    private static let info: [Self: (priority: Int, title: String)] = [
      .conflicts: (0, "Merge conflicts"), .failing: (1, "Checks failing"),
      .ready: (2, "Ready to merge"), .running: (3, "Checks running"), .open: (4, "Open"),
      .draft: (5, "Draft"), .unknown: (6, "Not checked yet"), .merged: (7, "Merged"),
      .closed: (8, "Closed"),
    ]
    /// Urgency sort priority (`0` needs user first).
    public var priority: Int { Self.info[self]?.priority ?? 6 }
    /// Display title.
    public var title: String { Self.info[self]?.title ?? "Not checked yet" }
  }
  /// Stable identifier.
  public var id: String
  /// PR number.
  public var number: Int
  /// PR title.
  public var title: String
  /// Repository (`owner/name`).
  public var repo: String
  /// PR page URL.
  public var url: String
  /// Status badge case.
  public var status: Status
  /// Optional secondary detail line.
  public var detail: String?
  /// Number prefix (`#` or `!`).
  public var numberPrefix = "#"
  /// Formatted PR number (e.g. `#12`).
  public var numberLabel: String { "\(numberPrefix)\(number)" }
  /// Creates a pull request summary.
  public init(
    id: String, number: Int, title: String, repo: String, url: String, status: Status,
    detail: String? = nil
  ) {
    (self.id, self.number, self.title, self.repo, self.url) = (id, number, title, repo, url)
    (self.status, self.detail) = (status, detail)
  }
}
/// Agent tools and policies shown in the header Info popover.
public typealias AgentInfo = OmnigentCoreFFI.AgentInfo
/// Session turn status.
public typealias TurnStatus = OmnigentCoreFFI.TurnStatus
/// Configuration value distinguishing not-reported from explicit harness default.
public typealias ReportedValue = OmnigentCoreFFI.ReportedValue
/// Session harness, model, and execution settings.
public typealias SessionSettings = OmnigentCoreFFI.SessionSettings
/// Session metadata header.
public typealias SessionHeader = OmnigentCoreFFI.SessionHeader
/// Session metadata section.
public typealias EventSection = OmnigentCoreFFI.EventSection
/// Host-reported harness readiness entry.
public typealias HarnessReadiness = OmnigentCoreFFI.HarnessReadiness
/// Host row for session creation.
public typealias CreationHost = OmnigentCoreFFI.CreationHost
/// Agent row for session creation.
public typealias CreationAgent = OmnigentCoreFFI.CreationAgent
/// Workspace folder offered during session creation.
public typealias CreationWorkspace = OmnigentCoreFFI.CreationWorkspace
/// Selected host, agent, workspace, and model for session creation.
public typealias CreationSelection = OmnigentCoreFFI.CreationSelection
/// Hosts and agents catalog for session creation.
public typealias CreationCatalog = OmnigentCoreFFI.CreationCatalog
/// Actions for the conversation surface; `nil` hides or disables the corresponding control.
public struct ConversationActions {
  /// Load an older page of transcript history.
  public var loadOlder: (@MainActor () -> Void)?
  /// Open another session by id.
  public var openSession: (@MainActor (String) -> Void)?
  /// Explicitly preview an attachment.
  public var openAttachment: (@MainActor (Attachment) -> Void)?
  /// Open an external web URL.
  public var openURL: (@MainActor (URL) -> Void)?
  /// Answer a decision card.
  public var respond: (@MainActor (DecisionCard, DecisionResponse) -> Void)?
  /// Validate form answers with the core.
  public var validateForm:
    (@MainActor (DecisionCard, [String: ElicitationValue]) -> DecisionFormProblem?)?
  /// Dismiss ``ConversationViewState/errorMessage``.
  public var dismissError: (@MainActor () -> Void)?
  /// Retry loading after failure.
  public var retry: (@MainActor () -> Void)?
  /// Fork the session after a settled assistant row.
  public var forkFrom: (@MainActor (Row) -> Void)?
  /// Reason forking is disabled, if any.
  public var forkUnavailableReason: String?
  /// Deep link URL for a message row.
  public var messageURL: (@MainActor (Row) -> URL?)?
  /// Resume an offline sandbox or harness.
  public var resume: (@MainActor () -> Void)?
  /// Open the Share sheet.
  public var share: (@MainActor () -> Void)?
  /// Open a side-chat row in its own tab.
  public var openSideChat: (@MainActor (Row) -> Void)?
  /// Retry a failed turn from its error row.
  public var retryFailedTurn: (@MainActor (Row) -> Void)?
  /// Open a sub-agent transcript; falls back to ``openSession``.
  public var openChild: (@MainActor (String) -> Void)?
  /// Quote selected transcript text in the composer.
  public var replyWithSelection: (@MainActor (String) -> Void)?
  /// Forward typing in the transcript into the composer.
  public var typeIntoComposer: (@MainActor (String) -> Void)?
  /// Ask about selected transcript text in a new side chat.
  public var askInSideChat: (@MainActor (String) -> Void)?
  /// Fork the session to recover, optionally in another directory.
  public var forkToRecover: (@MainActor (_ inAnotherDirectory: Bool) -> Void)?
  /// Open the sign-in link requested by the session terminal.
  public var openSignIn: (@MainActor () async -> SignInOutcome)?
  /// Look up a session title by id for cross-session message headers.
  public var sessionTitle: (@MainActor (String) -> String?)?
  /// Resolve pending submission action by local row id.
  public var pendingSubmission: (@MainActor (String) -> PendingSubmission?)?
  /// Copy a sent user message into the composer for editing.
  public var editSentMessage: (@MainActor (Row) -> Void)?
  /// Signed-in viewer id used to gate message editing.
  public var viewerID: String?
  /// Creates conversation actions.
  public init(
    loadOlder: (@MainActor () -> Void)? = nil, openSession: (@MainActor (String) -> Void)? = nil,
    openAttachment: (@MainActor (Attachment) -> Void)? = nil,
    openURL: (@MainActor (URL) -> Void)? = nil,
    respond: (@MainActor (DecisionCard, DecisionResponse) -> Void)? = nil,
    validateForm:
      (@MainActor (DecisionCard, [String: ElicitationValue]) -> DecisionFormProblem?)? = nil,
    dismissError: (@MainActor () -> Void)? = nil, retry: (@MainActor () -> Void)? = nil,
    forkFrom: (@MainActor (Row) -> Void)? = nil, messageURL: (@MainActor (Row) -> URL?)? = nil,
    resume: (@MainActor () -> Void)? = nil, share: (@MainActor () -> Void)? = nil
  ) {
    (self.loadOlder, self.openSession, self.share) = (loadOlder, openSession, share)
    (self.openAttachment, self.openURL, self.respond) = (openAttachment, openURL, respond)
    (self.validateForm, self.dismissError, self.retry) = (validateForm, dismissError, retry)
    (self.forkFrom, self.messageURL, self.resume) = (forkFrom, messageURL, resume)
  }
}
// swiftlint:disable discouraged_optional_boolean
nonisolated extension OmnigentCoreFFI.TurnStatus: @retroactive CaseIterable {
  /// All turn statuses.
  public static let allCases: [Self] = [.idle, .running, .needsResponse]
  /// Stable wire status name.
  public var rawValue: String {
    self == .idle ? "idle" : self == .running ? "running" : "needsResponse"
  }
}
nonisolated extension OmnigentCoreFFI.ReportedValue {
  /// Identity initializer for callers converting from the core record.
  public init(_ value: Self) { self = value }
  var reportedValue: String? { if case .value(let value) = self { value } else { nil } }
}
nonisolated extension OmnigentCoreFFI.ModelOption: @retroactive Identifiable {
  /// Display label for pickers.
  public var label: String { displayName ?? model ?? id }
}
nonisolated extension Array where Element == OmnigentCoreFFI.ModelOption {
  /// Resolves a harness-reported model string against picker rows.
  public func option(reported model: String?) -> Element? {
    reportedOption(model, ids: map(\.id), models: map(\.model))
  }
}
/// Native model-picker row backed by ``OmnigentCoreFFI/ModelOption`` plus an optional catalog id.
@dynamicMemberLookup
nonisolated public struct ModelOption: Hashable, Sendable, Identifiable, CoreRecordWrapping {
  /// Core model option record.
  public var core: OmnigentCoreFFI.ModelOption
  /// Catalog id when the picker submits the provider-facing value.
  public var catalogID: String?
  /// Core key path for dynamic member lookup.
  public static var coreKeyPath: WritableKeyPath<Self, OmnigentCoreFFI.ModelOption> { \.core }
  /// Model id.
  public var id: String {
    get { core.id }
    set { core.id = newValue }
  }
  /// Wraps a core model option directly.
  public init(_ core: OmnigentCoreFFI.ModelOption) { self.core = core }
  /// Wraps a core model option with its catalog id.
  public init(_ core: OmnigentCoreFFI.ModelOption, catalogID: String?) {
    (self.core, self.catalogID) = (core, catalogID)
  }
  /// Creates a model option.
  public init(
    id: String, model: String? = nil, displayName: String? = nil,
    defaultReasoningEffort: String? = nil, supportedReasoningEfforts: [String] = [],
    isDefault: Bool = false, hidden: Bool = false
  ) {
    core = OmnigentCoreFFI.ModelOption(
      id: id, model: model, displayName: displayName,
      defaultReasoningEffort: defaultReasoningEffort,
      supportedReasoningEfforts: supportedReasoningEfforts, isDefault: isDefault, hidden: hidden)
  }
}
nonisolated extension Array where Element == OmnigentUIComponents.ModelOption {
  /// Resolves a harness-reported model string against picker rows.
  public func option(reported model: String?) -> Element? {
    reportedOption(model, ids: map { $0.catalogID ?? $0.id }, models: map(\.model))
  }
}
nonisolated extension Array {
  fileprivate func reportedOption(_ model: String?, ids: [String], models: [String?]) -> Element? {
    guard let model, !isEmpty,
      let index = reportedModelOptionIndex(report: model, ids: ids, models: models),
      let position = Int(exactly: index), indices.contains(position)
    else { return nil }
    return self[position]
  }
}
nonisolated extension OmnigentCoreFFI.SessionSettings {
  /// Identity initializer for callers converting from the core record.
  public init(_ settings: Self) { self = settings }
  /// Creates settings with UI defaults.
  public init(
    agentId: String? = nil, harness: String? = nil, wrapper: String? = nil,
    modelOverride: ReportedValue = .notReported, baseModel: String? = nil,
    reasoningEffort: ReportedValue = .notReported,
    modelOptions: [OmnigentUIComponents.ModelOption] = [], hostId: String? = nil,
    hostOnline: Bool? = nil, runnerOnline: Bool? = nil, runnerBound: Bool? = nil,
    parentId: String? = nil, sideChatSourceId: String? = nil, routingMode: String? = nil
  ) {
    self.init(
      agentId: agentId, harness: harness, wrapper: wrapper, modelOverride: modelOverride,
      baseModel: baseModel, reasoningEffort: reasoningEffort, reportedReasoningEffort: nil,
      modelOptions: modelOptions.map(\.core), hostId: hostId, hostOnline: hostOnline,
      runnerOnline: runnerOnline, runnerBound: runnerBound, hostResumable: nil,
      parentId: parentId, sideChatSourceId: sideChatSourceId, routingMode: routingMode,
      sideChatAllowed: nil, sandboxProfile: nil, isSideChat: false, closed: false)
  }
  var terminalModelLabel: String? {
    guard usesHarnessModelReport(harness: harness, wrapper: wrapper) else { return nil }
    return modelOptions.option(reported: baseModel)?.label ?? baseModel ?? "Model not reported"
  }
  /// Display model label preferring terminal report, override, base model, or default.
  public var modelLabel: String {
    if let terminalModelLabel { return terminalModelLabel }
    if let value = modelOverride.reportedValue {
      return modelOptions.first { $0.id == value || $0.model == value }?.label ?? value
    }
    return baseModel ?? "Default model"
  }
}
nonisolated extension OmnigentCoreFFI.SessionHeader: @retroactive Identifiable {
  /// Identity initializer for callers converting from the core record.
  public init(_ header: Self) { self = header }
  /// Creates an unarchived header with UI defaults.
  public init(
    id: String, title: String, status: TurnStatus = .idle, readOnly: Bool = false,
    permissionLevel: Int64? = nil, failureMessage: String? = nil, settings: SessionSettings? = nil
  ) {
    self.init(
      goalObservation: nil, id: id, title: title, status: status, readOnly: readOnly,
      archived: false, workspaceFilesAllowed: nil, permissionLevel: permissionLevel,
      failureMessage: failureMessage, settings: settings, isPlaceholder: false, sandboxLaunch: nil)
  }
}
nonisolated extension OmnigentCoreFFI.EventSection: @retroactive Identifiable {
  /// Creates a section without a linked session.
  public init(id: String, title: String, summary: String, details: [DetailSection] = []) {
    self.init(id: id, title: title, summary: summary, details: details, sessionId: nil)
  }
}
// swiftlint:enable discouraged_optional_boolean
nonisolated extension CreationHost: @retroactive Identifiable {
  /// Host id.
  public var id: String { hostId }
}
nonisolated extension CreationAgent: @retroactive Identifiable {}
nonisolated extension CreationWorkspace: @retroactive Identifiable {
  /// Workspace path.
  public var id: String { path }
}
nonisolated extension CreationSelection {
  /// Creates an empty selection.
  public init() { self.init(hostId: "", agentId: "", workspace: "", model: nil) }
}
nonisolated enum LoadPhase<Value: Hashable & Sendable>: Hashable, Sendable {
  case idle, loading
  case loaded(Value)
  case failed(message: String)
  var value: Value? { if case .loaded(let value) = self { value } else { nil } }
  var isLoading: Bool { self == .loading }
  var errorMessage: String? { if case .failed(let message) = self { message } else { nil } }
}
/// Phase of a session creation request.
nonisolated public enum CreationPhase: Hashable, Sendable {
  case editing, creating
  case failed(message: String)
  case uncertain(message: String)
}
nonisolated struct NewSessionViewState: Hashable, Sendable {
  var catalog: LoadPhase<CreationCatalog> = .idle
  var workspaces: LoadPhase<[CreationWorkspace]> = .idle
  var models: LoadPhase<[ModelOption]> = .idle
  var phase: CreationPhase = .editing
}
struct NewSessionActions {
  var unavailableReason: @MainActor (CreationSelection) -> String?
  var selectionChanged: (@MainActor (CreationSelection) -> Void)?
  var create: @MainActor (CreationSelection, _ title: String, _ firstMessage: String) -> Void
  var reload: (@MainActor () -> Void)?
  var acknowledgeUncertain: (@MainActor () -> Void)?
  var cancel: @MainActor () -> Void
}
/// Progress of an unfinished sandbox launch.
public typealias SandboxLaunchNote = OmnigentCoreFFI.SandboxLaunch
/// Sandbox repository/branch validation problem.
public typealias HostMoveRepoProblem = OmnigentCoreFFI.SandboxRepoProblem
nonisolated extension SandboxLaunch {
  /// Whether the launch is progressing, waiting on the user, or failed.
  public enum Standing: Hashable, Sendable {
    case progress, waiting, failed
  }
  /// Human-readable stage label.
  public var label: String { sandboxLaunchLabel(stage: stage) }
  /// Launch standing derived from ``stage``.
  public var standing: Standing {
    stage == .failed ? .failed : stage == .actionRequired ? .waiting : .progress
  }
  /// Action details or failure reason.
  public var note: String? { stage == .failed ? error : stage == .actionRequired ? details : nil }
  /// Stage label with ellipsis while progressing, or note when waiting/failed.
  public var line: String {
    if standing == .progress { return "\(label)\u{2026}" }
    return note?.nilIfEmpty.map { "\(label): \($0)" } ?? label
  }
}
/// Session liveness derived from runner, host, and sandbox signals.
nonisolated public enum SessionLiveness: Hashable, Sendable {
  case launching(SandboxLaunchNote)
  case online, starting, asleep
  case hostOffline(isOwner: Bool)
  case stranded, unknown
  /// Signals feeding liveness derivation, backed by ``SandboxSignals``.
  @dynamicMemberLookup
  public struct Signals: Hashable, Sendable, CoreRecordWrapping {
    /// Core runner, host, and launch signals.
    public var sandbox: SandboxSignals
    /// Whether this is a sub-agent session.
    public var isSubagent = false
    /// Core key path for dynamic member lookup.
    public static var coreKeyPath: WritableKeyPath<Self, SandboxSignals> { \.sandbox }
    /// Bound host id.
    public var hostID: String? { sandbox.hostId }
    /// Whether the host is a resumable managed host.
    public var hostResumable: Bool {
      get { sandbox.hostResumable ?? false }
      set { sandbox.hostResumable = newValue }
    }
    var isTurnActive: Bool {
      get { sandbox.turnActive }
      set { sandbox.turnActive = newValue }
    }
    /// Creates signals from ``SandboxSignals``.
    public init(sandbox: SandboxSignals, isSubagent: Bool = false) {
      (self.sandbox, self.isSubagent) = (sandbox, isSubagent)
    }
  }
  /// Derives liveness using the first matching rule of the truth table.
  public static func derive(_ signals: Signals) -> Self {
    if let launch = signals.launch, launch.stage != .ready, launch.standing != .failed {
      return .launching(launch)
    }
    if signals.runnerOnline == true { return .online }
    let active: Self = signals.isTurnActive ? .starting : .asleep
    let hasHost = signals.hostID?.isEmpty == false
    if hasHost, signals.hostOnline == false {
      return signals.hostResumable ? active : .hostOffline(isOwner: signals.isOwner)
    }
    guard signals.runnerOnline == false else { return .unknown }
    return signals.hostOnline == true || signals.isSubagent
      ? active : hasHost ? .unknown : .stranded
  }
  var isUnreachable: Bool { if case .hostOffline = self { true } else { self == .stranded } }
}
/// Composer liveness line and reconnect sheet copy.
nonisolated public struct SessionLivenessNotice: Hashable, Sendable {
  /// Session liveness state.
  public var liveness: SessionLiveness
  /// CLI command to reconnect from the host machine, if applicable.
  public var command: String?
  /// Failed sandbox launch overriding the disconnect title and message.
  public var failedLaunch: SandboxLaunchNote?
  /// Creates a liveness notice.
  public init(
    liveness: SessionLiveness, sessionID: String, serverURL: String, wrapper: String?,
    harness: String?
  ) {
    self.liveness = liveness
    if case .hostOffline(true) = liveness {
      command = Self.hostCommand(serverURL: serverURL)
    } else if liveness == .stranded {
      command = Self.resumeCommand(
        sessionID: sessionID, serverURL: serverURL,
        agent: Self.nativeAgent(wrapper: wrapper, harness: harness))
    }
  }
  /// Passive status line under the composer, or `nil` when online or unreachable.
  public var line: String? {
    if let failedLaunch, !liveness.isUnreachable { return failedLaunch.line }
    if case .launching(let launch) = liveness { return launch.line }
    return liveness == .starting
      ? "Connecting\u{2026}"
      : liveness == .asleep ? "Agent is asleep \u{2014} send a message to reconnect" : nil
  }
  /// Reconnect sheet title.
  public var title: String {
    if let failedLaunch { return failedLaunch.label }
    if case .hostOffline = liveness { return "Host is offline" }
    return "Agent disconnected"
  }
  /// User-facing recovery advice, prefixed by any failed sandbox launch.
  public var message: String {
    let advice =
      liveness == .hostOffline(isOwner: true)
      ? "This session\u{2019}s host is offline. Run the command below from the host machine to reconnect."
      : liveness == .hostOffline(isOwner: false)
        ? "This session\u{2019}s host is offline. Only its owner can reconnect it. Fork the session to continue in a copy you own."
        : "Run the command below from the machine where you started this session to reconnect."
    return failedLaunch.map { "\($0.line). \(advice)" } ?? advice
  }
  static let nativeAgents = [
    "claude", "codex", "opencode", "devin", "cursor", "pi", "kiro", "antigravity", "goose",
    "qwen", "kimi", "hermes",
  ]
  static func nativeAgent(wrapper: String?, harness: String?) -> String? {
    if let wrapper {
      if wrapper == "claude-code-native-ui" { return "claude" }
      if let agent = nativeAgents.first(where: { "\($0)-native-ui" == wrapper }) { return agent }
    }
    guard let harness else { return nil }
    if harness == "agy-native" || harness == "native-agy" { return "antigravity" }
    return nativeAgents.first { harness == "\($0)-native" || harness == "native-\($0)" }
  }
  static func hostCommand(serverURL: String) -> String {
    "omnigent host \\\n  --server \(quoted(serverURL))"
  }
  static func resumeCommand(sessionID: String, serverURL: String, agent: String?) -> String {
    let verb = agent.map { "omnigent \($0)" } ?? "omnigent run path/to/agent.yaml"
    return "\(verb) \\\n  --resume \(quoted(sessionID)) \\\n  --server \(quoted(serverURL))"
  }
  static func quoted(_ argument: String) -> String {
    let safe = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_./:@%+=,"))
    if !argument.isEmpty, argument.unicodeScalars.allSatisfy(safe.contains) { return argument }
    return "'\(argument.replacingOccurrences(of: "'", with: "'\\''"))'"
  }
}
/// Actions offered by the reconnect sheet and liveness row.
public struct SessionLivenessActions {
  /// Re-check session liveness.
  public var checkAgain: (@MainActor () -> Void)?
  /// Open the fork sheet.
  public var fork: (@MainActor () -> Void)?
  /// Switch Host sheet route.
  public var switchHost: HostMoveRoute?
  /// Resume on a Machine sheet route.
  public var resume: HostMoveRoute?
  /// Reconnect this Mac's host, returning an optional status message.
  public var reconnectThisMachine: (@MainActor () async -> String?)?
  /// Shared sheet presenter owned by the conversation.
  public var sheets: SessionLivenessSheets?
  /// Creates liveness actions.
  public init(checkAgain: (@MainActor () -> Void)? = nil, fork: (@MainActor () -> Void)? = nil) {
    (self.checkAgain, self.fork) = (checkAgain, fork)
  }
}
/// Route opening a Switch Host or Resume on a Machine sheet.
public struct HostMoveRoute {
  /// Sheet mode.
  public var kind: HostMoveKind
  /// Sheet data and submit actions.
  public var actions: HostMoveActions
  /// Creates a host-move route.
  public init(kind: HostMoveKind, actions: HostMoveActions) {
    (self.kind, self.actions) = (kind, actions)
  }
}
/// Active sheet presented from the liveness row.
nonisolated public enum SessionLivenessSheet: String, Hashable, Sendable, Identifiable {
  case reconnect, switchHost, resume
  /// Stable identifier.
  public var id: String { rawValue }
}
/// Observable presenter tracking which liveness sheet is open.
@MainActor
@Observable
public final class SessionLivenessSheets {
  /// Currently shown sheet, if any.
  public var shown: SessionLivenessSheet? {
    didSet { if shown == nil { sendsDraftOnResume = false } }
  }
  /// Whether sending should proceed once Resume on a Machine succeeds.
  @ObservationIgnored public var sendsDraftOnResume = false
  /// Creates a presenter with no sheet open.
  public init() {}
}
/// Host or new-sandbox destination offered in Switch Host and Resume sheets.
nonisolated public struct HostMoveTarget: Hashable, Sendable, Identifiable {
  /// Host id or synthetic sandbox row id.
  public var id: String
  /// Display name.
  public var name: String
  /// Whether the target is online and available.
  public var isOnline: Bool
  /// Sandbox provider id; `nil` for a host machine.
  public var sandboxProvider: String?
  /// Creates a host move target.
  public init(id: String, name: String, isOnline: Bool, sandboxProvider: String? = nil) {
    (self.id, self.name, self.isOnline) = (id, name, isOnline)
    self.sandboxProvider = sandboxProvider
  }
  /// Creates a new-sandbox destination row.
  public static func sandbox(_ provider: String, name: String) -> Self {
    Self(id: "__sandbox__:\(provider)", name: name, isOnline: true, sandboxProvider: provider)
  }
}
/// New sandbox parameters selected in Switch Host.
nonisolated public struct HostMoveSandbox: Hashable, Sendable {
  /// Sandbox provider id.
  public var provider: String
  /// Repository URL to clone, or blank.
  public var repository: String
  /// Branch name, or blank for default.
  public var branch: String
  /// Creates a sandbox selection.
  public init(provider: String, repository: String, branch: String) {
    (self.provider, self.repository, self.branch) = (provider, repository, branch)
  }
}
nonisolated extension SandboxRepoProblem {
  /// Whether the problem applies to the Branch field rather than Repository.
  public var isBranch: Bool { field == .branch }
  /// Creates a problem targeting either Branch or Repository.
  public init(isBranch: Bool, message: String) {
    self.init(field: isBranch ? .branch : .repository, message: message)
  }
}
/// Mode for the host-move sheet.
nonisolated public enum HostMoveKind: Hashable, Sendable {
  case switchHost(currentHostID: String?)
  case resume(preferredHostID: String?, workspace: String?)
}
/// User selection submitted from the host-move sheet.
nonisolated public struct HostMoveChoice: Hashable, Sendable {
  /// Chosen host id.
  public var hostID: String
  /// Absolute workspace directory path.
  public var workspace: String
  /// Optional new worktree branch name (Resume only).
  public var branch = ""
  /// Optional base branch for the new worktree.
  public var baseBranch = ""
  /// New sandbox choice replacing host selection (Switch Host only).
  public var sandbox: HostMoveSandbox?
  /// Creates a host move choice.
  public init(hostID: String, workspace: String) {
    (self.hostID, self.workspace) = (hostID, workspace)
  }
}
/// Outcome of a Switch Host or Resume request.
nonisolated public enum HostMoveOutcome: Hashable, Sendable {
  case moved
  case failed(String)
  case stranded(String)
  case unconfirmed(String)
}
/// Main-actor callbacks powering Switch Host and Resume sheets.
public struct HostMoveActions {
  /// Load available host targets.
  public var loadHosts: @MainActor () async -> Result<[HostMoveTarget], FolderBrowseError>
  /// Fetch a host's home directory.
  public var home: @MainActor (_ hostID: String) async -> String?
  /// Browse a directory on a host (`nil` for home).
  public var browse:
    @MainActor (_ hostID: String, _ path: String?) async -> Result<FolderListing, FolderBrowseError>
  /// Submit the move or resume choice.
  public var submit: @MainActor (HostMoveChoice) async -> HostMoveOutcome
  /// Validate sandbox repository and branch fields.
  public var sandboxProblem:
    @MainActor (_ repository: String, _ branch: String) -> HostMoveRepoProblem?
  /// Creates host move actions.
  public init(
    loadHosts: @escaping @MainActor () async -> Result<[HostMoveTarget], FolderBrowseError>,
    home: @escaping @MainActor (String) async -> String?,
    browse:
      @escaping @MainActor (String, String?) async -> Result<FolderListing, FolderBrowseError>,
    submit: @escaping @MainActor (HostMoveChoice) async -> HostMoveOutcome,
    sandboxProblem: @escaping @MainActor (String, String) -> HostMoveRepoProblem? = { _, _ in nil }
  ) {
    (self.loadHosts, self.home, self.browse, self.submit) = (loadHosts, home, browse, submit)
    self.sandboxProblem = sandboxProblem
  }
}
/// Filtering, defaulting, copy, and path-resolution rules for Switch Host and Resume sheets.
nonisolated public enum HostMoveRules {
  /// Filters eligible online targets, placing new sandboxes first for Switch Host.
  public static func targets(_ hosts: [HostMoveTarget], kind: HostMoveKind, stranded: Bool)
    -> [HostMoveTarget]
  {
    hosts.filter { host in
      guard host.isOnline else { return false }
      guard case .switchHost(let current) = kind else { return host.sandboxProvider == nil }
      return stranded || host.id != current
    }.partitioned { $0.sandboxProvider != nil }
  }
  static func defaultHost(_ targets: [HostMoveTarget], kind: HostMoveKind) -> String? {
    if case .resume(let preferred?, _) = kind, targets.contains(where: { $0.id == preferred }) {
      return preferred
    }
    return (targets.first { $0.sandboxProvider == nil } ?? targets.first)?.id
  }
  /// Sheet subtitle describing the operation.
  public static func description(_ kind: HostMoveKind, offersSandbox: Bool) -> String {
    guard case .switchHost = kind else {
      return "This session isn\u{2019}t running on any machine. Pick one of your machines and a "
        + "directory to continue the conversation against your files."
    }
    return offersSandbox
      ? "Move this session to another connected machine or a new sandbox."
      : "Move this session to another connected machine."
  }
  static func noTargets(_ kind: HostMoveKind) -> String {
    guard case .switchHost = kind else {
      return "None of your machines are online. Start one with `omnigent host` from your "
        + "terminal, then reopen this sheet."
    }
    return "No other hosts are online. Connect one with `omnigent host` and try again."
  }
  /// Resolves an absolute or `~`-prefixed path against `home`, stripping trailing slashes.
  public static func resolvedWorkspace(_ typed: String, home: String?) -> String? {
    guard let trimmed = typed.trimmedNonEmpty else { return nil }
    if trimmed.hasPrefix("/") { return stripped(trimmed) }
    guard let home, trimmed == "~" || trimmed.hasPrefix("~/") else { return nil }
    let rest = trimmed.dropFirst(trimmed == "~" ? 1 : 2)
    let base = stripped(home)
    return rest.isEmpty ? base : stripped(base == "/" ? "/\(rest)" : "\(base)/\(rest)")
  }
  private static func stripped(_ path: String) -> String {
    var path = path
    while path.count > 1, path.hasSuffix("/") { path.removeLast() }
    return path
  }
}
// swiftlint:disable discouraged_optional_boolean
/// Execution context displayed in the composer footer row.
nonisolated public struct ExecutionContext: Hashable, Sendable {
  /// Agent display name.
  public var agent: String?
  /// Harness identifier for glyph rendering.
  public var harness: String?
  /// Execution host display name.
  public var host: String?
  /// Cloud sandbox or local/remote machine.
  public var hostKind: ComposerHost.Kind
  /// Tri-state host reachability (`nil` means unreported).
  public var isHostOnline: Bool?
  /// Server display name.
  public var server: String?
  /// Working directory path.
  public var directory: String?
  /// Git branch name.
  public var branch: String?
  /// Sandbox description line.
  public var sandbox: String?
  /// Reason execution is currently unavailable.
  public var unavailableReason: String?
  /// Creates an execution context.
  public init(
    agent: String? = nil, harness: String? = nil, host: String? = nil,
    hostKind: ComposerHost.Kind = .machine, isHostOnline: Bool? = nil, server: String? = nil,
    directory: String? = nil, branch: String? = nil, sandbox: String? = nil,
    unavailableReason: String? = nil
  ) {
    (self.agent, self.harness, self.host, self.hostKind) = (agent, harness, host, hostKind)
    (self.isHostOnline, self.server, self.directory) = (isHostOnline, server, directory)
    (self.branch, self.sandbox, self.unavailableReason) = (branch, sandbox, unavailableReason)
  }
  /// Last path component of ``directory``.
  public var repository: String? {
    guard let directory = directory?.trimmedNonEmpty else { return nil }
    let name = URL(filePath: directory).lastPathComponent
    return name.isEmpty || name == "/" ? directory : name
  }
  /// Formatted `repository / branch` label, or either component alone.
  public var workspace: String? {
    [repository, branch?.trimmedNonEmpty].joinedNonNil(" / ").nilIfEmpty
  }
  /// Joined `agent · host · workspace` summary line.
  public func summary() -> String {
    [agent?.trimmedNonEmpty, host?.trimmedNonEmpty, workspace].joinedNonNil().nilIfEmpty
      ?? "Execution context"
  }
  /// Server display name, showing "This Mac" for loopback addresses on macOS.
  public static func serverDisplayName(name: String?, baseURL: String?) -> String {
    serverDisplayName(name: name, baseURL: baseURL, loopbackName: thisMachine)
  }
  static func serverDisplayName(name: String?, baseURL: String?, loopbackName: String?) -> String {
    if let name = name?.trimmedNonEmpty, !isLoopback(name) { return name }
    guard let baseURL, let components = URLComponents(string: baseURL),
      let host = components.host?.trimmedNonEmpty
    else { return name?.trimmedNonEmpty.map { loopbackName ?? $0 } ?? "Connected server" }
    if isLoopback(host), let loopbackName { return loopbackName }
    return components.port.map { "\(host):\($0)" } ?? host
  }
  /// Host display name, showing "This Mac" for loopback addresses on macOS.
  public static func hostDisplayName(_ name: String?) -> String? {
    guard let name = name?.trimmedNonEmpty else { return nil }
    return isLoopback(name) ? (thisMachine ?? name) : name
  }
  static func isLoopback(_ host: String) -> Bool {
    let bare = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
    let octets = bare.split(separator: ".", omittingEmptySubsequences: false)
    return ["localhost", "::1", "0.0.0.0"].contains(bare) || bare.hasSuffix(".localhost")
      || (octets.count == 4 && octets.first == "127"
        && octets.allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isNumber) })
  }
  private static var thisMachine: String? {
    #if os(macOS)
      "This Mac"
    #else
      nil
    #endif
  }
}
// swiftlint:enable discouraged_optional_boolean
