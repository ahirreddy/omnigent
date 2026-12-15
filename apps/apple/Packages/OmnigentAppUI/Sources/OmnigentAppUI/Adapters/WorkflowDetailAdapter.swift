import Foundation
import Observation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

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
    _ runID: String, _ stepID: String, _ action: TaskMenuAction, workflow: SavedWorkflow
  ) {
    guard let run = run(runID), let step = run.steps.first(where: { $0.id == stepID }) else {
      return
    }
    Task {
      await store.perform(
        TasksAdapter.coreAction(action), task: step.name, in: run, workflowID: workflow.id)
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
