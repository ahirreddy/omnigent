import Foundation
import Observation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

final class InboxFeedsPolling {
  static let interval: Duration = .seconds(300)
  private let (feeds, comments) = (Watch(), Watch())
  private var (polling, reading): (Task<Void, Never>?, Task<Void, Never>?) = (nil, nil)
  init(connection: ConnectionStore) {
    feeds.bind(
      {
        let offered = connection.pages?.offered
        return "\(connection.accountStorageScope):\(offered?.inboxItems == true):"
          + "\(offered?.automationInbox == true):\(connection.health.reconnections)"
      },
      update: { [weak self] _ in
        guard let self else { return }
        polling?.cancel()
        guard let pages = connection.pages, connection.connectedServer != nil else { return }
        Self.bindFeeds(connection)
        polling = Task {
          while !Task.isCancelled {
            await pages.refreshInboxFeeds()
            try? await Task.sleep(for: Self.interval)
          }
        }
      })
    comments.bind(
      { Self.commentSignature(connection) },
      update: { [weak self] _ in
        guard let self else { return }
        reading?.cancel()
        reading = Task { if !Task.isCancelled { await Self.refreshComments(connection) } }
      })
  }
  isolated deinit {
    polling?.cancel()
    reading?.cancel()
  }
  static func bindFeeds(_ connection: ConnectionStore) {
    connection.pages?.bindSeenComments(key: seenCommentsKey(connection))
    connection.pages?.feeds.bindReadFailures(key: readFailuresKey(connection))
  }
  static func refreshComments(_ connection: ConnectionStore) async {
    await connection.pages?.refreshComments(Array(connection.sessionList.sessionsByID.values))
  }
  static func seenCommentsKey(_ connection: ConnectionStore) -> String {
    "omnigent.inbox.seenComments.\(connection.accountStorageScope)"
  }
  static func readFailuresKey(_ connection: ConnectionStore) -> String {
    "omnigent.inbox.readAutomationRuns.\(connection.accountStorageScope)"
  }
  static func commentSignature(_ connection: ConnectionStore) -> [String] {
    connection.sessionList.sessionsByID.values.filter { $0.commentsCount > 0 }.map {
      "\($0.id):\($0.commentsCount)"
    }.sorted()
  }
}
enum SidebarAdapter {
  static let (offlineText, refreshingText, sharedRunsFolderID) = (
    "Offline \u{2014} showing saved sessions", "Updating saved sessions\u{2026}",
    "automation-runs-placeholder"
  )
  static func creatorLookup(_ connection: ConnectionStore) -> SessionCreatorLookup? {
    guard !connection.isOffline, let creation = connection.creationStore else { return nil }
    return SessionCreatorLookup(owner: creation) {
      try? await creation.nestedSource($0).get().title
    }
  }
  static func state(
    list: ListStore, display: SessionDisplayOptions, sorts: SessionGroupSorts = SessionGroupSorts(),
    server: ConnectedServer?, servers: [ServerChoice] = [], hasProjectDirectory: Bool = false
  ) -> SidebarViewState {
    let (contents, filter) = (list.contents, list.filter)
    let badges = counts(contents.totals)
    let layout = layout(
      sessions: contents.visible, projects: list.projects, display: display, members: list.members,
      isOwned: list.isOwned, manualOrder: list.projectSortMode == .manual,
      hasProjectDirectory: hasProjectDirectory)
    let idle = SessionAttention(state: .idle, requests: 0)
    let listState = SessionListViewState(
      sessions: layout.sessions.map {
        summary($0, attention: contents.attention[$0.id] ?? idle, list: list)
      },
      filter: filter, unreadIds: contents.unreadIDs,
      attentionCounts: contents.attention.compactMapValues(requests), filterCounts: badges.filters,
      phase: phase(list))
    let current = server.map(ServerChoice.init)
    let shown = layout.sessions.keyed(by: \.id)
    var state = SidebarViewState(
      list: listState,
      rowInfo: layout.sessions.keyed(by: \.id) {
        rowInfo(
          $0, isOwned: list.isOwned($0), environments: list.hostEnvironments,
          hasDraft: contents.draftSessionIDs.contains($0.id), lookup: { shown[$0] })
      }, projects: layout.projects, inboxCount: badges.inbox, showsCanvas: false, display: display,
      quickFilter: filter == .all || filter == .archived ? nil : filter,
      servers: (current.map { [$0] } ?? []) + servers.filter { $0.id != current?.id },
      currentServerID: current?.id)
    (state.paging, state.groupSorts) = (paging(list), sorts)
    if display.details.contains(.project) {
      for project in list.projects where project.id != nil {
        if let id = project.id {
          state.projectsByID[id] = SessionProject(
            id: id, name: project.name, sessionIds: [], projectID: id, icon: project.icon)
        }
      }
    }
    return state
  }
  static func counts(_ totals: AttentionTotals) -> SidebarCounts {
    SidebarCounts(
      inbox: Int(max(totals.requests, totals.sessionsNeedingYou)) + Int(totals.unread),
      filters: [.running: Int(totals.working), .needsResponse: Int(totals.sessionsNeedingYou)])
  }
  static func counts(_ totals: AttentionTotals, list: ListStore, pages: PagesStore?)
    -> SidebarCounts
  {
    includingInboxPages(counts(totals), list: list, pages: pages)
  }
  private static func includingInboxPages(
    _ counts: SidebarCounts, list: ListStore, pages: PagesStore?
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
  static func live(_ list: ListStore, pages: PagesStore? = nil) -> SidebarLive {
    SidebarLive(
      rowSource: list, row: { row($0, list: list, showsDraft: $1) },
      counts: { counts(list.attentionTotals, list: list, pages: pages) },
      inboxBadge: {
        let pending = Int(max(list[total: \.requests], list[total: \.sessionsNeedingYou]))
        return includingInboxPages(
          SidebarCounts(inbox: pending + Int(list[total: \.unread])), list: list, pages: pages
        ).inboxBadge
      },
      filterCount: {
        $0 == .running
          ? Int(list[total: \.working])
          : $0 == .needsResponse ? Int(list[total: \.sessionsNeedingYou]) : nil
      })
  }
  static func row(_ id: String, list: ListStore, showsDraft: Bool) -> SidebarRowContent? {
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
  static func summary(_ record: CoreSession, attention: SessionAttention, list: ListStore)
    -> UISession
  {
    var result = UISession(record, attention: attention)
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
    sessions: [CoreSession], projects: [ProjectSummary], display: SessionDisplayOptions,
    members: ([CoreSession]) -> [[String]], isOwned: (CoreSession) -> Bool,
    manualOrder: Bool = false, hasProjectDirectory: Bool = false
  ) -> (sessions: [CoreSession], projects: [SessionProject]) {
    let loaded = sessions.keyed(by: \.id)
    let pinned = Set(
      sessions.filter { session in
        session.family.map {
          sessionShowsPinned(
            session: session, representative: $0.representativeId.flatMap { loaded[$0] })
        } ?? session.isPinned
      }.map(\.id))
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
      pinned.contains(session.id) || filed.contains(session.id)
        || (display.show == .mine
          ? isOwned(session) : display.show == .shared ? !isOwned(session) : true)
    }
    return (shown, folders)
  }
  static func rowInfo(
    _ session: CoreSession, isOwned: Bool, environments: [String: SessionEnvironment] = [:],
    hasDraft: Bool = false, lookup: (String) -> CoreSession? = { _ in nil }
  ) -> SessionRowInfo {
    let config = session.configuration
    let repo: String? =
      session.workspace.hasPrefix("/") || session.workspace.hasPrefix("~")
      ? session.workspace.split(separator: "/").last.map(String.init) : nil
    var info = SessionRowInfo(
      harness: config?.harness,
      environment: environments.isEmpty
        ? nil : config.map { environmentLabel($0.hostId.map { environments[$0] ?? .remote }) },
      repo: repo, branch: config?.gitBranch, createdAt: session.createdAt, isShared: !isOwned,
      hasDraft: hasDraft,
      isDisconnected: config.map { executionUnavailableReason(configuration: $0) != nil } ?? false)
    info.createdBy = isOwned ? (session.owner == nil ? nil : "You") : session.owner
    info.goal = session.currentGoalObservation?.goal.map(SessionToolsAdapter.goal)
    info.backgroundOnly = session.backgroundWorkRunning && session.status == .idle
    (info.projectID, info.projectLabel) = (session.projectId, session.projectLabel)
    (info.creatorSessionID, info.runsOnHost) = (session.createdBySessionId, config?.hostId != nil)
    info.pullRequest = session.pullRequest.map(SessionRowPullRequest.init)
    info.pullRequestsSynced = session.pullRequestsSynced
    if let phase = SandboxAdapter.phase(session, environments: environments, lookup: lookup) {
      info.hasLiveSandbox = SandboxAdapter.isAlive(phase)
      info.isSandboxOff = phase == .asleep || phase == .offline
    }
    if let launch = SandboxAdapter.launchNote(config?.sandboxLaunch) {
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
    case .thisMachine: AppPlatform.isMac ? "This Mac" : "This device"
    case .remote: "Remote"
    case .sandbox(let label): label
    }
  }
  static func savedListNotice(_ connection: ConnectionStore) -> SidebarSavedListNotice? {
    if connection.isOffline, connection.health.visibleDisruption == .offline {
      return .offline(offlineText)
    }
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
    state.showsUsage = offered?.usage == true
    state.showsCanvas = offered?.canvas == true
    state.projectBoards = offered?.projectKanban == true
    state.showsSharedScope = offered?.sharing ?? true
  }
  static func pagesFailure(_ connection: ConnectionStore) -> String? {
    guard connection.isSignedIn, let failure = connection.pages?.offeredReadFailure else {
      return nil
    }
    if failure.isConnectivityProblem, connection.health.visibleDisruption == nil { return nil }
    return failure.message
  }
  static func webURL(server: ConnectedServer?, sessionID: String) -> URL? {
    server.flatMap {
      try? conversationUrl(serverUrl: $0.baseUrl, route: .conversation(sessionId: sessionID))
    }.flatMap(URL.init(string:))
  }
  static func paging(_ list: ListStore) -> SidebarPaging {
    let (paging, projects) = (list.paging, list.paging.projects)
    var result = SidebarPaging(
      hasMore: paging.hasMore, isLoading: paging.isLoading,
      loadedProjects: Set(projects.filter(\.value.isLoaded).keys),
      projectsWithMore: Set(projects.filter { $0.value.isLoaded && $0.value.hasMore }.keys),
      loadingProjects: Set(projects.filter(\.value.isLoading).keys))
    result.loadedCount = list.contents.attention.count
    return result
  }
  static func phase(_ list: ListStore) -> SessionListPhase {
    if let error = list.lastError, !list.isLoaded || !error.isConnectivityProblem {
      return .failed(message: error.message)
    }
    return list.isLoaded ? .loaded : .loading
  }
  static func withAutomationRuns(
    _ folders: [SessionProject], sessions: [CoreSession], pinned: Set<String>, manualOrder: Bool
  ) -> [SessionProject] {
    let (name, filed) = ("Omnigent Automation", Set(folders.flatMap(\.sessionIds)))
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
enum SidebarNestedDraftRows {
  static func applied(to state: SidebarViewState, creation: CreationStore?, list: ListStore)
    -> SidebarViewState
  {
    var state = state
    let drafts = creation?.nestedDrafts ?? []
    if !drafts.isEmpty {
      let listed = Array(list.sessionsByID.values)
      for draft in drafts where !listed.contains(where: draft.isReplaced) {
        guard let index = state.list.sessions.firstIndex(where: { $0.id == draft.source.id }) else {
          continue
        }
        var source = state.list.sessions[index]
        let family =
          source.family
          ?? SessionFamilyInfo(
            id: source.id, representativeID: source.id, representativeTitle: source.title,
            isPinned: source.isPinned)
        source.family = family
        state.list.sessions[index] = source
        state.list.sessions.insert(
          UISession(
            id: draft.id, title: NestedSessionDraft.title, updatedAt: source.updatedAt,
            workspace: source.workspace, canRename: false, canPin: false, canArchive: false,
            isNestedMember: true, family: family), at: index + 1)
        state.rowInfo[draft.id] = SessionRowInfo(createdAt: draft.createdAt)
        if let folder = state.projects.firstIndex(where: { $0.sessionIds.contains(source.id) }) {
          state.projects[folder].sessionIds.append(draft.id)
        }
        if draft.createdSessionID == nil { state.nestedDrafts[draft.id] = source.id }
      }
    }
    state.composingFolderID = creation?.composingProject.map { projectFolderId(project: $0) }
    return state
  }
}
@MainActor @Observable final class SidebarStateMemo: SessionListFollower {
  private struct Inputs: Equatable {
    var placement: Int
    var filter: CoreFilter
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
  @ObservationIgnored private var runChoicesCache:
    (catalog: CreationCatalog, managedSandboxes: Bool, choices: [ProjectRunChoice])?
  @ObservationIgnored private weak var followed: ListStore?
  @ObservationIgnored private var isStale = false
  private var rearrangements = 0
  @ObservationIgnored private(set) var builds = 0
  func state(
    list: ListStore, display: SessionDisplayOptions,
    savedFilters: SidebarSessionFilters = SidebarSessionFilters(),
    sorts: SessionGroupSorts = SessionGroupSorts(), server: ConnectedServer?,
    servers: [ServerChoice] = [], hasProjectDirectory: Bool = false
  ) -> SidebarViewState {
    _ = rearrangements
    if followed !== list {
      list.follow(self)
      (followed, isStale) = (list, true)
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
    (inputs, cached, isStale, builds) = (current, state, false, builds + 1)
    draftRows = SidebarDraftRows(state, filters: savedFilters)
    if SidebarLoadSignposts.isEnabled {
      let detail = Self.signpostDetail(state)
      let activities = CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.exit.rawValue
      CFRunLoopAddObserver(
        CFRunLoopGetMain(),
        CFRunLoopObserverCreateWithHandler(nil, activities, false, 2_500_000) { _, _ in
          SidebarLoadSignposts.mark("sidebar drawn", detail)
        }, .commonModes)
    }
    return state
  }
  func sessionListChanged(_ list: ListStore) {
    guard list === followed else { return }
    isStale = true
    guard let inputs, let cached,
      inputs.savedFilters != SidebarSessionFilters() || inputs.display.groupBy == .status
        || inputs.display.groupBy == .updated || inputs.sorts.followsRows
    else { return }
    let next = SidebarAdapter.state(
      list: list, display: inputs.display, sorts: inputs.sorts, server: inputs.server,
      servers: inputs.servers, hasProjectDirectory: inputs.hasProjectDirectory)
    if SidebarArrangement(cached) != SidebarArrangement(next)
      || (inputs.savedFilters != SidebarSessionFilters()
        && inputs.savedFilters.matching(cached).map(\.id)
          != inputs.savedFilters.matching(next).map(\.id))
    {
      rearrangements += 1
    }
  }
  func sessionDraftsChanged(_ list: ListStore, ids: Set<String>) {
    guard list === followed, let inputs else { return }
    if isStale {
      if inputs.display.groupBy == .status || inputs.savedFilters.status != nil {
        sessionListChanged(list)
      }
      return
    }
    let (previous, drafts) = (draftRows == nil ? nil : cached, list.contents.draftSessionIDs)
    for id in ids { cached?.rowInfo[id]?.hasDraft = drafts.contains(id) }
    if let previous, let cached, draftRows?.moved(ids, from: previous, to: cached) == true {
      rearrangements += 1
    }
  }
  func projectRunChoices(
    catalog: CreationCatalog, managedSandboxes: Bool, sandboxChoicePrefix: String
  ) -> [ProjectRunChoice] {
    if let cached = runChoicesCache,
      cached.managedSandboxes == managedSandboxes,
      cached.catalog == catalog
    {
      return cached.choices
    }
    var choices = catalog.hosts.filter { $0.isAvailable && $0.sandboxProvider == nil }.map {
      ProjectRunChoice(id: $0.hostId, title: $0.name)
    }
    if managedSandboxes {
      choices += sandboxProviderOptions(catalog: catalog).map {
        ProjectRunChoice(
          id: sandboxChoicePrefix + ($0.provider ?? ""), title: $0.label, isSandbox: true)
      }
    }
    runChoicesCache = (catalog, managedSandboxes, choices)
    return choices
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
}
