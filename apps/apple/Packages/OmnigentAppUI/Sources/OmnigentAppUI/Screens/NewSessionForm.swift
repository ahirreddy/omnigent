import Foundation
import Observation
import OmnigentCoreFFI
import OmnigentStores
import OmnigentUIComponents
import UniformTypeIdentifiers

@Observable
final class NewSessionForm {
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

  func chooseHost(_ hostID: String, _ creation: CreationStore) {
    hostWasChosen = true
    if hostID != selection.hostId {
      forgetFolder()
      Task { await creation.folderChanged(hostID: hostID, path: "") }
    }
    selection.hostId = hostID
    if let catalog = creation.catalog.value { applyDefaults(catalog) }
    let selection = selection
    Task { await reloadChoices(creation, selection) }
  }

  func chooseHostRow(_ rowID: String, _ creation: CreationStore) {
    if let provider = NewSessionAdapter.sandboxProvider(hostID: rowID) {
      if sandbox.provider != provider { sandbox.profile = nil }
      sandbox.provider = provider
      isSandbox = true
      let selection = selection
      Task { await reloadChoices(creation, selection) }
    } else {
      isSandbox = false
      chooseHost(rowID, creation)
    }
  }

  func change(
    _ creation: CreationStore, _ edit: (inout OmnigentCoreFFI.CreationSelection) -> Void
  ) {
    edit(&selection)
    let selection = selection
    Task { await reloadChoices(creation, selection) }
  }

  func selectAgent(_ agentID: String, _ creation: CreationStore) {
    agentWasChosen = true
    change(creation) { resetAgent(agentID, in: &$0) }
  }

  func resetAgent(_ agentID: String, in selection: inout OmnigentCoreFFI.CreationSelection) {
    selection.agentId = agentID
    selection.model = nil
    selection.reasoningEffort = nil
    selection.approvalMode = nil
    selection.planMode = false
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
    folder = path
    worktree = .none
    applyWorktree()
    let hostID = selection.hostId
    Task { await creation.folderChanged(hostID: hostID, path: path) }
  }

  private func forgetFolder() {
    folder = ""
    worktree = .none
    seededFolderHost = nil
    applyWorktree()
  }

  func applyWorktree() {
    let resolved = NewSessionAdapter.git(worktree, folder: folder)
    selection.git = resolved.git
    selection.workspace = resolved.workspace
  }

  func start(_ creation: CreationStore, text: String) {
    if nested != nil {
      startNested(creation, text: text)
      return
    }
    rememberChoices()
    var selection = startingSelection(creation)
    // A first-class project files the session at creation; a label-only one is moved after.
    selection.projectId = project?.id
    selection.mcpRegistryServices = mcpLaunchServices(creation)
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
    return creationReadinessWarning(catalog: catalog, agentId: agentID, hostId: hostID)
      .map { ($0, agent.name) }
  }

  func needsHost(_ creation: CreationStore) -> Bool {
    guard !isSandbox, let catalog = creation.catalog.value else { return false }
    return !catalog.managedSandboxes && !catalog.hosts.contains(where: \.isAvailable)
  }

  func waitForHost(_ creation: CreationStore) async {
    guard needsHost(creation) else { return }
    while needsHost(creation) {
      // Cancelled: the screen left, or a host connected.
      guard (try? await Task.sleep(for: hostCheckInterval)) != nil else { return }
      await creation.refreshCatalog()
    }
    if let catalog = creation.catalog.value {
      applyDefaults(catalog)
      await reloadChoices(creation, selection)
    }
  }

  func setupHarness(_ creation: CreationStore) -> String? {
    guard let agent = selectedAgent(creation) else { return nil }
    return agent.harness ?? (agent.harnessId.isEmpty ? nil : agent.harnessId)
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
      // A nested agent's worktree branches from the source checkout's branch.
      defaultBaseBranch: nested?.source?.configuration?.gitBranch ?? worktreeDefaults.base)
    options.needsHost = needsHost(creation)
    // A nested agent is filed in its source's project, so it offers none.
    options.project = nested == nil ? project?.name : nil
    options.projects = nested == nil ? projects.map(\.name) : []
    options.name = name
    options.mcpServices = mcpChip(creation)
    return options
  }

  private func defaultAgent(_ catalog: OmnigentCoreFFI.CreationCatalog) -> String {
    let ordered = NewSessionAdapter.agents(catalog, hostID: selection.hostId).choices
    let ready = ordered.filter { $0.unavailableReason == nil }.map(\.id)
    let remembered = rememberedAgent(catalog)
    let configured = catalog.agents.first { $0.name == catalog.defaultAgentName }?.id
    if let remembered, ready.contains(remembered) { return remembered }
    if let configured, ready.contains(configured) { return configured }
    return ready.first ?? remembered
      ?? (ordered.contains { $0.id == selection.agentId } ? selection.agentId : ordered.first?.id)
      ?? ""
  }

  // MARK: Defaults & Sandboxes

  func rememberedHost(_ catalog: OmnigentCoreFFI.CreationCatalog) -> String? {
    preferences.string(forKey: DefaultsKey.host).flatMap { id in
      catalog.hosts.contains { $0.hostId == id && $0.isAvailable } ? id : nil
    }
  }

  func rememberedAgent(_ catalog: OmnigentCoreFFI.CreationCatalog) -> String? {
    preferences.string(forKey: DefaultsKey.agent).flatMap { id in
      catalog.agents.contains { $0.id == id } ? id : nil
    }
  }

  func defaultToSandbox(_ catalog: OmnigentCoreFFI.CreationCatalog) {
    guard !didDefaultToSandbox else { return }
    didDefaultToSandbox = true
    let offered = sandboxProviderOptions(catalog: catalog)
    guard !hostWasChosen, !isSandbox, !startsPendingAgent, !offered.isEmpty,
      rememberedHost(catalog) == nil
    else { return }
    let last = preferences.string(forKey: DefaultsKey.sandboxProvider)
    guard last != nil || !catalog.hosts.contains(where: \.isAvailable) else { return }
    sandbox.provider = (offered.first { ($0.provider ?? "") == last } ?? offered[0]).provider
    isSandbox = true
  }

  func reloadChoices(
    _ creation: CreationStore, _ selection: OmnigentCoreFFI.CreationSelection
  ) async {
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
    let last = preferences.string(forKey: DefaultsKey.sandboxProfile)
    let serverDefault = sandboxes.profiles[provider]?.value?.defaultProfileId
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

  func rememberChoices() {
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

  static func recentFolder(hostID: String, sessions: [OmnigentCoreFFI.SessionSummary]) -> String? {
    sessions
      .filter { $0.configuration?.hostId == hostID && $0.workspace.hasPrefix("/") }
      // The id settles a tie, so the choice doesn't depend on the order of the list.
      .max { ($0.updatedAt, $0.id) < ($1.updatedAt, $1.id) }?.workspace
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
    if let recent = Self.recentFolder(hostID: hostID, sessions: sessions) {
      seededFolderHost = hostID
      selectFolder(creation, recent)
      return
    }
    // The home listing's own path. Offline hosts retry once they come online.
    if case .success(let home) = await creation.directory(hostID: hostID, path: nil),
      let path = home.path, folder.isEmpty, selection.hostId == hostID
    {
      seededFolderHost = hostID
      selectFolder(creation, path)
    }
  }

  // MARK: Composer & Project & Worktree

  func composerState(
    _ creation: CreationStore, connection: ConnectionStore,
    launch: LaunchCompletionsStore? = nil, submitWithCommandReturn: Bool = false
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
    var configuration = ComposerConfiguration(
      harness: agent?.harness, agentName: agent?.name,
      harnessChoices: PickerVisibility.shown(
        agents?.choices ?? [], name: \.name, id: \.id, selectedID: selection.agentId,
        hidden: PickerVisibility.hidden()) + (pendingChoice.map { [$0] } ?? []),
      selectedAgentId: selection.agentId,
      modelOptions: startsPendingAgent
        ? [] : NewSessionAdapter.models(creation.models.value ?? []),
      selectedModelId: selection.model, selectedEffort: selection.reasoningEffort)
    configuration.agentGroups = agents?.groups ?? [:]
    configuration.smartRouting = smartRouting(catalog)
    if pendingChoice != nil { configuration.agentGroups[Self.pendingAgentID] = .custom }
    var state = ComposerViewState(
      availability: availability(creation), delivery: delivery(creation.phase),
      attachments: attachmentChips(creation), acceptsAttachments: !isSandbox,
      configuration: configuration, placeholder: placeholder,
      hosts: ComposerHosts(hosts: hostRows(creation), selectedID: hostID),
      approvalModes: approvalChoices(agent), purpose: .start,
      context: context(creation, connection: connection))
    state.submitWithCommandReturn = submitWithCommandReturn
    state.sendsWithoutText = sendsWorkflowWithoutText
    applyCompletions(launch, to: &state)
    return state
  }

  private var placeholder: String {
    if nested != nil { return NestedComposer.placeholder }
    return workflowPlaceholder
      ?? project.map { "Start a new session in \($0.name)" }
      ?? "Describe a task to start a new session\u{2026}"
  }

  private func hostRows(_ creation: CreationStore) -> [ComposerHost] {
    guard let choices = nestedChoices(creation) else {
      return NewSessionAdapter.hosts(creation.catalog.value).filter {
        NewSessionAdapter.sandboxProvider(hostID: $0.id) != nil || offersMachine($0.id)
      }
    }
    return NewSessionAdapter.nestedHosts(creation.catalog.value, choices: choices)
  }

  private func hostProblem(_ catalog: OmnigentCoreFFI.CreationCatalog) -> String? {
    nested.map {
      nestedUnavailableReason(
        catalog: catalog, agentId: selection.agentId, hostId: selection.hostId,
        sourceHostId: $0.sourceHostID)
    }
      ?? creationUnavailableReason(
        catalog: catalog, agentId: selection.agentId, hostId: selection.hostId)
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
        },
      unavailableReason: isSandbox || startsPendingAgent ? nil : catalog.flatMap(hostProblem))
  }

  private func availability(_ creation: CreationStore) -> ComposerAvailability {
    switch creation.catalog {
    case .idle, .loading: return .unavailable(reason: "Loading hosts and agents\u{2026}")
    case .failed(let error): return .unavailable(reason: error.message)
    case .loaded:
      // Chosen MCP services wait for the registry, as the web's launch does.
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
    self.project = project
    projectError = nil
    if creation.catalog.value == nil { await creation.loadCatalog() }
    switch await creation.projectSettings(project) {
    case .success(let settings):
      if self.project == project { apply(settings, creation) }
    case .failure(let error):
      projectError = "Could not read \(project.name)'s defaults: \(error.message)"
    }
  }

  func fileInLabelProject(_ sessionID: String, list: SessionListStore) {
    guard let project, project.id == nil, filedSessionID != sessionID else { return }
    filedSessionID = sessionID
    Task { _ = await list.move(sessionID, to: project) }
  }

  private func apply(_ settings: ProjectSettings, _ creation: CreationStore) {
    let catalog = creation.catalog.value
    if let agentID = settings.agentId, catalog?.agents.contains(where: { $0.id == agentID }) == true
    {
      selectAgent(agentID, creation)
    }
    if settings.hostId == projectSandboxHostChoice() {
      isSandbox = true
    } else if let hostID = settings.hostId,
      catalog?.hosts.contains(where: { $0.hostId == hostID }) == true
    {
      isSandbox = false
      chooseHost(hostID, creation)
    }
    change(creation) {
      if let model = settings.model { $0.model = model }
      if let effort = settings.effort { $0.reasoningEffort = effort }
    }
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
