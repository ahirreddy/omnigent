public import Foundation
public import OmnigentCoreFFI

/// Automation detail page view state (settings and run history).
nonisolated public struct AutomationDetailState: Hashable, Sendable {
  /// Automation id.
  public var id: String
  /// Automation name.
  public var name: String
  /// Whether the automation is paused.
  public var isPaused: Bool
  /// Schedule/next-run or trigger description.
  public var scheduleText: String
  /// Prompt or trigger instructions text.
  public var prompt: String
  /// Agent display name.
  public var agent: String
  /// Execution host or sandbox label.
  public var host: String
  /// Section heading for the prompt field.
  public var promptTitle = "Prompt"
  /// Whether this is an integration trigger.
  public var isTrigger = false
  /// Owner name when shared with the caller.
  public var sharedBy: String?
  /// Label for the copied source session, if any.
  public var startsFrom: String?
  /// Source session id to open, if accessible.
  public var startsFromSessionID: String?
  /// Saved launch settings in display order.
  public var configuration: [AutomationConfigField] = []
  /// Note displayed under launch settings.
  public var configurationNote: String?
  /// Whether Share is offered.
  public var canShare = false
  /// Reason Share shows disabled, if any.
  public var shareDisabledReason: String?
  /// Whether a write is in flight.
  public var isBusy = false
  /// Run history rows, newest first.
  public var runs: [AutomationRunRow] = []
  /// Whether runs are initially loading.
  public var isLoadingRuns = false
  /// Runs load failure message.
  public var runsError: String?
  /// Last action failure message.
  public var actionError: String?
  /// Whether the caller has read-only access.
  public var isReadOnly: Bool { sharedBy != nil }
  var showsSessionCostNote: Bool { runs.contains { $0.sessionCost != nil } }
  /// Creates automation detail state.
  public init(
    id: String, name: String, isPaused: Bool, scheduleText: String, prompt: String,
    agent: String, host: String
  ) {
    (self.id, self.name, self.isPaused, self.scheduleText) = (id, name, isPaused, scheduleText)
    (self.prompt, self.agent, self.host) = (prompt, agent, host)
    configuration = [
      AutomationConfigField(label: "Agent", value: agent),
      AutomationConfigField(label: "Host", value: host),
    ]
  }
}
/// One saved launch setting label/value pair.
nonisolated public struct AutomationConfigField: Hashable, Sendable, Identifiable {
  /// Setting label.
  public var label: String
  /// Setting value.
  public var value: String
  /// Stable identifier.
  public var id: String { label }
  /// Creates a configuration field.
  public init(label: String, value: String) { (self.label, self.value) = (label, value) }
}
/// One PR created or worked on by an automation run.
nonisolated public struct AutomationRunPullRequest: Hashable, Sendable, Identifiable {
  /// PR page URL.
  public var url: URL
  /// Formatted PR number (e.g. `"#212"`).
  public var number: String
  /// PR title or repository fallback.
  public var title: String
  /// Status label.
  public var status: String
  /// Repository (`owner/repo`).
  public var repository: String
  /// Origin description.
  public var origin: String
  /// Stable identifier.
  public var id: URL { url }
  /// Creates a run pull request item.
  public init(
    url: URL, number: String, title: String, status: String, repository: String, origin: String
  ) {
    (self.url, self.number, self.title, self.status) = (url, number, title, status)
    (self.repository, self.origin) = (repository, origin)
  }
}
/// One run row in an automation's history.
nonisolated public struct AutomationRunRow: Hashable, Sendable, Identifiable {
  /// Status icon variant for a run.
  public enum Indicator: Hashable, Sendable {
    case failed
    case skipped
    case inFlight
    case sessionRunning
    case unread
    case completed
    case queued
  }
  /// Run id.
  public var id: String
  /// Status icon variant.
  public var indicator: Indicator
  /// Formatted fire timestamp.
  public var timestamp: String
  /// Formatted run duration.
  public var duration: String?
  /// In-flight status label.
  public var statusLabel: String?
  /// Stage where the run stopped.
  public var failureStage: String?
  /// Human-readable failure reason.
  public var failureReason: String?
  /// Server error detail.
  public var errorDetail: String?
  /// Formatted session cost string.
  public var sessionCost: String?
  /// Whether the run's session awaits user approval.
  public var needsApproval = false
  /// Summary line for run PRs.
  public var pullRequestSummary: String?
  /// PRs created or worked on by this run.
  public var pullRequests: [AutomationRunPullRequest] = []
  /// Session id for opening the run.
  public var sessionID: String?
  /// Latest plan status text written by the agent.
  public var statusText: AutomationRunStatusText?
  /// Plan tasks, control, and graph for this run.
  public var tasks: WorkflowRunRowState?
  /// Whether this newly started run is highlighted.
  public var isHighlighted = false
  /// Creates an automation run row.
  public init(id: String, indicator: Indicator, timestamp: String) {
    (self.id, self.indicator, self.timestamp) = (id, indicator, timestamp)
  }
}
/// Latest status text written by a run's agent.
public typealias AutomationRunStatusText = OmnigentCoreFFI.RunStatusText
nonisolated extension RunStatusText {
  /// Whether a failed task wrote this status line.
  public var isFailure: Bool { status == .failed }
  /// Creates a status text line.
  public init(label: String, text: String, isFailure: Bool) {
    self.init(status: isFailure ? .failed : .done, label: label, text: text)
  }
}
/// Actions for an automation detail page; `nil` hides the corresponding control.
public struct AutomationDetailActions {
  /// Return to the Automations list.
  public var back: (@MainActor () -> Void)?
  /// Open the automation editor.
  public var edit: (@MainActor () -> Void)?
  /// Delete this automation.
  public var delete: (@MainActor () -> Void)?
  /// Trigger an immediate run.
  public var runNow: (@MainActor () -> Void)?
  /// Pause or resume this automation.
  public var setPaused: (@MainActor (Bool) -> Void)?
  /// Open the share sheet.
  public var share: (@MainActor () -> Void)?
  /// Open a run's session by id.
  public var openSession: (@MainActor (String) -> Void)?
  /// Open a run's PR URL.
  public var openPullRequest: (@MainActor (URL) -> Void)?
  /// Actions for run tasks, plan controls, and graphs.
  public var runTasks = WorkflowDetailActions()
  /// Retry loading runs.
  public var retry: (@MainActor () -> Void)?
  /// Dismiss the last action error.
  public var dismissError: (@MainActor () -> Void)?
  /// Creates empty actions.
  public init() {}
}

// MARK: - AutomationEditorState
/// Editable fields for the automation editor; empty ids represent none.
nonisolated public struct AutomationDraftState: Hashable, Sendable {
  /// Automation name.
  public var name: String
  /// Prompt or additional instructions.
  public var prompt: String
  /// Selected agent id.
  public var agentID: String
  /// Editable schedule; `nil` preserves ``keptRule``.
  public var schedule: ScheduleChoice?
  /// Description of an uneditable schedule rule kept as-is.
  public var keptRule: String?
  /// Whether runs continue in one session.
  public var continuesSession: Bool
  /// Pinned host id.
  public var hostID = ""
  /// Pinned working directory on the host.
  public var workspace = ""
  /// Base branch for random worktrees; `nil` runs directly in the folder.
  public var baseBranch: String?
  /// Whether each run starts in a fresh sandbox.
  public var runsInSandbox = false
  /// Project id to file sessions into.
  public var projectID = ""
  /// Project name resolved or created on save.
  public var projectName: String?
  /// Model override id.
  public var model = ""
  /// Reasoning effort override.
  public var effort = ""
  /// Permission mode override.
  public var permissionMode = ""
  /// Reset a continuing automation to a new session on next run.
  public var startNewSession = false
  /// Integration trigger form fields, when editing a trigger.
  public var trigger: AutomationTriggerDraft?
  /// Preserved template wrapper around an older trigger's instructions.
  public var systemPrompt: String?
  /// Whether this draft represents an integration trigger.
  public var isTrigger = false
  /// Per-run USD cost limit text.
  public var maxCost = ""
  /// IANA timezone identifier.
  public var timezone = TimeZone.current.identifier
  /// Selected MCP service ids.
  public var mcpServices: [String] = []
  /// Source session id when creating from an existing session.
  public var sourceSessionID: String?
  /// Source session title for display.
  public var sourceSessionTitle: String?
  /// Selected saved workflow option.
  public var workflow: AutomationOption?
  /// Whether the workflow choice is locked.
  public var workflowLocked = false
  /// Workflow id whose saved additional instructions are retained.
  public var workflowDetailsID: String?
  /// Creates automation editor draft fields.
  public init(
    name: String = "", prompt: String = "", agentID: String = "",
    schedule: ScheduleChoice? = ScheduleChoice(), keptRule: String? = nil,
    continuesSession: Bool = false
  ) {
    (self.name, self.prompt, self.agentID, self.schedule) = (name, prompt, agentID, schedule)
    (self.keptRule, self.continuesSession) = (keptRule, continuesSession)
  }
  var canSave: Bool {
    name.trimmedNonEmpty != nil
      && (trigger != nil || sourceSessionID != nil || workflow != nil
        || prompt.trimmedNonEmpty != nil)
      && !agentID.isEmpty
  }
  /// Whether the instructions editor is shown.
  public var showsInstructions: Bool { workflow == nil || workflow?.id == workflowDetailsID }
}
/// Picker option (agent, host, project, model, or mode) in the automation editor.
nonisolated public struct AutomationOption: Hashable, Sendable, Identifiable {
  /// Saved option identifier.
  public var id: String
  /// Display name.
  public var name: String
  /// Creates a picker option.
  public init(id: String, name: String) { (self.id, self.name) = (id, name) }
}
/// MCP service option in the automation editor.
nonisolated public struct AutomationMcpOption: Hashable, Sendable, Identifiable {
  /// Service id.
  public var id: String
  /// Display title.
  public var title: String
  /// Whether the caller's account is connected.
  public var isConnected: Bool
  /// Creates an MCP service option.
  public init(id: String, title: String, isConnected: Bool) {
    (self.id, self.title, self.isConnected) = (id, title, isConnected)
  }
}
/// Harness-specific model, effort, and permission choices for the automation editor.
nonisolated public struct AutomationOverrideOptions: Hashable, Sendable {
  /// Available models.
  public var models: [AutomationOption]
  /// Available reasoning efforts.
  public var efforts: [AutomationOption]
  /// Available permission modes.
  public var permissionModes: [AutomationOption]
  /// Whether the harness accepts a model override.
  public var takesModel = true
  /// Explanation shown when no models are listed.
  public var catalogMessage: String?
  /// Creates harness override options.
  public init(
    models: [AutomationOption], efforts: [AutomationOption], permissionModes: [AutomationOption]
  ) { (self.models, self.efforts, self.permissionModes) = (models, efforts, permissionModes) }
}
/// Context and live validation state for the automation editor.
public struct AutomationEditorContext {
  /// Available agents.
  public var agents: [AutomationOption]
  /// Whether the server supports continuing sessions.
  public var supportsSessionModes: Bool
  /// Formats a schedule choice as human-readable text.
  public var describe: @MainActor (ScheduleChoice) -> String
  /// Whether editing an existing automation.
  public var isEditing: Bool
  /// Whether a save is in flight.
  public var isSaving: Bool
  /// Save or catalog load error message.
  public var error: String?
  /// Available hosts to pin.
  public var hosts: [AutomationOption] = []
  /// New-sandbox picker label, or `nil` when unsupported.
  public var sandboxLabel: String?
  /// Provider-supplied sandbox notice text.
  public var sandboxNotice: String?
  /// Git repository check result for Random worktree.
  public var worktreeCheck = AutomationWorktreeCheck.unavailable
  /// Worker harness options for trigger matches.
  public var workerOptions: AutomationOverrideOptions?
  /// Default worker settings for new triggers.
  public var workerDefaults: AutomationTriggerWorker?
  /// Whether unset worker permission mode inherits the polling session's mode.
  public var workerInheritsPolling = false
  /// Whether the server applies requested worker permission modes.
  public var workerModesApply = false
  /// Host directory browser callback; `nil` hides Browse.
  public var browseWorkspace:
    (@MainActor (String?) async -> Result<FolderListing, FolderBrowseError>)?
  /// Whether the server supports project filing.
  public var supportsProjects = false
  /// Available projects for filing sessions.
  public var projects: [AutomationOption] = []
  /// Harness override options for the selected agent.
  public var overrides: AutomationOverrideOptions?
  /// Whether the server supports custom schedules and run-count endings.
  public var anchoredScheduling = false
  /// Visual/RRULE schedule conversion callbacks.
  public var ruleConversion: ScheduleRuleConversion?
  /// Allowed interval minute range.
  public var minuteRange: ClosedRange<Int> = 60...21_960
  /// Whether custom schedules offer sub-hour minute intervals.
  public var offersMinutes = false
  /// Schedule validation error message.
  public var scheduleProblem: String?
  /// Blocking validation message preventing Save.
  public var blocker: String?
  /// Whether the edited automation has a continuing session to reset.
  public var hasContinuingSession = false
  /// Notice shown when changing the agent on an existing automation.
  public var agentNote: String?
  /// Active trigger template and budget.
  public var trigger: AutomationTriggerTemplate?
  /// Rendered trigger prompt; empty until complete.
  public var triggerPrompt = ""
  /// Cost limit validation error message.
  public var costLimitProblem: String?
  /// Available MCP services.
  public var mcpServices: [AutomationMcpOption] = []
  /// MCP selection validation error message.
  public var mcpProblem: String?
  /// Trigger's matching MCP catalog service.
  public var triggerMcp: AutomationMcpOption?
  /// Switch the active trigger event by id.
  public var switchTriggerEvent: (@MainActor (String) -> Void)?
  /// Whether a saved trigger's schedule is unsupported for its target.
  public var triggerScheduleUnsupported = false
  /// Replace an unsupported trigger schedule with a supported one.
  public var useSupportedTriggerSchedule: (@MainActor () -> Void)?
  /// Available integration trigger types for a new automation.
  public var triggerTypes: [AutomationOption] = []
  /// Switch between an integration trigger id and schedule (`nil`).
  public var switchTriggerType: (@MainActor (String?) -> Void)?
  /// Saved workflows available to pick.
  public var workflows: [AutomationOption] = []
  /// Whether the server offers saved workflows.
  public var offersWorkflows = false
  /// Whether scheduled runs must start new sessions for the workflow.
  public var workflowNeedsNewSessions = false
  /// Whether trigger matches must start new workers for the workflow.
  public var workflowNeedsNewWorkers = false
  /// Creates automation editor context.
  public init(
    agents: [AutomationOption], supportsSessionModes: Bool,
    describe: @escaping @MainActor (ScheduleChoice) -> String = { $0.summary },
    isEditing: Bool = false, isSaving: Bool = false, error: String? = nil
  ) {
    (self.agents, self.supportsSessionModes) = (agents, supportsSessionModes)
    (self.describe, self.isEditing, self.isSaving) = (describe, isEditing, isSaving)
    self.error = error
  }
}
/// Git repository verification state for the pinned workspace directory.
nonisolated public enum AutomationWorktreeCheck: Hashable, Sendable {
  case repository
  case notRepository
  case hostOffline
  case checking
  case unavailable
  /// Explanation shown when Random worktree cannot be enabled.
  public var status: String {
    switch self {
    case .repository, .notRepository: "The selected directory is not a Git repository."
    case .hostOffline: "Connect your host to verify this directory."
    case .checking: "Checking whether this directory is a Git repository."
    case .unavailable: "Repository verification is unavailable."
    }
  }
}
