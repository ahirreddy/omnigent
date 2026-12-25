import Foundation
import Observation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents
import UniformTypeIdentifiers

struct NestedComposer: Equatable {
  enum Phase: Equatable {
    case loading, unavailable, sourceUnavailable
    case ready(OmnigentCoreFFI.SessionSummary)
  }
  static let heading = "Add nested agent"
  static let placeholder = "What should this agent work on?"
  let sourceID: String
  var phase = Phase.loading
  var token = CreationStore.newCreateToken()
  let draftKey = "nested-draft-\(UUID().uuidString.lowercased())"
  var source: OmnigentCoreFFI.SessionSummary? {
    if case .ready(let source) = phase { source } else { nil }
  }
  var sourceHostID: String? { source?.configuration?.hostId }
  var notice: String {
    switch phase {
    case .unavailable: "Nested agents are not available on this server."
    case .sourceUnavailable: "Source session is unavailable."
    case .loading, .ready: "Loading source session\u{2026}"
    }
  }
  var subtitle: String? {
    source.map {
      let title = $0.title.trimmedText
      return
        "A new conversation alongside \(title.isEmpty || title == "Untitled session" ? "Untitled" : title)"
    }
  }
}
struct NewSessionWorkflow: Hashable {
  var launch: WorkflowLaunch
  var reviewPlanFirst = false
  var plannerDraft: String?
}
struct LaunchSkillsRequest: Hashable {
  var target: LaunchCompletionsStore.Target?
  var unavailable: String?
}
@Observable final class NewSessionForm {
  var selection = OmnigentCoreFFI.CreationSelection(
    hostId: "", agentId: "", workspace: "", model: nil)
  var folder = ""
  var worktree = NewSessionWorktreeChoice.none
  @ObservationIgnored var worktreeSeed: WorktreeSeed?
  @ObservationIgnored var preferences = UserDefaults.standard
  @ObservationIgnored var seededFolderHost: String?
  var isSandbox = false
  var sandbox = SandboxChoices()
  @ObservationIgnored var sandboxes: SandboxStore?
  var pendingAgent: OmnigentCoreFFI.AgentDraft?
  @ObservationIgnored var hostWasChosen = false
  @ObservationIgnored var didDefaultToSandbox = false
  @ObservationIgnored var agentWasChosen = false
  var project: ProjectSummary?
  var projectError: String?
  @ObservationIgnored var filedSessionID: String?
  var attachmentError: String?
  var name = ""
  var mcpServices: [String] = []
  @ObservationIgnored var didReadMcpServices = false
  var nested: NestedComposer?
  var workflow: NewSessionWorkflow?
  var limitsMachines = false
  var allowedMachineIDs: Set<String> = []
  @ObservationIgnored var hostCheckInterval = Duration.seconds(2)
  enum DefaultsKey {
    static let host = "omnigent:new-session:last-host"
    static let agent = "omnigent:new-session:last-agent"
    static let sandboxProvider = "omnigent:new-session:last-sandbox-provider"
    static let sandboxProfile = "omnigent:new-session:last-sandbox-profile"
  }
  func offersMachine(_ hostID: String) -> Bool {
    !limitsMachines || allowedMachineIDs.contains(hostID)
  }
  func selectedAgent(_ creation: CreationStore?) -> OmnigentCoreFFI.CreationAgent? {
    pendingCreationAgent ?? creation?.catalog.value?.agents.first { $0.id == selection.agentId }
  }
  func selectedHost(_ creation: CreationStore) -> OmnigentCoreFFI.CreationHost? {
    creation.catalog.value?.hosts.first { $0.hostId == selection.hostId }
  }
  func load(_ creation: CreationStore) async {
    if creation.catalog.value == nil { await creation.loadCatalog() }
    guard let catalog = creation.catalog.value else { return }
    applyDefaults(catalog)
    await reloadChoices(creation, selection)
    await loadMcpServices(creation)
  }
  func applyDefaults(_ catalog: OmnigentCoreFFI.CreationCatalog) {
    defaultToSandbox(catalog)
    let hosts = catalog.hosts.filter { offersMachine($0.hostId) }
    if !hostWasChosen, !hosts.contains(where: { $0.hostId == selection.hostId && $0.isAvailable }) {
      let fallback = hosts.first(where: \.isAvailable) ?? hosts.first
      let remembered = rememberedHost(catalog).flatMap { offersMachine($0) ? $0 : nil }
      let next = remembered ?? fallback?.hostId ?? selection.hostId
      if !selection.hostId.isEmpty, next != selection.hostId { forgetFolder() }
      selection.hostId = next
    }
    guard !agentWasChosen, !startsPendingAgent else { return }
    let agent = defaultAgent(catalog)
    if agent != selection.agentId { resetAgent(agent, in: &selection) }
  }
  func scheduleReload(_ creation: CreationStore) {
    let selection = selection
    Task { await reloadChoices(creation, selection) }
  }
  func chooseHost(_ hostID: String, _ creation: CreationStore) {
    hostWasChosen = true
    if hostID != selection.hostId {
      forgetFolder()
      Task { await creation.folderChanged(hostID: hostID, path: "") }
    }
    selection.hostId = hostID
    if let catalog = creation.catalog.value { applyDefaults(catalog) }
    scheduleReload(creation)
  }
  func chooseHostRow(_ rowID: String, _ creation: CreationStore) {
    if let provider = NewSessionAdapter.sandboxProvider(hostID: rowID) {
      if sandbox.provider != provider { sandbox.profile = nil }
      (sandbox.provider, isSandbox) = (provider, true)
      scheduleReload(creation)
    } else {
      isSandbox = false
      chooseHost(rowID, creation)
    }
  }
  func selectAgent(_ agentID: String, _ creation: CreationStore) {
    agentWasChosen = true
    resetAgent(agentID, in: &selection)
    scheduleReload(creation)
  }
  func resetAgent(_ agentID: String, in selection: inout OmnigentCoreFFI.CreationSelection) {
    (
      selection.agentId, selection.model, selection.reasoningEffort, selection.approvalMode,
      selection.planMode
    ) = (agentID, nil, nil, nil, false)
  }
  func reloadCatalog(_ creation: CreationStore) async {
    await creation.loadCatalog()
    if let catalog = creation.catalog.value { applyDefaults(catalog) }
    await reloadChoices(creation, selection)
  }
  func agentInstalled(_ agent: OmnigentCoreFFI.ManagedAgent, _ creation: CreationStore) async {
    await creation.loadCatalog()
    selectAgent(agent.id, creation)
  }
  func selectFolder(_ creation: CreationStore, _ path: String) {
    (folder, worktree) = (path, .none)
    applyWorktree()
    let hostID = selection.hostId
    Task { await creation.folderChanged(hostID: hostID, path: path) }
  }
  private func forgetFolder() {
    (folder, worktree, seededFolderHost) = ("", .none, nil)
    applyWorktree()
  }
  func applyWorktree() {
    let resolved = NewSessionAdapter.git(worktree, folder: folder)
    (selection.git, selection.workspace) = (resolved.git, resolved.workspace)
  }
  func start(_ creation: CreationStore, text: String) {
    if nested != nil { return startNested(creation, text: text) }
    rememberChoices()
    var selection = startingSelection(creation)
    (selection.projectId, selection.mcpRegistryServices) = (
      project?.id, mcpLaunchServices(creation)
    )
    let (title, message) = workflowStart(text: text, selection: &selection)
    if isSandbox {
      let target = sandbox.target(creation.catalog.value)
      Task {
        await creation.createInSandbox(
          selection, target: target, title: title, firstMessage: message)
      }
    } else if let draft = pendingAgent, selection.agentId == Self.pendingAgentID {
      Task { await creation.create(agent: draft, selection, firstMessage: message) }
    } else {
      Task { await creation.create(selection, title: title, firstMessage: message) }
    }
  }
  func harnessNotice(_ creation: CreationStore) -> (text: String, name: String)? {
    guard !isSandbox, !startsPendingAgent, let catalog = creation.catalog.value,
      let agent = selectedAgent(creation), let host = selectedHost(creation),
      host.status == "online", host.sandboxProvider == nil
    else { return nil }
    let (agentID, hostID) = (selection.agentId, selection.hostId)
    if creationUnavailableReason(catalog: catalog, agentId: agentID, hostId: hostID) != nil {
      return ("\(agent.name) isn't ready on \(host.name).", agent.name)
    }
    return creationReadinessWarning(catalog: catalog, agentId: agentID, hostId: hostID).map {
      ($0, agent.name)
    }
  }
  func needsHost(_ creation: CreationStore) -> Bool {
    guard !isSandbox, let catalog = creation.catalog.value else { return false }
    return !catalog.managedSandboxes && !catalog.hosts.contains(where: \.isAvailable)
  }
  func waitForHost(_ creation: CreationStore) async {
    guard needsHost(creation) else { return }
    while needsHost(creation) {
      guard (try? await Task.sleep(for: hostCheckInterval)) != nil else { return }
      await creation.refreshCatalog()
    }
    if let catalog = creation.catalog.value {
      applyDefaults(catalog)
      await reloadChoices(creation, selection)
    }
  }
  func setupHarness(_ creation: CreationStore) -> String? {
    selectedAgent(creation).flatMap { $0.harness ?? ($0.harnessId.isEmpty ? nil : $0.harnessId) }
  }
  func planToggle(_ creation: CreationStore) -> (@MainActor () -> Void)? {
    guard !isSandbox, let agent = selectedAgent(creation), let catalog = creation.catalog.value
    else { return nil }
    if creationApprovalModeMenu(agent: agent)?.options.contains(where: { $0.value == "plan" })
      == true
    {
      return { [self] in selection.approvalMode = selection.approvalMode == "plan" ? nil : "plan" }
    }
    guard creationStartsInPlanMode(catalog: catalog, agentId: agent.id) else { return nil }
    return { [self] in selection.planMode.toggle() }
  }
  var isPlanOn: Bool { selection.approvalMode == "plan" || selection.planMode }
  func attachmentChips(_ creation: CreationStore) -> [OmnigentUIComponents.DraftAttachment] {
    creation.attachments.map {
      OmnigentUIComponents.DraftAttachment(
        id: $0.id.uuidString, title: $0.filename,
        kind: UTType(mimeType: $0.mediaType ?? "")?.conforms(to: .image) == true ? .image : .file,
        byteCount: Int64($0.data.count),
        state: creation.attachmentStatus($0.id).map(ComposerAdapter.attachmentState) ?? .ready)
    }
  }
  func stage(_ inputs: [ComposerAttachmentInput], in creation: CreationStore) {
    for input in inputs {
      do {
        let file = try input.contents()
        creation.stageAttachment(
          PendingAttachment(filename: file.name, mediaType: file.mediaType, data: file.data))
      } catch {
        attachmentError = "Could not read \(input.suggestedName): \(error.localizedDescription)"
      }
    }
  }
  func options(_ creation: CreationStore, projects: [ProjectSummary] = []) -> NewSessionOptions {
    let notice = harnessNotice(creation)
    var options = NewSessionOptions(
      folder: folder.isEmpty ? nil : folder,
      recentFolders: (creation.workspaces.value ?? []).map(\.path), isSandbox: isSandbox,
      repositories: sandbox.repositoriesState(creation.catalog.value, sandboxes: sandboxes),
      profiles: sandbox.profilesState(creation.catalog.value, sandboxes: sandboxes),
      offersWorktrees: !(creation.worktrees.value ?? []).isEmpty,
      worktrees: NewSessionAdapter.worktrees(creation.worktrees.value ?? []), worktree: worktree,
      harnessNotice: notice?.text, setUpName: notice?.name, isPlanMode: isPlanOn,
      defaultBaseBranch: nested?.source?.configuration?.gitBranch ?? worktreeDefaults.base)
    (options.needsHost, options.project, options.projects, options.name, options.mcpServices) = (
      needsHost(creation), nested == nil ? project?.name : nil,
      nested == nil ? projects.map(\.name) : [], name, mcpChip(creation)
    )
    return options
  }
  private func defaultAgent(_ catalog: OmnigentCoreFFI.CreationCatalog) -> String {
    let ordered = NewSessionAdapter.agents(catalog, hostID: selection.hostId).choices
    let ready = ordered.filter { $0.unavailableReason == nil }.map(\.id)
    let remembered = preferences.string(forKey: DefaultsKey.agent).flatMap { id in
      catalog.agents.contains { $0.id == id } ? id : nil
    }
    let configured = catalog.agents.first { $0.name == catalog.defaultAgentName }?.id
    if let remembered, ready.contains(remembered) { return remembered }
    if let configured, ready.contains(configured) { return configured }
    return ready.first ?? remembered
      ?? (ordered.contains { $0.id == selection.agentId } ? selection.agentId : ordered.first?.id)
      ?? ""
  }
  private func rememberedHost(_ catalog: OmnigentCoreFFI.CreationCatalog) -> String? {
    preferences.string(forKey: DefaultsKey.host).flatMap { id in
      catalog.hosts.contains { $0.hostId == id && $0.isAvailable } ? id : nil
    }
  }
  private func defaultToSandbox(_ catalog: OmnigentCoreFFI.CreationCatalog) {
    guard !didDefaultToSandbox else { return }
    didDefaultToSandbox = true
    let offered = sandboxProviderOptions(catalog: catalog)
    guard !hostWasChosen, !isSandbox, !startsPendingAgent, !offered.isEmpty,
      rememberedHost(catalog) == nil
    else { return }
    let last = preferences.string(forKey: DefaultsKey.sandboxProvider)
    guard last != nil || !catalog.hosts.contains(where: \.isAvailable) else { return }
    (sandbox.provider, isSandbox) = (
      (offered.first { ($0.provider ?? "") == last } ?? offered[0]).provider, true
    )
  }
  func reloadChoices(_ creation: CreationStore, _ selection: OmnigentCoreFFI.CreationSelection)
    async
  {
    guard isSandbox else {
      await creation.selectionChanged(selection)
      return
    }
    let catalog = creation.catalog.value
    await creation.selectionChanged(
      selection,
      sandbox: NewSandboxChoice(
        provider: sandbox.option(catalog)?.provider ?? catalog?.defaultSandboxProvider))
  }
  func defaultSandboxProfile(_ catalog: OmnigentCoreFFI.CreationCatalog?) async {
    guard isSandbox, sandbox.profile == nil, let sandboxes,
      let provider = sandbox.profileProvider(catalog),
      let offered = sandbox.profilesState(catalog, sandboxes: sandboxes)?.profiles
    else { return }
    let (last, serverDefault) = (
      preferences.string(forKey: DefaultsKey.sandboxProfile),
      sandboxes.profiles[provider]?.value?.defaultProfileId
    )
    let candidates = [last, serverDefault].compactMap(\.self)
    for id in candidates where !offered.contains(where: { $0.id == id }) {
      await sandboxes.checkProfile(provider, id: id)
    }
    guard sandbox.profile == nil else { return }
    var lookedUp: [String: SandboxProfileOption] = [:]
    for id in candidates {
      let key = SandboxStore.profileKey(provider: provider, id: id)
      if case .loaded(let found?) = sandboxes.profileChecks[key] { lookedUp[id] = found }
    }
    sandbox.profile = SandboxChoices.defaultProfile(
      offered, last: last, serverDefault: serverDefault, lookedUp: lookedUp)
  }
  func sandboxProfileCheck(_ creation: CreationStore) -> String? {
    guard isSandbox, let profile = sandbox.profile,
      let provider = sandbox.profileProvider(creation.catalog.value),
      let page = sandboxes?.profiles[provider]?.value
    else { return nil }
    let listed = page.profiles.map { "\($0.id)@\($0.revision)" }.joined(separator: ",")
    return "\(provider)/\(profile.id)@\(profile.revision)/\(listed)"
  }
  func reloadSandboxChoices(_ creation: CreationStore) async {
    guard isSandbox else { return }
    if let sandboxes, let provider = sandbox.profileProvider(creation.catalog.value) {
      await sandboxes.reloadProfiles(provider)
    }
    await reloadChoices(creation, selection)
  }
  func rememberAgent() {
    if !selection.agentId.isEmpty, selection.agentId != Self.pendingAgentID {
      preferences.set(selection.agentId, forKey: DefaultsKey.agent)
    }
  }
  private func rememberChoices() {
    if isSandbox {
      preferences.set(sandbox.provider ?? "", forKey: DefaultsKey.sandboxProvider)
      if let profile = sandbox.profile {
        preferences.set(profile.id, forKey: DefaultsKey.sandboxProfile)
      }
      preferences.removeObject(forKey: DefaultsKey.host)
    } else if !selection.hostId.isEmpty {
      preferences.set(selection.hostId, forKey: DefaultsKey.host)
      preferences.removeObject(forKey: DefaultsKey.sandboxProvider)
    }
    rememberAgent()
  }
  func folderSeedTrigger(_ creation: CreationStore, list: SessionListStore) -> String {
    let isOnline = creation.catalog.value?.hosts.contains {
      $0.hostId == selection.hostId && $0.isAvailable
    }
    return
      "\(selection.hostId)/\(isOnline == true)/\(isSandbox)/\(list.isLoaded || list.lastError != nil)"
  }
  func seedFolder(_ creation: CreationStore, list: SessionListStore) async {
    let hostID = selection.hostId
    guard !isSandbox, folder.isEmpty, !hostID.isEmpty, seededFolderHost != hostID,
      list.isLoaded || list.lastError != nil
    else { return }
    if seedNestedFolder(creation, hostID: hostID) { return }
    let sessions = filterSessions(sessions: Array(list.sessionsByID.values), text: "", filter: .all)
    if let recent = sessions.filter({
      $0.configuration?.hostId == hostID && $0.workspace.hasPrefix("/")
    }).max(by: { ($0.updatedAt, $0.id) < ($1.updatedAt, $1.id) })?.workspace {
      seededFolderHost = hostID
      selectFolder(creation, recent)
      return
    }
    if case .success(let home) = await creation.directory(hostID: hostID, path: nil),
      let path = home.path, folder.isEmpty, selection.hostId == hostID
    {
      seededFolderHost = hostID
      selectFolder(creation, path)
    }
  }
  func composerState(
    _ creation: CreationStore, connection: ConnectionStore, launch: LaunchCompletionsStore? = nil,
    submitWithCommandReturn: Bool = false
  ) -> ComposerViewState {
    let catalog = creation.catalog.value
    let hostID =
      isSandbox
      ? NewSessionAdapter.sandboxHostID(sandbox.option(catalog)?.provider) : selection.hostId
    let agents = catalog.map {
      NewSessionAdapter.agents(
        $0, hostID: hostID,
        hidingUnconfigured: InterfacePreferences.read(
          InterfacePreferences.hideUnconfiguredHarnessesKey) ? selection.agentId : nil)
    }
    let agent = selectedAgent(creation)
    var config = ComposerConfiguration(
      harness: agent?.harness, agentName: agent?.name,
      harnessChoices: PickerVisibility.shown(
        agents?.choices ?? [], name: \.name, id: \.id, selectedID: selection.agentId,
        hidden: PickerVisibility.hidden()) + (pendingChoice.map { [$0] } ?? []),
      selectedAgentId: selection.agentId,
      modelOptions: startsPendingAgent ? [] : NewSessionAdapter.models(creation.models.value ?? []),
      selectedModelId: selection.model, selectedEffort: selection.reasoningEffort)
    (config.agentGroups, config.smartRouting) = (agents?.groups ?? [:], smartRouting(catalog))
    if pendingChoice != nil { config.agentGroups[Self.pendingAgentID] = .custom }
    let hosts =
      nestedChoices(creation).map { NewSessionAdapter.nestedHosts(catalog, choices: $0) }
      ?? NewSessionAdapter.hosts(catalog).filter {
        NewSessionAdapter.sandboxProvider(hostID: $0.id) != nil || offersMachine($0.id)
      }
    let placeholder =
      nested != nil
      ? NestedComposer.placeholder
      : workflowPlaceholder ?? project.map { "Start a new session in \($0.name)" }
        ?? "Describe a task to start a new session\u{2026}"
    var state = ComposerViewState(
      availability: availability(creation), delivery: delivery(creation.phase),
      attachments: attachmentChips(creation), acceptsAttachments: !isSandbox, configuration: config,
      placeholder: placeholder, hosts: ComposerHosts(hosts: hosts, selectedID: hostID),
      approvalModes: approvalChoices(agent), purpose: .start,
      context: context(creation, connection: connection))
    (state.submitWithCommandReturn, state.sendsWithoutText) = (
      submitWithCommandReturn, sendsWorkflowWithoutText
    )
    if let launch {
      (
        state.slashCommands, state.slashCommandsNote, state.mentionCandidates, state.mentionsNote,
        state.mentions
      ) = (
        launch.skills, launch.skillsNote, launch.mentionCandidates, launch.mentionProblem,
        launch.mentions
      )
    }
    return state
  }
  func smartRouting(_ catalog: OmnigentCoreFFI.CreationCatalog?) -> SmartRoutingState {
    guard !isSandbox, !startsPendingAgent, let catalog,
      creationOffersSmartRouting(catalog: catalog, agentId: selection.agentId)
    else { return .unavailable }
    return selection.smartRouting ? .enabled : .disabled
  }
  private func context(_ creation: CreationStore, connection: ConnectionStore) -> ExecutionContext {
    let (catalog, host, server) = (
      creation.catalog.value, selectedHost(creation), connection.connectedServer
    )
    let problem = catalog.flatMap { cat in
      nested.map {
        nestedUnavailableReason(
          catalog: cat, agentId: selection.agentId, hostId: selection.hostId,
          sourceHostId: $0.sourceHostID)
      }
        ?? creationUnavailableReason(
          catalog: cat, agentId: selection.agentId, hostId: selection.hostId)
    }
    return ExecutionContext(
      agent: nil, harness: selectedAgent(creation)?.harness,
      host: isSandbox
        ? sandbox.option(catalog)?.label ?? "New Sandbox"
        : ExecutionContext.hostDisplayName(host?.name),
      hostKind: isSandbox || host?.sandboxProvider != nil ? .cloud : .machine,
      isHostOnline: isSandbox ? true : host.map { $0.status == "online" },
      server: ExecutionContext.serverDisplayName(
        name: server?.serverName, baseURL: server?.baseUrl),
      directory: isSandbox || selection.workspace.isEmpty ? nil : selection.workspace,
      sandbox: isSandbox
        ? "Managed sandbox \u{00B7} \(sandbox.option(catalog)?.provider ?? "server default")"
        : host.map {
          $0.sandboxProvider.map { "Managed sandbox \u{00B7} \($0)" } ?? "None (runs on the host)"
        }, unavailableReason: isSandbox || startsPendingAgent ? nil : problem)
  }
  private func availability(_ creation: CreationStore) -> ComposerAvailability {
    switch creation.catalog {
    case .idle, .loading: return .unavailable(reason: "Loading hosts and agents\u{2026}")
    case .failed(let error): return .unavailable(reason: error.message)
    case .loaded:
      if nested == nil, let problem = mcpProblem(creation) { return .unavailable(reason: problem) }
      let problem: String? =
        if isSandbox {
          selectedAgent(creation) == nil || startsPendingAgent
            ? "Choose an agent." : sandbox.problem(creation.catalog.value, sandboxes: sandboxes)
        } else if startsPendingAgent {
          pendingAgentProblem(creation)
        } else if needsHost(creation) {
          "Connect a host to run agents on."
        } else if selection.workspace.isEmpty {
          "Choose the folder the session works in."
        } else {
          nested.map { creation.nestedUnavailableReason(selection, sourceHostID: $0.sourceHostID) }
            ?? creation.unavailableReason(selection)
        }
      return problem.map { .unavailable(reason: $0) } ?? .available
    }
  }
  private func delivery(_ phase: OmnigentStores.CreationPhase) -> DeliveryState {
    if let error = attachmentError ?? projectError, phase == .editing {
      return .failed(message: error)
    }
    return switch phase {
    case .editing, .created(_, nil): .idle
    case .creating: .sending
    case .failed(let error): .failed(message: error.message)
    case .uncertain(let error):
      .uncertain(
        message: "The session may have been created: \(error.message) Check Sessions first.")
    case .created(_, .some(let error)):
      .failed(message: "The session was created, but the first message failed: \(error.message)")
    }
  }
  func applyProject(_ project: ProjectSummary, _ creation: CreationStore) async {
    (self.project, projectError) = (project, nil)
    if creation.catalog.value == nil { await creation.loadCatalog() }
    switch await creation.projectSettings(project) {
    case .success(let settings):
      if self.project == project { applyProjectSettings(settings, creation) }
    case .failure(let error):
      projectError = "Could not read \(project.name)'s defaults: \(error.message)"
    }
  }
  private func applyProjectSettings(_ settings: ProjectSettings, _ creation: CreationStore) {
    let catalog = creation.catalog.value
    if let id = settings.agentId, catalog?.agents.contains(where: { $0.id == id }) == true {
      selectAgent(id, creation)
    }
    if settings.hostId == projectSandboxHostChoice() {
      isSandbox = true
    } else if let id = settings.hostId, catalog?.hosts.contains(where: { $0.hostId == id }) == true
    {
      isSandbox = false
      chooseHost(id, creation)
    }
    if let model = settings.model { selection.model = model }
    if let effort = settings.effort { selection.reasoningEffort = effort }
    scheduleReload(creation)
    guard !isSandbox else { return }
    if let workspace = settings.workspace, workspace.hasPrefix("/") {
      seededFolderHost = selection.hostId
      selectFolder(creation, workspace)
    }
    if settings.useWorktree == true {
      worktree = .new(
        branch: NewSessionAdapter.randomWorktreeBranch(), base: settings.baseBranch ?? "")
      applyWorktree()
    }
  }
  func fileInLabelProject(_ sessionID: String, list: SessionListStore) {
    guard let project, project.id == nil, filedSessionID != sessionID else { return }
    filedSessionID = sessionID
    Task { _ = await list.move(sessionID, to: project) }
  }
  var worktreeDefaults: WorktreeDefaults {
    WorktreeDefaults(
      alwaysUse: preferences.bool(forKey: GitPreferences.alwaysUseWorktreeKey),
      base: preferences.string(forKey: GitPreferences.defaultBaseBranchKey) ?? "")
  }
  func seedWorktree(_ creation: CreationStore) {
    guard !isSandbox, nested == nil else { return }
    let seeded = NewSessionAdapter.seededWorktree(
      worktree, folder: folder, isRepository: NewSessionAdapter.isRepository(creation.worktrees),
      defaults: worktreeDefaults, previous: worktreeSeed)
    worktreeSeed = seeded.seed
    guard seeded.choice != worktree else { return }
    worktree = seeded.choice
    applyWorktree()
  }
}
extension NewSessionForm {
  static let inheritMode = "inherit"
  static let mcpServicesKey = "omnigent:last-mcp-services"
  static let pendingAgentID = "omnigent.pending-custom-agent"
  func startingSelection(_ creation: CreationStore) -> OmnigentCoreFFI.CreationSelection {
    var selection = selection
    selection.smartRouting = smartRouting(creation.catalog.value) == .enabled
    if selection.approvalMode == nil, let agent = selectedAgent(creation) {
      selection.approvalMode = approvalChoices(agent)?.selectedID
    }
    return selection
  }
  func approvalChoices(_ agent: OmnigentCoreFFI.CreationAgent?) -> ApprovalModes? {
    guard var menu = NewSessionAdapter.approvalModes(agent, selected: selection.approvalMode)
    else { return nil }
    guard let agent, let parent = nested?.source?.configuration,
      let inherited = nestedInheritedApprovalMode(
        parent: parent, child: agent, sameHost: !isSandbox && parent.hostId == selection.hostId),
      let option = menu.options.first(where: { $0.id == inherited })
    else { return menu }
    menu.options.insert(
      ApprovalModeOption(
        id: Self.inheritMode, label: "Inherit from parent", detail: option.label,
        harnessLabel: option.harnessLabel, risk: option.risk), at: 0)
    menu.selectedID = selection.approvalMode ?? Self.inheritMode
    return menu
  }
  func heading(branded: String?) -> String? {
    nested != nil ? NestedComposer.heading : workflowHeading ?? project?.name ?? branded
  }
  func loadNested(_ creation: CreationStore) async {
    guard let sourceID = nested?.sourceID else { return }
    didDefaultToSandbox = true
    await creation.loadCatalog()
    if creation.catalog.value?.siblingSessions == false {
      nested?.phase = .unavailable
      return
    }
    switch await creation.nestedSource(sourceID) {
    case .success(let source):
      guard nested?.sourceID == sourceID else { return }
      nested?.phase = .ready(source)
      showNestedDraft(creation)
      snapToSource(creation)
      if let catalog = creation.catalog.value { applyDefaults(catalog) }
      await reloadChoices(creation, selection)
    case .failure: nested?.phase = .sourceUnavailable
    }
  }
  func resumeNested(_ sourceID: String, _ creation: CreationStore) async -> Bool {
    guard nested?.sourceID == sourceID, nested?.source != nil else { return false }
    showNestedDraft(creation)
    await creation.loadCatalog()
    if creation.catalog.value?.siblingSessions == false {
      nested?.phase = .unavailable
      return true
    }
    enforceNestedPolicy(creation)
    await reloadChoices(creation, selection)
    return true
  }
  func nestedChoices(_ creation: CreationStore) -> NestedHostChoices? {
    guard let nested, nested.source != nil, let catalog = creation.catalog.value else { return nil }
    return nestedHostChoices(catalog: catalog, sourceHostId: nested.sourceHostID)
  }
  func snapToSource(_ creation: CreationStore) {
    guard let nested, let source = nested.source, let hostID = nested.sourceHostID else { return }
    (isSandbox, hostWasChosen) = (false, true)
    if hostID != selection.hostId { selection.hostId = hostID }
    (folder, worktree, seededFolderHost) = ("", .none, hostID)
    applyWorktree()
    if source.workspace.hasPrefix("/") { selectFolder(creation, source.workspace) }
  }
  func enforceNestedPolicy(_ creation: CreationStore) {
    guard let choices = nestedChoices(creation),
      !(isSandbox ? choices.offersNewSandbox : choices.hostIds.contains(selection.hostId))
    else { return }
    snapToSource(creation)
    scheduleReload(creation)
  }
  func seedNestedFolder(_ creation: CreationStore, hostID: String) -> Bool {
    guard let nested else { return false }
    if hostID == nested.sourceHostID, let source = nested.source, source.workspace.hasPrefix("/") {
      seededFolderHost = hostID
      selectFolder(creation, source.workspace)
    }
    return true
  }
  func startNested(_ creation: CreationStore, text: String) {
    guard let nested, nested.source != nil else { return }
    rememberAgent()
    var selection = startingSelection(creation)
    selection.projectId = nil
    let title = name.trimmedText
    let source = NestedSource(
      sessionID: nested.sourceID, hostID: nested.sourceHostID, token: nested.token)
    if isSandbox {
      let target = sandbox.target(creation.catalog.value)
      Task {
        await creation.createNestedInSandbox(
          selection, target: target, beside: source, title: title, firstMessage: text)
      }
    } else {
      Task {
        await creation.createNested(selection, beside: source, title: title, firstMessage: text)
      }
    }
  }
  func nestedCreateFailed(_ creation: CreationStore) {
    nested?.token = CreationStore.newCreateToken()
    showNestedDraft(creation)
  }
  func showNestedDraft(_ creation: CreationStore) {
    if let nested, let source = nested.source {
      creation.openNestedDraft(key: nested.draftKey, source: source, token: nested.token)
    }
  }
  func nestedCreated(_ sessionID: String, _ creation: CreationStore) {
    if let nested { creation.nestedDraftCreated(key: nested.draftKey, sessionID: sessionID) }
  }
  var workflowHeading: String? {
    switch workflow?.launch {
    case .run(let target): "Run \u{201C}\(target.name)\u{201D}"
    case .plan(let target, _): "Plan \u{201C}\(target.name)\u{201D}"
    case nil: nil
    }
  }
  var workflowSubtitle: String? {
    switch workflow?.launch {
    case .run(let target): target.description
    case .plan: "Starts a session where the agent drafts this workflow\u{2019}s plan with you."
    case nil: nil
    }
  }
  var workflowPlaceholder: String? {
    if case .run = workflow?.launch {
      "Optional. Instructions to customize the workflow."
    } else {
      nil
    }
  }
  var sendsWorkflowWithoutText: Bool { if case .run = workflow?.launch { true } else { false } }
  func takeWorkflowLaunch(_ creation: CreationStore) -> String? {
    guard let launch = creation.workflowLaunch else { return nil }
    (creation.workflowLaunch, workflow) = (nil, NewSessionWorkflow(launch: launch))
    if case .plan(_, let prompt) = launch { return prompt }
    return nil
  }
  func workflowStart(text: String, selection: inout OmnigentCoreFFI.CreationSelection) -> (
    title: String, message: String
  ) {
    let typed = name.trimmedText
    switch workflow?.launch {
    case .run(let target):
      selection.workflowId = target.id
      return (
        typed,
        runSavedWorkflowPrompt(
          workflowId: target.id, workflowName: target.name, details: text,
          reviewPlanFirst: workflow?.reviewPlanFirst == true)
      )
    case .plan(let target, _):
      let title = typed.isEmpty ? "Plan workflow: \(target.name)" : typed
      guard !isSandbox else { return (title, text) }
      workflow?.plannerDraft = text
      return (title, "")
    case nil: return (typed, text)
    }
  }
  func workflowControls(
    clearDraft: @escaping @MainActor () -> Void, openWorkflow: (@MainActor (String) -> Void)?
  ) -> NewSessionWorkflowControls? {
    guard let launch = workflow?.launch else { return nil }
    var review: NativeValue<Bool>?
    if case .run = launch {
      review = NativeValue(
        get: { self.workflow?.reviewPlanFirst == true },
        set: { self.workflow?.reviewPlanFirst = $0 })
    }
    return NewSessionWorkflowControls(reviewPlanFirst: review) {
      self.workflow = nil
      clearDraft()
      openWorkflow?(launch.target.id)
    }
  }
  func planningStarted(
    _ sessionID: String, creation: CreationStore, workflows: WorkflowsStore?,
    openWorkflow: (@MainActor (String) -> Void)?
  ) -> Bool {
    guard case .plan(let target, _) = workflow?.launch, let workflows else { return false }
    if let draft = workflow?.plannerDraft { creation.leaveDraft(draft, inSession: sessionID) }
    Task {
      await workflows.setPlanningSession(target.id, sessionID: sessionID)
      openWorkflow?(target.id)
    }
    return true
  }
  func loadMcpServices(_ creation: CreationStore) async {
    if !didReadMcpServices {
      (didReadMcpServices, mcpServices) = (
        true, preferences.stringArray(forKey: Self.mcpServicesKey) ?? []
      )
    }
    await creation.loadMcpServices()
  }
  func toggleMcpService(_ id: String, enabled: Bool) {
    if enabled {
      if !mcpServices.contains(id) { mcpServices.append(id) }
    } else {
      mcpServices.removeAll { $0 == id }
    }
    preferences.set(mcpServices, forKey: Self.mcpServicesKey)
  }
  func mcpLaunchServices(_ creation: CreationStore) -> [String] {
    guard creation.catalog.value?.mcpRegistry == true else { return [] }
    return launchMcpServices(
      selected: mcpServices, offered: creation.mcpServices.value?.map(\.id) ?? [])
  }
  func mcpProblem(_ creation: CreationStore) -> String? {
    guard creation.catalog.value?.mcpRegistry == true else { return nil }
    return launchMcpProblem(
      selected: mcpServices, registryLoading: creation.mcpServices.isPending,
      registryFailed: creation.mcpServices.error != nil)
  }
  func mcpChip(_ creation: CreationStore) -> McpLaunchServices? {
    guard creation.catalog.value?.mcpRegistry == true, nested == nil else { return nil }
    let selected = Set(mcpServices)
    let services = (creation.mcpServices.value ?? []).map {
      McpLaunchServices.Service(
        id: $0.id, title: $0.title.isEmpty ? $0.id : $0.title, description: $0.description,
        connection: $0.connected ? .connected : $0.acceptsToken ? .needsToken : .needsSignIn,
        isSelected: selected.contains($0.id))
    }
    let phase: McpLaunchServices.Phase = creation.mcpServices.project(
      loading: .loading, failed: { .failed($0.message) }, loaded: { _ in .loaded })
    return McpLaunchServices(
      phase: phase, services: services,
      selectedCount: phase == .loaded ? services.count(where: \.isSelected) : mcpServices.count)
  }
  func skillsRequest(_ creation: CreationStore) -> LaunchSkillsRequest {
    if isSandbox {
      return LaunchSkillsRequest(
        unavailable: "Host skills will be available after the sandbox starts.")
    }
    if startsPendingAgent {
      return LaunchSkillsRequest(unavailable: "Skills will be available after this session starts.")
    }
    guard let host = selectedHost(creation) else {
      return LaunchSkillsRequest(unavailable: "Choose a host to discover skills.")
    }
    if host.status != "online" {
      return LaunchSkillsRequest(unavailable: "Skills unavailable while the host is offline.")
    }
    if !selection.workspace.hasPrefix("/") {
      return LaunchSkillsRequest(unavailable: "Choose a working directory to discover skills.")
    }
    guard let harness = setupHarness(creation) else {
      return LaunchSkillsRequest(unavailable: "Choose a harness to discover host skills.")
    }
    return LaunchSkillsRequest(
      target: LaunchCompletionsStore.Target(
        hostID: host.hostId, harness: harness, agentID: selection.agentId,
        folder: selection.workspace))
  }
  func mentionTarget(_ creation: CreationStore) -> LaunchCompletionsStore.Target? {
    guard let target = skillsRequest(creation).target, let harness = target.harness,
      harness.hasSuffix("-native") || harness.hasPrefix("native-")
    else { return nil }
    return target
  }
  var startsPendingAgent: Bool { pendingAgent != nil && selection.agentId == Self.pendingAgentID }
  func adoptPendingAgent(_ draft: OmnigentCoreFFI.AgentDraft) {
    (pendingAgent, isSandbox) = (draft, false)
    resetAgent(Self.pendingAgentID, in: &selection)
  }
  var pendingChoice: OmnigentUIComponents.HarnessChoice? {
    guard let pendingAgent, !isSandbox else { return nil }
    return OmnigentUIComponents.HarnessChoice(
      id: Self.pendingAgentID, name: pendingAgent.name, harness: pendingAgent.harness,
      builtin: false)
  }
  var pendingCreationAgent: OmnigentCoreFFI.CreationAgent? {
    guard let pendingAgent, selection.agentId == Self.pendingAgentID else { return nil }
    return OmnigentCoreFFI.CreationAgent(
      id: Self.pendingAgentID, name: pendingAgent.name, harness: pendingAgent.harness,
      description: pendingAgent.description.isEmpty ? nil : pendingAgent.description,
      harnessId: pendingAgent.harness, harnessLabel: pendingAgent.harness, supportsCreation: true,
      supportsModelPreview: false, builtin: false, mine: true, changedAt: nil,
      pickerSection: .custom, isPrimaryHarness: false, pickerRank: 0)
  }
  func pendingAgentProblem(_ creation: CreationStore) -> String? {
    if selectedHost(creation)?.isAvailable != true {
      return "Connect this host before starting a session."
    }
    return selection.workspace.isEmpty ? "Choose the folder the session works in." : nil
  }
}
final class NestedComposerDrafts {
  private var forms: [String: NewSessionForm] = [:]
  private var files: [String: [PendingAttachment]] = [:]
  private var outside: [PendingAttachment] = []
  private var shown: String?
  func form(for sourceID: String) -> NewSessionForm {
    if let kept = forms[sourceID] { return kept }
    let form = NewSessionForm()
    forms[sourceID] = form
    return form
  }
  func arrive(_ sourceID: String, creation: CreationStore) {
    if let shown, shown != sourceID {
      keep(shown, creation)
    } else if shown == nil {
      outside += creation.takeAttachments()
    }
    creation.restoreAttachments(files.removeValue(forKey: sourceID) ?? [])
    shown = sourceID
  }
  func leave(_ sourceID: String?, creation: CreationStore?) {
    guard let sourceID, let creation, shown == sourceID else { return }
    keep(sourceID, creation)
    creation.restoreAttachments(outside)
    (outside, shown) = ([], nil)
  }
  private func keep(_ sourceID: String, _ creation: CreationStore) {
    let mine = creation.takeAttachments()
    if forms[sourceID] != nil, !mine.isEmpty { files[sourceID] = mine }
  }
  func discard(_ sourceID: String) { (forms[sourceID], files[sourceID]) = (nil, nil) }
}
@MainActor @Observable
final class NestPickerFlow: Identifiable {
  typealias Search = @MainActor (String, String?) async throws(CoreError) -> SessionSearchPage
  let session: OmnigentUIComponents.SessionSummary
  var query = "" { didSet { if query != oldValue { schedule() } } }
  private(set) var results = NestSearchResults()
  @ObservationIgnored private var cursor: String?
  @ObservationIgnored private var pending: Task<Void, Never>?
  @ObservationIgnored private var reading: Task<Void, Never>?
  @ObservationIgnored private let search: Search
  @ObservationIgnored private let isOwned: @MainActor (OmnigentCoreFFI.SessionSummary) -> Bool
  @ObservationIgnored private let debounce: Duration
  nonisolated var id: String { session.id }
  init(
    session: OmnigentUIComponents.SessionSummary, debounce: Duration = .milliseconds(300),
    search: @escaping Search, isOwned: @escaping @MainActor (OmnigentCoreFFI.SessionSummary) -> Bool
  ) {
    (self.session, self.debounce, self.search, self.isOwned) = (session, debounce, search, isOwned)
  }
  func more() {
    guard !results.isSearching, results.hasMore || results.failed, !results.query.isEmpty
    else { return }
    read(results.query)
  }
  func close() {
    pending?.cancel()
    reading?.cancel()
  }
  private func schedule() {
    pending?.cancel()
    let text = query.trimmingCharacters(in: .whitespaces)
    guard text != results.query else { return }
    let debounce = debounce
    pending = Task { [weak self] in
      if (try? await Task.sleep(for: debounce)) != nil, !Task.isCancelled {
        guard let self else { return }
        reading?.cancel()
        (cursor, results) = (nil, NestSearchResults(query: text))
        if !text.isEmpty { read(text) }
      }
    }
  }
  private func read(_ text: String) {
    let after = cursor
    (results.isSearching, results.failed) = (true, false)
    reading = Task { [weak self] in
      guard let self else { return }
      let outcome: Result<SessionSearchPage, CoreError>
      do throws(CoreError) { outcome = .success(try await search(text, after)) } catch {
        outcome = .failure(error)
      }
      guard !Task.isCancelled, results.query == text else { return }
      results.isSearching = false
      switch outcome {
      case .success(let page):
        results.found += page.sessions.filter(isOwned).map(OmnigentUIComponents.SessionSummary.init)
        (cursor, results.hasMore) = (page.nextCursor, page.nextCursor != nil)
      case .failure: results.failed = true
      }
    }
  }
}
