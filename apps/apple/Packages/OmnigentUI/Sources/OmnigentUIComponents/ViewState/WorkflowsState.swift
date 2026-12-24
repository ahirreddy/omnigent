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
    set {
      workflow.sharedWithMe = newValue != nil
      workflow.ownerDisplayName = newValue
    }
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

// MARK: - WorkflowDetailState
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
    set {
      step.id = newValue
      node.id = newValue
    }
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
      guard let action = runStep?.action, let title = runStep?.actionTitle else { return nil }
      return TaskMenuItem(kind: action, title: title)
    }
    set {
      if let newValue {
        var current = ensureRunStep()
        current.action = newValue.kind
        current.actionTitle = newValue.title
        runStep = current
      } else {
        runStep?.action = nil
        runStep?.actionTitle = nil
      }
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
  @discardableResult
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

// MARK: - WorkflowComposerState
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
