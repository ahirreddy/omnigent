public import Foundation
public import OmnigentCoreFFI

/// One saved workflow row in the Workflows list, backed by ``SavedWorkflow``.
@dynamicMemberLookup
nonisolated public struct WorkflowRowState: Hashable, Sendable, Identifiable, CoreRecordWrapping {
  /// Saved workflow record from the core.
  public var workflow: SavedWorkflow
  /// Whether a write is in flight for this workflow.
  public var isBusy: Bool
  /// Core key path for dynamic member lookup.
  public static var coreKeyPath: WritableKeyPath<Self, SavedWorkflow> { \.workflow }
  /// Workflow id.
  public var id: String {
    get { workflow.id }
    set { workflow.id = newValue }
  }
  /// Owner display name when shared with the caller.
  public var sharedBy: String? {
    get { workflow.sharedWithMe ? (workflow.ownerDisplayName ?? "someone else") : nil }
    set { (workflow.sharedWithMe, workflow.ownerDisplayName) = (newValue != nil, newValue) }
  }
  /// Whether the caller has read-only access.
  public var isReadOnly: Bool { workflow.sharedWithMe }
  /// Creates a row from a core workflow record.
  public init(_ workflow: SavedWorkflow, isBusy: Bool = false) {
    (self.workflow, self.isBusy) = (workflow, isBusy)
  }
}
/// Paginated workflow list (owned or shared).
public typealias WorkflowListState = PagedListViewState<WorkflowRowState>
/// Workflows page view state.
nonisolated public struct WorkflowsViewState: Hashable, Sendable {
  /// Caller's own workflows.
  public var yours: WorkflowListState
  /// Workflows shared with the caller; `nil` when sharing is unsupported.
  public var shared: WorkflowListState?
  /// Last action failure message.
  public var actionError: String?
  /// Whether a clone is in flight.
  public var isCloning = false
  /// Whether the server supports automations.
  public var offersAutomations = false
  /// Pending Delete confirmation state.
  public var deletePrompt: WorkflowDeletePrompt?
  var hasAnyWorkflow: Bool { yours.hasAny || shared?.hasAny == true }
  /// Creates Workflows page state.
  public init(yours: WorkflowListState, shared: WorkflowListState? = nil) {
    (self.yours, self.shared) = (yours, shared)
  }
}
/// Draft fields for creating a new workflow.
nonisolated public struct NewWorkflowDraft: Hashable, Sendable {
  /// Workflow name as typed.
  public var name = ""
  /// Workflow description as typed.
  public var description = ""
  /// Creates an empty draft.
  public init() {}
}
/// Delete confirmation state for a workflow and its dependent automations check.
nonisolated public enum WorkflowDeletePrompt: Hashable, Sendable, Identifiable {
  case checking(id: String, name: String)
  case checkFailed(id: String, name: String)
  case ready(id: String, name: String, automations: [String])
  /// Target workflow id.
  public var id: String {
    switch self {
    case .checking(let id, _), .checkFailed(let id, _), .ready(let id, _, _): id
    }
  }
  /// Target workflow name.
  public var name: String {
    switch self {
    case .checking(_, let name), .checkFailed(_, let name), .ready(_, let name, _): name
    }
  }
  /// Confirmation dialog body text.
  public var message: String {
    var text = "\u{201C}\(name)\u{201D} will be deleted. This cannot be undone."
    if case .ready(_, _, let automations) = self, !automations.isEmpty {
      let names = TaskTimes.names(automations.map { "\u{201C}\($0)\u{201D}" })
      let which = automations.count == 1 ? "the automation" : "these automations"
      text +=
        "\n\nFuture runs of \(names) won\u{2019}t be able to load this workflow. Edit or delete \(which) first."
    }
    return text
  }
  var automationsTitle: String? {
    guard case .ready(_, _, let automations) = self, !automations.isEmpty else { return nil }
    return automations.count == 1
      ? "This workflow is used by an automation"
      : "This workflow is used by \(automations.count) automations"
  }
}
/// Actions for the Workflows page; `nil` hides the corresponding control.
public struct WorkflowsActions {
  /// Filter both lists by search query.
  public var search: (@MainActor (String) -> Void)?
  /// Create a workflow draft, returning an error message or `nil`.
  public var create: (@MainActor (NewWorkflowDraft) async -> String?)?
  /// Whether `name` collides with an existing owned workflow.
  public var nameTaken: (@MainActor (String) -> Bool)?
  /// Open a workflow's detail page.
  public var open: (@MainActor (String) -> Void)?
  /// Start a run of a workflow.
  public var run: (@MainActor (String) -> Void)?
  /// Open New automation with the workflow preselected.
  public var createAutomation: (@MainActor (String) -> Void)?
  /// Clone a workflow into a new one.
  public var clone: (@MainActor (String) -> Void)?
  /// Begin delete confirmation for a workflow.
  public var delete: (@MainActor (String) -> Void)?
  /// Confirm deletion of a workflow.
  public var confirmDelete: (@MainActor (String) -> Void)?
  /// Retry checking dependent automations.
  public var retryDeleteCheck: (@MainActor () -> Void)?
  /// Dismiss delete confirmation.
  public var cancelDelete: (@MainActor () -> Void)?
  /// Retry loading owned workflows.
  public var retry: (@MainActor () -> Void)?
  /// Load next page of owned workflows.
  public var loadMore: (@MainActor () -> Void)?
  /// Retry loading shared workflows.
  public var retryShared: (@MainActor () -> Void)?
  /// Load next page of shared workflows.
  public var loadMoreShared: (@MainActor () -> Void)?
  /// Dismiss ``WorkflowsViewState/actionError``.
  public var dismissError: (@MainActor () -> Void)?
  /// Creates empty actions.
  public init() {}
}
/// One step of a workflow or run, backed by ``PlanStep``, ``StepNode``, and ``RunStep``.
nonisolated public struct WorkflowStepState: Hashable, Sendable, Identifiable {
  /// Planned step from the core.
  public var step: PlanStep
  /// Layout node from ``layoutWorkflowSteps(steps:)``.
  public var node: StepNode
  /// Run-time state and menu action; `nil` for workflow definitions.
  public var runStep: RunStep?
  /// Plain-text preview of the step goal.
  public var goalPreview: String?
  /// Step id.
  public var id: String {
    get { step.id }
    set { (step.id, node.id) = (newValue, newValue) }
  }
  /// 1-based step number.
  public var number: Int { Int(node.number) }
  /// Step title.
  public var name: String { step.name }
  /// Markdown step description.
  public var goal: String? {
    get { step.goal }
    set { step.goal = newValue }
  }
  /// Step run-time state.
  public var state: StepState? { runStep?.state }
  /// Step run-time menu action.
  public var action: TaskMenuItem? {
    get {
      runStep?.action.flatMap { act in
        runStep?.actionTitle.map { TaskMenuItem(kind: act, title: $0) }
      }
    }
    set {
      guard var current = newValue == nil ? runStep : ensureRunStep() else { return }
      (current.action, current.actionTitle) = (newValue?.kind, newValue?.title)
      runStep = current
    }
  }
  /// 0-based layout row.
  public var row: Int { Int(node.row) }
  var halfColumn: Int { Int(node.halfColumn) }
  /// Creates a step from core layout and optional run state.
  public init(step: PlanStep, node: StepNode, runStep: RunStep? = nil) {
    (self.step, self.node, self.runStep) = (step, node, runStep)
    self.goalPreview = step.goal.map { markdownPreviewText(markdown: $0) }
  }
  private mutating func ensureRunStep() -> RunStep {
    if let runStep { return runStep }
    let created = RunStep(
      id: step.id, number: node.number, name: step.name, state: .waiting, goal: step.goal,
      action: nil, actionTitle: nil)
    runStep = created
    return created
  }
}
/// Workflow step graph backed by ``StepsLayout``.
nonisolated public struct WorkflowGraphState: Hashable, Sendable {
  /// Directed dependency edge.
  public typealias Edge = StepEdge
  /// Ordered workflow steps.
  public var steps: [WorkflowStepState]
  /// Core graph layout.
  public var layout: StepsLayout
  /// Transitive-reduced dependency edges.
  public var edges: [StepEdge] { layout.edges }
  /// Row count.
  public var rows: Int {
    get { Int(layout.rows) }
    set { layout.rows = UInt32(clamping: newValue) }
  }
  /// Maximum column count.
  public var columns: Int { Int(layout.columns) }
  /// Lays out `planSteps` and attaches optional `runSteps`.
  public init(steps planSteps: [PlanStep], runSteps: [RunStep] = []) {
    let layout = layoutWorkflowSteps(steps: planSteps)
    let (byID, running) = (planSteps.keyed(by: \.id), runSteps.keyed(by: \.id))
    self.steps = layout.nodes.compactMap { node in
      byID[node.id].map { WorkflowStepState(step: $0, node: node, runStep: running[$0.id]) }
    }
    self.layout = layout
  }
}
/// Plan run control state.
public typealias WorkflowRunControl = PlanRunControl
/// Starter session reference for a workflow run.
public typealias WorkflowRunStarterState = OmnigentCoreFFI.RunStarter
nonisolated extension RunStarter {
  /// Starter session id.
  public var sessionID: String { sessionId }
  /// Creates a starter using UI property names.
  public init(sessionID: String, title: String) { self.init(sessionId: sessionID, title: title) }
}
/// One run row of a workflow.
nonisolated public struct WorkflowRunRowState: Hashable, Sendable, Identifiable {
  /// Run id.
  public var id: String
  /// Session id.
  public var sessionID: String
  /// Session title or `"Untitled session"`.
  public var title: String
  /// Run start timestamp.
  public var startedAt: Date
  /// Glyph state.
  public var glyph: StepState
  /// Single-line run status summary.
  public var stateLabel: String
  /// Whether the run waits for user attention.
  public var isWaiting = false
  /// Whether the run's session is archived.
  public var isArchived = false
  /// Parent session that launched this run, if any.
  public var startedBy: WorkflowRunStarterState?
  /// Stop, continue, or stopping control.
  public var control: WorkflowRunControl?
  /// Whether a Stop or Continue action is in flight.
  public var isActing = false
  /// Step states for this run.
  public var steps: [WorkflowStepState] = []
  /// Graph layout for this run.
  public var graph: WorkflowGraphState?
  /// Linked workflow id for descendant runs.
  public var workflowLinkID: String?
  /// Descendant workflow runs started below this run.
  public var descendants: WorkflowDescendantsState?
  /// Creates a workflow run row.
  public init(
    id: String, sessionID: String, title: String, startedAt: Date, glyph: StepState,
    stateLabel: String
  ) {
    (self.id, self.sessionID, self.title, self.startedAt) = (id, sessionID, title, startedAt)
    (self.glyph, self.stateLabel) = (glyph, stateLabel)
  }
}
/// Descendant workflow runs listed under a parent run.
nonisolated public struct WorkflowDescendantsState: Hashable, Sendable {
  /// Section header label (e.g. `"Ran 3 workflows"`).
  public var label: String
  /// Whether the section starts expanded.
  public var startsOpen: Bool
  /// Loaded descendant run rows.
  public var rows: [WorkflowRunRowState]
  /// Whether more descendant runs can be loaded.
  public var hasMore = false
  /// Whether another page is loading.
  public var isLoadingMore = false
  /// Creates descendant runs state.
  public init(label: String, startsOpen: Bool, rows: [WorkflowRunRowState]) {
    (self.label, self.startsOpen, self.rows) = (label, startsOpen, rows)
  }
}
/// Automation row linked to a workflow.
nonisolated public struct WorkflowAutomationRowState: Hashable, Sendable, Identifiable {
  /// Automation id.
  public var id: String
  /// Automation name.
  public var name: String
  /// Whether the automation is paused.
  public var isPaused: Bool
  /// Schedule or trigger summary line.
  public var schedule: String
  /// Last run summary line.
  public var lastRun: String?
  /// Whether the last run failed.
  public var lastRunFailed = false
  /// Creates a workflow automation row.
  public init(id: String, name: String, isPaused: Bool, schedule: String) {
    (self.id, self.name, self.isPaused, self.schedule) = (id, name, isPaused, schedule)
  }
}
/// Loading wrapper for a workflow detail section.
nonisolated public enum WorkflowSectionLoad<Row: Hashable & Sendable>: Hashable, Sendable {
  case loading
  case loaded([Row])
  case failed(String)
}
/// Share button presentation on a workflow detail page.
nonisolated public enum WorkflowShareButton: Hashable, Sendable {
  case enabled
  case disabled(String)
}
/// Workflow detail page view state.
nonisolated public struct WorkflowDetailState: Hashable, Sendable {
  /// Workflow id.
  public var id: String
  /// Workflow name.
  public var name: String
  /// Saved description.
  public var description: String
  /// Whether this workflow has no saved plan yet.
  public var isDraft = false
  /// Owner name when shared with the caller.
  public var sharedBy: String?
  /// Whether Run and Create automation are allowed.
  public var canRun = false
  /// Share button state; `nil` hides Share.
  public var share: WorkflowShareButton?
  /// Whether a clone is in flight.
  public var isCloning = false
  /// Whether the server supports automations.
  public var offersAutomations = false
  /// Proposed updated description from the planner.
  public var proposedDescription: String?
  /// Whether the proposed description is selected.
  public var usesProposedDescription = false
  /// Displayed step graph (proposal or saved plan).
  public var graph: WorkflowGraphState?
  /// Whether the proposal differs from the saved plan.
  public var hasUnsavedPlan = false
  /// Whether saving the plan is in flight.
  public var isSavingPlan = false
  /// Last plan save failure message.
  public var planError: String?
  /// Error loading the planning chat's proposal.
  public var proposalError: String?
  /// Automations running this workflow; `nil` hides the section.
  public var automations: WorkflowSectionLoad<WorkflowAutomationRowState>?
  /// Runs of this workflow, newest first; `nil` hides the section.
  public var runs: WorkflowSectionLoad<WorkflowRunRowState>?
  /// Whether more runs can be loaded.
  public var hasMoreRuns = false
  /// Whether more runs are loading.
  public var isLoadingMoreRuns = false
  /// Whether a planning session exists.
  public var hasPlanningSession = false
  /// Last action failure message.
  public var actionError: String?
  /// Whether the caller has read-only access.
  public var isReadOnly: Bool { sharedBy != nil }
  /// Creates workflow detail state.
  public init(id: String, name: String, description: String) {
    (self.id, self.name, self.description) = (id, name, description)
  }
}
/// Actions for a workflow detail page; `nil` hides the corresponding control.
public struct WorkflowDetailActions {
  /// Return to the Workflows list.
  public var back: (@MainActor () -> Void)?
  /// Start a run.
  public var run: (@MainActor () -> Void)?
  /// Open New automation with this workflow.
  public var createAutomation: (@MainActor () -> Void)?
  /// Clone this workflow.
  public var clone: (@MainActor () -> Void)?
  /// Delete this workflow.
  public var delete: (@MainActor () -> Void)?
  /// Open the share sheet.
  public var share: (@MainActor () -> Void)?
  /// Open or focus the planning chat.
  public var editPlan: (@MainActor () -> Void)?
  /// Close the planning chat.
  public var closePlanner: (@MainActor () -> Void)?
  /// Apply the proposed plan.
  public var savePlan: (@MainActor () -> Void)?
  /// Choose proposed (`true`) or current (`false`) description.
  public var chooseProposedDescription: (@MainActor (Bool) -> Void)?
  /// Save an edited description, returning an error or `nil`.
  public var saveDescription: (@MainActor (String) async -> String?)?
  /// Retry reading the planning chat's proposal.
  public var retryProposal: (@MainActor () -> Void)?
  /// Open a session by id.
  public var openSession: (@MainActor (String) -> Void)?
  /// Open a session's Tasks tab at a step.
  public var openTask: (@MainActor (String, String) -> Void)?
  /// Open an automation's detail page.
  public var openAutomation: (@MainActor (String) -> Void)?
  /// Open another workflow's detail page.
  public var openWorkflow: (@MainActor (String) -> Void)?
  /// Stop or continue a run by id.
  public var runControl: (@MainActor (String, WorkflowRunControl) -> Void)?
  /// Perform a task action on a run step.
  public var taskAction: (@MainActor (String, String, TaskAction) -> Void)?
  /// Load older runs.
  public var loadMoreRuns: (@MainActor () -> Void)?
  /// Load more descendant runs under a run id.
  public var loadMoreDescendants: (@MainActor (String) -> Void)?
  /// Clear ``WorkflowDetailState/actionError``.
  public var dismissError: (@MainActor () -> Void)?
  /// Creates empty actions.
  public init() {}
}
/// Payload sent when running a workflow from the composer or Tasks tab.
nonisolated public struct RunWorkflowRequest: Hashable, Sendable {
  /// New workflow description or additional details for a saved workflow.
  public var description: String
  /// Whether to review the plan before executing.
  public var reviewPlanFirst: Bool
  /// Target saved workflow id, or `nil` for a new workflow.
  public var savedWorkflowID: String?
  /// Creates a run-workflow request.
  public init(description: String, reviewPlanFirst: Bool, savedWorkflowID: String?) {
    (self.description, self.reviewPlanFirst) = (description, reviewPlanFirst)
    self.savedWorkflowID = savedWorkflowID
  }
}
/// Filtered saved workflows offered by the Run a workflow picker.
nonisolated public struct RunWorkflowChoices: Hashable, Sendable {
  /// Matching saved workflows with plans.
  public var rows: [WorkflowRowState] = []
  /// Whether any runnable saved workflow exists.
  public var hasAny = false
  /// Whether more workflows can be loaded.
  public var hasMore = false
  /// Whether more workflows are loading.
  public var isLoadingMore = false
  /// Creates empty workflow choices.
  public init() {}
}
/// Source powering Run a workflow from the composer or Tasks tab.
public struct WorkflowRunSource {
  /// Return matching saved workflow choices for a search string.
  public var choices: @MainActor (String) -> RunWorkflowChoices
  /// Load next page of workflows.
  public var loadMore: (@MainActor () -> Void)?
  /// Refresh workflows when the picker opens.
  public var refresh: @MainActor () -> Void
  /// Reason the session cannot send a run now, if any.
  public var blockedReason: @MainActor () -> String?
  /// Send the workflow run request.
  public var run: @MainActor (RunWorkflowRequest) -> Void
  /// Initial draft text for a new workflow's description.
  public var draft: @MainActor () -> String
  /// Creates a workflow run source.
  public init(
    choices: @escaping @MainActor (String) -> RunWorkflowChoices,
    loadMore: (@MainActor () -> Void)? = nil, refresh: @escaping @MainActor () -> Void = {},
    blockedReason: @escaping @MainActor () -> String? = { nil },
    run: @escaping @MainActor (RunWorkflowRequest) -> Void,
    draft: @escaping @MainActor () -> String = { "" }
  ) {
    (self.choices, self.loadMore, self.refresh) = (choices, loadMore, refresh)
    (self.blockedReason, self.run, self.draft) = (blockedReason, run, draft)
  }
}
/// Source powering Save as workflow from the Tasks tab.
public struct WorkflowSaveSource {
  /// Initial workflow name from the current plan.
  public var initialName: String
  /// Reason Save as workflow is disabled, if any.
  public var disabledReason: String?
  /// Reason the session cannot send the request now, if any.
  public var blockedReason: @MainActor () -> String?
  /// Ask the agent to save the plan under the given name.
  public var save: @MainActor (String) -> Void
  /// Creates a workflow save source.
  public init(
    initialName: String, disabledReason: String? = nil,
    blockedReason: @escaping @MainActor () -> String? = { nil },
    save: @escaping @MainActor (String) -> Void
  ) {
    (self.initialName, self.disabledReason) = (initialName, disabledReason)
    (self.blockedReason, self.save) = (blockedReason, save)
  }
}
/// How the sidebar orders projects.
nonisolated public enum ProjectSort: String, Hashable, Sendable, CaseIterable {
  case alphabetical, manual
  /// Menu display title.
  public var title: String { self == .alphabetical ? "Alphabetically" : "Manual order" }
}
/// Target position in a project's Move submenu.
nonisolated public enum ProjectMove: String, Hashable, Sendable, CaseIterable, Identifiable {
  case upOne, downOne, top, bottom
  /// Stable identifier.
  public var id: String { rawValue }
  /// Menu display title.
  public var title: String {
    self == .upOne
      ? "Move up"
      : self == .downOne ? "Move down" : self == .top ? "Move to top" : "Move to bottom"
  }
}
extension SessionProject {
  /// Returns `projects` with `id` moved according to `move`, or empty if unchanged.
  public static func moved(_ projects: [Self], id: String, _ move: ProjectMove) -> [Self] {
    projects.moved(id, move)
  }
}
/// One choice in a Project settings picker.
nonisolated public struct ProjectSettingsChoice: Hashable, Sendable, Identifiable {
  /// Stored option value.
  public var id: String
  /// Display label.
  public var title: String
  /// Whether the selected host reports this choice cannot run.
  public var isDisabled: Bool
  /// Creates a picker choice.
  public init(id: String, title: String, isDisabled: Bool = false) {
    (self.id, self.title, self.isDisabled) = (id, title, isDisabled)
  }
}
/// Editable Project settings fields backed by ``ProjectSettings``.
@dynamicMemberLookup
nonisolated public struct ProjectSettingsDraft: Hashable, Sendable, CoreRecordWrapping {
  /// Underlying core project settings record.
  public var settings: ProjectSettings
  /// Core key path for dynamic member lookup.
  public static var coreKeyPath: WritableKeyPath<Self, ProjectSettings> { \.settings }
  /// Selected host id.
  public var hostID: String? {
    get { settings.hostId }
    set { settings.hostId = newValue }
  }
  /// Working directory on the host.
  public var workspace: String {
    get { settings.workspace ?? "" }
    set { settings.workspace = newValue }
  }
  /// Whether each session starts in a fresh worktree.
  public var useWorktree: Bool {
    get { settings.useWorktree ?? false }
    set { settings.useWorktree = newValue }
  }
  /// Base branch for new worktrees.
  public var baseBranch: String {
    get { settings.baseBranch ?? "" }
    set { settings.baseBranch = newValue }
  }
  /// Selected agent id.
  public var agentID: String? {
    get { settings.agentId }
    set { settings.agentId = newValue }
  }
  /// Creates a draft from stored settings, applying `alwaysUseWorktree` when unset.
  public init(_ settings: ProjectSettings, alwaysUseWorktree: Bool = false) {
    var resolved = settings
    (resolved.workspace, resolved.useWorktree, resolved.baseBranch) = (
      settings.workspace ?? "", settings.useWorktree ?? alwaysUseWorktree, settings.baseBranch ?? ""
    )
    self.settings = resolved
  }
  /// Creates an empty draft.
  public init() {
    settings = ProjectSettings(
      hostId: nil, workspace: "", useWorktree: false, baseBranch: "", agentId: nil, model: nil,
      effort: nil)
  }
}
/// Project settings sheet view state.
nonisolated public struct ProjectSettingsViewState: Hashable, Sendable {
  /// Load state of stored project settings.
  public enum Phase: Hashable, Sendable {
    case loading, loaded
    case failed(String)
  }
  /// Project display name.
  public var projectName: String
  /// Load phase.
  public var phase: Phase
  /// Available host choices.
  public var hosts: [ProjectSettingsChoice] = []
  /// Whether the chosen host takes a directory path.
  public var hostTakesFolder = false
  /// Selected online host supporting folder browsing.
  public var browsableHost: ProjectSettingsChoice?
  /// Available agent choices.
  public var agents: [ProjectSettingsChoice] = []
  /// Whether the Model picker shows.
  public var showsModel = false
  /// Available model choices.
  public var models: [ProjectSettingsChoice] = []
  /// Whether the Effort picker shows.
  public var showsEffort = false
  /// Available effort choices.
  public var efforts: [ProjectSettingsChoice] = []
  /// Whether a save is in flight.
  public var isSaving = false
  /// Last save error message.
  public var saveError: String?
  /// Creates project settings state.
  public init(projectName: String, phase: Phase) {
    (self.projectName, self.phase) = (projectName, phase)
  }
}
/// Actions for the Project settings sheet.
public struct ProjectSettingsActions {
  /// Save the draft settings.
  public var save: @MainActor () -> Void
  /// Close without saving.
  public var cancel: @MainActor () -> Void
  /// Browse a directory on the selected host.
  public var browse:
    (@MainActor (String, String?) async -> Result<FolderListing, FolderBrowseError>)?
  /// Creates project settings actions.
  public init(
    save: @escaping @MainActor () -> Void, cancel: @escaping @MainActor () -> Void,
    browse: (@MainActor (String, String?) async -> Result<FolderListing, FolderBrowseError>)? = nil
  ) { (self.browse, self.save, self.cancel) = (browse, save, cancel) }
}
/// One lane on a project board, left to right.
public typealias ProjectBoardLane = BoardLane
/// Load phase of a project board's sessions.
public typealias ProjectBoardPhase = SessionListPhase
nonisolated extension BoardLane {
  /// All lanes in display order.
  public static let allCases: [Self] = [.draft, .needsAttention, .working, .unread, .done]
  private static let info: [Self: (raw: String, symbol: String)] = [
    .draft: ("draft", "pencil"), .needsAttention: ("needsAttention", "exclamationmark.bubble"),
    .working: ("working", "circle.dotted.circle"), .unread: ("unread", "envelope.badge"),
    .done: ("done", "checkmark.circle"),
  ]
  /// The lane itself.
  public var id: Self { self }
  /// Stable identifier suffix.
  public var rawValue: String { Self.info[self]?.raw ?? "done" }
  /// Display title.
  public var title: String { boardLaneTitle(lane: self) }
  /// SF Symbol for the lane.
  public var systemImage: String { Self.info[self]?.symbol ?? "checkmark.circle" }
}
/// One card on a project board (a session or session family).
nonisolated public struct ProjectBoardCard: Hashable, Sendable, Identifiable {
  /// Representative session summary.
  public var session: OmnigentUIComponents.SessionSummary
  /// Row metadata (harness, environment, repo, branch, draft).
  public var info: SessionRowInfo
  /// All represented session ids, head first.
  public var memberIDs: [String]
  /// Assigned board lane.
  public var lane: ProjectBoardLane
  /// Whether any member is unread.
  public var isUnread: Bool
  /// Pending decision count.
  public var requests: Int
  /// Cached opening snippet of the latest reply.
  public var preview: String?
  /// Representative session id.
  public var id: String { session.id }
  var nestedCount: Int { max(0, memberIDs.count - 1) }
  /// Creates a project board card.
  public init(
    session: OmnigentUIComponents.SessionSummary, info: SessionRowInfo = SessionRowInfo(),
    memberIDs: [String] = [], lane: ProjectBoardLane, isUnread: Bool = false, requests: Int = 0,
    preview: String? = nil
  ) {
    (self.session, self.info) = (session, info)
    self.memberIDs = memberIDs.isEmpty ? [session.id] : memberIDs
    (self.lane, self.isUnread, self.requests, self.preview) = (lane, isUnread, requests, preview)
  }
}
/// One lane and its filtered cards on a project board.
nonisolated public struct ProjectBoardColumn: Hashable, Sendable, Identifiable {
  /// Lane kind.
  public var lane: ProjectBoardLane
  /// Cards in lane order.
  public var cards: [ProjectBoardCard]
  /// Stable identifier.
  public var id: ProjectBoardLane { lane }
  /// Creates a board column.
  public init(lane: ProjectBoardLane, cards: [ProjectBoardCard] = []) {
    (self.lane, self.cards) = (lane, cards)
  }
}
/// Project board view state.
nonisolated public struct ProjectBoardViewState: Hashable, Sendable {
  /// Displayed project.
  public var project: SessionProject
  /// Lanes left to right.
  public var columns: [ProjectBoardColumn]
  /// Session load phase.
  public var phase: ProjectBoardPhase
  /// Whether more sessions exist on the server.
  public var hasMore = false
  /// Whether the next page is loading.
  public var isLoadingMore = false
  /// Current search filter text.
  public var filter = ""
  /// Visible row detail fields.
  public var details: Set<SessionRowDetail> = [.updated]
  /// Leading harness icon style.
  public var harnessIcon = HarnessIconStyle.default
  /// Newly arrived card ids to highlight briefly.
  public var arrivals: Set<String> = []
  /// Session id shown in quick view beside the lanes.
  public var quickViewID: String?
  /// Whether the floating new-session composer is shown.
  public var isComposerShown = false
  /// Projects available as move targets.
  public var projects: [SessionProject] = []
  /// Reference clock for relative times; `nil` follows current time.
  public var now: Date?
  /// Creates project board view state.
  public init(
    project: SessionProject,
    columns: [ProjectBoardColumn] = ProjectBoardLane.allCases.map { ProjectBoardColumn(lane: $0) },
    phase: ProjectBoardPhase = .loaded
  ) { (self.project, self.columns, self.phase) = (project, columns, phase) }
  var emptyLabel: String {
    filter.trimmingCharacters(in: .whitespaces).isEmpty ? "No sessions" : "No matching sessions"
  }
  /// Finds the card with `id` in any lane.
  public func card(_ id: String) -> ProjectBoardCard? {
    columns.lazy.flatMap(\.cards).first { $0.id == id }
  }
  var openingLane: ProjectBoardLane { columns.first { !$0.cards.isEmpty }?.lane ?? .draft }
}
/// Actions for a project board; `nil` hides or disables the corresponding control.
public struct ProjectBoardActions {
  /// Open a card's session in full.
  public var open: @MainActor (String) -> Void
  /// Open or close a session in quick view.
  public var quickView: (@MainActor (String?) -> Void)?
  /// Update the search filter text.
  public var setFilter: (@MainActor (String) -> Void)?
  /// Whether a card may drop from the first lane onto the second.
  public var accepts: @MainActor (ProjectBoardLane, ProjectBoardLane) -> Bool = { _, _ in false }
  /// Handle dropping a card onto an accepted lane.
  public var drop: (@MainActor (ProjectBoardCard, ProjectBoardLane) -> Void)?
  /// Mark a card read (`false`) or unread (`true`).
  public var setUnread: (@MainActor (ProjectBoardCard, Bool) -> Void)?
  /// Load the latest reply preview for a card.
  public var loadPreview: (@MainActor (ProjectBoardCard) async -> Void)?
  /// Load the next page of project sessions.
  public var loadMore: (@MainActor () -> Void)?
  /// Retry loading project sessions after failure.
  public var retry: (@MainActor () -> Void)?
  /// Toggle the floating new-session composer.
  public var toggleComposer: (@MainActor () -> Void)?
  /// Session row menu actions for each card.
  public var sessions = SessionListActions()
  /// Creates project board actions.
  public init(open: @escaping @MainActor (String) -> Void) { self.open = open }
}
/// Task step status.
public typealias TaskState = OmnigentCoreFFI.StepState
/// Task menu action verb.
public typealias TaskMenuAction = OmnigentCoreFFI.TaskAction
/// Detail line under a task name.
public typealias TaskDetailLine = OmnigentCoreFFI.TaskDetail
/// One status entry in a task's history.
public typealias TaskHistoryLine = OmnigentCoreFFI.TaskHistoryEntry
/// Status count item after the tasks summary.
public typealias TaskCountLine = OmnigentCoreFFI.TaskCount
/// One task row in the Tasks tab.
public typealias TaskRowState = OmnigentCoreFFI.TaskRow
/// Task list and summary for the Tasks tab.
public typealias TaskListState = OmnigentCoreFFI.TasksView
nonisolated extension TaskAction {
  private static let rawValues: [Self: String] = [
    .run: "run", .`continue`: "resume", .proceed: "proceed", .retry: "retry", .stop: "stop",
  ]
  /// Continue a stopped task.
  public static var resume: Self { .`continue` }
  /// Stable identifier matching web action verbs.
  public var rawValue: String { Self.rawValues[self] ?? "stop" }
}
nonisolated extension TaskDetail {
  /// Plain detail text.
  public static func text(_ text: String) -> Self { .text(text: text) }
  /// Elapsed start timestamp with optional detail text.
  public static func started(since: Date, text: String?) -> Self {
    .started(at: since.unixSeconds, text: text)
  }
}
nonisolated extension TaskHistoryEntry: @retroactive Identifiable {
  /// Mapped task step state.
  public var state: TaskState {
    status == .started
      ? .running : status == .done ? .done : status == .needsInput ? .needsInput : .failed
  }
  /// Timestamp when this history status was recorded.
  public var date: Date { createdAt.unixDate }
}
nonisolated extension TaskRow: @retroactive Identifiable {
  /// Whether this row comes from the agent's native todo list.
  public var isNative: Bool {
    get { native }
    set { native = newValue }
  }
  var endedDate: Date? {
    get { endedAt?.unixDate }
    set { endedAt = newValue?.unixSeconds }
  }
  var runningSince: Date? {
    get { countsUp ? startedAt?.unixDate : nil }
    set { (startedAt, countsUp) = (newValue?.unixSeconds, newValue != nil) }
  }
  /// Primary menu item offered for this task.
  public var menuItem: TaskMenuItem? {
    get { action.flatMap { act in actionTitle.map { TaskMenuItem(kind: act, title: $0) } } }
    set { (action, actionTitle) = (newValue?.kind, newValue?.title) }
  }
  var markerRowID: String? { markerId }
  var dependsOn: [String] { dependsOnNames }
}
nonisolated extension TasksView {
  var updatedDate: Date? { updatedAt?.unixDate }
  /// Whether a plan stop is winding down.
  public var isStopping: Bool {
    get { stopping }
    set { stopping = newValue }
  }
}
/// Task menu item pairing an action with its display title.
nonisolated public struct TaskMenuItem: Hashable, Sendable {
  /// Action kind.
  public var kind: TaskMenuAction
  /// Button or menu title.
  public var title: String
  /// Creates a task menu item.
  public init(kind: TaskMenuAction, title: String) { (self.kind, self.title) = (kind, title) }
}
/// Load state for the Tasks tab.
nonisolated public enum TasksPanelState: Hashable, Sendable {
  case loading
  case failed(String)
  case empty
  case loaded(TaskListState)
}
/// Content and callbacks for the Tasks tab.
public struct TasksPanelContent {
  /// Current panel load state.
  public var state: TasksPanelState
  /// Maps each task's `markerId` to its transcript row id.
  public var markerRows: [String: String]?
  /// Task id to scroll to and flash; cleared via ``shown``.
  public var taskToShow: String?
  /// Execute a task menu action.
  public var perform: @MainActor (TaskMenuAction, TaskRowState) -> Void
  /// Stop the active plan.
  public var stop: @MainActor () -> Void
  /// Continue the paused plan.
  public var continuePlan: @MainActor () -> Void
  /// Scroll the chat transcript to a marker row id.
  public var showInChat: @MainActor (String) -> Void
  /// Retry loading the journal after failure.
  public var retry: @MainActor () -> Void
  /// Notify that ``taskToShow`` was scrolled into view.
  public var shown: @MainActor () -> Void
  /// Plan steps laid out as a workflow graph.
  public var graph: WorkflowGraphState?
  /// Source for Save as workflow; `nil` hides the control.
  public var saveAsWorkflow: WorkflowSaveSource?
  /// Source for Run a workflow on the empty tab; `nil` hides the control.
  public var runWorkflow: WorkflowRunSource?
  /// Current workflow run for descendant runs display.
  public var workflowRun: WorkflowRunRowState?
  /// Actions for descendant workflow runs.
  public var workflowRunActions = WorkflowDetailActions()
  /// Reload the session's workflow run while visible.
  public var loadWorkflowRun: (@MainActor () async -> Void)?
  func markerRowID(for row: TaskRowState) -> String? {
    row.markerId.flatMap { marker in markerRows.map { $0[marker] } ?? marker }
  }
  /// Creates Tasks panel content.
  public init(
    state: TasksPanelState, markerRows: [String: String]? = nil, taskToShow: String? = nil,
    perform: @escaping @MainActor (TaskMenuAction, TaskRowState) -> Void = { _, _ in },
    stop: @escaping @MainActor () -> Void = {}, continuePlan: @escaping @MainActor () -> Void = {},
    showInChat: @escaping @MainActor (String) -> Void = { _ in },
    retry: @escaping @MainActor () -> Void = {}, shown: @escaping @MainActor () -> Void = {}
  ) {
    (self.state, self.markerRows, self.taskToShow) = (state, markerRows, taskToShow)
    (self.perform, self.stop, self.continuePlan) = (perform, stop, continuePlan)
    (self.showInChat, self.retry, self.shown) = (showInChat, retry, shown)
  }
}
/// Live Tasks tab slot evaluated when the right panel draws.
public struct TasksSlot {
  /// Whether the Tasks tab is visible.
  public var isShown: @MainActor () -> Bool
  /// Evaluates current Tasks panel content.
  public var content: @MainActor () -> TasksPanelContent
  /// Creates a Tasks tab slot.
  public init(
    isShown: @escaping @MainActor () -> Bool = { true },
    content: @escaping @MainActor () -> TasksPanelContent
  ) { (self.isShown, self.content) = (isShown, content) }
}
/// Set of tasks currently listed in the Tasks tab, for chat task markers.
nonisolated public enum ListedTasks: Hashable, Sendable {
  case hidden
  case shown(Set<String>)
  /// Whether the Tasks tab is visible.
  public var isShown: Bool { self != .hidden }
  /// Whether `task` is currently listed.
  public func contains(_ task: String) -> Bool {
    if case .shown(let tasks) = self { tasks.contains(task) } else { false }
  }
}
/// Reference-stable link target connecting chat task markers to the Tasks tab.
public final class TaskMarkerLinks {
  /// Evaluates currently listed task ids.
  public var listed: @MainActor () -> ListedTasks
  /// Opens the Tasks tab, optionally focusing a task id.
  public var open: @MainActor (String?) -> Void
  /// Creates dynamic task marker links.
  public init(
    listed: @escaping @MainActor () -> ListedTasks = { .hidden },
    open: @escaping @MainActor (String?) -> Void = { _ in }
  ) { (self.listed, self.open) = (listed, open) }
  /// Creates task marker links for a fixed set of task ids.
  public convenience init(taskIDs: Set<String>, open: @escaping @MainActor (String?) -> Void) {
    self.init(listed: { .shown(taskIDs) }, open: open)
  }
}
