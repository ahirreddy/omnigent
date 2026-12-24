public import Foundation
public import OmnigentCoreFFI

/// Whether the composer sends to an existing session or starts a new one.
nonisolated public enum ComposerPurpose: Hashable, Sendable {
  case session
  case start
}
/// Risk level for an approval mode, ordered safest to most permissive.
public typealias ApprovalRisk = OmnigentCoreFFI.ApprovalRisk
/// One approval mode offered by a harness.
public typealias ApprovalModeOption = OmnigentCoreFFI.ApprovalModeOption
/// Slash command or skill entry for the `/` menu.
public typealias SlashCommand = OmnigentCoreFFI.SlashCommand
/// Quoted transcript text attached to the draft.
public typealias ComposerQuote = OmnigentCoreFFI.ReplyQuote
nonisolated extension ApprovalRisk: @retroactive Comparable, @retroactive CaseIterable {
  /// All risk levels from safest to most permissive.
  public static let allCases: [ApprovalRisk] = [
    .readOnly, .ask, .autoEdit, .autoApprove, .fullAccess,
  ]
  /// Orders lower risk levels first.
  public static func < (lhs: Self, rhs: Self) -> Bool { lhs.metadata.rank < rhs.metadata.rank }
  /// Shield-family SF Symbol.
  public var systemImage: String { metadata.symbol }
  private var metadata: (rank: Int, symbol: String) {
    switch self {
    case .readOnly: (0, "lock.shield")
    case .ask: (1, "shield")
    case .autoEdit: (2, "shield.lefthalf.filled")
    case .autoApprove: (3, "checkmark.shield")
    case .fullAccess: (4, "shield.slash")
    }
  }
}
nonisolated extension ApprovalModeOption: @retroactive Identifiable {
  /// Wire value identifier.
  public var id: String {
    get { value }
    set { value = newValue }
  }
  /// Clear display title.
  public var label: String { title }
  /// Description shown in menus and HUD.
  public var detail: String? { description.nilIfEmpty }
  /// Harness-native mode name.
  public var harnessLabel: String? { harnessTitle.nilIfEmpty }
  var isSwitchable: Bool {
    get { switchable }
    set { switchable = newValue }
  }
  /// Creates an approval mode option using UI labels.
  public init(
    id: String, label: String, detail: String? = nil, harnessLabel: String? = nil,
    risk: ApprovalRisk = .ask, isSwitchable: Bool = true
  ) {
    self.init(
      value: id, title: label, harnessTitle: harnessLabel ?? "", description: detail ?? "",
      risk: risk, switchable: isSwitchable)
  }
}
/// Approval-mode chip state for a harness.
nonisolated public struct ApprovalModes: Hashable, Sendable {
  /// Menu section title.
  public var title: String
  /// Modes in harness order.
  public var options: [ApprovalModeOption]
  /// Selected mode id, or `nil` when unreported.
  public var selectedID: String?
  /// Creates approval modes state.
  public init(title: String = "Approvals", options: [ApprovalModeOption], selectedID: String?) {
    (self.title, self.options, self.selectedID) = (title, options, selectedID)
  }
  /// Currently selected mode.
  public var selected: ApprovalModeOption? { options.first { $0.id == selectedID } }
  /// Next switchable mode wrapping around for Shift-Tab, or `nil` when locked.
  public var next: ApprovalModeOption? {
    guard let current = selected, current.isSwitchable else { return nil }
    let switchable = options.filter(\.isSwitchable)
    guard let index = switchable.firstIndex(where: { $0.id == current.id }) else { return nil }
    let next = switchable[(index + 1) % switchable.count]
    return next.id == current.id ? nil : next
  }
}
/// Context tray displayed above the composer card.
nonisolated public struct ComposerTray: Hashable, Sendable {
  /// Working directory label.
  public var directory: String?
  /// Git branch label.
  public var branch: String?
  /// Linked pull request label.
  public var pullRequest: String?
  /// Highest-priority linked PR status.
  public var pullRequestStatus: PullRequestSummary.Status?
  /// Linked PRs ordered by urgency for hover preview.
  public var pullRequestPreview: [PullRequestSummary] = []
  /// Context window fill fraction in `0...1`.
  public var contextFraction: Double?
  /// Context token usage counts for tooltips.
  public var contextTokens: ContextTokens?
  /// Background tasks, sub-agents, and goal indicators.
  public var indicators = ComposerTaskIndicators()
  /// Creates composer tray state.
  public init(
    directory: String? = nil, branch: String? = nil, pullRequest: String? = nil,
    contextFraction: Double? = nil
  ) {
    (self.directory, self.branch, self.pullRequest) = (directory, branch, pullRequest)
    self.contextFraction = contextFraction
  }
}
nonisolated extension SlashCommand: @retroactive Identifiable {
  /// Typed command string (e.g. `/compact`).
  public var id: String { prefix + name }
}
/// Stream connection notice displayed under the composer when not live.
nonisolated public struct ComposerConnectionNotice: Hashable, Sendable {
  /// Human-readable connection status message.
  public var message: String
  /// Whether recovery stopped and requires user reconnection.
  public var isFailure: Bool
  /// Whether the app is offline displaying cached data.
  public var isOffline: Bool
  /// Creates a connection notice.
  public init(message: String, isFailure: Bool = false, isOffline: Bool = false) {
    (self.message, self.isFailure, self.isOffline) = (message, isFailure, isOffline)
  }
}
/// Target draft receiving pasted files in a Mac editor.
public struct ComposerPasteTarget {
  let owner: ObjectIdentifier
  let stage: @MainActor (String, String?, Data, Bool) -> String?
  /// Creates a paste target bound to `owner`.
  public init(
    owner: AnyObject, stage: @escaping @MainActor (String, String?, Data, Bool) -> String?
  ) {
    self.owner = ObjectIdentifier(owner)
    self.stage = stage
  }
}
/// Secondary composer actions; `nil` hides the corresponding control.
public struct ComposerExtraActions {
  /// Open the whole-session fork sheet for a read-only viewer.
  public var forkToContinue: (@MainActor () -> Void)?
  /// Target for file pastes inside the focused editor.
  public var pasteTarget: ComposerPasteTarget?
  /// Synchronously stage a large clipboard text paste.
  public var stagePastedText: (@MainActor (String, Data) -> Bool)?
  /// Evaluate live shell-command hint for the current draft text.
  public var shellHint: (@MainActor (String) -> ComposerShellHint?)?
  /// Choose a host.
  public var selectHost: (@MainActor (ComposerHost) -> Void)?
  /// Connect a new host.
  public var connectHost: (@MainActor () -> Void)?
  /// Choose an approval mode.
  public var selectApprovalMode: (@MainActor (ApprovalModeOption) -> Void)?
  /// Start a side chat.
  public var newSideChat: (@MainActor () -> Void)?
  /// Open the session goal sheet.
  public var setGoal: (@MainActor () -> Void)?
  /// Source for running a workflow from the Add menu.
  public var runWorkflow: WorkflowRunSource?
  /// Toggle plan mode.
  public var togglePlan: (@MainActor () -> Void)?
  /// Whether plan mode is active.
  public var isPlanOn: Bool
  /// Edit a queued message's text.
  public var editQueued: (@MainActor (QueuedMessage, String) -> Void)?
  /// Send a queued message immediately.
  public var sendQueuedNow: (@MainActor (QueuedMessage) -> Void)?
  /// Start an input already held by the native harness queue.
  public var startHarnessQueue: (@MainActor (String) -> Void)?
  /// Remove a queued message.
  public var removeQueued: (@MainActor (QueuedMessage) -> Void)?
  /// Reorder queued messages.
  public var moveQueued: (@MainActor (IndexSet, Int) -> Void)?
  /// Recall the previous prompt into an empty field.
  public var recallPrevious: (@MainActor () -> String?)?
  /// Queue the draft instead of steering mid-turn.
  public var queueDraft: (@MainActor () -> Void)?
  /// Submit the draft directly to a native harness timing mode.
  public var submitToHarness: (@MainActor (ComposerSendIntent) -> Bool)?
  /// Restore failed unsent messages back into the field.
  public var restoreUnsent: (@MainActor () -> Void)?
  /// Reconnect the session stream.
  public var reconnect: (@MainActor () -> Void)?
  /// Dismiss the local command notice banner.
  public var dismissCommandNotice: (@MainActor () -> Void)?
  /// Open Create custom agent flow.
  public var createAgent: (@MainActor () -> Void)?
  /// Open Import agent bundle flow.
  public var importAgentBundle: (@MainActor () -> Void)?
  /// Tray indicator callbacks.
  public var indicators = ComposerIndicatorActions()
  /// Prompt recall and queue shortcut callbacks.
  public var history = ComposerHistoryActions()
  /// Attach a workspace path from `@` completion as a chip.
  public var attachMention: (@MainActor (String) -> Void)?
  /// Remove an attached mention chip.
  public var removeMention: (@MainActor (String) -> Void)?
  /// Undo-aware mention removal callback.
  public private(set) var removeMentionWithUndo: (@MainActor (String, UndoManager?) -> Void)?
  /// Open an attached local review comment by id.
  public var openReviewComment: (@MainActor (String) -> Void)?
  /// Delete an attached local review comment by id.
  public var deleteReviewComment: (@MainActor (String) -> Void)?
  /// Actions for draft quote blocks.
  public var quotes = ComposerQuoteActions()
  /// Retry or remove pending design requests.
  public var designRequests: DesignRequestActions?
  /// Toggle Smart Routing on or off.
  public var setSmartRouting: (@MainActor (Bool) -> Void)?
  /// Reconnect sheet and liveness actions.
  public var liveness = SessionLivenessActions()
  /// `/mcp` panel actions.
  public var mcp = McpServersPanelActions()
  /// Close the `/btw` quick answer overlay.
  public var dismissQuickAnswer: (@MainActor () -> Void)?
  /// Confirm replacing the current draft with an edited sent message.
  public var replaceDraftWithEdit: (@MainActor () -> Void)?
  /// Keep the current draft and cancel editing the sent message.
  public var keepDraftOverEdit: (@MainActor () -> Void)?
  /// Installs chip removal for programmatic commands and undoable editor edits.
  public mutating func setMentionRemoval(
    _ remove: @escaping @MainActor (String, UndoManager?) -> Void
  ) {
    removeMention = { remove($0, nil) }
    removeMentionWithUndo = remove
  }
  /// Creates secondary composer actions.
  public init(
    selectHost: (@MainActor (ComposerHost) -> Void)? = nil,
    connectHost: (@MainActor () -> Void)? = nil,
    selectApprovalMode: (@MainActor (ApprovalModeOption) -> Void)? = nil,
    newSideChat: (@MainActor () -> Void)? = nil, setGoal: (@MainActor () -> Void)? = nil,
    togglePlan: (@MainActor () -> Void)? = nil, isPlanOn: Bool = false,
    editQueued: (@MainActor (QueuedMessage, String) -> Void)? = nil,
    sendQueuedNow: (@MainActor (QueuedMessage) -> Void)? = nil,
    removeQueued: (@MainActor (QueuedMessage) -> Void)? = nil,
    moveQueued: (@MainActor (IndexSet, Int) -> Void)? = nil,
    recallPrevious: (@MainActor () -> String?)? = nil, queueDraft: (@MainActor () -> Void)? = nil,
    reconnect: (@MainActor () -> Void)? = nil,
    dismissCommandNotice: (@MainActor () -> Void)? = nil,
    createAgent: (@MainActor () -> Void)? = nil, importAgentBundle: (@MainActor () -> Void)? = nil
  ) {
    (self.selectHost, self.connectHost) = (selectHost, connectHost)
    (self.selectApprovalMode, self.newSideChat) = (selectApprovalMode, newSideChat)
    (self.setGoal, self.togglePlan, self.isPlanOn) = (setGoal, togglePlan, isPlanOn)
    (self.editQueued, self.sendQueuedNow) = (editQueued, sendQueuedNow)
    (self.removeQueued, self.moveQueued) = (removeQueued, moveQueued)
    (self.recallPrevious, self.queueDraft) = (recallPrevious, queueDraft)
    (self.reconnect, self.dismissCommandNotice) = (reconnect, dismissCommandNotice)
    (self.createAgent, self.importAgentBundle) = (createAgent, importAgentBundle)
  }
}
/// Tokens used in context and total context window size.
nonisolated public struct ContextTokens: Hashable, Sendable {
  /// Tokens currently in context.
  public var used: Int
  /// Context window size.
  public var window: Int
  /// Creates token counts.
  public init(used: Int, window: Int) { (self.used, self.window) = (used, window) }
}

// MARK: - ComposerIndicators
/// Session goal displayed in the composer tray pill and goal sheet.
nonisolated public struct ComposerGoal: Hashable, Sendable {
  /// Goal objective text.
  public var objective: String
  /// Harness status string.
  public var status: String
  /// Formatted usage summary.
  public var usage: String
  /// Optional token budget cap.
  public var tokenBudget: UInt64?
  /// Whether the goal can be paused now.
  public var canPause: Bool
  /// Whether the goal can be resumed now.
  public var canResume: Bool
  /// Creates a composer goal.
  public init(
    objective: String, status: String, usage: String = "", tokenBudget: UInt64? = nil,
    canPause: Bool = false, canResume: Bool = false
  ) {
    (self.objective, self.status, self.usage) = (objective, status, usage)
    (self.tokenBudget, self.canPause, self.canResume) = (tokenBudget, canPause, canResume)
  }
  /// Display label for ``status``.
  public var statusLabel: String {
    switch status {
    case "budgetLimited": "Budget limited"
    case "usageLimited": "Usage limited"
    default: status.prefix(1).uppercased() + status.dropFirst()
    }
  }
  /// SF Symbol reflecting goal state.
  public var symbol: String {
    switch status {
    case "complete", "completed": "checkmark.circle"
    case "paused": "pause.circle"
    case "blocked", "budgetLimited", "usageLimited": "exclamationmark.circle"
    default: "target"
    }
  }
  /// Full status and objective string.
  public var detail: String { "Goal (\(statusLabel)): \(objective)" }
  /// Formats token and duration usage for display.
  public static func usage(tokensUsed: UInt64, tokenBudget: UInt64?, seconds: UInt64) -> String {
    let used = tokensUsed.formatted()
    let tokens = tokenBudget.map { "\(used) / \($0.formatted()) tokens" } ?? "\(used) tokens"
    let minutes = seconds / 60
    return minutes > 0 ? "\(tokens) \u{00B7} \(minutes.formatted()) min" : tokens
  }
}
/// One running background task listed in the composer tray.
nonisolated public struct ComposerBackgroundTask: Hashable, Sendable, Identifiable {
  /// Stable identifier.
  public var id: String
  /// Task description or command.
  public var title: String
  /// Command string when ``title`` holds a description.
  public var command: String?
  /// Creates a background task row.
  public init(id: String, title: String, command: String? = nil) {
    (self.id, self.title, self.command) = (id, title, command)
  }
}
/// Background tasks, active sub-agents, and goal shown in the composer tray.
nonisolated public struct ComposerTaskIndicators: Hashable, Sendable {
  /// Count of running background tasks.
  public var backgroundTasks: Int
  /// Named running background tasks.
  public var backgroundTaskList: [ComposerBackgroundTask]
  /// Note when some background tasks lack details.
  public var backgroundTaskNote: String?
  /// Active sub-agents tallied in the indicator.
  public var subagents: [SubagentChild]
  /// Active session goal, if any.
  public var goal: ComposerGoal?
  /// Whether the agent's own turn is currently running.
  public var agentWorking = false
  /// Creates task indicators.
  public init(
    backgroundTasks: Int = 0, backgroundTaskList: [ComposerBackgroundTask] = [],
    backgroundTaskNote: String? = nil, subagents: [SubagentChild] = [], goal: ComposerGoal? = nil
  ) {
    (self.backgroundTasks, self.backgroundTaskList) = (backgroundTasks, backgroundTaskList)
    (self.backgroundTaskNote, self.subagents, self.goal) = (backgroundTaskNote, subagents, goal)
  }
  /// Whether there is nothing to show.
  public var isEmpty: Bool { backgroundTasks <= 0 && subagents.isEmpty && goal == nil }
  var subagentSummary: String {
    let count = { (statuses: Set<AgentTreeActivity>) in
      subagents.count { statuses.contains($0.status) }
    }
    let errors = count([.failed])
    let parts = [
      (count([.launching, .working]), "active"), (count([.needsYou]), "awaiting input"),
      (count([.disconnected]), "disconnected"),
      (errors, errors == 1 ? "needs attention" : "need attention"),
    ].filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }
    let total = "\(subagents.count) sub-agent\(subagents.count == 1 ? "" : "s")"
    return parts.isEmpty ? total : "\(total): \(parts.joined(separator: ", "))"
  }
  var subagentAlert: AgentTreeActivity? {
    if subagents.contains(where: { $0.status == .failed }) { return .failed }
    if subagents.contains(where: { $0.status == .needsYou }) { return .needsYou }
    return nil
  }
}
/// Actions for composer tray indicators.
public struct ComposerIndicatorActions {
  /// Show the Pull Requests tab.
  public var openPullRequests: (@MainActor () -> Void)?
  /// Show one linked pull request by URL.
  public var openPullRequest: (@MainActor (String) -> Void)?
  /// Open a sub-agent's chat by session id.
  public var openSubagent: (@MainActor (String) -> Void)?
  /// Open the session goal sheet.
  public var openGoal: (@MainActor () -> Void)?
  /// Creates tray indicator actions.
  public init(
    openPullRequests: (@MainActor () -> Void)? = nil,
    openPullRequest: (@MainActor (String) -> Void)? = nil,
    openSubagent: (@MainActor (String) -> Void)? = nil, openGoal: (@MainActor () -> Void)? = nil
  ) {
    (self.openPullRequests, self.openPullRequest) = (openPullRequests, openPullRequest)
    (self.openSubagent, self.openGoal) = (openSubagent, openGoal)
  }
}

// MARK: - ComposerQueue
/// Message queued while the agent works, along with attached files and mentions.
nonisolated public struct QueuedMessage: Hashable, Sendable, Identifiable {
  /// Queue delivery state.
  public enum State: Hashable, Sendable {
    case queued
    case sending
    case waitingForHost
    case failed(message: String)
  }
  /// File attached to a queued message.
  public struct File: Hashable, Sendable {
    /// File name.
    public var name: String
    /// Whether this file is an image.
    public var isImage: Bool
    /// Creates a queued file entry.
    public init(name: String, isImage: Bool = false) {
      (self.name, self.isImage) = (name, isImage)
    }
  }
  /// Stable message identifier.
  public var id: String
  /// Queued text content.
  public var text: String
  /// Delivery state.
  public var state: State
  /// Attached files.
  public var files: [File] = []
  /// Attached workspace path mentions.
  public var mentions: [String] = []
  /// Creates a queued message.
  public init(
    id: String, text: String, state: State = .queued, files: [File] = [], mentions: [String] = []
  ) {
    (self.id, self.text, self.state, self.files) = (id, text, state, files)
    self.mentions = mentions
  }
}
/// Actions for draft quote blocks.
public struct ComposerQuoteActions {
  /// Remove quote at `index`.
  public var remove: (@MainActor (Int) -> Void)?
  /// Edit lead text before quote at `index`.
  public var editLead: (@MainActor (Int, String) -> Void)?
  /// Creates quote actions.
  public init(
    remove: (@MainActor (Int) -> Void)? = nil, editLead: (@MainActor (Int, String) -> Void)? = nil
  ) { (self.remove, self.editLead) = (remove, editLead) }
}
/// Prompt already held in the native harness queue.
nonisolated public struct HarnessQueuedPrompt: Hashable, Sendable, Identifiable {
  /// Host identifier for this input.
  public let id: String
  /// Prompt or attachment preview shown in the composer.
  public let text: String
  /// Host token for starting this input, when available.
  public let action: String?
  /// Whether queue membership is confirmed.
  public let isQueued: Bool
  /// Creates a harness-queued prompt row.
  public init(id: String, text: String, action: String?, isQueued: Bool = true) {
    (self.id, self.text, self.action, self.isQueued) = (id, text, action, isQueued)
  }
}
/// Action starting a pending harness prompt without re-sending its text.
@MainActor
public struct PendingSubmission {
  private let startsAll: Bool
  /// Whether the harness can accept this request now.
  public let isEnabled: Bool
  /// Reason a confirmed receipt cannot start yet.
  public let unavailableReason: String?
  /// Revalidate the receipt and ask the harness to start it.
  public let submit: @MainActor () -> Void
  /// Creates a pending submission action.
  public init(
    startsAll: Bool = false, isEnabled: Bool = true, unavailableReason: String? = nil,
    submit: @escaping @MainActor () -> Void
  ) {
    (self.startsAll, self.unavailableReason) = (startsAll, unavailableReason)
    self.isEnabled = isEnabled && unavailableReason == nil
    self.submit = submit
  }
  func title(locale: Locale) -> String { Self.title(startsAll: startsAll, locale: locale) }
  static func title(startsAll: Bool, locale: Locale) -> String {
    startsAll
      ? String(localized: "Submit all now", locale: locale)
      : String(localized: "Submit now", locale: locale)
  }
}

// MARK: - DesignRequestRow
/// Pending Browser design tool request displayed above the composer field.
nonisolated public struct DesignRequestRow: Hashable, Sendable, Identifiable {
  /// Design tool that created the request.
  public enum Tool: Hashable, Sendable {
    case annotate
    case draw
    /// Toolbar SF Symbol for the tool.
    public var systemImage: String {
      self == .annotate ? "cursorarrow.click.2" : "pencil.and.scribble"
    }
  }
  /// Delivery status of the design request.
  public enum State: Hashable, Sendable {
    case waiting
    case sending
    case slow
    case failed(String, canRetry: Bool)
  }
  /// Unique identifier.
  public var id: UUID
  /// Source design tool.
  public var tool: Tool
  /// Single-line label.
  public var label: String
  /// Current delivery state.
  public var state: State
  /// Creates a design request row.
  public init(id: UUID, tool: Tool, label: String, state: State) {
    (self.id, self.tool, self.label, self.state) = (id, tool, label, state)
  }
}
/// Actions for composer design request rows.
public struct DesignRequestActions {
  /// Retry sending a failed request.
  public var retry: @MainActor (UUID) -> Void
  /// Remove an unsent request.
  public var remove: @MainActor (UUID) -> Void
  /// Creates design request actions.
  public init(
    retry: @escaping @MainActor (UUID) -> Void, remove: @escaping @MainActor (UUID) -> Void
  ) { (self.retry, self.remove) = (retry, remove) }
}
