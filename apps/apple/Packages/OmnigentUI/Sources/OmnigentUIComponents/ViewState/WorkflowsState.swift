public import Foundation
public import OmnigentCoreFFI

/// One saved workflow row in the Workflows list, backed by ``SavedWorkflow``.
@dynamicMemberLookup
nonisolated public struct WorkflowRowState: Hashable, Sendable, Identifiable, CoreRecordWrapping {
  var workflow: SavedWorkflow
  var isBusy: Bool
  /// Core key path for dynamic member lookup.
  public static var coreKeyPath: WritableKeyPath<Self, SavedWorkflow> { \.workflow }
  /// Workflow id.
  public var id: String { workflow.id }
  var sharedBy: String? {
    get { workflow.sharedWithMe ? (workflow.ownerDisplayName ?? "someone else") : nil }
    set { (workflow.sharedWithMe, workflow.ownerDisplayName) = (newValue != nil, newValue) }
  }
  var isReadOnly: Bool { workflow.sharedWithMe }
  /// Creates a row from a core workflow record.
  public init(_ workflow: SavedWorkflow, isBusy: Bool = false) {
    (self.workflow, self.isBusy) = (workflow, isBusy)
  }
}
/// Paginated workflow list (owned or shared).
public typealias WorkflowListState = PagedListViewState<WorkflowRowState>
/// Workflows page view state.
nonisolated public struct WorkflowsViewState: Hashable, Sendable {
  var yours: WorkflowListState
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
  var name: String {
    switch self {
    case .checking(_, let name), .checkFailed(_, let name), .ready(_, let name, _): name
    }
  }
  var message: String {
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
    return
      "This workflow is used by \(automations.count == 1 ? "an automation" : "\(automations.count) automations")"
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
  var step: PlanStep
  var node: StepNode
  var runStep: RunStep?
  var goalPreview: String?
  /// Step id.
  public var id: String { step.id }
  var number: Int { Int(node.number) }
  var name: String { step.name }
  var goal: String? { step.goal }
  var state: StepState? { runStep?.state }
  var action: TaskMenuItem? {
    get {
      runStep?.action.flatMap { kind in runStep?.actionTitle.map { .init(kind: kind, title: $0) } }
    }
    set {
      if runStep == nil, let newValue {
        runStep = RunStep(
          id: step.id, number: node.number, name: step.name, state: .waiting, goal: step.goal,
          action: newValue.kind, actionTitle: newValue.title)
      } else {
        runStep?.action = newValue?.kind
        runStep?.actionTitle = newValue?.title
      }
    }
  }
  var row: Int { Int(node.row) }
  var halfColumn: Int { Int(node.halfColumn) }
  init(step: PlanStep, node: StepNode, runStep: RunStep? = nil) {
    (self.step, self.node, self.runStep) = (step, node, runStep)
    goalPreview = step.goal.map { markdownPreviewText(markdown: $0) }
  }
}
/// Workflow step graph backed by ``StepsLayout``.
nonisolated public struct WorkflowGraphState: Hashable, Sendable {
  typealias Edge = StepEdge
  /// Ordered workflow steps.
  public var steps: [WorkflowStepState]
  var layout: StepsLayout
  var edges: [StepEdge] { layout.edges }
  var rows: Int { Int(layout.rows) }
  var columns: Int { Int(layout.columns) }
  /// Lays out `planSteps` and attaches optional `runSteps`.
  public init(steps planSteps: [PlanStep], runSteps: [RunStep] = []) {
    let layout = layoutWorkflowSteps(steps: planSteps)
    let (byID, running) = (planSteps.keyed(by: \.id), runSteps.keyed(by: \.id))
    steps = layout.nodes.compactMap { node in
      byID[node.id].map { WorkflowStepState(step: $0, node: node, runStep: running[$0.id]) }
    }
    self.layout = layout
  }
}
/// Plan run control state.
public typealias WorkflowRunControl = PlanRunControl
nonisolated extension RunStarter {
  var sessionID: String { sessionId }
  init(sessionID: String, title: String) { self.init(sessionId: sessionID, title: title) }
}
/// One run row of a workflow.
nonisolated public struct WorkflowRunRowState: Hashable, Sendable, Identifiable {
  /// Run id.
  public var id: String
  var sessionID: String
  var title: String
  var startedAt: Date
  var glyph: StepState
  var stateLabel: String
  /// Whether the run waits for user attention.
  public var isWaiting = false
  /// Whether the run's session is archived.
  public var isArchived = false
  /// Parent session that launched this run, if any.
  public var startedBy: RunStarter?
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
  var label: String
  var startsOpen: Bool
  var rows: [WorkflowRunRowState]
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
  var name: String
  var isPaused: Bool
  var schedule: String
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
  var id: String
  var name: String
  var description: String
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
  var isReadOnly: Bool { sharedBy != nil }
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
  var choices: @MainActor (String) -> RunWorkflowChoices
  var loadMore: (@MainActor () -> Void)?
  var refresh: @MainActor () -> Void
  var blockedReason: @MainActor () -> String?
  var run: @MainActor (RunWorkflowRequest) -> Void
  var draft: @MainActor () -> String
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
  var initialName: String
  var disabledReason: String?
  var blockedReason: @MainActor () -> String?
  var save: @MainActor (String) -> Void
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
  var title: String { self == .alphabetical ? "Alphabetically" : "Manual order" }
}
nonisolated enum ProjectMove: String, Hashable, Sendable, CaseIterable, Identifiable {
  case upOne, downOne, top, bottom
  var id: String { rawValue }
  var title: String { pick("Move up", "Move down", "Move to top", "Move to bottom") }
}
extension SessionProject {
  static func moved(_ projects: [Self], id: String, _ move: ProjectMove) -> [Self] {
    projects.moved(id, move)
  }
}
/// One choice in a Project settings picker.
nonisolated public struct ProjectSettingsChoice: Hashable, Sendable, Identifiable {
  /// Stored option value.
  public var id: String
  var title: String
  var isDisabled: Bool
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
  var workspace: String {
    get { settings.workspace ?? "" }
    set { settings.workspace = newValue }
  }
  var useWorktree: Bool {
    get { settings.useWorktree ?? false }
    set { settings.useWorktree = newValue }
  }
  var baseBranch: String {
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
    resolved.workspace = settings.workspace ?? ""
    resolved.useWorktree = settings.useWorktree ?? alwaysUseWorktree
    resolved.baseBranch = settings.baseBranch ?? ""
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
  var projectName: String
  var phase: Phase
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
  var save: @MainActor () -> Void
  var cancel: @MainActor () -> Void
  var browse: (@MainActor (String, String?) async -> Result<FolderListing, FolderBrowseError>)?
  /// Creates project settings actions.
  public init(
    save: @escaping @MainActor () -> Void, cancel: @escaping @MainActor () -> Void,
    browse: (@MainActor (String, String?) async -> Result<FolderListing, FolderBrowseError>)? = nil
  ) { (self.browse, self.save, self.cancel) = (browse, save, cancel) }
}
typealias ProjectBoardLane = BoardLane
/// Load phase of a project board's sessions.
public typealias ProjectBoardPhase = SessionListPhase
nonisolated extension BoardLane {
  static let allCases: [Self] = [.draft, .needsAttention, .working, .unread, .done]
  var id: Self { self }
  var rawValue: String {
    pick(in: Self.allCases, "draft", "needsAttention", "working", "unread", "done")
  }
  var title: String { boardLaneTitle(lane: self) }
  var systemImage: String {
    pick(
      in: Self.allCases, "pencil", "exclamationmark.bubble", "circle.dotted.circle",
      "envelope.badge", "checkmark.circle")
  }
}
/// One card on a project board (a session or session family).
nonisolated public struct ProjectBoardCard: Hashable, Sendable, Identifiable {
  /// Representative session summary.
  public var session: OmnigentUIComponents.SessionSummary
  var info: SessionRowInfo
  /// All represented session ids, head first.
  public var memberIDs: [String]
  /// Assigned board lane.
  public var lane: BoardLane
  var isUnread: Bool
  var requests: Int
  var preview: String?
  /// Representative session id.
  public var id: String { session.id }
  var nestedCount: Int { max(0, memberIDs.count - 1) }
  /// Creates a project board card.
  public init(
    session: OmnigentUIComponents.SessionSummary, info: SessionRowInfo = SessionRowInfo(),
    memberIDs: [String] = [], lane: BoardLane, isUnread: Bool = false, requests: Int = 0,
    preview: String? = nil
  ) {
    (self.session, self.info) = (session, info)
    self.memberIDs = memberIDs.isEmpty ? [session.id] : memberIDs
    (self.lane, self.isUnread, self.requests, self.preview) = (lane, isUnread, requests, preview)
  }
}
/// One lane and its filtered cards on a project board.
nonisolated public struct ProjectBoardColumn: Hashable, Sendable, Identifiable {
  var lane: BoardLane
  var cards: [ProjectBoardCard]
  /// Stable identifier.
  public var id: BoardLane { lane }
  /// Creates a board column.
  public init(lane: BoardLane, cards: [ProjectBoardCard] = []) {
    (self.lane, self.cards) = (lane, cards)
  }
}
/// Project board view state.
nonisolated public struct ProjectBoardViewState: Hashable, Sendable {
  var project: SessionProject
  var columns: [ProjectBoardColumn]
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
  var now: Date?
  /// Creates project board view state.
  public init(
    project: SessionProject,
    columns: [ProjectBoardColumn] = [.draft, .needsAttention, .working, .unread, .done].map {
      ProjectBoardColumn(lane: $0)
    },
    phase: ProjectBoardPhase = .loaded
  ) { (self.project, self.columns, self.phase) = (project, columns, phase) }
  var emptyLabel: String {
    filter.trimmingCharacters(in: .whitespaces).isEmpty ? "No sessions" : "No matching sessions"
  }
  func card(_ id: String) -> ProjectBoardCard? {
    columns.lazy.flatMap(\.cards).first { $0.id == id }
  }
  var openingLane: BoardLane { columns.first { !$0.cards.isEmpty }?.lane ?? .draft }
}
/// Actions for a project board; `nil` hides or disables the corresponding control.
public struct ProjectBoardActions {
  var open: @MainActor (String) -> Void
  /// Open or close a session in quick view.
  public var quickView: (@MainActor (String?) -> Void)?
  /// Update the search filter text.
  public var setFilter: (@MainActor (String) -> Void)?
  /// Whether a card may drop from the first lane onto the second.
  public var accepts: @MainActor (BoardLane, BoardLane) -> Bool = { _, _ in false }
  /// Handle dropping a card onto an accepted lane.
  public var drop: (@MainActor (ProjectBoardCard, BoardLane) -> Void)?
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
typealias TaskState = OmnigentCoreFFI.StepState
typealias TaskMenuAction = OmnigentCoreFFI.TaskAction
typealias TaskDetailLine = OmnigentCoreFFI.TaskDetail
typealias TaskHistoryLine = OmnigentCoreFFI.TaskHistoryEntry
typealias TaskCountLine = OmnigentCoreFFI.TaskCount
typealias TaskRowState = OmnigentCoreFFI.TaskRow
typealias TaskListState = OmnigentCoreFFI.TasksView
nonisolated extension TaskAction {
  static var resume: Self { .`continue` }
  var rawValue: String {
    [.run: "run", .`continue`: "resume", .proceed: "proceed", .retry: "retry"][self] ?? "stop"
  }
}
nonisolated extension TaskDetail {
  static func text(_ text: String) -> Self { .text(text: text) }
  static func started(since: Date, text: String?) -> Self {
    .started(at: since.unixSeconds, text: text)
  }
}
nonisolated extension TaskHistoryEntry: @retroactive Identifiable {
  var state: StepState {
    [.started: .running, .done: .done, .needsInput: .needsInput][status] ?? .failed
  }
  var date: Date { createdAt.unixDate }
}
nonisolated extension TaskRow: @retroactive Identifiable {
  var isNative: Bool { native }
  var endedDate: Date? {
    get { endedAt?.unixDate }
    set { endedAt = newValue?.unixSeconds }
  }
  var runningSince: Date? {
    get { countsUp ? startedAt?.unixDate : nil }
    set { (startedAt, countsUp) = (newValue?.unixSeconds, newValue != nil) }
  }
  var menuItem: TaskMenuItem? {
    action.flatMap { kind in actionTitle.map { .init(kind: kind, title: $0) } }
  }
  var markerRowID: String? { markerId }
  var dependsOn: [String] { dependsOnNames }
}
nonisolated extension TasksView {
  var updatedDate: Date? { updatedAt?.unixDate }
  var isStopping: Bool {
    get { stopping }
    set { stopping = newValue }
  }
}
nonisolated struct TaskMenuItem: Hashable, Sendable {
  var kind: TaskAction
  var title: String
}
/// Load state for the Tasks tab.
nonisolated public enum TasksPanelState: Hashable, Sendable {
  case loading, empty
  case failed(String)
  case loaded(TasksView)
}
/// Content and callbacks for the Tasks tab.
public struct TasksPanelContent {
  /// Current panel load state.
  public var state: TasksPanelState
  var markerRows: [String: String]?
  /// Task id to scroll to and flash; cleared via ``shown``.
  public var taskToShow: String?
  /// Execute a task menu action.
  public var perform: @MainActor (TaskAction, TaskRow) -> Void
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
  func markerRowID(for row: TaskRow) -> String? {
    row.markerId.flatMap { marker in markerRows.map { $0[marker] } ?? marker }
  }
  /// Creates Tasks panel content.
  public init(
    state: TasksPanelState, markerRows: [String: String]? = nil, taskToShow: String? = nil,
    perform: @escaping @MainActor (TaskAction, TaskRow) -> Void = { _, _ in },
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
  var isShown: @MainActor () -> Bool
  var content: @MainActor () -> TasksPanelContent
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
  var isShown: Bool { self != .hidden }
  func contains(_ task: String) -> Bool {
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
  convenience init(taskIDs: Set<String>, open: @escaping @MainActor (String?) -> Void) {
    self.init(listed: { .shown(taskIDs) }, open: open)
  }
}
