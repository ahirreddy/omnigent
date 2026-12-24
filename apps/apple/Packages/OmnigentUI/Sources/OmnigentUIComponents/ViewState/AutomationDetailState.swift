public import Foundation
public import OmnigentCoreFFI

/// One automation's page: its settings and run history (the web's `/tasks/:id`).
nonisolated public struct AutomationDetailState: Hashable, Sendable {
  /// Id.
  public var id: String
  /// Name.
  public var name: String
  /// Paused automations do not fire.
  public var isPaused: Bool
  /// The schedule and next run ("Weekdays at 8:00 AM · Next run in 8 mins"), or that a
  /// trigger runs when new items match.
  public var scheduleText: String
  /// The prompt each run sends, or a trigger's instructions alone.
  public var prompt: String
  /// The agent's name.
  public var agent: String
  /// Where it runs: a host's name, "New Sandbox" or "Most recently active host".
  public var host: String
  /// "Prompt", "Instructions" for a trigger, or "Additional instructions" from a session.
  public var promptTitle = "Prompt"
  /// It runs when new items match, so it has no Run now.
  public var isTrigger = false
  /// Whose it is, when shared with the caller; the page is then read-only.
  public var sharedBy: String?
  /// The session every run copies, named; `nil` when it doesn't start from one.
  public var startsFrom: String?
  /// That session, to open it; `nil` for a viewer, who can't.
  public var startsFromSessionID: String?
  /// The saved launch settings, in the web's order.
  public var configuration: [AutomationConfigField] = []
  /// Said under the settings, e.g. that a continued session may have changed them.
  public var configurationNote: String?
  /// Share is offered.
  public var canShare = false
  /// Why Share shows disabled.
  public var shareDisabledReason: String?
  /// A write for it is in flight.
  public var isBusy = false
  /// The runs, newest first.
  public var runs: [AutomationRunRow] = []
  /// The first read of the runs is in flight.
  public var isLoadingRuns = false
  /// Why the runs could not be read.
  public var runsError: String?
  /// Why the last change failed.
  public var actionError: String?

  /// The caller only reads it.
  public var isReadOnly: Bool { sharedBy != nil }

  /// Some run shows its session's cost, so the page says what that total is.
  public var showsSessionCostNote: Bool { runs.contains { $0.sessionCost != nil } }

  /// Creates the state.
  public init(
    id: String, name: String, isPaused: Bool, scheduleText: String, prompt: String,
    agent: String, host: String
  ) {
    self.id = id
    self.name = name
    self.isPaused = isPaused
    self.scheduleText = scheduleText
    self.prompt = prompt
    self.agent = agent
    self.host = host
    configuration = [
      AutomationConfigField(label: "Agent", value: agent),
      AutomationConfigField(label: "Host", value: host),
    ]
  }
}

/// One saved launch setting: "Model", "Agent default".
nonisolated public struct AutomationConfigField: Hashable, Sendable, Identifiable {
  /// Label, also the id.
  public var label: String
  /// Value.
  public var value: String

  /// The label.
  public var id: String { label }

  /// Creates a field.
  public init(label: String, value: String) {
    self.label = label
    self.value = value
  }
}

/// One PR a run created or worked on.
nonisolated public struct AutomationRunPullRequest: Hashable, Sendable, Identifiable {
  /// Its page, also the id.
  public var url: URL
  /// "#212".
  public var number: String
  /// Its title, else the repository.
  public var title: String
  /// "Merged", "Closed without merging".
  public var status: String
  /// `owner/repo`.
  public var repository: String
  /// "Opened by this run" or "Worked on by this run".
  public var origin: String

  /// The URL.
  public var id: URL { url }

  /// Creates a PR.
  public init(
    url: URL, number: String, title: String, status: String, repository: String, origin: String
  ) {
    self.url = url
    self.number = number
    self.title = title
    self.status = status
    self.repository = repository
    self.origin = origin
  }
}

/// One run in an automation's history.
nonisolated public struct AutomationRunRow: Hashable, Sendable, Identifiable {
  /// How the run's status icon reads.
  public enum Indicator: Hashable, Sendable {
    /// Failed or incomplete: a warning triangle.
    case failed
    /// Skipped.
    case skipped
    /// Starting or running: a spinner.
    case inFlight
    /// Succeeded, but its session is still working: a spinner.
    case sessionRunning
    /// Succeeded with news the caller hasn't seen.
    case unread
    /// Succeeded and seen.
    case completed
    /// Not started yet.
    case queued
  }

  /// Id.
  public var id: String
  /// The status icon.
  public var indicator: Indicator
  /// When it fired: "Today, 8:00 AM".
  public var timestamp: String
  /// How long it ran ("1m 42s").
  public var duration: String?
  /// "Queued", "Starting", "Running" or "Session running".
  public var statusLabel: String?
  /// Where it stopped ("Host").
  public var failureStage: String?
  /// Why it didn't succeed.
  public var failureReason: String?
  /// The server's description of the failure.
  public var errorDetail: String?
  /// "Session cost $1.23".
  public var sessionCost: String?
  /// Its session waits on an approval or a question.
  public var needsApproval = false
  /// "PR #212 merged", "PRs: 2 merged, 1 closed".
  public var pullRequestSummary: String?
  /// The PRs it created or worked on.
  public var pullRequests: [AutomationRunPullRequest] = []
  /// Its session, to open it.
  public var sessionID: String?
  /// What its agent last wrote about its work, when it follows a plan.
  public var statusText: AutomationRunStatusText?
  /// Its plan's tasks, control and graph; `nil` when it wrote no plan.
  public var tasks: WorkflowRunRowState?
  /// Run now just started it, so it lights up briefly.
  public var isHighlighted = false

  /// Creates a row.
  public init(id: String, indicator: Indicator, timestamp: String) {
    self.id = id
    self.indicator = indicator
    self.timestamp = timestamp
  }
}

/// What a run's agent last wrote: "Done" and "Opened 2 PRs".
nonisolated public struct AutomationRunStatusText: Hashable, Sendable {
  /// The status's label: "Done", "Waiting for you".
  public var label: String
  /// The agent's words.
  public var text: String
  /// A failed task wrote it, which the line shows in the warning color.
  public var isFailure: Bool

  /// Creates a line.
  public init(label: String, text: String, isFailure: Bool) {
    self.label = label
    self.text = text
    self.isFailure = isFailure
  }
}

/// What an automation's page can do. Missing actions hide their controls.
public struct AutomationDetailActions {
  /// Back to the list.
  public var back: (@MainActor () -> Void)?
  /// Open the editor.
  public var edit: (@MainActor () -> Void)?
  /// Delete it.
  public var delete: (@MainActor () -> Void)?
  /// Run it now.
  public var runNow: (@MainActor () -> Void)?
  /// Pause or resume.
  public var setPaused: (@MainActor (Bool) -> Void)?
  /// Share it.
  public var share: (@MainActor () -> Void)?
  /// Open a run's session.
  public var openSession: (@MainActor (String) -> Void)?
  /// Open a run's PR.
  public var openPullRequest: (@MainActor (URL) -> Void)?
  /// What a run's tasks, plan control and graph do: open a task or the workflow, stop or
  /// continue the plan, act on a task.
  public var runTasks = WorkflowDetailActions()
  /// Read the runs again.
  public var retry: (@MainActor () -> Void)?
  /// Dismiss the last action error.
  public var dismissError: (@MainActor () -> Void)?

  /// Creates actions.
  public init() {}
}

// MARK: - AutomationEditorState

/// The automation editor's fields. Empty ids mean "none".
nonisolated public struct AutomationDraftState: Hashable, Sendable {
  /// Name.
  public var name: String
  /// Prompt; replaced by the rendered trigger prompt while ``trigger`` is set.
  public var prompt: String
  /// The chosen agent's id.
  public var agentID: String
  /// The schedule; `nil` keeps a rule the editor cannot show (``keptRule``).
  public var schedule: ScheduleChoice?
  /// A rule kept as it is, described.
  public var keptRule: String?
  /// Continue one session across runs.
  public var continuesSession: Bool
  /// The pinned host's id.
  public var hostID = ""
  /// The pinned folder on that host; empty is its home.
  public var workspace = ""
  /// The ref each run's random worktree branches from (`HEAD`); `nil` runs in the folder.
  public var baseBranch: String?
  /// Run each time in a new sandbox instead of on a host.
  public var runsInSandbox = false
  /// The project's id.
  public var projectID = ""
  /// A project chosen by name, made on save unless one has that name: "Omnigent Automation"
  /// for a new automation, as the web's default, or one named under New Project.
  public var projectName: String?
  /// The model; empty is the agent's.
  public var model = ""
  /// The reasoning effort; empty is the agent's.
  public var effort = ""
  /// The permission mode; empty is the agent's.
  public var permissionMode = ""
  /// A continuing automation's next run starts a new session.
  public var startNewSession = false
  /// A trigger whose fields write the prompt: a new one, or a saved one whose header reopens
  /// its form.
  public var trigger: AutomationTriggerDraft?
  /// The generated template text around an older trigger's instructions, which ``prompt``
  /// then holds alone. Never shown; saving puts the instructions back into it.
  public var systemPrompt: String?
  /// It is a trigger, so its schedule is the polling interval and stays hidden.
  public var isTrigger = false
  /// The cost limit per run in USD as typed; empty is no limit.
  public var maxCost = ""
  /// The IANA time zone its schedule runs in: this device's for a new one.
  public var timezone = TimeZone.current.identifier
  /// The MCP services every run starts with.
  public var mcpServices: [String] = []
  /// Create it from this session: each run starts from a copy of it.
  public var sourceSessionID: String?
  /// That session's title, for the form.
  public var sourceSessionTitle: String?
  /// The saved workflow each run follows (id and name); `nil` runs the instructions.
  public var workflow: AutomationOption?
  /// The automation was made from its workflow, which can't change or be cleared.
  public var workflowLocked = false
  /// The workflow whose saved additional instructions the form keeps; text typed before
  /// choosing another workflow stays out of its runs.
  public var workflowDetailsID: String?

  /// Creates the fields.
  public init(
    name: String = "", prompt: String = "", agentID: String = "",
    schedule: ScheduleChoice? = ScheduleChoice(), keptRule: String? = nil,
    continuesSession: Bool = false
  ) {
    self.name = name
    self.prompt = prompt
    self.agentID = agentID
    self.schedule = schedule
    self.keptRule = keptRule
    self.continuesSession = continuesSession
  }

  /// Whether the fields the form itself checks are filled; the context adds the server's rules.
  public var canSave: Bool {
    !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      && (trigger != nil || sourceSessionID != nil || workflow != nil
        || !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      && !agentID.isEmpty
  }

  /// The instructions show: there's no workflow, or one whose saved additional instructions
  /// the form keeps (the web's `showsInstructions`).
  public var showsInstructions: Bool {
    workflow == nil || workflow?.id == workflowDetailsID
  }
}

/// Something the editor offers in a picker: an agent, host, project, model or mode.
nonisolated public struct AutomationOption: Hashable, Sendable, Identifiable {
  /// Id, the value saved.
  public var id: String
  /// Display name.
  public var name: String

  /// Creates an option.
  public init(id: String, name: String) {
    self.id = id
    self.name = name
  }
}

/// An MCP service a run can start with.
nonisolated public struct AutomationMcpOption: Hashable, Sendable, Identifiable {
  /// Id, the value saved.
  public var id: String
  /// Title.
  public var title: String
  /// The caller is signed in, so an unattended run can use it.
  public var isConnected: Bool

  /// Creates an option.
  public init(id: String, title: String, isConnected: Bool) {
    self.id = id
    self.title = title
    self.isConnected = isConnected
  }
}

/// The model, effort and permission choices of the chosen agent's harness.
nonisolated public struct AutomationOverrideOptions: Hashable, Sendable {
  /// Models.
  public var models: [AutomationOption]
  /// Reasoning efforts.
  public var efforts: [AutomationOption]
  /// Permission modes.
  public var permissionModes: [AutomationOption]
  /// The harness takes a model: models show even while the host lists none.
  public var takesModel = true
  /// Why no models are listed, e.g. "Connect your host to load models.".
  public var catalogMessage: String?

  /// Creates the options.
  public init(
    models: [AutomationOption], efforts: [AutomationOption], permissionModes: [AutomationOption]
  ) {
    self.models = models
    self.efforts = efforts
    self.permissionModes = permissionModes
  }
}

/// The editor's context: what it can offer, what the server supports, and the live checks.
public struct AutomationEditorContext {
  /// Agents to choose from.
  public var agents: [AutomationOption]
  /// The server can continue one session across runs.
  public var supportsSessionModes: Bool
  /// The schedule as text, from the core.
  public var describe: @MainActor (ScheduleChoice) -> String
  /// Editing an existing automation.
  public var isEditing: Bool
  /// The save is in flight.
  public var isSaving: Bool
  /// Why the save failed.
  public var error: String?
  /// Hosts to pin, offline ones marked.
  public var hosts: [AutomationOption] = []
  /// The sandbox option's label ("New Sandbox"); `nil` when the server has no sandboxes.
  public var sandboxLabel: String?
  /// What the sandbox provider says about automations in its sandboxes, as it wrote it.
  public var sandboxNotice: String?
  /// Whether the pinned folder is a Git repository, for Random worktree.
  public var worktreeCheck = AutomationWorktreeCheck.unavailable
  /// A trigger's matching sessions: their harness's models, efforts and modes that don't skip
  /// approval; `nil` hides their fields.
  public var workerOptions: AutomationOverrideOptions?
  /// What a new trigger's matching sessions take while they follow the polling session.
  public var workerDefaults: AutomationTriggerWorker?
  /// Matching sessions without a mode of their own run in the polling session's.
  public var workerInheritsPolling = false
  /// The server applies a session's requested permission mode.
  public var workerModesApply = false
  /// Lists the pinned host's folders for the Workspace row's Browse; `nil` hides it.
  public var browseWorkspace:
    (@MainActor (String?) async -> Result<FolderListing, FolderBrowseError>)?
  /// The server can file an automation's sessions into a project.
  public var supportsProjects = false
  /// Projects to file sessions into.
  public var projects: [AutomationOption] = []
  /// The chosen agent's model, effort and permission choices; `nil` when it takes none.
  public var overrides: AutomationOverrideOptions?
  /// The server runs custom schedules and run-count endings (`automations_v2`).
  public var anchoredScheduling = false
  /// Offers the Visual | RRULE switch, as the web's schedule picker; `nil` offers no RRULE.
  public var ruleConversion: ScheduleRuleConversion?
  /// The minutes an Interval schedule may repeat every here.
  public var minuteRange: ClosedRange<Int> = 60...21_960
  /// Custom schedules offer minutes: the server and where runs go allow under an hour.
  public var offersMinutes = false
  /// Why the schedule can't be saved.
  public var scheduleProblem: String?
  /// What else blocks Save, e.g. "Pick a host before pinning a workspace.".
  public var blocker: String?
  /// The edited automation continues a session that a reset can replace.
  public var hasContinuingSession = false
  /// Said when an edit switches the agent.
  public var agentNote: String?
  /// The trigger template of ``AutomationDraftState/trigger``.
  public var trigger: AutomationTriggerTemplate?
  /// The rendered trigger prompt; empty until its fields are complete.
  public var triggerPrompt = ""
  /// Why the cost limit can't be saved.
  public var costLimitProblem: String?
  /// The MCP services runs can start with; none hides the picker.
  public var mcpServices: [AutomationMcpOption] = []
  /// Why the chosen MCP services can't be saved, e.g. one isn't signed in.
  public var mcpProblem: String?
  /// A trigger's own service in the MCP catalog, which it reads its items through.
  public var triggerMcp: AutomationMcpOption?
  /// Switches a trigger's event, clearing what the new event reads differently.
  public var switchTriggerEvent: (@MainActor (String) -> Void)?
  /// A trigger's hidden schedule doesn't fit where it runs now.
  public var triggerScheduleUnsupported = false
  /// Replaces a trigger's hidden schedule with one that fits.
  public var useSupportedTriggerSchedule: (@MainActor () -> Void)?
  /// The integrations a new automation can watch instead of a schedule (id, service name), as
  /// the web's Trigger type; empty where the server runs no triggers.
  public var triggerTypes: [AutomationOption] = []
  /// Switches a new automation to watch an integration by its id, or back to a schedule with
  /// `nil`, keeping each type's draft.
  public var switchTriggerType: (@MainActor (String?) -> Void)?
  /// The caller's saved workflows a run can follow; the Workflow field shows while there are
  /// some or one is chosen, where the server runs workflows.
  public var workflows: [AutomationOption] = []
  /// The server runs saved workflows.
  public var offersWorkflows = false
  /// Each scheduled run needs a new session to run its workflow.
  public var workflowNeedsNewSessions = false
  /// Each trigger match needs a new worker to run its workflow.
  public var workflowNeedsNewWorkers = false

  /// Creates a context.
  public init(
    agents: [AutomationOption], supportsSessionModes: Bool,
    describe: @escaping @MainActor (ScheduleChoice) -> String = { $0.summary },
    isEditing: Bool = false, isSaving: Bool = false, error: String? = nil
  ) {
    self.agents = agents
    self.supportsSessionModes = supportsSessionModes
    self.describe = describe
    self.isEditing = isEditing
    self.isSaving = isSaving
    self.error = error
  }
}

/// Whether the pinned folder is a Git repository, which Random worktree needs (the web's
/// `useHostWorktrees` read).
nonisolated public enum AutomationWorktreeCheck: Hashable, Sendable {
  /// The folder is a repository.
  case repository
  /// The folder isn't one.
  case notRepository
  /// The host is offline.
  case hostOffline
  /// The read is in flight.
  case checking
  /// The read failed.
  case unavailable

  /// Why Random worktree can't be used here, as the web says it.
  public var status: String {
    switch self {
    case .repository, .notRepository: "The selected directory is not a Git repository."
    case .hostOffline: "Connect your host to verify this directory."
    case .checking: "Checking whether this directory is a Git repository."
    case .unavailable: "Repository verification is unavailable."
    }
  }
}
