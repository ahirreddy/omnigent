import Foundation
import Observation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

struct AutomationsAdapter: PageAdapter {
  let connection: ConnectionStore
  let open: @MainActor (String) -> Void
  var defaults = UserDefaults.standard
  var openWorkflow: (@MainActor (String) -> Void)?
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
    if page.isVisible { followRequests(pages) }
    if let id = local.detailID, let automation = automation(pages, id: id) {
      page.show(
        AutomationDetailAdapter(
          pages: pages, automation: automation, open: open, back: { local.detailID = nil },
          edit: { edit(pages, id: id) }, share: shareAction(pages, automation: automation),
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
    presentSheet(in: page, pages: pages)
  }
  private func followRequests(_ pages: PagesStore) {
    if let source = pages.takePendingAutomationSource() {
      local.detailID = nil
      var next = AutomationsMapping.newDraft(catalog: pages.automationCatalog.value)
      (next.name, next.continuesSession, next.sourceSessionID, next.sourceSessionTitle) = (
        source.title, false, source.sessionID, source.title
      )
      if let agent = source.agentID { next.agentID = agent }
      if let host = source.hostID { next.hostID = host }
      (next.workspace, next.model, next.effort) = (
        source.workspace ?? "", source.model ?? "", source.effort ?? ""
      )
      local.draft = next
      present(id: "")
    }
    if let workflow = connection.workflows?.pendingAutomation {
      connection.workflows?.pendingAutomation = nil
      local.detailID = nil
      local.draft = AutomationsMapping.workflowDraft(
        workflow, catalog: pages.automationCatalog.value)
      present(id: "")
    }
    guard let requested = pages.requestedAutomationID else { return }
    (pages.requestedAutomationID, local.detailID) = (nil, requested)
    if pages.requestedAutomationShare, let automation = automation(pages, id: requested) {
      shareAction(pages, automation: automation)?()
    }
    pages.requestedAutomationShare = false
  }
  private func presentSheet(in page: PageAdapterContent<Self>, pages: PagesStore) {
    let guide = AutomationsIntroPresenter(connection: connection, defaults: defaults)
    if let targetID = local.editingID {
      page.present(
        AutomationEditorAdapter(parent: self, pages: pages, targetID: targetID),
        id: "editor-\(targetID)", title: targetID.isEmpty ? "New automation" : "Edit automation",
        size: CGSize(width: 600, height: 720)
      ) { if local.editingID == targetID { local.editingID = nil } }
    } else if let target = local.sharing {
      page.load("grants", key: target.id) { await pages.loadAutomationGrants(target.id) }
      page.present(
        AutomationShareSheet.make(
          grants: pages.automationGrants[target.id], continuesSession: target.continuesSession,
          isSaving: pages.isSavingAutomationGrant, error: pages.automationGrantError,
          add: { await pages.grantAutomationAccess(target.id, to: $0) },
          remove: { await pages.revokeAutomationAccess(target.id, from: $0) },
          done: {
            pages.dismissAutomationGrantError()
            local.sharing = nil
          }), id: "share-\(target.id)", title: "Share this automation",
        size: CGSize(width: 480, height: 460)
      ) {
        pages.dismissAutomationGrantError()
        if local.sharing?.id == target.id { local.sharing = nil }
      }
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
  private func shareAction(_ pages: PagesStore, automation: Automation) -> (@MainActor () -> Void)?
  {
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
    var actions = AutomationsActions()
    actions.filter = { (local.filter, local.search) = ($0, $1) }
    actions.sort = { local.sort = $0 }
    actions.create = {
      local.draft = AutomationsMapping.newDraft(catalog: pages.automationCatalog.value)
      present(id: "")
    }
    actions.createTrigger = { id in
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
    actions.edit = { edit(pages, id: $0) }
    if pages.offered?.automationsV2 == true { actions.openDetail = { local.detailID = $0 } }
    actions.setPaused = asyncAction(pages.setAutomationPaused)
    actions.runNow = asyncAction {
      await Self.runNow(
        pages, id: $0,
        started:
          "Run triggered, it will start shortly. Open automation details to check run history.",
        notify: { local.banner.value = TransientBanner(message: $0) })
    }
    actions.showIntro = { local.showGuide = true }
    actions.delete = asyncAction(pages.deleteAutomation)
    if pages.offered?.automationClone == true {
      actions.clone = asyncAction { id in
        guard let automation = pages.automations.value?.first(where: { $0.id == id }),
          let copy = await pages.cloneAutomation(automation)
        else { return }
        local.banner.value = TransientBanner(message: automationCloneMessage(clone: copy))
        if pages.offered?.automationsV2 == true { local.detailID = copy.id }
      }
    }
    if pages.offered?.automationSharing == true {
      actions.share = { id in
        if let automation = pages.automations.value?.first(where: { $0.id == id }) {
          local.sharing = (id, automation.continuesSession)
        }
      }
    }
    if pages.offered?.automationSharedWithMe == true {
      (actions.loadShared, actions.loadMoreShared) = (
        asyncAction(pages.loadSharedAutomations), asyncAction(pages.loadMoreSharedAutomations)
      )
    }
    actions.openSession = { open($0) }
    (actions.retry, actions.dismissError) = (
      asyncAction(pages.loadAutomations), pages.dismissAutomationError
    )
    return actions
  }
  private func edit(_ pages: PagesStore, id: String) {
    guard let automation = pages.automations.value?.first(where: { $0.id == id }) else { return }
    local.draft = AutomationsMapping.draft(automation, workflows: pages.offered?.workflows == true)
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
    let sendsOverrides = AutomationEditorMapping.sendsOverrides(pages: pages, draft: local.draft)
    if saved == nil, local.draft.trigger != nil,
      AutomationsMapping.scheduleProblem(
        local.draft.schedule, saved: nil, anchored: pages.offered?.automationsV2 == true, now: .now,
        limits: AutomationsMapping.limits(local.draft, offered: pages.offered)) != nil
    {
      local.draft.schedule = AutomationsMapping.triggerSchedule(
        pages.offered, continuesSession: local.draft.continuesSession,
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
      workerWorkflowIDs: pages.offered?.workflows == true
        && pages.offered?.sessionCreateWorkflowId == true)
    let request = AutomationsMapping.request(
      saving, prompt: prompt, saved: saved,
      sessionModes: pages.offered?.automationSessionModes == true, sendsOverrides: sendsOverrides,
      sendsMcpServices: AutomationEditorMapping.showsMcpServices(pages.offered, draft: saving),
      storesWorkflow: pages.offered?.scheduledTaskWorkflowId == true)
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
        if fromSession, pages.offered?.automationsV2 == true,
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
    inputs.switchTriggerEvent = { event in
      if let trigger = local.draft.trigger {
        local.draft.trigger = trigger.switched(toEvent: event)
      }
    }
    inputs.replaceSchedule = { local.draft.schedule = $0 }
    inputs.switchTriggerType = { id in
      let current = local.draft.trigger?.source.id
      local.draft = AutomationTriggerMapping.switchedType(
        local.draft, to: id, kept: &local.typeDrafts, offered: pages.offered)
      if id != nil, id != current, pages.offered?.automationMcpServices == true {
        Task { await pages.loadAutomationMcpServices() }
      }
    }
    inputs.workflows = connection.workflows?.owned.value ?? []
    inputs.browseFolders = AutomationsMapping.folderBrowser(connection.creation())
    return AutomationEditorSheet(
      draft: NativeValue.bind(local, \.draft),
      context: AutomationEditorMapping.context(pages: pages, inputs: inputs),
      save: { save(pages, saved: saved) }, cancel: { local.editingID = nil })
  }
  @MainActor @discardableResult
  static func runNow(
    _ pages: PagesStore, id: String, started: String, notify: @escaping @MainActor (String) -> Void
  ) async -> Bool {
    if await pages.runAutomation(id) {
      notify(started)
      return true
    }
    if case .HttpStatus(409, _) = pages.automationError {
      notify("This run is already in progress")
    } else {
      notify("Couldn\u{2019}t start the run")
    }
    pages.dismissAutomationError()
    return false
  }
  @MainActor static func createFromSession(
    _ connection: ConnectionStore, matches: PaletteSessionMatches? = nil,
    show: @escaping @MainActor () -> Void
  ) -> (@MainActor (OmnigentUIComponents.SessionSummary) -> Void)? {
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
  static func offersAutomation(from session: OmnigentCoreFFI.SessionSummary?) -> Bool {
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
      do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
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
    guard let baseURL, let userID else { return nil }
    return "omnigent.automationsIntro.v1.\(baseURL).\(userID)"
  }
  private var key: String? {
    Self.seenKey(
      baseURL: connection.connectedServer?.baseUrl, userID: connection.connectedServer?.userId)
  }
  var shouldPresent: Bool {
    guard connection.pages?.automations.value != nil, let key else { return false }
    return !defaults.bool(forKey: key)
  }
  func guide(dismiss: @escaping @MainActor () -> Void) -> AutomationsIntro {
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
  let open: @MainActor (String) -> Void
  let back: @MainActor () -> Void
  let edit: @MainActor () -> Void
  var share: (@MainActor () -> Void)?
  var notify: @MainActor (String) -> Void = { _ in }
  var connection: ConnectionStore?
  var openWorkflow: (@MainActor (String) -> Void)?
  var readsRunsEvery: Duration = .seconds(30)
  var local = Fields()
  var identity: AnyHashable { automation.id }
  @Observable final class Fields {
    var highlighted: String?
    let time = NativeValue<Date>.local(.now)
    @ObservationIgnored var openURL = NativeViewContext().openURL
  }
  func render(in page: PageAdapterContent<Self>) {
    local.openURL = page.context.openURL
    page.show(AutomationDetailView(state: detailState(now: local.time.value), actions: actions))
    page.minuteClock(local.time)
    if let pending = pages.startedRuns[automation.id] ?? local.highlighted {
      page.load("started", key: pending) { await awaitStartedRun() }
    }
    page.poll("runs", key: automation.id, every: readsRunsEvery) { await reloadRuns() }
  }
  func stop() { local.highlighted = nil }
  private var showsRunSteps: Bool { pages.offered?.workflows == true && !automation.sharedWithMe }
  private func awaitStartedRun() async {
    guard let runID = pages.startedRuns[automation.id] else { return }
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: .seconds(120))
    do {
      while clock.now < deadline {
        await reloadRuns()
        guard !Task.isCancelled, pages.startedRuns[automation.id] == runID else { return }
        if (pages.automationRuns[automation.id]?.value ?? []).contains(where: { $0.id == runID }) {
          (pages.startedRuns[automation.id], local.highlighted) = (nil, runID)
          try await Task.sleep(for: .seconds(3))
          if local.highlighted == runID { local.highlighted = nil }
          return
        }
        try await Task.sleep(for: .seconds(4))
      }
    } catch { return }
    pages.startedRuns[automation.id] = nil
  }
  private var actions: AutomationDetailActions {
    var actions = AutomationDetailActions()
    let (id, notify) = (automation.id, notify)
    (actions.back, actions.edit, actions.share, actions.openSession) = (back, edit, share, open)
    actions.delete = asyncAction { if await pages.deleteAutomation(id) { back() } }
    actions.runNow = asyncAction {
      if await AutomationsAdapter.runNow(
        pages, id: id, started: "Run triggered, it will start shortly", notify: notify)
      {
        await pages.loadAutomationRuns(id)
      }
    }
    actions.setPaused = asyncAction { await pages.setAutomationPaused(id, $0) }
    actions.openPullRequest = { local.openURL($0) }
    actions.runTasks = runTaskActions()
    actions.retry = asyncAction { await pages.loadAutomationRuns(id) }
    actions.dismissError = pages.dismissAutomationError
    return actions
  }
  private func runTaskActions() -> WorkflowDetailActions {
    var actions = WorkflowDetailActions()
    actions.openSession = open
    guard let connection else { return actions }
    actions.openTask = { sessionID, stepID in
      connection.tasks(sessionID)?.taskToShow = stepID
      open(sessionID)
    }
    actions.openWorkflow = openWorkflow
    guard let workflows = connection.workflows else { return actions }
    actions.runControl = asyncAction { planID, control in
      guard let (steps, run) = plan(planID) else { return }
      await connection.applyWorkflowControl(
        control, run: run, planName: steps.planName, workflowID: nil)
      await reloadRuns()
    }
    actions.taskAction = asyncAction { planID, stepID, action in
      guard let (_, run) = plan(planID), let step = run.steps.first(where: { $0.id == stepID })
      else { return }
      await workflows.perform(action, task: step.name, in: run, workflowID: nil)
      await reloadRuns()
    }
    return actions
  }
  private func plan(_ planID: String) -> (AutomationRunSteps, WorkflowRun)? {
    guard connection != nil else { return nil }
    let runs = pages.automationRuns[automation.id]?.value ?? []
    for (runID, steps) in pages.automationRunSteps[automation.id] ?? [:] {
      guard let run = runs.first(where: { $0.id == runID }),
        let workflowRun = workflowRun(steps, of: run), workflowRun.id == planID
      else { continue }
      return (steps, workflowRun)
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
      if automation.runsInSandbox {
        "New Sandbox"
      } else if let id = automation.hostId {
        catalog?.hosts.first { $0.hostId == id }?.name
          ?? (automation.sharedWithMe ? "The owner\u{2019}s host" : id)
      } else { "Most recently active host" }
    var state = AutomationDetailState(
      id: automation.id, name: automation.name, isPaused: automation.state == .paused,
      scheduleText: schedule, prompt: shown.text,
      agent: catalog?.agents.first { $0.id == automation.agentId }?.name ?? automation.agentId,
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
      if automation.sharedWithMe {
        state.startsFrom = "Each run starts with a copy of a session the owner chose."
      } else {
        (state.startsFrom, state.startsFromSessionID) = ("Source session", source)
      }
    }
    state.configuration = configuration(host: hostLabel)
    if automation.continuesSession, automation.sessionId != nil {
      state.configurationNote =
        "Model, effort, and permission mode are the saved launch settings. The continued session may have changed settings since it started."
    }
    let runs = pages.automationRuns[automation.id]
    (state.isBusy, state.actionError, state.isLoadingRuns, state.runsError) = (
      pages.busyAutomationIDs.contains(automation.id), pages.automationError?.message,
      runs?.isLoading == true, runs?.errorMessage
    )
    state.runs = runRows(now: now, calendar: .current)
    return state
  }
  private func configuration(host: String) -> [AutomationConfigField] {
    let agent = pages.automationCatalog.value?.agents.first { $0.id == automation.agentId }
    let model = automation.modelOverride.flatMap { modelID in
      modelID.isEmpty
        ? nil : (AutomationEditorMapping.claudeModels.first { $0.id == modelID }?.name ?? modelID)
    }
    let effort = automation.reasoningEffort.flatMap { effortID in
      effortID.isEmpty
        ? nil
        : (AutomationEditorMapping.claudeEfforts.first { $0.id == effortID }?.name
          ?? effortID.capitalized)
    }
    let permission: String = {
      guard let mode = automation.permissionMode, !mode.isEmpty,
        !(mode == "default" && agent?.harnessId != "claude-native")
      else { return "Agent default" }
      let options = agent.flatMap { creationApprovalModeMenu(agent: $0)?.options } ?? []
      return options.first { $0.value == mode }?.title ?? mode
    }()
    var fields = [
      AutomationConfigField(label: "Agent", value: agent?.name ?? automation.agentId),
      AutomationConfigField(label: "Host", value: host),
      AutomationConfigField(label: "Model", value: model ?? "Agent default"),
      AutomationConfigField(label: "Effort", value: effort ?? "Agent default"),
      AutomationConfigField(label: "Permission mode", value: permission),
      AutomationConfigField(
        label: "Session",
        value: automation.continuesSession ? "Continue in the same session" : "New session each run"
      ),
      AutomationConfigField(
        label: "Workspace",
        value: automation.workspace
          ?? (automation.runsInSandbox ? "Sandbox default" : "Host home directory")),
    ]
    if !automation.sharedWithMe,
      automation.projectId != nil || pages.offered?.automationProjects == true
    {
      let name = (pages.automationProjects.value ?? []).first { $0.id == automation.projectId }?
        .name
      fields.append(
        AutomationConfigField(label: "Project", value: name ?? automation.projectId ?? "No project")
      )
    }
    fields.append(AutomationConfigField(label: "Timezone", value: automation.timezone))
    fields.append(
      AutomationConfigField(
        label: "Cost limit per run", value: describeCostLimit(maxCostUsd: automation.maxCostUsd)))
    return fields
  }
  private func runRows(now: Date, calendar: Calendar) -> [AutomationRunRow] {
    let runs = pages.automationRuns[automation.id]?.value ?? []
    let pullRequests = pages.automationRunPullRequests[automation.id] ?? [:]
    let plans = showsRunSteps ? pages.automationRunSteps[automation.id] : nil
    let stopping: Set<String> =
      connection.map { conn in
        conn.stoppingRuns(
          runs.compactMap { run in plans?[run.id].flatMap { workflowRun($0, of: run) } })
      } ?? []
    let acting = connection?.workflows?.runActions ?? []
    return runs.map { run in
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
      (shown.failureStage, shown.failureReason, shown.errorDetail, shown.sessionCost) = (
        run.failureStage, run.failureReason, run.errorDetail, run.sessionCost
      )
      (shown.needsApproval, shown.sessionID, shown.isHighlighted) = (
        showsActivity && run.needsApproval, run.sessionId, local.highlighted == run.id
      )
      if let prs = pullRequests[run.id], !prs.pullRequests.isEmpty {
        shown.pullRequestSummary = prs.summary
        shown.pullRequests = prs.pullRequests.compactMap { pullRequest in
          URL(string: pullRequest.url).map {
            AutomationRunPullRequest(
              url: $0, number: pullRequest.number,
              title: pullRequest.title ?? pullRequest.repository, status: pullRequest.statusLabel,
              repository: pullRequest.repository,
              origin: pullRequest.createdByRun ? "Opened by this run" : "Worked on by this run")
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
    if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
      calendar.isDate(date, inSameDayAs: yesterday)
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
