public import Foundation
public import OmnigentCoreFFI

/// Everything the conversation surface renders for one session: the core's
/// `ConversationSnapshot` plus the sections and decision cards the store publishes.
nonisolated public struct ConversationViewState: Hashable, Sendable {
  /// Increases with every published change.
  public var revision: UInt64
  /// Session metadata.
  public var header: SessionHeader
  /// Rows in chronological order, ids unique. Rows with `isActivityOnly` go to the inspector.
  public var rows: [Row]
  /// Decision cards, pending or locally answered.
  public var decisions: [DecisionCard]
  /// Where each card stands, by card id. A missing entry means ``DecisionPhase/pending`` (or
  /// answered when the card says so).
  public var decisionPhases: [String: DecisionPhase]
  /// Session sections (usage, plan, viewers, children, changed files, ...).
  public var sections: [EventSection]
  /// Older history can be loaded.
  public var hasMoreHistory: Bool
  /// A page of older history is loading.
  public var isLoadingHistory: Bool
  /// Counts the reads of older history that ended; one can start and end between two renders.
  public var historyReads = 0
  /// The first read of the conversation is in flight.
  public var isHydrating = false
  /// Number of local sends. A send scrolls to the newest row and follows until the reader scrolls away.
  public var sendCount = 0
  /// A session-level error to show (load, stream or send failure). Never swallowed.
  public var errorMessage: String?
  /// Live stream status, for example `Connected` or `Reconnecting in 4 s`.
  public var connectionStatus: String?
  /// The terminal mode's state; `.none` hides the Chat/Terminal switch.
  public var terminal: TerminalStatus
  /// The split Terminal view keeps its shell panes while the agent's terminal is down.
  public var terminalKeepsPanes = false
  /// When rows were written, by row id, overriding each row's own ``Row/createdAt``.
  public var timestamps: [String: Date]
  /// How long each assistant turn worked, by response id ("Worked for 2m").
  public var turnDurations: [String: TimeInterval]
  /// When the running turn started, when it is known; the live turn shows "Working · 12s".
  public var turnStartedAt: Date?
  /// The session as the sidebar lists it, for the title menu (pin, archive, unread).
  public var summary: SessionSummary?
  /// The project the session belongs to, shown under the title.
  public var projectName: String?
  /// Shared with other people: user messages show author avatars.
  public var isShared: Bool
  /// The signed-in user's name, so their own messages show no avatar.
  public var viewerName: String?
  /// Pull requests created or linked in this session.
  public var pullRequests: [PullRequestSummary]
  /// References this session can link in transcript prose.
  public var chatPullRequestReferences = ChatPullRequestReferences()
  /// The agent's tools and policies, for the Info popover; `nil` hides it.
  public var agentInfo: AgentInfo?
  /// Why sharing is unavailable ("Sharing is unavailable from a local server."), or `nil`.
  public var shareUnavailableReason: String?
  /// The status line's transcript facts when ``rows`` are read live instead; `nil` derives them
  /// from ``rows``.
  public var transcriptStatus: TranscriptStatus?
  /// The name the composer's approval chip gives the session's mode, for the inspector to match.
  public var approvalModeTitle: String?
  /// The effort the composer's chip names, for the inspector to match.
  public var effortTitle: String?
  /// The session's managed sandbox, for the titlebar's status control; `nil` without one.
  public var sandbox: SandboxStatusState?
  /// Which browser the agent drives, for the Mac toolbar's chip and the iOS title menu; `nil`
  /// where the server offers no agent browser.
  public var browserTarget: BrowserTargetState?

  /// Creates conversation state.
  public init(
    revision: UInt64 = 0, header: SessionHeader, rows: [Row] = [],
    decisions: [DecisionCard] = [], decisionPhases: [String: DecisionPhase] = [:],
    sections: [EventSection] = [], hasMoreHistory: Bool = false, isLoadingHistory: Bool = false,
    errorMessage: String? = nil, connectionStatus: String? = nil, terminal: TerminalStatus = .none,
    timestamps: [String: Date] = [:], turnDurations: [String: TimeInterval] = [:],
    summary: SessionSummary? = nil, projectName: String? = nil, isShared: Bool = false,
    viewerName: String? = nil, pullRequests: [PullRequestSummary] = [],
    agentInfo: AgentInfo? = nil, shareUnavailableReason: String? = nil,
    turnStartedAt: Date? = nil
  ) {
    self.revision = revision
    self.header = header
    self.rows = rows
    self.decisions = decisions
    self.decisionPhases = decisionPhases
    self.sections = sections
    self.hasMoreHistory = hasMoreHistory
    self.isLoadingHistory = isLoadingHistory
    self.errorMessage = errorMessage
    self.connectionStatus = connectionStatus
    self.terminal = terminal
    self.timestamps = timestamps
    self.turnDurations = turnDurations
    self.summary = summary
    self.projectName = projectName
    self.isShared = isShared
    self.viewerName = viewerName
    self.pullRequests = pullRequests
    self.agentInfo = agentInfo
    self.shareUnavailableReason = shareUnavailableReason
    self.turnStartedAt = turnStartedAt
  }

  /// The session has a terminal mode (any state but `.none`).
  public var terminalAvailable: Bool { terminal != .none }

  public func phase(of card: DecisionCard) -> DecisionPhase {
    if let phase = decisionPhases[card.id] { return phase }
    return card.answered ? .answered(summary: "Response sent") : .pending
  }

  /// Cards the user has not answered, in order. A card showing its answer while the server
  /// confirms is answered.
  public var pendingDecisions: [DecisionCard] {
    decisions.filter { card in
      if case .answered = phase(of: card) { return false }
      return !card.answered
    }
  }

  /// Pending cards the agent is waiting on: all of them except non-blocking questions, which it
  /// keeps working through.
  public var blockingDecisions: [DecisionCard] {
    pendingDecisions.filter { !$0.agentKeepsWorking }
  }

  /// Rows that belong in the transcript.
  public var transcriptRows: [Row] { rows.filter { !$0.isActivityOnly } }

  /// Routine lifecycle rows that belong in the activity drawer.
  public var lifecycleRows: [Row] { rows.filter(\.isActivityOnly) }

  /// The section with `id`.
  public func section(_ id: String) -> EventSection? {
    sections.first { $0.id == id }
  }
}

/// The Terminal mode's state, with the web's offline and resume states.
nonisolated public enum TerminalStatus: Hashable, Sendable {
  /// The session has no terminal mode.
  case none
  /// The sandbox or terminal is starting; `stage` is, for example, "Provisioning sandbox".
  case startingUp(stage: String?)
  /// The terminal is live.
  case ready
  /// "The sandbox is offline." with Resume sandbox.
  case sandboxOffline
  /// "The harness is not running." with Resume session.
  case harnessNotRunning
  /// A resume is in flight.
  case resuming
}

/// One pull request in the right panel.
nonisolated public struct PullRequestSummary: Hashable, Sendable, Identifiable {
  /// The web's status words.
  public enum Status: String, Hashable, Sendable, CaseIterable {
    /// Merge conflicts.
    case conflicts
    /// Checks failing.
    case failing
    /// Ready to merge.
    case ready
    /// Checks running.
    case running
    /// Open.
    case open
    /// Draft.
    case draft
    /// Merged.
    case merged
    /// Closed.
    case closed
    /// The host has not fetched the state yet.
    case unknown

    /// Sort order, as the web ranks statuses: what needs the user first.
    public var priority: Int {
      switch self {
      case .conflicts: 0
      case .failing: 1
      case .ready: 2
      case .running: 3
      case .open: 4
      case .draft: 5
      case .unknown: 6
      case .merged: 7
      case .closed: 8
      }
    }

    /// The label.
    public var title: String {
      switch self {
      case .conflicts: "Merge conflicts"
      case .failing: "Checks failing"
      case .ready: "Ready to merge"
      case .running: "Checks running"
      case .open: "Open"
      case .draft: "Draft"
      case .merged: "Merged"
      case .closed: "Closed"
      case .unknown: "Not checked yet"
      }
    }
  }

  /// Stable id.
  public var id: String
  /// The PR number.
  public var number: Int
  /// Title.
  public var title: String
  /// Repository, `owner/name`.
  public var repo: String
  /// The PR page.
  public var url: String
  /// Status.
  public var status: Status
  /// A second line, for example how the PR joined the session.
  public var detail: String?
  /// What precedes the number: `#`, or `!` for a GitLab merge request.
  public var numberPrefix = "#"

  /// The number as its provider writes it: `#12`, or `!12`.
  public var numberLabel: String { "\(numberPrefix)\(number)" }

  /// Creates a pull request summary.
  public init(
    id: String, number: Int, title: String, repo: String, url: String, status: Status,
    detail: String? = nil
  ) {
    self.id = id
    self.number = number
    self.title = title
    self.repo = repo
    self.url = url
    self.status = status
    self.detail = detail
  }
}

/// The agent's tools and policies, shown by the header's Info popover.
public typealias AgentInfo = OmnigentCoreFFI.AgentInfo

/// What the conversation surface can ask the host to do. Every closure runs on the main actor;
/// a host that cannot do something passes `nil`, and the control is hidden or disabled.
public struct ConversationActions {
  /// Load the previous page of history.
  public var loadOlder: (@MainActor () -> Void)?
  /// Open another session (a child, the superseding session, a sidechat origin).
  public var openSession: (@MainActor (String) -> Void)?
  /// Preview an attachment explicitly (QuickLook or the web app). Never called automatically.
  public var openAttachment: (@MainActor (Attachment) -> Void)?
  /// Open an external `http(s)` link the user clicked.
  public var openURL: (@MainActor (URL) -> Void)?
  /// Answer a decision card.
  public var respond: (@MainActor (DecisionCard, DecisionResponse) -> Void)?
  /// Validates form answers with the core (`validate_form`); returns the first problem and the
  /// field it is about.
  public var validateForm:
    (@MainActor (DecisionCard, [String: ElicitationValue]) -> DecisionFormProblem?)?
  /// Clear ``ConversationViewState/errorMessage``.
  public var dismissError: (@MainActor () -> Void)?
  /// Retry loading after a failure.
  public var retry: (@MainActor () -> Void)?
  /// Fork the conversation after a settled assistant message ("Fork from here").
  public var forkFrom: (@MainActor (Row) -> Void)?
  /// Why the session can't be forked; "Fork from here" then shows disabled with the reason.
  public var forkUnavailableReason: String?
  /// A message's deep link (`?message=<id>`), for Copy Link.
  public var messageURL: (@MainActor (Row) -> URL?)?
  /// Resume the sandbox or the harness (terminal and offline states).
  public var resume: (@MainActor () -> Void)?
  /// Open the Share sheet.
  public var share: (@MainActor () -> Void)?
  /// Open a side question (a `sidechat` row) in its own tab; `nil` hides Open in Tab.
  public var openSideChat: (@MainActor (Row) -> Void)?
  /// Retry a failed turn from its error row, as ``Activity/recovery`` says; `nil` hides Retry.
  public var retryFailedTurn: (@MainActor (Row) -> Void)?
  /// Open a sub-agent's transcript; `nil` falls back to ``openSession``. The one route for
  /// children, so a host can send them somewhere else (a tab) without touching the views.
  public var openChild: (@MainActor (String) -> Void)?
  /// Quote text selected in the transcript in the composer ("Reply"); `nil` hides the
  /// selection popup.
  public var replyWithSelection: (@MainActor (String) -> Void)?
  /// Typing in the transcript starts a message: the composer takes the characters and focus.
  public var typeIntoComposer: (@MainActor (String) -> Void)?
  /// Ask about text selected in the transcript in a new side chat; `nil` hides that choice.
  public var askInSideChat: (@MainActor (String) -> Void)?
  /// Fork the whole session past a failure only a new session gets past, in another directory
  /// when `true` ("Continue in Another Directory…"); `nil` hides the error card's fork.
  public var forkToRecover: (@MainActor (_ inAnotherDirectory: Bool) -> Void)?
  /// Opens the sign-in link the session's terminal is waiting for.
  public var openSignIn: (@MainActor () async -> SignInOutcome)?
  /// A session's title, for the "From @title" line on a message another session sent; `nil`
  /// while unknown, when the line reads "From another session".
  public var sessionTitle: (@MainActor (String) -> String?)?
  /// Resolves the current action by local pending row ID.
  public var pendingSubmission: (@MainActor (String) -> PendingSubmission?)?
  /// Copies a sent message into the composer when editing is allowed.
  public var editSentMessage: (@MainActor (Row) -> Void)?
  /// The signed-in viewer's id: only a message they wrote (or one with no author) can be edited.
  public var viewerID: String?

  /// Creates actions.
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
    self.loadOlder = loadOlder
    self.openSession = openSession
    self.openAttachment = openAttachment
    self.openURL = openURL
    self.respond = respond
    self.validateForm = validateForm
    self.dismissError = dismissError
    self.retry = retry
    self.forkFrom = forkFrom
    self.messageURL = messageURL
    self.resume = resume
    self.share = share
  }
}

// MARK: - SessionState

// Optional booleans mirror the core's `Option<bool>`: `nil` means the server has not reported
// the value, which the UI shows as "Unknown", never as false.
// swiftlint:disable discouraged_optional_boolean

/// The session's turn status.
public typealias TurnStatus = OmnigentCoreFFI.TurnStatus

nonisolated extension OmnigentCoreFFI.TurnStatus: @retroactive CaseIterable {
  /// All turn statuses.
  public static let allCases: [Self] = [.idle, .running, .needsResponse]

  /// Stable string key matching the wire status name.
  public var rawValue: String {
    switch self {
    case .idle: "idle"
    case .running: "running"
    case .needsResponse: "needsResponse"
    }
  }
}

/// A configuration value that tells "not reported" from an explicit harness default.
public typealias ReportedValue = OmnigentCoreFFI.ReportedValue

nonisolated extension OmnigentCoreFFI.ReportedValue {
  /// Identity initializer for callers converting from the core record.
  public init(_ value: Self) {
    self = value
  }

  /// The value, when one was reported.
  public var reportedValue: String? {
    if case .value(let value) = self { return value }
    return nil
  }
}

nonisolated extension OmnigentCoreFFI.ModelOption: @retroactive Identifiable {
  /// The label a picker shows.
  public var label: String { displayName ?? model ?? id }
}

nonisolated extension Array where Element == OmnigentCoreFFI.ModelOption {
  /// Resolves a harness-reported model string against the picker rows.
  public func option(reported model: String?) -> Element? {
    guard let model, !isEmpty,
      let index = reportedModelOptionIndex(
        report: model, ids: map(\.id), models: map(\.model)),
      let position = Int(exactly: index), indices.contains(position)
    else { return nil }
    return self[position]
  }
}

/// One native model-picker row, backed by the core's ``OmnigentCoreFFI/ModelOption`` plus the
/// catalog id used when the picker submits the provider-facing value.
@dynamicMemberLookup
nonisolated public struct ModelOption: Hashable, Sendable, Identifiable {
  /// The core model option record.
  public var core: OmnigentCoreFFI.ModelOption
  /// The catalog id, when the picker submits the provider-facing value.
  public var catalogID: String?

  /// Model id.
  public var id: String {
    get { core.id }
    set { core.id = newValue }
  }

  /// Forwards mutable core model option properties.
  public subscript<Value>(
    dynamicMember keyPath: WritableKeyPath<OmnigentCoreFFI.ModelOption, Value>
  ) -> Value {
    get { core[keyPath: keyPath] }
    set { core[keyPath: keyPath] = newValue }
  }

  /// Forwards read-only core model option properties, including ``OmnigentCoreFFI/ModelOption/label``.
  public subscript<Value>(dynamicMember keyPath: KeyPath<OmnigentCoreFFI.ModelOption, Value>)
    -> Value
  {
    core[keyPath: keyPath]
  }

  /// Wraps a core model option directly.
  public init(_ core: OmnigentCoreFFI.ModelOption) {
    self.core = core
  }

  /// Wraps a core model option with its catalog id.
  public init(_ core: OmnigentCoreFFI.ModelOption, catalogID: String?) {
    self.core = core
    self.catalogID = catalogID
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
  /// Resolves a harness-reported model string against the picker rows.
  public func option(reported model: String?) -> Element? {
    guard let model, !isEmpty,
      let index = reportedModelOptionIndex(
        report: model, ids: map { $0.catalogID ?? $0.id }, models: map(\.model)),
      let position = Int(exactly: index), indices.contains(position)
    else { return nil }
    return self[position]
  }
}

/// The session's harness, model and execution settings, as last reported.
public typealias SessionSettings = OmnigentCoreFFI.SessionSettings

nonisolated extension OmnigentCoreFFI.SessionSettings {
  /// Identity initializer for callers converting from the core record.
  public init(_ settings: Self) {
    self = settings
  }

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

  /// The terminal model's picker label, or its raw report if it has no matching row.
  public var terminalModelLabel: String? {
    guard usesHarnessModelReport(harness: harness, wrapper: wrapper) else { return nil }
    return modelOptions.option(reported: baseModel)?.label ?? baseModel ?? "Model not reported"
  }

  /// The model label: the terminal report when active, else the override, else the base model,
  /// else "Default model".
  public var modelLabel: String {
    if let terminalModelLabel { return terminalModelLabel }
    if let value = modelOverride.reportedValue {
      return modelOptions.first { $0.id == value || $0.model == value }?.label ?? value
    }
    return baseModel ?? "Default model"
  }
}

/// Session metadata shown with the conversation.
public typealias SessionHeader = OmnigentCoreFFI.SessionHeader

nonisolated extension OmnigentCoreFFI.SessionHeader: @retroactive Identifiable {
  /// Identity initializer for callers converting from the core record.
  public init(_ header: Self) {
    self = header
  }

  /// Creates an unarchived header with UI defaults.
  public init(
    id: String, title: String, status: TurnStatus = .idle, readOnly: Bool = false,
    permissionLevel: Int64? = nil, failureMessage: String? = nil,
    settings: SessionSettings? = nil
  ) {
    self.init(
      goalObservation: nil, id: id, title: title, status: status, readOnly: readOnly,
      archived: false, workspaceFilesAllowed: nil, permissionLevel: permissionLevel,
      failureMessage: failureMessage, settings: settings, isPlaceholder: false, sandboxLaunch: nil)
  }
}

/// One session-metadata section (usage, plan, children, changed files, ...).
public typealias EventSection = OmnigentCoreFFI.EventSection

nonisolated extension OmnigentCoreFFI.EventSection: @retroactive Identifiable {
  /// Creates a section without a linked session.
  public init(id: String, title: String, summary: String, details: [DetailSection] = []) {
    self.init(id: id, title: title, summary: summary, details: details, sessionId: nil)
  }
}

// swiftlint:enable discouraged_optional_boolean

// MARK: - CreationState

/// What a host reports for one harness in `configured_harnesses` (the core's `HarnessReadiness`).
public typealias HarnessReadiness = OmnigentCoreFFI.HarnessReadiness

/// One `GET /v1/hosts` row (the core's `CreationHost`).
public typealias CreationHost = OmnigentCoreFFI.CreationHost

/// One `GET /v1/agents` row (the core's `CreationAgent`).
public typealias CreationAgent = OmnigentCoreFFI.CreationAgent

/// A directory offered as a session workspace (the core's `CreationWorkspace`).
public typealias CreationWorkspace = OmnigentCoreFFI.CreationWorkspace

/// What the user chose in the new-session form (the core's `CreationSelection`).
public typealias CreationSelection = OmnigentCoreFFI.CreationSelection

/// The hosts and agents a session can be created with (the core's `CreationCatalog`).
public typealias CreationCatalog = OmnigentCoreFFI.CreationCatalog

nonisolated extension CreationHost: @retroactive Identifiable {
  /// The host id.
  public var id: String { hostId }
}

nonisolated extension CreationAgent: @retroactive Identifiable {}

nonisolated extension CreationWorkspace: @retroactive Identifiable {
  /// The path.
  public var id: String { path }
}

nonisolated extension CreationSelection {
  /// Creates an empty selection.
  public init() {
    self.init(hostId: "", agentId: "", workspace: "", model: nil)
  }
}

/// A load that may be in flight or failed.
nonisolated enum LoadPhase<Value: Hashable & Sendable>: Hashable, Sendable {
  /// Not requested yet.
  case idle
  /// Loading.
  case loading
  /// Loaded.
  case loaded(Value)
  /// Failed; the message says why.
  case failed(message: String)

  /// The loaded value.
  var value: Value? {
    if case .loaded(let value) = self { return value }
    return nil
  }

  /// Loading is in flight.
  var isLoading: Bool { self == .loading }

  /// The failure message.
  var errorMessage: String? {
    if case .failed(let message) = self { return message }
    return nil
  }
}

/// Where a creation request stands.
nonisolated public enum CreationPhase: Hashable, Sendable {
  /// Editing.
  case editing
  /// The request is in flight.
  case creating
  /// The server rejected it and created nothing.
  case failed(message: String)
  /// The server may have created it, but confirmation was lost. Never retried automatically.
  case uncertain(message: String)
}

/// What the new-session sheet renders.
nonisolated struct NewSessionViewState: Hashable, Sendable {
  /// Hosts and agents.
  var catalog: LoadPhase<CreationCatalog> = .idle
  /// Folders offered on the selected host.
  var workspaces: LoadPhase<[CreationWorkspace]> = .idle
  /// Models the selected host advertises for the selected agent.
  var models: LoadPhase<[ModelOption]> = .idle
  /// The request state.
  var phase: CreationPhase = .editing
}

/// New-session sheet actions.
struct NewSessionActions {
  /// Why `selection` cannot be created (the core's `CreationCatalog::validate`), or `nil`.
  var unavailableReason: @MainActor (CreationSelection) -> String?
  /// The host or agent changed: load folders and models for it.
  var selectionChanged: (@MainActor (CreationSelection) -> Void)?
  /// Create the session. `title` and `firstMessage` may be empty.
  var create: @MainActor (CreationSelection, _ title: String, _ firstMessage: String) -> Void
  /// Reload the catalog after a failure.
  var reload: (@MainActor () -> Void)?
  /// The user checked Sessions after an uncertain creation; allow another.
  var acknowledgeUncertain: (@MainActor () -> Void)?
  /// Close the sheet.
  var cancel: @MainActor () -> Void
}
