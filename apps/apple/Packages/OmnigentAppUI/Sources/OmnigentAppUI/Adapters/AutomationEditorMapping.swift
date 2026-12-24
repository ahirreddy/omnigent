import Foundation
import OmnigentCoreFFI
import OmnigentStores
import OmnigentUIComponents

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
    ("fable", "Fable"), ("opus", "Opus"), ("sonnet", "Sonnet"),
    ("sonnet_5", "Sonnet 5"), ("haiku", "Haiku"),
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
    let offered = pages.offered
    let draft = inputs.draft
    var context = AutomationEditorContext(
      agents: AutomationsMapping.agents(pages.automationCatalog.value, selectedID: draft.agentID),
      supportsSessionModes: offered?.automationSessionModes == true,
      describe: \.summary, isEditing: inputs.saved != nil, isSaving: inputs.isSaving,
      error: inputs.saveError ?? pages.automationCatalog.errorMessage)
    placement(&context, pages: pages, inputs: inputs)
    context.overrides = overrides(
      pages: pages, agentID: draft.agentID, hostID: draft.hostID,
      inSandbox: draft.runsInSandbox, model: draft.model)
    schedule(&context, offered: offered, inputs: inputs)
    context.blocker =
      blocker(draft, isEditing: inputs.saved != nil) ?? sandboxBlocker(pages: pages, draft: draft)
    context.hasContinuingSession = inputs.saved?.sessionId != nil
    if let saved = inputs.saved, draft.agentID != saved.agentId {
      let name = context.agents.first { $0.id == draft.agentID }?.name ?? draft.agentID
      context.agentNote = "Future runs use \(name); past runs keep the agent they ran with"
    }
    context.costLimitProblem = costLimitProblem(text: draft.maxCost)
    workflow(&context, pages: pages, inputs: inputs)
    mcp(&context, pages: pages, draft: draft)
    if draft.trigger != nil || draft.isTrigger {
      triggerSchedule(&context, pages: pages, inputs: inputs)
    }
    if inputs.saved == nil, draft.sourceSessionID == nil, offered?.automationTriggers == true {
      context.triggerTypes = AutomationTriggerMapping.types
      context.switchTriggerType = inputs.switchTriggerType
    }
    if let trigger = draft.trigger {
      let budget = budget(pages: pages, draft: draft, saved: inputs.saved)
      context.trigger = AutomationTriggerTemplate(source: trigger.source, budget: budget)
      context.triggerPrompt = triggerPrompt(
        pages: pages, draft: draft, saved: inputs.saved, sessionLink: inputs.sessionLink)
      context.switchTriggerEvent = inputs.switchTriggerEvent
      context.triggerMcp = triggerMcpService(trigger.source, services: context.mcpServices)
      workers(&context, pages: pages, inputs: inputs)
    }
    return context
  }
  private static func placement(
    _ context: inout AutomationEditorContext, pages: PagesStore, inputs: Inputs
  ) {
    let offered = pages.offered
    context.hosts = (pages.automationCatalog.value?.hosts ?? []).map {
      AutomationOption(
        id: $0.hostId, name: $0.status == "online" ? $0.name : "\($0.name) (offline)")
    }
    context.sandboxLabel = offered?.managedSandboxes == true ? "New Sandbox" : nil
    context.sandboxNotice = pages.automationCatalog.value?.automationSandboxNotice
    context.worktreeCheck = inputs.worktreeCheck
    if let browse = inputs.browseFolders, !inputs.draft.hostID.isEmpty {
      let hostID = inputs.draft.hostID
      context.browseWorkspace = { await browse(hostID, $0) }
    }
    context.supportsProjects = offered?.automationProjects == true
    if context.supportsProjects {
      context.projects = (pages.automationProjects.value ?? []).compactMap { project in
        project.id.map { AutomationOption(id: $0, name: project.name) }
      }
    }
  }
  private static func schedule(
    _ context: inout AutomationEditorContext, offered: ServerPages?, inputs: Inputs
  ) {
    let limits = AutomationsMapping.limits(inputs.draft, offered: offered)
    context.anchoredScheduling = offered?.automationsV2 == true
    context.ruleConversion = AutomationsMapping.ruleConversion
    let minimum = Int(minimumScheduleInterval(frequency: .minutely, limits: limits))
    context.minuteRange = minimum...Int(maximumScheduleInterval(frequency: .minutely))
    context.offersMinutes = minimum < 60
    context.scheduleProblem = AutomationsMapping.scheduleProblem(
      inputs.draft.schedule, saved: inputs.saved, anchored: context.anchoredScheduling,
      now: inputs.now, limits: limits)
  }
  private static func mcp(
    _ context: inout AutomationEditorContext, pages: PagesStore, draft: AutomationDraftState
  ) {
    guard showsMcpServices(pages.offered, draft: draft) else { return }
    let catalog = pages.automationMcpServices
    let services = (catalog.value ?? []).map {
      AutomationMcpOption(id: $0.id, title: $0.title, isConnected: $0.connected)
    }
    context.mcpServices = services
    guard !draft.mcpServices.isEmpty else { return }
    if catalog.isPending {
      context.mcpProblem = "Loading MCP services\u{2026}"
    } else if catalog.error != nil {
      context.mcpProblem = "Could not load MCP services. Retry, or turn them off."
    } else if services.contains(where: { draft.mcpServices.contains($0.id) && !$0.isConnected }) {
      context.mcpProblem = "Sign in to each selected MCP service, or turn it off."
    }
  }
  static func showsMcpServices(_ offered: ServerPages?, draft: AutomationDraftState) -> Bool {
    offered?.automationMcpServices == true && draft.trigger?.worker == nil
  }
  static func triggerMcpService(_ source: TriggerSource, services: [AutomationMcpOption])
    -> AutomationMcpOption?
  {
    let id = source.id
    let name = triggerTemplate(source: source).serviceName.lowercased()
    return services.first {
      $0.id == id || $0.id.hasSuffix(".\(id)") || $0.title.lowercased() == name
    }
  }
  private static func triggerSchedule(
    _ context: inout AutomationEditorContext, pages: PagesStore, inputs: Inputs
  ) {
    guard context.scheduleProblem != nil, inputs.saved != nil else { return }
    let replacement = AutomationsMapping.triggerSchedule(
      pages.offered, continuesSession: inputs.draft.continuesSession,
      inSandbox: inputs.draft.runsInSandbox)
    context.triggerScheduleUnsupported = true
    if let replace = inputs.replaceSchedule {
      context.useSupportedTriggerSchedule = { replace(replacement) }
    }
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
          name: host.name,
          longMessages: pages.longMessageHosts.value?.contains(host.hostId) == true)
      } else { .unknown }
    let sameTarget =
      saved.map {
        $0.runsInSandbox
          ? draft.runsInSandbox : !draft.runsInSandbox && draft.hostID == ($0.hostId ?? "")
      } ?? false
    let savedLimit =
      saved.flatMap {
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
    let sendsOverrides =
      overrides(
        pages: pages, agentID: draft.agentID, hostID: draft.hostID, inSandbox: draft.runsInSandbox)
      != nil
    let config = AutomationTriggerMapping.config(
      draft, budget: budget, workerPermissionMode: workerPermissionMode(draft, pages: pages),
      sendsOverrides: sendsOverrides)
    if let saved, let config, decodeTriggerPrompt(prompt: saved.prompt) == config,
      saved.name == draft.name
    {
      return saved.prompt
    }
    var context = AutomationTriggerMapping.context(draft, sessionLink: sessionLink, budget: budget)
    context.workflowIds =
      pages.offered?.workflows == true && pages.offered?.sessionCreateWorkflowId == true
    return AutomationTriggerMapping.prompt(
      config, context: context, withHeader: pages.offered?.automationTriggerHeaders == true)
  }
  static func workerPermissionMode(_ draft: AutomationDraftState, pages: PagesStore) -> String {
    let mode = draft.permissionMode
    guard pages.offered?.sessionCreatePermissionModes == true, !mode.isEmpty,
      !approvalSkippingModes.contains(mode)
    else { return "" }
    return mode
  }
  static func blocker(_ draft: AutomationDraftState, isEditing: Bool) -> String? {
    guard !draft.runsInSandbox, draft.hostID.trimmingCharacters(in: .whitespaces).isEmpty else {
      return nil
    }
    if !draft.workspace.trimmingCharacters(in: .whitespaces).isEmpty {
      return "Pick a host before pinning a workspace."
    }
    return isEditing ? nil : "Pick the host this automation runs on."
  }
}

// MARK: - Overrides & Workers
extension AutomationEditorMapping {
  static func overrides(
    pages: PagesStore, agentID: String, hostID: String, inSandbox: Bool, model: String = ""
  ) -> AutomationOverrideOptions? {
    guard let agent = pages.automationCatalog.value?.agents.first(where: { $0.id == agentID })
    else { return nil }
    let harness = agent.harnessId
    let offered = pages.offered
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
  static func sandboxBlocker(pages: PagesStore, draft: AutomationDraftState) -> String? {
    guard draft.runsInSandbox,
      let agent = pages.automationCatalog.value?.agents.first(where: { $0.id == draft.agentID })
    else { return nil }
    return AutomationModelCatalog.resolve(
      pages: pages, agent: agent, hostID: draft.hostID, inSandbox: true
    ).blockedReason
  }
  static func efforts(harness: String, models: [ModelChoice], picked: String)
    -> [AutomationOption]
  {
    if harness == "claude-native" { return claudeEfforts }
    if harness == "pi-native" { return piEfforts }
    let model = models.first { $0.value == picked } ?? models.first { $0.isDefault == true }
    var seen = Set<String>()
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
  static func takesModel(_ catalog: OmnigentCoreFFI.CreationCatalog?, agentID: String) -> Bool {
    catalog?.agents.first { $0.id == agentID }.map { modelHarnesses.contains($0.harnessId) }
      ?? false
  }
  @MainActor
  static func workers(_ context: inout AutomationEditorContext, pages: PagesStore, inputs: Inputs) {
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
    context.workerOptions = options
    context.workerModesApply = modesApply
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
}
extension AutomationsMapping {
  static func restoreOverrides(_ draft: inout AutomationDraftState, from automation: Automation?) {
    draft.model = automation?.modelOverride ?? ""
    draft.effort = automation?.reasoningEffort ?? ""
    draft.permissionMode = automation?.permissionMode ?? ""
    if draft.trigger?.workerFollowsTarget == true {
      draft.trigger?.worker = nil
      draft.trigger?.workerFollowsTarget = false
    }
  }
  static func workflowDraft(
    _ workflow: SavedWorkflow, catalog: OmnigentCoreFFI.CreationCatalog?
  ) -> AutomationDraftState {
    var draft = newDraft(catalog: catalog)
    (draft.name, draft.continuesSession) = (workflow.name, false)
    draft.workflow = AutomationOption(id: workflow.id, name: workflow.name)
    draft.workflowLocked = true
    return draft
  }
  static func openWorkflow(
    _ text: String, stored: Automation? = nil, in draft: inout AutomationDraftState
  ) -> String {
    let parsed = parseSavedWorkflowMessage(text: text)
    guard let id = stored?.workflowId ?? parsed?.id else { return text }
    let name = parsed?.id == id ? parsed?.name : nil
    let details = stored?.workflowId == nil ? parsed?.details ?? "" : stored?.workflowDetails ?? ""
    draft.workflow = AutomationOption(id: id, name: name ?? "Saved workflow")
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
    let details = draft.showsInstructions ? (draft.prompt.trimmedNonEmpty ?? "") : ""
    return .run(id: workflow.id, details: details)
  }
  static func runsSavedWorkflow(_ draft: AutomationDraftState) -> Bool {
    draft.workflow != nil
      || promptMayRunSavedWorkflow(prompt: draft.trigger?.instructions ?? draft.prompt)
  }
}
extension AutomationEditorMapping {
  static func workflow(
    _ context: inout AutomationEditorContext, pages: PagesStore, inputs: Inputs
  ) {
    guard pages.offered?.workflows == true else { return }
    context.offersWorkflows = true
    context.workflows = inputs.workflows.map { AutomationOption(id: $0.id, name: $0.name) }
    let draft = inputs.draft
    guard AutomationsMapping.runsSavedWorkflow(draft) else { return }
    context.workflowNeedsNewWorkers = true
    context.workflowNeedsNewSessions = workflowStartsScheduleSession(draft)
    if draft.trigger == nil, isTaskSessionTriggerPrompt(prompt: freeTextPrompt(draft)) {
      context.blocker =
        "Remove the workflow to save. This trigger sends every match to one task session."
    }
  }
  private static func freeTextPrompt(_ draft: AutomationDraftState) -> String {
    AutomationsMapping.prompt(draft, triggerPrompt: "", skillPrefix: "/")
  }
  private static func workflowStartsScheduleSession(_ draft: AutomationDraftState) -> Bool {
    draft.trigger == nil && !isTriggerPrompt(prompt: freeTextPrompt(draft))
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
