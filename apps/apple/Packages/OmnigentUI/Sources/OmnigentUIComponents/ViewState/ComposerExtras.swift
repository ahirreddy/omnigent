public import Foundation
public import OmnigentCoreFFI

/// What the composer is for.
nonisolated public enum ComposerPurpose: Hashable, Sendable {
  /// Sending to an existing session.
  case session
  /// Starting a new session: Send reads "Start session".
  case start
}

/// How much an approval mode lets the agent do without asking, lowest first (the core's
/// `ApprovalRisk`).
public typealias ApprovalRisk = OmnigentCoreFFI.ApprovalRisk

nonisolated extension ApprovalRisk: @retroactive Comparable, @retroactive CaseIterable {
  /// All risk levels from safest to most permissive.
  public static let allCases: [ApprovalRisk] = [
    .readOnly, .ask, .autoEdit, .autoApprove, .fullAccess,
  ]

  private var rank: Int {
    switch self {
    case .readOnly: 0
    case .ask: 1
    case .autoEdit: 2
    case .autoApprove: 3
    case .fullAccess: 4
    }
  }

  /// Lower risk first.
  public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rank < rhs.rank }

  /// A shield-family symbol.
  public var systemImage: String {
    switch self {
    case .readOnly: "lock.shield"
    case .ask: "shield"
    case .autoEdit: "shield.lefthalf.filled"
    case .autoApprove: "checkmark.shield"
    case .fullAccess: "shield.slash"
    }
  }
}

/// One approval mode the harness offers (the core's `ApprovalModeOption`).
public typealias ApprovalModeOption = OmnigentCoreFFI.ApprovalModeOption

nonisolated extension ApprovalModeOption: @retroactive Identifiable {
  /// The wire value.
  public var id: String {
    get { value }
    set { value = newValue }
  }

  /// The clear name, for example "Ask first", "Auto-edit", "Full access".
  public var label: String {
    get { title }
    set { title = newValue }
  }

  /// What it allows, for the menu and the ⇧Tab HUD.
  public var detail: String? {
    get { description.isEmpty ? nil : description }
    set { description = newValue ?? "" }
  }

  /// The harness's own name, for example Codex's "Approve for me".
  public var harnessLabel: String? {
    get { harnessTitle.isEmpty ? nil : harnessTitle }
    set { harnessTitle = newValue ?? "" }
  }

  /// A running session can be switched into it; launch-only modes are shown, never offered.
  public var isSwitchable: Bool {
    get { switchable }
    set { switchable = newValue }
  }

  /// Creates a mode from UI labels.
  public init(
    id: String, label: String, detail: String? = nil, harnessLabel: String? = nil,
    risk: ApprovalRisk = .ask, isSwitchable: Bool = true
  ) {
    self.init(
      value: id, title: label, harnessTitle: harnessLabel ?? "", description: detail ?? "",
      risk: risk, switchable: isSwitchable)
  }
}

/// The approval-mode chip: the harness's modes and the current one. Separate from sandbox
/// scope and from the model.
nonisolated public struct ApprovalModes: Hashable, Sendable {
  /// The menu header, for example "Codex approvals".
  public var title: String
  /// Modes, in the harness's order.
  public var options: [ApprovalModeOption]
  /// The selected mode id; `nil` when the session has not reported one.
  public var selectedID: String?

  /// Creates the chip state.
  /// - Parameters:
  ///   - title: Menu header.
  ///   - options: Modes.
  ///   - selectedID: Selected mode.
  public init(title: String = "Approvals", options: [ApprovalModeOption], selectedID: String?) {
    self.title = title
    self.options = options
    self.selectedID = selectedID
  }

  /// The selected mode.
  public var selected: ApprovalModeOption? { options.first { $0.id == selectedID } }

  /// The switchable mode after the selected one, wrapping (⇧Tab). `nil` when the current mode
  /// is unknown or launch-only: leaving it stays a menu choice (the core's rule).
  public var next: ApprovalModeOption? {
    guard let current = selected, current.isSwitchable else { return nil }
    let switchable = options.filter(\.isSwitchable)
    guard let index = switchable.firstIndex(where: { $0.id == current.id }) else { return nil }
    let next = switchable[(index + 1) % switchable.count]
    return next.id == current.id ? nil : next
  }
}

/// The context tray above the composer card.
nonisolated public struct ComposerTray: Hashable, Sendable {
  /// The working directory label.
  public var directory: String?
  /// The branch in a session.
  public var branch: String?
  /// A linked pull request label, for example "#1234".
  public var pullRequest: String?
  /// The status the chip's icon shows: the linked PR that most needs the user.
  public var pullRequestStatus: PullRequestSummary.Status?
  /// The linked PRs for the chip's hover preview, the ones that need the user first.
  public var pullRequestPreview: [PullRequestSummary] = []
  /// Context window used, 0 to 1.
  public var contextFraction: Double?
  /// The tokens in context and the window's size, for the context ring's tooltip.
  public var contextTokens: ContextTokens?
  /// Background tasks, sub-agents and the goal.
  public var indicators = ComposerTaskIndicators()

  /// Creates a tray.
  /// - Parameters:
  ///   - directory: Directory.
  ///   - branch: Branch.
  ///   - pullRequest: PR label.
  ///   - contextFraction: Context use.
  public init(
    directory: String? = nil, branch: String? = nil, pullRequest: String? = nil,
    contextFraction: Double? = nil
  ) {
    self.directory = directory
    self.branch = branch
    self.pullRequest = pullRequest
    self.contextFraction = contextFraction
  }
}

/// A command or skill for the `/` menu (the core's `SlashCommand`).
public typealias SlashCommand = OmnigentCoreFFI.SlashCommand

nonisolated extension SlashCommand: @retroactive Identifiable {
  /// The typed form, for example `/compact`.
  public var id: String { prefix + name }

  /// Creates a `/` command or skill.
  public init(name: String, description: String = "", isSkill: Bool = false) {
    self.init(name: name, prefix: "/", description: description, isSkill: isSkill)
  }

  /// Creates a command or skill with an explicit prefix and empty description.
  public init(name: String, prefix: String, isSkill: Bool = false) {
    self.init(name: name, prefix: prefix, description: "", isSkill: isSkill)
  }

  /// Creates a command with an explicit prefix and description.
  public init(name: String, prefix: String, description: String) {
    self.init(name: name, prefix: prefix, description: description, isSkill: false)
  }
}

/// The session's live connection, shown under the composer when it is not live.
nonisolated public struct ComposerConnectionNotice: Hashable, Sendable {
  /// What is wrong, for example "Reconnecting in 4s: network lost".
  public var message: String
  /// The connection failed or stopped, rather than recovering by itself.
  public var isFailure: Bool
  /// The server cannot be reached and the session shows what this device saved: a quiet line.
  public var isOffline: Bool

  /// Creates a notice.
  /// - Parameters:
  ///   - message: The line.
  ///   - isFailure: Failed rather than recovering.
  ///   - isOffline: Offline, showing saved messages.
  public init(message: String, isFailure: Bool = false, isOffline: Bool = false) {
    self.message = message
    self.isFailure = isFailure
    self.isOffline = isOffline
  }
}

/// The draft that owns files pasted into a live Mac editor.
public struct ComposerPasteTarget {
  let owner: ObjectIdentifier
  let stage: @MainActor (String, String?, Data, Bool) -> String?

  /// Stages the final filename and returns its tray item ID. A refused text paste falls back to typing.
  public init(
    owner: AnyObject, stage: @escaping @MainActor (String, String?, Data, Bool) -> String?
  ) {
    self.owner = ObjectIdentifier(owner)
    self.stage = stage
  }
}

/// Composer actions beyond send and stop. `nil` hides the control.
public struct ComposerExtraActions {
  /// Opens the ordinary whole-session fork sheet for a read-only viewer.
  public var forkToContinue: (@MainActor () -> Void)?
  /// When present, pasting in the focused editor also inserts references to its staged files.
  public var pasteTarget: ComposerPasteTarget?
  /// Stages a large clipboard paste synchronously. A refusal leaves the normal text paste active.
  public var stagePastedText: (@MainActor (String, Data) -> Bool)?
  /// Whether the field's text runs as a shell command, and why its send is refused; asked as
  /// the composer draws, so typing redraws the composer alone. Overrides
  /// ``ComposerViewState/shellHint``.
  public var shellHint: (@MainActor (String) -> ComposerShellHint?)?
  /// Choose a host.
  public var selectHost: (@MainActor (ComposerHost) -> Void)?
  /// Connect a new host.
  public var connectHost: (@MainActor () -> Void)?
  /// Choose an approval mode.
  public var selectApprovalMode: (@MainActor (ApprovalModeOption) -> Void)?
  /// Start a side chat (Add menu).
  public var newSideChat: (@MainActor () -> Void)?
  /// Set a goal (Add menu).
  public var setGoal: (@MainActor () -> Void)?
  /// Run a workflow, where the agent has the workflow skill and the server workflows.
  public var runWorkflow: WorkflowRunSource?
  /// Toggle plan mode (Add menu); the current value.
  public var togglePlan: (@MainActor () -> Void)?
  /// Plan mode is on.
  public var isPlanOn: Bool
  /// Edit a queued message.
  public var editQueued: (@MainActor (QueuedMessage, String) -> Void)?
  /// Send a queued message now.
  public var sendQueuedNow: (@MainActor (QueuedMessage) -> Void)?
  /// Start input that has already reached the harness.
  public var startHarnessQueue: (@MainActor (String) -> Void)?
  /// Remove a queued message.
  public var removeQueued: (@MainActor (QueuedMessage) -> Void)?
  /// Reorder queued messages.
  public var moveQueued: (@MainActor (IndexSet, Int) -> Void)?
  /// Recall the previous prompt into an empty field (Up arrow).
  public var recallPrevious: (@MainActor () -> String?)?
  /// Queue the draft to send after the current turn, instead of steering it in now.
  public var queueDraft: (@MainActor () -> Void)?
  /// Transfers the draft to a supported harness timing mode; false leaves it with the composer.
  public var submitToHarness: (@MainActor (ComposerSendIntent) -> Bool)?
  /// Put the messages that were not sent back in the field, after what was typed since.
  public var restoreUnsent: (@MainActor () -> Void)?
  /// Reconnect the session's stream (the connection notice's button).
  public var reconnect: (@MainActor () -> Void)?
  /// Dismiss the output of a local command (`/help`, usage).
  public var dismissCommandNotice: (@MainActor () -> Void)?
  /// "Create custom agent…" under the agent picker's custom agents (a new session only).
  public var createAgent: (@MainActor () -> Void)?
  /// "Import bundle…" under the agent picker's custom agents (a new session only).
  public var importAgentBundle: (@MainActor () -> Void)?
  /// The tray's pull request, sub-agent and goal indicators.
  public var indicators = ComposerIndicatorActions()
  /// Prompt history, the queue's last message, and sending the whole queue.
  public var history = ComposerHistoryActions()
  /// Tag a workspace path picked from the `@` menu as a chip; `nil` inserts `@path` as text.
  public var attachMention: (@MainActor (String) -> Void)?
  /// Untag a path (its chip's remove button).
  public var removeMention: (@MainActor (String) -> Void)?
  /// Installs chip removal for programmatic commands and undoable user edits.
  public mutating func setMentionRemoval(
    _ remove: @escaping @MainActor (String, UndoManager?) -> Void
  ) {
    removeMention = { remove($0, nil) }
    removeMentionWithUndo = remove
  }

  /// Removes a file mention and registers its restoration in this editor's Undo history.
  public private(set) var removeMentionWithUndo: (@MainActor (String, UndoManager?) -> Void)?
  /// Opens an attached local review comment in the pull request's Changes tab, by id.
  public var openReviewComment: (@MainActor (String) -> Void)?
  /// Deletes an attached local review comment, by id.
  public var deleteReviewComment: (@MainActor (String) -> Void)?
  /// Remove a quote or edit the text typed before it.
  public var quotes = ComposerQuoteActions()
  /// Retry or remove a design tool request that wasn't sent.
  public var designRequests: DesignRequestActions?
  /// Turn Smart Routing on or off (the model picker's toggle).
  public var setSmartRouting: (@MainActor (Bool) -> Void)?
  /// The reconnect sheet's Check Again and Fork.
  public var liveness = SessionLivenessActions()
  /// The `/mcp` panel's reads and buttons.
  public var mcp = McpServersPanelActions()
  /// Close the `/btw` answer.
  public var dismissQuickAnswer: (@MainActor () -> Void)?
  /// "Replace draft" in Edit and resend's prompt.
  public var replaceDraftWithEdit: (@MainActor () -> Void)?
  /// "Keep draft" in Edit and resend's prompt.
  public var keepDraftOverEdit: (@MainActor () -> Void)?

  /// Creates actions.
  /// - Parameters:
  ///   - selectHost: Choose a host.
  ///   - connectHost: Connect a host.
  ///   - selectApprovalMode: Choose a mode.
  ///   - newSideChat: Side chat.
  ///   - setGoal: Goal.
  ///   - togglePlan: Plan mode.
  ///   - isPlanOn: Plan mode on.
  ///   - editQueued: Edit queued.
  ///   - sendQueuedNow: Send now.
  ///   - removeQueued: Remove.
  ///   - moveQueued: Reorder.
  ///   - recallPrevious: Up-arrow recall.
  ///   - queueDraft: Queue the draft after this turn.
  ///   - reconnect: Reconnect the stream.
  ///   - dismissCommandNotice: Dismiss a command's output.
  ///   - createAgent: Create a custom agent.
  ///   - importAgentBundle: Import an agent bundle.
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
    recallPrevious: (@MainActor () -> String?)? = nil,
    queueDraft: (@MainActor () -> Void)? = nil,
    reconnect: (@MainActor () -> Void)? = nil,
    dismissCommandNotice: (@MainActor () -> Void)? = nil,
    createAgent: (@MainActor () -> Void)? = nil,
    importAgentBundle: (@MainActor () -> Void)? = nil
  ) {
    self.selectHost = selectHost
    self.connectHost = connectHost
    self.selectApprovalMode = selectApprovalMode
    self.newSideChat = newSideChat
    self.setGoal = setGoal
    self.togglePlan = togglePlan
    self.isPlanOn = isPlanOn
    self.editQueued = editQueued
    self.sendQueuedNow = sendQueuedNow
    self.removeQueued = removeQueued
    self.moveQueued = moveQueued
    self.recallPrevious = recallPrevious
    self.queueDraft = queueDraft
    self.reconnect = reconnect
    self.dismissCommandNotice = dismissCommandNotice
    self.createAgent = createAgent
    self.importAgentBundle = importAgentBundle
  }
}

/// The tokens in a session's context and its context window.
nonisolated public struct ContextTokens: Hashable, Sendable {
  /// Tokens in context.
  public var used: Int
  /// The window's size.
  public var window: Int

  /// Creates counts.
  /// - Parameters:
  ///   - used: Tokens in context.
  ///   - window: Window size.
  public init(used: Int, window: Int) {
    self.used = used
    self.window = window
  }
}

// MARK: - ComposerIndicators

/// The session's goal, as the composer tray's pill and the goal sheet show it.
nonisolated public struct ComposerGoal: Hashable, Sendable {
  /// What the agent works toward.
  public var objective: String
  /// The harness's status word, for example `active` or `budgetLimited`.
  public var status: String
  /// "1,200 / 40,000 tokens · 3 min".
  public var usage: String
  /// The token cap, when set.
  public var tokenBudget: UInt64?
  /// It can be paused now.
  public var canPause: Bool
  /// It can be resumed now.
  public var canResume: Bool

  /// Creates a goal.
  /// - Parameters:
  ///   - objective: Objective.
  ///   - status: Status word.
  ///   - usage: Usage line.
  ///   - tokenBudget: Token cap.
  ///   - canPause: Pausable.
  ///   - canResume: Resumable.
  public init(
    objective: String, status: String, usage: String = "", tokenBudget: UInt64? = nil,
    canPause: Bool = false, canResume: Bool = false
  ) {
    self.objective = objective
    self.status = status
    self.usage = usage
    self.tokenBudget = tokenBudget
    self.canPause = canPause
    self.canResume = canResume
  }

  /// The current status in the sidebar, composer and goal sheet.
  public var statusLabel: String {
    switch status {
    case "budgetLimited": "Budget limited"
    case "usageLimited": "Usage limited"
    default: status.prefix(1).uppercased() + status.dropFirst()
    }
  }

  /// The goal mark also distinguishes completed and paused goals without color.
  public var symbol: String {
    switch status {
    case "complete", "completed": "checkmark.circle"
    case "paused": "pause.circle"
    case "blocked", "budgetLimited", "usageLimited": "exclamationmark.circle"
    default: "target"
    }
  }

  /// Status and objective, including when the sidebar truncates the objective.
  public var detail: String { "Goal (\(statusLabel)): \(objective)" }

  /// "1,200 / 40,000 tokens · 3 min" (web `formatGoalUsage`).
  /// - Parameters:
  ///   - tokensUsed: Tokens spent.
  ///   - tokenBudget: The cap.
  ///   - seconds: Time spent.
  /// - Returns: The line.
  public static func usage(tokensUsed: UInt64, tokenBudget: UInt64?, seconds: UInt64) -> String {
    let used = tokensUsed.formatted()
    let tokens =
      tokenBudget.map { "\(used) / \($0.formatted()) tokens" } ?? "\(used) tokens"
    let minutes = seconds / 60
    return minutes > 0 ? "\(tokens) \u{00B7} \(minutes.formatted()) min" : tokens
  }
}

/// One running background shell, as the background-task list names it.
nonisolated public struct ComposerBackgroundTask: Hashable, Sendable, Identifiable {
  /// Stable id.
  public var id: String
  /// Its description, or its command.
  public var title: String
  /// Its command, when the title is its description.
  public var command: String?

  /// Creates a task.
  /// - Parameters:
  ///   - id: Id.
  ///   - title: Description or command.
  ///   - command: Command under a description.
  public init(id: String, title: String, command: String? = nil) {
    self.id = id
    self.title = title
    self.command = command
  }
}

/// The composer tray's task indicators (web `composer-task-indicators`): background tasks,
/// sub-agents still in play, and the goal.
nonisolated public struct ComposerTaskIndicators: Hashable, Sendable {
  /// Background tasks still running.
  public var backgroundTasks: Int
  /// The running tasks the session named; it may name fewer than ``backgroundTasks``.
  public var backgroundTaskList: [ComposerBackgroundTask]
  /// "+1 more — details unavailable", when some tasks are not named.
  public var backgroundTaskNote: String?
  /// Sub-agents still in play: see ``SubagentGroup/tally``.
  public var subagents: [SubagentChild]
  /// The goal, when the session has one.
  public var goal: ComposerGoal?
  /// The agent's own turn is running: the background-task count doubles as the working cue,
  /// since on a phone the transcript's working line scrolls off screen.
  public var agentWorking = false

  /// Creates indicators.
  /// - Parameters:
  ///   - backgroundTasks: Running background tasks.
  ///   - backgroundTaskList: The named tasks.
  ///   - backgroundTaskNote: What is said about unnamed ones.
  ///   - subagents: Sub-agents in play.
  ///   - goal: The goal.
  public init(
    backgroundTasks: Int = 0, backgroundTaskList: [ComposerBackgroundTask] = [],
    backgroundTaskNote: String? = nil, subagents: [SubagentChild] = [], goal: ComposerGoal? = nil
  ) {
    self.backgroundTasks = backgroundTasks
    self.backgroundTaskList = backgroundTaskList
    self.backgroundTaskNote = backgroundTaskNote
    self.subagents = subagents
    self.goal = goal
  }

  /// Nothing to show.
  public var isEmpty: Bool { backgroundTasks <= 0 && subagents.isEmpty && goal == nil }

  /// "3 sub-agents: 2 active, 1 awaiting input" (web `statusSummary`).
  public var subagentSummary: String {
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

  /// What tints the sub-agent count: a failure first, then a request waiting on the user; `nil`
  /// leaves it plain (web trigger state).
  public var subagentAlert: AgentTreeActivity? {
    if subagents.contains(where: { $0.status == .failed }) { return .failed }
    if subagents.contains(where: { $0.status == .needsYou }) { return .needsYou }
    return nil
  }
}

/// The tray indicators' actions. `nil` leaves an indicator as a plain label.
public struct ComposerIndicatorActions {
  /// Shows the session's pull requests.
  public var openPullRequests: (@MainActor () -> Void)?
  /// Shows one linked pull request, by its page, in the Pull Requests tab.
  public var openPullRequest: (@MainActor (String) -> Void)?
  /// Opens a sub-agent's chat by session id.
  public var openSubagent: (@MainActor (String) -> Void)?
  /// Opens the goal sheet.
  public var openGoal: (@MainActor () -> Void)?

  /// Creates actions.
  /// - Parameters:
  ///   - openPullRequests: Show the pull requests.
  ///   - openPullRequest: Show one pull request.
  ///   - openSubagent: Open a sub-agent.
  ///   - openGoal: Open the goal.
  public init(
    openPullRequests: (@MainActor () -> Void)? = nil,
    openPullRequest: (@MainActor (String) -> Void)? = nil,
    openSubagent: (@MainActor (String) -> Void)? = nil, openGoal: (@MainActor () -> Void)? = nil
  ) {
    self.openPullRequests = openPullRequests
    self.openPullRequest = openPullRequest
    self.openSubagent = openSubagent
    self.openGoal = openGoal
  }
}

// MARK: - ComposerQueue

/// A message queued (or steering) while the agent works, with the files and `@` paths it was
/// queued with.
nonisolated public struct QueuedMessage: Hashable, Sendable, Identifiable {
  /// Its state.
  public enum State: Hashable, Sendable {
    /// Waiting for the turn to end.
    case queued
    /// Being sent.
    case sending
    /// "Waiting for host".
    case waitingForHost
    /// "Send failed".
    case failed(message: String)
  }

  /// A file that goes with it.
  public struct File: Hashable, Sendable {
    /// The file name.
    public var name: String
    /// An image.
    public var isImage: Bool

    /// Creates a file.
    /// - Parameters:
    ///   - name: The file name.
    ///   - isImage: An image.
    public init(name: String, isImage: Bool = false) {
      self.name = name
      self.isImage = isImage
    }
  }

  /// Stable id.
  public var id: String
  /// The text; empty when the files or paths are the message.
  public var text: String
  /// State.
  public var state: State
  /// Files sent with it.
  public var files: [File] = []
  /// Workspace paths tagged with `@`, sent ahead of the text.
  public var mentions: [String] = []

  /// Creates a queued message.
  /// - Parameters:
  ///   - id: Id.
  ///   - text: Text.
  ///   - state: State.
  ///   - files: Files sent with it.
  ///   - mentions: Tagged workspace paths.
  public init(
    id: String, text: String, state: State = .queued, files: [File] = [], mentions: [String] = []
  ) {
    self.id = id
    self.text = text
    self.state = state
    self.files = files
    self.mentions = mentions
  }
}

/// Transcript text the draft quotes (Reply), after the text typed before it (the core's
/// `ReplyQuote`).
public typealias ComposerQuote = OmnigentCoreFFI.ReplyQuote

nonisolated extension ReplyQuote {
  /// Creates a quote with no leading text.
  public init(text: String) {
    self.init(before: "", text: text)
  }
}

/// What the draft's quote blocks can do. `nil` hides the control.
public struct ComposerQuoteActions {
  /// Removes quote `index` ("Remove quote").
  public var remove: (@MainActor (Int) -> Void)?
  /// Replaces the text typed before quote `index`.
  public var editLead: (@MainActor (Int, String) -> Void)?

  /// Creates actions.
  /// - Parameters:
  ///   - remove: Remove a quote.
  ///   - editLead: Edit the text before a quote.
  public init(
    remove: (@MainActor (Int) -> Void)? = nil, editLead: (@MainActor (Int, String) -> Void)? = nil
  ) {
    self.remove = remove
    self.editLead = editLead
  }
}

/// A prompt already held by the native harness. The action targets that existing submission.
nonisolated public struct HarnessQueuedPrompt: Hashable, Sendable, Identifiable {
  /// The host's identifier for this input.
  public let id: String
  /// The prompt or attachment description shown in the composer.
  public let text: String
  /// The host's token for starting this input, when available.
  public let action: String?
  /// Whether queue membership is confirmed.
  public let isQueued: Bool

  /// Creates a status row from a host receipt.
  public init(id: String, text: String, action: String?, isQueued: Bool = true) {
    self.id = id
    self.text = text
    self.action = action
    self.isQueued = isQueued
  }
}

/// Starts an existing pending prompt without sending its text a second time.
@MainActor
public struct PendingSubmission {
  private let startsAll: Bool
  /// Whether the harness can accept this request now.
  public let isEnabled: Bool
  /// Why a confirmed receipt cannot be started yet.
  public let unavailableReason: String?
  /// Revalidates the receipt and asks the harness to start it.
  public let submit: @MainActor () -> Void

  /// Creates an action for one prompt or a harness that starts the whole queue.
  public init(
    startsAll: Bool = false, isEnabled: Bool = true, unavailableReason: String? = nil,
    submit: @escaping @MainActor () -> Void
  ) {
    self.startsAll = startsAll
    self.unavailableReason = unavailableReason
    self.isEnabled = isEnabled && unavailableReason == nil
    self.submit = submit
  }

  func title(locale: Locale) -> String {
    Self.title(startsAll: startsAll, locale: locale)
  }

  static func title(startsAll: Bool, locale: Locale) -> String {
    startsAll
      ? String(localized: "Submit all now", locale: locale)
      : String(localized: "Submit now", locale: locale)
  }
}

// MARK: - DesignRequestRow

/// A Browser design tool request (Annotate, Draw) on its way to the session, as the composer
/// lists it above the field, like its queued messages.
nonisolated public struct DesignRequestRow: Hashable, Sendable, Identifiable {
  /// The tool that made it.
  public enum Tool: Hashable, Sendable {
    /// A picked element and what should change.
    case annotate
    /// A marked-up screenshot.
    case draw

    /// The tool's SF Symbol, as the browser's toolbar shows it.
    public var systemImage: String {
      switch self {
      case .annotate: "cursorarrow.click.2"
      case .draw: "pencil.and.scribble"
      }
    }
  }

  /// Where it stands.
  public enum State: Hashable, Sendable {
    /// Waiting for the session's turn to end.
    case waiting
    /// On its way.
    case sending
    /// On its way, and the server hasn't answered for a while.
    case slow
    /// Not sent, with why; `canRetry` is false for one a policy blocked.
    case failed(String, canRetry: Bool)
  }

  /// Identity.
  public var id: UUID
  /// The tool.
  public var tool: Tool
  /// A one-line name (`Annotate p "Hello"`).
  public var label: String
  /// Where it stands.
  public var state: State

  /// Creates a row.
  /// - Parameters:
  ///   - id: Identity.
  ///   - tool: The tool.
  ///   - label: Its name.
  ///   - state: Where it stands.
  public init(id: UUID, tool: Tool, label: String, state: State) {
    self.id = id
    self.tool = tool
    self.label = label
    self.state = state
  }
}

/// What the composer's design request rows do.
public struct DesignRequestActions {
  /// Sends a failed request again.
  public var retry: @MainActor (UUID) -> Void
  /// Drops a request that isn't on its way.
  public var remove: @MainActor (UUID) -> Void

  /// Creates the actions.
  /// - Parameters:
  ///   - retry: Sends a failed request again.
  ///   - remove: Drops a request.
  public init(
    retry: @escaping @MainActor (UUID) -> Void, remove: @escaping @MainActor (UUID) -> Void
  ) {
    self.retry = retry
    self.remove = remove
  }
}
