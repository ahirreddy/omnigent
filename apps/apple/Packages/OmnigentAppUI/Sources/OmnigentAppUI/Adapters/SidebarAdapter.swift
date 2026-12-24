import Foundation
import Observation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

enum SidebarAdapter {
  static let offlineText = "Offline \u{2014} showing saved sessions"
  static let refreshingText = "Updating saved sessions\u{2026}"
  static let sharedRunsFolderID = "automation-runs-placeholder"
  static func creatorLookup(_ connection: ConnectionStore) -> SessionCreatorLookup? {
    guard !connection.isOffline, let creation = connection.creationStore else { return nil }
    return SessionCreatorLookup(owner: creation) { id in
      try? await creation.nestedSource(id).get().title
    }
  }
  static func state(
    list: SessionListStore, display: SessionDisplayOptions,
    sorts: SessionGroupSorts = SessionGroupSorts(), server: ConnectedServer?,
    servers: [ServerChoice] = [], hasProjectDirectory: Bool = false
  ) -> SidebarViewState {
    let contents = list.contents
    let badges = counts(contents.totals)
    let filter = list.filter
    let layout = layout(
      sessions: contents.visible, projects: list.projects, display: display,
      members: list.members, isOwned: list.isOwned,
      manualOrder: list.projectSortMode == .manual, hasProjectDirectory: hasProjectDirectory)
    let idle = SessionAttention(state: .idle, requests: 0)
    let listState = SessionListViewState(
      sessions: layout.sessions.map {
        summary($0, attention: contents.attention[$0.id] ?? idle, list: list)
      },
      filter: filter, unreadIds: contents.unreadIDs,
      attentionCounts: contents.attention.compactMapValues(requests),
      filterCounts: badges.filters, phase: phase(list))
    let current = server.map(ServerChoice.init)
    let choices = (current.map { [$0] } ?? []) + servers.filter { $0.id != current?.id }
    let shown = layout.sessions.keyed(by: \.id)
    var state = SidebarViewState(
      list: listState,
      rowInfo: Dictionary(
        layout.sessions.map {
          (
            $0.id,
            rowInfo(
              $0, isOwned: list.isOwned($0), environments: list.hostEnvironments,
              hasDraft: contents.draftSessionIDs.contains($0.id), lookup: { shown[$0] })
          )
        },
        uniquingKeysWith: { first, _ in first }),
      projects: layout.projects, inboxCount: badges.inbox, showsCanvas: false,
      display: display, quickFilter: filter == .all || filter == .archived ? nil : filter,
      servers: choices, currentServerID: current?.id)
    (state.paging, state.groupSorts) = (paging(list), sorts)
    if display.details.contains(.project) {
      for project in list.projects {
        guard let id = project.id else { continue }
        state.projectsByID[id] = SessionProject(
          id: id, name: project.name, sessionIds: [], projectID: id, icon: project.icon)
      }
    }
    return state
  }
  static func counts(_ totals: AttentionTotals) -> SidebarCounts {
    SidebarCounts(
      inbox: approvals(totals) + Int(totals.unread),
      filters: [.running: Int(totals.working), .needsResponse: Int(totals.sessionsNeedingYou)])
  }
  static func approvals(_ totals: AttentionTotals) -> Int {
    approvals(requests: totals.requests, sessions: totals.sessionsNeedingYou)
  }
  private static func approvals(requests: UInt32, sessions: UInt32) -> Int {
    Int(max(requests, sessions))
  }
  static func counts(_ totals: AttentionTotals, list: SessionListStore, pages: PagesStore?)
    -> SidebarCounts
  { includingInboxPages(counts(totals), list: list, pages: pages) }
  private static func includingInboxPages(
    _ counts: SidebarCounts, list: SessionListStore, pages: PagesStore?
  ) -> SidebarCounts {
    guard let pages else { return counts }
    var counts = counts
    counts.inbox += pages.unseenComments(viewerID: list.viewerID).count
    if pages.offered?.automationInbox == true {
      counts.inbox += pages.feeds.unreadFailures.count
      counts.inboxIsAtLeast = pages.feeds.hasMoreFailures
    }
    if pages.offered?.inboxItems == true {
      counts.inbox += Int(clamping: pages.feeds.unreadCount)
      counts.inboxIsAtLeast = counts.inboxIsAtLeast || pages.feeds.unreadCountCapped
    }
    return counts
  }
  static func requests(_ attention: SessionAttention) -> Int? {
    attention.state == .needsYou ? Int(attention.requests) : nil
  }
  static func live(_ list: SessionListStore, pages: PagesStore? = nil) -> SidebarLive {
    SidebarLive(
      rowSource: list,
      row: { row($0, list: list, showsDraft: $1) },
      counts: { counts(list.attentionTotals, list: list, pages: pages) },
      inboxBadge: {
        let pending = approvals(
          requests: list[total: \.requests], sessions: list[total: \.sessionsNeedingYou])
        let base = SidebarCounts(inbox: pending + Int(list[total: \.unread]))
        return includingInboxPages(base, list: list, pages: pages).inboxBadge
      },
      filterCount: { filter in
        switch filter {
        case .running: Int(list[total: \.working])
        case .needsResponse: Int(list[total: \.sessionsNeedingYou])
        default: nil
        }
      })
  }
  static func row(_ id: String, list: SessionListStore, showsDraft: Bool) -> SidebarRowContent? {
    guard let session = list.session(id) else { return nil }
    let attention = list.attention(of: id)
    var info = rowInfo(
      session, isOwned: list.isOwned(session), environments: list.hostEnvironments,
      hasDraft: showsDraft && list.hasDraft(id), lookup: list.sessionWithoutActivity)
    info.goal = list.sidebarGoal(for: session).map(SessionToolsAdapter.goal)
    return SidebarRowContent(
      session: summary(session, attention: attention, list: list), info: info,
      isUnread: list.isUnread(id), requests: requests(attention))
  }
  static func summary(
    _ record: OmnigentCoreFFI.SessionSummary, attention: SessionAttention, list: SessionListStore
  ) -> OmnigentUIComponents.SessionSummary {
    var result = OmnigentUIComponents.SessionSummary(record, attention: attention)
    let muted = list.mutedProjects
    if !muted.isEmpty,
      projectMembers(projects: muted, sessions: [record], viewerId: list.viewerID).contains(where: {
        !$0.isEmpty
      })
    {
      (result.isMuted, result.isMutedByProject) = (true, true)
    }
    return result
  }
  static func layout(
    sessions: [OmnigentCoreFFI.SessionSummary], projects: [ProjectSummary],
    display: SessionDisplayOptions, members: ([OmnigentCoreFFI.SessionSummary]) -> [[String]],
    isOwned: (OmnigentCoreFFI.SessionSummary) -> Bool, manualOrder: Bool = false,
    hasProjectDirectory: Bool = false
  ) -> (sessions: [OmnigentCoreFFI.SessionSummary], projects: [SessionProject]) {
    let pinned = shownPinned(sessions)
    var folders: [SessionProject] = []
    if display.groupBy == .default || hasProjectDirectory {
      let groups = members(sessions.filter { !pinned.contains($0.id) })
      folders = zip(projects, groups).map { project, ids in
        SessionProject(
          id: projectFolderId(project: project), name: project.name, sessionIds: ids,
          projectID: project.id, icon: project.icon, isMuted: project.muted)
      }
      if display.show == .all || display.show == .mine {
        folders = withAutomationRuns(
          folders, sessions: sessions, pinned: pinned, manualOrder: manualOrder)
      }
    }
    let filed = display.groupBy == .default ? Set(folders.flatMap(\.sessionIds)) : []
    let shown = sessions.filter { session in
      if pinned.contains(session.id) || filed.contains(session.id) { return true }
      return switch display.show {
      case .all, .archived: true
      case .mine: isOwned(session)
      case .shared: !isOwned(session)
      }
    }
    return (shown, folders)
  }
  static func shownPinned(_ sessions: [OmnigentCoreFFI.SessionSummary]) -> Set<String> {
    let loaded = sessions.keyed(by: \.id)
    return Set(
      sessions.filter { session in
        guard let family = session.family else { return session.isPinned }
        return sessionShowsPinned(
          session: session, representative: family.representativeId.flatMap { loaded[$0] })
      }.map(\.id))
  }
  static func rowInfo(
    _ session: OmnigentCoreFFI.SessionSummary, isOwned: Bool,
    environments: [String: SessionEnvironment] = [:], hasDraft: Bool = false,
    lookup: (String) -> OmnigentCoreFFI.SessionSummary? = { _ in nil }
  ) -> SessionRowInfo {
    let configuration = session.configuration
    var info = SessionRowInfo(
      harness: configuration?.harness,
      environment: environments.isEmpty
        ? nil
        : configuration.map { environmentLabel($0.hostId.map { environments[$0] ?? .remote }) },
      repo: repoName(session.workspace), branch: configuration?.gitBranch,
      createdAt: session.createdAt, isShared: !isOwned, hasDraft: hasDraft,
      isDisconnected: configuration.map { executionUnavailableReason(configuration: $0) != nil }
        ?? false)
    info.createdBy = isOwned ? (session.owner == nil ? nil : "You") : session.owner
    info.goal = session.currentGoalObservation?.goal.map(SessionToolsAdapter.goal)
    info.backgroundOnly = session.backgroundWorkRunning && session.status == .idle
    (info.projectID, info.projectLabel) = (session.projectId, session.projectLabel)
    info.creatorSessionID = session.createdBySessionId
    info.runsOnHost = configuration?.hostId != nil
    info.pullRequest = session.pullRequest.map(SessionRowPullRequest.init)
    info.pullRequestsSynced = session.pullRequestsSynced
    if let phase = SandboxAdapter.phase(session, environments: environments, lookup: lookup) {
      info.hasLiveSandbox = SandboxAdapter.isAlive(phase)
      info.isSandboxOff = phase == .asleep || phase == .offline
    }
    if let launch = SandboxAdapter.launchNote(configuration?.sandboxLaunch) {
      info.environment = launch.label
      if launch.standing == .failed {
        info.disconnectedLabel = launch.line
      } else {
        info.isDisconnected = false
      }
    }
    return info
  }
  static func environmentLabel(_ environment: SessionEnvironment?) -> String {
    switch environment ?? .localMachine {
    case .localMachine: "Local machine"
    case .thisMachine:
      #if os(macOS)
        "This Mac"
      #else
        "This device"
      #endif
    case .remote: "Remote"
    case .sandbox(let label): label
    }
  }
  static func repoName(_ workspace: String) -> String? {
    guard workspace.hasPrefix("/") || workspace.hasPrefix("~") else { return nil }
    return workspace.split(separator: "/").last.map(String.init)
  }
  static func savedListNotice(_ connection: ConnectionStore) -> SidebarSavedListNotice? {
    if connection.isOffline { return .offline(offlineText) }
    return connection.isShowingSavedList ? .refreshing(refreshingText) : nil
  }
  static func applyOfferedPages(_ connection: ConnectionStore, to state: inout SidebarViewState) {
    let offered = connection.pages?.offered
    state.extensionEntries = (connection.extensions?.navigationEntries ?? []).map {
      SidebarExtensionEntry(
        id: $0.navigation.id, label: $0.navigation.label, icon: $0.navigation.icon,
        extensionID: $0.extensionId, route: $0.page.route)
    }
    state.showsAutomations = offered?.automations == true
    state.showsWorkflows = offered?.workflows == true
    (state.showsUsage, state.showsCanvas) = (offered?.usage == true, offered?.canvas == true)
    state.projectBoards = offered?.projectKanban == true
    state.showsSharedScope = offered?.sharing ?? true
  }
  static func pagesFailure(_ connection: ConnectionStore) -> String? {
    connection.isSignedIn ? connection.pages?.offeredReadFailure?.message : nil
  }
  static func webURL(server: ConnectedServer?, sessionID: String) -> URL? {
    guard let server,
      let url = try? conversationUrl(
        serverUrl: server.baseUrl, route: .conversation(sessionId: sessionID))
    else { return nil }
    return URL(string: url)
  }
  static func paging(_ list: SessionListStore) -> SidebarPaging {
    let paging = list.paging
    let projects = paging.projects
    var result = SidebarPaging(
      hasMore: paging.hasMore, isLoading: paging.isLoading,
      loadedProjects: Set(projects.filter { $0.value.isLoaded }.keys),
      projectsWithMore: Set(projects.filter { $0.value.isLoaded && $0.value.hasMore }.keys),
      loadingProjects: Set(projects.filter { $0.value.isLoading }.keys))
    result.loadedCount = list.contents.attention.count
    return result
  }
  static func phase(_ list: SessionListStore) -> SessionListPhase {
    if let error = list.lastError, !list.isLoaded || !error.isConnectivityProblem {
      return .failed(message: error.message)
    }
    return list.isLoaded ? .loaded : .loading
  }
  static func withAutomationRuns(
    _ folders: [SessionProject], sessions: [OmnigentCoreFFI.SessionSummary],
    pinned: Set<String>, manualOrder: Bool
  ) -> [SessionProject] {
    let name = AutomationsMapping.defaultProjectName
    let filed = Set(folders.flatMap(\.sessionIds))
    let runs = sessions.filter {
      $0.isAutomationRun && !pinned.contains($0.id) && !filed.contains($0.id)
    }.map(\.id)
    guard !runs.isEmpty else { return folders }
    var result = folders
    if let index = result.firstIndex(where: { $0.name == name && !$0.isPlaceholder }) {
      result[index].sessionIds += runs
      return result
    }
    var placeholder = SessionProject(id: sharedRunsFolderID, name: name, sessionIds: runs)
    placeholder.isPlaceholder = true
    result.insert(
      placeholder, at: (manualOrder ? nil : result.firstIndex { $0.name > name }) ?? result.count)
    return result
  }
}
extension ServerChoice {
  init(_ server: ConnectedServer) {
    self.init(
      id: Self.normalizedID(server.baseUrl),
      name: ExecutionContext.serverDisplayName(name: server.serverName, baseURL: server.baseUrl),
      url: server.baseUrl, isConnected: true)
  }
}
extension ProjectSummary {
  init(_ project: SessionProject) {
    self.init(id: project.projectID, name: project.name, icon: project.icon, muted: project.isMuted)
  }
}

// MARK: - Nested Draft Rows
enum SidebarNestedDraftRows {
  static func applied(
    to state: SidebarViewState, creation: CreationStore?, list: SessionListStore
  ) -> SidebarViewState {
    var state = applied(to: state, drafts: creation?.nestedDrafts ?? [], list: list)
    state.composingFolderID = creation?.composingProject.map { projectFolderId(project: $0) }
    return state
  }
  static func applied(
    to state: SidebarViewState, drafts: [NestedSessionDraft], list: SessionListStore
  ) -> SidebarViewState {
    guard !drafts.isEmpty else { return state }
    var state = state
    let listed = Array(list.sessionsByID.values)
    for draft in drafts where !listed.contains(where: draft.isReplaced) { add(draft, to: &state) }
    return state
  }
  private static func add(_ draft: NestedSessionDraft, to state: inout SidebarViewState) {
    guard let index = state.list.sessions.firstIndex(where: { $0.id == draft.source.id }) else {
      return
    }
    var source = state.list.sessions[index]
    let family =
      source.family
      ?? SessionFamilyInfo(
        id: source.id, representativeID: source.id, representativeTitle: source.title,
        isPinned: source.isPinned)
    source.family = family
    state.list.sessions[index] = source
    let row = OmnigentUIComponents.SessionSummary(
      id: draft.id, title: NestedSessionDraft.title, updatedAt: source.updatedAt,
      workspace: source.workspace, canRename: false, canPin: false, canArchive: false,
      isNestedMember: true, family: family)
    state.list.sessions.insert(row, at: index + 1)
    state.rowInfo[draft.id] = SessionRowInfo(createdAt: draft.createdAt)
    if let folder = state.projects.firstIndex(where: { $0.sessionIds.contains(source.id) }) {
      state.projects[folder].sessionIds.append(draft.id)
    }
    if draft.createdSessionID == nil { state.nestedDrafts[draft.id] = source.id }
  }
}
struct NestedDraftRetirement {
  let connection: ConnectionStore
  func observe(_ changes: NativeObservation) {
    changes.bind {
      trigger
    } update: { _ in
      let list = connection.sessionList
      connection.creationStore?.retireNestedDrafts { list.session($0) }
    }
  }
  private var trigger: [Bool] {
    let list = connection.sessionList
    return (connection.creationStore?.nestedDrafts ?? []).flatMap { draft in
      [
        draft.createdSessionID.map { list.session($0)?.family != nil } ?? false,
        list.session(draft.source.id)?.isArchived == true,
      ]
    }
  }
}

// MARK: - State Memo
@MainActor
@Observable
final class SidebarStateMemo: SessionListFollower {
  private struct Inputs: Equatable {
    var placement: Int
    var filter: OmnigentCoreFFI.SessionFilter
    var projects: [ProjectSummary]
    var viewerID: String?
    var environments: [String: SessionEnvironment]
    var phase: SessionListPhase
    var display: SessionDisplayOptions
    var savedFilters: SidebarSessionFilters
    var sorts: SessionGroupSorts
    var server: ConnectedServer?
    var servers: [ServerChoice]
    var hasProjectDirectory: Bool
  }
  @ObservationIgnored private var inputs: Inputs?
  @ObservationIgnored private var cached: SidebarViewState?
  @ObservationIgnored private var draftRows: SidebarDraftRows?
  @ObservationIgnored private weak var followed: SessionListStore?
  @ObservationIgnored private var isStale = false
  private var rearrangements = 0
  @ObservationIgnored private(set) var builds = 0
  func state(
    list: SessionListStore, display: SessionDisplayOptions,
    savedFilters: SidebarSessionFilters = SidebarSessionFilters(),
    sorts: SessionGroupSorts = SessionGroupSorts(), server: ConnectedServer?,
    servers: [ServerChoice] = [], hasProjectDirectory: Bool = false
  ) -> SidebarViewState {
    _ = rearrangements
    if followed !== list {
      list.follow(self)
      followed = list
      isStale = true
    }
    let current = Inputs(
      placement: list.placementRevision, filter: list.filter, projects: list.projects,
      viewerID: list.viewerID, environments: list.hostEnvironments,
      phase: SidebarAdapter.phase(list), display: display, savedFilters: savedFilters, sorts: sorts,
      server: server, servers: servers, hasProjectDirectory: hasProjectDirectory)
    if var cached, !isStale, current == inputs {
      cached.paging = SidebarAdapter.paging(list)
      return cached
    }
    let state = SidebarLoadSignposts.measure("sidebar state", detail: Self.signpostDetail) {
      SidebarAdapter.state(
        list: list, display: display, sorts: sorts, server: server, servers: servers,
        hasProjectDirectory: hasProjectDirectory)
    }
    inputs = current
    cached = state
    draftRows = SidebarDraftRows(state, filters: savedFilters)
    isStale = false
    builds += 1
    if SidebarLoadSignposts.isEnabled { Self.markDrawn(Self.signpostDetail(state)) }
    return state
  }
  func sessionListChanged(_ list: SessionListStore) {
    guard list === followed else { return }
    isStale = true
    guard let inputs, let cached,
      inputs.savedFilters != SidebarSessionFilters()
        || Self.followsRows(inputs.display, sorts: inputs.sorts)
    else { return }
    let next = SidebarAdapter.state(
      list: list, display: inputs.display, sorts: inputs.sorts, server: inputs.server,
      servers: inputs.servers, hasProjectDirectory: inputs.hasProjectDirectory)
    notifyIfRearranged(from: cached, to: next, groups: true, filters: inputs.savedFilters)
  }
  func sessionDraftsChanged(_ list: SessionListStore, ids: Set<String>) {
    guard list === followed, let inputs else { return }
    if isStale {
      if inputs.display.groupBy == .status || inputs.savedFilters.status != nil {
        sessionListChanged(list)
      }
      return
    }
    let previous = draftRows == nil ? nil : cached
    let drafts = list.contents.draftSessionIDs
    for id in ids { cached?.rowInfo[id]?.hasDraft = drafts.contains(id) }
    if let previous, let cached, draftRows?.moved(ids, from: previous, to: cached) == true {
      rearrangements += 1
    }
  }
  private func notifyIfRearranged(
    from previous: SidebarViewState, to next: SidebarViewState, groups: Bool,
    filters: SidebarSessionFilters
  ) {
    if (groups && SidebarArrangement(previous) != SidebarArrangement(next))
      || (filters != SidebarSessionFilters()
        && filters.matching(previous).map(\.id) != filters.matching(next).map(\.id))
    {
      rearrangements += 1
    }
  }
  private static func markDrawn(_ detail: String) {
    let activities = CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.exit.rawValue
    let observer = CFRunLoopObserverCreateWithHandler(nil, activities, false, 2_500_000) { _, _ in
      SidebarLoadSignposts.mark("sidebar drawn", detail)
    }
    CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
  }
  private static func signpostDetail(_ state: SidebarViewState) -> String {
    let foldered = state.projects.reduce(0) { $0 + $1.sessionIds.count }
    let phase =
      switch state.list.phase {
      case .loaded: "loaded"
      case .loading: "loading"
      case .failed: "failed"
      }
    return "sessions=\(state.list.sessions.count) projects=\(state.projects.count) "
      + "foldered=\(foldered) phase=\(phase)"
  }
  private static func followsRows(_ display: SessionDisplayOptions, sorts: SessionGroupSorts)
    -> Bool
  { display.groupBy == .status || display.groupBy == .updated || sorts.followsRows }
}
