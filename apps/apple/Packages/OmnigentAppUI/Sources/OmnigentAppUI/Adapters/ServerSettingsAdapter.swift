import Foundation
import OmnigentAuthUI
import OmnigentCoreFFI
import OmnigentStores
import OmnigentUIComponents

/// Builds the Settings window's server settings from a ``ServerSettingsStore``.
enum ServerSettingsAdapter {
  /// The view state.
  static func state(
    _ store: ServerSettingsStore?, servers: [ServerChoice],
    projects: [OmnigentCoreFFI.ProjectSummary] = [], advisor: AdvisorStore? = nil,
    now: Date = .now
  ) -> ServerSettingsViewState {
    guard let store else { return ServerSettingsViewState(servers: servers, panes: []) }
    var state = baseState(store, servers: servers)
    let info = store.info.value
    state.account = info.map {
      ServerAccountState(
        userID: $0.userId, isAdmin: $0.isAdmin, canChangePassword: $0.accountsEnabled,
        offersAdminView: $0.adminView, adminViewOn: $0.adminViewOn)
    }
    let archived = store.archived.value ?? []
    state.archivedInfo = Dictionary(
      archived.map { ($0.id, archivedInfo($0, userID: info?.userId)) },
      uniquingKeysWith: { first, _ in first })
    state.archivedProjects =
      store.archiveProjects.choices.value?.map(archiveChoice)
      ?? archivedProjects(archived, projects: projects)
    state.selectedArchiveProject = store.archivedProject.map(archiveChoice)?.id
    state.archiveProjectRevision = store.archiveProjects.revision
    state.archiveProjectFailure = store.archiveProjects.error?.message
    state.titleInstructions = titleInstructions(store.titleInstructions)
    state.advisor = AdvisorMapping.state(advisor, info: info)
    return state
  }

  /// The Sessions pane's title instructions: loading until the first read answers.
  static func titleInstructions(_ load: CreationLoad<SessionTitleInstructionsRecord>)
    -> TitleInstructionsState
  {
    switch load {
    case .loaded(let saved):
      .ready(saved: saved.instructions ?? "", maxChars: Int(clamping: saved.maxChars))
    case .failed: .failed
    case .idle, .loading: .loading
    }
  }

  private static func baseState(_ store: ServerSettingsStore, servers: [ServerChoice])
    -> ServerSettingsViewState
  {
    let info = store.info.value
    let loads: [CoreError?] = [
      store.info.error, store.members.error, store.policies.error, store.sharing.error,
      store.mcpServices.error, store.connections.error, store.importHosts.error,
      store.archived.error, store.policyRegistry.error,
    ]
    var state = ServerSettingsViewState(
      servers: servers, panes: panes(info),
      mcpServices: store.mcpServices.value ?? [],
      connections: store.connections.value ?? [],
      members: store.members.value ?? [],
      policies: store.policies.value ?? [],
      sharing: store.sharing.value.map(SharingViewState.init),
      archived: store.archived.value?.map { OmnigentUIComponents.SessionSummary($0) } ?? [],
      hasMoreArchived: store.hasMoreArchived,
      importHosts: store.importHosts.value?.map { SettingChoice(id: $0.hostId, title: $0.name) }
        ?? [],
      importSources: importSources().map { SettingChoice(id: $0.id, title: $0.title) },
      archiveWorktreeCleanup: info?.archiveWorktreeCleanup ?? false,
      isAdmin: info?.isAdmin ?? false,
      isLoading: store.info.isLoading || store.archived.isLoading,
      isSaving: store.isSaving,
      errorMessage: (store.error ?? loads.compactMap(\.self).first)?.message)
    state.policyTemplates = store.policyRegistry.value ?? []
    return state
  }

  static func inviteLink(_ invite: MemberInvite) -> MemberInvite { invite }

  /// The panes `info` offers, in order.
  static func panes(_ info: ServerSettingsInfo?) -> [ServerSettingsPane] {
    guard let info else { return [.harnesses, .git, .importSessions, .archived] }
    var panes: [ServerSettingsPane] = []
    // Any sign-in with a session to end (password or SSO) shows who you are and Sign out.
    if info.accountsEnabled || info.hasLoginSession { panes.append(.account) }
    panes.append(.harnesses)
    // As on the web, Custom Agents shows wherever the server installs agents (`agent_install`).
    if info.customAgents { panes.append(.customAgents) }
    if info.mcpRegistry { panes.append(.mcp) }
    if !info.connections.isEmpty { panes.append(.integrations) }
    if info.sessionTitleInstructions { panes.append(.sessions) }
    if info.advisor { panes.append(.advisor) }
    panes += [.git, .importSessions]
    panes += adminPanes(info)
    panes.append(.archived)
    return panes
  }

  /// The Admin group's panes `info` offers, in order.
  private static func adminPanes(_ info: ServerSettingsInfo) -> [ServerSettingsPane] {
    var panes: [ServerSettingsPane] = []
    // As the web's Admin › General: admins and a single-user owner pick where nested agents
    // start and manage Omni Advisor.
    if info.nestedAgents || info.advisor, info.isAdmin || info.singleUser {
      panes.append(.adminGeneral)
    }
    // Members and Sharing mean nothing without other users.
    if info.isAdmin, !info.singleUser { panes.append(.members) }
    if info.isAdmin { panes.append(.policies) }
    if info.isAdmin, !info.singleUser { panes.append(.sharing) }
    return panes
  }

  /// An archived session's project key, archive time and whether the caller may delete it (only
  /// their own; an unreported owner is the caller).
  static func archivedInfo(_ session: OmnigentCoreFFI.SessionSummary, userID: String?)
    -> ArchivedSessionInfo
  {
    ArchivedSessionInfo(
      projectID: projectKey(session), archivedAt: session.archivedAt ?? session.updatedAt,
      canDelete: session.owner == nil || session.owner == userID)
  }

  static func archiveChoice(_ project: OmnigentCoreFFI.ProjectSummary) -> SettingChoice {
    SettingChoice(id: project.id ?? "label:\(project.name)", title: project.name)
  }

  /// The projects the archived sessions are filed in, by name.
  static func archivedProjects(
    _ sessions: [OmnigentCoreFFI.SessionSummary], projects: [OmnigentCoreFFI.ProjectSummary]
  ) -> [SettingChoice] {
    let names = Dictionary(
      projects.compactMap { project in project.id.map { ($0, project.name) } },
      uniquingKeysWith: { first, _ in first })
    var seen = Set<String>()
    let choices = sessions.compactMap { session -> SettingChoice? in
      guard let key = projectKey(session),
        let title = session.projectId.flatMap({ names[$0] }) ?? session.projectLabel,
        seen.insert(key).inserted
      else { return nil }
      return SettingChoice(id: key, title: title)
    }
    return choices.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
  }

  /// A first-class project's id, or a legacy label project's name under its own prefix.
  private static func projectKey(_ session: OmnigentCoreFFI.SessionSummary) -> String? {
    session.projectId ?? session.projectLabel.map { "label:\($0)" }
  }

  /// The SharingUpdate for one change.
  static func update(_ change: SharingChange) -> SharingUpdateRecord {
    switch change {
    case .mode(let mode): SharingUpdateRecord(mode: mode)
    case .publicSharing(let enabled): SharingUpdateRecord(publicSharing: enabled)
    case .publicLevel(let level): SharingUpdateRecord(publicMaxLevel: level)
    case .defaultPublic(let value): SharingUpdateRecord(defaultPublicSessions: value)
    case .nestedAgentDestinations(let value): SharingUpdateRecord(nestedAgentDestinations: value)
    }
  }

  /// One line for an import's tally.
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
  /// Ignores read-only config-file policies whose `DefaultPolicyRecord.id` is `nil`.
  func setPolicyEnabled(_ policyID: String?, _ enabled: Bool) async {
    guard let policyID else { return }
    await setPolicyEnabled(policyID, enabled)
  }

  /// Ignores read-only config-file policies whose `DefaultPolicyRecord.id` is `nil`.
  func deletePolicy(_ policyID: String?) async {
    guard let policyID else { return }
    await deletePolicy(policyID)
  }
}

extension CreationLoad {
  /// The load's failure.
  var error: CoreError? {
    if case .failed(let error) = self { return error }
    return nil
  }

  /// In flight.
  var isLoading: Bool {
    if case .loading = self { return true }
    return false
  }
}

// MARK: - Auth Adapters

nonisolated extension SignInPhase {
  /// The phase for `phase`.
  /// - Parameters:
  ///   - phase: The core's phase.
  ///   - method: The sign-in this app started, so a password sign-in keeps its form on screen.
  init(_ phase: ConnectionPhase, method: SignInOption?) {
    switch phase {
    case .disconnected:
      self = .disconnected
    case .discovering(let serverUrl):
      self = .discovering(serverUrl: serverUrl)
    case .signInRequired(let baseUrl, let serverName, let mode, let methods, let reason):
      self = .signInRequired(
        baseUrl: baseUrl, serverName: serverName, mode: mode, methods: methods,
        reason: reason.map(SignInError.init))
    case .signingIn(let baseUrl):
      self = .signingIn(baseUrl: baseUrl, method: method)
    case .awaitingBrowserLogin(let baseUrl, let login):
      self = .awaitingBrowserLogin(baseUrl: baseUrl, login: login)
    case .connecting(let baseUrl):
      self = .connecting(baseUrl: baseUrl)
    case .connected(let server):
      self = .connected(server: server)
    case .failed(let serverUrl, let error):
      self = .failed(serverUrl: serverUrl, error: SignInError(error))
    }
  }
}

nonisolated extension SignInError {
  /// The UI's view of a core failure: the variant, the auth failure and the core's message.
  /// - Parameter error: The core error.
  init(_ error: CoreError) {
    let category: Category
    var failure: SignInFailure?
    var serverReason: String?
    switch error {
    case .InvalidUrl: category = .invalidUrl
    case .Transport: category = .transport
    case .HttpStatus(let status, _): category = .httpStatus(status: status)
    case .Decode: category = .decode
    case .Auth(_, let authFailure, _, let detail):
      category = .auth
      failure = authFailure
      serverReason = detail
    case .Oidc(_, let authFailure, _):
      category = .oidc
      failure = authFailure
    case .SecureStore: category = .secureStore
    default: category = .other
    }
    self.init(
      category: category, failure: failure, message: error.message, serverReason: serverReason)
  }
}

// MARK: - Project Board

/// Builds a project board's state from the session list. Which sessions are on the board, their
/// lanes, the family cards, the filter and what a drop does are the core's (`projectBoard`,
/// `boardDropAction`, `boardReadMarks`); this maps them to the page's records.
enum ProjectBoardAdapter {
  /// The board as the core files it now.
  struct Board {
    /// The lanes left to right, filtered.
    var columns: [ProjectBoardColumn]
    /// Every session on the board, filter aside, for its arrivals.
    var sessions: [OmnigentCoreFFI.SessionSummary]
    /// Their ids.
    var sessionIDs: Set<String>
  }

  /// `project`'s board from the loaded sessions, with each card's preview from `previews`.
  /// - Parameters:
  ///   - project: The project.
  ///   - list: The session list.
  ///   - filter: The filter's text.
  ///   - previews: Reply previews by session id.
  /// - Returns: The board.
  static func board(
    project: ProjectSummary, list: SessionListStore, filter: String, previews: [String: String]
  ) -> Board {
    let sessions = Array(list.sessionsByID.values)
    let unread = list.unreadIDs
    let drafts = list.draftSessionIDs
    let file = { (query: String) in
      projectBoard(
        project: project, sessions: sessions, unreadIds: Array(unread), draftIds: Array(drafts),
        viewerId: list.viewerID, query: query)
    }
    let all = file("")
    let shown = filter.trimmingCharacters(in: .whitespaces).isEmpty ? all : file(filter)
    let memberIDs = Set(all.flatMap(\.cards).flatMap(\.memberIds))
    let attention = list.attentionByID
    let idle = SessionAttention(state: .idle, requests: 0)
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

  /// Where the board's sessions stand: its folder's first page loading, failed or read.
  static func phase(_ folderID: String, paging: SessionListPaging) -> ProjectBoardPhase {
    if let failure = paging.folderFailures[folderID] { return .failed(message: failure.message) }
    return paging.projects[folderID]?.isLoaded == true ? .loaded : .loading
  }

  /// The sessions whose read state a card's Mark as read (`unread` false) or Mark as unread
  /// changes: every unread member, or the head.
  static func readMarks(_ card: ProjectBoardCard, unread: Bool, list: SessionListStore)
    -> [String]
  {
    boardReadMarks(
      card: BoardCard(sessionId: card.id, memberIds: card.memberIDs, lane: card.lane),
      action: unread ? .markUnread : .markRead, unreadIds: Array(list.unreadIDs))
  }

  /// A project as the board names it: its folder.
  static func folder(_ project: ProjectSummary) -> SessionProject {
    SessionProject(
      id: projectFolderId(project: project), name: project.name, sessionIds: [],
      projectID: project.id, icon: project.icon, isMuted: project.muted)
  }

  static func lane(_ lane: BoardLane) -> BoardLane { lane }
}

// MARK: - Project Settings

/// Maps a project's stored defaults and the catalog to the Project settings sheet, as the web's
/// `ProjectSettingsDialog`: online hosts (and the sandbox when the server offers one), a stored
/// choice that is no longer offered kept as its own item so saving does not drop it, and Model
/// and Effort only for an agent whose host lists models.
enum ProjectSettingsAdapter {
  /// The sheet's fields for `settings`; an unset worktree choice follows `alwaysUseWorktree`.
  static func draft(_ settings: ProjectSettings, alwaysUseWorktree: Bool) -> ProjectSettingsDraft {
    ProjectSettingsDraft(settings, alwaysUseWorktree: alwaysUseWorktree)
  }

  /// What to save: Model and Effort only while the sheet offers them.
  static func settings(_ draft: ProjectSettingsDraft, state: ProjectSettingsViewState)
    -> ProjectSettings
  {
    var resolved = draft.settings
    if !state.hostTakesFolder { resolved.workspace = nil }
    if !state.showsModel { resolved.model = nil }
    if !state.showsEffort { resolved.effort = nil }
    return resolved
  }

  /// The host to list the agent's models on: the chosen machine, else the first online one.
  static func modelHost(
    _ draft: ProjectSettingsDraft, catalog: OmnigentCoreFFI.CreationCatalog?
  ) -> String? {
    let online = catalog?.hosts.filter(\.isAvailable).map(\.hostId) ?? []
    if let host = draft.hostID, online.contains(host) { return host }
    return online.first
  }

  /// The sheet's state.
  static func state(
    projectName: String, settings: CreationLoad<ProjectSettings>,
    catalog: CreationLoad<OmnigentCoreFFI.CreationCatalog>, models: CreationLoad<[ModelChoice]>,
    draft: ProjectSettingsDraft
  ) -> ProjectSettingsViewState {
    let phase: ProjectSettingsViewState.Phase =
      switch settings {
      case .idle, .loading: .loading
      case .loaded: .loaded
      case .failed(let error): .failed(error.message)
      }
    var state = ProjectSettingsViewState(projectName: projectName, phase: phase)
    let sandbox = projectSandboxHostChoice()
    var hosts = (catalog.value?.hosts ?? []).filter(\.isAvailable).map {
      ProjectSettingsChoice(id: $0.hostId, title: $0.name)
    }
    state.browsableHost = hosts.first { $0.id == draft.hostID }
    if catalog.value?.managedSandboxes == true {
      hosts.insert(ProjectSettingsChoice(id: sandbox, title: "Sandbox"), at: 0)
    }
    state.hosts = keeping(draft.hostID, in: hosts, unavailable: true)
    state.hostTakesFolder = draft.hostID.map { !$0.hasPrefix(sandbox) } ?? false
    let agents = agentChoices(
      catalog: catalog.value, hostID: state.browsableHost?.id, selectedID: draft.agentID,
      hideUnconfigured: InterfacePreferences.read(InterfacePreferences.hideUnconfiguredHarnessesKey)
    )
    state.agents = keeping(draft.agentID, in: agents, unavailable: true)
    guard draft.agentID != nil else { return state }
    let listed = (models.value ?? []).filter { $0.hidden != true }
    let modelChoices = listed.map { ProjectSettingsChoice(id: $0.value, title: $0.title) }
    state.showsModel = !modelChoices.isEmpty || draft.model != nil
    state.models = keeping(draft.model, in: modelChoices, unavailable: false)
    let model = listed.first { $0.value == draft.model } ?? listed.first { $0.isDefault == true }
    let efforts = (model?.supportedReasoningEfforts ?? []).map {
      ProjectSettingsChoice(id: $0.reasoningEffort, title: $0.reasoningEffort.capitalized)
    }
    state.showsEffort = !efforts.isEmpty || draft.effort != nil
    state.efforts = keeping(draft.effort, in: efforts, unavailable: false)
    return state
  }

  /// Labels the selected machine's reported problems. Unreported readiness leaves a default selectable.
  static func agentChoices(
    catalog: OmnigentCoreFFI.CreationCatalog?, hostID: String?, selectedID: String?,
    hideUnconfigured: Bool
  ) -> [ProjectSettingsChoice] {
    guard let catalog else { return [] }
    let reports = catalog.hosts.first { $0.hostId == hostID && $0.isAvailable }?.configuredHarnesses
    let readiness = Dictionary(
      (reports ?? []).map { ($0.harness, $0.readiness) }, uniquingKeysWith: { first, _ in first })
    let agents = PickerVisibilityAdapter.shown(
      catalog.agents.filter(\.supportsCreation), selectedID: selectedID)
    return agents.compactMap { agent in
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

  /// `choices` plus `stored` when it is not among them.
  private static func keeping(
    _ stored: String?, in choices: [ProjectSettingsChoice], unavailable: Bool
  ) -> [ProjectSettingsChoice] {
    guard let stored, !choices.contains(where: { $0.id == stored }) else { return choices }
    return choices + [
      ProjectSettingsChoice(id: stored, title: unavailable ? "\(stored) (unavailable)" : stored)
    ]
  }
}
