import Foundation
import Observation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

/// Builds sidebar rows from the core's session index. Counts and attention marks use the
/// same model as the Dock and menu bar.
enum SidebarAdapter {
  static func creatorLookup(_ connection: ConnectionStore) -> SessionCreatorLookup? {
    guard !connection.isOffline, let creation = connection.creationStore else { return nil }
    return SessionCreatorLookup(owner: creation) { id in
      switch await creation.nestedSource(id) {
      case .success(let creator): creator.title
      case .failure: nil
      }
    }
  }

  /// The list observes placement changes. Each row observes its own session through ``live(_:)``.
  /// - Parameters:
  ///   - list: The session list.
  ///   - display: The user's display options.
  ///   - sorts: How Pinned and each project sort their sessions.
  ///   - server: The connected server, offered in the server switcher.
  ///   - servers: Other servers the switcher offers.
  ///   - hasProjectDirectory: The shell offers projects separately from the grouped session list.
  /// - Returns: The state.
  static func state(
    list: SessionListStore, display: SessionDisplayOptions,
    sorts: SessionGroupSorts = SessionGroupSorts(), server: ConnectedServer?,
    servers: [ServerChoice] = [], hasProjectDirectory: Bool = false
  ) -> SidebarViewState {
    let contents = list.contents
    let badges = counts(contents.totals)
    let pending = contents.attention.compactMapValues(requests)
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
      filter: filter, unreadIds: contents.unreadIDs, attentionCounts: pending,
      filterCounts: badges.filters, phase: phase(list))
    let current = server.map(ServerChoice.init)
    var choices = current.map { [$0] } ?? []
    choices += servers.filter { choice in choice.id != current?.id }
    let shown = Dictionary(
      layout.sessions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    var state = SidebarViewState(
      list: listState,
      rowInfo: Dictionary(
        layout.sessions.map { session in
          let info = rowInfo(
            session, isOwned: list.isOwned(session),
            environments: list.hostEnvironments,
            hasDraft: contents.draftSessionIDs.contains(session.id), lookup: { shown[$0] })
          return (session.id, info)
        },
        uniquingKeysWith: { first, _ in first }),
      projects: layout.projects, inboxCount: badges.inbox, showsCanvas: false,
      display: display, quickFilter: filter == .all || filter == .archived ? nil : filter,
      servers: choices, currentServerID: current?.id)
    state.paging = paging(list)
    state.groupSorts = sorts
    if display.details.contains(.project) {
      for project in list.projects {
        guard let id = project.id else { continue }
        state.projectsByID[id] = SessionProject(
          id: id, name: project.name, sessionIds: [], projectID: id, icon: project.icon)
      }
    }
    return state
  }

  /// The Inbox badge and the quick filters' counts; only those two filters show one.
  static func counts(_ totals: AttentionTotals) -> SidebarCounts {
    SidebarCounts(
      inbox: approvals(totals) + Int(totals.unread),
      filters: [.running: Int(totals.working), .needsResponse: Int(totals.sessionsNeedingYou)])
  }

  /// The Inbox badge's approvals, as the web counts them: pending requests, and at least one for
  /// each session that needs the user, a session parked in its terminal included.
  static func approvals(_ totals: AttentionTotals) -> Int {
    approvals(requests: totals.requests, sessions: totals.sessionsNeedingYou)
  }

  private static func approvals(requests: UInt32, sessions: UInt32) -> Int {
    Int(max(requests, sessions))
  }

  /// The Inbox badge as the web's: approvals, unread sessions without one, unseen file comments,
  /// automation failures that made no session and unread agent-posted items. It reads the
  /// totals, not each session, so one session's change draws only its own row.
  static func counts(_ totals: AttentionTotals, list: SessionListStore, pages: PagesStore?)
    -> SidebarCounts
  {
    includingInboxPages(counts(totals), list: list, pages: pages)
  }

  private static func includingInboxPages(
    _ counts: SidebarCounts, list: SessionListStore, pages: PagesStore?
  ) -> SidebarCounts {
    guard let pages else { return counts }
    var counts = counts
    // Archived sessions' comments are dropped as they are read.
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

  /// The decisions a row's Needs you capsule counts; `nil` for a session that needs none.
  static func requests(_ attention: SessionAttention) -> Int? {
    attention.state == .needsYou ? Int(attention.requests) : nil
  }

  /// Each sidebar row observes its own session apart from the totals.
  static func live(
    _ list: SessionListStore, pages: PagesStore? = nil
  ) -> SidebarLive {
    SidebarLive(
      rowSource: list,
      row: { id, showsDraft in
        row(id, list: list, showsDraft: showsDraft)
      },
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

  static func row(
    _ id: String, list: SessionListStore, showsDraft: Bool
  ) -> SidebarRowContent? {
    guard let session = list.session(id) else { return nil }
    let attention = list.attention(of: id)
    // A child's parents without their activity, so a message to one does not redraw it.
    var info = rowInfo(
      session, isOwned: list.isOwned(session), environments: list.hostEnvironments,
      hasDraft: showsDraft && list.hasDraft(id), lookup: list.sessionWithoutActivity)
    info.goal = list.sidebarGoal(for: session).map(SessionToolsAdapter.goal)
    return SidebarRowContent(
      session: summary(session, attention: attention, list: list), info: info,
      isUnread: list.isUnread(id), requests: requests(attention))
  }
}

extension SidebarAdapter {
  /// A sidebar summary, including a mute inherited from the viewer's project.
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
      result.isMuted = true
      result.isMutedByProject = true
    }
    return result
  }

  /// Pins always show. Folders hold the viewer's unpinned sessions, and Show scopes the rest.
  /// - Parameters:
  ///   - sessions: The core-filtered sessions, in display order.
  ///   - projects: The caller's projects.
  ///   - display: The display options.
  ///   - members: Groups sessions into `projects` (the core's `projectMembers`).
  ///   - isOwned: Whether the viewer owns a session.
  ///   - manualOrder: The folders follow the caller's order rather than their names.
  ///   - hasProjectDirectory: List folders independently of how sessions are grouped.
  /// - Returns: The sessions to list and the folders.
  static func layout(
    sessions: [OmnigentCoreFFI.SessionSummary], projects: [ProjectSummary],
    display: SessionDisplayOptions,
    members: ([OmnigentCoreFFI.SessionSummary]) -> [[String]],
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
      // Filing is the owner's, so the Shared view keeps others' runs among its rows.
      if display.show == .all || display.show == .mine {
        folders = withAutomationRuns(
          folders, sessions: sessions, pinned: pinned,
          manualOrder: manualOrder)
      }
    }
    let filed = display.groupBy == .default ? Set(folders.flatMap(\.sessionIds)) : []
    let shown = sessions.filter { session in
      if pinned.contains(session.id) || filed.contains(session.id) { return true }
      switch display.show {
      case .all, .archived: return true
      case .mine: return isOwned(session)
      case .shared: return !isOwned(session)
      }
    }
    return (shown, folders)
  }

  /// The sessions shown pinned (the core's `session_shows_pinned`): a pinned family's members
  /// with it, never a member by a pin of its own.
  static func shownPinned(_ sessions: [OmnigentCoreFFI.SessionSummary]) -> Set<String> {
    let loaded = Dictionary(sessions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    return Set(
      sessions.filter { session in
        guard let family = session.family else { return session.isPinned }
        return sessionShowsPinned(
          session: session, representative: family.representativeId.flatMap { loaded[$0] })
      }.map(\.id))
  }

  /// What a row shows beyond the summary.
  /// - Parameters:
  ///   - session: The session.
  ///   - isOwned: The viewer owns it.
  ///   - environments: Where a session on each host runs; empty until the hosts are read.
  ///   - hasDraft: Its composer holds an unsent draft.
  ///   - lookup: A listed session by id, for the sandbox a child runs in.
  /// - Returns: The row's facts.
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
      repo: repoName(session.workspace),
      branch: configuration?.gitBranch, createdAt: session.createdAt, isShared: !isOwned,
      hasDraft: hasDraft,
      isDisconnected: configuration.map { executionUnavailableReason(configuration: $0) != nil }
        ?? false)
    info.createdBy = isOwned ? (session.owner == nil ? nil : "You") : session.owner
    info.goal = session.currentGoalObservation?.goal.map(SessionToolsAdapter.goal)
    info.backgroundOnly = session.backgroundWorkRunning && session.status == .idle
    info.projectID = session.projectId
    info.projectLabel = session.projectLabel
    info.creatorSessionID = session.createdBySessionId
    info.runsOnHost = configuration?.hostId != nil
    info.pullRequest = session.pullRequest.map(pullRequest)
    info.pullRequestsSynced = session.pullRequestsSynced
    if let phase = SandboxAdapter.phase(session, environments: environments, lookup: lookup) {
      info.hasLiveSandbox = SandboxAdapter.isAlive(phase)
      info.isSandboxOff = phase == .asleep || phase == .offline
    }
    if let launch = SandboxAdapter.launchNote(configuration?.sandboxLaunch) {
      // A sandbox on its way, or one that never came up, is neither local nor just disconnected.
      info.environment = launch.label
      if launch.standing == .failed {
        info.disconnectedLabel = launch.line
      } else {
        info.isDisconnected = false
      }
    }
    return info
  }

  /// The Environment detail: a session without a host runs on the server's own machine.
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

  /// The folder name of a workspace path; labels that are not paths have none. The path is often
  /// on another machine, so it is read as text: a lookup under `/home` here takes milliseconds.
  static func repoName(_ workspace: String) -> String? {
    guard workspace.hasPrefix("/") || workspace.hasPrefix("~") else { return nil }
    return workspace.split(separator: "/").last.map(String.init)
  }

  /// The line under the sidebar while the list is this device's saved copy, offline.
  static let offlineText = "Offline \u{2014} showing saved sessions"
  /// The line while the saved copy shows and the server's list is on its way.
  static let refreshingText = "Updating saved sessions\u{2026}"

  /// The sidebar's line while the list is the saved copy, `nil` once it is the server's.
  /// - Parameter connection: The connection.
  /// - Returns: The line.
  static func savedListNotice(_ connection: ConnectionStore) -> SidebarSavedListNotice? {
    if connection.isOffline { return .offline(offlineText) }
    return connection.isShowingSavedList ? .refreshing(refreshingText) : nil
  }

  /// The sidebar rows of the pages the server offers and its extensions' entries; before any
  /// read, none, and the Shared scope as on a multi-user server.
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

  /// Why the sidebar has no Automations, Usage or Canvas rows when the reason is a failed read
  /// rather than the server: `nil` once pages were read, or before any read finished.
  /// - Parameter connection: The connection.
  /// - Returns: The failure, for the quiet row's help.
  static func pagesFailure(_ connection: ConnectionStore) -> String? {
    guard connection.isSignedIn else { return nil }
    return connection.pages?.offeredReadFailure?.message
  }

  /// The web page of a session, as the core builds it (`<server>/c/<id>`, keeping any mount).
  static func webURL(server: ConnectedServer?, sessionID: String) -> URL? {
    guard let server else { return nil }
    do {
      return URL(
        string: try conversationUrl(
          serverUrl: server.baseUrl, route: .conversation(sessionId: sessionID)))
    } catch {
      // The row menu hides Copy Link for a session without a web URL; the server URL itself was
      // already validated by the core on connect.
      return nil
    }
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
  /// The core's project for a sidebar folder.
  init(_ project: SessionProject) {
    self.init(id: project.projectID, name: project.name, icon: project.icon, muted: project.isMuted)
  }
}

extension SidebarAdapter {
  /// The tooltip's PR: its number, and its stored state when its host fetched one.
  static func pullRequest(_ pullRequest: RowPullRequest) -> SessionRowPullRequest {
    SessionRowPullRequest(pullRequest)
  }
}

// MARK: - Loading

extension SidebarAdapter {
  /// Load more and each folder's pages.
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
}

// MARK: - Shared Runs

/// Unfiled automation runs sit in the default automation folder,
/// including shared runs (the web's `sessionInSidebarFolder` and
/// `withAutomationFolder`).
extension SidebarAdapter {
  /// The placeholder folder's id, apart from any project's.
  static let sharedRunsFolderID = "automation-runs-placeholder"

  /// `folders` with the shared runs among `sessions` filed into the viewer's project named
  /// "Omnigent Automation", else into a placeholder where a new project of that name would
  /// sit: by name, or last under a manual order. Pinned runs stay pinned.
  static func withAutomationRuns(
    _ folders: [SessionProject], sessions: [OmnigentCoreFFI.SessionSummary],
    pinned: Set<String>, manualOrder: Bool
  ) -> [SessionProject] {
    let name = AutomationsMapping.defaultProjectName
    let filed = Set(folders.flatMap(\.sessionIds))
    let runs = sessions.filter { session in
      session.isAutomationRun && !pinned.contains(session.id)
        && !filed.contains(session.id)
    }.map(\.id)
    guard !runs.isEmpty else { return folders }
    var result = folders
    if let index = result.firstIndex(where: { $0.name == name && !$0.isPlaceholder }) {
      // After the project's own, which may keep a dragged order.
      result[index].sessionIds += runs
      return result
    }
    var placeholder = SessionProject(id: sharedRunsFolderID, name: name, sessionIds: runs)
    placeholder.isPlaceholder = true
    let index = manualOrder ? nil : result.firstIndex { $0.name > name }
    result.insert(placeholder, at: index ?? result.count)
    return result
  }
}

// MARK: - Nested Draft Rows

/// The provisional "New nested agent" rows of open Add nested agent composers, as the web's
/// `withNestedSessionDrafts` lays them over the sidebar: each the last member of its source's
/// family (a standalone source gets a family of its own), until the server's row replaces it.
enum SidebarNestedDraftRows {
  /// `state` with the open composers' rows: the nested agent drafts, and the folder whose New
  /// session page is open (the web's ghost row).
  static func applied(
    to state: SidebarViewState, creation: CreationStore?, list: SessionListStore
  ) -> SidebarViewState {
    var state = applied(to: state, drafts: creation?.nestedDrafts ?? [], list: list)
    state.composingFolderID = creation?.composingProject.map { projectFolderId(project: $0) }
    return state
  }

  /// `state` with `drafts`' rows; a draft the list already shows for real, or whose source the
  /// sidebar doesn't show, adds nothing.
  static func applied(
    to state: SidebarViewState, drafts: [NestedSessionDraft], list: SessionListStore
  ) -> SidebarViewState {
    guard !drafts.isEmpty else { return state }
    var state = state
    let listed = Array(list.sessionsByID.values)
    for draft in drafts where !listed.contains(where: draft.isReplaced) {
      add(draft, to: &state)
    }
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

/// Drops the provisional rows the list now shows for real, as rows arrive.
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

  /// What would retire a draft: each one's created session having its family, and its source's
  /// archived state.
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

/// The sidebar's view state, rebuilt only when the list changed.
///
/// A view that reads it is drawn again when a row can have moved (the list's
/// `placementRevision`, the filter, the projects, the display options), not when a session says
/// something new: each row reads its own session (`SidebarAdapter.live`). Building the state
/// walks every session through the core, so the window's other redraws reuse the last one.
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
  /// The list this follows, and whether it changed since `cached` was built.
  @ObservationIgnored private weak var followed: SessionListStore?
  @ObservationIgnored private var isStale = false
  /// Counts the changes to a row's own content that moved it (grouping by status or update).
  private var rearrangements = 0
  /// How many times the state was built for a reader, for tests.
  @ObservationIgnored private(set) var builds = 0

  /// The sidebar snapshot, reused until its inputs change.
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
      server: server,
      servers: servers, hasProjectDirectory: hasProjectDirectory)
    // Paging is a store of its own and cheap to read, so a reused state takes it afresh.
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

  /// Marks the kept state old. Where rows are grouped by what they say, a change that regroups
  /// them is one the list must draw, so its reader is told.
  func sessionListChanged(_ list: SessionListStore) {
    // A list this no longer reads still tells it.
    guard list === followed else { return }
    isStale = true
    guard let inputs, let cached,
      inputs.savedFilters != SidebarSessionFilters()
        || Self.followsRows(inputs.display, sorts: inputs.sorts)
    else {
      return
    }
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

  /// Marks "sidebar drawn" once the main thread has laid out and committed the frame this state
  /// shows in: after Core Animation's own observer (2 000 000) as the loop next waits. The main
  /// queue's next turn can come before that frame.
  private static func markDrawn(_ detail: String) {
    let activities = CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.exit.rawValue
    let observer = CFRunLoopObserverCreateWithHandler(nil, activities, false, 2_500_000) { _, _ in
      SidebarLoadSignposts.mark("sidebar drawn", detail)
    }
    CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
  }

  /// The counts a sidebar build's signpost carries.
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

  /// Whether a row's own status, marks, time or title can move it: grouping by status or last
  /// update, or a group sorted by what its rows say. Every row carries its creation date, so the
  /// created order never falls back to the update.
  private static func followsRows(_ display: SessionDisplayOptions, sorts: SessionGroupSorts)
    -> Bool
  {
    display.groupBy == .status || display.groupBy == .updated || sorts.followsRows
  }
}
