public import Foundation
public import OmnigentCoreFFI

/// One saved workflow in the Workflows list (web `WorkflowRow`), backed directly by ``SavedWorkflow``.
nonisolated public struct WorkflowRowState: Hashable, Sendable, Identifiable {
  /// The saved workflow record from the core.
  public var workflow: SavedWorkflow
  /// A write for it is in flight.
  public var isBusy: Bool

  /// Id.
  public var id: String {
    get { workflow.id }
    set { workflow.id = newValue }
  }
  /// Name.
  public var name: String {
    get { workflow.name }
    set { workflow.name = newValue }
  }
  /// What it does and what a run needs.
  public var description: String {
    get { workflow.description }
    set { workflow.description = newValue }
  }
  /// It has no saved plan, so it can't run or start an automation yet.
  public var isDraft: Bool {
    get { workflow.isDraft }
    set { workflow.isDraft = newValue }
  }
  /// Whose it is, when someone shared it with the caller: they may run and clone it only.
  public var sharedBy: String? {
    get { workflow.sharedWithMe ? (workflow.ownerDisplayName ?? "someone else") : nil }
    set {
      workflow.sharedWithMe = newValue != nil
      workflow.ownerDisplayName = newValue
    }
  }

  /// The caller only reads it.
  public var isReadOnly: Bool { workflow.sharedWithMe }

  /// Creates a row from a core workflow record.
  public init(_ workflow: SavedWorkflow, isBusy: Bool = false) {
    self.workflow = workflow
    self.isBusy = isBusy
  }

  /// Creates a row from individual fields.
  public init(id: String, name: String, description: String) {
    self.workflow = SavedWorkflow(
      id: id, name: name, description: description, isDraft: false, sharedWithMe: false,
      ownerDisplayName: nil, shareable: false, createdAt: 0, updatedAt: 0)
    self.isBusy = false
  }
}

/// One of the page's lists: the caller's workflows, or those shared with them.
nonisolated public struct WorkflowListState: Hashable, Sendable {
  /// The rows matching the search, in the server's order.
  public var rows: [WorkflowRowState] = []
  /// The list has any workflow at all, whatever the search.
  public var hasAny = false
  /// The first page is being read.
  public var isLoading = false
  /// Why the list could not be read.
  public var loadError: String?
  /// More pages remain.
  public var hasMore = false
  /// A further page is being read.
  public var isLoadingMore = false

  /// Creates a list.
  public init() {}
}

/// The Workflows page (the web's `/workflows`).
nonisolated public struct WorkflowsViewState: Hashable, Sendable {
  /// The caller's workflows.
  public var yours: WorkflowListState
  /// The workflows shared with the caller; `nil` where the server doesn't share them.
  public var shared: WorkflowListState?
  /// Why the last action failed, until dismissed.
  public var actionError: String?
  /// A clone is in flight, so Clone waits.
  public var isCloning = false
  /// The server runs automations, so rows offer Create automation.
  public var offersAutomations = false
  /// The Delete confirmation to show, if any.
  public var deletePrompt: WorkflowDeletePrompt?

  /// Whether the caller has any workflow, theirs or shared, whatever the search.
  public var hasAnyWorkflow: Bool { yours.hasAny || shared?.hasAny == true }

  /// Creates the state.
  public init(yours: WorkflowListState, shared: WorkflowListState? = nil) {
    self.yours = yours
    self.shared = shared
  }
}

/// What New workflow asks: a name, and what the workflow should do.
nonisolated public struct NewWorkflowDraft: Hashable, Sendable {
  /// The name as typed.
  public var name = ""
  /// What it should do, as typed.
  public var description = ""

  /// An empty draft.
  public init() {}
}

/// The workflow a Delete confirmation is about, and what the check of its automations found.
nonisolated public enum WorkflowDeletePrompt: Hashable, Sendable, Identifiable {
  /// The automations that run it are being checked; Delete waits.
  case checking(id: String, name: String)
  /// The check failed; Delete waits for a retry.
  case checkFailed(id: String, name: String)
  /// Ready: the names of the automations that run it, which can't load it once it is gone.
  case ready(id: String, name: String, automations: [String])

  /// The workflow's id.
  public var id: String {
    switch self {
    case .checking(let id, _), .checkFailed(let id, _), .ready(let id, _, _): id
    }
  }

  /// The workflow's name.
  public var name: String {
    switch self {
    case .checking(_, let name), .checkFailed(_, let name), .ready(_, let name, _): name
    }
  }

  /// The confirmation's message (web `DeleteWorkflowDialog`).
  public var message: String {
    var text = "\u{201C}\(name)\u{201D} will be deleted. This cannot be undone."
    if case .ready(_, _, let automations) = self, !automations.isEmpty {
      let quoted = automations.map { "\u{201C}\($0)\u{201D}" }
      let names = TaskTimes.names(quoted)
      let which = automations.count == 1 ? "the automation" : "these automations"
      text +=
        "\n\nFuture runs of \(names) won\u{2019}t be able to load this workflow. Edit or delete \(which) first."
    }
    return text
  }

  /// The warning's title when automations run it.
  public var automationsTitle: String? {
    guard case .ready(_, _, let automations) = self, !automations.isEmpty else { return nil }
    return automations.count == 1
      ? "This workflow is used by an automation"
      : "This workflow is used by \(automations.count) automations"
  }
}

/// What the Workflows page can do. Missing actions hide their controls.
public struct WorkflowsActions {
  /// Narrow both lists to a search.
  public var search: (@MainActor (String) -> Void)?
  /// Saves a New workflow draft and opens it; resolves to why it failed, `nil` once saved.
  public var create: (@MainActor (NewWorkflowDraft) async -> String?)?
  /// Whether a name is one of the caller's workflows already.
  public var nameTaken: (@MainActor (String) -> Bool)?
  /// Opens a workflow's page.
  public var open: (@MainActor (String) -> Void)?
  /// Starts a run of a workflow.
  public var run: (@MainActor (String) -> Void)?
  /// Opens New automation with the workflow chosen.
  public var createAutomation: (@MainActor (String) -> Void)?
  /// Copies a workflow's plan into a new one.
  public var clone: (@MainActor (String) -> Void)?
  /// Asks to delete a workflow; the page then shows ``WorkflowsViewState/deletePrompt``.
  public var delete: (@MainActor (String) -> Void)?
  /// Deletes the workflow of the confirmation.
  public var confirmDelete: (@MainActor (String) -> Void)?
  /// Checks the confirmation's automations again.
  public var retryDeleteCheck: (@MainActor () -> Void)?
  /// Closes the confirmation.
  public var cancelDelete: (@MainActor () -> Void)?
  /// Reads the caller's list again.
  public var retry: (@MainActor () -> Void)?
  /// Reads the next page of the caller's list.
  public var loadMore: (@MainActor () -> Void)?
  /// Reads the shared list again.
  public var retryShared: (@MainActor () -> Void)?
  /// Reads the next page of the shared list.
  public var loadMoreShared: (@MainActor () -> Void)?
  /// Clears ``WorkflowsViewState/actionError``.
  public var dismissError: (@MainActor () -> Void)?

  /// No actions.
  public init() {}
}

// MARK: - WorkflowDetailState

/// One step of a workflow, or of a run, backed directly by ``PlanStep``, ``StepNode`` and ``RunStep``.
nonisolated public struct WorkflowStepState: Hashable, Sendable, Identifiable {
  /// The planned step from the core.
  public var step: PlanStep
  /// Its layout position from ``layoutWorkflowSteps(steps:)``.
  public var node: StepNode
  /// Its run-time state and menu action; `nil` for the workflow definition itself.
  public var runStep: RunStep?
  /// The description as one plain line, for its box.
  public var goalPreview: String?

  /// The step's id.
  public var id: String {
    get { step.id }
    set {
      step.id = newValue
      node.id = newValue
    }
  }
  /// Its place in the workflow, from 1.
  public var number: Int {
    get { Int(node.number) }
    set { node.number = UInt32(clamping: newValue) }
  }
  /// One line.
  public var name: String {
    get { step.name }
    set { step.name = newValue }
  }
  /// Its description in Markdown.
  public var goal: String? {
    get { step.goal }
    set { step.goal = newValue }
  }
  /// Where it stands in a run; `nil` for the workflow itself.
  public var state: StepState? {
    get { runStep?.state }
    set {
      if let newValue {
        if runStep == nil {
          runStep = RunStep(
            id: step.id, number: node.number, name: step.name, state: newValue, goal: step.goal,
            action: nil, actionTitle: nil)
        } else {
          runStep?.state = newValue
        }
      } else {
        runStep = nil
      }
    }
  }
  /// What its menu offers in a run.
  public var action: TaskMenuItem? {
    get {
      guard let action = runStep?.action, let title = runStep?.actionTitle else { return nil }
      return TaskMenuItem(kind: action, title: title)
    }
    set {
      if let newValue {
        if runStep == nil {
          runStep = RunStep(
            id: step.id, number: node.number, name: step.name, state: .waiting, goal: step.goal,
            action: newValue.kind, actionTitle: newValue.title)
        } else {
          runStep?.action = newValue.kind
          runStep?.actionTitle = newValue.title
        }
      } else {
        runStep?.action = nil
        runStep?.actionTitle = nil
      }
    }
  }
  /// Its row, from 0, in the core's layout.
  public var row: Int {
    get { Int(node.row) }
    set { node.row = UInt32(clamping: newValue) }
  }
  /// Its left edge in half columns, so each row centers under the widest.
  public var halfColumn: Int {
    get { Int(node.halfColumn) }
    set { node.halfColumn = UInt32(clamping: newValue) }
  }

  /// Creates a step from core layout and optional run state.
  public init(step: PlanStep, node: StepNode, runStep: RunStep? = nil) {
    self.step = step
    self.node = node
    self.runStep = runStep
    self.goalPreview = step.goal.map { markdownPreviewText(markdown: $0) }
  }

  /// Creates a step from individual values.
  public init(
    id: String, number: Int, name: String, goal: String? = nil, row: Int = 0, halfColumn: Int = 0
  ) {
    let step = PlanStep(id: id, name: name, goal: goal, dependsOn: [])
    let node = StepNode(
      id: id, number: UInt32(clamping: number), row: UInt32(clamping: row),
      halfColumn: UInt32(clamping: halfColumn))
    self.init(step: step, node: node)
  }
}

/// A workflow's steps as a graph, backed directly by ``StepsLayout``.
nonisolated public struct WorkflowGraphState: Hashable, Sendable {
  /// One arrow.
  public typealias Edge = StepEdge

  /// The steps, in the workflow's order.
  public var steps: [WorkflowStepState]
  /// The core's graph layout (edges, rows, columns).
  public var layout: StepsLayout

  /// The dependencies no other path already implies.
  public var edges: [StepEdge] {
    get { layout.edges }
    set { layout.edges = newValue }
  }
  /// How many rows.
  public var rows: Int {
    get { Int(layout.rows) }
    set { layout.rows = UInt32(clamping: newValue) }
  }
  /// How many columns the widest row has.
  public var columns: Int {
    get { Int(layout.columns) }
    set { layout.columns = UInt32(clamping: newValue) }
  }

  /// Lays out `planSteps` with ``layoutWorkflowSteps(steps:)`` and attaches any `runSteps`.
  public init(steps planSteps: [PlanStep], runSteps: [RunStep] = []) {
    let layout = layoutWorkflowSteps(steps: planSteps)
    let byID = Dictionary(planSteps.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    let running = Dictionary(runSteps.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    self.steps = layout.nodes.compactMap { node in
      guard let step = byID[node.id] else { return nil }
      return WorkflowStepState(step: step, node: node, runStep: running[step.id])
    }
    self.layout = layout
  }

  /// Creates a graph from precomputed steps and geometry.
  public init(steps: [WorkflowStepState], edges: [StepEdge], rows: Int, columns: Int) {
    self.steps = steps
    self.layout = StepsLayout(
      nodes: steps.map(\.node), edges: edges, rows: UInt32(clamping: rows),
      columns: UInt32(clamping: columns))
  }
}

/// What a plan's run button shows.
public typealias WorkflowRunControl = PlanRunControl

/// One run of a workflow: a session that ran it (web `WorkflowRunRow`).
nonisolated public struct WorkflowRunRowState: Hashable, Sendable, Identifiable {
  /// The run's id.
  public var id: String
  /// Its session.
  public var sessionID: String
  /// The session's title, or "Untitled session".
  public var title: String
  /// When it started.
  public var startedAt: Date
  /// Its glyph's state.
  public var glyph: StepState
  /// Its one line: "2 of 5 done", "Waiting for you".
  public var stateLabel: String
  /// It waits for the user, which the line shows in the attention color.
  public var isWaiting = false
  /// Its session is archived.
  public var isArchived = false
  /// The session that started it, when another did: its id and title.
  public var startedBy: WorkflowRunStarterState?
  /// Its stop, continue or "Stopping…" control.
  public var control: WorkflowRunControl?
  /// A Stop or Continue is in flight.
  public var isActing = false
  /// Its steps and where each stands.
  public var steps: [WorkflowStepState] = []
  /// Its graph, for View on the graph.
  public var graph: WorkflowGraphState?
  /// The workflow a run below another follows, which its row opens; `nil` otherwise.
  public var workflowLinkID: String?
  /// "Ran 3 workflows" and the runs below it; `nil` without any.
  public var descendants: WorkflowDescendantsState?

  /// Creates a row.
  public init(
    id: String, sessionID: String, title: String, startedAt: Date, glyph: StepState,
    stateLabel: String
  ) {
    self.id = id
    self.sessionID = sessionID
    self.title = title
    self.startedAt = startedAt
    self.glyph = glyph
    self.stateLabel = stateLabel
  }
}

/// The session that started a run ("Started by …").
nonisolated public struct WorkflowRunStarterState: Hashable, Sendable {
  /// Its id.
  public var sessionID: String
  /// Its title, or "Untitled session".
  public var title: String

  /// Creates a starter.
  public init(sessionID: String, title: String) {
    self.sessionID = sessionID
    self.title = title
  }
}

/// "Ran N workflows": the workflow runs below a run, each right after the run that started it.
nonisolated public struct WorkflowDescendantsState: Hashable, Sendable {
  /// "Ran 3 workflows".
  public var label: String
  /// One of them works or waits, so the list starts open.
  public var startsOpen: Bool
  /// The rows read so far.
  public var rows: [WorkflowRunRowState]
  /// More can be read.
  public var hasMore = false
  /// A further page is being read.
  public var isLoadingMore = false

  /// Creates the list.
  public init(label: String, startsOpen: Bool, rows: [WorkflowRunRowState]) {
    self.label = label
    self.startsOpen = startsOpen
    self.rows = rows
  }
}

/// An automation that runs the workflow (web `WorkflowAutomations`).
nonisolated public struct WorkflowAutomationRowState: Hashable, Sendable, Identifiable {
  /// The automation's id.
  public var id: String
  /// Its name.
  public var name: String
  /// It is paused.
  public var isPaused: Bool
  /// "Weekdays at 8:00 AM · Next run in 3 hours", or that a trigger runs when items match.
  public var schedule: String
  /// "Last run 2 hours ago", or that it failed; `nil` before any run.
  public var lastRun: String?
  /// The last run failed.
  public var lastRunFailed = false

  /// Creates a row.
  public init(id: String, name: String, isPaused: Bool, schedule: String) {
    self.id = id
    self.name = name
    self.isPaused = isPaused
    self.schedule = schedule
  }
}

/// A section that loads: its rows, or why it could not.
nonisolated public enum WorkflowSectionLoad<Row: Hashable & Sendable>: Hashable, Sendable {
  /// Being read.
  case loading
  /// Read.
  case loaded([Row])
  /// Could not be read.
  case failed(String)
}

/// How Share shows on a workflow's page.
nonisolated public enum WorkflowShareButton: Hashable, Sendable {
  /// Offered.
  case enabled
  /// Shown disabled, with why.
  case disabled(String)
}

/// A workflow's page (the web's `/workflows/:id`).
nonisolated public struct WorkflowDetailState: Hashable, Sendable {
  /// Id.
  public var id: String
  /// Name.
  public var name: String
  /// The description as saved.
  public var description: String
  /// It has no saved plan.
  public var isDraft = false
  /// Whose it is, when shared with the caller, who may run and clone it only.
  public var sharedBy: String?
  /// Run and Create automation are allowed: a saved plan with no unsaved proposal.
  public var canRun = false
  /// Share on this page; `nil` hides it.
  public var share: WorkflowShareButton?
  /// A clone is in flight.
  public var isCloning = false
  /// The server runs automations: Create automation and the Automations section show.
  public var offersAutomations = false
  /// A newer proposal's different description, which Save plan may apply.
  public var proposedDescription: String?
  /// The proposed description is chosen over the current one.
  public var usesProposedDescription = false
  /// The steps shown: the proposal's, else the saved plan's.
  public var graph: WorkflowGraphState?
  /// The proposal differs from the saved plan.
  public var hasUnsavedPlan = false
  /// Save plan is in flight.
  public var isSavingPlan = false
  /// Why the last Save plan failed.
  public var planError: String?
  /// Why the planning chat's proposal could not be read.
  public var proposalError: String?
  /// The automations that run it; `nil` hides the section.
  public var automations: WorkflowSectionLoad<WorkflowAutomationRowState>?
  /// Its runs, newest first; `nil` hides the section, as for a draft.
  public var runs: WorkflowSectionLoad<WorkflowRunRowState>?
  /// More runs can be read.
  public var hasMoreRuns = false
  /// A further page of runs is being read.
  public var isLoadingMoreRuns = false
  /// The planning chat beside the page: it has a session to show.
  public var hasPlanningSession = false
  /// Why the last action failed, until dismissed.
  public var actionError: String?

  /// The caller only reads it.
  public var isReadOnly: Bool { sharedBy != nil }

  /// Creates the state.
  public init(id: String, name: String, description: String) {
    self.id = id
    self.name = name
    self.description = description
  }
}

/// What a workflow's page can do. Missing actions hide their controls.
public struct WorkflowDetailActions {
  /// Back to the Workflows page.
  public var back: (@MainActor () -> Void)?
  /// Starts a run.
  public var run: (@MainActor () -> Void)?
  /// Opens New automation with this workflow.
  public var createAutomation: (@MainActor () -> Void)?
  /// Copies its plan into a new workflow.
  public var clone: (@MainActor () -> Void)?
  /// Deletes it, after the page confirms.
  public var delete: (@MainActor () -> Void)?
  /// Opens the share sheet.
  public var share: (@MainActor () -> Void)?
  /// Opens, or brings forward, the planning chat.
  public var editPlan: (@MainActor () -> Void)?
  /// Closes the planning chat.
  public var closePlanner: (@MainActor () -> Void)?
  /// Applies the proposal.
  public var savePlan: (@MainActor () -> Void)?
  /// Chooses the proposed description (`true`) or the current one.
  public var chooseProposedDescription: (@MainActor (Bool) -> Void)?
  /// Saves an edited description; resolves to why it failed, `nil` once handled.
  public var saveDescription: (@MainActor (String) async -> String?)?
  /// Reads the planning chat's proposal again.
  public var retryProposal: (@MainActor () -> Void)?
  /// Opens a session.
  public var openSession: (@MainActor (String) -> Void)?
  /// Opens a session's Tasks tab at a step.
  public var openTask: (@MainActor (String, String) -> Void)?
  /// Opens an automation's page.
  public var openAutomation: (@MainActor (String) -> Void)?
  /// Opens another workflow's page.
  public var openWorkflow: (@MainActor (String) -> Void)?
  /// Stops or continues a run, by its id.
  public var runControl: (@MainActor (String, WorkflowRunControl) -> Void)?
  /// A run's task action: its run id, the step id and what it asks.
  public var taskAction: (@MainActor (String, String, TaskAction) -> Void)?
  /// Reads older runs.
  public var loadMoreRuns: (@MainActor () -> Void)?
  /// Reads more runs below a run, by its id.
  public var loadMoreDescendants: (@MainActor (String) -> Void)?
  /// Clears ``WorkflowDetailState/actionError``.
  public var dismissError: (@MainActor () -> Void)?

  /// No actions.
  public init() {}
}

// MARK: - WorkflowComposerState

/// What Run a workflow sends (web `WorkflowRequest`).
nonisolated public struct RunWorkflowRequest: Hashable, Sendable {
  /// A new workflow's description, or a saved one's details for this run, trimmed.
  public var description: String
  /// The run starts with the user reviewing its plan.
  public var reviewPlanFirst: Bool
  /// The saved workflow to run; `nil` describes a new one.
  public var savedWorkflowID: String?

  /// Creates a request.
  public init(description: String, reviewPlanFirst: Bool, savedWorkflowID: String?) {
    self.description = description
    self.reviewPlanFirst = reviewPlanFirst
    self.savedWorkflowID = savedWorkflowID
  }
}

/// The saved workflows Run a workflow offers for a search (web `WorkflowPicker`).
nonisolated public struct RunWorkflowChoices: Hashable, Sendable {
  /// Those with a saved plan whose name matches, the caller's then those shared with them.
  public var rows: [WorkflowRowState] = []
  /// The caller has any saved workflow to pick at all.
  public var hasAny = false
  /// More can be read.
  public var hasMore = false
  /// A further page is being read.
  public var isLoadingMore = false

  /// Creates the choices.
  public init() {}
}

/// Run a workflow from the composer's Add menu or the Tasks tab: the saved workflows to pick,
/// and what a run sends. `nil` where the agent has no workflow skill or the server no workflows.
public struct WorkflowRunSource {
  /// The workflows matching a search.
  public var choices: @MainActor (String) -> RunWorkflowChoices
  /// Reads the next page of workflows.
  public var loadMore: (@MainActor () -> Void)?
  /// Reads the workflows again as the sheet opens, e.g. after the agent saved one.
  public var refresh: @MainActor () -> Void
  /// Why the session can't take the run now, if it can't.
  public var blockedReason: @MainActor () -> String?
  /// Sends the run.
  public var run: @MainActor (RunWorkflowRequest) -> Void
  /// The draft to start a new workflow's description from.
  public var draft: @MainActor () -> String

  /// Creates the source.
  public init(
    choices: @escaping @MainActor (String) -> RunWorkflowChoices,
    loadMore: (@MainActor () -> Void)? = nil, refresh: @escaping @MainActor () -> Void = {},
    blockedReason: @escaping @MainActor () -> String? = { nil },
    run: @escaping @MainActor (RunWorkflowRequest) -> Void,
    draft: @escaping @MainActor () -> String = { "" }
  ) {
    self.choices = choices
    self.loadMore = loadMore
    self.refresh = refresh
    self.blockedReason = blockedReason
    self.run = run
    self.draft = draft
  }
}

/// Save as workflow from the Tasks tab (web `SaveWorkflowDialog`).
public struct WorkflowSaveSource {
  /// The name to start from: the plan's.
  public var initialName: String
  /// Why Save as workflow is disabled, as for a saved workflow's run.
  public var disabledReason: String?
  /// Why the session can't take the request now, if it can't.
  public var blockedReason: @MainActor () -> String?
  /// Asks the agent to save the plan under a name.
  public var save: @MainActor (String) -> Void

  /// Creates the source.
  public init(
    initialName: String, disabledReason: String? = nil,
    blockedReason: @escaping @MainActor () -> String? = { nil },
    save: @escaping @MainActor (String) -> Void
  ) {
    self.initialName = initialName
    self.disabledReason = disabledReason
    self.blockedReason = blockedReason
    self.save = save
  }
}
