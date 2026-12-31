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
    case ready(CoreSession)
  }
  static let heading = "Add nested agent"
  static let placeholder = "What should this agent work on?"
  let sourceID: String
  var phase = Phase.loading
  var token = CreationStore.newCreateToken()
  let draftKey = "nested-draft-\(UUID().uuidString.lowercased())"
  var source: CoreSession? { if case .ready(let source) = phase { source } else { nil } }
  var sourceHostID: String? { source?.configuration?.hostId }
  var notice: String {
    phase == .unavailable
      ? "Nested agents are not available on this server."
      : phase == .sourceUnavailable
        ? "Source session is unavailable." : "Loading source session\u{2026}"
  }
  var subtitle: String? {
    source.map {
      let title = $0.title.trimmedText
      return
        "A new conversation alongside \(title.isEmpty || title == "Untitled session" ? "Untitled" : title)"
    }
  }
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
  var limitsMachines = false
  var allowedMachineIDs: Set<String> = []
  @ObservationIgnored var hostCheckInterval = Duration.seconds(2)
  @ObservationIgnored var lastSubmittedToken: UInt64?
  @ObservationIgnored private var reloadTask: Task<Void, Never>?
  @ObservationIgnored private var folderTask: Task<Void, Never>?
  enum DefaultsKey {
    static let host = "omnigent:new-session:last-host"
    static let agent = "omnigent:new-session:last-agent"
    static let sandboxProvider = "omnigent:new-session:last-sandbox-provider"
    static let sandboxProfile = "omnigent:new-session:last-sandbox-profile"
  }
  func offersMachine(_ hostID: String) -> Bool {
    !limitsMachines || allowedMachineIDs.contains(hostID)
  }
  func selectedAgent(_ creation: CreationStore?) -> CoreAgent? {
    pendingCreationAgent ?? creation?.catalog.value?.agents.first { $0.id == selection.agentId }
  }
  func selectedHost(_ creation: CreationStore) -> OmnigentCoreFFI.CreationHost? {
    creation.catalog.value?.hosts.first { $0.hostId == selection.hostId }
  }
  func load(_ creation: CreationStore) async {
    if creation.catalog.value == nil { await creation.loadCatalog() }
    guard let catalog = creation.catalog.value else { return }
    applyDefaults(catalog)
    async let choices: Void = reloadChoices(creation, selection)
    async let mcp: Void = loadMcpServices(creation)
    _ = await (choices, mcp)
  }
  static func prewarm(_ creation: CreationStore) async {
    if creation.catalog == .idle { await creation.loadCatalog() }
    guard let catalog = creation.catalog.value else { return }
    let form = NewSessionForm()
    form.applyDefaults(catalog)
    let sandboxChoice: NewSandboxChoice? =
      form.isSandbox
      ? NewSandboxChoice(
        provider: form.sandbox.option(catalog)?.provider ?? catalog.defaultSandboxProvider)
      : nil
    let hostID =
      form.isSandbox
      ? NewSessionAdapter.sandboxHostID(sandboxChoice?.provider)
      : form.selection.hostId
    let agentIDs = Self.prewarmAgentIDs(
      catalog: catalog, hostID: hostID, primary: form.selection.agentId)
    let targetHost = form.selection.hostId
    let workspacesTask: Task<Void, Never>? =
      !form.isSandbox && !targetHost.isEmpty
      ? Task { await creation.prewarmWorkspaces(hostID: targetHost) } : nil
    let modelsTask: Task<Void, Never>? =
      !agentIDs.isEmpty
      ? Task {
        await creation.prewarmModels(
          agentIDs: agentIDs, hostID: targetHost, sandbox: sandboxChoice)
      } : nil
    let mcpTask: Task<Void, Never>? =
      creation.mcpServices == .idle ? Task { await creation.loadMcpServices() } : nil
    await workspacesTask?.value
    await modelsTask?.value
    await mcpTask?.value
  }
  private static func prewarmAgentIDs(
    catalog: CoreCatalog, hostID: String, primary: String
  ) -> [String] {
    let agents = NewSessionAdapter.agents(catalog, hostID: hostID)
    var ordered: [String] = []
    if !primary.isEmpty { ordered.append(primary) }
    for choice in agents.choices where choice.unavailableReason == nil
      && agents.groups[choice.id] == .harness && !ordered.contains(choice.id)
    {
      ordered.append(choice.id)
    }
    return Array(ordered.prefix(6))
  }
  private func prewarmAlternativeHarnesses(_ creation: CreationStore) {
    guard let catalog = creation.catalog.value else { return }
    let sandboxChoice: NewSandboxChoice? =
      isSandbox
      ? NewSandboxChoice(
        provider: sandbox.option(catalog)?.provider ?? catalog.defaultSandboxProvider)
      : nil
    let hostID =
      isSandbox
      ? NewSessionAdapter.sandboxHostID(sandboxChoice?.provider)
      : selection.hostId
    let others = Self.prewarmAgentIDs(catalog: catalog, hostID: hostID, primary: selection.agentId)
      .filter { $0 != selection.agentId }
    guard !others.isEmpty else { return }
    let targetHost = selection.hostId
    Task(priority: .utility) { @MainActor in
      await creation.prewarmModels(agentIDs: others, hostID: targetHost, sandbox: sandboxChoice)
    }
  }
  func applyDefaults(_ catalog: CoreCatalog) {
    let hosts = catalog.hosts.filter { offersMachine($0.hostId) }
    let rememberedHost = preferences.string(forKey: DefaultsKey.host).flatMap { id in
      hosts.contains { $0.hostId == id && $0.isAvailable } ? id : nil
    }
    if !didDefaultToSandbox {
      didDefaultToSandbox = true
      let offered = NewSessionAdapter.sandboxOptions(catalog)
      let last = preferences.string(forKey: DefaultsKey.sandboxProvider)
      if !hostWasChosen, !isSandbox, !startsPendingAgent, !offered.isEmpty, rememberedHost == nil,
        last != nil || !hosts.contains(where: \.isAvailable)
      {
        sandbox.provider = (offered.first { ($0.provider ?? "") == last } ?? offered[0]).provider
        isSandbox = true
      }
    }
    if !hostWasChosen, !hosts.contains(where: { $0.hostId == selection.hostId && $0.isAvailable }) {
      let fallback = hosts.first(where: \.isAvailable) ?? hosts.first
      let next = rememberedHost ?? fallback?.hostId ?? selection.hostId
      if !selection.hostId.isEmpty, next != selection.hostId { forgetFolder() }
      selection.hostId = next
    }
    guard !agentWasChosen, !startsPendingAgent else { return }
    let pickerHostID =
      isSandbox
      ? NewSessionAdapter.sandboxHostID(sandbox.option(catalog)?.provider) : selection.hostId
    let ordered = NewSessionAdapter.agents(catalog, hostID: pickerHostID).choices
    let ready = ordered.filter { $0.unavailableReason == nil }.map(\.id)
    let remembered = preferences.string(forKey: DefaultsKey.agent).flatMap { id in
      catalog.agents.contains { $0.id == id } ? id : nil
    }
    let configured = catalog.agents.first { $0.name == catalog.defaultAgentName }?.id
    let readyRemembered = remembered.flatMap { ready.contains($0) ? $0 : nil }
    let readyConfigured = configured.flatMap { ready.contains($0) ? $0 : nil }
    let fallback =
      ordered.contains { $0.id == selection.agentId } ? selection.agentId : ordered.first?.id
    let agent = readyRemembered ?? readyConfigured ?? ready.first ?? remembered ?? fallback ?? ""
    if agent != selection.agentId { resetAgent(agent, in: &selection) }
  }
  func scheduleReload(_ creation: CreationStore, force: Bool = false) {
    reloadTask?.cancel()
    let selection = selection
    reloadTask = Task { await reloadChoices(creation, selection, force: force) }
  }
  func chooseHost(_ hostID: String, _ creation: CreationStore) {
    hostWasChosen = true
    if hostID != selection.hostId {
      (selection.model, selection.reasoningEffort) = (nil, nil)
      forgetFolder()
      folderTask?.cancel()
      folderTask = Task { await creation.folderChanged(hostID: hostID, path: "") }
    }
    selection.hostId = hostID
    if let catalog = creation.catalog.value { applyDefaults(catalog) }
    scheduleReload(creation)
  }
  func chooseHostRow(_ rowID: String, _ creation: CreationStore) {
    if let provider = NewSessionAdapter.sandboxProvider(hostID: rowID) {
      hostWasChosen = true
      selection.planMode = false
      if !isSandbox || sandbox.provider != provider {
        (selection.model, selection.reasoningEffort) = (nil, nil)
      }
      if sandbox.provider != provider { sandbox.profile = nil }
      (sandbox.provider, isSandbox) = (provider, true)
      if let catalog = creation.catalog.value { applyDefaults(catalog) }
      scheduleReload(creation)
    } else {
      if isSandbox { (selection.model, selection.reasoningEffort) = (nil, nil) }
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
    (selection.agentId, selection.model, selection.reasoningEffort) = (agentID, nil, nil)
    (selection.approvalMode, selection.planMode, selection.smartRouting) = (nil, false, false)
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
    folderTask?.cancel()
    folderTask = Task { await creation.folderChanged(hostID: hostID, path: path) }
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
    guard let token = creation.claimSubmission() else { return }
    lastSubmittedToken = token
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
    var selection = startingSelection(creation)
    selection.projectId = project?.id
    selection.mcpRegistryServices = mcpLaunchServices(creation)
    let (title, message) = (name.trimmedText, text)
    let target = isSandbox ? sandbox.target(creation.catalog.value) : nil
    Task {
      if let target {
        await creation.createInSandbox(
          selection, target: target, title: title, firstMessage: message)
      } else if let draft = pendingAgent, selection.agentId == Self.pendingAgentID {
        await creation.create(agent: draft, selection, title: title, firstMessage: message)
      } else {
        await creation.create(selection, title: title, firstMessage: message)
      }
    }
  }
  func harnessNotice(_ creation: CreationStore) -> (text: String, name: String)? {
    guard !isSandbox, !startsPendingAgent, let catalog = creation.catalog.value,
      let agent = selectedAgent(creation), let host = selectedHost(creation),
      host.status == "online", host.sandboxProvider == nil
    else { return nil }
    let (agentID, hostID) = (selection.agentId, selection.hostId)
    let sliced = NewSessionAdapter.sliced(catalog, agentID: agentID, hostID: hostID)
    if creationUnavailableReason(catalog: sliced, agentId: agentID, hostId: hostID) != nil {
      return ("\(agent.name) isn't ready on \(host.name).", agent.name)
    }
    return creationReadinessWarning(catalog: sliced, agentId: agentID, hostId: hostID).map {
      ($0, agent.name)
    }
  }
  func needsHost(_ creation: CreationStore) -> Bool {
    guard !isSandbox, let catalog = creation.catalog.value else { return false }
    return !catalog.managedSandboxes
      && !catalog.hosts.contains { $0.isAvailable && offersMachine($0.hostId) }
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
  func planToggle(_ creation: CreationStore) -> VoidAction? {
    guard !isSandbox, let agent = selectedAgent(creation), let catalog = creation.catalog.value
    else { return nil }
    if creationApprovalModeMenu(agent: agent)?.options.contains(where: { $0.value == "plan" })
      == true
    {
      return { [self] in selection.approvalMode = selection.approvalMode == "plan" ? nil : "plan" }
    }
    guard creationStartsInPlanMode(
      catalog: NewSessionAdapter.sliced(catalog, agentID: agent.id, hostID: ""),
      agentId: agent.id)
    else { return nil }
    return { [self] in selection.planMode.toggle() }
  }
  var isPlanOn: Bool { selection.approvalMode == "plan" || selection.planMode }
  func attachmentChips(_ creation: CreationStore) -> [OmnigentUIComponents.DraftAttachment] {
    guard !isSandbox else { return [] }
    return creation.attachments.map {
      OmnigentUIComponents.DraftAttachment(
        id: $0.id.uuidString, title: $0.filename,
        kind: UTType(mimeType: $0.mediaType ?? "")?.conforms(to: .image) == true ? .image : .file,
        byteCount: Int64($0.data.count),
        state: creation.attachmentStatus($0.id).map(ComposerAdapter.attachmentState) ?? .ready)
    }
  }
  func stage(_ inputs: [ComposerAttachmentInput], in creation: CreationStore) {
    guard !isSandbox else { return }
    for input in inputs {
      do {
        let file = try input.contents()
        let added = creation.stageAttachment(
          PendingAttachment(filename: file.name, mediaType: file.mediaType, data: file.data))
        if !added {
          attachmentError =
            "Attachments are limited to \(CreationStore.maxAttachmentCount) files and 50 MB total."
        }
      } catch {
        attachmentError = "Could not read \(input.suggestedName): \(error.localizedDescription)"
      }
    }
  }
  func options(_ creation: CreationStore, projects: [ProjectSummary] = []) -> NewSessionOptions {
    let notice = harnessNotice(creation)
    let catalog = creation.catalog.value
    var options = NewSessionOptions(
      folder: folder.isEmpty ? nil : folder,
      recentFolders: (creation.workspaces.value ?? []).map(\.path), isSandbox: isSandbox,
      repositories: isSandbox
        ? sandbox.repositoriesState(catalog, sandboxes: sandboxes) : SandboxRepositoriesState(),
      profiles: isSandbox ? sandbox.profilesState(catalog, sandboxes: sandboxes) : nil,
      offersWorktrees: !(creation.worktrees.value ?? []).isEmpty,
      worktrees: NewSessionAdapter.worktrees(creation.worktrees.value ?? []), worktree: worktree,
      harnessNotice: notice?.text, setUpName: notice?.name, isPlanMode: isPlanOn,
      defaultBaseBranch: nested?.source?.configuration?.gitBranch ?? worktreeDefaults.base)
    (options.needsHost, options.name) = (needsHost(creation), name)
    options.mcpServices = mcpChip(creation)
    options.project = nested == nil ? project?.name : nil
    options.projects = nested == nil ? projects.map(\.name) : []
    return options
  }
  func reloadChoices(
    _ creation: CreationStore, _ selection: OmnigentCoreFFI.CreationSelection, force: Bool = false
  ) async {
    if isSandbox {
      let catalog = creation.catalog.value
      await creation.selectionChanged(
        selection,
        sandbox: NewSandboxChoice(
          provider: sandbox.option(catalog)?.provider ?? catalog?.defaultSandboxProvider),
        force: force)
    } else {
      await creation.selectionChanged(selection, force: force)
    }
    prewarmAlternativeHarnesses(creation)
  }
  func defaultSandboxProfile(_ catalog: CoreCatalog?) async {
    guard isSandbox, sandbox.profile == nil, let sandboxes,
      let provider = sandbox.profileProvider(catalog),
      let offered = sandbox.profilesState(catalog, sandboxes: sandboxes)?.profiles
    else { return }
    let (last, serverDefault) = (
      preferences.string(forKey: DefaultsKey.sandboxProfile),
      sandboxes.profiles[provider]?.value?.defaultProfileId
    )
    let candidates = [last, serverDefault].compactMap(\.self)
    var uniqueMissing: [String] = []
    for id in candidates
    where !offered.contains(where: { $0.id == id }) && !uniqueMissing.contains(id) {
      uniqueMissing.append(id)
    }
    if !uniqueMissing.isEmpty {
      let checks = uniqueMissing.map { id in
        Task { @MainActor in await sandboxes.checkProfile(provider, id: id) }
      }
      for task in checks { await task.value }
    }
    guard !Task.isCancelled, isSandbox, sandbox.profile == nil,
      sandbox.profileProvider(catalog) == provider
    else { return }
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
    await reloadChoices(creation, selection, force: true)
  }
  func rememberAgent() {
    if !selection.agentId.isEmpty, selection.agentId != Self.pendingAgentID {
      preferences.set(selection.agentId, forKey: DefaultsKey.agent)
    }
  }
  func folderSeedTrigger(_ creation: CreationStore, list: ListStore) -> String {
    let isOnline = creation.catalog.value?.hosts.contains {
      $0.hostId == selection.hostId && $0.isAvailable
    }
    return
      "\(selection.hostId)/\(isOnline == true)/\(isSandbox)/\(list.isLoaded || list.lastError != nil)"
  }
  func seedFolder(_ creation: CreationStore, list: ListStore) async {
    let hostID = selection.hostId
    guard !isSandbox, folder.isEmpty, !hostID.isEmpty, seededFolderHost != hostID,
      selectedHost(creation)?.isAvailable == true,
      list.isLoaded || list.lastError != nil
    else { return }
    if seedNestedFolder(creation, hostID: hostID) { return }
    if let recent = list.sessionsByID.values.lazy.filter({
      !$0.isArchived && $0.configuration?.hostId == hostID && $0.workspace.hasPrefix("/")
    }).max(by: { ($0.updatedAt, $0.id) < ($1.updatedAt, $1.id) })?.workspace {
      seededFolderHost = hostID
      selectFolder(creation, recent)
      return
    }
    if case .success(let path?) = await creation.probeDirectory(hostID: hostID, path: nil),
      !Task.isCancelled, !isSandbox, folder.isEmpty, selection.hostId == hostID
    {
      seededFolderHost = hostID
      selectFolder(creation, path)
    }
  }
  func composerState(
    _ creation: CreationStore, connection: ConnectionStore, launch: LaunchCompletionsStore? = nil,
    submitWithCommandReturn: Bool = false, nestedChoices cachedNestedChoices: NestedHostChoices? = nil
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
    config.errorMessage = startsPendingAgent ? nil : creation.models.error?.message
    if pendingChoice != nil { config.agentGroups[Self.pendingAgentID] = .custom }
    let resolvedNestedChoices = cachedNestedChoices ?? nestedChoices(creation)
    let hosts =
      resolvedNestedChoices.map { NewSessionAdapter.nestedHosts(catalog, choices: $0) }
      ?? NewSessionAdapter.hosts(catalog).filter {
        NewSessionAdapter.sandboxProvider(hostID: $0.id) != nil || offersMachine($0.id)
      }
    let placeholder =
      nested != nil
      ? NestedComposer.placeholder
      : project.map { "Start a new session in \($0.name)" }
        ?? "Describe a task to start a new session\u{2026}"
    let delivery: DeliveryState =
      if let error = attachmentError ?? projectError, creation.phase == .editing {
        .failed(message: error)
      } else {
        switch creation.phase {
        case .editing: .idle
        case .creating, .created(_, nil): .sending
        case .failed(let error): .failed(message: error.message)
        case .uncertain(let error):
          .uncertain(
            message: "The session may have been created: \(error.message) Check Sessions first.")
        case .created(_, .some(let error)):
          .failed(
            message: "The session was created, but the first message failed: \(error.message)")
        }
      }
    let approvalModes = approvalChoices(agent)
    let availability: ComposerAvailability =
      switch creation.catalog {
      case .idle, .loading: .unavailable(reason: "Loading hosts and agents\u{2026}")
      case .failed(let error): .unavailable(reason: error.message)
      case .loaded:
        {
          if nested == nil, let problem = mcpProblem(creation) {
            return .unavailable(reason: problem)
          }
          let problem: String?
          if isSandbox {
            problem =
              selectedAgent(creation) == nil || startsPendingAgent
              ? "Choose an agent." : sandbox.problem(catalog, sandboxes: sandboxes)
          } else if startsPendingAgent {
            problem = pendingAgentProblem(creation)
          } else if needsHost(creation) {
            problem = "Connect a host to run agents on."
          } else if selection.workspace.isEmpty {
            problem = "Choose the folder the session works in."
          } else {
            let effective = startingSelection(creation, approvalModes: approvalModes)
            problem =
              nested.map {
                creation.nestedUnavailableReason(effective, sourceHostID: $0.sourceHostID)
              } ?? creation.unavailableReason(effective)
          }
          return problem.map { .unavailable(reason: $0) } ?? .available
        }()
      }
    let (host, server) = (selectedHost(creation), connection.connectedServer)
    let contextProblem = catalog.flatMap { cat in
      let sliced = NewSessionAdapter.sliced(cat, agentID: selection.agentId, hostID: selection.hostId)
      return nested.map {
        nestedUnavailableReason(
          catalog: sliced, agentId: selection.agentId, hostId: selection.hostId,
          sourceHostId: $0.sourceHostID)
      }
        ?? creationUnavailableReason(
          catalog: sliced, agentId: selection.agentId, hostId: selection.hostId)
    }
    let context = ExecutionContext(
      agent: nil, harness: agent?.harness,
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
        }, unavailableReason: isSandbox || startsPendingAgent ? nil : contextProblem)
    var state = ComposerViewState(
      availability: availability, delivery: delivery, attachments: attachmentChips(creation),
      acceptsAttachments: !isSandbox, configuration: config, placeholder: placeholder,
      hosts: ComposerHosts(hosts: hosts, selectedID: hostID), approvalModes: approvalModes,
      purpose: .start, context: context)
    state.submitWithCommandReturn = submitWithCommandReturn
    if let launch {
      (state.slashCommands, state.slashCommandsNote) = (launch.skills, launch.skillsNote)
      state.mentionCandidates = launch.mentionCandidates
      (state.mentionsNote, state.mentions) = (launch.mentionProblem, launch.mentions)
    }
    return state
  }
  func smartRouting(_ catalog: CoreCatalog?) -> SmartRoutingState {
    guard !isSandbox, !startsPendingAgent, let catalog,
      creationOffersSmartRouting(
        catalog: NewSessionAdapter.sliced(catalog, agentID: selection.agentId, hostID: ""),
        agentId: selection.agentId)
    else { return .unavailable }
    return selection.smartRouting ? .enabled : .disabled
  }
  func applyProject(_ project: ProjectSummary, _ creation: CreationStore) async {
    (self.project, projectError) = (project, nil)
    if creation.catalog.value == nil { await creation.loadCatalog() }
    switch await creation.projectSettings(project) {
    case .success(let settings):
      guard self.project == project else { return }
      let catalog = creation.catalog.value
      if settings.hostId == projectSandboxHostChoice() {
        hostWasChosen = true
        selection.planMode = false
        isSandbox = true
        sandbox.provider = sandbox.option(catalog)?.provider ?? catalog?.defaultSandboxProvider
      } else if let id = settings.hostId,
        catalog?.hosts.contains(where: { $0.hostId == id }) == true
      {
        hostWasChosen = true
        isSandbox = false
        if id != selection.hostId { forgetFolder() }
        selection.hostId = id
      }
      if let id = settings.agentId, catalog?.agents.contains(where: { $0.id == id }) == true {
        agentWasChosen = true
        resetAgent(id, in: &selection)
      }
      if let model = settings.model { selection.model = model }
      if let effort = settings.effort { selection.reasoningEffort = effort }
      if !isSandbox {
        if let workspace = settings.workspace, workspace.hasPrefix("/") {
          seededFolderHost = selection.hostId
          (folder, worktree) = (workspace, .none)
        }
        if settings.useWorktree == true {
          worktree = .new(
            branch: NewSessionAdapter.randomWorktreeBranch(), base: settings.baseBranch ?? "")
        }
        applyWorktree()
        let hostID = selection.hostId
        let path = folder
        folderTask?.cancel()
        folderTask = Task { await creation.folderChanged(hostID: hostID, path: path) }
      }
      scheduleReload(creation)
    case .failure(let error):
      guard self.project == project else { return }
      projectError = "Could not read \(project.name)'s defaults: \(error.message)"
    }
  }
  func fileInLabelProject(_ sessionID: String, list: ListStore) {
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
  func startingSelection(
    _ creation: CreationStore, approvalModes: ApprovalModes? = nil
  ) -> OmnigentCoreFFI.CreationSelection {
    var selection = selection
    selection.smartRouting = smartRouting(creation.catalog.value) == .enabled
    if selection.approvalMode == nil {
      selection.approvalMode = (approvalModes ?? selectedAgent(creation).flatMap(approvalChoices))?
        .selectedID
    }
    return selection
  }
  func approvalChoices(_ agent: CoreAgent?) -> ApprovalModes? {
    guard var menu = NewSessionAdapter.approvalModes(agent, selected: selection.approvalMode) else {
      return nil
    }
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
    nested != nil ? NestedComposer.heading : project?.name ?? branded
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
    guard let token = creation.claimSubmission() else { return }
    lastSubmittedToken = token
    rememberAgent()
    var selection = startingSelection(creation)
    selection.projectId = nil
    let title = name.trimmedText
    let source = NestedSource(
      sessionID: nested.sourceID, hostID: nested.sourceHostID, token: nested.token)
    let target = isSandbox ? sandbox.target(creation.catalog.value) : nil
    Task {
      if let target {
        await creation.createNestedInSandbox(
          selection, target: target, beside: source, title: title, firstMessage: text)
      } else {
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
  func loadMcpServices(_ creation: CreationStore) async {
    if !didReadMcpServices {
      didReadMcpServices = true
      mcpServices = preferences.stringArray(forKey: Self.mcpServicesKey) ?? []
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
    let fail = { LaunchSkillsRequest(unavailable: $0) }
    if isSandbox { return fail("Host skills will be available after the sandbox starts.") }
    if startsPendingAgent { return fail("Skills will be available after this session starts.") }
    guard let host = selectedHost(creation) else {
      return fail("Choose a host to discover skills.")
    }
    if host.status != "online" { return fail("Skills unavailable while the host is offline.") }
    if !selection.workspace.hasPrefix("/") {
      return fail("Choose a working directory to discover skills.")
    }
    guard let harness = setupHarness(creation) else {
      return fail("Choose a harness to discover host skills.")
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
  var pendingCreationAgent: CoreAgent? {
    guard let pendingAgent, selection.agentId == Self.pendingAgentID else { return nil }
    return CoreAgent(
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
@MainActor @Observable final class NestPickerFlow: Identifiable {
  typealias Search = @MainActor (String, String?) async throws(CoreError) -> SessionSearchPage
  let session: UISession
  var query = "" {
    didSet {
      guard query != oldValue else { return }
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
  }
  private(set) var results = NestSearchResults()
  @ObservationIgnored private var cursor: String?
  @ObservationIgnored private var pending: Task<Void, Never>?
  @ObservationIgnored private var reading: Task<Void, Never>?
  @ObservationIgnored private let search: Search
  @ObservationIgnored private let isOwned: @MainActor (CoreSession) -> Bool
  @ObservationIgnored private let debounce: Duration
  nonisolated var id: String { session.id }
  init(
    session: UISession, debounce: Duration = .milliseconds(300), search: @escaping Search,
    isOwned: @escaping @MainActor (CoreSession) -> Bool
  ) {
    (self.session, self.debounce, self.search, self.isOwned) = (session, debounce, search, isOwned)
  }
  func more() {
    guard !results.isSearching, results.hasMore || results.failed, !results.query.isEmpty else {
      return
    }
    read(results.query)
  }
  func close() {
    pending?.cancel()
    reading?.cancel()
  }
  private func read(_ text: String) {
    let after = cursor
    (results.isSearching, results.failed) = (true, false)
    reading = Task { [weak self] in
      guard let self else { return }
      let page = try? await search(text, after)
      guard !Task.isCancelled, results.query == text else { return }
      results.isSearching = false
      if let page {
        results.found += page.sessions.filter(isOwned).map(UISession.init)
        (cursor, results.hasMore) = (page.nextCursor, page.nextCursor != nil)
      } else {
        results.failed = true
      }
    }
  }
}
