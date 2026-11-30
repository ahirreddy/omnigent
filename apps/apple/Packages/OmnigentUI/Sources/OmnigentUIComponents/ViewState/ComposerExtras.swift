public import Foundation

/// What the composer is for.
nonisolated public enum ComposerPurpose: Hashable, Sendable {
  /// Sending to an existing session.
  case session
  /// Starting a new session: Send reads "Start session".
  case start
}

/// How much an approval mode lets the agent do without asking, lowest first (the core's
/// `ApprovalRisk`).
nonisolated public enum ApprovalRisk: Int, Hashable, Sendable, Comparable, CaseIterable {
  /// Reads and plans only.
  case readOnly
  /// Asks before edits and commands.
  case ask
  /// Applies edits without asking.
  case autoEdit
  /// Runs what it judges safe without asking.
  case autoApprove
  /// Runs everything without asking.
  case fullAccess

  /// Lower risk first.
  public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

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

/// One approval mode the harness offers.
nonisolated public struct ApprovalModeOption: Hashable, Sendable, Identifiable {
  /// The wire value.
  public var id: String
  /// The clear name, for example "Ask first", "Auto-edit", "Full access".
  public var label: String
  /// What it allows, for the menu and the ⇧Tab HUD.
  public var detail: String?
  /// The harness's own name, for example Codex's "Approve for me".
  public var harnessLabel: String?
  /// How much it allows; picks the symbol and tint.
  public var risk: ApprovalRisk
  /// A running session can be switched into it; launch-only modes are shown, never offered.
  public var isSwitchable: Bool

  /// Creates a mode.
  /// - Parameters:
  ///   - id: Wire value.
  ///   - label: Clear name.
  ///   - detail: What it allows.
  ///   - harnessLabel: The harness's own name.
  ///   - risk: How much it allows.
  ///   - isSwitchable: Can be switched into.
  public init(
    id: String, label: String, detail: String? = nil, harnessLabel: String? = nil,
    risk: ApprovalRisk = .ask, isSwitchable: Bool = true
  ) {
    self.id = id
    self.label = label
    self.detail = detail
    self.harnessLabel = harnessLabel
    self.risk = risk
    self.isSwitchable = isSwitchable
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

/// A command or skill for the `/` menu.
nonisolated public struct SlashCommand: Hashable, Sendable, Identifiable {
  /// The name without the prefix.
  public var name: String
  /// What is typed before the name: `/`, or `$` for Codex skills.
  public var prefix: String
  /// One line.
  public var description: String
  /// A skill rather than a command.
  public var isSkill: Bool

  /// The typed form, for example `/compact`.
  public var id: String { prefix + name }

  /// Creates a command.
  /// - Parameters:
  ///   - name: Name.
  ///   - prefix: The typed prefix.
  ///   - description: Description.
  ///   - isSkill: Skill.
  public init(name: String, prefix: String = "/", description: String = "", isSkill: Bool = false) {
    self.name = name
    self.prefix = prefix
    self.description = description
    self.isSkill = isSkill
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
