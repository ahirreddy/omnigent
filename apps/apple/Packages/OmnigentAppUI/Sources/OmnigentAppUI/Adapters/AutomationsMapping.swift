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
    let rows = arrangeAutomations(automations: all, filter: filter, sort: sort, search: search).map
    { row($0, pages: pages, now: now) }
    var state = AutomationsViewState(
      rows: rows, hasAny: !all.isEmpty, isLoading: pages.automations.isLoading,
      loadError: pages.automations.errorMessage, actionError: pages.automationError?.message)
    if pages.offered?.automationTriggers == true { state.templates = TriggerTemplate.allCards }
    if pages.offered?.automationSharedWithMe == true {
      state.shared = .from(
        pages.sharedAutomations, cursor: pages.sharedAutomationsCursor,
        isLoadingMore: pages.isLoadingMoreSharedAutomations
      ) { shared in
        arrangeAutomations(automations: shared, filter: filter, sort: sort, search: search).map {
          row($0, pages: pages, now: now)
        }
      }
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
  static func agents(_ catalog: OmnigentCoreFFI.CreationCatalog?, selectedID: String? = nil)
    -> [AutomationOption]
  {
    PickerVisibilityAdapter.shown(
      (catalog?.agents ?? []).filter(\.supportsCreation), selectedID: selectedID
    ).map { AutomationOption(id: $0.id, name: $0.name) }
  }
  static func newDraft(catalog: OmnigentCoreFFI.CreationCatalog?) -> AutomationDraftState {
    let agent = catalog?.agents.first(where: \.supportsCreation)
    var draft = AutomationDraftState(agentID: agent?.id ?? "")
    (draft.hostID, draft.permissionMode) = (
      catalog?.hosts.first { $0.status == "online" }?.hostId ?? "",
      AutomationEditorMapping.newAutomationPermission(agent)
    )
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
    (draft.hostID, draft.workspace, draft.baseBranch, draft.runsInSandbox) = (
      automation.hostId ?? "", automation.workspace ?? "", automation.baseBranch,
      automation.runsInSandbox
    )
    (draft.projectID, draft.maxCost, draft.mcpServices) = (
      automation.projectId ?? "", automation.maxCostUsd ?? "", automation.mcpServices
    )
    if !automation.timezone.isEmpty { draft.timezone = automation.timezone }
    (draft.sourceSessionID, draft.isTrigger) = (automation.sourceSessionId, automation.isTrigger)
    restoreOverrides(&draft, from: automation)
    if automation.isTrigger, let config = decodeTriggerPrompt(prompt: automation.prompt) {
      (draft.prompt, draft.systemPrompt, draft.isTrigger) = ("", nil, true)
      var trigger = AutomationTriggerDraft(config)
      if workflows {
        trigger.instructions = openWorkflow(trigger.instructions, stored: automation, in: &draft)
      }
      draft.trigger = trigger
      return draft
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
    let rrule =
      draft.schedule.map { schedule -> String in
        let built = schedule.rrule
        return saved.flatMap {
          ScheduleModel.parsed(from: $0.rrule)?.rrule == built ? $0.rrule : nil
        } ?? built
      } ?? saved?.rrule ?? ""
    return AutomationDraft(
      name: draft.name, prompt: prompt,
      workflow: workflowChange(draft, prompt: prompt, saved: saved, supported: storesWorkflow),
      rrule: rrule, agentId: draft.agentID, timezone: draft.timezone,
      continuesSession: sessionModes ? draft.continuesSession : nil,
      hostId: draft.hostID.trimmedNonEmpty, workspace: draft.workspace.trimmedNonEmpty,
      baseBranch: draft.baseBranch, runsInSandbox: draft.runsInSandbox,
      projectId: draft.projectID.trimmedNonEmpty, sendsOverrides: sendsOverrides,
      modelOverride: draft.model.trimmedNonEmpty, reasoningEffort: draft.effort.trimmedNonEmpty,
      permissionMode: draft.permissionMode.trimmedNonEmpty, startNewSession: draft.startNewSession,
      mcpServices: sendsMcpServices ? draft.mcpServices : nil, maxCostUsd: draft.maxCost,
      sourceSessionId: saved == nil ? draft.sourceSessionID : nil)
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
    let unchanged =
      saved.map { ScheduleModel.parsed(from: $0.rrule)?.rrule == schedule.rrule } ?? false
    return schedule.validationProblem(now: now, allowPastEnd: unchanged, limits: limits)
  }
  static let defaultProjectName = "Omnigent Automation"
  static func withDefaultProject(_ draft: AutomationDraftState, offered: ServerPages?)
    -> AutomationDraftState
  {
    guard offered?.automationProjects == true, draft.projectID.isEmpty else { return draft }
    var filed = draft
    filed.projectName = defaultProjectName
    return filed
  }
  @MainActor static func withProject(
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
  struct WorktreeQuery: Hashable {
    let hostID: String
    let path: String
    let isOnline: Bool
  }
  @MainActor
  static func worktreeQuery(_ draft: AutomationDraftState, pages: PagesStore) -> WorktreeQuery? {
    let path = draft.workspace.trimmedText
    guard !draft.runsInSandbox, !draft.hostID.isEmpty, path.hasPrefix("/") else { return nil }
    let host = pages.automationCatalog.value?.hosts.first { $0.hostId == draft.hostID }
    return WorktreeQuery(hostID: draft.hostID, path: path, isOnline: host?.status == "online")
  }
  @MainActor static func folderBrowser(_ creation: CreationStore?) -> (
    @MainActor (String, String?) async -> Result<FolderListing, FolderBrowseError>
  )? {
    guard let creation else { return nil }
    return { hostID, path in
      await creation.directory(hostID: hostID, path: path).mapError {
        FolderBrowseError(message: $0.message)
      }
    }
  }
  @MainActor static func worktreeCheck(_ query: WorktreeQuery?, creation: CreationStore?) async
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
  static func restoreOverrides(_ draft: inout AutomationDraftState, from automation: Automation?) {
    (draft.model, draft.effort, draft.permissionMode) = (
      automation?.modelOverride ?? "", automation?.reasoningEffort ?? "",
      automation?.permissionMode ?? ""
    )
    if draft.trigger?.workerFollowsTarget == true {
      draft.trigger?.worker = nil
      draft.trigger?.workerFollowsTarget = false
    }
  }
  static func workflowDraft(_ workflow: SavedWorkflow, catalog: OmnigentCoreFFI.CreationCatalog?)
    -> AutomationDraftState
  {
    var draft = newDraft(catalog: catalog)
    (draft.name, draft.continuesSession, draft.workflowLocked) = (workflow.name, false, true)
    draft.workflow = AutomationOption(id: workflow.id, name: workflow.name)
    return draft
  }
  static func openWorkflow(
    _ text: String, stored: Automation? = nil, in draft: inout AutomationDraftState
  ) -> String {
    let parsed = parseSavedWorkflowMessage(text: text)
    guard let id = stored?.workflowId ?? parsed?.id else { return text }
    let details = stored?.workflowId == nil ? parsed?.details ?? "" : stored?.workflowDetails ?? ""
    draft.workflow = AutomationOption(
      id: id, name: (parsed?.id == id ? parsed?.name : nil) ?? "Saved workflow")
    draft.workflowDetailsID = details.isEmpty ? nil : id
    return details
  }
  static func withWorkflow(_ text: String, draft: AutomationDraftState, skillPrefix: String)
    -> String
  {
    guard let workflow = draft.workflow else { return text }
    return savedWorkflowMessage(
      skillPrefix: skillPrefix, workflowId: workflow.id, workflowName: workflow.name,
      details: draft.showsInstructions ? text : "", reviewPlanFirst: false)
  }
  static func workflowChange(
    _ draft: AutomationDraftState, prompt: String, saved: Automation?, supported: Bool
  ) -> AutomationWorkflowChange? {
    guard supported else { return nil }
    let stop: AutomationWorkflowChange? = saved?.workflowId == nil ? nil : .clear
    if draft.trigger != nil || isTriggerPrompt(prompt: prompt) { return stop }
    let hasHeader = saved.map { stripTriggerHeader(prompt: $0.prompt) != $0.prompt } == true
    guard let workflow = draft.workflow, draft.systemPrompt == nil, !hasHeader else {
      return parseSavedWorkflowMessage(text: prompt) == nil ? stop : nil
    }
    return .run(
      id: workflow.id, details: draft.showsInstructions ? (draft.prompt.trimmedNonEmpty ?? "") : "")
  }
  static func runsSavedWorkflow(_ draft: AutomationDraftState) -> Bool {
    draft.workflow != nil
      || promptMayRunSavedWorkflow(prompt: draft.trigger?.instructions ?? draft.prompt)
  }
}
private struct AutomationModelCatalog: Equatable {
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
    let (harness, native) = (
      agent.harnessId, AutomationEditorMapping.modelHarnesses.contains(agent.harnessId)
    )
    guard inSandbox else {
      let load = pages.automationModels[PagesStore.modelsKey(agentID: agent.id, hostID: hostID)]
      let host = pages.automationCatalog.value?.hosts.first { $0.hostId == hostID }
      var catalog = Self(takesModel: native, effortHarness: harness)
      (catalog.listed, catalog.offersClaudeAliases, catalog.isLoading, catalog.failed) = (
        (load?.value ?? []).filter { $0.hidden != true }, harness == "claude-native",
        load == .loading, load?.error != nil
      )
      catalog.hostOffline = host?.status == "offline"
      return catalog
    }
    let server = pages.automationCatalog.value
    guard let provider = previewingProvider(server) else {
      return Self(
        takesModel: native, effortHarness: harness, offersClaudeAliases: harness == "claude-native")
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
    (catalog.listed, catalog.isLoading, catalog.failed) = (
      authoritative && preview?.status == .ready ? preview?.models ?? [] : [], load == .loading,
      load?.error != nil || preview?.status == .unavailable
    )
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
    guard !draft.hostID.isEmpty, AutomationEditorMapping.modelHarnesses.contains(agent.harnessId)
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
enum AutomationTriggerMapping {
  static func switchedType(
    _ draft: AutomationDraftState, to id: String?, kept: inout [String: AutomationDraftState],
    offered: ServerPages?
  ) -> AutomationDraftState {
    let (current, target) = (draft.trigger?.source.id ?? "schedule", id ?? "schedule")
    guard current != target else { return draft }
    kept[current] = draft
    let defaultName = TriggerSource(id: current).map { triggerTemplate(source: $0).name } ?? ""
    let typedName = !draft.name.trimmedText.isEmpty && draft.name != defaultName
    let instructions = draft.trigger?.instructions ?? draft.prompt
    var next = draft
    if let saved = kept[target] {
      (next.name, next.prompt, next.systemPrompt) = (saved.name, saved.prompt, saved.systemPrompt)
      (next.trigger, next.isTrigger, next.schedule, next.continuesSession) = (
        saved.trigger, saved.isTrigger, saved.schedule, saved.continuesSession
      )
    } else if let id, let source = TriggerSource(id: id) {
      next = newDraft(
        source, base: draft,
        schedule: AutomationsMapping.triggerSchedule(
          offered, continuesSession: true, inSandbox: draft.runsInSandbox))
      next.trigger?.instructions = instructions
      if typedName { next.name = draft.name }
    } else {
      (next.trigger, next.isTrigger, next.systemPrompt) = (nil, false, nil)
      (next.prompt, next.schedule, next.continuesSession, next.name) = (
        instructions, ScheduleChoice(), false, typedName ? draft.name : ""
      )
    }
    return next
  }
  static func newDraft(
    _ source: TriggerSource, base: AutomationDraftState, schedule: ScheduleChoice
  ) -> AutomationDraftState {
    var draft = base
    (draft.name, draft.prompt, draft.continuesSession, draft.isTrigger, draft.schedule) = (
      triggerTemplate(source: source).name, "", true, true, schedule
    )
    draft.trigger = AutomationTriggerDraft(source: source)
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
}
enum AutomationEditorMapping {
  struct Inputs {
    var draft: AutomationDraftState
    var saved: Automation?
    var sessionLink: String
    var isSaving = false
    var saveError: String?
    var now = Date()
    var switchTriggerEvent: (@MainActor (String) -> Void)?
    var replaceSchedule: (@MainActor (ScheduleChoice) -> Void)?
    var switchTriggerType: (@MainActor (String?) -> Void)?
    var workflows: [SavedWorkflow] = []
    var worktreeCheck = AutomationWorktreeCheck.unavailable
    var browseFolders:
      (@MainActor (String, String?) async -> Result<FolderListing, FolderBrowseError>)?
  }
  static let claudeModels = [
    ("fable", "Fable"), ("opus", "Opus"), ("sonnet", "Sonnet"), ("sonnet_5", "Sonnet 5"),
    ("haiku", "Haiku"),
  ].map(AutomationOption.init)
  static let claudeEfforts = [
    ("low", "Low"), ("medium", "Medium"), ("high", "High"), ("xhigh", "xHigh"), ("max", "Max"),
  ].map(AutomationOption.init)
  static let piEfforts =
    [("none", "None"), ("minimal", "Minimal")].map(AutomationOption.init) + claudeEfforts
  static let modelHarnesses: Set<String> = [
    "claude-native", "codex-native", "pi-native", "devin-native",
  ]
  static let approvalSkippingModes: Set<String> = [
    "bypassPermissions", "dontAsk", "full-access", "bypass", "yolo", "skip", "dangerous",
  ]
  static func newAutomationPermission(_ agent: OmnigentCoreFFI.CreationAgent?) -> String {
    guard let agent else { return "" }
    let mode =
      switch agent.harnessId {
      case "claude-native": "auto"
      case "codex-native": "approve-for-me"
      default: ""
      }
    return (creationApprovalModeMenu(agent: agent)?.options.map(\.value) ?? []).contains(mode)
      ? mode : ""
  }
  static func context(pages: PagesStore, inputs: Inputs) -> AutomationEditorContext {
    let (offered, draft) = (pages.offered, inputs.draft)
    var context = AutomationEditorContext(
      agents: AutomationsMapping.agents(pages.automationCatalog.value, selectedID: draft.agentID),
      supportsSessionModes: offered?.automationSessionModes == true, describe: \.summary,
      isEditing: inputs.saved != nil, isSaving: inputs.isSaving,
      error: inputs.saveError ?? pages.automationCatalog.errorMessage)
    context.hosts = (pages.automationCatalog.value?.hosts ?? []).map {
      AutomationOption(
        id: $0.hostId, name: $0.status == "online" ? $0.name : "\($0.name) (offline)")
    }
    (context.sandboxLabel, context.sandboxNotice, context.worktreeCheck) = (
      offered?.managedSandboxes == true ? "New Sandbox" : nil,
      pages.automationCatalog.value?.automationSandboxNotice, inputs.worktreeCheck
    )
    if let browse = inputs.browseFolders, !draft.hostID.isEmpty {
      let hostID = draft.hostID
      context.browseWorkspace = { await browse(hostID, $0) }
    }
    context.supportsProjects = offered?.automationProjects == true
    if context.supportsProjects {
      context.projects = (pages.automationProjects.value ?? []).compactMap { project in
        project.id.map { AutomationOption(id: $0, name: project.name) }
      }
    }
    context.overrides = overrides(
      pages: pages, agentID: draft.agentID, hostID: draft.hostID, inSandbox: draft.runsInSandbox,
      model: draft.model)
    let limits = AutomationsMapping.limits(draft, offered: offered)
    let minimum = Int(minimumScheduleInterval(frequency: .minutely, limits: limits))
    (
      context.anchoredScheduling, context.ruleConversion, context.minuteRange, context.offersMinutes
    ) = (
      offered?.automationsV2 == true, ScheduleModel.defaultRuleConversion,
      minimum...Int(maximumScheduleInterval(frequency: .minutely)), minimum < 60
    )
    context.scheduleProblem = AutomationsMapping.scheduleProblem(
      draft.schedule, saved: inputs.saved, anchored: context.anchoredScheduling, now: inputs.now,
      limits: limits)
    let sandboxBlock: String? =
      draft.runsInSandbox
      ? pages.automationCatalog.value?.agents.first { $0.id == draft.agentID }.flatMap {
        AutomationModelCatalog.resolve(
          pages: pages, agent: $0, hostID: draft.hostID, inSandbox: true
        ).blockedReason
      } : nil
    context.blocker = blocker(draft, isEditing: inputs.saved != nil) ?? sandboxBlock
    context.hasContinuingSession = inputs.saved?.sessionId != nil
    if let saved = inputs.saved, draft.agentID != saved.agentId {
      let name = context.agents.first { $0.id == draft.agentID }?.name ?? draft.agentID
      context.agentNote = "Future runs use \(name); past runs keep the agent they ran with"
    }
    context.costLimitProblem = costLimitProblem(text: draft.maxCost)
    applyWorkflowsAndMcp(&context, pages: pages, inputs: inputs)
    applyTriggers(&context, pages: pages, inputs: inputs)
    return context
  }
  private static func applyWorkflowsAndMcp(
    _ context: inout AutomationEditorContext, pages: PagesStore, inputs: Inputs
  ) {
    let (offered, draft) = (pages.offered, inputs.draft)
    if offered?.workflows == true {
      context.offersWorkflows = true
      context.workflows = inputs.workflows.map { AutomationOption(id: $0.id, name: $0.name) }
      if AutomationsMapping.runsSavedWorkflow(draft) {
        (context.workflowNeedsNewWorkers, context.workflowNeedsNewSessions) = (
          true, workflowStartsScheduleSession(draft)
        )
        if draft.trigger == nil,
          isTaskSessionTriggerPrompt(
            prompt: AutomationsMapping.prompt(draft, triggerPrompt: "", skillPrefix: "/"))
        {
          context.blocker =
            "Remove the workflow to save. This trigger sends every match to one task session."
        }
      }
    }
    guard showsMcpServices(offered, draft: draft) else { return }
    let catalog = pages.automationMcpServices
    let services = (catalog.value ?? []).map {
      AutomationMcpOption(id: $0.id, title: $0.title, isConnected: $0.connected)
    }
    context.mcpServices = services
    guard !draft.mcpServices.isEmpty else { return }
    context.mcpProblem =
      if catalog.isPending { "Loading MCP services\u{2026}" } else if catalog.error != nil {
        "Could not load MCP services. Retry, or turn them off."
      } else if services.contains(where: { draft.mcpServices.contains($0.id) && !$0.isConnected }) {
        "Sign in to each selected MCP service, or turn it off."
      } else { nil }
  }
  private static func applyTriggers(
    _ context: inout AutomationEditorContext, pages: PagesStore, inputs: Inputs
  ) {
    let (offered, draft) = (pages.offered, inputs.draft)
    if draft.trigger != nil || draft.isTrigger, context.scheduleProblem != nil, inputs.saved != nil
    {
      let replacement = AutomationsMapping.triggerSchedule(
        offered, continuesSession: draft.continuesSession, inSandbox: draft.runsInSandbox)
      context.triggerScheduleUnsupported = true
      if let replace = inputs.replaceSchedule {
        context.useSupportedTriggerSchedule = { replace(replacement) }
      }
    }
    if inputs.saved == nil, draft.sourceSessionID == nil, offered?.automationTriggers == true {
      context.triggerTypes = triggerSources().map {
        AutomationOption(id: $0.id, name: triggerTemplate(source: $0).serviceName)
      }
      context.switchTriggerType = inputs.switchTriggerType
    }
    guard let trigger = draft.trigger else { return }
    context.trigger = AutomationTriggerTemplate(
      source: trigger.source, budget: budget(pages: pages, draft: draft, saved: inputs.saved))
    context.triggerPrompt = triggerPrompt(
      pages: pages, draft: draft, saved: inputs.saved, sessionLink: inputs.sessionLink)
    context.switchTriggerEvent = inputs.switchTriggerEvent
    let (id, name) = (
      trigger.source.id, triggerTemplate(source: trigger.source).serviceName.lowercased()
    )
    context.triggerMcp = context.mcpServices.first {
      $0.id == id || $0.id.hasSuffix(".\(id)") || $0.title.lowercased() == name
    }
    workers(&context, pages: pages, inputs: inputs)
  }
  static func showsMcpServices(_ offered: ServerPages?, draft: AutomationDraftState) -> Bool {
    offered?.automationMcpServices == true && draft.trigger?.worker == nil
  }
  static func budget(pages: PagesStore, draft: AutomationDraftState, saved: Automation?)
    -> TriggerMessageBudget
  {
    let target: TriggerPollingTarget =
      if draft.runsInSandbox {
        .managedSandbox
      } else if let host = pages.automationCatalog.value?.hosts.first(where: {
        $0.hostId == draft.hostID
      }) {
        .host(
          name: host.name, longMessages: pages.longMessageHosts.value?.contains(host.hostId) == true
        )
      } else { .unknown }
    let sameTarget =
      saved.map {
        $0.runsInSandbox
          ? draft.runsInSandbox : !draft.runsInSandbox && draft.hostID == ($0.hostId ?? "")
      } ?? false
    let savedLimit = saved.flatMap {
      $0.isTrigger && sameTarget ? readTriggerMessageMaxChars(prompt: $0.prompt) : nil
    }
    return triggerMessageBudget(
      serverMaxChars: pages.offered?.sessionMessageMaxChars ?? 0, target: target,
      savedMaxChars: savedLimit)
  }
  static func triggerPrompt(
    pages: PagesStore, draft: AutomationDraftState, saved: Automation?, sessionLink: String
  ) -> String {
    var draft = withWorkflowSessions(draft)
    if let instructions = draft.trigger?.instructions, draft.workflow != nil {
      let updated = AutomationsMapping.withWorkflow(
        instructions, draft: draft, skillPrefix: skillPrefix(pages, agentID: draft.agentID))
      draft.trigger?.instructions = updated
    }
    let budget = budget(pages: pages, draft: draft, saved: saved)
    let config = AutomationTriggerMapping.config(
      draft, budget: budget, workerPermissionMode: workerPermissionMode(draft, pages: pages),
      sendsOverrides: sendsOverrides(pages: pages, draft: draft))
    if let saved, let config, decodeTriggerPrompt(prompt: saved.prompt) == config,
      saved.name == draft.name
    {
      return saved.prompt
    }
    guard let config else { return "" }
    let polling =
      draft.schedule.flatMap { $0.isInterval ? UInt32(clamping: $0.interval) : nil } ?? 60
    var context = TriggerConfigContext(
      sessionLink: sessionLink, pollingIntervalMinutes: polling, taskSessionTitle: draft.name,
      messageMaxChars: budget.messageMaxChars)
    context.workflowIds =
      pages.offered?.workflows == true && pages.offered?.sessionCreateWorkflowId == true
    return pages.offered?.automationTriggerHeaders == true
      ? encodeTriggerPrompt(config: config, context: context)
      : renderTriggerConfigPrompt(config: config, context: context)
  }
  static func workerPermissionMode(_ draft: AutomationDraftState, pages: PagesStore) -> String {
    let mode = draft.permissionMode
    guard pages.offered?.sessionCreatePermissionModes == true, !mode.isEmpty,
      !approvalSkippingModes.contains(mode)
    else { return "" }
    return mode
  }
  static func blocker(_ draft: AutomationDraftState, isEditing: Bool) -> String? {
    guard !draft.runsInSandbox, draft.hostID.trimmedText.isEmpty else { return nil }
    if !draft.workspace.trimmedText.isEmpty { return "Pick a host before pinning a workspace." }
    return isEditing ? nil : "Pick the host this automation runs on."
  }
  static func overrides(
    pages: PagesStore, agentID: String, hostID: String, inSandbox: Bool, model: String = ""
  ) -> AutomationOverrideOptions? {
    guard let agent = pages.automationCatalog.value?.agents.first(where: { $0.id == agentID })
    else { return nil }
    let (harness, offered) = (agent.harnessId, pages.offered)
    let catalog = AutomationModelCatalog.resolve(
      pages: pages, agent: agent, hostID: hostID, inSandbox: inSandbox)
    var models = catalog.listed.map { AutomationOption(id: $0.value, name: $0.title) }
    if models.isEmpty, catalog.offersClaudeAliases { models = claudeModels }
    let permissionsOffered =
      harness == "claude-native" || offered?.automationHarnessSettings == true
    let skipsAccepted = offered?.automationApprovalSkippingModes == true
    let permissionModes =
      (permissionsOffered ? creationApprovalModeMenu(agent: agent)?.options ?? [] : []).filter {
        (skipsAccepted || !approvalSkippingModes.contains($0.value))
          && (harness == "claude-native" || $0.value != "default")
      }
    guard catalog.takesModel || !permissionModes.isEmpty else { return nil }
    var options = AutomationOverrideOptions(
      models: catalog.takesModel ? models : [],
      efforts: catalog.takesModel
        ? efforts(harness: catalog.effortHarness, models: catalog.listed, picked: model) : [],
      permissionModes: permissionModes.map { AutomationOption(id: $0.value, name: $0.title) })
    options.takesModel = catalog.takesModel
    if catalog.takesModel, models.isEmpty, catalog.blockedReason == nil {
      options.catalogMessage = catalog.emptyMessage
    }
    return options
  }
  static func efforts(harness: String, models: [ModelChoice], picked: String) -> [AutomationOption]
  {
    if harness == "claude-native" { return claudeEfforts }
    if harness == "pi-native" { return piEfforts }
    let model = models.first { $0.value == picked } ?? models.first { $0.isDefault == true }
    var seen: Set<String> = []
    return (model?.supportedReasoningEfforts ?? []).compactMap { choice in
      let effort = choice.reasoningEffort
      guard !effort.isEmpty, seen.insert(effort).inserted else { return nil }
      return AutomationOption(
        id: effort, name: piEfforts.first { $0.id == effort }?.name ?? effort.capitalized)
    }
  }
  static func sendsOverrides(pages: PagesStore, draft: AutomationDraftState) -> Bool {
    overrides(
      pages: pages, agentID: draft.agentID, hostID: draft.hostID, inSandbox: draft.runsInSandbox)
      != nil
  }
  @MainActor private static func workers(
    _ context: inout AutomationEditorContext, pages: PagesStore, inputs: Inputs
  ) {
    let draft = inputs.draft
    guard let trigger = draft.trigger else { return }
    let worker = trigger.worker
    let inSandbox =
      worker.map { trigger.workerFollowsTarget ? draft.runsInSandbox : $0.inSandboxes }
      ?? draft.runsInSandbox
    guard
      var options = overrides(
        pages: pages, agentID: worker?.agentID ?? draft.agentID, hostID: draft.hostID,
        inSandbox: inSandbox, model: worker?.model ?? draft.model)
    else { return }
    let modesApply = pages.offered?.sessionCreatePermissionModes == true
    let modes = options.permissionModes
    options.permissionModes =
      modesApply ? modes.filter { !approvalSkippingModes.contains($0.id) } : []
    (context.workerOptions, context.workerModesApply) = (options, modesApply)
    context.workerInheritsPolling =
      modesApply && !draft.permissionMode.isEmpty
      && modes.contains { $0.id == draft.permissionMode }
    guard inputs.saved == nil else { return }
    let sends = context.overrides != nil
    context.workerDefaults = TriggerWorker(
      placement: draft.runsInSandbox ? .managed : .sameHost, agentId: nil,
      model: sends ? draft.model : "", effort: sends ? draft.effort : "",
      permissionMode: workerPermissionMode(draft, pages: pages))
  }
  private static func workflowStartsScheduleSession(_ draft: AutomationDraftState) -> Bool {
    draft.trigger == nil
      && !isTriggerPrompt(
        prompt: AutomationsMapping.prompt(draft, triggerPrompt: "", skillPrefix: "/"))
  }
  static func withWorkflowSessions(_ draft: AutomationDraftState) -> AutomationDraftState {
    guard AutomationsMapping.runsSavedWorkflow(draft) else { return draft }
    var saving = draft
    if workflowStartsScheduleSession(draft) { saving.continuesSession = false }
    saving.trigger?.taskSession = false
    return saving
  }
  static func skillPrefix(_ pages: PagesStore, agentID: String) -> String {
    skillInvocationPrefix(
      harness: pages.automationCatalog.value?.agents.first { $0.id == agentID }?.harness)
  }
}
