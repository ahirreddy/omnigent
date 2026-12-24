public import Observation
public import OmnigentCoreFFI

/// The server's sessions, kept in step with the core's `SessionListChanged` events. Ordering,
/// filtering and attention are the core's (`SessionIndex`), which is handed the rows that changed
/// and says what each change altered.
///
/// The list's status comes from the server's session rows, which arrive a moment after a
/// decision is answered or a turn is stopped. Those two actions record the status they expect
/// (``expect(_:for:)``) so the row changes at once; the session's next server row replaces the
/// expectation, confirming or reverting it.
///
/// A rename, pin, archive, move, delete or leave shows the same way from the core: its list
/// event arrives before the server answers, and a refused one arrives again with the row as it
/// was. This store keeps only the failure (``editError``) and what to offer beside it.
///
/// It is also the one source of attention (the core's `sessionAttention` and
/// `attentionTotals`): every surface that says what needs the user reads ``attention(of:)`` and
/// ``attentionTotals`` instead of counting rows itself, so their numbers agree.
@Observable
public final class SessionListStore {
  /// Every known session, by id, with any expected status applied.
  public private(set) var sessionsByID: [String: SessionSummary] = [:]
  /// Window restoration needs only membership and archive changes, independent of row activity.
  public private(set) var archivedByID: [String: Bool] = [:]
  /// Each known session's attention (Needs you > Failed > Working > Unread > Idle), by id.
  public private(set) var attentionByID: [String: SessionAttention] = [:]
  /// Totals across every known session. `sessionsNeedingYou` is the badge number (sidebar Inbox
  /// and Needs you, Dock, menu bar); `requests` is the pending decisions behind it.
  public private(set) var attentionTotals = AttentionTotals(
    sessionsNeedingYou: 0, requests: 0, working: 0, failed: 0, unread: 0)

  /// Observe a single attention count without waking up for changes to the other counts.
  public subscript(total field: KeyPath<AttentionTotals, UInt32>) -> UInt32 {
    access(keyPath: \.[total: field])
    return _attentionTotals[keyPath: field]
  }
  /// Sessions with activity the user has not seen, as the core reports them (`unreadChanged`):
  /// the server's per-viewer read state, with this device's marks as the fallback. Opening or
  /// focusing a session (`ConnectionStore.setView`) marks it seen.
  public var unreadIDs: Set<String> = [] {
    didSet { if unreadIDs != oldValue { unreadChanged(from: oldValue) } }
  }
  /// The sessions matching ``searchText`` and ``filter``: pinned first, then most recent.
  public private(set) var visible: [SessionSummary] = []
  /// Whether more than one session is shown, for views that need only that of the list.
  public private(set) var hasSeveralVisible = false
  /// Sessions that need the user (``AttentionState/needsYou``), archived or not, in display
  /// order. Its count is ``attentionTotals``' `sessionsNeedingYou`. Kept current here, so the
  /// views reading it (the palette, the Inbox) cost nothing per read.
  public private(set) var needsResponse: [SessionSummary] = []
  /// Whether the first list read finished.
  public private(set) var isLoaded = false
  /// Completed list reads, including a refresh that confirms the same membership.
  public private(set) var loadRevision = 0
  /// Search text, matched by the core.
  public var searchText = "" {
    didSet { if searchText != oldValue { queryChanged() } }
  }
  /// Which sessions show. The list holds archived sessions only while they show, as the web's.
  public var filter: SessionFilter = .all {
    didSet { if filter != oldValue { filterChanged(from: oldValue) } }
  }
  /// Counts the changes that can move a row in a list of the sessions: the visible sessions or
  /// their order changed, or a session's facts beyond what its own row says (its `placement`).
  public private(set) var placementRevision = 0
  /// The last list failure, until the next successful load.
  public internal(set) var lastError: CoreError?
  /// The last rename, pin or archive failure, until the next edit.
  public private(set) var editError: CoreError? {
    didSet { if editRetry != nil { editRetry = nil } }
  }
  /// The edit behind ``editError``, for its alert to offer again; it goes with the failure.
  public internal(set) var editRetry: EditRetry?
  /// Sessions whose archive, delete or leave the server has not answered. Their rows have left
  /// the list already; their tabs wait for the answer.
  public internal(set) var departing: Set<String> = []

  /// The core edits go through; set by the owning ``ConnectionStore``.
  @ObservationIgnored var core: ClientCore? {
    didSet { paging.core = core }
  }
  /// Waits until the events the core sent before answering a call are applied; set by the
  /// owning ``ConnectionStore``. Without one, the answer is all there is.
  @ObservationIgnored var eventsBeforeAnswer: () async -> Void = {}
  /// Pages loaded beyond the first ("Load more", project folders).
  public let paging = SessionListPaging()
  /// The caller's projects (sidebar folders), in display order.
  public internal(set) var projects: [ProjectSummary] = [] {
    didSet {
      let muted = projects.filter(\.muted)
      if muted != mutedProjects { mutedProjects = muted }
    }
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
  /// This device's host id, read each time the hosts load; `nil` when it is not a host (or
  /// the app cannot tell), and a local server's only online machine stands in for it.
  @ObservationIgnored public var thisMachineHostID: () -> String? = { nil }
  /// The last host list failure, until the next successful read.
  public internal(set) var hostsError: CoreError?
  /// The host reads the list asks for.
  @ObservationIgnored var hostReads = SessionListHostReads()
  /// Sessions whose composer holds an unsent draft.
  public internal(set) var draftSessionIDs: Set<String> = [] {
    didSet { if draftSessionIDs != oldValue { draftsChanged(from: oldValue) } }
  }

  /// The server's rows, as the core last reported them.
  private var serverSessions: [String: SessionSummary] = [:]
  /// Statuses expected after a local action, until the session's next server row.
  private var expectations: [String: Expectation] = [:]
  /// How long an expectation may stand without a server row, so a missed row cannot leave a
  /// wrong status behind.
  @ObservationIgnored var expectationLifetime: Duration = .seconds(30)

  private struct Expectation {
    let status: SessionListStatus
    let token: UInt64
  }

  @ObservationIgnored private var nextToken: UInt64 = 0

  /// The core's copy of the sessions in display order, with each one's attention.
  @ObservationIgnored private let index = SessionIndex()
  /// Where each session of ``visible`` is in it.
  @ObservationIgnored private var visiblePositions: [String: Int] = [:]
  /// Who is told after each change (``follow(_:)``).
  @ObservationIgnored private var followers: [WeakSessionListFollower] = []

  @ObservationIgnored private var openGoals: [String: OpenGoal] = [:]

  /// Creates an empty list.
  public init() {
    paging.reportFailure = { [weak self] in self?.reportFailure($0) }
  }

  /// Records `error` as the edit failure; `nil` clears it.
  func setEditError(_ error: CoreError?) {
    editError = error
  }

  /// Shows `sessionID` with `status` until its next server row arrives, which confirms or
  /// reverts it (or ``expectationLifetime`` passes). For a session the list does not know, this
  /// does nothing.
  /// - Parameters:
  ///   - status: The status the action leads to.
  ///   - sessionID: The session.
  /// - Returns: A token for ``withdrawExpectation(_:for:)``.
  @discardableResult
  public func expect(_ status: SessionListStatus, for sessionID: String) -> UInt64? {
    guard serverSessions[sessionID] != nil else { return nil }
    nextToken += 1
    let token = nextToken
    expectations[sessionID] = Expectation(status: status, token: token)
    refresh([sessionID])
    let lifetime = expectationLifetime
    Task { [weak self] in
      await sleepUnlessCancelled(for: lifetime)
      self?.withdrawExpectation(token, for: sessionID)
    }
    return token
  }

  /// Drops the expectation `token` of `sessionID` (its action failed, or it timed out), if it is
  /// still the current one.
  /// - Parameters:
  ///   - token: From ``expect(_:for:)``.
  ///   - sessionID: The session.
  public func withdrawExpectation(_ token: UInt64, for sessionID: String) {
    guard expectations[sessionID]?.token == token else { return }
    expectations[sessionID] = nil
    refresh([sessionID])
  }

  func edit(_ sessionID: String, _ change: SessionChange) async -> Bool {
    guard let core else {
      editError = .InvalidState(message: "Connect to a server before editing sessions.")
      return false
    }
    do {
      let updated = try await core.editSession(sessionId: sessionID, change: change)
      await eventsBeforeAnswer()
      serverSessions[updated.id] = updated
      expectations[updated.id] = nil
      refresh([updated.id])
      editError = nil
      return true
    } catch {
      // The row is back as it was before the failure shows.
      await eventsBeforeAnswer()
      editError = coreError(error)
      return false
    }
  }

  /// The rows and marks as they are now, read without observing them: for a reader that observes
  /// ``placementRevision`` or is told of changes (``follow(_:)``) instead.
  public var contents: SessionListContents {
    SessionListContents(
      visible: _visible, attention: _attentionByID, totals: _attentionTotals,
      unreadIDs: _unreadIDs, draftSessionIDs: _draftSessionIDs)
  }

  /// One session's summary and attention as the observation registrar knows them: a view that
  /// read one session is not redrawn for another session's row.
  subscript(summaryOf sessionID: String) -> SessionSummary? { _sessionsByID[sessionID] }
  /// The summary without its preview and time, for a reader that a new message should not redraw.
  subscript(withoutActivityOf sessionID: String) -> SessionSummary? {
    _sessionsByID[sessionID]?.withoutActivity
  }
  subscript(attentionOf sessionID: String) -> SessionAttention? {
    _attentionByID[sessionID]
  }
  subscript(unreadOf sessionID: String) -> Bool { _unreadIDs.contains(sessionID) }
  subscript(draftOf sessionID: String) -> Bool { _draftSessionIDs.contains(sessionID) }
}

// MARK: - Updates, Loading & Hosts

extension SessionListStore {
  func apply(_ change: SessionListChange) {
    // Every server row settles its session's expectation.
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
        serverSessions[session.id] = session
        expectations[session.id] = nil
      }
      refresh(Set(sessions.map(\.id)))
      askForUnlistedHosts(sessions)
    case .remove(let ids):
      for id in ids {
        serverSessions[id] = nil
        expectations[id] = nil
      }
      refresh(Set(ids))
    }
  }

  /// The row of `sessionID` as it shows: the server's, with any expected status applied.
  private func shownRow(_ sessionID: String) -> SessionSummary? {
    guard var session = serverSessions[sessionID] else { return nil }
    guard let expectation = expectations[sessionID] else { return session }
    session.status = expectation.status
    // An answered decision clears its request now; the next server row confirms the count.
    if expectation.status != .needsResponse { session.pendingRequests = 0 }
    return session
  }

  /// Brings the sessions of `ids` up to date with the server's rows and the expectations. Only
  /// the rows that differ cross to the core's index, unless every row was replaced.
  private func refresh(_ ids: Set<String>, resetting: Bool = false) {
    var rows: [SessionSummary] = []
    var removed: [String] = []
    var changed = ChangedSessions()
    var moves = false
    for id in ids {
      let row = shownRow(id)
      let previous = sessionsByID[id]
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

  /// Puts the changed `rows` where they already are in each list whose order the change kept.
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

  /// Applies what the index reported: the lists it reordered and the totals. Each assignment
  /// notifies every view that read the property, so an unchanged value is not assigned.
  private func settle(_ change: SessionIndexChange, moves: Bool = false) {
    if let ids = change.visible {
      visible = ids.compactMap { sessionsByID[$0] }
      visiblePositions = Dictionary(
        zip(visible.map(\.id), visible.indices), uniquingKeysWith: { first, _ in first })
      let several = visible.count > 1
      if several != hasSeveralVisible { hasSeveralVisible = several }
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

  private func queryChanged() {
    settle(index.setQuery(text: searchText, filter: filter))
  }

  func loaded() {
    loadRevision &+= 1
    isLoaded = true
    lastError = nil
  }

  /// Forgets everything of the account that was signed in.
  func clear() {
    openGoals = [:]
    serverSessions = [:]
    expectations = [:]
    isLoaded = false
    lastError = nil
    editError = nil
    viewerID = nil
    unreadIDs = []
    draftSessionIDs = []
    paging.clear()
    projects = []
    projectsError = nil
    projectSortMode = nil
    hostEnvironments = [:]
    hostsError = nil
    hostReads = SessionListHostReads(reload: hostReads.reload)
    refresh(Set(sessionsByID.keys), resetting: true)
  }

  /// The list's last read failed.
  func failed(_ error: CoreError) {
    lastError = error
  }

  /// The projects and their sort mode, as the core read them.
  func projectsLoaded(_ projects: [ProjectSummary], sortMode: ProjectSortMode) {
    if projects != self.projects { self.projects = projects }
    if sortMode != projectSortMode { projectSortMode = sortMode }
    if projectsError != nil { projectsError = nil }
  }

  /// Re-reads the project list (empty on a server without projects) and its sort mode, at once:
  /// the folders show as soon as their list lands.
  public func loadProjects() async {
    guard let core else { return }
    async let mode = core.projectSortMode()
    do {
      let projects = try await core.projects()
      if projects != self.projects { self.projects = projects }
    } catch {
      // The sort mode is not wanted without the projects: leaving it cancels its read.
      projectsError = coreError(error)
      return
    }
    do {
      let mode = try await mode
      if mode != projectSortMode { projectSortMode = mode }
      if projectsError != nil { projectsError = nil }
    } catch {
      projectsError = coreError(error)
    }
  }

  /// The connection is back: read failures that only said the server could not be reached go;
  /// the core reads the list, projects and hosts again.
  func connectionRecovered() {
    if lastError?.isConnectivityProblem == true { lastError = nil }
    if projectsError?.isConnectivityProblem == true { projectsError = nil }
    if hostsError?.isConnectivityProblem == true { hostsError = nil }
  }

  /// The filter changed. To or from Archived, the core also reads the pages with or without
  /// archived sessions.
  private func filterChanged(from previous: SessionFilter) {
    if (filter == .archived) != (previous == .archived) {
      core?.setSidebarShowsArchived(shown: filter == .archived)
    }
    queryChanged()
  }

  /// Re-reads the hosts and where a session on each runs.
  /// - Parameter serverURL: The connected server, which decides whether a host is this Mac.
  /// - Returns: The hosts; none when the read failed (``hostsError``).
  @discardableResult
  public func loadHosts(serverURL: String) async -> [CreationHost] {
    guard let core else { return [] }
    do {
      let hosts = try await core.hosts()
      let environments = OmnigentCoreFFI.hostEnvironments(
        hosts: hosts, serverUrl: serverURL, thisMachineHostId: thisMachineHostID())
      let byID = Dictionary(
        environments.map { ($0.hostId, $0.environment) }, uniquingKeysWith: { first, _ in first })
      if byID != hostEnvironments { hostEnvironments = byID }
      hostReads.hasRead = true
      hostsError = nil
      return hosts
    } catch {
      hostsError = coreError(error)
      return []
    }
  }

  /// Re-reads the hosts when an owned session names one the last read did not list. A server
  /// tells only clients on its own replica of a new host, such as a new session's sandbox.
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
}

// MARK: - Readers & Observation Following

extension SessionListStore {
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

  private static func sidebarGoal(_ open: OpenGoal?, in session: SessionSummary?)
    -> SessionGoal?
  {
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
  /// - Parameter limit: Maximum number of sessions.
  /// - Returns: Recent sessions in updated order.
  /// - Throws: The core’s connection or read error.
  public func paletteRecents(limit: UInt32) async throws(CoreError) -> [SessionSummary] {
    guard let core else {
      throw .InvalidState(message: "Connect to a server before reading sessions.")
    }
    do {
      return try await core.recentPaletteSessions(limit: limit)
    } catch {
      throw coreError(error)
    }
  }

  /// How many of `project`'s sessions, archived included, have an agent still working, which
  /// deleting the project stops.
  /// - Parameter project: The project.
  /// - Returns: The count, or `nil` when it could not be read (see ``editError``).
  public func workingSessions(in project: ProjectSummary) async -> Int? {
    var count: UInt32?
    let read = await perform { core in
      count = try await core.projectWorkingSessions(project: project)
    }
    return read ? count.map(Int.init) : nil
  }

  /// The summary of `sessionID`, if known.
  /// - Parameter sessionID: The session.
  /// - Returns: Its summary.
  public func session(_ sessionID: String) -> SessionSummary? {
    access(keyPath: \.[summaryOf: sessionID])
    return self[summaryOf: sessionID]
  }

  /// The attention of `sessionID`; Idle for a session the list does not know.
  /// - Parameter sessionID: The session.
  /// - Returns: Its state and the pending decisions the caller can answer.
  public func attention(of sessionID: String) -> SessionAttention {
    access(keyPath: \.[attentionOf: sessionID])
    return self[attentionOf: sessionID] ?? SessionAttention(state: .idle, requests: 0)
  }

  /// Whether `sessionID` has activity the user has not seen; a view that reads it is not redrawn
  /// for another session's mark.
  /// - Parameter sessionID: The session.
  /// - Returns: Whether it is unread.
  public func isUnread(_ sessionID: String) -> Bool {
    access(keyPath: \.[unreadOf: sessionID])
    return self[unreadOf: sessionID]
  }

  /// Whether the composer of `sessionID` holds an unsent draft, for that session's reader alone.
  /// - Parameter sessionID: The session.
  /// - Returns: Whether it has a draft.
  public func hasDraft(_ sessionID: String) -> Bool {
    access(keyPath: \.[draftOf: sessionID])
    return self[draftOf: sessionID]
  }

  /// The summary of `sessionID` without its preview and last-active time, which come back blank:
  /// a view that reads it is not redrawn for each message the session receives.
  /// - Parameter sessionID: The session.
  /// - Returns: Its summary, with `preview` empty and `updatedAt` zero.
  public func sessionWithoutActivity(_ sessionID: String) -> SessionSummary? {
    access(keyPath: \.[withoutActivityOf: sessionID])
    return self[withoutActivityOf: sessionID]
  }

  /// The parent of a sub-agent session, when the server reported one.
  /// - Parameter sessionID: The session.
  /// - Returns: The parent's id, or `nil` for a top-level (or unknown) session.
  public func parent(of sessionID: String) -> String? {
    sessionWithoutActivity(sessionID)?.configuration?.parentId.flatMap { $0.isEmpty ? nil : $0 }
  }

  /// The sessions whose summary, attention or marks a change altered.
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
    {
      for id in membership { archivedByID[id] = rows[id]?.isArchived }
    }

    func notifying(_ list: SessionListStore, registrar: ObservationRegistrar, _ change: () -> Void)
    {
      let summaryKeys: [KeyPath<SessionListStore, SessionSummary?>] =
        summaries.map { \.[summaryOf: $0] }
        + withoutActivity.map { \.[withoutActivityOf: $0] }
      let attentionKeys: [KeyPath<SessionListStore, SessionAttention?>] =
        attention.map { \.[attentionOf: $0] }
      for keyPath in summaryKeys { registrar.willSet(list, keyPath: keyPath) }
      for keyPath in attentionKeys { registrar.willSet(list, keyPath: keyPath) }
      for keyPath in marks { registrar.willSet(list, keyPath: keyPath) }
      change()
      for keyPath in summaryKeys { registrar.didSet(list, keyPath: keyPath) }
      for keyPath in attentionKeys { registrar.didSet(list, keyPath: keyPath) }
      for keyPath in marks { registrar.didSet(list, keyPath: keyPath) }
    }
  }

  /// Tells `follower` after each change, for a reader that decides for itself what a change
  /// means to it. The list holds it weakly.
  /// - Parameter follower: Who to tell.
  public func follow(_ follower: any SessionListFollower) {
    followers.removeAll { $0.follower == nil || $0.follower === follower }
    followers.append(WeakSessionListFollower(follower: follower))
  }

  private func tellFollowers(_ notify: (any SessionListFollower) -> Void) {
    for entry in followers {
      if let follower = entry.follower { notify(follower) }
    }
  }
}

// MARK: - Supporting Types

/// The host reads a session list asks for.
struct SessionListHostReads {
  /// Re-reads the hosts; set by the owning ``ConnectionStore``.
  var reload: () -> Void = {}
  /// The hosts were read since connecting.
  var hasRead = false
  /// Unlisted hosts of owned sessions a re-read was asked for, so each asks once.
  var askedFor: Set<String> = []
}

/// Told after each change to a ``SessionListStore``'s rows, attention, read marks or drafts.
public protocol SessionListFollower: AnyObject {
  /// The list changed; its values are already the new ones.
  /// - Parameter list: The list.
  func sessionListChanged(_ list: SessionListStore)
  /// Only the draft marks for these sessions changed.
  /// - Parameters:
  ///   - list: The updated list.
  ///   - ids: Sessions that gained or lost a draft.
  func sessionDraftsChanged(_ list: SessionListStore, ids: Set<String>)
}

extension SessionListFollower {
  /// Forwards draft changes to followers that refresh the whole list.
  public func sessionDraftsChanged(_ list: SessionListStore, ids: Set<String>) {
    sessionListChanged(list)
  }
}

/// A follower the list does not keep alive.
private struct WeakSessionListFollower {
  weak var follower: (any SessionListFollower)?
}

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

extension SessionSummary {
  /// This summary with its preview and last-active time blank: what stays the same when the
  /// session only says something new.
  var withoutActivity: SessionSummary {
    var summary = self
    summary.preview = ""
    summary.updatedAt = 0
    return summary
  }

  /// This summary without what its own row says (title, preview, time, status, requests,
  /// background work, terminal prompt, failure, whether its host and runner are up): what is
  /// left decides where the row is and what is around it. A watch's first snapshot tells each
  /// row's liveness, which the list reads leave out, and moves nothing.
  var placement: SessionSummary {
    var summary = withoutActivity
    summary.title = ""
    summary.status = .idle
    summary.pendingRequests = 0
    summary.pendingMirrors = []
    summary.backgroundWorkRunning = false
    summary.blockedOn = nil
    summary.failureMessage = nil
    summary.canStop = false
    summary.goalObservation = nil
    summary.configuration?.hostOnline = nil
    summary.configuration?.runnerOnline = nil
    summary.configuration?.runnerBound = nil
    summary.configuration?.hostResumable = nil
    return summary
  }
}

// MARK: - SessionListPaging

/// Which pages of sessions are loaded beyond the list's first: the sidebar's and the Inbox's
/// "Load more" (the core's list window, reported by `SessionListPagingChanged`), and each
/// project folder's own pages (`?project=`, as the web's folders read them), which the core
/// reads for the open folders and reports by `ProjectFoldersChanged`. Loaded sessions reach
/// ``SessionListStore`` as list upserts.
@Observable
public final class SessionListPaging {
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

  /// Restores the folder subscription before the workspace's projects finish loading.
  /// - Parameter account: The server and viewer, or `nil` when neither list has an owner.
  public func restoreOpenFolders(for account: String?) {
    guard let savedOpenFolders, account != restoredAccount else { return }
    restoredAccount = account
    setOpenFolders(account.map(savedOpenFolders) ?? [])
  }

  /// The folders the sidebar shows open.
  @ObservationIgnored private var sidebarFolders: Set<String> = []
  /// The folders whose board is shown; they stay loaded as an open folder does.
  @ObservationIgnored private var boardFolders: [String: Int] = [:]

  /// The core pages load through; set by the owning ``ConnectionStore``.
  @ObservationIgnored var core: ClientCore?
  /// Reports a failed folder read where list edit failures show.
  @ObservationIgnored var reportFailure: (CoreError) -> Void = { _ in }

  /// Creates paging with nothing loaded beyond the first page.
  public init() {}

  /// Loads the page of sessions after the loaded ones, unless none remain or one is loading.
  /// ``isLoading`` follows the core's report, which a second request before it arrives cannot
  /// double (the core reads one page at a time).
  public func loadMore() {
    guard hasMore, !isLoading, let core else { return }
    core.loadMoreSessions()
  }

  /// Loads a folder's first page, or its next one once that was read. The core reads nothing
  /// while a page is loading, for a first page it read already, or once every member is loaded.
  /// - Parameter project: The folder's project.
  public func loadProject(_ project: ProjectSummary) {
    let folderID = projectFolderId(project: project)
    let isLoaded = projects[folderID]?.isLoaded == true
    if folderFailures[folderID] != nil { folderFailures[folderID] = nil }
    core?.loadProjectFolder(project: project, next: isLoaded)
  }

  /// Tells the core which folders the sidebar shows open, so it reads their first pages as soon
  /// as the projects are known and keeps them through list reloads.
  /// - Parameter folderIDs: The open folders.
  public func setOpenFolders(_ folderIDs: Set<String>) {
    sidebarFolders = folderIDs
    reportOpenFolders()
  }

  /// A project's board shows (`true`) or leaves: while any board of it shows, the core keeps its
  /// folder's pages through list reloads, as it does an open folder's.
  /// - Parameters:
  ///   - folderID: The board's folder.
  ///   - isShown: Whether the board shows.
  public func setBoardShown(_ folderID: String, _ isShown: Bool) {
    let count = (boardFolders[folderID] ?? 0) + (isShown ? 1 : -1)
    boardFolders[folderID] = count > 0 ? count : nil
    reportOpenFolders()
  }

  /// The folders the core keeps read: open in the sidebar, or with a board shown.
  var openFolderIDs: Set<String> { sidebarFolders.union(boardFolders.keys) }

  private func reportOpenFolders() {
    core?.setOpenProjectFolders(folderIds: openFolderIDs.sorted())
  }

  func folderFailed(_ folderID: String, _ error: CoreError) {
    folderFailures[folderID] = error
    reportFailure(error)
  }

  func pagingChanged(hasMore: Bool, isLoading: Bool) {
    if hasMore != self.hasMore { self.hasMore = hasMore }
    if isLoading != self.isLoading { self.isLoading = isLoading }
  }

  func foldersChanged(_ folders: [ProjectFolderPaging]) {
    let pages = Dictionary(
      folders.map { folder in
        (
          folder.folderId,
          ProjectPages(
            isLoaded: folder.isLoaded, hasMoreAfter: folder.hasMoreAfter,
            isLoading: folder.isLoading)
        )
      }, uniquingKeysWith: { _, last in last })
    if pages != projects { projects = pages }
    let read = folders.filter { $0.isLoaded || $0.isLoading }.map(\.folderId)
    for folderID in read where folderFailures[folderID] != nil { folderFailures[folderID] = nil }
  }

  func clear() {
    pagingChanged(hasMore: false, isLoading: false)
    if !projects.isEmpty { projects = [:] }
    if !folderFailures.isEmpty { folderFailures = [:] }
  }
}
