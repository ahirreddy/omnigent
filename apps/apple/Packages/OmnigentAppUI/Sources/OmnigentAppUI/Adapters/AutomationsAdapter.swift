import Foundation
import Observation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

struct AutomationsAdapter: PageAdapter {
  let connection: ConnectionStore
  let open: IDAction
  var defaults = UserDefaults.standard
  var openWorkflow: IDAction?
  var local = Fields()
  var identity: AnyHashable { ObjectIdentifier(connection) }
  @Observable final class Fields {
    var filter: AutomationsFilter = .all
    var sort: AutomationsSort = .nextRun
    var search = ""
    var editingID: String?
    var draft = AutomationDraftState()
    var isSaving = false
    var saveError: String?
    var worktreeCheck = AutomationWorktreeCheck.unavailable
    var detailID: String?
    var sharing: (id: String, continuesSession: Bool)?
    let banner = NativeValue<TransientBanner?>.local(nil)
    var showGuide = false
    let time = NativeValue<Date>.local(.now)
    var typeDrafts: [String: AutomationDraftState] = [:]
  }
  func render(in page: PageAdapterContent<Self>) {
    guard let pages = connection.pages else {
      page.unavailable("Automations are unavailable", symbol: "clock")
      return
    }
    page.banner(local.banner)
    page.load("catalog", key: connection.health.reconnections) {
      await pages.loadAutomations()
      await pages.loadAutomationCatalog()
      if pages.offered?.automationProjects == true { await pages.loadAutomationProjects() }
      if pages.offered?.automationTriggers == true { await pages.loadLongMessageHosts() }
    }
    if page.isVisible {
      if let src = pages.takePendingAutomationSource() {
        var next = AutomationsMapping.newDraft(catalog: pages.automationCatalog.value)
        (next.name, next.continuesSession) = (src.title, false)
        (next.sourceSessionID, next.sourceSessionTitle) = (src.sessionID, src.title)
        if let agent = src.agentID { next.agentID = agent }
        if let host = src.hostID { next.hostID = host }
        (next.workspace, next.model) = (src.workspace ?? "", src.model ?? "")
        next.effort = src.effort ?? ""
        (local.detailID, local.draft) = (nil, next)
        present(id: "")
      }
      if let workflow = connection.workflows?.pendingAutomation {
        connection.workflows?.pendingAutomation = nil
        local.detailID = nil
        local.draft = AutomationsMapping.workflowDraft(
          workflow, catalog: pages.automationCatalog.value)
        present(id: "")
      }
      if let requested = pages.requestedAutomationID {
        (pages.requestedAutomationID, local.detailID) = (nil, requested)
        if pages.requestedAutomationShare, let item = automation(pages, id: requested) {
          shareAction(pages, automation: item)?()
        }
        pages.requestedAutomationShare = false
      }
    }
    if let id = local.detailID, let item = automation(pages, id: id) {
      page.show(
        AutomationDetailAdapter(
          pages: pages, automation: item, open: open, back: { local.detailID = nil },
          edit: { edit(pages, id: id) }, share: shareAction(pages, automation: item),
          notify: { local.banner.value = TransientBanner(message: $0) }, connection: connection,
          openWorkflow: openWorkflow), id: id)
    } else {
      page.minuteClock(local.time)
      page.show(
        AutomationsView(
          state: AutomationsMapping.state(
            pages: pages, filter: local.filter, sort: local.sort, search: local.search,
            now: local.time.value), actions: actions(pages)), retain: true)
    }
    let guide = AutomationsIntroPresenter(connection: connection, defaults: defaults)
    if let targetID = local.editingID {
      page.present(
        AutomationEditorAdapter(parent: self, pages: pages, targetID: targetID),
        id: "editor-\(targetID)", title: targetID.isEmpty ? "New automation" : "Edit automation",
        size: CGSize(width: 600, height: 720)
      ) { if local.editingID == targetID { local.editingID = nil } }
    } else if let target = local.sharing {
      let closeShare: VoidAction = {
        pages.dismissAutomationGrantError()
        if local.sharing?.id == target.id { local.sharing = nil }
      }
      page.load("grants", key: target.id) { await pages.loadAutomationGrants(target.id) }
      page.present(
        AutomationShareSheet.make(
          grants: pages.automationGrants[target.id], continuesSession: target.continuesSession,
          isSaving: pages.isSavingAutomationGrant, error: pages.automationGrantError,
          add: { await pages.grantAutomationAccess(target.id, to: $0) },
          remove: { await pages.revokeAutomationAccess(target.id, from: $0) }, done: closeShare),
        id: "share-\(target.id)", title: "Share this automation",
        size: CGSize(width: 480, height: 460), onDismiss: closeShare)
    } else if local.detailID == nil && (local.showGuide || guide.shouldPresent) {
      page.present(
        guide.guide { [weak page] in page?.dismissSheet() }, id: "intro", title: "Automations",
        size: CGSize(width: 800, height: 540)
      ) {
        guide.markSeen()
        local.showGuide = false
      }
    } else {
      page.dismissSheet()
    }
  }
  private func automation(_ pages: PagesStore, id: String) -> Automation? {
    pages.automations.value?.first { $0.id == id }
      ?? pages.sharedAutomations.value?.first { $0.id == id }
  }
  private func shareAction(_ pages: PagesStore, automation: Automation) -> VoidAction? {
    guard pages.offered?.automationSharing == true, !automation.sharedWithMe,
      ShareAdapter.unavailableReason(pages.offered, automation: automation) == nil
    else { return nil }
    return { local.sharing = (automation.id, automation.continuesSession) }
  }
  var sessionLink: String {
    SidebarAdapter.webURL(
      server: connection.connectedServer, sessionID: triggerSessionLinkPlaceholder())?
      .absoluteString ?? ""
  }
  func actions(_ pages: PagesStore) -> AutomationsActions {
    var acts = AutomationsActions()
    (acts.filter, acts.sort) = ({ (local.filter, local.search) = ($0, $1) }, { local.sort = $0 })
    acts.edit = { edit(pages, id: $0) }
    (acts.showIntro, acts.openSession) = ({ local.showGuide = true }, open)
    acts.dismissError = pages.dismissAutomationError
    acts.setPaused = asyncAction(pages.setAutomationPaused)
    acts.delete = asyncAction(pages.deleteAutomation)
    acts.retry = asyncAction(pages.loadAutomations)
    acts.create = {
      local.draft = AutomationsMapping.newDraft(catalog: pages.automationCatalog.value)
      present(id: "")
    }
    acts.createTrigger = { id in
      guard let source = TriggerSource(id: id) else { return }
      let base = AutomationsMapping.newDraft(catalog: pages.automationCatalog.value)
      local.draft = AutomationTriggerMapping.newDraft(
        source, base: base,
        schedule: AutomationsMapping.triggerSchedule(
          pages.offered, continuesSession: true, inSandbox: base.runsInSandbox))
      present(id: "")
      if pages.offered?.automationMcpServices == true {
        Task { await pages.loadAutomationMcpServices() }
      }
    }
    acts.runNow = asyncAction {
      await Self.runNow(
        pages, id: $0,
        started:
          "Run triggered, it will start shortly. Open automation details to check run history.",
        notify: { local.banner.value = TransientBanner(message: $0) })
    }
    if pages.offered?.automationsV2 == true { acts.openDetail = { local.detailID = $0 } }
    if pages.offered?.automationClone == true {
      acts.clone = asyncAction { id in
        guard let item = pages.automations.value?.first(where: { $0.id == id }),
          let copy = await pages.cloneAutomation(item)
        else { return }
        local.banner.value = TransientBanner(message: automationCloneMessage(clone: copy))
        if pages.offered?.automationsV2 == true { local.detailID = copy.id }
      }
    }
    if pages.offered?.automationSharing == true {
      acts.share = { id in
        if let item = pages.automations.value?.first(where: { $0.id == id }) {
          local.sharing = (id, item.continuesSession)
        }
      }
    }
    if pages.offered?.automationSharedWithMe == true {
      acts.loadShared = asyncAction(pages.loadSharedAutomations)
      acts.loadMoreShared = asyncAction(pages.loadMoreSharedAutomations)
    }
    return acts
  }
  private func edit(_ pages: PagesStore, id: String) {
    guard let item = pages.automations.value?.first(where: { $0.id == id }) else { return }
    local.draft = AutomationsMapping.draft(item, workflows: pages.offered?.workflows == true)
    present(id: id)
  }
  private func present(id: String) {
    (local.saveError, local.typeDrafts) = (nil, [:])
    if id.isEmpty {
      local.draft = AutomationsMapping.withDefaultProject(
        local.draft, offered: connection.pages?.offered)
    }
    local.editingID = id
  }
  func save(_ pages: PagesStore, saved: Automation?) {
    guard !local.isSaving else { return }
    local.isSaving = true
    let offered = pages.offered
    let sendsOverrides = AutomationEditorMapping.sendsOverrides(pages: pages, draft: local.draft)
    if saved == nil, local.draft.trigger != nil,
      AutomationsMapping.scheduleProblem(
        local.draft.schedule, saved: nil, anchored: offered?.automationsV2 == true, now: .now,
        limits: AutomationsMapping.limits(local.draft, offered: offered)) != nil
    {
      local.draft.schedule = AutomationsMapping.triggerSchedule(
        offered, continuesSession: local.draft.continuesSession,
        inSandbox: local.draft.runsInSandbox)
    }
    let saving = AutomationEditorMapping.withWorkflowSessions(local.draft)
    let triggerPrompt =
      saving.trigger == nil
      ? ""
      : AutomationEditorMapping.triggerPrompt(
        pages: pages, draft: saving, saved: saved, sessionLink: sessionLink)
    let prompt = AutomationsMapping.prompt(
      saving, triggerPrompt: triggerPrompt,
      skillPrefix: AutomationEditorMapping.skillPrefix(pages, agentID: saving.agentID),
      workerWorkflowIDs: offered?.workflows == true && offered?.sessionCreateWorkflowId == true)
    let request = AutomationsMapping.request(
      saving, prompt: prompt, saved: saved, sessionModes: offered?.automationSessionModes == true,
      sendsOverrides: sendsOverrides,
      sendsMcpServices: AutomationEditorMapping.showsMcpServices(offered, draft: saving),
      storesWorkflow: offered?.scheduledTaskWorkflowId == true)
    let fromSession = saved == nil && local.draft.sourceSessionID != nil
    Task {
      guard
        let filed = await AutomationsMapping.withProject(
          request, draft: saving, pages: pages, list: connection.sessionList)
      else {
        local.isSaving = false
        local.saveError =
          "Couldn\u{2019}t create the project \u{201C}\(saving.projectName ?? "")\u{201D}."
        return
      }
      let didSave = await pages.saveAutomation(filed, editing: saved)
      local.isSaving = false
      if didSave {
        local.editingID = nil
        if saved == nil { local.banner.value = TransientBanner(message: "Automation created") }
        if fromSession, offered?.automationsV2 == true,
          let created = pages.automations.value?.first(where: {
            $0.sourceSessionId != nil && $0.name == filed.name.trimmingCharacters(in: .whitespaces)
          })
        {
          local.detailID = created.id
        }
      } else {
        local.saveError = pages.automationError?.message
        pages.dismissAutomationError()
      }
    }
  }
  func editor(_ pages: PagesStore, targetID: String) -> AutomationEditorSheet {
    let saved = targetID.isEmpty ? nil : pages.automations.value?.first { $0.id == targetID }
    var inputs = AutomationEditorMapping.Inputs(
      draft: local.draft, saved: saved, sessionLink: sessionLink, isSaving: local.isSaving,
      saveError: local.saveError)
    inputs.worktreeCheck = local.worktreeCheck
    inputs.replaceSchedule = { local.draft.schedule = $0 }
    inputs.workflows = connection.workflows?.owned.value ?? []
    inputs.browseFolders = AutomationsMapping.folderBrowser(connection.creation())
    inputs.switchTriggerEvent = {
      if let trigger = local.draft.trigger { local.draft.trigger = trigger.switched(toEvent: $0) }
    }
    inputs.switchTriggerType = { id in
      let current = local.draft.trigger?.source.id
      local.draft = AutomationTriggerMapping.switchedType(
        local.draft, to: id, kept: &local.typeDrafts, offered: pages.offered)
      if id != nil, id != current, pages.offered?.automationMcpServices == true {
        Task { await pages.loadAutomationMcpServices() }
      }
    }
    return AutomationEditorSheet(
      draft: NativeValue.bind(local, \.draft),
      context: AutomationEditorMapping.context(pages: pages, inputs: inputs),
      save: { save(pages, saved: saved) }, cancel: { local.editingID = nil })
  }
  @MainActor @discardableResult static func runNow(
    _ pages: PagesStore, id: String, started: String, notify: @escaping IDAction
  ) async -> Bool {
    if await pages.runAutomation(id) {
      notify(started)
      return true
    }
    let conflict = if case .HttpStatus(409, _) = pages.automationError { true } else { false }
    notify(conflict ? "This run is already in progress" : "Couldn\u{2019}t start the run")
    pages.dismissAutomationError()
    return false
  }
  @MainActor static func createFromSession(
    _ connection: ConnectionStore, matches: PaletteSessionMatches? = nil, show: @escaping VoidAction
  ) -> (@MainActor (UISession) -> Void)? {
    guard let pages = connection.pages, let offered = pages.offered, offered.automations,
      offered.automationSourceSessions
    else { return nil }
    let list = connection.sessionList
    return { summary in
      let session = matches?.record(summary.id, connection: connection) ?? list.session(summary.id)
      let config = session?.configuration
      pages.requestAutomation(
        from: AutomationSource(
          sessionID: summary.id, title: summary.title, agentID: config?.agentId,
          hostID: config?.hostId,
          workspace: session.map(\.workspace).flatMap { $0.isEmpty ? nil : $0 },
          model: config?.modelOverride, effort: config?.effort))
      show()
    }
  }
  static func offersAutomation(from session: CoreSession?) -> Bool {
    session?.automationSourceId == nil && session?.configuration?.agentId?.isEmpty == false
  }
}
private struct AutomationEditorAdapter: PageAdapter {
  let parent: AutomationsAdapter
  let pages: PagesStore
  let targetID: String
  var local = Harness()
  var identity: AnyHashable { targetID }
  final class Harness { var agentID: String? }
  func render(in page: PageAdapterContent<Self>) {
    if page.isVisible {
      var draft = parent.local.draft
      let (previous, id) = (local.agentID, draft.agentID)
      local.agentID = id
      if let previous, previous != id {
        let saved = targetID.isEmpty ? nil : pages.automations.value?.first { $0.id == targetID }
        AutomationsMapping.restoreOverrides(&draft, from: saved?.agentId == id ? saved : nil)
        if saved == nil {
          let agent = pages.automationCatalog.value?.agents.first { $0.id == id }
          draft.permissionMode = AutomationEditorMapping.newAutomationPermission(agent)
        }
        parent.local.draft = draft
      }
    }
    let draft = parent.local.draft
    page.show(parent.editor(pages, targetID: targetID))
    if let source = AutomationModelSource.of(draft, pages: pages) {
      page.load("models", key: source) { await source.load(pages) }
    }
    let query = AutomationsMapping.worktreeQuery(draft, pages: pages)
    page.load("worktree", key: query) {
      parent.local.worktreeCheck = .checking
      guard (try? await Task.sleep(for: .milliseconds(400))) != nil else { return }
      let check = await AutomationsMapping.worktreeCheck(
        query, creation: parent.connection.creation())
      if !Task.isCancelled { parent.local.worktreeCheck = check }
    }
    page.load("choices", key: targetID) {
      if pages.offered?.workflows == true { await parent.connection.workflows?.loadOwned() }
      if AutomationEditorMapping.showsMcpServices(pages.offered, draft: draft) {
        await pages.loadAutomationMcpServices()
      }
    }
  }
}
struct AutomationsIntroPresenter {
  let connection: ConnectionStore
  let defaults: UserDefaults
  static func seenKey(baseURL: String?, userID: String?) -> String? {
    baseURL.flatMap { base in userID.map { "omnigent.automationsIntro.v1.\(base).\($0)" } }
  }
  private var key: String? {
    Self.seenKey(
      baseURL: connection.connectedServer?.baseUrl, userID: connection.connectedServer?.userId)
  }
  var shouldPresent: Bool {
    connection.pages?.automations.value != nil && key.map { !defaults.bool(forKey: $0) } == true
  }
  func guide(dismiss: @escaping VoidAction) -> AutomationsIntro {
    AutomationsIntro(
      steps: AutomationsIntro.steps(
        sessionModes: connection.pages?.offered?.automationSessionModes == true,
        sandboxes: connection.creationStore?.catalog.value?.managedSandboxes == true,
        triggers: connection.pages?.offered?.automationTriggers == true),
      appName: connection.pages?.offered?.branding?.appName ?? AppBranding.defaultAppName,
      dismiss: dismiss)
  }
  func markSeen() { if let key, !defaults.bool(forKey: key) { defaults.set(true, forKey: key) } }
}
extension PageAdapterContent {
  func minuteClock(_ date: NativeValue<Date>) {
    poll("time", key: "minute", every: .seconds(60)) { date.value = .now }
  }
}
struct AutomationDetailAdapter: PageAdapter {
  let pages: PagesStore
  let automation: Automation
  let open: IDAction
  let back, edit: VoidAction
  var share: VoidAction?
  var notify: IDAction = { _ in }
  var connection: ConnectionStore?
  var openWorkflow: IDAction?
  var readsRunsEvery: Duration = .seconds(30)
  var local = Fields()
  var identity: AnyHashable { automation.id }
  @Observable final class Fields {
    var highlighted: String?
    let time = NativeValue<Date>.local(.now)
    @ObservationIgnored var openURL = ViewContext().openURL
  }
  func render(in page: PageAdapterContent<Self>) {
    local.openURL = page.context.openURL
    page.show(AutomationDetailView(state: detailState(now: local.time.value), actions: actions))
    page.minuteClock(local.time)
    if let pending = pages.startedRuns[automation.id] ?? local.highlighted {
      page.load("started", key: pending) {
        guard let runID = pages.startedRuns[automation.id] else { return }
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(120))
        while clock.now < deadline {
          await reloadRuns()
          guard !Task.isCancelled, pages.startedRuns[automation.id] == runID else { return }
          if (pages.automationRuns[automation.id]?.value ?? []).contains(where: { $0.id == runID })
          {
            (pages.startedRuns[automation.id], local.highlighted) = (nil, runID)
            if (try? await Task.sleep(for: .seconds(3))) != nil, local.highlighted == runID {
              local.highlighted = nil
            }
            return
          }
          guard (try? await Task.sleep(for: .seconds(4))) != nil else { return }
        }
        pages.startedRuns[automation.id] = nil
      }
    }
    page.poll("runs", key: automation.id, every: readsRunsEvery) { await reloadRuns() }
  }
  func stop() { local.highlighted = nil }
  private var showsRunSteps: Bool { pages.offered?.workflows == true && !automation.sharedWithMe }
  private var actions: AutomationDetailActions {
    var acts = AutomationDetailActions()
    let id = automation.id
    (acts.back, acts.edit, acts.share, acts.openSession) = (back, edit, share, open)
    acts.dismissError = pages.dismissAutomationError
    acts.delete = asyncAction { if await pages.deleteAutomation(id) { back() } }
    acts.setPaused = asyncAction { await pages.setAutomationPaused(id, $0) }
    var runTasks = WorkflowDetailActions()
    runTasks.openSession = open
    if let connection {
      runTasks.openTask = { sessionID, stepID in
        connection.tasks(sessionID)?.taskToShow = stepID
        open(sessionID)
      }
      runTasks.openWorkflow = openWorkflow
      if let workflows = connection.workflows {
        runTasks.runControl = asyncAction { planID, control in
          guard let (steps, run) = plan(planID) else { return }
          await connection.applyWorkflowControl(
            control, run: run, planName: steps.planName, workflowID: nil)
          await reloadRuns()
        }
        runTasks.taskAction = asyncAction { planID, stepID, action in
          guard let (_, run) = plan(planID), let step = run.steps.first(where: { $0.id == stepID })
          else { return }
          await workflows.perform(action, task: step.name, in: run, workflowID: nil)
          await reloadRuns()
        }
      }
    }
    (acts.openPullRequest, acts.runTasks) = ({ local.openURL($0) }, runTasks)
    acts.retry = asyncAction { await pages.loadAutomationRuns(id) }
    acts.runNow = asyncAction {
      if await AutomationsAdapter.runNow(
        pages, id: id, started: "Run triggered, it will start shortly", notify: notify)
      {
        await pages.loadAutomationRuns(id)
      }
    }
    return acts
  }
  private func plan(_ planID: String) -> (AutomationRunSteps, WorkflowRun)? {
    guard connection != nil else { return nil }
    let runs = pages.automationRuns[automation.id]?.value ?? []
    for (runID, steps) in pages.automationRunSteps[automation.id] ?? [:] {
      if let run = runs.first(where: { $0.id == runID }),
        let workflowRun = workflowRun(steps, of: run), workflowRun.id == planID
      {
        return (steps, workflowRun)
      }
    }
    return nil
  }
  private func reloadRuns() async {
    await pages.loadAutomationRuns(automation.id)
    if pages.offered?.automationRunPullRequests == true, !automation.sharedWithMe {
      await pages.loadAutomationRunPullRequests(automation.id)
    }
    if showsRunSteps { await pages.loadAutomationRunSteps(automation.id) }
  }
  private func detailState(now: Date) -> AutomationDetailState {
    let catalog = pages.automationCatalog.value
    var schedule = automation.isTrigger ? "Runs when new items match" : automation.scheduleText
    if !automation.isTrigger, let next = automation.nextRunAt {
      schedule +=
        " \u{00B7} Next run "
        + formatNextRun(nextRunAt: next, now: Int64(now.timeIntervalSince1970))
    }
    let shown = triggerPromptDisplay(prompt: automation.prompt, isTrigger: automation.isTrigger)
    let hostLabel: String =
      if automation.runsInSandbox { "New Sandbox" } else if let id = automation.hostId {
        catalog?.hosts.first { $0.hostId == id }?.name
          ?? (automation.sharedWithMe ? "The owner\u{2019}s host" : id)
      } else { "Most recently active host" }
    let agent = catalog?.agents.first { $0.id == automation.agentId }
    var state = AutomationDetailState(
      id: automation.id, name: automation.name, isPaused: automation.state == .paused,
      scheduleText: schedule, prompt: shown.text, agent: agent?.name ?? automation.agentId,
      host: hostLabel)
    state.isTrigger = automation.isTrigger
    state.promptTitle =
      automation.sourceSessionId != nil
      ? "Additional instructions" : (shown.instructionsOnly ? "Instructions" : "Prompt")
    if automation.sharedWithMe {
      state.sharedBy = automation.ownerName
    } else if pages.offered?.automationSharing == true {
      state.canShare = true
      state.shareDisabledReason = ShareAdapter.unavailableReason(
        pages.offered, automation: automation)
    }
    if let source = automation.sourceSessionId {
      (state.startsFrom, state.startsFromSessionID) =
        automation.sharedWithMe
        ? ("Each run starts with a copy of a session the owner chose.", nil)
        : ("Source session", source)
    }
    let model = automation.modelOverride.flatMap { id in
      id.isEmpty ? nil : (AutomationEditorMapping.claudeModels.first { $0.id == id }?.name ?? id)
    }
    let effort = automation.reasoningEffort.flatMap { id in
      id.isEmpty
        ? nil
        : (AutomationEditorMapping.claudeEfforts.first { $0.id == id }?.name ?? id.capitalized)
    }
    let permission: String = {
      guard let mode = automation.permissionMode, !mode.isEmpty,
        !(mode == "default" && agent?.harnessId != "claude-native")
      else { return "Agent default" }
      let options = agent.flatMap { creationApprovalModeMenu(agent: $0)?.options } ?? []
      return options.first { $0.value == mode }?.title ?? mode
    }()
    var rows: [(String, String)] = [
      ("Agent", agent?.name ?? automation.agentId), ("Host", hostLabel),
      ("Model", model ?? "Agent default"), ("Effort", effort ?? "Agent default"),
      ("Permission mode", permission),
      (
        "Session",
        automation.continuesSession ? "Continue in the same session" : "New session each run"
      ),
      (
        "Workspace",
        automation.workspace
          ?? (automation.runsInSandbox ? "Sandbox default" : "Host home directory")
      ),
    ]
    if !automation.sharedWithMe,
      automation.projectId != nil || pages.offered?.automationProjects == true
    {
      let name = (pages.automationProjects.value ?? []).first { $0.id == automation.projectId }?
        .name
      rows.append(("Project", name ?? automation.projectId ?? "No project"))
    }
    rows += [
      ("Timezone", automation.timezone),
      ("Cost limit per run", describeCostLimit(maxCostUsd: automation.maxCostUsd)),
    ]
    state.configuration = rows.map(AutomationConfigField.init)
    if automation.continuesSession, automation.sessionId != nil {
      state.configurationNote =
        "Model, effort, and permission mode are the saved launch settings. The continued session may have changed settings since it started."
    }
    let runsLoad = pages.automationRuns[automation.id]
    state.isBusy = pages.busyAutomationIDs.contains(automation.id)
    state.actionError = pages.automationError?.message
    (state.isLoadingRuns, state.runsError) = (runsLoad?.isLoading == true, runsLoad?.errorMessage)
    let runs = runsLoad?.value ?? []
    let pullRequests = pages.automationRunPullRequests[automation.id] ?? [:]
    let plans = showsRunSteps ? pages.automationRunSteps[automation.id] : nil
    let stopping: Set<String> =
      connection.map { conn in
        conn.stoppingRuns(
          runs.compactMap { run in plans?[run.id].flatMap { workflowRun($0, of: run) } })
      } ?? []
    let (acting, calendar) = (connection?.workflows?.runActions ?? [], Calendar.current)
    state.runs = runs.map { run in
      let steps = plans?[run.id]
      let showsActivity = steps?.isCurrent ?? true
      let indicator: AutomationRunRow.Indicator =
        switch run.status {
        case .failed, .incomplete: .failed
        case .skipped: .skipped
        case .starting, .running: .inFlight
        case .succeeded where showsActivity && run.sessionRunning: .sessionRunning
        case .succeeded: run.unread ? .unread : .completed
        case .scheduled, .unknown: .queued
        }
      var shown = AutomationRunRow(
        id: run.id, indicator: indicator,
        timestamp: Self.timestamp(run.startedAt.unixDate, now: now, calendar: calendar))
      shown.duration = run.duration
      shown.statusLabel =
        run.inFlightLabel ?? (showsActivity && run.sessionRunning ? "Session running" : nil)
      (shown.failureStage, shown.failureReason) = (run.failureStage, run.failureReason)
      (shown.errorDetail, shown.sessionCost) = (run.errorDetail, run.sessionCost)
      (shown.needsApproval, shown.sessionID) = (showsActivity && run.needsApproval, run.sessionId)
      shown.isHighlighted = local.highlighted == run.id
      if let prs = pullRequests[run.id], !prs.pullRequests.isEmpty {
        shown.pullRequestSummary = prs.summary
        shown.pullRequests = prs.pullRequests.compactMap { item in
          URL(string: item.url).map {
            AutomationRunPullRequest(
              url: $0, number: item.number, title: item.title ?? item.repository,
              status: item.statusLabel, repository: item.repository,
              origin: item.createdByRun ? "Opened by this run" : "Worked on by this run")
          }
        }
      }
      if let steps, connection != nil {
        shown.statusText = automationRunStatusText(steps: steps)
        if let wfRun = workflowRun(steps, of: run) {
          let (working, acts, isStopping) = (
            wfRun.sessionStatus == .running, automationRunTakesActions(steps: steps),
            stopping.contains(wfRun.id)
          )
          var tasks = WorkflowRunRowState(
            id: wfRun.id, sessionID: wfRun.sessionId, title: steps.planName ?? "Workflow",
            startedAt: run.startedAt.unixDate, glyph: .waiting, stateLabel: "")
          if acts {
            tasks.control = workflowRunControl(
              run: wfRun, sessionWorking: working, stopping: isStopping, owned: true)
          }
          tasks.isActing = acting.contains(wfRun.id)
          let graph = WorkflowGraphState(
            steps: steps.steps,
            runSteps: workflowRunSteps(
              run: wfRun, sessionWorking: working, stopping: isStopping, owned: acts))
          (tasks.steps, tasks.graph, tasks.workflowLinkID) = (graph.steps, graph, steps.workflowId)
          shown.tasks = tasks
        }
      }
      return shown
    }
    return state
  }
  private func workflowRun(_ steps: AutomationRunSteps, of run: AutomationRun) -> WorkflowRun? {
    guard let sessionID = run.sessionId, let connection else { return nil }
    let live = connection.conversations[sessionID].map { TasksAdapter.isWorking($0, summary: nil) }
    let listed = connection.sessionList.session(sessionID).map {
      $0.status == .running || $0.backgroundWorkRunning
    }
    let working = live == true || (listed ?? (run.status == .running || run.sessionRunning))
    return automationRunWorkflowRun(
      steps: steps, sessionId: sessionID, startedAt: run.startedAt,
      sessionWorking: steps.isCurrent && working)
  }
  private static func timestamp(_ date: Date, now: Date, calendar: Calendar) -> String {
    let time = date.formatted(date: .omitted, time: .shortened)
    if calendar.isDate(date, inSameDayAs: now) { return "Today, \(time)" }
    if let prev = calendar.date(byAdding: .day, value: -1, to: now),
      calendar.isDate(date, inSameDayAs: prev)
    {
      return "Yesterday, \(time)"
    }
    let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
    let day =
      sameYear
      ? date.formatted(.dateTime.month(.abbreviated).day())
      : date.formatted(.dateTime.month(.abbreviated).day().year())
    return "\(day), \(time)"
  }
}
