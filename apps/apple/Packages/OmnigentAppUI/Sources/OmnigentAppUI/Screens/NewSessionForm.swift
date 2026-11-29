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
      switch input {
      case .file(let url):
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        do {
          let data = try Data(contentsOf: url)
          creation.stageAttachment(
            PendingAttachment(
              filename: url.lastPathComponent,
              mediaType: UTType(filenameExtension: url.pathExtension)?.preferredMIMEType,
              data: data))
        } catch {
          attachmentError = "Could not read \(url.lastPathComponent): \(error.localizedDescription)"
        }
      case .data(let data, let name, let type):
        creation.stageAttachment(
          PendingAttachment(filename: name, mediaType: type.preferredMIMEType, data: data))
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
