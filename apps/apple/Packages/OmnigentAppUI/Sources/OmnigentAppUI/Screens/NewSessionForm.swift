import Foundation
import Observation
import OmnigentCoreFFI
import OmnigentStores
import OmnigentUIComponents
import UniformTypeIdentifiers

/// The new-session page's choices: the core's selection, the folder and worktree, a new
/// sandbox with its repositories, and the last attachment that could not be read.
@Observable
final class NewSessionForm {
  /// Host, agent, workspace, model, effort, approval and Plan mode.
  var selection = OmnigentCoreFFI.CreationSelection(
    hostId: "", agentId: "", workspace: "", model: nil)
  /// The folder the user chose; the workspace differs when starting in an existing worktree.
  var folder = ""
  /// Where in the folder's repository the session works.
  var worktree = NewSessionWorktreeChoice.none
  /// The branch Settings › Git's "Always use a random worktree" chose, and for which folder.
  @ObservationIgnored var worktreeSeed: WorktreeSeed?
  /// Where Settings › Git's worktree defaults and the last start's choices are saved.
  @ObservationIgnored var preferences = UserDefaults.standard
  /// The host whose folder was filled in, so a later change of folder is kept.
  @ObservationIgnored var seededFolderHost: String?
  /// The session starts on a new sandbox.
  var isSandbox = false
  /// The sandbox's provider, repositories and profile.
  var sandbox = SandboxChoices()
  /// The sandbox reads (profiles, GitHub repositories).
  @ObservationIgnored var sandboxes: SandboxStore?
  /// A custom agent created on this page and not saved: it uploads with the session.
  var pendingAgent: OmnigentCoreFFI.AgentDraft?
  /// The user picked the host, so it stays when another comes online.
  @ObservationIgnored var hostWasChosen = false
  /// The page chose between a machine and a new sandbox once; it does not choose again.
  @ObservationIgnored var didDefaultToSandbox = false
  /// The user picked the agent, so it stays when it isn't ready on a host.
  @ObservationIgnored var agentWasChosen = false
  /// The project the session is filed in.
  var project: ProjectSummary?
  /// Why the project's defaults could not be read.
  var projectError: String?
  /// The session last filed in a label-only project, so a retried send does not move it again.
  @ObservationIgnored var filedSessionID: String?
  /// A picked file that could not be read.
  var attachmentError: String?
  /// The name the user gave the session; empty leaves it to the first message.
  var name = ""
  /// The MCP services the user turned on, remembered across starts (the web keeps them in the
  /// browser); ``mcpLaunchServices(_:)`` sends those the registry still offers.
  var mcpServices: [String] = []
  /// ``mcpServices`` was read from the preferences.
  @ObservationIgnored var didReadMcpServices = false
  /// The source of an Add nested agent composer; `nil` for a new session.
  var nested: NestedComposer?
  /// The saved workflow the session runs or plans; `nil` for an ordinary session.
  var workflow: NewSessionWorkflow?
  /// Machines are limited to ``allowedMachineIDs`` (the floating New Agent panel offers this
  /// Mac alone, besides new sandboxes).
  var limitsMachines = false
  /// The machines offered while ``limitsMachines``.
  var allowedMachineIDs: Set<String> = []

  /// Whether the Host menu offers the machine `hostID`.
  func offersMachine(_ hostID: String) -> Bool {
    !limitsMachines || allowedMachineIDs.contains(hostID)
  }

  /// The selected agent in `creation`'s catalog.
  func selectedAgent(_ creation: CreationStore?) -> OmnigentCoreFFI.CreationAgent? {
    pendingCreationAgent ?? creation?.catalog.value?.agents.first { $0.id == selection.agentId }
  }

  /// Picks the first available host and agent once the catalog loads, then loads their folders
  /// and models.
  func load(_ creation: CreationStore) async {
    if creation.catalog.value == nil { await creation.loadCatalog() }
    guard let catalog = creation.catalog.value else { return }
    applyDefaults(catalog)
    await reloadChoices(creation, selection)
    await loadMcpServices(creation)
  }

  /// Fills what the user hasn't chosen: an online host, then an agent ready on it. Runs again as
  /// hosts change, since one can connect after the page opened with none to judge agents by.
  func applyDefaults(_ catalog: OmnigentCoreFFI.CreationCatalog) {
    defaultToSandbox(catalog)
    let hosts = catalog.hosts.filter { offersMachine($0.hostId) }
    let isOnline = hosts.contains { $0.hostId == selection.hostId && $0.isAvailable }
    if !hostWasChosen, !isOnline {
      let host = hosts.first(where: \.isAvailable) ?? hosts.first
      let remembered = rememberedHost(catalog).flatMap { offersMachine($0) ? $0 : nil }
      let next = remembered ?? host?.hostId ?? selection.hostId
      if !selection.hostId.isEmpty, next != selection.hostId { forgetFolder() }
      selection.hostId = next
    }
    guard !agentWasChosen, !startsPendingAgent else { return }
    let agent = defaultAgent(catalog)
    if agent != selection.agentId { resetAgent(agent, in: &selection) }
  }

  /// The user picked `hostID`; an agent they didn't pick follows what is ready there.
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

  /// The Host menu's row: a new sandbox of a provider, or a machine. Picking the machine already
  /// selected keeps its folder and worktree.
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

  /// Edits the selection and reloads the host's folders and the agent's models.
  func change(
    _ creation: CreationStore, _ edit: (inout OmnigentCoreFFI.CreationSelection) -> Void
  ) {
    edit(&selection)
    let selection = selection
    Task { await reloadChoices(creation, selection) }
  }

  /// Models, efforts and launch modes belong to the agent: a new agent starts on its defaults.
  func selectAgent(_ agentID: String, _ creation: CreationStore) {
    agentWasChosen = true
    change(creation) { resetAgent(agentID, in: &$0) }
  }

  private func resetAgent(_ agentID: String, in selection: inout OmnigentCoreFFI.CreationSelection)
  {
    selection.agentId = agentID
    selection.model = nil
    selection.reasoningEffort = nil
    selection.approvalMode = nil
    selection.planMode = false
  }

  /// How often a page with no host looks for one.
  @ObservationIgnored var hostCheckInterval = Duration.seconds(2)

  /// Reloads hosts and agents after a setup, an install or a new host, keeping what the user
  /// chose.
  func reloadCatalog(_ creation: CreationStore) async {
    await creation.loadCatalog()
    if let catalog = creation.catalog.value { applyDefaults(catalog) }
    await reloadChoices(creation, selection)
  }

  /// A new or imported agent: reload the catalog and select it.
  func agentInstalled(_ agent: OmnigentCoreFFI.ManagedAgent, _ creation: CreationStore) async {
    await creation.loadCatalog()
    selectAgent(agent.id, creation)
  }

  /// A new folder starts in the folder itself and reloads its repository's worktrees.
  func selectFolder(_ creation: CreationStore, _ path: String) {
    folder = path
    worktree = .none
    applyWorktree()
    let hostID = selection.hostId
    Task { await creation.folderChanged(hostID: hostID, path: path) }
  }

  /// A folder is a path on one machine: on leaving the host, the next one fills its own.
  private func forgetFolder() {
    folder = ""
    worktree = .none
    seededFolderHost = nil
    applyWorktree()
  }

  /// Applies the worktree choice to the selection's git block and workspace.
  func applyWorktree() {
    let resolved = NewSessionAdapter.git(worktree, folder: folder)
    selection.git = resolved.git
    selection.workspace = resolved.workspace
  }

  /// Creates the session on the chosen host or a new sandbox and sends `text`.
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

  /// The amber notice: the selected agent isn't ready on an online host or may need a sign-in
  /// there (offline hosts and unknown agents say so in the context row).
  func harnessNotice(_ creation: CreationStore) -> (text: String, name: String)? {
    guard !isSandbox, !startsPendingAgent, let catalog = creation.catalog.value,
      let agent = selectedAgent(creation),
      let host = catalog.hosts.first(where: { $0.hostId == selection.hostId }),
      host.status == "online", host.sandboxProvider == nil
    else { return nil }
    let (agentID, hostID) = (selection.agentId, selection.hostId)
    if creationUnavailableReason(catalog: catalog, agentId: agentID, hostId: hostID) != nil {
      return ("\(agent.name) isn't ready on \(host.name).", agent.name)
    }
    return creationReadinessWarning(catalog: catalog, agentId: agentID, hostId: hostID)
      .map { ($0, agent.name) }
  }

  /// Nothing can run yet: no host is online and no managed sandbox is offered.
  func needsHost(_ creation: CreationStore) -> Bool {
    guard !isSandbox, let catalog = creation.catalog.value else { return false }
    return !catalog.managedSandboxes && !catalog.hosts.contains(where: \.isAvailable)
  }

  /// Checks for a host until one connects, which nothing announces to this screen. Hosts connect
  /// on their own moments after the app opens, and from a command run elsewhere.
  func waitForHost(_ creation: CreationStore) async {
    guard needsHost(creation) else { return }
    while needsHost(creation) {
      do {
        try await Task.sleep(for: hostCheckInterval)
      } catch {
        // Cancelled: the screen left, or a host connected.
        return
      }
      await creation.refreshCatalog()
    }
    if let catalog = creation.catalog.value {
      applyDefaults(catalog)
      await reloadChoices(creation, selection)
    }
  }

  /// The setup sheet's harness: the readiness key the host reports for the selected agent.
  func setupHarness(_ creation: CreationStore) -> String? {
    guard let agent = selectedAgent(creation) else { return nil }
    return agent.harness ?? (agent.harnessId.isEmpty ? nil : agent.harnessId)
  }

  /// Plan mode at launch: Claude Code's `plan` approval mode, or a Codex launch label.
  func planToggle(_ creation: CreationStore) -> (@MainActor () -> Void)? {
    guard !isSandbox, let agent = selectedAgent(creation), let catalog = creation.catalog.value
    else { return nil }
    if creationApprovalModeMenu(agent: agent)?.options.contains(where: { $0.value == "plan" })
      == true
    {
      return { [self] in
        selection.approvalMode = selection.approvalMode == "plan" ? nil : "plan"
      }
    }
    guard creationStartsInPlanMode(catalog: catalog, agentId: agent.id) else { return nil }
    return { [self] in selection.planMode.toggle() }
  }

  /// Plan mode is armed.
  var isPlanOn: Bool {
    selection.approvalMode == "plan" || selection.planMode
  }

  /// The staged files as composer chips.
  func attachmentChips(_ creation: CreationStore) -> [OmnigentUIComponents.DraftAttachment] {
    creation.attachments.map {
      OmnigentUIComponents.DraftAttachment(
        id: $0.id.uuidString, title: $0.filename,
        kind: UTType(mimeType: $0.mediaType ?? "")?.conforms(to: .image) == true ? .image : .file,
        byteCount: Int64($0.data.count),
        state: creation.attachmentStatus($0.id).map(ComposerAdapter.attachmentState) ?? .ready)
    }
  }

  /// Reads picked or dropped files and stages them; a file that cannot be read is reported.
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

  /// The folder, worktree, repository, notice and Plan mode chips under the composer.
  func options(_ creation: CreationStore, projects: [ProjectSummary] = []) -> NewSessionOptions {
    let worktrees = NewSessionAdapter.worktrees(creation.worktrees.value ?? [])
    let notice = harnessNotice(creation)
    var options = NewSessionOptions(
      folder: folder.isEmpty ? nil : folder,
      recentFolders: (creation.workspaces.value ?? []).map(\.path),
      isSandbox: isSandbox,
      repositories: sandbox.repositoriesState(creation.catalog.value, sandboxes: sandboxes),
      profiles: sandbox.profilesState(creation.catalog.value, sandboxes: sandboxes),
      offersWorktrees: !(creation.worktrees.value ?? []).isEmpty, worktrees: worktrees,
      worktree: worktree, harnessNotice: notice?.text, setUpName: notice?.name,
      isPlanMode: isPlanOn,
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
}

extension NewSessionForm {
  /// The remembered agent, the deployment's default (`picker.default_agent_name`), or else the
  /// first one ready on the host; with none ready, the agent to set up.
  private func defaultAgent(_ catalog: OmnigentCoreFFI.CreationCatalog) -> String {
    let ordered = NewSessionAdapter.agents(catalog, hostID: selection.hostId).choices
    let ready = ordered.filter { $0.unavailableReason == nil }.map(\.id)
    let remembered = rememberedAgent(catalog)
    if let remembered, ready.contains(remembered) { return remembered }
    let configured = catalog.agents.first { $0.name == catalog.defaultAgentName }?.id
    if let configured, ready.contains(configured) { return configured }
    if let first = ready.first { return first }
    if let remembered { return remembered }
    if ordered.contains(where: { $0.id == selection.agentId }) { return selection.agentId }
    return ordered.first?.id ?? ""
  }
}

// MARK: - Defaults

/// What the new-session page starts with, as the web's New Chat dialog: the host and agent used
/// last (when still offered), and on each host its most recent session's folder, else the
/// host's home folder.
extension NewSessionForm {
  /// Where the last start's choices are kept.
  enum DefaultsKey {
    static let host = "omnigent:new-session:last-host"
    static let agent = "omnigent:new-session:last-agent"
    static let sandboxProvider = "omnigent:new-session:last-sandbox-provider"
    static let sandboxProfile = "omnigent:new-session:last-sandbox-profile"
  }

  /// The remembered host, when the catalog still lists it.
  func rememberedHost(_ catalog: OmnigentCoreFFI.CreationCatalog) -> String? {
    guard let id = preferences.string(forKey: DefaultsKey.host) else { return nil }
    return catalog.hosts.contains { $0.hostId == id && $0.isAvailable } ? id : nil
  }

  /// The remembered agent, when the catalog still lists it.
  func rememberedAgent(_ catalog: OmnigentCoreFFI.CreationCatalog) -> String? {
    guard let id = preferences.string(forKey: DefaultsKey.agent) else { return nil }
    return catalog.agents.contains { $0.id == id } ? id : nil
  }

  /// Starts on a new sandbox, once, when the last session started on one or no machine is
  /// online: an offline machine, as a stopped sandbox's is, can start nothing.
  func defaultToSandbox(_ catalog: OmnigentCoreFFI.CreationCatalog) {
    guard !didDefaultToSandbox else { return }
    didDefaultToSandbox = true
    let offered = sandboxProviderOptions(catalog: catalog)
    guard !hostWasChosen, !isSandbox, !startsPendingAgent, !offered.isEmpty,
      rememberedHost(catalog) == nil
    else { return }
    let last = preferences.string(forKey: DefaultsKey.sandboxProvider)
    guard last != nil || !catalog.hosts.contains(where: \.isAvailable) else { return }
    let option = offered.first { ($0.provider ?? "") == last } ?? offered[0]
    sandbox.provider = option.provider
    isSandbox = true
  }

  /// Reloads what `selection` can choose from: a machine's folders and the agent's models on
  /// it, or, for a new sandbox, the models its provider previews for the agent.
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

  /// Chooses the sandbox's profile when none is chosen and the provider's are loaded, so a
  /// session can start without visiting the picker: the one used last (looked up by id when it
  /// isn't on the first page), else the server's default for the provider, else an x86 one,
  /// else the first.
  func defaultSandboxProfile(_ catalog: OmnigentCoreFFI.CreationCatalog?) async {
    guard isSandbox, sandbox.profile == nil, let sandboxes,
      let provider = sandbox.profileProvider(catalog),
      let offered = sandbox.profilesState(catalog, sandboxes: sandboxes)?.profiles
    else { return }
    let last = preferences.string(forKey: DefaultsKey.sandboxProfile)
    let serverDefault = sandboxes.profiles[provider]?.value?.defaultProfileId
    for id in [last, serverDefault].compactMap(\.self)
    where !offered.contains(where: { $0.id == id }) {
      await sandboxes.checkProfile(provider, id: id)
    }
    guard sandbox.profile == nil else { return }
    var lookedUp: [String: SandboxProfileOption] = [:]
    for id in [last, serverDefault].compactMap(\.self) {
      let key = SandboxStore.profileKey(provider: provider, id: id)
      if case .loaded(let found?) = sandboxes.profileChecks[key] {
        lookedUp[id] = SandboxChoices.profileOption(found)
      }
    }
    sandbox.profile = SandboxChoices.defaultProfile(
      offered, last: last, serverDefault: serverDefault, lookedUp: lookedUp)
  }

  /// What the chosen profile's check depends on: the provider, the profile and its first page.
  func sandboxProfileCheck(_ creation: CreationStore) -> String? {
    guard isSandbox, let profile = sandbox.profile,
      let provider = sandbox.profileProvider(creation.catalog.value),
      let page = sandboxes?.profiles[provider]?.value
    else { return nil }
    let listed = page.profiles.map { "\($0.id)@\($0.revision)" }.joined(separator: ",")
    return "\(provider)/\(profile.id)@\(profile.revision)/\(listed)"
  }

  /// Reads the sandbox's profiles and its model choices again, after a refused launch.
  func reloadSandboxChoices(_ creation: CreationStore) async {
    guard isSandbox else { return }
    if let sandboxes, let provider = sandbox.profileProvider(creation.catalog.value) {
      await sandboxes.reloadProfiles(provider)
    }
    await reloadChoices(creation, selection)
  }

  /// Keeps this start's host (or sandbox provider) and agent for the next new session. Only
  /// the kind started on last is kept, so the next page opens on it.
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
    if !selection.agentId.isEmpty, selection.agentId != Self.pendingAgentID {
      preferences.set(selection.agentId, forKey: DefaultsKey.agent)
    }
  }

  /// The folder a new session on `hostID` starts in: its most recent session's folder there.
  static func recentFolder(hostID: String, sessions: [OmnigentCoreFFI.SessionSummary]) -> String? {
    sessions
      .filter { $0.configuration?.hostId == hostID && $0.workspace.hasPrefix("/") }
      // The id settles a tie, so the choice doesn't depend on the order of the list.
      .max { ($0.updatedAt, $0.id) < ($1.updatedAt, $1.id) }?
      .workspace
  }

  /// What refills the folder: another host, the host coming online, leaving a new sandbox, or the
  /// session list being read.
  func folderSeedTrigger(_ creation: CreationStore, list: SessionListStore) -> String {
    let isOnline = creation.catalog.value?.hosts.contains {
      $0.hostId == selection.hostId && $0.isAvailable
    }
    return "\(selection.hostId)/\(isOnline == true)/\(isSandbox)/\(Self.hasRead(list))"
  }

  /// The list has answered, so a host with no sessions in it really has none.
  private static func hasRead(_ list: SessionListStore) -> Bool {
    list.isLoaded || list.lastError != nil
  }

  /// Fills an empty folder once per host: the host's recent folder, else its home folder. Reads
  /// every session, since the sidebar's search and quick filter say nothing about the host.
  func seedFolder(_ creation: CreationStore, list: SessionListStore) async {
    let hostID = selection.hostId
    guard !isSandbox, folder.isEmpty, !hostID.isEmpty, seededFolderHost != hostID,
      Self.hasRead(list)
    else { return }
    if seedNestedFolder(creation, hostID: hostID) { return }
    let sessions = filterSessions(
      sessions: Array(list.sessionsByID.values), text: "", filter: .all)
    if let recent = Self.recentFolder(hostID: hostID, sessions: sessions) {
      seededFolderHost = hostID
      selectFolder(creation, recent)
      return
    }
    // The home listing's own path. A host that can't list it, as one still offline, tries again
    // when it comes online.
    if case .success(let home) = await creation.directory(hostID: hostID, path: nil),
      let path = home.path, folder.isEmpty, selection.hostId == hostID
    {
      seededFolderHost = hostID
      selectFolder(creation, path)
    }
  }
}

// MARK: - Composer

extension NewSessionForm {
  /// The composer in start mode: the agent grouped as on the web, the model and effort, the
  /// host (or a new sandbox), the approval mode, attachments and where it will run.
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
          InterfacePreferences.hideUnconfiguredHarnessesKey)
          ? selection.agentId : nil)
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
      configuration: configuration,
      placeholder: placeholder,
      hosts: ComposerHosts(hosts: hostRows(creation), selectedID: hostID),
      approvalModes: approvalChoices(agent),
      purpose: .start, context: context(creation, connection: connection))
    state.submitWithCommandReturn = submitWithCommandReturn
    state.sendsWithoutText = sendsWorkflowWithoutText
    applyCompletions(launch, to: &state)
    return state
  }

  /// The composer's prompt: a nested agent's, the project's, else the web's.
  private var placeholder: String {
    if nested != nil { return NestedComposer.placeholder }
    if let workflowPlaceholder { return workflowPlaceholder }
    return project.map { "Start a new session in \($0.name)" }
      ?? "Describe a task to start a new session\u{2026}"
  }

  /// The Host menu: what the server's policy offers a nested agent, else every row.
  private func hostRows(_ creation: CreationStore) -> [ComposerHost] {
    guard let choices = nestedChoices(creation) else {
      return NewSessionAdapter.hosts(creation.catalog.value).filter { row in
        NewSessionAdapter.sandboxProvider(hostID: row.id) != nil || offersMachine(row.id)
      }
    }
    return NewSessionAdapter.nestedHosts(creation.catalog.value, choices: choices)
  }

  /// Why the selected agent can't run on the selected host; a nested agent may reuse its
  /// source's sandbox host.
  private func hostProblem(_ catalog: OmnigentCoreFFI.CreationCatalog) -> String? {
    guard let nested else {
      return creationUnavailableReason(
        catalog: catalog, agentId: selection.agentId, hostId: selection.hostId)
    }
    return nestedUnavailableReason(
      catalog: catalog, agentId: selection.agentId, hostId: selection.hostId,
      sourceHostId: nested.sourceHostID)
  }

  /// Smart Routing's toggle, where the server routes the chosen agent's native pane (the web's
  /// per-harness eligibility). A new sandbox or an agent not yet registered has none.
  func smartRouting(_ catalog: OmnigentCoreFFI.CreationCatalog?) -> SmartRoutingState {
    guard !isSandbox, !startsPendingAgent, let catalog,
      creationOffersSmartRouting(catalog: catalog, agentId: selection.agentId)
    else { return .unavailable }
    return selection.smartRouting ? .enabled : .disabled
  }

  /// Where the session will run, and why it cannot, before the first send.
  private func context(_ creation: CreationStore, connection: ConnectionStore) -> ExecutionContext {
    let catalog = creation.catalog.value
    let host = catalog?.hosts.first { $0.hostId == selection.hostId }
    let agent = selectedAgent(creation)
    let server = connection.connectedServer
    return ExecutionContext(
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
        },
      unavailableReason: isSandbox || startsPendingAgent ? nil : catalog.flatMap(hostProblem))
  }

  private func availability(_ creation: CreationStore) -> ComposerAvailability {
    switch creation.catalog {
    case .idle, .loading: return .unavailable(reason: "Loading hosts and agents\u{2026}")
    case .failed(let error): return .unavailable(reason: error.message)
    case .loaded:
      // Chosen MCP services wait for the registry, as the web's launch does.
      if nested == nil, let problem = mcpProblem(creation) {
        return .unavailable(reason: problem)
      }
      if isSandbox {
        if selectedAgent(creation) == nil || startsPendingAgent {
          return .unavailable(reason: "Choose an agent.")
        }
        let problem = sandbox.problem(creation.catalog.value, sandboxes: sandboxes)
        return problem.map { .unavailable(reason: $0) } ?? .available
      }
      if startsPendingAgent {
        return pendingAgentProblem(creation).map { .unavailable(reason: $0) } ?? .available
      }
      if needsHost(creation) {
        return .unavailable(reason: "Connect a host to run agents on.")
      }
      if selection.workspace.isEmpty {
        return .unavailable(reason: "Choose the folder the session works in.")
      }
      let problem =
        nested.map { creation.nestedUnavailableReason(selection, sourceHostID: $0.sourceHostID) }
        ?? creation.unavailableReason(selection)
      return problem.map { .unavailable(reason: $0) } ?? .available
    }
  }

  private func delivery(_ phase: OmnigentStores.CreationPhase) -> DeliveryState {
    if let error = attachmentError ?? projectError, phase == .editing {
      return .failed(message: error)
    }
    return switch phase {
    case .editing: .idle
    case .creating: .sending
    case .failed(let error): .failed(message: error.message)
    case .uncertain(let error):
      .uncertain(
        message: "The session may have been created: \(error.message) Check Sessions first.")
    case .created(_, nil): .idle
    case .created(_, .some(let error)):
      .failed(message: "The session was created, but the first message failed: \(error.message)")
    }
  }
}

// MARK: - Project

/// A project chosen for the new session (from the sidebar's "New session in project" or the
/// page's project chip): the session is filed there, and the project's stored defaults (Project
/// settings: host or sandbox, folder, worktree, agent, model, effort) fill the form.
extension NewSessionForm {
  /// Files the session in `project` and applies its defaults once read.
  func applyProject(_ project: ProjectSummary, _ creation: CreationStore) async {
    self.project = project
    projectError = nil
    if creation.catalog.value == nil { await creation.loadCatalog() }
    switch await creation.projectSettings(project) {
    case .success(let settings):
      guard self.project == project else { return }
      apply(settings, creation)
    case .failure(let error):
      projectError = "Could not read \(project.name)'s defaults: \(error.message)"
    }
  }

  /// Files a just-created session in a label-only project, which the create cannot name.
  func fileInLabelProject(_ sessionID: String, list: SessionListStore) {
    guard let project, project.id == nil, filedSessionID != sessionID else { return }
    filedSessionID = sessionID
    // The move reports its own failure in the list's edit error.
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
}

// MARK: - Worktree

extension NewSessionForm {
  /// Settings › Git's worktree defaults, as saved now.
  var worktreeDefaults: WorktreeDefaults {
    WorktreeDefaults(
      alwaysUse: preferences.bool(forKey: GitPreferences.alwaysUseWorktreeKey),
      base: preferences.string(forKey: GitPreferences.defaultBaseBranchKey) ?? "")
  }

  /// Starts a git folder on a fresh worktree branch when Settings › Git asks for one, and takes
  /// that branch back when the setting is turned off. A nested agent reuses its source's
  /// checkout unless a worktree is chosen by hand.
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
