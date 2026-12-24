import Foundation
import Observation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

// MARK: - Nested

struct NestedComposer: Equatable {
  enum Phase: Equatable {
    case loading
    case unavailable
    case sourceUnavailable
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

  var subtitle: String? { source.map { "A new conversation alongside \(Self.title(of: $0))" } }

  static func title(of source: OmnigentCoreFFI.SessionSummary) -> String {
    let title = source.title.trimmedText
    return title.isEmpty || title == "Untitled session" ? "Untitled" : title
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

extension NewSessionForm {
  static let inheritMode = "inherit"
  static let mcpServicesKey = "omnigent:last-mcp-services"
  static let pendingAgentID = "omnigent.pending-custom-agent"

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

  var heading: String { heading(branded: nil) ?? NewSessionPage.defaultHeading }

  func heading(branded: String?) -> String? {
    nested != nil ? NestedComposer.heading : workflowHeading ?? project?.name ?? branded
  }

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
    isSandbox = false
    hostWasChosen = true
    if hostID != selection.hostId { selection.hostId = hostID }
    folder = ""
    worktree = .none
    seededFolderHost = hostID
    applyWorktree()
    if source.workspace.hasPrefix("/") { selectFolder(creation, source.workspace) }
  }

  func enforceNestedPolicy(_ creation: CreationStore) {
    guard let choices = nestedChoices(creation),
      !(isSandbox ? choices.offersNewSandbox : choices.hostIds.contains(selection.hostId))
    else { return }
    snapToSource(creation)
    let selection = selection
    Task { await reloadChoices(creation, selection) }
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

  // MARK: Workflow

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

  var sendsWorkflowWithoutText: Bool {
    if case .run = workflow?.launch { true } else { false }
  }

  func takeWorkflowLaunch(_ creation: CreationStore) -> String? {
    guard let launch = creation.workflowLaunch else { return nil }
    creation.workflowLaunch = nil
    workflow = NewSessionWorkflow(launch: launch)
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
    case nil:
      return (typed, text)
    }
  }

  func clearWorkflow() { workflow = nil }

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

  // MARK: MCP, Completions & Pending Agent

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
    let count = phase == .loaded ? services.filter(\.isSelected).count : mcpServices.count
    return McpLaunchServices(phase: phase, services: services, selectedCount: count)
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
    guard let target = skillsRequest(creation).target,
      let harness = target.harness, harness.hasSuffix("-native") || harness.hasPrefix("native-")
    else { return nil }
    return target
  }

  func applyCompletions(_ launch: LaunchCompletionsStore?, to state: inout ComposerViewState) {
    guard let launch else { return }
    state.slashCommands = launch.skills
    state.slashCommandsNote = launch.skillsNote
    state.mentionCandidates = launch.mentionCandidates
    state.mentionsNote = launch.mentionProblem
    state.mentions = launch.mentions
  }

  var startsPendingAgent: Bool {
    pendingAgent != nil && selection.agentId == Self.pendingAgentID
  }

  func adoptPendingAgent(_ draft: OmnigentCoreFFI.AgentDraft) {
    pendingAgent = draft
    isSandbox = false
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
      harnessId: pendingAgent.harness, harnessLabel: pendingAgent.harness,
      supportsCreation: true, supportsModelPreview: false, builtin: false, mine: true,
      changedAt: nil, pickerSection: .custom, isPrimaryHarness: false, pickerRank: 0)
  }

  func pendingAgentProblem(_ creation: CreationStore) -> String? {
    if selectedHost(creation)?.isAvailable != true {
      return "Connect this host before starting a session."
    }
    return selection.workspace.isEmpty ? "Choose the folder the session works in." : nil
  }
}

// MARK: - Nested Composer Drafts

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
    outside = []
    shown = nil
  }

  private func keep(_ sourceID: String, _ creation: CreationStore) {
    let mine = creation.takeAttachments()
    if forms[sourceID] != nil, !mine.isEmpty { files[sourceID] = mine }
  }

  func discard(_ sourceID: String) {
    forms[sourceID] = nil
    files[sourceID] = nil
  }
}

// MARK: - Nest Picker Flow

@MainActor
@Observable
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
    self.session = session
    self.debounce = debounce
    self.search = search
    self.isOwned = isOwned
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
      if (try? await Task.sleep(for: debounce)) != nil, !Task.isCancelled { self?.start(text) }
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
      do throws(CoreError) { outcome = .success(try await search(text, after)) } catch {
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
