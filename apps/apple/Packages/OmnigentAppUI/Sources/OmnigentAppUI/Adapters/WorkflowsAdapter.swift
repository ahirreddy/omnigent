import Foundation
import Observation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

struct WorkflowsAdapter: PageAdapter {
  let connection: ConnectionStore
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
      case .success: nil
      case .failure(let error): error.message
      }
    }
    actions.nameTaken = { workflowNameTaken(taken: WorkflowsMapping.takenNames(store), name: $0) }
    actions.open = { local.detailID = $0 }
    actions.run = { id in if let workflow = store.listed(id) { routes.run(workflow) } }
    if offered?.automations == true {
      actions.createAutomation = { id in
        if let workflow = store.listed(id) { routes.createAutomation(workflow) }
      }
    }
    actions.clone = asyncAction(store.clone)
    actions.delete = { checkDelete(store, id: $0) }
    actions.confirmDelete = { id in
      local.deletePrompt = nil
      Task { await store.delete(id) }
    }
    actions.retryDeleteCheck = {
      if let prompt = local.deletePrompt { checkDelete(store, id: prompt.id) }
    }
    actions.cancelDelete = { local.deletePrompt = nil }
    actions.retry = asyncAction(store.loadOwned)
    actions.loadMore = asyncAction(store.loadMoreOwned)
    if sharing {
      actions.retryShared = asyncAction(store.loadShared)
      actions.loadMoreShared = asyncAction(store.loadMoreShared)
    }
    actions.dismissError = { store.actionError = nil }
    return actions
  }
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
      local.deletePrompt =
        pages.automations.value.map {
          .ready(id: id, name: name, automations: WorkflowsMapping.automationNames($0, running: id))
        } ?? .checkFailed(id: id, name: name)
    }
  }
}
struct WorkflowRoutes {
  var openSession: @MainActor (String) -> Void
  var openTask: @MainActor (String, String) -> Void
  var openAutomation: @MainActor (String) -> Void
  var run: @MainActor (SavedWorkflow) -> Void
  var createAutomation: @MainActor (SavedWorkflow) -> Void
  var plan: @MainActor (WorkflowDetail) -> Void
  var chat: @MainActor (String) -> NativeView?
}

// MARK: - Mapping
enum WorkflowsMapping {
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
    (state.actionError, state.isCloning) = (store.actionError?.message, store.isCloning)
    (state.offersAutomations, state.deletePrompt) = (offered?.automations == true, deletePrompt)
    return state
  }
  private static func list(
    _ load: CreationLoad<[SavedWorkflow]>, search: String, cursor: String?, isLoadingMore: Bool,
    busy: Set<String>
  ) -> WorkflowListState {
    .from(load, cursor: cursor, isLoadingMore: isLoadingMore) { all in
      matchingWorkflows(workflows: all, query: search).map {
        WorkflowRowState($0, isBusy: busy.contains($0.id))
      }
    }
  }
  static func takenNames(_ store: WorkflowsStore) -> [String] {
    (store.owned.value ?? []).map(\.name)
  }
  static func automationNames(_ automations: [Automation], running workflowID: String) -> [String] {
    automations.filter { runsWorkflow($0, id: workflowID) }.map(\.name)
  }
  private static func runsWorkflow(_ automation: Automation, id: String) -> Bool {
    automation.workflowId.map { $0 == id }
      ?? promptRunsWorkflow(prompt: automation.prompt, workflowId: id)
  }

  // MARK: Runs
  struct RunContext {
    var workflowID: String
    var stopping: Set<String>
    var acting: Set<String>
    var parentSessionID: String?
    var descendants: (WorkflowRun) -> [WorkflowRun]
    var hasMoreDescendants: (WorkflowRun) -> Bool
    var loadingDescendants: Set<String>
  }
  static func run(_ run: WorkflowRun, owned: Bool, context: RunContext) -> WorkflowRunRowState {
    let working = isWorkflowRunWorking(run: run)
    let stopping = context.stopping.contains(run.id)
    let described = describeWorkflowRun(run: run, sessionWorking: working)
    var row = WorkflowRunRowState(
      id: run.id, sessionID: run.sessionId,
      title: run.title.isEmpty ? "Untitled session" : run.title,
      startedAt: run.startedAt.unixDate, glyph: workflowRunGlyphState(kind: described.kind),
      stateLabel: described.label)
    (row.isWaiting, row.isArchived) = (described.kind == .waiting, run.archived)
    if var starter = workflowRunStarterShown(run: run, parentSessionId: context.parentSessionID) {
      if starter.title.isEmpty { starter.title = "Untitled session" }
      row.startedBy = starter
    }
    row.control = workflowRunControl(
      run: run, sessionWorking: working, stopping: stopping, owned: owned)
    row.isActing = context.acting.contains(run.id)
    let steps = workflowRunSteps(
      run: run, sessionWorking: working, stopping: stopping, owned: owned)
    let graph = WorkflowGraphState(steps: run.steps, runSteps: steps)
    (row.steps, row.graph) = (graph.steps, graph)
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
  static func automations(_ load: CreationLoad<[Automation]>, workflowID: String, now: Date)
    -> WorkflowSectionLoad<WorkflowAutomationRowState>
  {
    load.project(
      loading: .loading, failed: { .failed($0.message) },
      loaded: { automations in
        let seconds = Int64(now.timeIntervalSince1970)
        return .loaded(
          automations.filter { runsWorkflow($0, id: workflowID) }.map { automation in
            var schedule =
              automation.isTrigger ? "Runs when new items match" : automation.scheduleText
            if !automation.isTrigger, automation.state != .paused, let next = automation.nextRunAt {
              schedule += " \u{00B7} Next run \(formatNextRun(nextRunAt: next, now: seconds))"
            }
            var row = WorkflowAutomationRowState(
              id: automation.id, name: automation.name, isPaused: automation.state == .paused,
              schedule: schedule)
            row.lastRunFailed = automation.lastRunStatus == "failed"
            if let last = automation.lastRunAt {
              let when = last.unixDate.formatted(.relative(presentation: .named))
              row.lastRun = "\(row.lastRunFailed ? "Last run failed" : "Last run") \(when)"
            }
            return row
          })
      })
  }
}

// MARK: - Composer
enum WorkflowComposerAdapter {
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
      loadMore: asyncAction {
        if store.ownedCursor != nil {
          await store.loadMoreOwned()
        } else {
          await store.loadMoreShared()
        }
      },
      refresh: asyncAction { await store.loadLists(sharing: sharing) },
      blockedReason: blockedReason,
      run: asyncAction {
        await composer.sendWorkflowMessage(runMessage($0, prefix: prefix, store: store))
      },
      draft: { composer.text })
  }
  static func choices(_ store: WorkflowsStore, search: String) -> RunWorkflowChoices {
    let all = (store.owned.value ?? []) + (store.shared.value ?? [])
    var choices = RunWorkflowChoices()
    choices.rows = runnableWorkflows(workflows: all, query: search).map { WorkflowRowState($0) }
    choices.hasAny = !runnableWorkflows(workflows: all, query: "").isEmpty
    choices.hasMore = store.ownedCursor != nil || store.sharedCursor != nil
    choices.isLoadingMore = store.isLoadingMoreOwned || store.isLoadingMoreShared
    return choices
  }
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
      save: asyncAction {
        await composer.sendWorkflowMessage(saveWorkflowMessage(skillPrefix: prefix, name: $0))
      })
  }
}

// MARK: - Detail
struct WorkflowDetailAdapter: PageAdapter {
  let connection: ConnectionStore
  let store: WorkflowsStore
  let workflowID: String
  let routes: WorkflowRoutes
  let back: @MainActor () -> Void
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
    page.poll("runs", key: workflowID, every: WorkflowsStore.runsRefresh) {
      if detail?.workflow.isDraft == false { await store.loadRuns(workflowID) }
    }
    if let planningSessionID {
      page.load("journal", key: planningSessionID) { await planningJournal?.load() }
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
      page.show(
        WorkflowDetailView(
          state: state(detail, proposal: proposal), actions: actions(detail, proposal: proposal),
          plannerExpanded: local.expanded,
          planner: showsPlanner ? planner(detail, in: page.context) : nil))
    case .failed(let error): failure(error, in: page)
    case .idle, .loading, nil:
      let spinner = LoadingCaptionView(title: "Loading workflow…")
      spinner.identify("workflow-detail-loading")
      page.show(spinner)
    }
  }
  private func failure(_ error: CoreError, in page: PageAdapterContent<Self>) {
    let missing = if case .HttpStatus(404, _) = error { true } else { false }
    var actions: [NativeView] = [
      ContentAction("Workflows", symbol: "chevron.backward", in: page.context, action: back)
    ]
    if !missing {
      actions.append(
        ContentAction(
          "Try Again", in: page.context, action: asyncAction { await store.loadDetail(workflowID) })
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
    detail.flatMap { $0.workflow.sharedWithMe ? nil : $0.planningSessionId }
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
    (state.canRun, state.share) = (!workflow.isDraft && !hasChanges, shareButton(workflow))
    (state.isCloning, state.offersAutomations) = (store.isCloning, offered?.automations == true)
    if let proposed = proposal?.newDescription {
      state.proposedDescription = proposed
      state.usesProposedDescription = local.acceptedProposalID == proposal?.entryId
    }
    let shownSteps = proposal.flatMap { $0.steps.isEmpty ? nil : $0.steps } ?? detail.steps
    (state.graph, state.hasUnsavedPlan) = (WorkflowGraphState(steps: shownSteps), hasChanges)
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
    CreationLoad.project(
      store.runs[workflow.id], loading: .loading, failed: { .failed($0.message) },
      loaded: { runs in
        let shown = runs + runs.flatMap { store.descendants(of: $0) }
        let context = WorkflowsMapping.RunContext(
          workflowID: workflow.id, stopping: connection.stoppingRuns(shown),
          acting: store.runActions, descendants: { store.descendants(of: $0) },
          hasMoreDescendants: { store.hasMoreDescendants(of: $0) },
          loadingDescendants: store.loadingDescendants)
        return .loaded(
          runs.map { WorkflowsMapping.run($0, owned: !workflow.sharedWithMe, context: context) })
      })
  }
  private func shareButton(_ workflow: SavedWorkflow) -> WorkflowShareButton? {
    guard offered?.workflowSharing == true, !workflow.sharedWithMe else { return nil }
    if offered?.sharingDisabled == true {
      return .disabled("Sharing is turned off on this server.")
    }
    return workflow.shareable
      ? .enabled
      : .disabled(
        "This workflow was saved before sharing was available. Clone it, then share the copy.")
  }
  private func actions(_ detail: WorkflowDetail, proposal: PlanProposal?) -> WorkflowDetailActions {
    let workflow = detail.workflow
    var actions = WorkflowDetailActions()
    actions.back = back
    actions.run = { routes.run(workflow) }
    if offered?.automations == true, !workflow.sharedWithMe {
      actions.createAutomation = { routes.createAutomation(workflow) }
    }
    actions.clone = asyncAction { await store.clone(workflow.id) }
    if !workflow.sharedWithMe {
      actions.delete = asyncAction { if await store.delete(workflow.id) { back() } }
      actions.editPlan = { local.plannerOpen = .open }
      actions.closePlanner = closePlanner
      actions.share = { local.sharing = true }
      actions.saveDescription = { await saveDescription($0, detail, proposal) }
    } else {
      actions.editPlan = {}
      actions.delete = {}
    }
    if let proposal {
      actions.savePlan = { savePlan(detail, proposal) }
      actions.chooseProposedDescription = { local.acceptedProposalID = $0 ? proposal.entryId : nil }
    }
    actions.retryProposal = asyncAction { await planningJournal?.retry() }
    (actions.openSession, actions.openTask) = (routes.openSession, routes.openTask)
    (actions.openAutomation, actions.openWorkflow) = (routes.openAutomation, open)
    actions.runControl = { runID, control in
      guard let run = run(runID) else { return }
      Task {
        await connection.applyWorkflowControl(
          control, run: run, planName: run.workflowName ?? workflow.name, workflowID: workflow.id)
      }
    }
    actions.taskAction = { runID, stepID, action in
      guard let run = run(runID), let step = run.steps.first(where: { $0.id == stepID }) else {
        return
      }
      Task { await store.perform(action, task: step.name, in: run, workflowID: workflow.id) }
    }
    actions.loadMoreRuns = asyncAction { await store.loadMoreRuns(workflow.id) }
    actions.loadMoreDescendants = { runID in
      guard let run = run(runID) else { return }
      Task { await store.loadMoreDescendants(of: run, workflowID: workflow.id) }
    }
    actions.dismissError = { store.actionError = nil }
    return actions
  }
  private func closePlanner() {
    local.plannerOpen = .closed
    local.expanded.value = false
  }
  private func run(_ id: String) -> WorkflowRun? {
    let listed = store.runs[workflowID]?.value ?? []
    return listed.first { $0.id == id }
      ?? listed.lazy.flatMap { store.descendants(of: $0) }.first { $0.id == id }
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
  private func saveDescription(
    _ text: String, _ detail: WorkflowDetail, _ proposal: PlanProposal?
  ) async -> String? {
    switch workflowDescriptionEdit(
      draft: text, current: detail.workflow.description, proposed: proposal?.newDescription)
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
    .make(
      grants: store.grants[workflowID], subject: .workflow, isSaving: store.isSavingGrant,
      error: store.grantError, add: { _ = await store.grant(workflowID, to: $0) },
      remove: { _ = await store.revoke(workflowID, from: $0) },
      done: {
        store.dismissGrantError()
        local.sharing = false
      })
  }
  private func planner(_ detail: WorkflowDetail, in context: NativeViewContext) -> NativeView {
    let chat =
      planningSessionID.flatMap(sessionChat)
      ?? WorkflowPlannerStart(start: { routes.plan(detail) }).makeView(in: context)
    let openSession: (@MainActor () -> Void)? =
      if let id = planningSessionID { { routes.openSession(id) } } else { nil }
    let model = WorkflowPlannerPanel(
      title: detail.steps.isEmpty ? "Create plan" : "Edit plan", expanded: local.expanded,
      openSession: openSession, close: { closePlanner() }, content: { chat })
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
