import Foundation
import OmnigentCoreFFI
import OmnigentStores
import OmnigentUIComponents

/// Maps automations between the core's records and the list, editor and schedule view state.
enum AutomationsMapping {
  static func state(
    pages: PagesStore, filter: AutomationsFilter, sort: AutomationsSort = .nextRun, search: String,
    now: Date
  )
    -> AutomationsViewState
  {
    let all = pages.automations.value ?? []
    let arranged = arrangeAutomations(
      automations: all, filter: filter, sort: sort, search: search)
    let rows = arranged.map { row($0, pages: pages, now: now) }
    let isLoading = if case .loading = pages.automations { true } else { false }
    var state = AutomationsViewState(
      rows: rows, hasAny: !all.isEmpty, isLoading: isLoading,
      loadError: pages.automations.error?.message, actionError: pages.automationError?.message)
    if pages.offered?.automationTriggers == true {
      state.templates = TriggerTemplate.allCards
    }
    if pages.offered?.automationSharedWithMe == true {
      state.shared = shared(pages: pages, filter: filter, sort: sort, search: search, now: now)
    }
    return state
  }

  /// One card: its schedule or trigger line, last-run warning, owner, and whether it shares.
  static func row(_ automation: Automation, pages: PagesStore, now: Date) -> AutomationRow {
    let canShare = !automation.sharedWithMe && pages.offered?.automationSharing == true
    return AutomationRow(
      automation, now: now, isBusy: pages.busyAutomationIDs.contains(automation.id),
      canShare: canShare,
      shareDisabledReason: canShare
        ? ShareAdapter.unavailableReason(pages.offered, automation: automation) : nil)
  }

  /// The agents the editor offers: those this app can start sessions for and the user has not
  /// hidden from the pickers, keeping `selectedID`.
  static func agents(
    _ catalog: OmnigentCoreFFI.CreationCatalog?, selectedID: String? = nil
  ) -> [AutomationOption] {
    let creatable = (catalog?.agents ?? []).filter(\.supportsCreation)
    return PickerVisibilityAdapter.shown(creatable, selectedID: selectedID).map {
      AutomationOption(id: $0.id, name: $0.name)
    }
  }

  /// A new automation: the first agent that can start sessions, in the mode an unattended run
  /// starts in, and the first online host, as the web's dialog starts.
  static func newDraft(catalog: OmnigentCoreFFI.CreationCatalog?) -> AutomationDraftState {
    let agent = catalog?.agents.first(where: \.supportsCreation)
    var draft = AutomationDraftState(agentID: agent?.id ?? "")
    draft.hostID = catalog?.hosts.first { $0.status == "online" }?.hostId ?? ""
    draft.permissionMode = AutomationEditorMapping.newAutomationPermission(agent)
    return draft
  }

  /// A new trigger's schedule: the server's polling interval where the scheduler runs minute
  /// rules there, else hourly.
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
    let problem = validateSchedule(
      model: interval, now: 0, allowPastEnd: true, limits: limits)
    return problem == nil ? interval : hourly
  }

  /// The editor's fields for `automation`. A trigger whose header reads back reopens in its
  /// form; an older one shows its instructions, keeping the text around them; a header edited
  /// outside the form opens the prompt the model runs.
  static func draft(_ automation: Automation, workflows: Bool = false) -> AutomationDraftState {
    let schedule = parseScheduleRrule(rrule: automation.rrule)
    var draft = AutomationDraftState(
      name: automation.name, prompt: automation.prompt, agentID: automation.agentId,
      schedule: schedule, keptRule: schedule == nil ? automation.scheduleText : nil,
      continuesSession: automation.continuesSession)
    draft.hostID = automation.hostId ?? ""
    draft.workspace = automation.workspace ?? ""
    draft.baseBranch = automation.baseBranch
    draft.runsInSandbox = automation.runsInSandbox
    draft.projectID = automation.projectId ?? ""
    draft.maxCost = automation.maxCostUsd ?? ""
    draft.timezone = automation.timezone.isEmpty ? draft.timezone : automation.timezone
    draft.mcpServices = automation.mcpServices
    draft.sourceSessionID = automation.sourceSessionId
    draft.isTrigger = automation.isTrigger
    restoreOverrides(&draft, from: automation)
    if automation.isTrigger, let config = decodeTriggerPrompt(prompt: automation.prompt) {
      return AutomationTriggerMapping.editDraft(
        config, base: draft, workflows: workflows, saved: automation)
    }
    let withoutHeader = stripTriggerHeader(prompt: automation.prompt)
    if withoutHeader != automation.prompt {
      // A header that no longer matches its body: its rendered prompt is what runs.
      draft.prompt = withoutHeader
    } else {
      let parts = splitTriggerPrompt(prompt: automation.prompt)
      draft.prompt = parts.userPrompt
      draft.systemPrompt = parts.systemPrompt
    }
    if workflows {
      let prompt = draft.prompt
      let details = openWorkflow(prompt, stored: automation, in: &draft)
      draft.prompt = details
    }
    return draft
  }

  /// The prompt to save: a trigger's, the instructions put back into an older trigger's text,
  /// or the typed one; with a workflow, the message that runs it.
  static func prompt(
    _ draft: AutomationDraftState, triggerPrompt: String, skillPrefix: String,
    workerWorkflowIDs: Bool = false
  )
    -> String
  {
    if draft.trigger != nil { return triggerPrompt }
    let combined = combineTriggerPrompt(
      userPrompt: withWorkflow(draft.prompt, draft: draft, skillPrefix: skillPrefix),
      systemPrompt: draft.systemPrompt)
    return syncTriggerWorkflowId(prompt: combined, supported: workerWorkflowIDs)
  }

  /// What to save. Without an editable schedule the edited automation's rule is kept as it is.
  /// - Parameters:
  ///   - draft: The editor's fields.
  ///   - prompt: The prompt to send: the draft's, or its trigger's rendered one.
  ///   - saved: The automation being edited.
  ///   - sessionModes: Whether the server takes a session mode.
  ///   - sendsOverrides: Whether the agent takes a model, effort and permission mode.
  ///   - sendsMcpServices: Whether the server takes the runs' MCP services.
  ///   - storesWorkflow: Whether the server accepts a structured workflow selection.
  /// - Returns: The draft the core saves.
  static func request(
    _ draft: AutomationDraftState, prompt: String, saved: Automation?, sessionModes: Bool,
    sendsOverrides: Bool, sendsMcpServices: Bool = false, storesWorkflow: Bool = false
  ) -> AutomationDraft {
    let filled = { (text: String) -> String? in
      let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
      return trimmed.isEmpty ? nil : trimmed
    }
    return AutomationDraft(
      name: draft.name, prompt: prompt,
      workflow: workflowChange(draft, prompt: prompt, saved: saved, supported: storesWorkflow),
      rrule: draft.schedule.map { rule($0, saved: saved) } ?? saved?.rrule ?? "",
      agentId: draft.agentID, timezone: draft.timezone,
      continuesSession: sessionModes ? draft.continuesSession : nil,
      hostId: filled(draft.hostID), workspace: filled(draft.workspace),
      baseBranch: draft.baseBranch,
      runsInSandbox: draft.runsInSandbox, projectId: filled(draft.projectID),
      sendsOverrides: sendsOverrides, modelOverride: filled(draft.model),
      reasoningEffort: filled(draft.effort), permissionMode: filled(draft.permissionMode),
      startNewSession: draft.startNewSession,
      mcpServices: sendsMcpServices ? draft.mcpServices : nil, maxCostUsd: draft.maxCost,
      sourceSessionId: saved == nil ? draft.sourceSessionID : nil)
  }

  /// What bounds a minute schedule for `draft` on this server.
  static func limits(_ draft: AutomationDraftState, offered: ServerPages?) -> ScheduleLimits {
    ScheduleLimits(
      subhourSupported: offered?.automationSubhour == true,
      continuesSession: draft.continuesSession, onConnectedHost: !draft.runsInSandbox,
      newSandboxSubhourSupported: offered?.automationSubhourNewSandbox == true)
  }

  /// Why the draft's schedule can't be saved, in the web's words.
  /// - Parameters:
  ///   - schedule: The schedule; `nil` keeps the saved rule, which is always allowed.
  ///   - saved: The automation being edited, whose unchanged rule may keep a past end.
  ///   - anchored: The server runs custom schedules and run-count endings.
  ///   - now: The current time.
  ///   - limits: What bounds a minute schedule here.
  /// - Returns: The problem, or `nil`.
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

  static func describe(_ choice: ScheduleChoice) -> String { choice.summary }
}

extension AutomationsMapping {
  /// The Shared with me tab, read-only rows a page at a time.
  static func shared(
    pages: PagesStore, filter: AutomationsFilter, sort: AutomationsSort = .nextRun,
    search: String, now: Date
  ) -> SharedAutomationsState {
    let all = pages.sharedAutomations.value ?? []
    var shared = SharedAutomationsState()
    shared.rows = arrangeAutomations(
      automations: all, filter: filter, sort: sort, search: search
    ).map { row($0, pages: pages, now: now) }
    shared.hasAny = !all.isEmpty
    shared.isLoading = pages.sharedAutomations == .loading || pages.sharedAutomations == .idle
    shared.loadError = pages.sharedAutomations.error?.message
    shared.hasMore = pages.sharedAutomationsCursor != nil
    shared.isLoadingMore = pages.isLoadingMoreSharedAutomations
    return shared
  }
}

// MARK: - Projects

/// The project an automation files its sessions into, chosen by name (the web's
/// `DEFAULT_AUTOMATION_PROJECT` and `resolveOrCreateProjectId`).
extension AutomationsMapping {
  /// The project a new automation files into where the server keeps projects.
  static let defaultProjectName = "Omnigent Automation"

  /// `draft` for a new automation, filed into ``defaultProjectName`` where projects are offered.
  static func withDefaultProject(_ draft: AutomationDraftState, offered: ServerPages?)
    -> AutomationDraftState
  {
    guard offered?.automationProjects == true, draft.projectID.isEmpty else { return draft }
    var filed = draft
    filed.projectName = defaultProjectName
    return filed
  }

  /// `request` filed into the project `draft` names: the caller's project of that exact name,
  /// else a new one. `nil` when it could be neither found nor made.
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
    if let created = await list.createProject(named: name), let id = created.id {
      filed.projectId = id
    } else {
      // Another window may have made it meanwhile.
      await pages.loadAutomationProjects()
      guard let id = named(pages.automationProjects.value ?? []) else { return nil }
      filed.projectId = id
    }
    await pages.loadAutomationProjects()
    return filed
  }
}

// MARK: - Rules

/// RRULE text: what an edit saves and the editor's Visual | RRULE switch.
extension AutomationsMapping {
  /// The rule to save for `schedule`: an edited automation's stored spelling while the schedule
  /// reads the same, as the web's, so its pending run isn't rescheduled.
  static func rule(_ schedule: ScheduleChoice, saved: Automation?) -> String {
    let built = schedule.rrule
    guard let saved, storedRule(saved) == built else { return built }
    return saved.rrule
  }

  /// A saved rule as the editor rebuilds it, or `nil` when the editor can't read it.
  static func storedRule(_ saved: Automation) -> String? {
    ScheduleModel.parsed(from: saved.rrule)?.rrule
  }

  /// The Visual | RRULE switch's conversions, from the core.
  static let ruleConversion = ScheduleModel.defaultRuleConversion
}

// MARK: - Worktrees

/// Whether the editor's pinned folder is a Git repository, for Random worktree (the web's
/// `useHostWorktrees` read of the host's worktrees for that folder).
extension AutomationsMapping {
  /// The folder to check: a host's absolute path, and whether that host is online.
  struct WorktreeQuery: Hashable {
    let hostID: String
    let path: String
    let isOnline: Bool
  }

  /// The folder `draft` pins on a host; `nil` in a sandbox or without one.
  @MainActor
  static func worktreeQuery(_ draft: AutomationDraftState, pages: PagesStore) -> WorktreeQuery? {
    let path = draft.workspace.trimmingCharacters(in: .whitespaces)
    guard !draft.runsInSandbox, !draft.hostID.isEmpty, path.hasPrefix("/") else { return nil }
    let host = pages.automationCatalog.value?.hosts.first { $0.hostId == draft.hostID }
    return WorktreeQuery(hostID: draft.hostID, path: path, isOnline: host?.status == "online")
  }

  /// Lists a host's folders for the Workspace row's Browse; `nil` without a creation store.
  @MainActor
  static func folderBrowser(_ creation: CreationStore?)
    -> (@MainActor (String, String?) async -> Result<FolderListing, FolderBrowseError>)?
  {
    guard let creation else { return nil }
    return { hostID, path in
      await creation.directory(hostID: hostID, path: path)
        .map(NewSessionAdapter.listing)
        .mapError { FolderBrowseError(message: $0.message) }
    }
  }

  /// What the host says about `query`'s folder.
  @MainActor
  static func worktreeCheck(_ query: WorktreeQuery?, creation: CreationStore?) async
    -> AutomationWorktreeCheck
  {
    guard let query else { return .notRepository }
    guard query.isOnline else { return .hostOffline }
    guard let creation else { return .unavailable }
    switch await creation.worktrees(hostID: query.hostID, path: query.path) {
    case .success(let worktrees): return worktrees.isEmpty ? .notRepository : .repository
    case .failure: return .unavailable
    }
  }
}

// MARK: - Model Catalog

/// The models an automation's harness can pick where it runs: its host's list, or a new
/// sandbox's preview (the catalog half of the web's `useScheduledHarnessSettings`).
struct AutomationModelCatalog: Equatable {
  /// The rows to offer.
  var listed: [ModelChoice] = []
  /// The harness takes a model where the automation runs.
  var takesModel: Bool
  /// The harness whose effort ladder applies; a gateway catalog's models carry their own.
  var effortHarness: String
  /// Claude Code's aliases stand in for an empty list.
  var offersClaudeAliases = false
  /// The list is being read.
  var isLoading = false
  /// The list could not be read.
  var failed = false
  /// The host is offline, so it can't list models.
  var hostOffline = false
  /// Why the harness can't run there at all; it blocks Save.
  var blockedReason: String?

  /// What `agent` can pick on `hostID`, or on a new sandbox of the server's default provider.
  static func resolve(
    pages: PagesStore, agent: OmnigentCoreFFI.CreationAgent, hostID: String, inSandbox: Bool
  )
    -> Self
  {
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
      // A provider without a catalog leaves the agent's own models.
      var catalog = Self(takesModel: native, effortHarness: harness)
      catalog.offersClaudeAliases = harness == "claude-native"
      return catalog
    }
    let load = pages.automationSandboxModels[
      PagesStore.sandboxModelsKey(agentID: agent.id, provider: provider)]
    let preview = load?.value
    // An unavailable preview says nothing about what the sandbox takes.
    let authoritative = preview.map { $0.status != .unavailable } ?? false
    let gatewayDefaults =
      server?.defaultModelProviders.contains(provider) == true
      && !(authoritative && preview?.status == .unconfigured)
    let configured = authoritative && preview?.configured == true
    var catalog = Self(
      takesModel: native || gatewayDefaults || configured,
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

  /// The provider of a new sandbox, when it previews a model catalog.
  static func previewingProvider(_ server: OmnigentCoreFFI.CreationCatalog?) -> String? {
    guard let provider = server?.defaultSandboxProvider,
      server?.modelPreviewProviders.contains(provider) == true
    else { return nil }
    return provider
  }

  /// Shown when the harness takes a model but none is listed.
  var emptyMessage: String {
    if hostOffline { return "Connect your host to load models." }
    if isLoading { return "Loading models\u{2026}" }
    if failed { return "Could not load models. Default uses the agent\u{2019}s configuration." }
    return "No model choices are available. Default uses the agent\u{2019}s configuration."
  }
}

/// Where an automation's models are read from: its host, or a new sandbox's provider.
struct AutomationModelSource: Hashable {
  /// The agent.
  let agentID: String
  /// Its harness.
  let harness: String
  /// The host; empty for a sandbox.
  let hostID: String
  /// The sandbox provider; `nil` for a host.
  let provider: String?

  /// What `draft`'s Advanced section lists models from, when its harness can take one there.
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

  /// Reads the models, unless they are loaded or loading.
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

/// Draft switching and prompt encoding for integration triggers.
enum AutomationTriggerMapping {
  /// The integrations the editor's Trigger type offers, by their service names.
  static var types: [AutomationOption] {
    triggerSources().map {
      AutomationOption(id: $0.id, name: triggerTemplate(source: $0).serviceName)
    }
  }

  /// `draft` switched to watch the integration `id`, or back to a schedule with `nil`, as the
  /// web's Trigger type: each type's fields are kept in `kept` and come back when it is chosen
  /// again; a name the user typed and the instructions carry over to a type chosen first.
  static func switchedType(
    _ draft: AutomationDraftState, to id: String?, kept: inout [String: AutomationDraftState],
    offered: ServerPages?
  ) -> AutomationDraftState {
    let current = draft.trigger?.source.id ?? scheduleType
    let target = id ?? scheduleType
    guard current != target else { return draft }
    kept[current] = draft
    let typedName =
      !draft.name.trimmingCharacters(in: .whitespaces).isEmpty
      && draft.name != defaultName(current)
    let instructions = draft.trigger?.instructions ?? draft.prompt
    var next = draft
    if let saved = kept[target] {
      next.name = saved.name
      next.prompt = saved.prompt
      next.systemPrompt = saved.systemPrompt
      next.trigger = saved.trigger
      next.isTrigger = saved.isTrigger
      next.schedule = saved.schedule
      next.continuesSession = saved.continuesSession
    } else if let id, let source = TriggerSource(id: id) {
      let schedule = AutomationsMapping.triggerSchedule(
        offered, continuesSession: true, inSandbox: draft.runsInSandbox)
      next = newDraft(source, base: draft, schedule: schedule)
      next.trigger?.instructions = instructions
      if typedName { next.name = draft.name }
    } else {
      next.trigger = nil
      next.isTrigger = false
      next.systemPrompt = nil
      next.prompt = instructions
      next.schedule = ScheduleChoice()
      next.continuesSession = false
      next.name = typedName ? draft.name : ""
    }
    return next
  }

  private static let scheduleType = "schedule"

  /// The name a new automation watching `id` starts with; empty for a schedule.
  static func defaultName(_ id: String) -> String {
    TriggerSource(id: id).map { triggerTemplate(source: $0).name } ?? ""
  }

  /// A new automation watching `source`: the template's name and default event, the polling
  /// schedule and one continuing session, as the web opens a trigger.
  static func newDraft(
    _ source: TriggerSource, base: AutomationDraftState, schedule: ScheduleChoice
  ) -> AutomationDraftState {
    var draft = base
    draft.name = triggerTemplate(source: source).name
    draft.prompt = ""
    draft.continuesSession = true
    draft.isTrigger = true
    draft.schedule = schedule
    draft.trigger = AutomationTriggerDraft(source: source)
    return draft
  }

  /// The editor's draft of a saved trigger's header, as the form reopens it; where the server
  /// runs `workflows`, instructions that run a saved workflow reopen as its Workflow.
  static func editDraft(
    _ config: TriggerConfig, base: AutomationDraftState, workflows: Bool = false,
    saved: Automation? = nil
  ) -> AutomationDraftState {
    var draft = base
    draft.prompt = ""
    draft.systemPrompt = nil
    draft.isTrigger = true
    var trigger = AutomationTriggerDraft(config)
    if workflows {
      trigger.instructions = AutomationsMapping.openWorkflow(
        trigger.instructions, stored: saved, in: &draft)
    }
    draft.trigger = trigger
    return draft
  }

  /// What the trigger form saves for `draft`, or `nil` until its fields are complete. A saved
  /// trigger keeps its workers; a new one's follow the automation's settings, as the web's.
  static func config(
    _ draft: AutomationDraftState, budget: TriggerMessageBudget, workerPermissionMode: String,
    sendsOverrides: Bool
  ) -> TriggerConfig? {
    guard let trigger = draft.trigger else { return nil }
    guard
      triggerFieldsComplete(
        source: trigger.source, fields: trigger.fields,
        instructionsMaxChars: budget.instructionsMaxChars)
    else { return nil }
    let worker =
      trigger.worker.map { existing -> TriggerWorker in
        var resolved = existing
        if trigger.workerFollowsTarget {
          resolved.placement = draft.runsInSandbox ? .managed : .sameHost
        }
        return resolved
      }
      ?? TriggerWorker(
        placement: draft.runsInSandbox ? .managed : .sameHost, agentId: nil,
        model: sendsOverrides ? draft.model : "", effort: sendsOverrides ? draft.effort : "",
        permissionMode: workerPermissionMode)
    return TriggerConfig(
      source: trigger.source, fields: trigger.fields, taskSession: trigger.taskSession,
      worker: worker)
  }

  /// The prompt a trigger saves: the header and manager prompt on a server that drops the
  /// header before dispatch, else the manager prompt alone; empty until the fields complete.
  static func prompt(
    _ config: TriggerConfig?, context: TriggerConfigContext, withHeader: Bool
  ) -> String {
    guard let config else { return "" }
    return withHeader
      ? encodeTriggerPrompt(config: config, context: context)
      : renderTriggerConfigPrompt(config: config, context: context)
  }

  /// What a saved config doesn't hold: the link, polling interval, task-session title and
  /// message budget.
  static func context(
    _ draft: AutomationDraftState, sessionLink: String, budget: TriggerMessageBudget
  ) -> TriggerConfigContext {
    // The first run looks back over the wait until the first poll.
    var polling: UInt32 = 60
    if let schedule = draft.schedule, schedule.isInterval {
      polling = UInt32(clamping: schedule.interval)
    }
    return TriggerConfigContext(
      sessionLink: sessionLink, pollingIntervalMinutes: polling, taskSessionTitle: draft.name,
      messageMaxChars: budget.messageMaxChars)
  }
}
