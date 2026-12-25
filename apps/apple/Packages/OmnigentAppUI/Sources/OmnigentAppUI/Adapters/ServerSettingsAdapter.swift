import Foundation
import OmnigentAuthUI
import OmnigentCoreFFI
import OmnigentDeepLinks
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

enum ServerSettingsAdapter {
  static func state(
    _ store: ServerSettingsStore?, servers: [ServerChoice],
    projects: [OmnigentCoreFFI.ProjectSummary] = [], advisor: AdvisorStore? = nil, now: Date = .now
  ) -> ServerSettingsViewState {
    guard let store else { return ServerSettingsViewState(servers: servers, panes: []) }
    let info = store.info.value
    let loads: [CoreError?] = [
      store.info.error, store.members.error, store.policies.error, store.sharing.error,
      store.mcpServices.error, store.connections.error, store.importHosts.error,
      store.archived.error, store.policyRegistry.error,
    ]
    let archived = store.archived.value ?? []
    var state = ServerSettingsViewState(
      servers: servers, panes: panes(info), mcpServices: store.mcpServices.value ?? [],
      connections: store.connections.value ?? [], members: store.members.value ?? [],
      policies: store.policies.value ?? [], sharing: store.sharing.value,
      archived: archived.map { OmnigentUIComponents.SessionSummary($0) },
      hasMoreArchived: store.hasMoreArchived,
      importHosts: store.importHosts.value?.map { SettingChoice(id: $0.hostId, title: $0.name) }
        ?? [], importSources: importSources().map { SettingChoice(id: $0.id, title: $0.title) },
      archiveWorktreeCleanup: info?.archiveWorktreeCleanup ?? false,
      isAdmin: info?.isAdmin ?? false, isLoading: store.info.isLoading || store.archived.isLoading,
      isSaving: store.isSaving,
      errorMessage: (store.error ?? loads.compactMap(\.self).first)?.message)
    state.policyTemplates = store.policyRegistry.value ?? []
    state.account = info.map {
      ServerAccountState(
        userID: $0.userId, isAdmin: $0.isAdmin, canChangePassword: $0.accountsEnabled,
        offersAdminView: $0.adminView, adminViewOn: $0.adminViewOn)
    }
    state.archivedInfo = archived.keyed(by: \.id) {
      ArchivedSessionInfo(
        projectID: projectKey($0), archivedAt: $0.archivedAt ?? $0.updatedAt,
        canDelete: $0.owner == nil || $0.owner == info?.userId)
    }
    (state.archivedProjects, state.selectedArchiveProject, state.archiveProjectRevision) = (
      store.archiveProjects.choices.value?.map(archiveChoice)
        ?? archivedProjects(archived, projects: projects),
      store.archivedProject.map(archiveChoice)?.id, store.archiveProjects.revision
    )
    (state.archiveProjectFailure, state.titleInstructions, state.advisor) = (
      store.archiveProjects.error?.message,
      store.titleInstructions.project(
        loading: .loading, failed: { _ in .failed },
        loaded: { .ready(saved: $0.instructions ?? "", maxChars: Int(clamping: $0.maxChars)) }),
      AdvisorMapping.state(advisor, info: info)
    )
    return state
  }
  static func panes(_ info: ServerSettingsInfo?) -> [ServerSettingsPane] {
    guard let info else { return [.harnesses, .git, .importSessions, .archived] }
    let candidates: [(Bool, ServerSettingsPane)] = [
      (info.accountsEnabled || info.hasLoginSession, .account), (true, .harnesses),
      (info.customAgents, .customAgents), (info.mcpRegistry, .mcp),
      (!info.connections.isEmpty, .integrations), (info.sessionTitleInstructions, .sessions),
      (info.advisor, .advisor), (true, .git), (true, .importSessions),
      ((info.nestedAgents || info.advisor) && (info.isAdmin || info.singleUser), .adminGeneral),
      (info.isAdmin && !info.singleUser, .members), (info.isAdmin, .policies),
      (info.isAdmin && !info.singleUser, .sharing), (true, .archived),
    ]
    return candidates.compactMap { $0.0 ? $0.1 : nil }
  }
  static func archiveChoice(_ project: OmnigentCoreFFI.ProjectSummary) -> SettingChoice {
    SettingChoice(id: project.id ?? "label:\(project.name)", title: project.name)
  }
  private static func archivedProjects(
    _ sessions: [OmnigentCoreFFI.SessionSummary], projects: [OmnigentCoreFFI.ProjectSummary]
  ) -> [SettingChoice] {
    let names = projects.compactMap { project in project.id.map { ($0, project.name) } }.keyed(
      by: \.0, value: \.1)
    var seen: Set<String> = []
    return sessions.compactMap { session -> SettingChoice? in
      guard let key = projectKey(session),
        let title = session.projectId.flatMap({ names[$0] }) ?? session.projectLabel,
        seen.insert(key).inserted
      else { return nil }
      return SettingChoice(id: key, title: title)
    }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
  }
  private static func projectKey(_ session: OmnigentCoreFFI.SessionSummary) -> String? {
    session.projectId ?? session.projectLabel.map { "label:\($0)" }
  }
  static func update(_ change: SharingChange) -> SharingUpdateRecord {
    switch change {
    case .mode(let mode): SharingUpdateRecord(mode: mode)
    case .publicSharing(let enabled): SharingUpdateRecord(publicSharing: enabled)
    case .publicLevel(let level): SharingUpdateRecord(publicMaxLevel: level)
    case .defaultPublic(let value): SharingUpdateRecord(defaultPublicSessions: value)
    case .nestedAgentDestinations(let value): SharingUpdateRecord(nestedAgentDestinations: value)
    }
  }
  static func importSummary(_ result: ImportResultRecord) -> String {
    var parts = ["Imported \(result.imported)"]
    if result.alreadyImported > 0 { parts.append("\(result.alreadyImported) already imported") }
    if result.failed > 0 { parts.append("\(result.failed) failed") }
    let summary = parts.joined(separator: ", ") + "."
    return result.failures.isEmpty
      ? summary : summary + " " + result.failures.prefix(3).joined(separator: "; ")
  }
}
extension ServerSettingsStore {
  func setPolicyEnabled(_ policyID: String?, _ enabled: Bool) async {
    if let policyID { await setPolicyEnabled(policyID, enabled) }
  }
  func deletePolicy(_ policyID: String?) async { if let policyID { await deletePolicy(policyID) } }
}
nonisolated extension SignInPhase {
  init(_ phase: ConnectionPhase, method: SignInOption?) {
    switch phase {
    case .disconnected: self = .disconnected
    case .discovering(let url): self = .discovering(serverUrl: url)
    case .signInRequired(let url, let name, let mode, let methods, let reason):
      self = .signInRequired(
        baseUrl: url, serverName: name, mode: mode, methods: methods,
        reason: reason.map(SignInError.init))
    case .signingIn(let url): self = .signingIn(baseUrl: url, method: method)
    case .awaitingBrowserLogin(let url, let login):
      self = .awaitingBrowserLogin(baseUrl: url, login: login)
    case .connecting(let url): self = .connecting(baseUrl: url)
    case .connected(let server): self = .connected(server: server)
    case .failed(let url, let error): self = .failed(serverUrl: url, error: SignInError(error))
    }
  }
}
nonisolated extension SignInError {
  init(_ error: CoreError) {
    let category: Category
    var (failure, serverReason) = (SignInFailure?.none, String?.none)
    switch error {
    case .InvalidUrl: category = .invalidUrl
    case .Transport: category = .transport
    case .HttpStatus(let status, _): category = .httpStatus(status: status)
    case .Decode: category = .decode
    case .Auth(_, let detailFailure, _, let detail):
      (category, failure, serverReason) = (.auth, detailFailure, detail)
    case .Oidc(_, let detailFailure, _): (category, failure) = (.oidc, detailFailure)
    case .SecureStore: category = .secureStore
    default: category = .other
    }
    self.init(
      category: category, failure: failure, message: error.message, serverReason: serverReason)
  }
}
enum ProjectBoardAdapter {
  struct Board {
    var columns: [ProjectBoardColumn]
    var sessions: [OmnigentCoreFFI.SessionSummary]
    var sessionIDs: Set<String>
  }
  static func board(
    project: ProjectSummary, list: SessionListStore, filter: String, previews: [String: String]
  ) -> Board {
    let (sessions, unread, drafts) = (
      Array(list.sessionsByID.values), list.unreadIDs, list.draftSessionIDs
    )
    let file = { (query: String) in
      projectBoard(
        project: project, sessions: sessions, unreadIds: Array(unread), draftIds: Array(drafts),
        viewerId: list.viewerID, query: query)
    }
    let all = file("")
    let shown = filter.trimmingCharacters(in: .whitespaces).isEmpty ? all : file(filter)
    let memberIDs = Set(all.flatMap(\.cards).flatMap(\.memberIds))
    let (attention, idle) = (list.attentionByID, SessionAttention(state: .idle, requests: 0))
    let columns = shown.map { column in
      ProjectBoardColumn(
        lane: column.lane,
        cards: column.cards.compactMap { card -> ProjectBoardCard? in
          guard let head = list.sessionsByID[card.sessionId] else { return nil }
          let headAttention = attention[head.id] ?? idle
          return ProjectBoardCard(
            session: OmnigentUIComponents.SessionSummary(head, attention: headAttention),
            info: SidebarAdapter.rowInfo(
              head, isOwned: list.isOwned(head), environments: list.hostEnvironments,
              hasDraft: drafts.contains(head.id), lookup: { list.sessionsByID[$0] }),
            memberIDs: card.memberIds, lane: card.lane,
            isUnread: card.memberIds.contains { unread.contains($0) },
            requests: SidebarAdapter.requests(headAttention) ?? 0, preview: previews[head.id])
        })
    }
    return Board(
      columns: columns, sessions: sessions.filter { memberIDs.contains($0.id) },
      sessionIDs: memberIDs)
  }
  static func phase(_ folderID: String, paging: SessionListPaging) -> ProjectBoardPhase {
    if let failure = paging.folderFailures[folderID] { return .failed(message: failure.message) }
    return paging.projects[folderID]?.isLoaded == true ? .loaded : .loading
  }
  static func readMarks(_ card: ProjectBoardCard, unread: Bool, list: SessionListStore) -> [String]
  {
    boardReadMarks(
      card: BoardCard(sessionId: card.id, memberIds: card.memberIDs, lane: card.lane),
      action: unread ? .markUnread : .markRead, unreadIds: Array(list.unreadIDs))
  }
  static func folder(_ project: ProjectSummary) -> SessionProject {
    SessionProject(
      id: projectFolderId(project: project), name: project.name, sessionIds: [],
      projectID: project.id, icon: project.icon, isMuted: project.muted)
  }
}
enum ProjectSettingsAdapter {
  static func settings(_ draft: ProjectSettingsDraft, state: ProjectSettingsViewState)
    -> ProjectSettings
  {
    var resolved = draft.settings
    if !state.hostTakesFolder { resolved.workspace = nil }
    if !state.showsModel { resolved.model = nil }
    if !state.showsEffort { resolved.effort = nil }
    return resolved
  }
  static func modelHost(_ draft: ProjectSettingsDraft, catalog: OmnigentCoreFFI.CreationCatalog?)
    -> String?
  {
    let online = catalog?.hosts.filter(\.isAvailable).map(\.hostId) ?? []
    return draft.hostID.flatMap { online.contains($0) ? $0 : nil } ?? online.first
  }
  static func state(
    projectName: String, settings: CreationLoad<ProjectSettings>,
    catalog: CreationLoad<OmnigentCoreFFI.CreationCatalog>, models: CreationLoad<[ModelChoice]>,
    draft: ProjectSettingsDraft
  ) -> ProjectSettingsViewState {
    var state = ProjectSettingsViewState(
      projectName: projectName,
      phase: settings.project(
        loading: .loading, failed: { .failed($0.message) }, loaded: { _ in .loaded }))
    let sandbox = projectSandboxHostChoice()
    var hosts = (catalog.value?.hosts ?? []).filter(\.isAvailable).map {
      ProjectSettingsChoice(id: $0.hostId, title: $0.name)
    }
    state.browsableHost = hosts.first { $0.id == draft.hostID }
    if catalog.value?.managedSandboxes == true {
      hosts.insert(ProjectSettingsChoice(id: sandbox, title: "Sandbox"), at: 0)
    }
    (state.hosts, state.hostTakesFolder) = (
      keeping(draft.hostID, in: hosts, unavailable: true),
      draft.hostID.map { !$0.hasPrefix(sandbox) } ?? false
    )
    let agents = agentChoices(
      catalog: catalog.value, hostID: state.browsableHost?.id, selectedID: draft.agentID,
      hideUnconfigured: InterfacePreferences.read(InterfacePreferences.hideUnconfiguredHarnessesKey)
    )
    state.agents = keeping(draft.agentID, in: agents, unavailable: true)
    guard draft.agentID != nil else { return state }
    let listed = (models.value ?? []).filter { $0.hidden != true }
    let modelChoices = listed.map { ProjectSettingsChoice(id: $0.value, title: $0.title) }
    (state.showsModel, state.models) = (
      !modelChoices.isEmpty || draft.model != nil,
      keeping(draft.model, in: modelChoices, unavailable: false)
    )
    let model = listed.first { $0.value == draft.model } ?? listed.first { $0.isDefault == true }
    let efforts = (model?.supportedReasoningEfforts ?? []).map {
      ProjectSettingsChoice(id: $0.reasoningEffort, title: $0.reasoningEffort.capitalized)
    }
    (state.showsEffort, state.efforts) = (
      !efforts.isEmpty || draft.effort != nil,
      keeping(draft.effort, in: efforts, unavailable: false)
    )
    return state
  }
  static func agentChoices(
    catalog: OmnigentCoreFFI.CreationCatalog?, hostID: String?, selectedID: String?,
    hideUnconfigured: Bool
  ) -> [ProjectSettingsChoice] {
    guard let catalog else { return [] }
    let reports = catalog.hosts.first { $0.hostId == hostID && $0.isAvailable }?.configuredHarnesses
    let readiness = (reports ?? []).keyed(by: \.harness, value: \.readiness)
    return PickerVisibilityAdapter.shown(
      catalog.agents.filter(\.supportsCreation), selectedID: selectedID
    ).compactMap { agent in
      let report = readiness[agent.harnessId] ?? agent.harness.flatMap { readiness[$0] }
      let notice = report.flatMap {
        harnessPickerNotice(readiness: $0, harness: agent.harness ?? agent.harnessId)
      }
      let blocked = notice?.blocksSelection == true
      if blocked && hideUnconfigured && agent.pickerSection == .harness && agent.id != selectedID {
        return nil
      }
      return ProjectSettingsChoice(
        id: agent.id, title: notice.map { "\(agent.name) (\($0.label))" } ?? agent.name,
        isDisabled: blocked)
    }
  }
  private static func keeping(
    _ stored: String?, in choices: [ProjectSettingsChoice], unavailable: Bool
  ) -> [ProjectSettingsChoice] {
    guard let stored, !choices.contains(where: { $0.id == stored }) else { return choices }
    return choices + [
      ProjectSettingsChoice(id: stored, title: unavailable ? "\(stored) (unavailable)" : stored)
    ]
  }
}
enum AgentTreeAdapter {
  static func state(_ tools: SessionToolsStore, costs: [String: String] = [:]) -> AgentTreeState {
    AgentTreeState(
      nodes: tools.agentTree?.nodes.map { AgentTreeNode($0, costLabel: costs[$0.sessionId]) } ?? [],
      currentID: tools.sessionID, isLoading: tools.agentTree == nil && tools.agentTreeError == nil,
      errorMessage: tools.agentTreeError?.message)
  }
  static func costSource(_ conversation: ConversationStore) -> AgentCostSource {
    AgentCostSource {
      do throws(CoreError) { return .success(try await conversation.agentCostTags()) } catch {
        return .failure(LogReadFailure(message: error.message))
      }
    }
  }
  static func childSignature(_ store: ConversationStore) -> [String] {
    store.sections.filter { $0.id.hasPrefix("child-") }.map {
      "\($0.id):\($0.detail("state") ?? "")"
    }
  }
}
struct AgentTreePanelHost: PageAdapter {
  let conversation: ConversationStore
  let open: @MainActor (String) -> Void
  var refreshInterval: Duration = .seconds(15)
  var local = NativeValue.local((tags: [String: String](), isSupported: true))
  var identity: AnyHashable { ObjectIdentifier(conversation) }
  func render(in page: PageAdapterContent<Self>) {
    let costs = page.context.offersSessionOverview
    page.show(
      AgentTreePanel(
        state: AgentTreeAdapter.state(conversation.tools, costs: costs ? local.value.tags : [:]),
        actions: AgentTreeActions(open: open, refresh: asyncAction { await load(costs: costs) })))
    page.load("tree", key: AgentTreeAdapter.childSignature(conversation) + [String(costs)]) {
      await load(costs: costs)
    }
    page.poll("poll", key: costs, every: refreshInterval, immediately: false) {
      await load(costs: costs)
    }
  }
  private func load(costs: Bool) async {
    await conversation.tools.loadAgentTree()
    guard costs, local.value.isSupported, !Task.isCancelled else { return }
    do {
      let read = try await conversation.agentCostTags()
      guard !Task.isCancelled else { return }
      if let tags = read { local.value.tags = tags } else { local.value.isSupported = false }
    } catch {}
  }
}
extension AnswerSessionDirectory {
  init(list: SessionListStore, current: String) {
    let eligible: @MainActor @Sendable (OmnigentCoreFFI.SessionSummary) -> AnswerSession? = { row in
      guard row.id != current, !row.id.hasPrefix("temp:"), !row.isArchived,
        row.configuration?.parentId == nil
      else { return nil }
      return AnswerSession(id: row.id, title: row.title)
    }
    self.init(
      loaded: { list.sessionsByID.values.sortedNewestFirst.compactMap(eligible) },
      search: { query in
        (try? await list.searchTitles(query, after: nil, limit: 50))?.sessions.compactMap(eligible)
          ?? []
      })
  }
}
struct ForkContext: Equatable {
  let source: OmnigentCoreFFI.SessionSummary
  let upToResponseID: String?
  let kind: ForkViewState.Kind
}
enum ForkAdapter {
  static func state(
    context: ForkContext, plan: ForkPlan, models: [ModelChoice] = [], isForking: Bool,
    errorMessage: String?
  ) -> ForkViewState {
    var (modes, harnessNames) = (
      [String: [OmnigentUIComponents.ApprovalModeOption]](), [String: String]()
    )
    for agent in plan.agents {
      if let menu = creationApprovalModeMenu(agent: agent) {
        (modes[agent.id], harnessNames[agent.id]) = (
          ComposerAdapter.approvalModes(menu).options, menu.harness
        )
      }
    }
    var options = ForkOptions(
      hosts: plan.hosts, offersSandbox: plan.offersSandbox,
      models: NewSessionAdapter.models(models), approvalModes: modes)
    (options.sourceHostID, options.sourceSandboxProvider, options.harnessNames) = (
      plan.hostId, plan.sourceSandboxProvider, harnessNames
    )
    options.originalApprovalMode = context.source.configuration?.approvalMode
    if context.kind == .anotherDirectory { options.offersSandbox = false }
    var state = ForkViewState(
      id: "fork-\(context.source.id)-\(context.upToResponseID ?? "all")", kind: context.kind,
      agents: plan.agents, agentID: plan.agentId,
      directory: context.kind == .anotherDirectory ? "" : plan.directory, isForking: isForking,
      errorMessage: errorMessage, startUnavailableReason: plan.startUnavailableReason)
    (state.options, state.needsDestination) = (
      options, plan.isCoding || context.kind == .anotherDirectory
    )
    if !context.source.title.isEmpty { state.namePlaceholder = "Fork of \(context.source.title)" }
    return state
  }
  static func request(context: ForkContext, plan: ForkPlan, choices: ForkChoices) -> ForkRequest {
    let forkStart: ForkStart? =
      if choices.start, !choices.isSandbox, let hostID = choices.hostID ?? plan.hostId {
        ForkStart(
          hostId: hostID, workspace: choices.directory, branch: choices.branch.trimmedNonEmpty)
      } else { nil }
    return ForkRequest(
      sourceId: context.source.id, upToResponseId: context.upToResponseID,
      agentId: choices.agentID == plan.agentId ? nil : choices.agentID,
      title: choices.title.trimmedNonEmpty, start: forkStart,
      sandbox: choices.isSandbox
        ? ForkSandbox(provider: choices.sandboxProvider, workspaces: nil) : nil,
      model: choices.model, reasoningEffort: choices.effort, approvalMode: choices.approvalMode,
      agent: choices.approvalMode == nil ? nil : plan.agents.first { $0.id == choices.agentID })
  }
  static func forkPoint(_ row: OmnigentUIComponents.Row) -> String? {
    row.role == .assistant && !row.isStreaming && !row.isEphemeral ? row.responseId : nil
  }
}
@MainActor enum ShareAdapter {
  static let restricted = "Restricted"
  static let anyoneWithLink = "Anyone with the link can view"
  static let anyoneCanEdit = "Anyone with the link can edit"
  static func unavailableReason(_ pages: ServerPages?) -> String? {
    pages?.sharingDisabled == true
      ? automationShareDisabledReason(sharingDisabled: true, shareable: true, canClone: false) : nil
  }
  static func unavailableReason(_ pages: ServerPages?, automation: Automation) -> String? {
    automationShareDisabledReason(
      sharingDisabled: pages?.sharingDisabled == true, shareable: automation.shareable,
      canClone: pages?.automationClone == true)
  }
  static func offered(_ pages: ServerPages?) -> Bool {
    pages.map { $0.sharing || $0.sharingDisabled } ?? false
  }
  static func state(_ store: ShareStore, link: URL?) -> ShareViewState {
    let grants = (store.grants.value ?? []).filter { !$0.isOwner && $0.userId != publicGrantee() }
    let policy = store.policy
    let blockedReason: String? =
      if policy?.sharingRestricted == true,
        let workspace = store.workspaceFiles?.workspace ?? store.workspace,
        workspaceSharingBlocked(workspace: workspace)
      {
        "This session's working directory (a home or root directory) cannot be shared on this Omnigent server."
      } else { nil }
    let offersPublic = (policy?.publicSharing ?? true) && blockedReason == nil
    var options = offersPublic || store.isPublic ? [restricted, anyoneWithLink] : [restricted]
    if (offersPublic && policy?.publicEdit == true && policy?.sharingReadOnly != true)
      || store.publicLevel == 2
    {
      options.append(anyoneCanEdit)
    }
    var state = ShareViewState(
      generalAccessOptions: options,
      generalAccess: store.publicLevel == nil
        ? restricted : (store.publicLevel == 1 ? anyoneWithLink : anyoneCanEdit),
      grants: grants.map {
        ShareGrant(id: $0.userId, principal: $0.userId, role: $0.level >= 2 ? .edit : .read)
      }, link: link, isSaving: store.isSaving || store.grants.isLoading,
      errorMessage: store.error?.message ?? store.grants.errorMessage)
    if policy?.sharingReadOnly == true { (state.roles, state.isReadOnlySharing) = ([.read], true) }
    (state.mobileLink, state.blockedReason, state.managedBy, state.workspaceFiles) = (
      link.flatMap { OmnigentDeepLinks.DeepLinkRoute.mobileShareURL(session: $0) }, blockedReason,
      store.managedBy.map { $0.name.isEmpty ? "Automation" : $0.name },
      store.workspaceFiles?.enabled ?? false
    )
    return state
  }
  static func actions(_ store: ShareStore, openAutomation: (@MainActor (String) -> Void)? = nil)
    -> ShareActions
  {
    let level: (ShareGrant.Role) -> UInt8 = { $0 == .edit ? 2 : 1 }
    var actions = ShareActions(
      setGeneralAccess: asyncAction {
        await store.setPublicLevel($0 == anyoneWithLink ? 1 : ($0 == anyoneCanEdit ? 2 : nil))
      }, addGrant: asyncAction { await store.grant($0, level: level($1)) },
      setRole: asyncAction { await store.grant($0.principal, level: level($1)) },
      removeGrant: asyncAction { await store.revoke($0.principal) })
    if let openAutomation, let id = store.managedBy?.id {
      actions.openManagingAutomation = { openAutomation(id) }
    }
    if store.workspaceFiles?.workspace != nil {
      actions.setWorkspaceFiles = asyncAction(store.setWorkspaceFiles)
    }
    if let workspace = store.workspaceFiles?.workspace, store.workspaceFilesError == nil,
      store.grants.value != nil,
      !(store.policy?.sharingRestricted == true && workspaceSharingBlocked(workspace: workspace))
    {
      actions.prepareMobileFile = {
        guard !store.isSaving else { return false }
        if store.workspaceFiles?.enabled == true { return true }
        await store.setWorkspaceFiles(true)
        return store.error == nil && store.workspaceFilesError == nil
          && store.workspaceFiles?.enabled == true
      }
    }
    return actions
  }
}
enum ExecutionLogsAdapter {
  static func source(_ store: ConversationStore) -> ExecutionLogSource {
    let children = store.sections.filter { $0.id.hasPrefix("child-") }.map {
      ExecutionLogSource.Session(
        id: $0.sessionId ?? String($0.id.dropFirst("child-".count)), title: $0.title, isMain: false)
    }
    return ExecutionLogSource(
      sessions: [ExecutionLogSource.Session(id: store.sessionID, title: "main", isMain: true)]
        + children,
      read: { sessionID, cursor in
        do throws(CoreError) {
          let page = try await store.executionLogPage(of: sessionID, after: cursor)
          return .success(
            ExecutionLogPage(
              items: page.items.map {
                ExecutionLogItem(id: $0.id, compact: $0.compact, pretty: $0.pretty)
              }, next: page.next))
        } catch { return .failure(LogReadFailure(message: error.message)) }
      }, isRunning: { store.isRunning },
      stream: { sessionID, after in
        store.streamLog(of: sessionID, after: after).map {
          ExecutionStreamEvent(
            index: $0.index,
            receivedAt: Date(timeIntervalSince1970: TimeInterval($0.receivedAtMs) / 1_000),
            compact: $0.compact, pretty: $0.pretty)
        }
      })
  }
}
@MainActor enum BrowserTargetAdapter {
  static func state(_ panel: SessionPanelStore?, isShared: Bool) -> BrowserTargetState? {
    guard let panel, panel.offersAgentBrowser, let target = panel.browserTarget else { return nil }
    let choice: BrowserTargetChoice =
      switch target {
      case .auto: .auto
      case .local: .local
      case .remote: .remote
      }
    return BrowserTargetState(
      choice: choice, localUnavailableReason: isShared ? BrowserTargetState.ownerOnly : nil)
  }
  static func chooser(_ panel: SessionPanelStore?, report: @escaping @MainActor (String) -> Void)
    -> (@MainActor (BrowserTargetChoice) -> Void)?
  {
    guard let panel, panel.offersAgentBrowser else { return nil }
    return asyncAction { choice in
      let target: BrowserTarget =
        switch choice {
        case .auto: .auto
        case .local: .local
        case .remote: .remote
        }
      if let error = await panel.setBrowserTarget(target) {
        let message =
          if case .Session(.forbidden, _, _, _, _) = error {
            BrowserTargetState.ownerOnly
          } else { error.message }
        report(message)
      }
    }
  }
}
enum TerminalAdapter {
  static func status(_ harness: HarnessTerminal) -> OmnigentUIComponents.TerminalStatus {
    switch harness {
    case .notTerminalFirst: .none
    case .startingUp: .startingUp(stage: nil)
    case .unavailable: .sandboxOffline
    case .ready: .ready
    }
  }
}
enum TasksAdapter {
  private static let todoStatuses: [(String, NativeTaskStatus)] = [
    ("completed", .completed), ("in progress", .inProgress), ("pending", .pending),
  ]
  struct Routes {
    var showRow: @MainActor (String) -> Void
    var report: @MainActor (String) -> Void
  }
  struct Workflows {
    var store: WorkflowsStore
    var sharing: Bool
    var openSession: (@MainActor (String) -> Void)?
  }
  static func nativeTasks(_ sections: [OmnigentCoreFFI.EventSection]) -> [NativeTask] {
    (sections.first { $0.id == "todos" }?.details ?? []).compactMap { detail in
      let parts = detail.title.split(separator: ":", maxSplits: 1)
      guard parts.count == 2,
        let status = todoStatuses.first(where: { $0.0 == parts[0].lowercased() })?.1
      else { return nil }
      return NativeTask(
        id: detail.id, content: String(parts[1].dropFirst()), status: status,
        activeForm: status == .inProgress ? detail.text : nil)
    }
  }
  static func markerRows(_ rows: [OmnigentCoreFFI.Row]) -> [String: String] {
    var found: [String: String] = [:]
    for row in rows {
      if let activity = row.activity, activity.kind == .taskMarker,
        let marker = activity.details.first(where: { $0.id == "marker" })?.text
      {
        found[marker] = row.id
      }
    }
    return found
  }
  static func awaitsUser(_ conversation: ConversationStore) -> Bool {
    conversation.decisions.pending.contains {
      $0.phase != "workflow_request_input"
        && ($0.targetSessionId.isEmpty || $0.targetSessionId == conversation.sessionID)
    }
  }
  static func isWorking(_ conversation: ConversationStore, summary: OmnigentCoreFFI.SessionSummary?)
    -> Bool
  {
    let background =
      conversation.sections.first { $0.id == "status" }?.details.first { $0.id == "background" }
      .flatMap { Int($0.text) } ?? 0
    let launching =
      SandboxAdapter.launchNote(conversation.header?.sandboxLaunch).map { $0.standing != .failed }
      ?? false
    return conversation.isRunning || background > 0 || launching
      || summary.map { $0.status == .running || $0.backgroundWorkRunning } == true
  }
  static func view(
    tasks: SessionTasksStore?, conversation: ConversationStore,
    summary: OmnigentCoreFFI.SessionSummary?
  ) -> TasksView? {
    let (native, supported) = (nativeTasks(conversation.sections), keepsJournal(tasks))
    guard supported || !native.isEmpty else { return nil }
    let working = isWorking(conversation, summary: summary)
    return tasksView(
      entries: supported ? tasks?.entries ?? [] : [], nativeTasks: native,
      nativeMarkers: Array(markerRows(conversation.rows).keys.filter { $0.hasPrefix("todo-") }),
      context: TasksContext(
        sessionWorking: working, awaitingUser: awaitsUser(conversation),
        canSend: !ComposerAdapter.isReadOnly(conversation), journalRead: journalRead(tasks),
        stopping: tasks?.isPlanStopping(working: working, latest: conversation.latestRequest)
          ?? false))
  }
  static func content(
    tasks: SessionTasksStore?, conversation: ConversationStore,
    summary: OmnigentCoreFFI.SessionSummary?, routes: Routes
  ) -> TasksPanelContent {
    guard let view = view(tasks: tasks, conversation: conversation, summary: summary) else {
      return TasksPanelContent(state: .empty)
    }
    let panelState: TasksPanelState =
      if keepsJournal(tasks), let journal = tasks?.journal {
        switch journal {
        case .failed(let error): .failed("Couldn't load the session's tasks. \(error.message)")
        case .idle, .loading: .loading
        case .unsupported, .loaded: view.rows.isEmpty ? .empty : .loaded(view)
        }
      } else { view.rows.isEmpty ? .empty : .loaded(view) }
    var content = TasksPanelContent(state: panelState, markerRows: markerRows(conversation.rows))
    (content.taskToShow, content.showInChat) = (tasks?.taskToShow, routes.showRow)
    content.shown = { tasks?.taskToShow = nil }
    content.retry = asyncAction { await tasks?.retry() }
    let send: @MainActor (String) -> Void = { message in
      if let reason = blockedReason(conversation) { return routes.report(reason) }
      Task { await conversation.composer.sendTaskMessage(message) }
    }
    let stop: @MainActor () -> Void = {
      if let reason = blockedReason(conversation) { return routes.report(reason) }
      let started = tasks?.beginPlanStop(latest: conversation.latestRequest)
      Task {
        let taken = await conversation.composer.sendTaskMessage(stopPlanMessage(planName: nil))
        if let started { tasks?.planStopDelivered(started, taken: taken) }
      }
    }
    content.perform = { action, row in
      switch action {
      case .stop: stop()
      case .run, .`continue`, .proceed, .retry:
        if let message = taskActionMessage(action: action, taskName: row.name) { send(message) }
      }
    }
    content.stop = stop
    content.continuePlan = { send(continuePlanMessage(planName: view.planName)) }
    return content
  }
  static func blockedReason(_ conversation: ConversationStore) -> String? {
    awaitsUser(conversation)
      ? "Answer the agent's question first." : ComposerAdapter.availability(conversation).reason
  }
  static func keepsJournal(_ tasks: SessionTasksStore?) -> Bool {
    switch tasks?.journal {
    case .loading, .loaded, .failed: true
    case .idle, .unsupported, nil: false
    }
  }
  static func showsTab(tasks: SessionTasksStore?, conversation: ConversationStore) -> Bool {
    keepsJournal(tasks) || !nativeTasks(conversation.sections).isEmpty
  }
  static func listedTasks(tasks: SessionTasksStore?, conversation: ConversationStore) -> ListedTasks
  {
    let (native, supported) = (nativeTasks(conversation.sections), keepsJournal(tasks))
    guard supported || !native.isEmpty else { return .hidden }
    let view = tasksView(
      entries: supported ? tasks?.entries ?? [] : [], nativeTasks: native, nativeMarkers: [],
      context: TasksContext(
        sessionWorking: false, awaitingUser: false, canSend: false, journalRead: journalRead(tasks))
    )
    return .shown(Set(view.rows.map(\.id)))
  }
  @discardableResult static func point(
    _ links: TaskMarkerLinks, tasks: SessionTasksStore?, conversation: ConversationStore,
    showTasks: @escaping @MainActor () -> Void
  ) -> TaskMarkerLinks {
    links.listed = { listedTasks(tasks: tasks, conversation: conversation) }
    links.open = { task in
      tasks?.taskToShow = task
      showTasks()
    }
    return links
  }
  private static func journalRead(_ tasks: SessionTasksStore?) -> Bool {
    if case .failed? = tasks?.journal { return false }
    return true
  }
  static func tasksKnown(_ tasks: SessionTasksStore?, conversation: ConversationStore) -> Bool {
    guard conversation.header != nil else { return false }
    guard let journal = tasks?.journal else { return true }
    return journal != .idle && journal != .loading
  }
  static func preview(
    tasks: SessionTasksStore?, conversation: ConversationStore,
    summary: OmnigentCoreFFI.SessionSummary?
  ) -> ChatTasksPreviewState? {
    guard tasks?.journal != .loading,
      let view = view(tasks: tasks, conversation: conversation, summary: summary),
      !view.rows.isEmpty
    else { return nil }
    return ChatTasksPreviewState(
      finished: Int(view.finished), total: view.rows.count, text: view.preview,
      planName: view.planName)
  }
  static func hasTasks(_ tasks: SessionTasksStore?, conversation: ConversationStore) -> Bool {
    if case .shown(let ids) = listedTasks(tasks: tasks, conversation: conversation) {
      return !ids.isEmpty
    }
    return false
  }
  static func addWorkflows(
    to content: inout TasksPanelContent, tasks: SessionTasksStore?, conversation: ConversationStore,
    summary: OmnigentCoreFFI.SessionSummary?, workflows: Workflows?
  ) {
    let (composer, readOnly) = (conversation.composer, ComposerAdapter.isReadOnly(conversation))
    let blocked: @MainActor () -> String? = { blockedReason(conversation) }
    guard case .loaded(let list) = content.state else {
      if content.state == .empty, !readOnly, let workflows {
        content.runWorkflow = WorkflowComposerAdapter.runSource(
          composer: composer, store: workflows.store, sharing: workflows.sharing,
          blockedReason: blocked)
      }
      return
    }
    guard list.fromPlan, let entries = tasks?.entries else { return }
    let steps = journalPlanSteps(entries: entries)
    if !steps.isEmpty {
      content.graph = WorkflowGraphState(
        steps: steps,
        runSteps: list.rows.map {
          RunStep(
            id: $0.id, number: $0.number, name: $0.name, state: $0.state, goal: $0.goal,
            action: nil, actionTitle: nil)
        })
    }
    if !readOnly {
      content.saveAsWorkflow = WorkflowComposerAdapter.saveSource(
        composer: composer, offered: workflows != nil, planName: list.planName,
        workflowID: list.workflowId, blockedReason: blocked)
    }
    guard let workflows, let workflowID = list.workflowId else { return }
    let (store, sessionID) = (workflows.store, conversation.sessionID)
    content.loadWorkflowRun = {
      await store.loadSessionRun(workflowID: workflowID, sessionID: sessionID)
    }
    let key = WorkflowsStore.sessionRunKey(workflowID: workflowID, sessionID: sessionID)
    guard let run = store.sessionRuns[key], !run.descendantRuns.isEmpty else { return }
    content.workflowRun = WorkflowsMapping.run(
      run, owned: run.workflowName != nil, store: store, stopping: store.stoppingRuns)
    var actions = WorkflowDetailActions()
    actions.openSession = workflows.openSession
    actions.runControl = asyncAction { runID, control in
      guard let target = store.descendants(of: run).first(where: { $0.id == runID }) else { return }
      switch control {
      case .stop: await store.stop(target, planName: target.workflowName, workflowID: workflowID)
      case .play:
        await store.continuePlan(target, planName: target.workflowName, workflowID: workflowID)
      case .stopping: break
      }
    }
    actions.loadMoreDescendants = asyncAction { _ in
      await store.loadMoreDescendants(of: run, workflowID: workflowID)
    }
    content.workflowRunActions = actions
  }
}
final class TasksTabOnOpen {
  private var opened: String?
  private let ready = NativeObservation()
  func update(_ input: ConversationContainer, in context: NativeViewContext) {
    let store = input.conversation
    guard opened != store.sessionID else { return }
    ready.bind {
      TasksAdapter.tasksKnown(input.tasks, conversation: store)
    } update: { [weak self] known in
      guard let self, known, opened != store.sessionID else { return }
      opened = store.sessionID
      ready.cancel()
      guard AppPlatform.isMac || context.layoutWidth != .compact else { return }
      if TasksAdapter.hasTasks(input.tasks, conversation: store) { input.showTasks() }
    }
  }
  func stop() { ready.cancel() }
}
