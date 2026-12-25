public import Observation
public import OmnigentCoreFFI

/// The server's sessions, kept in step with the core's `SessionListChanged` events.
@Observable public final class SessionListStore {
  /// Every known session, by id, with any expected status applied.
  public private(set) var sessionsByID: [String: SessionSummary] = [:]
  /// Window restoration needs only membership and archive changes, independent of row activity.
  public private(set) var archivedByID: [String: Bool] = [:]
  /// Each known session's attention (Needs you > Failed > Working > Unread > Idle), by id.
  public private(set) var attentionByID: [String: SessionAttention] = [:]
  /// Totals across every known session.
  public private(set) var attentionTotals = AttentionTotals(
    sessionsNeedingYou: 0, requests: 0, working: 0, failed: 0, unread: 0)
  /// Observe a single attention count without waking up for changes to the other counts.
  public subscript(total field: KeyPath<AttentionTotals, UInt32>) -> UInt32 {
    access(keyPath: \.[total: field])
    return _attentionTotals[keyPath: field]
  }
  /// Sessions with activity the user has not seen, as the core reports them (`unreadChanged`).
  public var unreadIDs: Set<String> = [] {
    didSet { if unreadIDs != oldValue { unreadChanged(from: oldValue) } }
  }
  /// The sessions matching ``searchText`` and ``filter``: pinned first, then most recent.
  public private(set) var visible: [SessionSummary] = []
  /// Whether more than one session is shown, for views that need only that of the list.
  public private(set) var hasSeveralVisible = false
  /// Sessions that need the user (``AttentionState/needsYou``), archived or not, in display order.
  public private(set) var needsResponse: [SessionSummary] = []
  /// Whether the first list read finished.
  public private(set) var isLoaded = false
  /// Completed list reads, including a refresh that confirms the same membership.
  public private(set) var loadRevision = 0
  /// Search text, matched by the core.
  public var searchText = "" { didSet { if searchText != oldValue { queryChanged() } } }
  /// Which sessions show. The list holds archived sessions only while they show, as the web's.
  public var filter: SessionFilter = .all {
    didSet { if filter != oldValue { filterChanged(from: oldValue) } }
  }
  /// Counts the changes that can move a row in a list of the sessions.
  public private(set) var placementRevision = 0
  /// The last list failure, until the next successful load.
  public internal(set) var lastError: CoreError?
  /// The last rename, pin or archive failure, until the next edit.
  public private(set) var editError: CoreError? {
    didSet { if editRetry != nil { editRetry = nil } }
  }
  /// The edit behind ``editError``, for its alert to offer again; it goes with the failure.
  public internal(set) var editRetry: EditRetry?
  /// Sessions whose archive, delete or leave the server has not answered.
  public internal(set) var departing: Set<String> = []
  @ObservationIgnored var core: ClientCore? { didSet { paging.core = core } }
  @ObservationIgnored var eventsBeforeAnswer: () async -> Void = {}
  /// Pages loaded beyond the first ("Load more", project folders).
  public let paging = SessionListPaging()
  /// The caller's projects (sidebar folders), in display order.
  public internal(set) var projects: [ProjectSummary] = [] {
    didSet { setIfChanged(on: self, \.mutedProjects, to: projects.filter(\.muted)) }
  }
  /// The folders that silence their sessions, for the sidebar's per-row reads.
  public private(set) var mutedProjects: [ProjectSummary] = []
  /// The last project list failure, until the next successful read.
  public internal(set) var projectsError: CoreError?
  /// How projects are sorted; `nil` until read.
  public internal(set) var projectSortMode: ProjectSortMode?
  /// The connected user, for ownership (Shared, Mine, project membership).
  public internal(set) var viewerID: String?
  /// Where a session on each host runs, by host id (the sidebar's Environment detail).
  public internal(set) var hostEnvironments: [String: SessionEnvironment] = [:]
  /// This device's host id, read each time the hosts load.
  @ObservationIgnored public var thisMachineHostID: () -> String? = { nil }
  /// The last host list failure, until the next successful read.
  public internal(set) var hostsError: CoreError?
  @ObservationIgnored var hostReads = SessionListHostReads()
  /// Sessions whose composer holds an unsent draft.
  public internal(set) var draftSessionIDs: Set<String> = [] {
    didSet { if draftSessionIDs != oldValue { draftsChanged(from: oldValue) } }
  }
  private var serverSessions: [String: SessionSummary] = [:]
  private var expectations: [String: (status: SessionListStatus, token: UInt64)] = [:]
  @ObservationIgnored var expectationLifetime: Duration = .seconds(30)
  @ObservationIgnored private var nextToken: UInt64 = 0
  @ObservationIgnored private let index = SessionIndex()
  @ObservationIgnored private var visiblePositions: [String: Int] = [:]
  @ObservationIgnored private var followers: [WeakSessionListFollower] = []
  @ObservationIgnored private var openGoals: [String: OpenGoal] = [:]
  /// Creates an empty list.
  public init() { paging.reportFailure = { [weak self] in self?.reportFailure($0) } }
  func setEditError(_ error: CoreError?) { editError = error }
  /// Shows `sessionID` with `status` until its next server row arrives.
  @discardableResult public func expect(_ status: SessionListStatus, for sessionID: String)
    -> UInt64?
  {
    guard serverSessions[sessionID] != nil else { return nil }
    nextToken += 1
    let token = nextToken
    expectations[sessionID] = (status, token)
    refresh([sessionID])
    let lifetime = expectationLifetime
    Task { [weak self] in
      await sleepUnlessCancelled(for: lifetime)
      self?.withdrawExpectation(token, for: sessionID)
    }
    return token
  }
  /// Drops the expectation `token` of `sessionID`, if it is still the current one.
  public func withdrawExpectation(_ token: UInt64, for sessionID: String) {
    guard expectations[sessionID]?.token == token else { return }
    expectations[sessionID] = nil
    refresh([sessionID])
  }
  func edit(_ sessionID: String, _ change: SessionChange) async -> Bool {
    guard
      let updated = await performValue({
        try await $0.editSession(sessionId: sessionID, change: change)
      })
    else { return false }
    (serverSessions[updated.id], expectations[updated.id]) = (updated, nil)
    refresh([updated.id])
    return true
  }
  /// The rows and marks as they are now, read without observing them.
  public var contents: SessionListContents {
    SessionListContents(
      visible: _visible, attention: _attentionByID, totals: _attentionTotals, unreadIDs: _unreadIDs,
      draftSessionIDs: _draftSessionIDs)
  }
  subscript(summaryOf sessionID: String) -> SessionSummary? { _sessionsByID[sessionID] }
  subscript(withoutActivityOf sessionID: String) -> SessionSummary? {
    _sessionsByID[sessionID]?.withoutActivity
  }
  subscript(attentionOf sessionID: String) -> SessionAttention? { _attentionByID[sessionID] }
  subscript(unreadOf sessionID: String) -> Bool { _unreadIDs.contains(sessionID) }
  subscript(draftOf sessionID: String) -> Bool { _draftSessionIDs.contains(sessionID) }
  func apply(_ change: SessionListChange) {
    switch change {
    case .reset(let sessions):
      let known = Set(serverSessions.keys)
      serverSessions = Dictionary(
        sessions.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
      expectations = [:]
      refresh(known.union(serverSessions.keys), resetting: true)
      askForUnlistedHosts(sessions)
    case .upsert(let sessions):
      for session in sessions {
        (serverSessions[session.id], expectations[session.id]) = (session, nil)
      }
      refresh(Set(sessions.map(\.id)))
      askForUnlistedHosts(sessions)
    case .remove(let ids):
      for id in ids { (serverSessions[id], expectations[id]) = (nil, nil) }
      refresh(Set(ids))
    }
  }
  private func shownRow(_ sessionID: String) -> SessionSummary? {
    guard var session = serverSessions[sessionID] else { return nil }
    guard let expectation = expectations[sessionID] else { return session }
    session.status = expectation.status
    if expectation.status != .needsResponse { session.pendingRequests = 0 }
    return session
  }
  private func refresh(_ ids: Set<String>, resetting: Bool = false) {
    var (rows, removed, changed, moves): ([SessionSummary], [String], ChangedSessions, Bool) = (
      [], [], ChangedSessions(), false
    )
    for id in ids {
      let (row, previous) = (shownRow(id), sessionsByID[id])
      guard row != previous else { continue }
      changed.record(id, from: previous, to: row)
      if row?.placement != previous?.placement { moves = true }
      if let row { rows.append(row) } else { removed.append(id) }
    }
    guard !changed.summaries.isEmpty else { return }
    let change =
      resetting
      ? index.reset(sessions: Array(serverSessions.values), unreadIds: Array(unreadIDs))
      : index.update(upserted: rows, removed: removed)
    changed.attention = change.attention.map(\.sessionId)
    changed.notifying(self, registrar: _$observationRegistrar) {
      withMutation(keyPath: \.sessionsByID) {
        for row in rows { _sessionsByID[row.id] = row }
        for id in removed { _sessionsByID[id] = nil }
      }
      if !changed.membership.isEmpty {
        changed.updateMembership(&archivedByID, from: _sessionsByID)
      }
      setAttention(change.attention)
    }
    replace(rows, keptBy: change)
    settle(change, moves: moves)
  }
  private func replace(_ rows: [SessionSummary], keptBy change: SessionIndexChange) {
    if change.visible == nil {
      let shown = rows.compactMap { row in visiblePositions[row.id].map { ($0, row) } }
      if !shown.isEmpty {
        withMutation(keyPath: \.visible) {
          for (position, row) in shown { _visible[position] = row }
        }
      }
    }
    guard change.needsResponse == nil else { return }
    let needing = rows.compactMap { row in
      needsResponse.firstIndex { $0.id == row.id }.map { ($0, row) }
    }
    guard !needing.isEmpty else { return }
    withMutation(keyPath: \.needsResponse) {
      for (position, row) in needing { _needsResponse[position] = row }
    }
  }
  private func setAttention(_ changes: [SessionAttentionChange]) {
    guard !changes.isEmpty else { return }
    withMutation(keyPath: \.attentionByID) {
      for change in changes { _attentionByID[change.sessionId] = change.attention }
    }
  }
  private func settle(_ change: SessionIndexChange, moves: Bool = false) {
    if let ids = change.visible {
      visible = ids.compactMap { sessionsByID[$0] }
      visiblePositions = Dictionary(
        zip(visible.map(\.id), visible.indices), uniquingKeysWith: { first, _ in first })
      setIfChanged(on: self, \.hasSeveralVisible, to: visible.count > 1)
    }
    if let ids = change.needsResponse { needsResponse = ids.compactMap { sessionsByID[$0] } }
    updateTotals(change.totals)
    if change.visible != nil || moves { placementRevision += 1 }
    tellFollowers { $0.sessionListChanged(self) }
  }
  private func updateTotals(_ totals: AttentionTotals) {
    guard totals != _attentionTotals else { return }
    let fields: [KeyPath<AttentionTotals, UInt32>] = [
      \.sessionsNeedingYou, \.requests, \.working, \.failed, \.unread,
    ]
    let changed = fields.filter { _attentionTotals[keyPath: $0] != totals[keyPath: $0] }
    for field in changed { _$observationRegistrar.willSet(self, keyPath: \.[total: field]) }
    attentionTotals = totals
    for field in changed { _$observationRegistrar.didSet(self, keyPath: \.[total: field]) }
  }
  private func unreadChanged(from previous: Set<String>) {
    let change = index.setUnread(unreadIds: Array(unreadIDs))
    var changed = ChangedSessions()
    changed.attention = change.attention.map(\.sessionId)
    changed.marks = unreadIDs.symmetricDifference(previous).map { \.[unreadOf: $0] }
    changed.notifying(self, registrar: _$observationRegistrar) { setAttention(change.attention) }
    settle(change)
  }
  private func draftsChanged(from previous: Set<String>) {
    var changed = ChangedSessions()
    let ids = draftSessionIDs.symmetricDifference(previous)
    changed.marks = ids.map { \.[draftOf: $0] }
    changed.notifying(self, registrar: _$observationRegistrar) {}
    tellFollowers { $0.sessionDraftsChanged(self, ids: ids) }
  }
  private func queryChanged() { settle(index.setQuery(text: searchText, filter: filter)) }
  func loaded() { (loadRevision, isLoaded, lastError) = (loadRevision &+ 1, true, nil) }
  func clear() {
    (openGoals, serverSessions, expectations) = ([:], [:], [:])
    (isLoaded, lastError, editError, viewerID) = (false, nil, nil, nil)
    (unreadIDs, draftSessionIDs) = ([], [])
    paging.clear()
    (projects, projectsError, projectSortMode) = ([], nil, nil)
    (hostEnvironments, hostsError) = ([:], nil)
    hostReads = SessionListHostReads(reload: hostReads.reload)
    refresh(Set(sessionsByID.keys), resetting: true)
  }
  func failed(_ error: CoreError) { lastError = error }
  func projectsLoaded(_ projects: [ProjectSummary], sortMode: ProjectSortMode) {
    setIfChanged(on: self, \.projects, to: projects)
    setIfChanged(on: self, \.projectSortMode, to: sortMode)
    if projectsError != nil { projectsError = nil }
  }
  /// Re-reads the project list and its sort mode, at once.
  public func loadProjects() async {
    guard let core else { return }
    async let mode = core.projectSortMode()
    do {
      setIfChanged(on: self, \.projects, to: try await core.projects())
      setIfChanged(on: self, \.projectSortMode, to: try await mode)
      if projectsError != nil { projectsError = nil }
    } catch { projectsError = coreError(error) }
  }
  func connectionRecovered() {
    if lastError?.isConnectivityProblem == true { lastError = nil }
    if projectsError?.isConnectivityProblem == true { projectsError = nil }
    if hostsError?.isConnectivityProblem == true { hostsError = nil }
  }
  private func filterChanged(from previous: SessionFilter) {
    if (filter == .archived) != (previous == .archived) {
      core?.setSidebarShowsArchived(shown: filter == .archived)
    }
    queryChanged()
  }
  /// Re-reads the hosts and where a session on each runs.
  @discardableResult public func loadHosts(serverURL: String) async -> [CreationHost] {
    guard let core else { return [] }
    do {
      let hosts = try await core.hosts()
      let byID = OmnigentCoreFFI.hostEnvironments(
        hosts: hosts, serverUrl: serverURL, thisMachineHostId: thisMachineHostID()
      ).keyedFirst { ($0.hostId, $0.environment) }
      setIfChanged(on: self, \.hostEnvironments, to: byID)
      (hostReads.hasRead, hostsError) = (true, nil)
      return hosts
    } catch {
      hostsError = coreError(error)
      return []
    }
  }
  private func askForUnlistedHosts(_ sessions: [SessionSummary]) {
    guard hostReads.hasRead else { return }
    let unlisted = Set(
      sessions.compactMap { session -> String? in
        guard isOwned(session), let host = session.configuration?.hostId, !host.isEmpty,
          hostEnvironments[host] == nil
        else { return nil }
        return host
      }
    ).subtracting(hostReads.askedFor)
    guard !unlisted.isEmpty else { return }
    hostReads.askedFor.formUnion(unlisted)
    hostReads.reload()
  }
  struct OpenGoal: Equatable {
    let goal: SessionGoal?
    let reportedAt: Int64
    let source: String?
  }
  /// The sidebar's goal, including reads and writes confirmed by the open session.
  public func sidebarGoal(for session: SessionSummary) -> SessionGoal? {
    access(keyPath: \.[openGoalOf: session.id])
    return Self.sidebarGoal(openGoals[session.id], in: session)
  }
  private static func sidebarGoal(_ open: OpenGoal?, in session: SessionSummary?) -> SessionGoal? {
    let listed = session?.currentGoalObservation
    guard let open, open.reportedAt >= (listed?.reportedAt ?? .min),
      open.source.flatMap({ session?.goalScope.accepts($0) }) != false
    else { return listed?.goal }
    return open.goal
  }
  private subscript(openGoalOf id: String) -> OpenGoal? { openGoals[id] }
  func setOpenGoal(_ goal: OpenGoal?, for id: String) {
    let previous = openGoals[id]
    guard previous != goal else { return }
    let session = self[summaryOf: id]
    if Self.sidebarGoal(previous, in: session) == Self.sidebarGoal(goal, in: session) {
      openGoals[id] = goal
    } else {
      withMutation(keyPath: \.[openGoalOf: id]) { openGoals[id] = goal }
    }
  }
  /// The newest sessions on the server, archived included, without changing the sidebar’s page.
  public func paletteRecents(limit: UInt32) async throws(CoreError) -> [SessionSummary] {
    try await withCore(message: "Connect to a server before reading sessions.") {
      try await $0.recentPaletteSessions(limit: limit)
    }
  }
  /// How many of `project`'s sessions, archived included, have an agent still working.
  public func workingSessions(in project: ProjectSummary) async -> Int? {
    await performValue { Int(try await $0.projectWorkingSessions(project: project)) }
  }
  /// The summary of `sessionID`, if known.
  public func session(_ sessionID: String) -> SessionSummary? {
    access(keyPath: \.[summaryOf: sessionID])
    return self[summaryOf: sessionID]
  }
  /// The attention of `sessionID`; Idle for a session the list does not know.
  public func attention(of sessionID: String) -> SessionAttention {
    access(keyPath: \.[attentionOf: sessionID])
    return self[attentionOf: sessionID] ?? SessionAttention(state: .idle, requests: 0)
  }
  /// Whether `sessionID` has activity the user has not seen.
  public func isUnread(_ sessionID: String) -> Bool {
    access(keyPath: \.[unreadOf: sessionID])
    return self[unreadOf: sessionID]
  }
  /// Whether the composer of `sessionID` holds an unsent draft, for that session's reader alone.
  public func hasDraft(_ sessionID: String) -> Bool {
    access(keyPath: \.[draftOf: sessionID])
    return self[draftOf: sessionID]
  }
  /// The summary of `sessionID` without its preview and last-active time, which come back blank.
  public func sessionWithoutActivity(_ sessionID: String) -> SessionSummary? {
    access(keyPath: \.[withoutActivityOf: sessionID])
    return self[withoutActivityOf: sessionID]
  }
  /// The parent of a sub-agent session, when the server reported one.
  public func parent(of sessionID: String) -> String? {
    sessionWithoutActivity(sessionID)?.configuration?.parentId.flatMap { $0.isEmpty ? nil : $0 }
  }
  struct ChangedSessions {
    var summaries: [String] = []
    var withoutActivity: [String] = []
    var membership: [String] = []
    var attention: [String] = []
    var marks: [KeyPath<SessionListStore, Bool>] = []
    mutating func record(_ id: String, from previous: SessionSummary?, to row: SessionSummary?) {
      summaries.append(id)
      if row?.withoutActivity != previous?.withoutActivity { withoutActivity.append(id) }
      if row?.isArchived != previous?.isArchived { membership.append(id) }
    }
    func updateMembership(_ archivedByID: inout [String: Bool], from rows: [String: SessionSummary])
    { for id in membership { archivedByID[id] = rows[id]?.isArchived } }
    func notifying(_ list: SessionListStore, registrar: ObservationRegistrar, _ change: () -> Void)
    {
      let summaryKeys: [KeyPath<SessionListStore, SessionSummary?>] =
        summaries.map { \.[summaryOf: $0] } + withoutActivity.map { \.[withoutActivityOf: $0] }
      let attentionKeys: [KeyPath<SessionListStore, SessionAttention?>] = attention.map {
        \.[attentionOf: $0]
      }
      for keyPath in summaryKeys { registrar.willSet(list, keyPath: keyPath) }
      for keyPath in attentionKeys { registrar.willSet(list, keyPath: keyPath) }
      for keyPath in marks { registrar.willSet(list, keyPath: keyPath) }
      change()
      for keyPath in summaryKeys { registrar.didSet(list, keyPath: keyPath) }
      for keyPath in attentionKeys { registrar.didSet(list, keyPath: keyPath) }
      for keyPath in marks { registrar.didSet(list, keyPath: keyPath) }
    }
  }
  /// Tells `follower` after each change.
  public func follow(_ follower: any SessionListFollower) {
    followers.removeAll { $0.follower == nil || $0.follower === follower }
    followers.append(WeakSessionListFollower(follower: follower))
  }
  private func tellFollowers(_ notify: (any SessionListFollower) -> Void) {
    for entry in followers { if let follower = entry.follower { notify(follower) } }
  }
}
extension SessionListStore {
  /// Shows `error` where edit failures show, for a sidebar action that failed elsewhere.
  public func reportFailure(_ error: CoreError) { setEditError(error) }
  /// Clears ``editError`` after the user has seen it.
  public func dismissEditError() { setEditError(nil) }
  /// Renames `sessionID` (edit permission).
  @discardableResult public func rename(_ sessionID: String, to title: String) async -> Bool {
    await edit(sessionID, .title(title: title))
  }
  /// Pins or unpins `sessionID` (view permission). A pin is stamped with the current time.
  @discardableResult public func setPinned(_ sessionID: String, _ pinned: Bool) async -> Bool {
    await edit(sessionID, .pinned(pinned: pinned))
  }
  /// Mutes or unmutes `sessionID` for the caller alone (view permission).
  @discardableResult public func setMuted(_ sessionID: String, _ muted: Bool) async -> Bool {
    await edit(sessionID, .muted(muted: muted))
  }
  /// Archives or restores `sessionID` (owner permission).
  @discardableResult public func setArchived(
    _ sessionID: String, _ archived: Bool, deleteWorktree: Bool = false
  ) async -> Bool {
    await setArchived([sessionID], archived, deletingWorktrees: deleteWorktree ? [sessionID] : [])
      .isEmpty
  }
  /// Archives or restores `sessionIDs` as one change of the list, with the writes side by side.
  @discardableResult public func setArchived(
    _ sessionIDs: [String], _ archived: Bool, deletingWorktrees: Set<String> = []
  ) async -> Set<String> {
    await editBatch(sessionIDs, departing: archived) {
      .archived(archived: archived, deleteWorktree: deletingWorktrees.contains($0))
    }
  }
  /// Marks `sessionID` unread, or read.
  @discardableResult public func setUnread(_ sessionID: String, _ unread: Bool) async -> Bool {
    await perform { try await $0.setSessionUnread(sessionId: sessionID, unread: unread) }
  }
  /// Ends the live process of `sessionID`; the transcript stays.
  @discardableResult public func stop(_ sessionID: String) async -> Bool {
    await perform { try await $0.stopSession(sessionId: sessionID) }
  }
  /// Deletes `sessionID` and its history (owner), after the automation that runs from it.
  @discardableResult public func delete(_ sessionID: String, automation: String? = nil) async
    -> Bool
  {
    await deleteSession(sessionID, automation: automation) {
      try await $0.deleteSession(sessionId: sessionID)
    }
  }
  /// Deletes `sessionID` and its history, and with `deleteBranch` its worktree's local git branch.
  @discardableResult public func delete(
    _ sessionID: String, deleteBranch: Bool, automation: String? = nil
  ) async -> Bool {
    await deleteSession(sessionID, automation: automation) {
      try await $0.deleteSessionWithBranch(sessionId: sessionID, deleteBranch: deleteBranch)
    }
  }
  private func deleteSession(
    _ sessionID: String, automation: String?, _ remove: (ClientCore) async throws -> Void
  ) async -> Bool {
    await whileDeparting([sessionID]) {
      await perform { core in
        if let automation { try await core.deleteSourceAutomation(id: automation) }
        try await remove(core)
      }
    }
  }
  /// Leaves `sessionID`, shared with the caller.
  @discardableResult public func leave(_ sessionID: String) async -> Bool {
    await whileDeparting([sessionID]) {
      await perform { try await $0.leaveSession(sessionId: sessionID) }
    }
  }
  private func promoteProject(_ project: ProjectSummary?) async -> (ok: Bool, id: String?) {
    guard let project, project.id == nil else { return (true, project?.id) }
    guard let promoted = await renameProject(project, to: project.name) else { return (false, nil) }
    return (true, promoted.id)
  }
  /// Files `sessionID` into `project`, or removes it from its project.
  @discardableResult public func move(_ sessionID: String, to project: ProjectSummary?) async
    -> Bool
  {
    let resolved = await promoteProject(project)
    guard resolved.ok else { return false }
    let moved = await edit(sessionID, .project(projectId: resolved.id))
    if moved { await loadProjects() }
    return moved
  }
  /// Creates an empty project.
  @discardableResult public func createProject(named name: String, icon: String? = nil) async
    -> ProjectSummary?
  {
    var created: ProjectSummary?
    let succeeded = await perform { core in
      created = try await core.createProject(name: name)
      if let icon, let project = created {
        created = try await core.setProjectIcon(project: project, icon: icon)
      }
    }
    if succeeded || created != nil { await loadProjects() }
    return created
  }
  /// Changes whether the project's sessions notify the viewer.
  @discardableResult public func setProjectMuted(_ project: ProjectSummary, _ muted: Bool) async
    -> Bool
  {
    await perform { _ = try await $0.setProjectMuted(project: project, muted: muted) }
  }
  /// Renames `project` when `name` differs and sets its icon when `icon` differs.
  @discardableResult public func editProject(_ project: ProjectSummary, name: String, icon: String?)
    async -> Bool
  {
    var current = project
    return await performReloadingProjects { core in
      if name != project.name {
        current = try await core.renameProject(project: current, name: name)
      }
      if icon != project.icon {
        current = try await core.setProjectIcon(project: current, icon: icon)
      }
    }
  }
  /// Sorts projects by name, or keeps `projects` (their order on screen) as the manual order.
  @discardableResult public func setProjectSortMode(
    _ mode: ProjectSortMode, projects: [ProjectSummary]
  ) async -> Bool {
    mode == .manual
      ? await saveProjectOrder(projects)
      : await performReloadingProjects { try await $0.sortProjectsAlphabetically() }
  }
  /// Renames `project` and re-files its sessions.
  @discardableResult public func renameProject(_ project: ProjectSummary, to name: String) async
    -> ProjectSummary?
  {
    let renamed = await performValue { try await $0.renameProject(project: project, name: name) }
    if renamed != nil { await loadProjects() }
    return renamed
  }
  /// Deletes `project` after archiving and unfiling its sessions (never deleting them).
  @discardableResult public func deleteProject(_ project: ProjectSummary) async -> Bool {
    await performReloadingProjects { try await $0.deleteProject(project: project) }
  }
  private func performReloadingProjects(_ operation: (ClientCore) async throws -> Void) async
    -> Bool
  {
    let succeeded = await perform(operation)
    await loadProjects()
    return succeeded
  }
  /// Moves `sessionID` into `targetID`'s slot of the Pinned section, pinning it if needed.
  @discardableResult public func movePin(_ sessionID: String, slotOf targetID: String) async -> Bool
  { await perform { try await $0.movePin(sessionId: sessionID, targetId: targetID) } }
  /// Puts the pinned sessions named in `sessionIDs` into that order.
  @discardableResult public func setPinOrder(_ sessionIDs: [String]) async -> Bool {
    await perform { try await $0.setPinOrder(sessionIds: sessionIDs) }
  }
  /// Saves `projects` as the project order (promoting label-only ones), then re-reads them.
  @discardableResult public func saveProjectOrder(_ projects: [ProjectSummary]) async -> Bool {
    let previous = self.projects
    self.projects = projects
    let saved = await perform { _ = try await $0.saveProjectOrder(projects: projects) }
    if !saved { self.projects = previous }
    await loadProjects()
    return saved
  }
  /// Records whether `sessionID`'s composer holds a draft.
  public func setDraft(_ sessionID: String, _ hasDraft: Bool) {
    if draftSessionIDs.contains(sessionID) != hasDraft {
      draftSessionIDs.set(sessionID, present: hasDraft)
    }
  }
  /// The visible session ids in each project, in display order.
  public func members(of sessions: [SessionSummary]) -> [[String]] {
    projectMembers(projects: projects, sessions: sessions, viewerId: viewerID)
  }
  /// Whether the viewer owns `session` (an unreported owner counts as the viewer's).
  public func isOwned(_ session: SessionSummary) -> Bool {
    sessionIsOwnedBy(session: session, viewerId: viewerID)
  }
  /// Sessions on the server whose title.
  public func search(_ query: String, inMessages: Bool, limit: UInt32 = 10) async throws(CoreError)
    -> [SessionSummary]
  {
    try await withCore(message: "Connect to a server before searching sessions.") {
      try await $0.searchSessions(query: query, inMessages: inMessages, limit: limit)
    }
  }
  func withCore<Value>(message: String, _ operation: (ClientCore) async throws -> Value)
    async throws(CoreError) -> Value
  {
    guard let core else { throw .InvalidState(message: message) }
    return try await mapCoreError { try await operation(core) }
  }
  func performValue<Value>(_ operation: (ClientCore) async throws -> Value) async -> Value? {
    guard let core else {
      setEditError(.InvalidState(message: "Connect to a server before editing sessions."))
      return nil
    }
    do {
      let result = try await operation(core)
      await eventsBeforeAnswer()
      setEditError(nil)
      return result
    } catch {
      await eventsBeforeAnswer()
      setEditError(coreError(error))
      return nil
    }
  }
  func perform(_ operation: (ClientCore) async throws -> Void) async -> Bool {
    await performValue(operation) != nil
  }
  /// Offers the edit that just failed again, in the alert for ``editError``.
  public func offerRetry(_ title: String, _ run: @escaping () -> Void) {
    if editError != nil { editRetry = EditRetry(title: title, run: run) }
  }
  private func editBatch(
    _ sessionIDs: [String], departing: Bool = false, change: (String) -> SessionChange
  ) async -> Set<String> {
    guard let core else {
      setEditError(.InvalidState(message: "Connect to a server before editing sessions."))
      return Set(sessionIDs)
    }
    let edits = sessionIDs.map { SessionEdit(sessionId: $0, change: change($0)) }
    let failures = await whileDeparting(departing ? sessionIDs : []) {
      await core.editSessions(edits: edits)
    }
    setEditError(failures.first?.error)
    return Set(failures.map(\.sessionId))
  }
  private func whileDeparting<Answer>(_ sessionIDs: [String], _ operation: () async -> Answer) async
    -> Answer
  {
    if !sessionIDs.isEmpty { departing.formUnion(sessionIDs) }
    let answer = await operation()
    await eventsBeforeAnswer()
    if !sessionIDs.isEmpty { departing.subtract(sessionIDs) }
    return answer
  }
  /// Moves `sessionID` into the nest of `destinationID`, or out of its own with `nil`.
  @discardableResult public func moveToNest(_ sessionID: String, destinationID: String?) async
    -> Bool
  {
    await perform { try await $0.moveToNest(sessionId: sessionID, destinationId: destinationID) }
  }
  /// A page of sessions not archived whose title matches `query`, for the Nests picker.
  public func searchTitles(_ query: String, after: String?, limit: UInt32 = 20)
    async throws(CoreError) -> SessionSearchPage
  {
    try await withCore(message: "Connect to a server before searching sessions.") {
      try await $0.searchSessionTitles(query: query, after: after, limit: limit)
    }
  }
  /// Files `sessionIDs` into `project`.
  @discardableResult public func move(_ sessionIDs: [String], to project: ProjectSummary?) async
    -> Set<String>
  {
    let resolved = await promoteProject(project)
    guard resolved.ok else { return Set(sessionIDs) }
    let failed = await editBatch(sessionIDs) { _ in .project(projectId: resolved.id) }
    if failed.count < sessionIDs.count { await loadProjects() }
    return failed
  }
  /// Makes a project from a repository: cloned onto a host first, or saved for a sandbox.
  public func createRepositoryProject(_ request: RepositoryProjectRequest) async -> Result<
    ProjectSummary, CoreError
  > {
    await createProjectAction(reloading: true) {
      try await $0.createRepositoryProject(request: request)
    }
  }
  /// Creates the folder `~/<name>` on a host for a new project's working directory.
  public func createProjectFolder(hostID: String, name: String) async -> Result<String, CoreError> {
    await createProjectAction { try await $0.createProjectFolder(hostId: hostID, name: name) }
  }
  /// Makes a project whose sessions start on a host, in a working directory when one is given.
  public func createFolderProject(_ request: FolderProjectRequest) async -> Result<
    ProjectSummary, CoreError
  > {
    await createProjectAction(reloading: true) {
      try await $0.createFolderProject(request: request)
    }
  }
  private func createProjectAction<Value>(
    reloading: Bool = false, _ body: (ClientCore) async throws -> Value
  ) async -> Result<Value, CoreError> {
    guard let core else {
      return .failure(.InvalidState(message: "Connect to a server before creating a project."))
    }
    return await coreResult {
      let value = try await body(core)
      if reloading { await loadProjects() }
      return value
    }
  }
}
struct SessionListHostReads {
  var reload: () -> Void = {}
  var hasRead = false
  var askedFor: Set<String> = []
}
/// Told after each change to a ``SessionListStore``'s rows, attention, read marks or drafts.
public protocol SessionListFollower: AnyObject {
  func sessionListChanged(_ list: SessionListStore)
  func sessionDraftsChanged(_ list: SessionListStore, ids: Set<String>)
}
extension SessionListFollower {
  /// Forwards draft changes to followers that refresh the whole list.
  public func sessionDraftsChanged(_ list: SessionListStore, ids: Set<String>) {
    sessionListChanged(list)
  }
}
private struct WeakSessionListFollower { weak var follower: (any SessionListFollower)? }
/// A ``SessionListStore``'s rows and marks at one moment.
public struct SessionListContents: Equatable, Sendable {
  /// The sessions matching the search and filter, in display order.
  public var visible: [SessionSummary]
  /// Each known session's attention, by id.
  public var attention: [String: SessionAttention]
  /// Totals across every known session.
  public var totals: AttentionTotals
  /// Sessions with activity the user has not seen.
  public var unreadIDs: Set<String>
  /// Sessions whose composer holds an unsent draft.
  public var draftSessionIDs: Set<String>
}
/// An edit that failed, for the alert that reports it to offer again.
public struct EditRetry {
  /// The alert's title, naming what failed.
  public let title: String
  /// Makes the edit again.
  public let run: () -> Void
}
struct ListStatusExpectation {
  struct Pending { let withdraw: @MainActor () -> Void }
  private let record: (@MainActor (SessionListStatus) -> Pending)?
  init() { record = nil }
  init(list: SessionListStore, sessionID: String) {
    record = { [weak list] status in
      guard let list, let token = list.expect(status, for: sessionID) else { return Pending {} }
      return Pending { [weak list] in list?.withdrawExpectation(token, for: sessionID) }
    }
  }
  func expect(_ status: SessionListStatus) -> Pending { record?(status) ?? Pending {} }
}
enum SessionGoalScope: Equatable {
  case unknown, unsupported
  case terminal(String)
  init(harness: String?, wrapper: String?) {
    if harness == nil && wrapper == nil {
      self = .unknown
      return
    }
    self =
      switch goalControl(wrapper: wrapper, harness: harness, agentName: nil, parentId: nil) {
      case .managed: .terminal("codex-native")
      case .command: .terminal("claude-native")
      case nil: .unsupported
      }
  }
  func accepts(_ source: String) -> Bool { self == .unknown || self == .terminal(source) }
  var source: String? { if case .terminal(let source) = self { source } else { nil } }
}
extension SessionSummary {
  var withoutActivity: SessionSummary {
    var summary = self
    (summary.preview, summary.updatedAt) = ("", 0)
    return summary
  }
  var placement: SessionSummary {
    var summary = withoutActivity
    (summary.title, summary.status, summary.pendingRequests, summary.pendingMirrors) = (
      "", .idle, 0, []
    )
    (summary.backgroundWorkRunning, summary.blockedOn, summary.failureMessage) = (false, nil, nil)
    (summary.canStop, summary.goalObservation) = (false, nil)
    summary.configuration?.hostOnline = nil
    summary.configuration?.runnerOnline = nil
    summary.configuration?.runnerBound = nil
    summary.configuration?.hostResumable = nil
    return summary
  }
  var goalScope: SessionGoalScope {
    .init(harness: configuration?.harness, wrapper: configuration?.wrapper)
  }
  /// The goal observation for the session's current terminal.
  public var currentGoalObservation: SessionGoalObservation? {
    goalObservation.flatMap { goalScope.accepts($0.source) ? $0 : nil }
  }
}
/// Which pages of sessions are loaded beyond the list's first.
@Observable public final class SessionListPaging {
  /// One project folder's pages.
  public struct ProjectPages: Equatable, Sendable {
    /// The folder's first page was read.
    public var isLoaded = false
    /// Members exist after the loaded pages.
    public var hasMoreAfter = false
    /// A page is loading.
    public var isLoading = false
    /// More members exist on the server.
    public var hasMore: Bool { !isLoaded || hasMoreAfter }
  }
  /// More sessions exist after the loaded ones.
  public private(set) var hasMore = false
  /// A page of them is loading.
  public private(set) var isLoading = false
  /// Project folders' pages, by folder id (the core's `projectFolderId`).
  public private(set) var projects: [String: ProjectPages] = [:]
  /// Why a folder's last read failed, by folder id, until it reads again.
  public private(set) var folderFailures: [String: CoreError] = [:]
  /// Supplies a workspace's saved open folders when its live or cached account becomes known.
  @ObservationIgnored public var savedOpenFolders: ((String) -> Set<String>)?
  @ObservationIgnored private var restoredAccount: String?
  @ObservationIgnored private var sidebarFolders: Set<String> = []
  @ObservationIgnored private var boardFolders: [String: Int] = [:]
  @ObservationIgnored var core: ClientCore?
  @ObservationIgnored var reportFailure: (CoreError) -> Void = { _ in }
  /// Creates paging with nothing loaded beyond the first page.
  public init() {}
  /// Restores the folder subscription before the workspace's projects finish loading.
  public func restoreOpenFolders(for account: String?) {
    guard let savedOpenFolders, account != restoredAccount else { return }
    restoredAccount = account
    setOpenFolders(account.map(savedOpenFolders) ?? [])
  }
  /// Loads the page of sessions after the loaded ones, unless none remain or one is loading.
  public func loadMore() { if hasMore, !isLoading { core?.loadMoreSessions() } }
  /// Loads a folder's first page, or its next one once that was read.
  public func loadProject(_ project: ProjectSummary) {
    let folderID = projectFolderId(project: project)
    if folderFailures[folderID] != nil { folderFailures[folderID] = nil }
    core?.loadProjectFolder(project: project, next: projects[folderID]?.isLoaded == true)
  }
  /// Tells the core which folders the sidebar shows open.
  public func setOpenFolders(_ folderIDs: Set<String>) {
    sidebarFolders = folderIDs
    reportOpenFolders()
  }
  /// A project's board shows (`true`) or leaves.
  public func setBoardShown(_ folderID: String, _ isShown: Bool) {
    let count = (boardFolders[folderID] ?? 0) + (isShown ? 1 : -1)
    boardFolders[folderID] = count > 0 ? count : nil
    reportOpenFolders()
  }
  var openFolderIDs: Set<String> { sidebarFolders.union(boardFolders.keys) }
  private func reportOpenFolders() {
    core?.setOpenProjectFolders(folderIds: openFolderIDs.sorted())
  }
  func folderFailed(_ folderID: String, _ error: CoreError) {
    folderFailures[folderID] = error
    reportFailure(error)
  }
  func pagingChanged(hasMore: Bool, isLoading: Bool) {
    setIfChanged(on: self, \.hasMore, to: hasMore)
    setIfChanged(on: self, \.isLoading, to: isLoading)
  }
  func foldersChanged(_ folders: [ProjectFolderPaging]) {
    let pages = Dictionary(
      folders.map {
        (
          $0.folderId,
          ProjectPages(
            isLoaded: $0.isLoaded, hasMoreAfter: $0.hasMoreAfter, isLoading: $0.isLoading)
        )
      }, uniquingKeysWith: { _, last in last })
    setIfChanged(on: self, \.projects, to: pages)
    for folder in folders
    where (folder.isLoaded || folder.isLoading) && folderFailures[folder.folderId] != nil {
      folderFailures[folder.folderId] = nil
    }
  }
  func clear() {
    pagingChanged(hasMore: false, isLoading: false)
    if !projects.isEmpty { projects = [:] }
    if !folderFailures.isEmpty { folderFailures = [:] }
  }
}
