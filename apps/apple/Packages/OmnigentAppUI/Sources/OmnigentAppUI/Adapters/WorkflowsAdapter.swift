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
      (store.requestedWorkflowID, local.detailID) = (nil, requested)
    }
    if let detailID = local.detailID {
      page.show(
        WorkflowDetailAdapter(
          connection: connection, store: store, workflowID: detailID, routes: routes,
          back: { local.detailID = nil }, open: { local.detailID = $0 }), id: detailID)
    } else {
      page.show(
        WorkflowsView(
          state: WorkflowsMapping.list(
            store, offered: offered, search: local.search, deletePrompt: local.deletePrompt),
          actions: actions(store)), retain: true)
    }
  }
  private var offered: ServerPages? { connection.pages?.offered }
  private func actions(_ store: WorkflowsStore) -> WorkflowsActions {
    var acts = WorkflowsActions()
    (acts.search, acts.open) = ({ local.search = $0 }, { local.detailID = $0 })
    acts.clone = asyncAction(store.clone)
    (acts.delete, acts.cancelDelete, acts.dismissError) = (
      { checkDelete(store, id: $0) }, { local.deletePrompt = nil }, { store.actionError = nil }
    )
    acts.create = {
      await store.createDraft(name: $0.name, description: $0.description).errorMessage
    }
    acts.nameTaken = { workflowNameTaken(taken: (store.owned.value ?? []).map(\.name), name: $0) }
    acts.run = { if let workflow = store.listed($0) { routes.run(workflow) } }
    if offered?.automations == true {
      acts.createAutomation = { if let wf = store.listed($0) { routes.createAutomation(wf) } }
    }
    acts.confirmDelete = { id in
      local.deletePrompt = nil
      Task { await store.delete(id) }
    }
    acts.retryDeleteCheck = {
      if let prompt = local.deletePrompt { checkDelete(store, id: prompt.id) }
    }
    (acts.retry, acts.loadMore) = (asyncAction(store.loadOwned), asyncAction(store.loadMoreOwned))
    if offered?.workflowSharing == true {
      acts.retryShared = asyncAction(store.loadShared)
      acts.loadMoreShared = asyncAction(store.loadMoreShared)
    }
    return acts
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
          .ready(
            id: id, name: name,
            automations: $0.filter { WorkflowsMapping.runsWorkflow($0, id: id) }.map(\.name))
        } ?? .checkFailed(id: id, name: name)
    }
  }
}
struct WorkflowRoutes {
  var openSession: IDAction
  var openTask: @MainActor (String, String) -> Void
  var openAutomation: IDAction
  var run, createAutomation: @MainActor (SavedWorkflow) -> Void
  var plan: @MainActor (WorkflowDetail) -> Void
  var chat: @MainActor (String) -> NativeView?
}
enum WorkflowsMapping {
  static func list(
    _ store: WorkflowsStore, offered: ServerPages?, search: String,
    deletePrompt: WorkflowDeletePrompt?
  ) -> WorkflowsViewState {
    func project(_ load: Load<[SavedWorkflow]>, cursor: String?, loadingMore: Bool)
      -> WorkflowListState
    {
      .from(load, cursor: cursor, isLoadingMore: loadingMore) { all in
        matchingWorkflows(workflows: all, query: search).map {
          WorkflowRowState($0, isBusy: store.busyIDs.contains($0.id))
        }
      }
    }
    var state = WorkflowsViewState(
      yours: project(store.owned, cursor: store.ownedCursor, loadingMore: store.isLoadingMoreOwned))
    if offered?.workflowSharing == true {
      state.shared = project(
        store.shared, cursor: store.sharedCursor, loadingMore: store.isLoadingMoreShared)
    }
    (state.actionError, state.isCloning) = (store.actionError?.message, store.isCloning)
    (state.offersAutomations, state.deletePrompt) = (offered?.automations == true, deletePrompt)
    return state
  }
  static func runsWorkflow(_ automation: Automation, id: String) -> Bool {
    automation.workflowId.map { $0 == id }
      ?? promptRunsWorkflow(prompt: automation.prompt, workflowId: id)
  }
  static func run(
    _ run: WorkflowRun, owned: Bool, store: WorkflowsStore, stopping: Set<String>,
    parentSessionID: String? = nil
  ) -> WorkflowRunRowState {
    let (working, isStopping) = (isWorkflowRunWorking(run: run), stopping.contains(run.id))
    let described = describeWorkflowRun(run: run, sessionWorking: working)
    var row = WorkflowRunRowState(
      id: run.id, sessionID: run.sessionId,
      title: run.title.isEmpty ? "Untitled session" : run.title, startedAt: run.startedAt.unixDate,
      glyph: workflowRunGlyphState(kind: described.kind), stateLabel: described.label)
    (row.isWaiting, row.isArchived) = (described.kind == .waiting, run.archived)
    row.isActing = store.runActions.contains(run.id)
    if var starter = workflowRunStarterShown(run: run, parentSessionId: parentSessionID) {
      if starter.title.isEmpty { starter.title = "Untitled session" }
      row.startedBy = starter
    }
    row.control = workflowRunControl(
      run: run, sessionWorking: working, stopping: isStopping, owned: owned)
    let graph = WorkflowGraphState(
      steps: run.steps,
      runSteps: workflowRunSteps(
        run: run, sessionWorking: working, stopping: isStopping, owned: owned))
    (row.steps, row.graph) = (graph.steps, graph)
    if parentSessionID != nil, owned, !run.workflowId.isEmpty {
      row.workflowLinkID = run.workflowId
    }
    if parentSessionID == nil, !run.descendantRuns.isEmpty {
      let all = store.descendants(of: run)
      var descendants = WorkflowDescendantsState(
        label: ranWorkflowsLabel(
          count: run.descendantRunCount > 0 ? run.descendantRunCount : UInt32(all.count)),
        startsOpen: descendantRunsActive(run: run, descendants: all),
        rows: all.map {
          Self.run(
            $0, owned: $0.workflowName != nil, store: store, stopping: stopping,
            parentSessionID: run.sessionId)
        })
      descendants.hasMore = store.hasMoreDescendants(of: run)
      descendants.isLoadingMore = store.loadingDescendants.contains(run.id)
      row.descendants = descendants
    }
    return row
  }
  static func automations(_ load: Load<[Automation]>, workflowID: String, now: Date)
    -> WorkflowSectionLoad<WorkflowAutomationRowState>
  {
    load.project(
      loading: .loading, failed: { .failed($0.message) },
      loaded: { automations in
        let seconds = Int64(now.timeIntervalSince1970)
        return .loaded(
          automations.filter { runsWorkflow($0, id: workflowID) }.map { item in
            var schedule = item.isTrigger ? "Runs when new items match" : item.scheduleText
            if !item.isTrigger, item.state != .paused, let next = item.nextRunAt {
              schedule += " \u{00B7} Next run \(formatNextRun(nextRunAt: next, now: seconds))"
            }
            var row = WorkflowAutomationRowState(
              id: item.id, name: item.name, isPaused: item.state == .paused, schedule: schedule)
            row.lastRunFailed = item.lastRunStatus == "failed"
            if let last = item.lastRunAt {
              let when = last.unixDate.formatted(.relative(presentation: .named))
              row.lastRun = "\(row.lastRunFailed ? "Last run failed" : "Last run") \(when)"
            }
            return row
          })
      })
  }
}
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
      choices: { search in
        let all = (store.owned.value ?? []) + (store.shared.value ?? [])
        var out = RunWorkflowChoices()
        out.rows = runnableWorkflows(workflows: all, query: search).map { WorkflowRowState($0) }
        out.hasAny = !runnableWorkflows(workflows: all, query: "").isEmpty
        out.hasMore = store.ownedCursor != nil || store.sharedCursor != nil
        out.isLoadingMore = store.isLoadingMoreOwned || store.isLoadingMoreShared
        return out
      },
      loadMore: asyncAction {
        if store.ownedCursor != nil {
          await store.loadMoreOwned()
        } else {
          await store.loadMoreShared()
        }
      }, refresh: asyncAction { await store.loadLists(sharing: sharing) },
      blockedReason: blockedReason,
      run: asyncAction { request in
        let message =
          if let id = request.savedWorkflowID, let workflow = store.listed(id) {
            savedWorkflowMessage(
              skillPrefix: prefix, workflowId: id, workflowName: workflow.name,
              details: request.description, reviewPlanFirst: request.reviewPlanFirst)
          } else {
            workflowMessage(
              skillPrefix: prefix, description: request.description,
              reviewPlanFirst: request.reviewPlanFirst)
          }
        await composer.sendWorkflowMessage(message)
      }, draft: { composer.text })
  }
  static func saveSource(
    composer: ComposerStore, offered: Bool, planName: String?, workflowID: String?,
    blockedReason: @escaping @MainActor () -> String?
  ) -> WorkflowSaveSource? {
    guard offered, workflowSkills(skillNames: composer.skills.map(\.name)).saves else { return nil }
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
private struct WorkflowDetailAdapter: PageAdapter {
  let connection: ConnectionStore
  let store: WorkflowsStore
  let workflowID: String
  let routes: WorkflowRoutes
  let back: VoidAction
  let open: IDAction
  var local = Fields()
  var identity: AnyHashable { workflowID }
  @Observable final class Fields {
    var acceptedProposalID: String?
    var plannerOpen: Bool?
    let expanded = NativeValue.local(false)
    var sharing = false
    let banner = NativeValue<TransientBanner?>.local(nil)
    @ObservationIgnored weak var panel: NativeView?
    @ObservationIgnored weak var chat: NativeView?
    @ObservationIgnored var chatID: String?
  }
  private var offered: ServerPages? { connection.pages?.offered }
  private var detail: WorkflowDetail? { store.details[workflowID]?.value }
  private var planningSessionID: String? {
    detail.flatMap { $0.workflow.sharedWithMe ? nil : $0.planningSessionId }
  }
  private var planningJournal: SessionTasksStore? { planningSessionID.flatMap { connection.tasks($0) } }
  func render(in page: PageAdapterContent<Self>) {
    page.banner(local.banner)
    page.load("workflow", key: workflowID) { await store.loadDetail(workflowID) }
    page.poll("runs", key: workflowID, every: WorkflowsStore.runsRefresh) {
      if detail?.workflow.isDraft == false { await store.loadRuns(workflowID) }
    }
    if let planningSessionID {
      page.load("journal", key: planningSessionID) { await planningJournal?.load() }
      if let source = detail.flatMap({
        descriptionSourceToPlace(workflow: $0, entries: planningJournal?.entries ?? [])
      }) {
        page.load("position", key: [planningSessionID, source]) {
          await store.placeSource(sessionID: planningSessionID, entryID: source)
        }
      }
    }
    if offered?.automations == true {
      page.load("automations", key: workflowID) { await connection.pages?.loadAutomations() }
    }
    if local.sharing {
      page.load("grants", key: workflowID) { await store.loadGrants(workflowID) }
      page.present(
        AutomationShareSheet.make(
          grants: store.grants[workflowID], subject: .workflow, isSaving: store.isSavingGrant,
          error: store.grantError, add: { _ = await store.grant(workflowID, to: $0) },
          remove: { _ = await store.revoke(workflowID, from: $0) }, done: dismissShare),
        id: workflowID, title: "Share this workflow", size: CGSize(width: 480, height: 460),
        onDismiss: dismissShare)
    } else {
      page.dismissSheet()
    }
    switch store.details[workflowID] {
    case .loaded(let detail):
      let proposal = planningJournal.flatMap { journal in
        workflowPlanProposal(
          workflow: detail, entries: journal.entries,
          sourcePosition: detail.descriptionSource.flatMap { store.sourcePositions[$0] } ?? .unknown
        )
      }
      let showsPlanner =
        !detail.workflow.sharedWithMe && (local.plannerOpen ?? detail.workflow.isDraft)
      page.show(
        WorkflowDetailView(
          state: state(detail, proposal: proposal), actions: actions(detail, proposal: proposal),
          plannerExpanded: local.expanded,
          planner: showsPlanner ? planner(detail, in: page.context) : nil))
    case .failed(let error):
      let missing = if case .HttpStatus(404, _) = error { true } else { false }
      let buttons = [
        ContentAction("Workflows", symbol: "chevron.backward", in: page.context, action: back),
        missing
          ? nil
          : ContentAction(
            "Try Again", in: page.context,
            action: asyncAction { await store.loadDetail(workflowID) }),
      ].compactMap(\.self)
      page.unavailable(
        missing ? "This workflow couldn’t be found." : "Couldn’t load this workflow.",
        symbol: "flowchart",
        message: missing ? "It may have been deleted, or the link is out of date." : nil,
        actions: buttons,
        identifier: missing ? "workflow-detail-not-found" : "workflow-detail-load-error")
    case .idle, .loading, nil:
      let spinner = LoadingCaptionView(title: "Loading workflow…")
      spinner.identify("workflow-detail-loading")
      page.show(spinner)
    }
  }
  private func state(_ detail: WorkflowDetail, proposal: PlanProposal?) -> WorkflowDetailState {
    let wf = detail.workflow
    var out = WorkflowDetailState(id: wf.id, name: wf.name, description: wf.description)
    out.isDraft = wf.isDraft
    if wf.sharedWithMe { out.sharedBy = wf.ownerDisplayName ?? "another user" }
    let hasChanges = proposal?.hasChanges == true
    out.share =
      offered?.workflowSharing == true && !wf.sharedWithMe
      ? (offered?.sharingDisabled == true
        ? .disabled("Sharing is turned off on this server.")
        : wf.shareable
          ? .enabled
          : .disabled(
            "This workflow was saved before sharing was available. Clone it, then share the copy."))
      : nil
    (out.canRun, out.isCloning) = (!wf.isDraft && !hasChanges, store.isCloning)
    out.offersAutomations = offered?.automations == true
    if let proposed = proposal?.newDescription {
      out.proposedDescription = proposed
      out.usesProposedDescription = local.acceptedProposalID == proposal?.entryId
    }
    let steps = proposal.flatMap { $0.steps.isEmpty ? nil : $0.steps } ?? detail.steps
    (out.graph, out.hasUnsavedPlan) = (WorkflowGraphState(steps: steps), hasChanges)
    out.isSavingPlan = store.busyIDs.contains(wf.id)
    out.planError = store.planErrors[wf.id]?.message
    if case .failed(let error) = planningJournal?.journal { out.proposalError = error.message }
    if offered?.automations == true, !wf.isDraft, !wf.sharedWithMe, let pages = connection.pages {
      out.automations = WorkflowsMapping.automations(
        pages.automations, workflowID: wf.id, now: .now)
    }
    if !wf.isDraft {
      out.runs = CreationLoad.project(
        store.runs[wf.id], loading: .loading, failed: { .failed($0.message) },
        loaded: { runs in
          let stopping = connection.stoppingRuns(runs + runs.flatMap { store.descendants(of: $0) })
          return .loaded(
            runs.map {
              WorkflowsMapping.run($0, owned: !wf.sharedWithMe, store: store, stopping: stopping)
            })
        })
    }
    out.hasMoreRuns = store.runCursors[wf.id] != nil
    out.isLoadingMoreRuns = store.loadingMoreRuns.contains(wf.id)
    out.hasPlanningSession = planningSessionID != nil
    out.actionError = store.actionError?.message
    return out
  }
  private func actions(_ detail: WorkflowDetail, proposal: PlanProposal?) -> WorkflowDetailActions {
    let wf = detail.workflow
    var acts = WorkflowDetailActions()
    (acts.back, acts.run) = (back, { routes.run(wf) })
    acts.dismissError = { store.actionError = nil }
    acts.clone = asyncAction { await store.clone(wf.id) }
    acts.retryProposal = asyncAction { await planningJournal?.retry() }
    if offered?.automations == true, !wf.sharedWithMe {
      acts.createAutomation = { routes.createAutomation(wf) }
    }
    if !wf.sharedWithMe {
      acts.delete = asyncAction { if await store.delete(wf.id) { back() } }
      (acts.editPlan, acts.closePlanner) = ({ local.plannerOpen = true }, closePlanner)
      acts.share = { local.sharing = true }
      acts.saveDescription = { await saveDescription($0, detail, proposal) }
    } else {
      (acts.editPlan, acts.delete) = ({}, {})
    }
    if let proposal {
      acts.savePlan = {
        let description = planSaveDescription(
          workflow: detail, proposal: proposal,
          useProposed: local.acceptedProposalID == proposal.entryId)
        Task {
          if await store.savePlan(wf.id, steps: proposal.steps, description: description) {
            local.banner.value = TransientBanner(message: "Plan saved")
          }
        }
      }
      acts.chooseProposedDescription = { local.acceptedProposalID = $0 ? proposal.entryId : nil }
    }
    (acts.openSession, acts.openTask) = (routes.openSession, routes.openTask)
    (acts.openAutomation, acts.openWorkflow) = (routes.openAutomation, open)
    acts.runControl = asyncAction { runID, control in
      if let run = run(runID) {
        await connection.applyWorkflowControl(
          control, run: run, planName: run.workflowName ?? wf.name, workflowID: wf.id)
      }
    }
    acts.taskAction = asyncAction { runID, stepID, action in
      if let run = run(runID), let step = run.steps.first(where: { $0.id == stepID }) {
        await store.perform(action, task: step.name, in: run, workflowID: wf.id)
      }
    }
    acts.loadMoreRuns = asyncAction { await store.loadMoreRuns(wf.id) }
    acts.loadMoreDescendants = asyncAction { runID in
      if let run = run(runID) { await store.loadMoreDescendants(of: run, workflowID: wf.id) }
    }
    return acts
  }
  private func dismissShare() {
    store.dismissGrantError()
    local.sharing = false
  }
  private func closePlanner() { (local.plannerOpen, local.expanded.value) = (false, false) }
  private func run(_ id: String) -> WorkflowRun? {
    let listed = store.runs[workflowID]?.value ?? []
    return listed.first { $0.id == id }
      ?? listed.lazy.flatMap { store.descendants(of: $0) }.first { $0.id == id }
  }
  private func saveDescription(_ text: String, _ detail: WorkflowDetail, _ proposal: PlanProposal?)
    async -> String?
  {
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
  private func planner(_ detail: WorkflowDetail, in context: ViewContext) -> NativeView {
    let chatView: NativeView? = planningSessionID.flatMap { id in
      if local.chatID == id, let view = local.chat { return view }
      let view = routes.chat(id)
      (local.chatID, local.chat) = (id, view)
      return view
    }
    let chat =
      chatView ?? WorkflowPlannerStart(start: { routes.plan(detail) }).makeView(in: context)
    let openSession: VoidAction? = planningSessionID.map { id in
      { @MainActor in routes.openSession(id) }
    }
    let model = WorkflowPlannerPanel(
      title: detail.steps.isEmpty ? "Create plan" : "Edit plan", expanded: local.expanded,
      openSession: openSession, close: closePlanner, content: { chat })
    if let mounted = local.panel {
      model.update(mounted, in: context)
      return mounted
    }
    let panel = model.makeView(in: context)
    local.panel = panel
    return panel
  }
}
enum HarnessCatalogAdapter {
  static func offersCatalog(_ detail: HarnessDetail) -> Bool {
    harnessInventoryFamily(harness: detail.harness) != nil && (detail.ready || detail.canFix)
  }
  static func catalog(_ load: Load<HarnessInventoryRecord>?, detail: HarnessDetail)
    -> HarnessCatalogState?
  {
    guard offersCatalog(detail) else { return nil }
    let (harness, host) = (detail.harness, detail.hostName)
    var state = HarnessCatalogState()
    state.firstTab = detail.ready ? .mcpServers : .settings
    guard let read = load?.value else {
      let failed = if case .failed = load { true } else { false }
      state.isLoading = !failed
      let note = { (noun: String) in
        failed ? "Couldn\u{2019}t load \(noun) from \(host)." : "Loading \(noun)\u{2026}"
      }
      (state.serversNotice, state.skillsNotice) = (note("MCP servers"), note("skills"))
      state.pluginsNotice = note("plugins")
      return state
    }
    func notice(_ read: InventoryReadState, _ noun: String, empty: Bool) -> String? {
      read == .loaded
        ? (empty ? "No \(noun) found on \(host)." : nil)
        : read == .unsupported && noun == "MCP servers"
          ? "Please update host \(host) to list MCP servers."
          : "Couldn\u{2019}t load \(noun) from \(host)."
    }
    state.skillsOpen = harnessInventoryFamily(harness: harness).map(harnessSkillPagesOpen) ?? false
    (state.servers, state.skills) = (read.mcpServers, read.skills)
    state.plugins = read.plugins.map { row in
      var plugin = row
      plugin.skillsNotice = row.skillsNotice?.replacingOccurrences(of: "{host}", with: host)
      plugin.mcpNotice = row.mcpNotice?.replacingOccurrences(of: "{host}", with: host)
      return plugin
    }
    state.serversNotice = notice(read.mcpRead, "MCP servers", empty: state.servers.isEmpty)
    state.skillsNotice = notice(read.skillsRead, "skills", empty: state.skills.isEmpty)
    state.pluginsNotice = notice(read.pluginsRead, "plugins", empty: state.plugins.isEmpty)
    return state
  }
  static func switching(_ catalog: HarnessCatalogState, _ switching: [String: Bool], prefix: String)
    -> HarnessCatalogState
  {
    var shown = catalog
    shown.servers = catalog.servers.map { server in
      guard server.switchHarness != nil, let asked = switching[prefix + server.id] else {
        return server
      }
      var updated = server
      updated.isOff = !asked
      shown.serverSwitches[server.id] = HarnessMcpSwitch(
        isOn: asked, isLocked: server.switchLocked, isSaving: true)
      return updated
    }
    return shown
  }
  static func skillPage(_ skill: InventorySkill, load: Load<SkillContentRecord>?, host: String)
    -> HarnessSkillPageState
  {
    let plugin = skill.name.split(separator: ":", maxSplits: 1).first.map(String.init)
    var page = HarnessSkillPageState(
      name: skill.name, backTitle: skill.name.contains(":") ? plugin ?? "Skills" : "Skills")
    switch load {
    case .loaded(let content):
      (page.description, page.content) = (content.description, content.content)
      page.truncated = content.truncated
    case .failed(let error):
      page.notice =
        error.message.contains("HTTP 501")
        ? "Update \(host) to see skill contents." : "Couldn\u{2019}t load skill contents."
    case .idle, .loading, nil: page.notice = "Loading skill contents\u{2026}"
    }
    return page
  }
  static func probing(
    _ catalog: HarnessCatalogState, tools: [String: Load<McpToolsRead>], prefix: String,
    harness: String, host: String
  ) -> HarnessCatalogState {
    guard let family = harnessInventoryFamily(harness: harness),
      harnessSkillPagesOpen(family: family)
    else { return catalog }
    let probes = catalog.servers.map { tools[prefix + $0.id] }
    if probes.contains(where: { $0 == .loaded(.routeMissing) }) { return catalog }
    var probed = catalog
    probed.probesServers = true
    let failed = HarnessMcpStatus(label: "Failed to connect", tone: .failed)
    func note(_ text: String, _ status: HarnessMcpStatus? = nil) -> (
      HarnessMcpProbe?, HarnessMcpStatus?
    ) { (.notice(text), status) }
    for (server, load) in zip(catalog.servers, probes) {
      let outcome: (HarnessMcpProbe?, HarnessMcpStatus?) =
        switch load {
        case nil, .idle, .loaded(.routeMissing): (nil, nil)
        case .loading: (.loading, nil)
        case .failed: note("Couldn\u{2019}t reach \(server.title).")
        case .loaded(.hostOutdated): note("Update \(host) to list tools.")
        case .loaded(.busy):
          note("Host is busy probing other MCP servers. Collapse and reopen to retry.")
        case .loaded(.probed(let tools, .connected, let truncated)):
          (
            .tools(
              tools.map { HarnessMcpTool(name: $0.name, description: $0.description) },
              truncated: truncated),
            HarnessMcpStatus(
              label: "Connected", tone: .connected,
              toolCount:
                "\(tools.count)\(truncated ? "+" : "") \(tools.count == 1 ? "tool" : "tools")")
          )
        case .loaded(.probed(_, .needsAuth, _)):
          note(
            "Authentication required. Harness sign-in credentials cannot be reused for this probe.",
            HarnessMcpStatus(label: "Needs auth", tone: .attention))
        case .loaded(.probed(_, .unreachable, _)):
          note("Couldn\u{2019}t reach this MCP server.", failed)
        case .loaded(.probed(_, .timeout, _)): note("MCP probe timed out.", failed)
        case .loaded(.probed(_, .unsupported, _)):
          note("This MCP configuration cannot be probed from the host.", failed)
        }
      (probed.serverProbes[server.id], probed.serverStatuses[server.id]) = outcome
    }
    return probed
  }
}
enum HarnessFixAdapter {
  static func detail(_ detail: HarnessDetail, startup: Load<HarnessStartupRead>?, notice: String?)
    -> HarnessDetailState
  {
    let host = detail.hostName
    let startupSection: HarnessDetailState.Startup =
      switch startup {
      case nil, .idle, .loading: .loading
      case .failed: .unavailable("Couldn\u{2019}t load launch settings from \(host).")
      case .loaded(.notReported): .hidden
      case .loaded(.hostOutdated): .unavailable("Update \(host) to see launch settings.")
      case .loaded(.loaded(let loaded)): startupLoaded(loaded, host: host)
      }
    let credAction: String? = detail.credentialAction.map {
      $0 == .switchAccount ? "Switch Account" : $0 == .signInAgain ? "Sign In Again" : "Reconfigure"
    }
    return HarnessDetailState(
      harness: detail.harness, name: detail.name, hostName: host, status: detail.status,
      isReady: detail.ready,
      warning: detail.warning.map {
        HarnessDetailState.Warning(
          message: $0.message, action: detail.canFix ? $0.actionLabel : nil)
      }, credentialLabel: detail.credentialLabel,
      credentialDescription: detail.credentialDescription,
      credentialWarning: detail.credentialWarning, credentialAction: credAction, notice: notice,
      startup: startupSection)
  }
  static func mode(for action: HarnessCredentialAction, detail: HarnessDetail) -> HarnessFixMode {
    action == .switchAccount ? .switch : detail.mode
  }
  private static func startupLoaded(_ loaded: HarnessStartup, host: String)
    -> HarnessDetailState.Startup
  {
    var envNote =
      loaded.environment == nil
      ? (loaded.hostOutdated
        ? "Update \(host) to see environment settings."
        : "Cannot separate environment values for this env wrapper. Command and arguments are shown unchanged.")
      : (loaded.inheritsEnvironment
        ? "Inherited values are not listed." : "Inherited environment cleared.")
    if loaded.environment != nil, !loaded.unset.isEmpty {
      envNote += " Removed before applying overrides: \(loaded.unset.joined(separator: ", "))."
    }
    let count = loaded.argCount
    return .loaded(
      HarnessStartupState(
        command: loaded.command, found: loaded.found, source: loaded.source,
        listsEnvironment: loaded.environment != nil,
        environment: (loaded.environment ?? []).map {
          HarnessStartupState.Variable(name: $0.name, value: $0.value)
        }, environmentNote: envNote, arguments: loaded.args ?? [],
        argumentsNote: loaded.args == nil && count > 0
          ? "\(count) configured argument\(count == 1 ? "" : "s"). Update \(host) to view values."
          : "None configured"))
  }
  static func sheet(
    _ phase: HarnessFixPhase, mode: HarnessFixMode, detail: HarnessDetail, isChecking: Bool
  ) -> HarnessFixSheetState? {
    let (name, host, isClaude) = (detail.name, detail.hostName, detail.harness.contains("claude"))
    guard let sheetPhase = sheetPhase(phase, name: name, isClaude: isClaude) else { return nil }
    let title: String =
      switch phase {
      case .confirmSwitch: "Switch \(name) Account?"
      case .deviceCode, .waitingForOtherSignIn, .runCommand: "Sign In to \(name) on \(host)"
      case .managedGateway: "Set Up Managed Gateway on \(host)"
      case .failed:
        mode == .update
          ? "Couldn\u{2019}t Update \(name)"
          : mode == .install
            ? "Couldn\u{2019}t Install \(name)" : "Couldn\u{2019}t Reconfigure \(name)"
      case .working:
        mode == .switch
          ? "Switching \(name) Account\u{2026}"
          : mode == .update
            ? "Updating \(name)\u{2026}"
            : mode == .install ? "Installing \(name)\u{2026}" : "Reconfiguring \(name)\u{2026}"
      case .idle, .needsSetup, .done: "Set Up \(name) on \(host)"
      }
    return HarnessFixSheetState(
      title: title, hostName: host, phase: sheetPhase, isChecking: isChecking)
  }
  private static func sheetPhase(_ phase: HarnessFixPhase, name: String, isClaude: Bool)
    -> HarnessFixSheetState.Phase?
  {
    switch phase {
    case .idle: nil
    case .confirmSwitch(let account): .confirmSwitch(account: account, asksForEmail: isClaude)
    case .working(let message): .working(message)
    case .deviceCode(let login):
      .deviceCode(
        link: URL(string: login.verificationUrl).flatMap {
          $0.scheme == "https" && $0.host() != nil ? $0 : nil
        }, code: login.userCode, expiresAt: login.expiresAt.unixDate)
    case .waitingForOtherSignIn: .waitingForOtherSignIn
    case .runCommand(let command, let stillNotReady):
      .runCommand(
        command: command,
        hint: isClaude
          ? "Open the link it prints, then paste the code from your browser back into the terminal."
          : "Open the link it prints and enter the one-time code.", stillNotReady: stillNotReady)
    case .managedGateway(let stillNotReady):
      .runCommand(
        command: "omni setup",
        hint: "Choose \(name), then select the Databricks Unity Gateway credential.",
        stillNotReady: stillNotReady)
    case .needsSetup(let message): .needsSetup(message)
    case .failed(let message): .failed(message)
    case .done(let message): .done(message)
    }
  }
}
enum HarnessSetupAdapter {
  struct Progress {
    var catalog: Load<HarnessSetupCatalog>
    var detected: [DetectedCredential] = []
    var isInstalling = false
    var isSaving = false
    var notice, error: String?
  }
  static func sheet(_ plan: HarnessSetupPlan?, progress: Progress) -> HarnessSetupSheetState {
    guard let plan else {
      let loadError = progress.catalog.errorMessage
      return HarnessSetupSheetState(
        name: "Harness", hostName: "Host", isLoading: loadError == nil,
        errorMessage: loadError ?? progress.error)
    }
    let steps = plan.steps.map { step -> HarnessSetupStepState in
      let status: HarnessSetupStepState.Status =
        step.status == .done ? .done : step.status == .todo ? .todo : .unknown
      let control: HarnessSetupStepState.Control =
        switch step.control {
        case .none: .none
        case .install: .install
        case .credential(let enabled): .credential(enabled: enabled)
        case .command(let command): .command(command)
        }
      return HarnessSetupStepState(
        id: step.kind, title: step.title, detail: step.detail, status: status, control: control,
        loginCommand: step.command)
    }
    return HarnessSetupSheetState(
      name: plan.label, hostName: plan.hostName ?? "the host", steps: steps, allDone: plan.allDone,
      needsOmniSetup: plan.needsOmniSetup, isInstalling: progress.isInstalling,
      isSavingCredential: progress.isSaving,
      adoptableSource: adoptableHarnessCredential(
        harness: plan.harness, detected: progress.detected)?.source, notice: progress.notice,
      errorMessage: progress.error)
  }
  static func credential(
    _ choice: HarnessCredentialChoice, harness: String, detected: [DetectedCredential]
  ) -> HarnessCredentialInput? {
    switch choice {
    case .apiKey(let key): .key(secret: key)
    case .gateway(let url, let key): .gateway(baseUrl: url, secret: key)
    case .adopt:
      adoptableHarnessCredential(harness: harness, detected: detected)?.envVar.map {
        .adopt(envVar: $0)
      }
    }
  }
  static func rows(_ inventory: [HarnessInventoryRow]) -> [HarnessesSettingsRow] {
    inventory.map {
      HarnessesSettingsRow(
        id: $0.harness, name: $0.name, description: $0.description, status: $0.status,
        isReady: $0.ready, needsSetup: $0.needsSetup)
    }
  }
}
enum CustomAgentsAdapter {
  static var harnesses: [AgentHarnessOption] {
    agentHarnessChoices().map { AgentHarnessOption(id: $0.id, label: $0.label) }
  }
  static func draft(_ form: AgentForm) -> AgentDraft {
    AgentDraft(
      name: form.name, description: form.description, instructions: form.instructions,
      harness: form.harness, model: form.model,
      mcpServers: form.mcpServers.map {
        McpServerForm(
          name: $0.name, transport: $0.transport == .http ? .http : .stdio, command: $0.command,
          arguments: $0.arguments, environment: $0.environment, url: $0.url, headers: $0.headers)
      })
  }
  static func problem(_ form: AgentForm) -> String? { agentDraftProblem(draft: draft(form)) }
  static func rows(_ agents: [ManagedAgent]) -> [CustomAgentRow] {
    agents.map {
      CustomAgentRow(
        id: $0.id, name: $0.name, description: $0.description, harness: $0.harnessLabel,
        created: $0.createdAt?.unixDate, edited: $0.updatedAt?.unixDate)
    }
  }
  static func form(_ config: AgentConfig) -> CustomAgentConfigForm {
    CustomAgentConfigForm(
      id: config.id, name: config.name, description: config.description ?? "",
      instructions: config.instructions ?? "", model: config.model ?? "",
      harness: config.harness ?? "",
      mcpServers: config.mcpServers.map { server in
        let target = server.url ?? ([server.command ?? ""] + server.args).joined(separator: " ")
        let edit =
          server.editable
          ? MCPServerEdit(
            name: server.name, originalName: server.name, isNew: false, transport: server.transport,
            description: server.description, url: server.url ?? "", command: server.command ?? "",
            arguments: server.args.joined(separator: " "),
            credentials: server.credentialNames.map { MCPCredentialEdit(name: $0, existing: true) })
          : nil
        return CustomAgentMCPServer(
          id: server.name, summary: "\(server.transport) \u{00B7} \(target)",
          isEditable: server.editable, edit: edit)
      })
  }
  static func edit(_ form: CustomAgentConfigForm) -> AgentConfigEdit {
    AgentConfigEdit(
      description: form.description, instructions: form.instructions, model: form.model,
      harness: form.harness, removedMcpServers: form.removedMCPServers.sorted(),
      mcpServers: form.mcpEdits.values.filter { !form.removedMCPServers.contains($0.name) }.sorted {
        $0.name < $1.name
      }.map { edit in
        McpServerEdit(
          name: edit.name, transport: edit.transport, description: edit.description, url: edit.url,
          command: edit.command,
          args: edit.arguments.split(whereSeparator: \.isWhitespace).map(String.init),
          credentials: edit.credentials.map {
            let action: CredentialAction =
              $0.action == .keep ? .keep : $0.action == .replace ? .replace : .remove
            return CredentialEdit(
              name: $0.name, value: $0.value, action: action, existing: $0.existing)
          })
      })
  }
}
