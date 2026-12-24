import Foundation
import OmnigentCoreFFI
import OmnigentStores
import OmnigentUIComponents

enum AutomationsMapping {
  static func state(
    pages: PagesStore, filter: AutomationsFilter, sort: AutomationsSort = .nextRun, search: String,
    now: Date
  ) -> AutomationsViewState {
    let all = pages.automations.value ?? []
    let rows = arrangeAutomations(automations: all, filter: filter, sort: sort, search: search)
      .map { row($0, pages: pages, now: now) }
    var state = AutomationsViewState(
      rows: rows, hasAny: !all.isEmpty, isLoading: pages.automations.isLoading,
      loadError: pages.automations.errorMessage, actionError: pages.automationError?.message)
    if pages.offered?.automationTriggers == true { state.templates = TriggerTemplate.allCards }
    if pages.offered?.automationSharedWithMe == true {
      state.shared = shared(pages: pages, filter: filter, sort: sort, search: search, now: now)
    }
    return state
  }
  static func row(_ automation: Automation, pages: PagesStore, now: Date) -> AutomationRow {
    let canShare = !automation.sharedWithMe && pages.offered?.automationSharing == true
    return AutomationRow(
      automation, now: now, isBusy: pages.busyAutomationIDs.contains(automation.id),
      canShare: canShare,
      shareDisabledReason: canShare
        ? ShareAdapter.unavailableReason(pages.offered, automation: automation) : nil)
  }
  static func agents(
    _ catalog: OmnigentCoreFFI.CreationCatalog?, selectedID: String? = nil
  ) -> [AutomationOption] {
    let creatable = (catalog?.agents ?? []).filter(\.supportsCreation)
    return PickerVisibilityAdapter.shown(creatable, selectedID: selectedID).map {
      AutomationOption(id: $0.id, name: $0.name)
    }
  }
  static func newDraft(catalog: OmnigentCoreFFI.CreationCatalog?) -> AutomationDraftState {
    let agent = catalog?.agents.first(where: \.supportsCreation)
    var draft = AutomationDraftState(agentID: agent?.id ?? "")
    draft.hostID = catalog?.hosts.first { $0.status == "online" }?.hostId ?? ""
    draft.permissionMode = AutomationEditorMapping.newAutomationPermission(agent)
    return draft
  }
  static func triggerSchedule(_ offered: ServerPages?, continuesSession: Bool, inSandbox: Bool)
    -> ScheduleChoice
  {
    let hourly = ScheduleChoice(preset: .hourly)
    guard let offered, offered.automationsV2 else { return hourly }
    let minutes = Int(offered.automationTriggerPollMinutes)
    guard offered.automationSubhour || minutes >= 60 else { return hourly }
    let interval = ScheduleChoice(preset: .custom, frequency: .minutely, interval: minutes)
    let limits = ScheduleLimits(
      subhourSupported: offered.automationSubhour, continuesSession: continuesSession,
      onConnectedHost: !inSandbox, newSandboxSubhourSupported: offered.automationSubhourNewSandbox)
    return validateSchedule(model: interval, now: 0, allowPastEnd: true, limits: limits) == nil
      ? interval : hourly
  }
  static func draft(_ automation: Automation, workflows: Bool = false) -> AutomationDraftState {
    let schedule = parseScheduleRrule(rrule: automation.rrule)
    var draft = AutomationDraftState(
      name: automation.name, prompt: automation.prompt, agentID: automation.agentId,
      schedule: schedule, keptRule: schedule == nil ? automation.scheduleText : nil,
      continuesSession: automation.continuesSession)
    (draft.hostID, draft.workspace) = (automation.hostId ?? "", automation.workspace ?? "")
    (draft.baseBranch, draft.runsInSandbox) = (automation.baseBranch, automation.runsInSandbox)
    (draft.projectID, draft.maxCost) = (automation.projectId ?? "", automation.maxCostUsd ?? "")
    if !automation.timezone.isEmpty { draft.timezone = automation.timezone }
    draft.mcpServices = automation.mcpServices
    (draft.sourceSessionID, draft.isTrigger) = (automation.sourceSessionId, automation.isTrigger)
    restoreOverrides(&draft, from: automation)
    if automation.isTrigger, let config = decodeTriggerPrompt(prompt: automation.prompt) {
      return AutomationTriggerMapping.editDraft(
        config, base: draft, workflows: workflows, saved: automation)
    }
    let withoutHeader = stripTriggerHeader(prompt: automation.prompt)
    if withoutHeader != automation.prompt {
      draft.prompt = withoutHeader
    } else {
      let parts = splitTriggerPrompt(prompt: automation.prompt)
      (draft.prompt, draft.systemPrompt) = (parts.userPrompt, parts.systemPrompt)
    }
    if workflows { draft.prompt = openWorkflow(draft.prompt, stored: automation, in: &draft) }
    return draft
  }
  static func prompt(
    _ draft: AutomationDraftState, triggerPrompt: String, skillPrefix: String,
    workerWorkflowIDs: Bool = false
  ) -> String {
    if draft.trigger != nil { return triggerPrompt }
    let combined = combineTriggerPrompt(
      userPrompt: withWorkflow(draft.prompt, draft: draft, skillPrefix: skillPrefix),
      systemPrompt: draft.systemPrompt)
    return syncTriggerWorkflowId(prompt: combined, supported: workerWorkflowIDs)
  }
  static func request(
    _ draft: AutomationDraftState, prompt: String, saved: Automation?, sessionModes: Bool,
    sendsOverrides: Bool, sendsMcpServices: Bool = false, storesWorkflow: Bool = false
  ) -> AutomationDraft {
    AutomationDraft(
      name: draft.name, prompt: prompt,
      workflow: workflowChange(draft, prompt: prompt, saved: saved, supported: storesWorkflow),
      rrule: draft.schedule.map { rule($0, saved: saved) } ?? saved?.rrule ?? "",
      agentId: draft.agentID, timezone: draft.timezone,
      continuesSession: sessionModes ? draft.continuesSession : nil,
      hostId: draft.hostID.trimmedNonEmpty, workspace: draft.workspace.trimmedNonEmpty,
      baseBranch: draft.baseBranch, runsInSandbox: draft.runsInSandbox,
      projectId: draft.projectID.trimmedNonEmpty, sendsOverrides: sendsOverrides,
      modelOverride: draft.model.trimmedNonEmpty, reasoningEffort: draft.effort.trimmedNonEmpty,
      permissionMode: draft.permissionMode.trimmedNonEmpty,
      startNewSession: draft.startNewSession,
      mcpServices: sendsMcpServices ? draft.mcpServices : nil,
      maxCostUsd: draft.maxCost, sourceSessionId: saved == nil ? draft.sourceSessionID : nil)
  }
  static func limits(_ draft: AutomationDraftState, offered: ServerPages?) -> ScheduleLimits {
    ScheduleLimits(
      subhourSupported: offered?.automationSubhour == true,
      continuesSession: draft.continuesSession, onConnectedHost: !draft.runsInSandbox,
      newSandboxSubhourSupported: offered?.automationSubhourNewSandbox == true)
  }
  static func scheduleProblem(
    _ schedule: ScheduleChoice?, saved: Automation?, anchored: Bool, now: Date,
    limits: ScheduleLimits = ScheduleLimits(
      subhourSupported: true, continuesSession: true, onConnectedHost: true)
  ) -> String? {
    guard let schedule else { return nil }
    if !anchored, scheduleNeedsAnchoredScheduling(model: schedule) {
      return
        "This server does not support custom schedules or occurrence limits. Choose a supported frequency and ending to replace this schedule."
    }
    let unchanged = saved.map { storedRule($0) == schedule.rrule } ?? false
    return schedule.validationProblem(now: now, allowPastEnd: unchanged, limits: limits)
  }
  static func shared(
    pages: PagesStore, filter: AutomationsFilter, sort: AutomationsSort = .nextRun,
    search: String, now: Date
  ) -> SharedAutomationsState {
    .from(
      pages.sharedAutomations, cursor: pages.sharedAutomationsCursor,
      isLoadingMore: pages.isLoadingMoreSharedAutomations
    ) { all in
      arrangeAutomations(automations: all, filter: filter, sort: sort, search: search)
        .map { row($0, pages: pages, now: now) }
    }
  }

  // MARK: Projects, Rules & Worktrees
  static let defaultProjectName = "Omnigent Automation"
  static let ruleConversion = ScheduleModel.defaultRuleConversion
  static func withDefaultProject(_ draft: AutomationDraftState, offered: ServerPages?)
    -> AutomationDraftState
  {
    guard offered?.automationProjects == true, draft.projectID.isEmpty else { return draft }
    var filed = draft
    filed.projectName = defaultProjectName
    return filed
  }
  @MainActor
  static func withProject(
    _ request: OmnigentCoreFFI.AutomationDraft, draft: AutomationDraftState, pages: PagesStore,
    list: SessionListStore
  ) async -> OmnigentCoreFFI.AutomationDraft? {
    guard draft.projectID.isEmpty, let name = draft.projectName else { return request }
    let named = { (projects: [ProjectSummary]) in
      projects.first { $0.name == name && $0.id != nil }?.id
    }
    var filed = request
    if let id = named(pages.automationProjects.value ?? []) {
      filed.projectId = id
      return filed
    }
    if let id = await list.createProject(named: name)?.id {
      filed.projectId = id
    } else {
      await pages.loadAutomationProjects()
      guard let id = named(pages.automationProjects.value ?? []) else { return nil }
      filed.projectId = id
    }
    await pages.loadAutomationProjects()
    return filed
  }
  static func rule(_ schedule: ScheduleChoice, saved: Automation?) -> String {
    let built = schedule.rrule
    return saved.flatMap { storedRule($0) == built ? $0.rrule : nil } ?? built
  }
  static func storedRule(_ saved: Automation) -> String? {
    ScheduleModel.parsed(from: saved.rrule)?.rrule
  }
  struct WorktreeQuery: Hashable {
    let hostID: String
    let path: String
    let isOnline: Bool
  }
  @MainActor
  static func worktreeQuery(_ draft: AutomationDraftState, pages: PagesStore) -> WorktreeQuery? {
    let path = draft.workspace.trimmingCharacters(in: .whitespaces)
    guard !draft.runsInSandbox, !draft.hostID.isEmpty, path.hasPrefix("/") else { return nil }
    let host = pages.automationCatalog.value?.hosts.first { $0.hostId == draft.hostID }
    return WorktreeQuery(hostID: draft.hostID, path: path, isOnline: host?.status == "online")
  }
  @MainActor
  static func folderBrowser(_ creation: CreationStore?)
    -> (@MainActor (String, String?) async -> Result<FolderListing, FolderBrowseError>)?
  {
    guard let creation else { return nil }
    return { hostID, path in
      await creation.directory(hostID: hostID, path: path)
        .mapError { FolderBrowseError(message: $0.message) }
    }
  }
  @MainActor
  static func worktreeCheck(_ query: WorktreeQuery?, creation: CreationStore?) async
    -> AutomationWorktreeCheck
  {
    guard let query else { return .notRepository }
    guard query.isOnline else { return .hostOffline }
    guard let creation,
      case .success(let worktrees) = await creation.worktrees(
        hostID: query.hostID, path: query.path)
    else { return .unavailable }
    return worktrees.isEmpty ? .notRepository : .repository
  }
}

// MARK: - Model Catalog
struct AutomationModelCatalog: Equatable {
  var listed: [ModelChoice] = []
  var takesModel: Bool
  var effortHarness: String
  var offersClaudeAliases = false
  var isLoading = false
  var failed = false
  var hostOffline = false
  var blockedReason: String?
  static func resolve(
    pages: PagesStore, agent: OmnigentCoreFFI.CreationAgent, hostID: String, inSandbox: Bool
  ) -> Self {
    let harness = agent.harnessId
    let native = AutomationEditorMapping.modelHarnesses.contains(harness)
    guard inSandbox else {
      let load = pages.automationModels[PagesStore.modelsKey(agentID: agent.id, hostID: hostID)]
      let host = pages.automationCatalog.value?.hosts.first { $0.hostId == hostID }
      var catalog = Self(takesModel: native, effortHarness: harness)
      catalog.listed = (load?.value ?? []).filter { $0.hidden != true }
      catalog.offersClaudeAliases = harness == "claude-native"
      catalog.isLoading = load == .loading
      catalog.failed = load?.error != nil
      catalog.hostOffline = host?.status == "offline"
      return catalog
    }
    let server = pages.automationCatalog.value
    guard let provider = previewingProvider(server) else {
      var catalog = Self(takesModel: native, effortHarness: harness)
      catalog.offersClaudeAliases = harness == "claude-native"
      return catalog
    }
    let load = pages.automationSandboxModels[
      PagesStore.sandboxModelsKey(agentID: agent.id, provider: provider)]
    let preview = load?.value
    let authoritative = preview.map { $0.status != .unavailable } ?? false
    let gatewayDefaults =
      server?.defaultModelProviders.contains(provider) == true
      && !(authoritative && preview?.status == .unconfigured)
    var catalog = Self(
      takesModel: native || gatewayDefaults || (authoritative && preview?.configured == true),
      effortHarness: gatewayDefaults ? "codex-native" : harness)
    catalog.listed = authoritative && preview?.status == .ready ? preview?.models ?? [] : []
    catalog.isLoading = load == .loading
    catalog.failed = load?.error != nil || preview?.status == .unavailable
    if preview?.status == .unsupported {
      catalog.blockedReason =
        preview?.error
        ?? "No models are available for \(agent.name) in this sandbox. Choose another harness."
    }
    return catalog
  }
  static func previewingProvider(_ server: OmnigentCoreFFI.CreationCatalog?) -> String? {
    guard let provider = server?.defaultSandboxProvider,
      server?.modelPreviewProviders.contains(provider) == true
    else { return nil }
    return provider
  }
  var emptyMessage: String {
    if hostOffline { return "Connect your host to load models." }
    if isLoading { return "Loading models\u{2026}" }
    if failed { return "Could not load models. Default uses the agent\u{2019}s configuration." }
    return "No model choices are available. Default uses the agent\u{2019}s configuration."
  }
}
struct AutomationModelSource: Hashable {
  let agentID: String
  let harness: String
  let hostID: String
  let provider: String?
  static func of(_ draft: AutomationDraftState, pages: PagesStore) -> Self? {
    let server = pages.automationCatalog.value
    guard let agent = server?.agents.first(where: { $0.id == draft.agentID }) else { return nil }
    if draft.runsInSandbox {
      return AutomationModelCatalog.previewingProvider(server).map {
        Self(agentID: agent.id, harness: agent.harnessId, hostID: "", provider: $0)
      }
    }
    guard !draft.hostID.isEmpty, AutomationEditorMapping.takesModel(server, agentID: agent.id)
    else { return nil }
    return Self(agentID: agent.id, harness: agent.harnessId, hostID: draft.hostID, provider: nil)
  }
  func load(_ pages: PagesStore) async {
    if let provider {
      await pages.loadAutomationSandboxModels(
        agentID: agentID, harness: harness, provider: provider)
    } else {
      await pages.loadAutomationModels(agentID: agentID, hostID: hostID)
    }
  }
}

// MARK: - Trigger Mapping
enum AutomationTriggerMapping {
  private static let scheduleType = "schedule"
  static var types: [AutomationOption] {
    triggerSources().map {
      AutomationOption(id: $0.id, name: triggerTemplate(source: $0).serviceName)
    }
  }
  static func switchedType(
    _ draft: AutomationDraftState, to id: String?, kept: inout [String: AutomationDraftState],
    offered: ServerPages?
  ) -> AutomationDraftState {
    let current = draft.trigger?.source.id ?? scheduleType
    let target = id ?? scheduleType
    guard current != target else { return draft }
    kept[current] = draft
    let typedName =
      !draft.name.trimmingCharacters(in: .whitespaces).isEmpty && draft.name != defaultName(current)
    let instructions = draft.trigger?.instructions ?? draft.prompt
    var next = draft
    if let saved = kept[target] {
      (next.name, next.prompt, next.systemPrompt) = (saved.name, saved.prompt, saved.systemPrompt)
      (next.trigger, next.isTrigger) = (saved.trigger, saved.isTrigger)
      (next.schedule, next.continuesSession) = (saved.schedule, saved.continuesSession)
    } else if let id, let source = TriggerSource(id: id) {
      let schedule = AutomationsMapping.triggerSchedule(
        offered, continuesSession: true, inSandbox: draft.runsInSandbox)
      next = newDraft(source, base: draft, schedule: schedule)
      next.trigger?.instructions = instructions
      if typedName { next.name = draft.name }
    } else {
      (next.trigger, next.isTrigger, next.systemPrompt) = (nil, false, nil)
      (next.prompt, next.schedule) = (instructions, ScheduleChoice())
      (next.continuesSession, next.name) = (false, typedName ? draft.name : "")
    }
    return next
  }
  static func defaultName(_ id: String) -> String {
    TriggerSource(id: id).map { triggerTemplate(source: $0).name } ?? ""
  }
  static func newDraft(
    _ source: TriggerSource, base: AutomationDraftState, schedule: ScheduleChoice
  ) -> AutomationDraftState {
    var draft = base
    (draft.name, draft.prompt) = (triggerTemplate(source: source).name, "")
    (draft.continuesSession, draft.isTrigger, draft.schedule) = (true, true, schedule)
    draft.trigger = AutomationTriggerDraft(source: source)
    return draft
  }
  static func editDraft(
    _ config: TriggerConfig, base: AutomationDraftState, workflows: Bool = false,
    saved: Automation? = nil
  ) -> AutomationDraftState {
    var draft = base
    (draft.prompt, draft.systemPrompt, draft.isTrigger) = ("", nil, true)
    var trigger = AutomationTriggerDraft(config)
    if workflows {
      trigger.instructions = AutomationsMapping.openWorkflow(
        trigger.instructions, stored: saved, in: &draft)
    }
    draft.trigger = trigger
    return draft
  }
  static func config(
    _ draft: AutomationDraftState, budget: TriggerMessageBudget, workerPermissionMode: String,
    sendsOverrides: Bool
  ) -> TriggerConfig? {
    guard let trigger = draft.trigger,
      triggerFieldsComplete(
        source: trigger.source, fields: trigger.fields,
        instructionsMaxChars: budget.instructionsMaxChars)
    else { return nil }
    let placement: WorkerPlacement = draft.runsInSandbox ? .managed : .sameHost
    let worker =
      trigger.worker.map { existing -> TriggerWorker in
        var resolved = existing
        if trigger.workerFollowsTarget { resolved.placement = placement }
        return resolved
      }
      ?? TriggerWorker(
        placement: placement, agentId: nil, model: sendsOverrides ? draft.model : "",
        effort: sendsOverrides ? draft.effort : "", permissionMode: workerPermissionMode)
    return TriggerConfig(
      source: trigger.source, fields: trigger.fields, taskSession: trigger.taskSession,
      worker: worker)
  }
  static func prompt(
    _ config: TriggerConfig?, context: TriggerConfigContext, withHeader: Bool
  ) -> String {
    guard let config else { return "" }
    return withHeader
      ? encodeTriggerPrompt(config: config, context: context)
      : renderTriggerConfigPrompt(config: config, context: context)
  }
  static func context(
    _ draft: AutomationDraftState, sessionLink: String, budget: TriggerMessageBudget
  ) -> TriggerConfigContext {
    let polling =
      draft.schedule.flatMap { $0.isInterval ? UInt32(clamping: $0.interval) : nil } ?? 60
    return TriggerConfigContext(
      sessionLink: sessionLink, pollingIntervalMinutes: polling, taskSessionTitle: draft.name,
      messageMaxChars: budget.messageMaxChars)
  }
}
