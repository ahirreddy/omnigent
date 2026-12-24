import Foundation
import Observation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

// MARK: - Nested

/// The Add nested agent composer's source, read fresh when it opens, and the page's copy.
struct NestedComposer: Equatable {
  /// What the page shows: a notice in place of the composer, or the composer for the source.
  enum Phase: Equatable {
    /// The capability or the source is still loading.
    case loading
    /// The server doesn't offer nested agents.
    case unavailable
    /// The source could not be read.
    case sourceUnavailable
    /// The source, as read.
    case ready(OmnigentCoreFFI.SessionSummary)
  }

  static let heading = "Add nested agent"
  static let placeholder = "What should this agent work on?"
  static let unavailableText = "Nested agents are not available on this server."
  static let loadingText = "Loading source session\u{2026}"
  static let sourceUnavailableText = "Source session is unavailable."
  static let continueTitle = "Continue in a new session"
  static let setupNotice =
    "Session created, but setup didn't finish. Open the session to continue."

  /// The session the new one starts beside.
  let sourceID: String
  var phase = Phase.loading
  /// The token of the next create, which ties the provisional row to the row the server sends.
  var token = CreationStore.newCreateToken()
  /// The key of the composer's provisional sidebar row.
  let draftKey: String

  /// A composer for a nested agent beside `sourceID`, with a fresh provisional row key.
  init(sourceID: String) {
    self.sourceID = sourceID
    draftKey = "nested-draft-\(UUID().uuidString.lowercased())"
  }

  /// The source, once read.
  var source: OmnigentCoreFFI.SessionSummary? {
    if case .ready(let source) = phase { return source }
    return nil
  }

  /// The source's host: preselected, and always allowed.
  var sourceHostID: String? { source?.configuration?.hostId }

  /// What the page says in place of the composer until the source is read.
  var notice: String {
    switch phase {
    case .unavailable: Self.unavailableText
    case .sourceUnavailable: Self.sourceUnavailableText
    case .loading, .ready: Self.loadingText
    }
  }

  /// "A new conversation alongside <title>".
  var subtitle: String? {
    source.map { "A new conversation alongside \(Self.title(of: $0))" }
  }

  /// The source's title, or "Untitled" as the web says it.
  static func title(of source: OmnigentCoreFFI.SessionSummary) -> String {
    let title = source.title.trimmingCharacters(in: .whitespacesAndNewlines)
    return title.isEmpty || title == "Untitled session" ? "Untitled" : title
  }
}

extension NewSessionForm {
  /// The selection a start sends: routing only with an agent the server routes, and the
  /// approval mode the composer shows.
  func startingSelection(_ creation: CreationStore) -> OmnigentCoreFFI.CreationSelection {
    var selection = selection
    // Routing stays chosen across agents but goes only with one the server routes.
    selection.smartRouting = smartRouting(creation.catalog.value) == .enabled
    // The mode shown is the mode asked for: with none, the harness's own config decides.
    if selection.approvalMode == nil, let agent = selectedAgent(creation) {
      selection.approvalMode = approvalChoices(agent)?.selectedID
    }
    return selection
  }

  /// A nested composer defaults to the source's reported mode when the child can run in it.
  func approvalChoices(_ agent: OmnigentCoreFFI.CreationAgent?) -> ApprovalModes? {
    guard var menu = NewSessionAdapter.approvalModes(agent, selected: selection.approvalMode)
    else { return nil }
    guard let agent, let parent = nested?.source?.configuration,
      let inherited = nestedInheritedApprovalMode(
        parent: parent, child: agent,
        sameHost: !isSandbox && parent.hostId == selection.hostId),
      let option = menu.options.first(where: { $0.id == inherited })
    else { return menu }
    menu.options.insert(
      ApprovalModeOption(
        id: Self.inheritMode, label: "Inherit from parent", detail: option.label,
        harnessLabel: option.harnessLabel, risk: option.risk), at: 0)
    menu.selectedID = selection.approvalMode ?? Self.inheritMode
    return menu
  }

  static let inheritMode = "inherit"

  /// The heading: a nested agent's, the project's name, else the web's question.
  var heading: String { heading(branded: nil) ?? NewSessionPage.defaultHeading }

  /// The hero's heading, the server's branded one (empty hides it) in place of the default.
  func heading(branded: String?) -> String? {
    nested != nil
      ? NestedComposer.heading
      : workflowHeading ?? project?.name ?? branded
  }

  /// Opens the composer beside its source: the catalog again for the server's current policy,
  /// then the source, whose host and folder are preselected.
  func loadNested(_ creation: CreationStore) async {
    guard let sourceID = nested?.sourceID else { return }
    // A nested agent never defaults to a new sandbox or the last host used.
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
    case .failure:
      nested?.phase = .sourceUnavailable
    }
  }

  /// Reopens the composer as it was left beside `sourceID`, if this form kept one: its row
  /// again, the server's current policy, and the choices for its host and agent, which another
  /// composer may have replaced in the store meanwhile.
  /// - Returns: Whether the form kept a composer for `sourceID`.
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

  /// What the server's policy offers the composer for its source.
  func nestedChoices(_ creation: CreationStore) -> NestedHostChoices? {
    guard let nested, nested.source != nil, let catalog = creation.catalog.value else {
      return nil
    }
    return nestedHostChoices(catalog: catalog, sourceHostId: nested.sourceHostID)
  }

  /// Back on the source's host and in its folder, with no worktree: as the composer opens, and
  /// when the policy no longer offers what was chosen.
  func snapToSource(_ creation: CreationStore) {
    guard let nested, let source = nested.source, let hostID = nested.sourceHostID else {
      return
    }
    isSandbox = false
    hostWasChosen = true
    if hostID != selection.hostId { selection.hostId = hostID }
    folder = ""
    worktree = .none
    seededFolderHost = hostID
    applyWorktree()
    if source.workspace.hasPrefix("/") {
      selectFolder(creation, source.workspace)
    }
  }

  /// A host or new sandbox the policy stopped offering snaps back to the source's.
  func enforceNestedPolicy(_ creation: CreationStore) {
    guard let choices = nestedChoices(creation) else { return }
    let allowed =
      isSandbox ? choices.offersNewSandbox : choices.hostIds.contains(selection.hostId)
    guard !allowed else { return }
    snapToSource(creation)
    let selection = selection
    Task { await reloadChoices(creation, selection) }
  }

  /// The folder on `hostID` in a nested composer: the source's on its own host, none elsewhere.
  /// - Returns: Whether the composer is nested, so nothing else fills the folder.
  func seedNestedFolder(_ creation: CreationStore, hostID: String) -> Bool {
    guard let nested else { return false }
    if hostID == nested.sourceHostID, let source = nested.source,
      source.workspace.hasPrefix("/")
    {
      seededFolderHost = hostID
      selectFolder(creation, source.workspace)
    }
    return true
  }

  /// Starts the nested agent beside the source, on its host or a new sandbox; never in a
  /// project of its own (the server files it in the source's).
  func startNested(_ creation: CreationStore, text: String) {
    guard let nested, nested.source != nil else { return }
    if !selection.agentId.isEmpty, selection.agentId != Self.pendingAgentID {
      preferences.set(selection.agentId, forKey: DefaultsKey.agent)
    }
    var selection = startingSelection(creation)
    selection.projectId = nil
    let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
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

  /// A refused create: the next one goes out under a new token.
  func nestedCreateFailed(_ creation: CreationStore) {
    nested?.token = CreationStore.newCreateToken()
    showNestedDraft(creation)
  }

  /// The composer's provisional row, beside its source, under the token of the next create.
  func showNestedDraft(_ creation: CreationStore) {
    guard let nested, let source = nested.source else { return }
    creation.openNestedDraft(key: nested.draftKey, source: source, token: nested.token)
  }

  /// A created nested agent's row stands for the session until the server's row arrives.
  func nestedCreated(_ sessionID: String, _ creation: CreationStore) {
    guard let nested else { return }
    creation.nestedDraftCreated(key: nested.draftKey, sessionID: sessionID)
  }

}

// MARK: - Workflow

/// A saved workflow the new-session page runs or plans, and a run's review choice.
struct NewSessionWorkflow: Hashable {
  /// The run or planning chat.
  var launch: WorkflowLaunch
  /// A run starts with the user reviewing its plan.
  var reviewPlanFirst = false
  /// The planning prompt a host session keeps as its chat's draft rather than sending it.
  var plannerDraft: String?
}

/// The new-session page set to run a saved workflow or start its planning chat (web
/// `WorkflowSessionForm`): it picks where the agent runs as the page always does; a run's draft is
/// its optional additional instructions, and a planning chat starts with its prompt.
extension NewSessionForm {
  /// "Run “Triage flaky tests”", "Plan “Triage flaky tests”", else the page's own heading.
  var workflowHeading: String? {
    switch workflow?.launch {
    case .run(let target): "Run \u{201C}\(target.name)\u{201D}"
    case .plan(let target, _): "Plan \u{201C}\(target.name)\u{201D}"
    case nil: nil
    }
  }

  /// What a run does, or what a planning chat is for.
  var workflowSubtitle: String? {
    switch workflow?.launch {
    case .run(let target): target.description
    case .plan: "Starts a session where the agent drafts this workflow\u{2019}s plan with you."
    case nil: nil
    }
  }

  /// The composer's prompt while running a workflow.
  var workflowPlaceholder: String? {
    if case .run = workflow?.launch { return "Optional. Instructions to customize the workflow." }
    return nil
  }

  /// A run goes without additional instructions.
  var sendsWorkflowWithoutText: Bool {
    if case .run = workflow?.launch { return true }
    return false
  }

  /// Takes the launch the Workflows page handed over; a planning chat's prompt becomes the draft.
  /// - Returns: The draft to start from, if the launch has one.
  func takeWorkflowLaunch(_ creation: CreationStore) -> String? {
    guard let launch = creation.workflowLaunch else { return nil }
    creation.workflowLaunch = nil
    workflow = NewSessionWorkflow(launch: launch)
    if case .plan(_, let prompt) = launch { return prompt }
    return nil
  }

  /// The title and first message of the session `text` starts, filing a run under its workflow.
  /// A run sends its request with `text` as the details; a planning chat is named for its
  /// workflow, and on a host keeps `text` as its chat's draft for the user to send, as the web's
  /// planning chat does. A sandbox sends it once it is up.
  func workflowStart(text: String, selection: inout OmnigentCoreFFI.CreationSelection) -> (
    title: String, message: String
  ) {
    let typed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    switch workflow?.launch {
    case .run(let target):
      selection.workflowId = target.id
      let message = runSavedWorkflowPrompt(
        workflowId: target.id, workflowName: target.name, details: text,
        reviewPlanFirst: workflow?.reviewPlanFirst == true)
      return (typed, message)
    case .plan(let target, _):
      let title = typed.isEmpty ? "Plan workflow: \(target.name)" : typed
      guard !isSandbox else { return (title, text) }
      workflow?.plannerDraft = text
      return (title, "")
    case nil:
      return (typed, text)
    }
  }

  /// Leaves the workflow launch: the page starts ordinary sessions again.
  func clearWorkflow() {
    workflow = nil
  }
}

/// The page's workflow controls and what follows a planning chat's start.
extension NewSessionForm {
  /// The review choice and Cancel, while the page runs or plans a workflow.
  /// - Parameters:
  ///   - clearDraft: Empties the page's draft.
  ///   - openWorkflow: Opens the Workflows page on a workflow.
  /// - Returns: The controls; `nil` for an ordinary session.
  func workflowControls(
    clearDraft: @escaping @MainActor () -> Void, openWorkflow: (@MainActor (String) -> Void)?
  ) -> NewSessionWorkflowControls? {
    guard let launch = workflow?.launch else { return nil }
    let review: NativeValue<Bool>? =
      if case .run = launch {
        NativeValue(
          get: { self.workflow?.reviewPlanFirst == true },
          set: { self.workflow?.reviewPlanFirst = $0 })
      } else {
        nil
      }
    return NewSessionWorkflowControls(reviewPlanFirst: review) {
      self.clearWorkflow()
      clearDraft()
      openWorkflow?(launch.target.id)
    }
  }

  /// A planning chat that started is kept as its workflow's, whose page then opens with it, its
  /// prompt waiting in the chat's composer when it wasn't sent.
  /// - Returns: Whether `sessionID` is a planning chat.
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
}

// MARK: - MCP

/// The server-configured MCP services a new session starts with (the web's
/// `McpRegistryLaunchPicker` and `useMcpRegistrySelection`): the remembered choice, the chip's
/// state, and what a start sends.
extension NewSessionForm {
  /// Where the choice is kept; the web's browser key.
  static let mcpServicesKey = "omnigent:last-mcp-services"

  /// Reads the remembered choice once, then the registry where the server has one.
  func loadMcpServices(_ creation: CreationStore) async {
    if !didReadMcpServices {
      didReadMcpServices = true
      mcpServices = preferences.stringArray(forKey: Self.mcpServicesKey) ?? []
    }
    await creation.loadMcpServices()
  }

  /// Turns `id` on or off and remembers the choice, as an explicit toggle on the web does.
  func toggleMcpService(_ id: String, enabled: Bool) {
    if enabled {
      if !mcpServices.contains(id) { mcpServices.append(id) }
    } else {
      mcpServices.removeAll { $0 == id }
    }
    preferences.set(mcpServices, forKey: Self.mcpServicesKey)
  }

  /// The services a start sends: the chosen ones the registry still lists.
  func mcpLaunchServices(_ creation: CreationStore) -> [String] {
    guard creation.catalog.value?.mcpRegistry == true else { return [] }
    return launchMcpServices(
      selected: mcpServices, offered: creation.mcpServices.value?.map(\.id) ?? [])
  }

  /// Why a start waits on the registry: services are chosen and it is loading or unreadable.
  func mcpProblem(_ creation: CreationStore) -> String? {
    guard creation.catalog.value?.mcpRegistry == true else { return nil }
    let (loading, failed): (Bool, Bool) =
      switch creation.mcpServices {
      case .idle, .loading: (true, false)
      case .failed: (false, true)
      case .loaded: (false, false)
      }
    return launchMcpProblem(
      selected: mcpServices, registryLoading: loading, registryFailed: failed)
  }

  /// The MCPs chip, where the server has the registry and the session is not a nested agent
  /// (named sub-agents keep their authored services).
  func mcpChip(_ creation: CreationStore) -> McpLaunchServices? {
    guard creation.catalog.value?.mcpRegistry == true, nested == nil else { return nil }
    let selected = Set(mcpServices)
    let services = (creation.mcpServices.value ?? []).map { service in
      McpLaunchServices.Service(
        id: service.id, title: service.title.isEmpty ? service.id : service.title,
        description: service.description,
        connection: service.connected
          ? .connected : service.acceptsToken ? .needsToken : .needsSignIn,
        isSelected: selected.contains(service.id))
    }
    let phase: McpLaunchServices.Phase
    switch creation.mcpServices {
    case .idle, .loading: phase = .loading
    case .failed(let error): phase = .failed(error.message)
    case .loaded: phase = .loaded
    }
    // While the list is unknown the chip counts the remembered choice, as the web's does.
    let count = phase == .loaded ? services.filter(\.isSelected).count : mcpServices.count
    return McpLaunchServices(phase: phase, services: services, selectedCount: count)
  }
}

// MARK: - Completions

/// Where the new-session composer discovers skills, and why it cannot yet (the web's words).
struct LaunchSkillsRequest: Hashable {
  var target: LaunchCompletionsStore.Target?
  var unavailable: String?
}

extension NewSessionForm {
  /// The skills to discover for the chosen host, folder and harness, as on the web's launcher.
  func skillsRequest(_ creation: CreationStore) -> LaunchSkillsRequest {
    if isSandbox {
      return LaunchSkillsRequest(
        unavailable: "Host skills will be available after the sandbox starts.")
    }
    if startsPendingAgent {
      return LaunchSkillsRequest(
        unavailable: "Skills will be available after this session starts.")
    }
    let host = creation.catalog.value?.hosts.first { $0.hostId == selection.hostId }
    guard let host else {
      return LaunchSkillsRequest(unavailable: "Choose a host to discover skills.")
    }
    guard host.status == "online" else {
      return LaunchSkillsRequest(unavailable: "Skills unavailable while the host is offline.")
    }
    guard selection.workspace.hasPrefix("/") else {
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

  /// The folder the `@` menu browses: native coding agents on a host with an absolute folder,
  /// as on the web; `nil` turns mentions off.
  func mentionTarget(_ creation: CreationStore) -> LaunchCompletionsStore.Target? {
    guard let target = skillsRequest(creation).target,
      let harness = target.harness, harness.hasSuffix("-native") || harness.hasPrefix("native-")
    else { return nil }
    return target
  }

  /// The composer's `/` skills, `@` rows and tagged paths from `launch`.
  func applyCompletions(_ launch: LaunchCompletionsStore?, to state: inout ComposerViewState) {
    guard let launch else { return }
    state.slashCommands = launch.skills.map(ComposerAdapter.slashCommand)
    state.slashCommandsNote = launch.skillsNote
    state.mentionCandidates = launch.mentionCandidates
    state.mentionsNote = launch.mentionProblem
    state.mentions = launch.mentions
  }
}

// MARK: - Pending Agent

/// A custom agent made with Create Custom Agent and not saved: like the web, it is listed under
/// the agent picker's custom agents and uploads with the session on Start, so the server needs
/// no `agent_install`. A managed sandbox has no create path for an uploaded bundle.
extension NewSessionForm {
  /// The picker id of the unsaved agent.
  static let pendingAgentID = "omnigent.pending-custom-agent"

  /// Whether the unsaved agent is the selection.
  var startsPendingAgent: Bool {
    pendingAgent != nil && selection.agentId == Self.pendingAgentID
  }

  /// Selects a just-created unsaved agent.
  func adoptPendingAgent(_ draft: OmnigentCoreFFI.AgentDraft) {
    pendingAgent = draft
    isSandbox = false
    selection.agentId = Self.pendingAgentID
    selection.model = nil
    selection.reasoningEffort = nil
    selection.approvalMode = nil
    selection.planMode = false
  }

  /// The unsaved agent as a picker row.
  var pendingChoice: OmnigentUIComponents.HarnessChoice? {
    guard let pendingAgent, !isSandbox else { return nil }
    return OmnigentUIComponents.HarnessChoice(
      id: Self.pendingAgentID, name: pendingAgent.name, harness: pendingAgent.harness,
      builtin: false)
  }

  /// The unsaved agent as a catalog row, for the composer's labels.
  var pendingCreationAgent: OmnigentCoreFFI.CreationAgent? {
    guard let pendingAgent, selection.agentId == Self.pendingAgentID else { return nil }
    return OmnigentCoreFFI.CreationAgent(
      id: Self.pendingAgentID, name: pendingAgent.name, harness: pendingAgent.harness,
      description: pendingAgent.description.isEmpty ? nil : pendingAgent.description,
      harnessId: pendingAgent.harness, harnessLabel: pendingAgent.harness,
      supportsCreation: true, supportsModelPreview: false, builtin: false, mine: true,
      changedAt: nil, pickerSection: .custom, isPrimaryHarness: false, pickerRank: 0)
  }

  /// Why the unsaved agent cannot start yet: it needs an online host and a folder.
  func pendingAgentProblem(_ creation: CreationStore) -> String? {
    let host = creation.catalog.value?.hosts.first { $0.hostId == selection.hostId }
    if host?.isAvailable != true { return "Connect this host before starting a session." }
    if selection.workspace.isEmpty { return "Choose the folder the session works in." }
    return nil
  }
}

// MARK: - Nested Composer Drafts

/// What an Add nested agent composer keeps while the user is elsewhere, by source session, so
/// its provisional row reopens it as it was: its choices (host, agent, model, folder, name)
/// and its files. Its text stays in ``CreationStore/composerDrafts``. Kept for the app's run,
/// as the web keeps them for the page load.
final class NestedComposerDrafts {
  private var forms: [String: NewSessionForm] = [:]
  private var files: [String: [PendingAttachment]] = [:]
  /// The files the store held for other composers while a nested one shows.
  private var outside: [PendingAttachment] = []
  /// The nested composer whose files the store holds now.
  private var shown: String?

  /// The composer's form beside `sourceID`: the kept one, or a new one kept from now on.
  func form(for sourceID: String) -> NewSessionForm {
    if let kept = forms[sourceID] { return kept }
    let form = NewSessionForm()
    forms[sourceID] = form
    return form
  }

  /// The composer beside `sourceID` shows: its files take the store's place. Another nested
  /// composer that has not left yet keeps its own; the others' wait for this one to leave.
  func arrive(_ sourceID: String, creation: CreationStore) {
    if let shown, shown != sourceID {
      keep(shown, creation)
    } else if shown == nil {
      outside += creation.takeAttachments()
    }
    creation.restoreAttachments(files.removeValue(forKey: sourceID) ?? [])
    shown = sourceID
  }

  /// The composer beside `sourceID` left: it keeps its files, and the others' come back. A
  /// page that is no nested composer, or not the one shown, changes nothing.
  func leave(_ sourceID: String?, creation: CreationStore?) {
    guard let sourceID, let creation, shown == sourceID else { return }
    keep(sourceID, creation)
    creation.restoreAttachments(outside)
    outside = []
    shown = nil
  }

  private func keep(_ sourceID: String, _ creation: CreationStore) {
    let mine = creation.takeAttachments()
    if forms[sourceID] != nil, !mine.isEmpty { files[sourceID] = mine }
  }

  /// Forgets the composer beside `sourceID`: it was created, or its draft deleted.
  func discard(_ sourceID: String) {
    forms[sourceID] = nil
    files[sourceID] = nil
  }
}

// MARK: - Nest Picker Flow

/// The Nests picker's server search for one session (the web's `NestPickerMenu`): sessions the
/// viewer owns whose title matches, a page at a time, read once typing pauses.
@MainActor
@Observable
final class NestPickerFlow: Identifiable {
  /// Reads a page of title matches after a cursor.
  typealias Search = @MainActor (String, String?) async throws(CoreError) -> SessionSearchPage

  /// The session that moves.
  let session: OmnigentUIComponents.SessionSummary
  /// The typed text; the server is asked once it rests for the debounce.
  var query = "" {
    didSet { if query != oldValue { schedule() } }
  }
  /// What the server found.
  private(set) var results = NestSearchResults()
  @ObservationIgnored private var cursor: String?
  @ObservationIgnored private var pending: Task<Void, Never>?
  @ObservationIgnored private var reading: Task<Void, Never>?
  @ObservationIgnored private let search: Search
  @ObservationIgnored private let isOwned: @MainActor (OmnigentCoreFFI.SessionSummary) -> Bool
  @ObservationIgnored private let debounce: Duration

  nonisolated var id: String { session.id }

  /// Creates the search.
  /// - Parameters:
  ///   - session: The session that moves.
  ///   - debounce: How long typing rests before the server is asked.
  ///   - search: Reads a page of title matches.
  ///   - isOwned: Whether the viewer owns a match; only their own nests are offered.
  init(
    session: OmnigentUIComponents.SessionSummary, debounce: Duration = .milliseconds(300),
    search: @escaping Search, isOwned: @escaping @MainActor (OmnigentCoreFFI.SessionSummary) -> Bool
  ) {
    self.session = session
    self.debounce = debounce
    self.search = search
    self.isOwned = isOwned
  }

  /// Reads the next page of matches, or the page that failed again.
  func more() {
    guard !results.isSearching, results.hasMore || results.failed, !results.query.isEmpty
    else { return }
    read(results.query)
  }

  /// Stops any read; the picker closed.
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
      try? await Task.sleep(for: debounce)
      guard !Task.isCancelled else { return }
      self?.start(text)
    }
  }

  private func start(_ text: String) {
    reading?.cancel()
    cursor = nil
    results = NestSearchResults(query: text)
    if !text.isEmpty { read(text) }
  }

  private func read(_ text: String) {
    let after = cursor
    results.isSearching = true
    results.failed = false
    reading = Task { [weak self] in
      guard let self else { return }
      let outcome: Result<SessionSearchPage, CoreError>
      do throws(CoreError) {
        outcome = .success(try await search(text, after))
      } catch {
        outcome = .failure(error)
      }
      guard !Task.isCancelled, results.query == text else { return }
      results.isSearching = false
      switch outcome {
      case .success(let page):
        results.found += page.sessions.filter(isOwned).map(OmnigentUIComponents.SessionSummary.init)
        cursor = page.nextCursor
        results.hasMore = page.nextCursor != nil
      case .failure:
        results.failed = true
      }
    }
  }
}
