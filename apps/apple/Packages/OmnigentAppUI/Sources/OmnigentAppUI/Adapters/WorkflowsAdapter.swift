import Foundation
import Observation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

/// The Workflows page over ``WorkflowsStore`` (web `WorkflowsPage`): the caller's workflows and
/// those shared with them, New workflow, and each row's Run, Create automation, Clone and Delete;
/// a row opens the workflow's page in place.
struct WorkflowsAdapter: PageAdapter {
  let connection: ConnectionStore
  /// What the page opens elsewhere: sessions, automations and new runs.
  let routes: WorkflowRoutes
  var local = Fields()
  var identity: AnyHashable { ObjectIdentifier(connection) }

  @Observable final class Fields {
    var search = ""
    var detailID: String?
    var deletePrompt: WorkflowDeletePrompt?
  }

  func render(in page: PageAdapterContent<Self>) {
    guard let store = connection.workflows else {
      page.unavailable("Workflows are unavailable", symbol: "flowchart")
      return
    }
    let sharing = offered?.workflowSharing == true
    page.load("lists", key: sharing) { await store.loadLists(sharing: sharing) }
    if page.isVisible, let requested = store.requestedWorkflowID {
      store.requestedWorkflowID = nil
      local.detailID = requested
    }
    if let detailID = local.detailID {
      let adapter = WorkflowDetailAdapter(
        connection: connection, store: store, workflowID: detailID,
        routes: routes, back: { local.detailID = nil }, open: { local.detailID = $0 })
      page.show(adapter, id: detailID)
    } else {
      let state = WorkflowsMapping.list(
        store, offered: offered, search: local.search, deletePrompt: local.deletePrompt)
      page.show(WorkflowsView(state: state, actions: actions(store)), retain: true)
    }
  }

  private var offered: ServerPages? { connection.pages?.offered }

  private func actions(_ store: WorkflowsStore) -> WorkflowsActions {
    var actions = WorkflowsActions()
    let sharing = offered?.workflowSharing == true
    actions.search = { local.search = $0 }
    actions.create = { draft in
      switch await store.createDraft(name: draft.name, description: draft.description) {
      case .success: return nil
      case .failure(let error): return error.message
      }
    }
    actions.nameTaken = { workflowNameTaken(taken: WorkflowsMapping.takenNames(store), name: $0) }
    actions.open = { local.detailID = $0 }
    actions.run = { id in
      if let workflow = store.listed(id) { routes.run(workflow) }
    }
    if offered?.automations == true {
      actions.createAutomation = { id in
        if let workflow = store.listed(id) { routes.createAutomation(workflow) }
      }
    }
    actions.clone = { id in Task { await store.clone(id) } }
    actions.delete = { id in checkDelete(store, id: id) }
    actions.confirmDelete = { id in
      local.deletePrompt = nil
      Task { await store.delete(id) }
    }
    actions.retryDeleteCheck = {
      if let prompt = local.deletePrompt { checkDelete(store, id: prompt.id) }
    }
    actions.cancelDelete = { local.deletePrompt = nil }
    actions.retry = { Task { await store.loadOwned() } }
    actions.loadMore = { Task { await store.loadMoreOwned() } }
    if sharing {
      actions.retryShared = { Task { await store.loadShared() } }
      actions.loadMoreShared = { Task { await store.loadMoreShared() } }
    }
    actions.dismissError = { store.actionError = nil }
    return actions
  }

  /// Checks which automations run the workflow before Delete is offered, as the web's dialog
  /// does; automations off, there are none to check.
  private func checkDelete(_ store: WorkflowsStore, id: String) {
    let name = store.listed(id)?.name ?? ""
    guard let pages = connection.pages, offered?.automations == true else {
      local.deletePrompt = .ready(id: id, name: name, automations: [])
      return
    }
    local.deletePrompt = .checking(id: id, name: name)
    Task {
      await pages.loadAutomations()
      guard local.deletePrompt?.id == id else { return }
      if let automations = pages.automations.value {
        local.deletePrompt = .ready(
          id: id, name: name,
          automations: WorkflowsMapping.automationNames(automations, running: id))
      } else {
        local.deletePrompt = .checkFailed(id: id, name: name)
      }
    }
  }
}

/// Where the Workflows pages send the user beyond themselves.
struct WorkflowRoutes {
  /// Opens a session.
  var openSession: @MainActor (String) -> Void
  /// Opens a session's Tasks tab at a step.
  var openTask: @MainActor (String, String) -> Void
  /// Opens an automation's page.
  var openAutomation: @MainActor (String) -> Void
  /// Starts a run of a saved workflow: the new-session page, set to run it.
  var run: @MainActor (SavedWorkflow) -> Void
  /// Opens New automation with the workflow chosen.
  var createAutomation: @MainActor (SavedWorkflow) -> Void
  /// Starts the workflow's planning chat: the new-session page, set to plan it.
  var plan: @MainActor (WorkflowDetail) -> Void
  /// A session's chat for the planning panel.
  var chat: @MainActor (String) -> NativeView?
}

// MARK: - Mapping

/// Maps saved workflows from the core's records to the Workflows page and a workflow's page.
enum WorkflowsMapping {
  /// The Workflows page over `store`, narrowed to `search`.
  static func list(
    _ store: WorkflowsStore, offered: ServerPages?, search: String,
    deletePrompt: WorkflowDeletePrompt?
  ) -> WorkflowsViewState {
    var state = WorkflowsViewState(
      yours: list(
        store.owned, search: search, cursor: store.ownedCursor,
        isLoadingMore: store.isLoadingMoreOwned, busy: store.busyIDs))
    if offered?.workflowSharing == true {
      state.shared = list(
        store.shared, search: search, cursor: store.sharedCursor,
        isLoadingMore: store.isLoadingMoreShared, busy: store.busyIDs)
    }
    state.actionError = store.actionError?.message
    state.isCloning = store.isCloning
    state.offersAutomations = offered?.automations == true
    state.deletePrompt = deletePrompt
    return state
  }

  private static func list(
    _ load: CreationLoad<[SavedWorkflow]>, search: String, cursor: String?, isLoadingMore: Bool,
    busy: Set<String>
  ) -> WorkflowListState {
    var list = WorkflowListState()
    let all = load.value ?? []
    list.hasAny = !all.isEmpty
    list.rows = matchingWorkflows(workflows: all, query: search).map { row($0, busy: busy) }
    list.isLoading = load == .loading || load == .idle
    list.loadError = load.error?.message
    list.hasMore = cursor != nil
    list.isLoadingMore = isLoadingMore
    return list
  }

  static func row(_ workflow: SavedWorkflow, busy: Set<String> = []) -> WorkflowRowState {
    WorkflowRowState(workflow, isBusy: busy.contains(workflow.id))
  }

  /// The names New workflow refuses: the caller's own workflows'.
  static func takenNames(_ store: WorkflowsStore) -> [String] {
    (store.owned.value ?? []).map(\.name)
  }

  /// The names of the automations that run `workflowID`, in list order.
  static func automationNames(_ automations: [Automation], running workflowID: String) -> [String] {
    automations.filter { runsWorkflow($0, id: workflowID) }
      .map(\.name)
  }

  /// Stored associations name a schedule's workflow. Older tasks and trigger workers carry it in their prompt.
  private static func runsWorkflow(_ automation: Automation, id: String) -> Bool {
    if let stored = automation.workflowId { return stored == id }
    return promptRunsWorkflow(prompt: automation.prompt, workflowId: id)
  }

  // MARK: The steps

  /// `steps` as their graph, each with where it stands in a run, when given.
  static func graph(_ steps: [PlanStep], runSteps: [RunStep] = []) -> WorkflowGraphState {
    WorkflowGraphState(steps: steps, runSteps: runSteps)
  }

  // MARK: Runs

  /// What a run's row needs to know beyond the run.
  struct RunContext {
    /// The workflow whose page lists the run.
    var workflowID: String
    /// Runs whose Stop was taken.
    var stopping: Set<String>
    /// Runs with a message in flight.
    var acting: Set<String>
    /// The session that started the runs listed below it.
    var parentSessionID: String?
    /// The runs below each run read after its first page.
    var descendants: (WorkflowRun) -> [WorkflowRun]
    /// Whether more runs below a run can be read.
    var hasMoreDescendants: (WorkflowRun) -> Bool
    /// Runs reading more runs below them.
    var loadingDescendants: Set<String>
  }

  /// One run's row; `owned` says whether the caller owns its workflow and so acts on it.
  static func run(_ run: WorkflowRun, owned: Bool, context: RunContext) -> WorkflowRunRowState {
    let working = isWorkflowRunWorking(run: run)
    let stopping = context.stopping.contains(run.id)
    let described = describeWorkflowRun(run: run, sessionWorking: working)
    var row = WorkflowRunRowState(
      id: run.id, sessionID: run.sessionId,
      title: run.title.isEmpty ? "Untitled session" : run.title,
      startedAt: Date(timeIntervalSince1970: TimeInterval(run.startedAt)),
      glyph: workflowRunGlyphState(kind: described.kind),
      stateLabel: described.label)
    row.isWaiting = described.kind == .waiting
    row.isArchived = run.archived
    if let starter = workflowRunStarterShown(run: run, parentSessionId: context.parentSessionID) {
      row.startedBy = WorkflowRunStarterState(
        sessionID: starter.sessionId,
        title: starter.title.isEmpty ? "Untitled session" : starter.title)
    }
    row.control = workflowRunControl(
      run: run, sessionWorking: working, stopping: stopping, owned: owned)
    row.isActing = context.acting.contains(run.id)
    let steps = workflowRunSteps(
      run: run, sessionWorking: working, stopping: stopping, owned: owned)
    let graph = graph(run.steps, runSteps: steps)
    row.steps = graph.steps
    row.graph = graph
    if context.parentSessionID != nil, owned, !run.workflowId.isEmpty {
      row.workflowLinkID = run.workflowId
    }
    if context.parentSessionID == nil, !run.descendantRuns.isEmpty {
      row.descendants = descendants(of: run, context: context)
    }
    return row
  }

  private static func descendants(of run: WorkflowRun, context: RunContext)
    -> WorkflowDescendantsState
  {
    let all = context.descendants(run)
    var nested = context
    nested.parentSessionID = run.sessionId
    // The server names a workflow only for its owner, who alone acts on its runs.
    let rows = all.map { Self.run($0, owned: $0.workflowName != nil, context: nested) }
    let count = run.descendantRunCount > 0 ? run.descendantRunCount : UInt32(all.count)
    var state = WorkflowDescendantsState(
      label: ranWorkflowsLabel(count: count),
      startsOpen: descendantRunsActive(run: run, descendants: all), rows: rows)
    state.hasMore = context.hasMoreDescendants(run)
    state.isLoadingMore = context.loadingDescendants.contains(run.id)
    return state
  }

  // MARK: Automations

  /// The automations that run `workflowID`, as the workflow's page lists them.
  static func automations(_ load: CreationLoad<[Automation]>, workflowID: String, now: Date)
    -> WorkflowSectionLoad<WorkflowAutomationRowState>
  {
    switch load {
    case .idle, .loading: return .loading
    case .failed(let error): return load.value == nil ? .failed(error.message) : .loading
    case .loaded(let automations):
      let seconds = Int64(now.timeIntervalSince1970)
      let rows = automations.filter {
        runsWorkflow($0, id: workflowID)
      }
      .map { automation -> WorkflowAutomationRowState in
        var schedule = automation.isTrigger ? "Runs when new items match" : automation.scheduleText
        if !automation.isTrigger, automation.state != .paused, let next = automation.nextRunAt {
          schedule += " \u{00B7} Next run \(formatNextRun(nextRunAt: next, now: seconds))"
        }
        var row = WorkflowAutomationRowState(
          id: automation.id, name: automation.name, isPaused: automation.state == .paused,
          schedule: schedule)
        row.lastRunFailed = automation.lastRunStatus == "failed"
        if let last = automation.lastRunAt {
          let when = Date(timeIntervalSince1970: TimeInterval(last))
            .formatted(.relative(presentation: .named))
          row.lastRun = "\(row.lastRunFailed ? "Last run failed" : "Last run") \(when)"
        }
        return row
      }
      return .loaded(rows)
    }
  }
}

// MARK: - Composer

/// Run a workflow and Save as workflow in a session (web `ChatPage`'s workflow dialogs): where
/// the agent has the skill and the server keeps workflows, the saved ones to pick and the message
/// each sends.
enum WorkflowComposerAdapter {
  /// Run a workflow over `store`'s saved workflows; `nil` where it isn't offered.
  /// - Parameters:
  ///   - composer: The session's composer, whose skills and harness decide it.
  ///   - store: The saved workflows, where the server keeps them.
  ///   - sharing: The server shares workflows, so those shared with the caller list too.
  ///   - blockedReason: Why the session can't take a message now.
  /// - Returns: The source, or `nil` without the skill or the store.
  static func runSource(
    composer: ComposerStore, store: WorkflowsStore?, sharing: Bool,
    blockedReason: @escaping @MainActor () -> String?
  ) -> WorkflowRunSource? {
    guard let store, workflowSkills(skillNames: composer.skills.map(\.name)).runs else {
      return nil
    }
    let prefix = skillInvocationPrefix(harness: composer.configuration?.harness)
    return WorkflowRunSource(
      choices: { choices(store, search: $0) },
      loadMore: {
        Task {
          if store.ownedCursor != nil {
            await store.loadMoreOwned()
          } else {
            await store.loadMoreShared()
          }
        }
      },
      refresh: { Task { await store.loadLists(sharing: sharing) } },
      blockedReason: blockedReason,
      run: { request in
        let message = runMessage(request, prefix: prefix, store: store)
        Task { await composer.sendWorkflowMessage(message) }
      },
      draft: { composer.text })
  }

  /// The saved workflows with a plan whose name matches, the caller's then those shared.
  static func choices(_ store: WorkflowsStore, search: String) -> RunWorkflowChoices {
    let all = (store.owned.value ?? []) + (store.shared.value ?? [])
    var choices = RunWorkflowChoices()
    choices.rows = runnableWorkflows(workflows: all, query: search).map { WorkflowRowState($0) }
    choices.hasAny = !runnableWorkflows(workflows: all, query: "").isEmpty
    choices.hasMore = store.ownedCursor != nil || store.sharedCursor != nil
    choices.isLoadingMore = store.isLoadingMoreOwned || store.isLoadingMoreShared
    return choices
  }

  /// What a run sends: a saved workflow by id with the run's details, or a described one.
  static func runMessage(_ request: RunWorkflowRequest, prefix: String, store: WorkflowsStore)
    -> String
  {
    if let id = request.savedWorkflowID, let workflow = store.listed(id) {
      return savedWorkflowMessage(
        skillPrefix: prefix, workflowId: id, workflowName: workflow.name,
        details: request.description, reviewPlanFirst: request.reviewPlanFirst)
    }
    return workflowMessage(
      skillPrefix: prefix, description: request.description,
      reviewPlanFirst: request.reviewPlanFirst)
  }

  /// Save as workflow for the Tasks tab's plan; `nil` where it isn't offered.
  /// - Parameters:
  ///   - composer: The session's composer.
  ///   - offered: The server keeps workflows.
  ///   - planName: The plan's name, which the sheet starts from.
  ///   - workflowID: The saved workflow the plan already follows, which disables it.
  ///   - blockedReason: Why the session can't take a message now.
  /// - Returns: The source, or `nil` without the skill or workflows.
  static func saveSource(
    composer: ComposerStore, offered: Bool, planName: String?, workflowID: String?,
    blockedReason: @escaping @MainActor () -> String?
  ) -> WorkflowSaveSource? {
    guard offered, workflowSkills(skillNames: composer.skills.map(\.name)).saves else {
      return nil
    }
    let prefix = skillInvocationPrefix(harness: composer.configuration?.harness)
    return WorkflowSaveSource(
      initialName: planName ?? "",
      disabledReason: workflowID == nil
        ? nil : "Already saved as a workflow. Open the workflow to edit it.",
      blockedReason: blockedReason,
      save: { name in
        Task {
          await composer.sendWorkflowMessage(saveWorkflowMessage(skillPrefix: prefix, name: name))
        }
      })
  }
}

// MARK: - Detail

/// A workflow's page over ``WorkflowsStore`` (web `WorkflowDetailPage`): the workflow and its
/// runs, read again while the page shows; the planning chat's proposal from its journal; the
/// automations that run it; and its actions.
struct WorkflowDetailAdapter: PageAdapter {
  let connection: ConnectionStore
  let store: WorkflowsStore
  let workflowID: String
  let routes: WorkflowRoutes
  let back: @MainActor () -> Void
  /// Opens another workflow's page.
  let open: @MainActor (String) -> Void
  var local = Fields()
  var identity: AnyHashable { workflowID }

  @Observable final class Fields {
    var acceptedProposalID: String?
    fileprivate var plannerOpen = PlannerChoice.followsWorkflow
    let expanded = NativeValue.local(false)
    var sharing = false
    let banner = NativeValue<TransientBanner?>.local(nil)
    @ObservationIgnored weak var panel: NativeView?
    @ObservationIgnored weak var chat: NativeView?
    @ObservationIgnored var chatID: String?
  }

  func render(in page: PageAdapterContent<Self>) {
    page.banner(local.banner)
    page.load("workflow", key: workflowID) { await store.loadDetail(workflowID) }
    page.load("runs", key: workflowID) { await pollRuns() }
    if let planningSessionID {
      page.load("journal", key: planningSessionID) { await readProposal() }
      if let sourceToPlace {
        page.load("position", key: [planningSessionID, sourceToPlace]) {
          await store.placeSource(sessionID: planningSessionID, entryID: sourceToPlace)
        }
      }
    }
    if offered?.automations == true {
      page.load("automations", key: workflowID) { await connection.pages?.loadAutomations() }
    }
    if local.sharing {
      page.load("grants", key: workflowID) { await store.loadGrants(workflowID) }
      page.present(
        shareSheet, id: workflowID, title: "Share this workflow",
        size: CGSize(width: 480, height: 460)
      ) {
        store.dismissGrantError()
        local.sharing = false
      }
    } else {
      page.dismissSheet()
    }
    switch store.details[workflowID] {
    case .loaded(let detail):
      let proposal = proposal(detail)
      let showsPlanner =
        !detail.workflow.sharedWithMe && local.plannerOpen.isOpen(draft: detail.workflow.isDraft)
      let model = WorkflowDetailView(
        state: state(detail, proposal: proposal),
        actions: actions(detail, proposal: proposal), plannerExpanded: local.expanded,
        planner: showsPlanner ? planner(detail, in: page.context) : nil)
      page.show(model)
    case .failed(let error): failure(error, in: page)
    case .idle, .loading, nil:
      let spinner = LoadingCaptionView(title: "Loading workflow…")
      spinner.identify("workflow-detail-loading")
      page.show(spinner)
    }
  }

  private func failure(_ error: CoreError, in page: PageAdapterContent<Self>) {
    let missing = if case .HttpStatus(404, _) = error { true } else { false }
    let link = ContentAction(
      "Workflows", symbol: "chevron.backward", in: page.context, action: back)
    var actions: [NativeView] = [link]
    if !missing {
      actions.append(
        ContentAction("Try Again", in: page.context) { Task { await store.loadDetail(workflowID) } }
      )
    }
    page.unavailable(
      missing ? "This workflow couldn’t be found." : "Couldn’t load this workflow.",
      symbol: "flowchart",
      message: missing ? "It may have been deleted, or the link is out of date." : nil,
      actions: actions,
      identifier: missing ? "workflow-detail-not-found" : "workflow-detail-load-error")
  }

  private var offered: ServerPages? { connection.pages?.offered }
  private var detail: WorkflowDetail? { store.details[workflowID]?.value }
  private var planningSessionID: String? {
    guard let detail, !detail.workflow.sharedWithMe else { return nil }
    return detail.planningSessionId
  }
  private var planningJournal: SessionTasksStore? {
    planningSessionID.flatMap { connection.tasks($0) }
  }
  private var entries: [JournalEntry] { planningJournal?.entries ?? [] }
  private var sourceToPlace: String? {
    detail.flatMap { descriptionSourceToPlace(workflow: $0, entries: entries) }
  }

  private func proposal(_ detail: WorkflowDetail) -> PlanProposal? {
    guard planningJournal != nil else { return nil }
    let position = detail.descriptionSource.flatMap { store.sourcePositions[$0] } ?? .unknown
    return workflowPlanProposal(workflow: detail, entries: entries, sourcePosition: position)
  }

  private func state(_ detail: WorkflowDetail, proposal: PlanProposal?) -> WorkflowDetailState {
    let workflow = detail.workflow
    var state = WorkflowDetailState(
      id: workflow.id, name: workflow.name, description: workflow.description)
    state.isDraft = workflow.isDraft
    if workflow.sharedWithMe { state.sharedBy = workflow.ownerDisplayName ?? "another user" }
    let hasChanges = proposal?.hasChanges == true
    state.canRun = !workflow.isDraft && !hasChanges
    state.share = shareButton(workflow)
    state.isCloning = store.isCloning
    state.offersAutomations = offered?.automations == true
    if let proposed = proposal?.newDescription {
      state.proposedDescription = proposed
      state.usesProposedDescription = local.acceptedProposalID == proposal?.entryId
    }
    let shownSteps = proposal.flatMap { $0.steps.isEmpty ? nil : $0.steps } ?? detail.steps
    state.graph = WorkflowsMapping.graph(shownSteps)
    state.hasUnsavedPlan = hasChanges
    state.isSavingPlan = store.busyIDs.contains(workflow.id)
    state.planError = store.planErrors[workflow.id]?.message
    if case .failed(let error) = planningJournal?.journal { state.proposalError = error.message }
    if offered?.automations == true, !workflow.isDraft, !workflow.sharedWithMe,
      let pages = connection.pages
    {
      state.automations = WorkflowsMapping.automations(
        pages.automations, workflowID: workflow.id, now: .now)
    }
    if !workflow.isDraft { state.runs = runs(workflow) }
    state.hasMoreRuns = store.runCursors[workflow.id] != nil
    state.isLoadingMoreRuns = store.loadingMoreRuns.contains(workflow.id)
    state.hasPlanningSession = planningSessionID != nil
    state.actionError = store.actionError?.message
    return state
  }

  private func runs(_ workflow: SavedWorkflow) -> WorkflowSectionLoad<WorkflowRunRowState> {
    switch store.runs[workflow.id] {
    case .idle, .loading, nil: return .loading
    case .failed(let error): return .failed(error.message)
    case .loaded(let runs):
      // A Stop from a run's Tasks tab shows on its row too.
      let shown = runs + runs.flatMap { store.descendants(of: $0) }
      let context = WorkflowsMapping.RunContext(
        workflowID: workflow.id, stopping: connection.stoppingRuns(shown),
        acting: store.runActions,
        descendants: { store.descendants(of: $0) },
        hasMoreDescendants: { store.hasMoreDescendants(of: $0) },
        loadingDescendants: store.loadingDescendants)
      // Someone it is shared with only reads it, so acts on none of its runs.
      return .loaded(
        runs.map { WorkflowsMapping.run($0, owned: !workflow.sharedWithMe, context: context) })
    }
  }

  private func shareButton(_ workflow: SavedWorkflow) -> WorkflowShareButton? {
    guard offered?.workflowSharing == true, !workflow.sharedWithMe else { return nil }
    if offered?.sharingDisabled == true {
      return .disabled("Sharing is turned off on this server.")
    }
    if !workflow.shareable {
      return .disabled(
        "This workflow was saved before sharing was available. Clone it, then share the copy.")
    }
    return .enabled
  }

  /// Reads the runs now and every few seconds while the page shows: other sessions and
  /// automations start runs meanwhile.
  private func pollRuns() async {
    while !Task.isCancelled {
      if detail?.workflow.isDraft == false { await store.loadRuns(workflowID) }
      do {
        try await Task.sleep(for: WorkflowsStore.runsRefresh)
      } catch {
        return  // The page closed.
      }
    }
  }

  /// Reads the planning chat's journal, which the stream keeps current while its chat is open.
  private func readProposal() async {
    await planningJournal?.load()
  }
}

/// The page's actions and its planning chat.
extension WorkflowDetailAdapter {
  private func actions(_ detail: WorkflowDetail, proposal: PlanProposal?) -> WorkflowDetailActions {
    let workflow = detail.workflow
    var actions = WorkflowDetailActions()
    actions.back = back
    actions.run = { routes.run(workflow) }
    if offered?.automations == true, !workflow.sharedWithMe {
      actions.createAutomation = { routes.createAutomation(workflow) }
    }
    actions.clone = { Task { await store.clone(workflow.id) } }
    if !workflow.sharedWithMe {
      actions.delete = {
        Task { if await store.delete(workflow.id) { back() } }
      }
      actions.editPlan = { local.plannerOpen = .open }
      actions.closePlanner = {
        local.plannerOpen = .closed
        local.expanded.value = false
      }
      actions.share = { local.sharing = true }
      actions.saveDescription = { text in await saveDescription(text, detail, proposal) }
    } else {
      // A viewer sees the owner's actions disabled, with why.
      actions.editPlan = {}
      actions.delete = {}
    }
    if let proposal {
      actions.savePlan = { savePlan(detail, proposal) }
      actions.chooseProposedDescription = { useProposed in
        local.acceptedProposalID = useProposed ? proposal.entryId : nil
      }
    }
    actions.retryProposal = { Task { await planningJournal?.retry() } }
    actions.openSession = routes.openSession
    actions.openTask = routes.openTask
    actions.openAutomation = routes.openAutomation
    actions.openWorkflow = open
    actions.runControl = { runID, control in runControl(runID, control, workflow: workflow) }
    actions.taskAction = { runID, stepID, action in
      taskAction(runID, stepID, action, workflow: workflow)
    }
    actions.loadMoreRuns = { Task { await store.loadMoreRuns(workflow.id) } }
    actions.loadMoreDescendants = { runID in
      guard let run = run(runID) else { return }
      Task { await store.loadMoreDescendants(of: run, workflowID: workflow.id) }
    }
    actions.dismissError = { store.actionError = nil }
    return actions
  }

  /// The run with `id`, listed or below a listed one.
  private func run(_ id: String) -> WorkflowRun? {
    let listed = store.runs[workflowID]?.value ?? []
    if let run = listed.first(where: { $0.id == id }) { return run }
    for parent in listed {
      if let run = store.descendants(of: parent).first(where: { $0.id == id }) { return run }
    }
    return nil
  }

  private func runControl(_ runID: String, _ control: WorkflowRunControl, workflow: SavedWorkflow) {
    guard let run = run(runID) else { return }
    let name = run.workflowName ?? workflow.name
    Task {
      switch control {
      case .stop: await connection.stopWorkflowRun(run, planName: name, workflowID: workflow.id)
      case .play: await store.continuePlan(run, planName: name, workflowID: workflow.id)
      case .stopping: break
      }
    }
  }

  private func taskAction(
    _ runID: String, _ stepID: String, _ action: TaskAction, workflow: SavedWorkflow
  ) {
    guard let run = run(runID), let step = run.steps.first(where: { $0.id == stepID }) else {
      return
    }
    Task {
      await store.perform(action, task: step.name, in: run, workflowID: workflow.id)
    }
  }

  private func savePlan(_ detail: WorkflowDetail, _ proposal: PlanProposal) {
    let description = planSaveDescription(
      workflow: detail, proposal: proposal,
      useProposed: local.acceptedProposalID == proposal.entryId)
    Task {
      if await store.savePlan(detail.workflow.id, steps: proposal.steps, description: description) {
        local.banner.value = TransientBanner(message: "Plan saved")
      }
    }
  }

  /// Either offered wording, unedited, is a choice for Save plan rather than a write.
  private func saveDescription(
    _ text: String, _ detail: WorkflowDetail, _ proposal: PlanProposal?
  ) async -> String? {
    let proposed = proposal?.newDescription
    switch workflowDescriptionEdit(
      draft: text, current: detail.workflow.description, proposed: proposed)
    {
    case .blank: return "A workflow needs a description."
    case .keepCurrent:
      local.acceptedProposalID = nil
      return nil
    case .useProposed:
      local.acceptedProposalID = proposal?.entryId
      return nil
    case .write(let description):
      return await store.saveDescription(detail.workflow.id, description)?.message
    }
  }

  private var shareSheet: AutomationShareSheet {
    let grants = store.grants[workflowID]
    let state = AutomationShareState(
      people: (grants?.value ?? []).map {
        AutomationShareState.Person(id: $0.userId, name: $0.displayName)
      },
      isLoading: grants == .loading, isSaving: store.isSavingGrant,
      errorMessage: store.grantError?.message ?? grants?.error?.message,
      subject: .workflow)
    return AutomationShareSheet(
      state: state,
      add: { person in Task { await store.grant(workflowID, to: person) } },
      remove: { person in Task { await store.revoke(workflowID, from: person) } },
      done: {
        store.dismissGrantError()
        local.sharing = false
      }
    )
  }

  /// The planning chat beside the page: its session's chat, or a way to start one.
  private func planner(_ detail: WorkflowDetail, in context: NativeViewContext) -> NativeView {
    let chat: NativeView
    if let id = planningSessionID, let session = sessionChat(id) {
      chat = session
    } else {
      chat = WorkflowPlannerStart(start: { routes.plan(detail) }).makeView(in: context)
    }
    let openSession: (@MainActor () -> Void)?
    if let id = planningSessionID {
      openSession = { routes.openSession(id) }
    } else {
      openSession = nil
    }
    let model = WorkflowPlannerPanel(
      title: detail.steps.isEmpty ? "Create plan" : "Edit plan",
      expanded: local.expanded,
      openSession: openSession,
      close: {
        local.plannerOpen = .closed
        local.expanded.value = false
      }, content: { chat })
    if let mounted = local.panel {
      model.update(mounted, in: context)
      return mounted
    }
    let panel = model.makeView(in: context)
    local.panel = panel
    return panel
  }

  private func sessionChat(_ id: String) -> NativeView? {
    if local.chatID == id, let view = local.chat { return view }
    let view = routes.chat(id)
    local.chatID = id
    local.chat = view
    return view
  }
}

/// Whether the planning chat shows beside a workflow's page: open for a draft until chosen.
private enum PlannerChoice {
  case followsWorkflow
  case open
  case closed

  func isOpen(draft: Bool) -> Bool {
    switch self {
    case .followsWorkflow: draft
    case .open: true
    case .closed: false
    }
  }
}
