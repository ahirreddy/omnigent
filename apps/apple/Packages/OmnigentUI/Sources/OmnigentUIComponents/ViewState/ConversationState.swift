public import Foundation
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
    decisions.filter { card in
      if case .answered = phase(of: card) { return false }
      return !card.answered
    }
  }
  var blockingDecisions: [DecisionCard] {
    pendingDecisions.filter { !$0.agentKeepsWorking }
  }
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
  case ready
  case sandboxOffline
  case harnessNotRunning
  case resuming
}
/// Summary row for one pull request in the right panel.
nonisolated public struct PullRequestSummary: Hashable, Sendable, Identifiable {
  /// Pull request status badge case.
  public enum Status: String, Hashable, Sendable, CaseIterable {
    case conflicts
    case failing
    case ready
    case running
    case open
    case draft
    case merged
    case closed
    case unknown
    /// Urgency sort priority (`0` needs user first).
    public var priority: Int { metadata.priority }
    /// Display title.
    public var title: String { metadata.title }
    private var metadata: (priority: Int, title: String) {
      switch self {
      case .conflicts: (0, "Merge conflicts")
      case .failing: (1, "Checks failing")
      case .ready: (2, "Ready to merge")
      case .running: (3, "Checks running")
      case .open: (4, "Open")
      case .draft: (5, "Draft")
      case .unknown: (6, "Not checked yet")
      case .merged: (7, "Merged")
      case .closed: (8, "Closed")
      }
    }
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
    (self.loadOlder, self.openSession) = (loadOlder, openSession)
    (self.openAttachment, self.openURL, self.respond) = (openAttachment, openURL, respond)
    (self.validateForm, self.dismissError, self.retry) = (validateForm, dismissError, retry)
    (self.forkFrom, self.messageURL, self.resume) = (forkFrom, messageURL, resume)
    self.share = share
  }
}

// MARK: - SessionState
// swiftlint:disable discouraged_optional_boolean
nonisolated extension OmnigentCoreFFI.TurnStatus: @retroactive CaseIterable {
  /// All turn statuses.
  public static let allCases: [Self] = [.idle, .running, .needsResponse]
  /// Stable wire status name.
  public var rawValue: String {
    switch self {
    case .idle: "idle"
    case .running: "running"
    case .needsResponse: "needsResponse"
    }
  }
}
nonisolated extension OmnigentCoreFFI.ReportedValue {
  /// Identity initializer for callers converting from the core record.
  public init(_ value: Self) { self = value }
  var reportedValue: String? {
    if case .value(let value) = self { return value }
    return nil
  }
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
    modelOptions: [OmnigentUIComponents.ModelOption] = [],
    hostId: String? = nil, hostOnline: Bool? = nil, runnerOnline: Bool? = nil,
    runnerBound: Bool? = nil, parentId: String? = nil,
    sideChatSourceId: String? = nil, routingMode: String? = nil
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

// MARK: - CreationState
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
  case idle
  case loading
  case loaded(Value)
  case failed(message: String)
  var value: Value? {
    if case .loaded(let value) = self { return value }
    return nil
  }
  var isLoading: Bool { self == .loading }
  var errorMessage: String? {
    if case .failed(let message) = self { return message }
    return nil
  }
}
/// Phase of a session creation request.
nonisolated public enum CreationPhase: Hashable, Sendable {
  case editing
  case creating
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
