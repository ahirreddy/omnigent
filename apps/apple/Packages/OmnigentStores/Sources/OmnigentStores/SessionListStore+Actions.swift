public import OmnigentCoreFFI

/// Rename, pin and archive, the sidebar row menu's other actions, and the project folders. Each
/// reports a failure in ``SessionListStore/editError`` and returns whether it succeeded; the
/// list itself changes through the core's events.
extension SessionListStore {
  /// Shows `error` where edit failures show, for a sidebar action that failed elsewhere.
  /// - Parameter error: The failure.
  public func reportFailure(_ error: CoreError) {
    setEditError(error)
  }

  /// Clears ``editError`` after the user has seen it.
  public func dismissEditError() {
    setEditError(nil)
  }

  /// Renames `sessionID` (edit permission). The title is trimmed and must be 1 to 120
  /// characters; the list updates from the core's acknowledgement.
  /// - Parameters:
  ///   - sessionID: The session.
  ///   - title: The new title.
  /// - Returns: Whether the rename was saved; a failure is in ``editError``.
  @discardableResult
  public func rename(_ sessionID: String, to title: String) async -> Bool {
    await edit(sessionID, .title(title: title))
  }

  /// Pins or unpins `sessionID` (view permission). A pin is stamped with the current time.
  /// - Parameters:
  ///   - sessionID: The session.
  ///   - pinned: Pin or unpin.
  /// - Returns: Whether the change was saved; a failure is in ``editError``.
  @discardableResult
  public func setPinned(_ sessionID: String, _ pinned: Bool) async -> Bool {
    await edit(sessionID, .pinned(pinned: pinned))
  }

  /// Mutes or unmutes `sessionID` for the caller alone (view permission, servers that offer
  /// `sessionMute`): a muted session sends no notifications and shows no unread.
  /// - Parameters:
  ///   - sessionID: The session.
  ///   - muted: Mute or unmute.
  /// - Returns: Whether the change was saved; a failure is in ``editError``.
  @discardableResult
  public func setMuted(_ sessionID: String, _ muted: Bool) async -> Bool {
    await edit(sessionID, .muted(muted: muted))
  }

  /// Archives or restores `sessionID` (owner permission).
  /// - Parameters:
  ///   - sessionID: The session.
  ///   - archived: Archive or restore.
  ///   - deleteWorktree: When archiving, also remove its git worktree (the branch is kept).
  /// - Returns: Whether the change was saved; a failure is in ``editError``.
  @discardableResult
  public func setArchived(_ sessionID: String, _ archived: Bool, deleteWorktree: Bool = false)
    async -> Bool
  {
    let refused = await setArchived(
      [sessionID], archived, deletingWorktrees: deleteWorktree ? [sessionID] : [])
    return refused.isEmpty
  }

  /// Archives or restores `sessionIDs` (owner permission) as one change of the list, with the
  /// writes side by side: one refused session does not hold back the others.
  /// - Parameters:
  ///   - sessionIDs: The sessions.
  ///   - archived: Archive or restore.
  ///   - deletingWorktrees: When archiving, the sessions whose git worktree is removed too.
  /// - Returns: The sessions that were not saved; the first failure is in ``editError``.
  @discardableResult
  public func setArchived(
    _ sessionIDs: [String], _ archived: Bool, deletingWorktrees: Set<String> = []
  ) async -> Set<String> {
    guard let core else {
      setEditError(.InvalidState(message: "Connect to a server before editing sessions."))
      return Set(sessionIDs)
    }
    let edits = sessionIDs.map { sessionID in
      SessionEdit(
        sessionId: sessionID,
        change: .archived(
          archived: archived, deleteWorktree: deletingWorktrees.contains(sessionID)))
    }
    let failures = await whileDeparting(archived ? sessionIDs : []) {
      await core.editSessions(edits: edits)
    }
    setEditError(failures.first?.error)
    return Set(failures.map(\.sessionId))
  }

  /// Marks `sessionID` unread, or read.
  /// - Parameters:
  ///   - sessionID: The session.
  ///   - unread: Unread or read.
  /// - Returns: Whether the mark was saved.
  @discardableResult
  public func setUnread(_ sessionID: String, _ unread: Bool) async -> Bool {
    await perform { core in try await core.setSessionUnread(sessionId: sessionID, unread: unread) }
  }

  /// Ends the live process of `sessionID`; the transcript stays.
  /// - Parameter sessionID: The session.
  /// - Returns: Whether the stop was sent.
  @discardableResult
  public func stop(_ sessionID: String) async -> Bool {
    await perform { core in try await core.stopSession(sessionId: sessionID) }
  }

  /// Deletes `sessionID` and its history (owner), after the automation that runs from it.
  /// - Parameters:
  ///   - sessionID: The session.
  ///   - automation: The automation that runs from it, deleted first; a failure keeps the
  ///     session.
  /// - Returns: Whether it was deleted.
  @discardableResult
  public func delete(_ sessionID: String, automation: String? = nil) async -> Bool {
    await whileDeparting([sessionID]) {
      await perform { core in
        if let automation { try await core.deleteSourceAutomation(id: automation) }
        try await core.deleteSession(sessionId: sessionID)
      }
    }
  }

  /// Deletes `sessionID` and its history, and with `deleteBranch` its worktree's local git
  /// branch (irreversible), after the automation that runs from it.
  /// - Parameters:
  ///   - sessionID: The session.
  ///   - deleteBranch: Also delete the branch.
  ///   - automation: The automation that runs from it, deleted first.
  /// - Returns: Whether it was deleted.
  @discardableResult
  public func delete(_ sessionID: String, deleteBranch: Bool, automation: String? = nil) async
    -> Bool
  {
    await whileDeparting([sessionID]) {
      await perform { core in
        if let automation { try await core.deleteSourceAutomation(id: automation) }
        try await core.deleteSessionWithBranch(sessionId: sessionID, deleteBranch: deleteBranch)
      }
    }
  }

  /// Leaves `sessionID`, shared with the caller.
  /// - Parameter sessionID: The session.
  /// - Returns: Whether the caller left it.
  @discardableResult
  public func leave(_ sessionID: String) async -> Bool {
    await whileDeparting([sessionID]) {
      await perform { core in try await core.leaveSession(sessionId: sessionID) }
    }
  }

  /// Files `sessionID` into `project`, or removes it from its project. A label-only project
  /// is promoted to a first-class one first, as the web does.
  /// - Parameters:
  ///   - sessionID: The session.
  ///   - project: The project, or `nil`.
  /// - Returns: Whether it moved.
  @discardableResult
  public func move(_ sessionID: String, to project: ProjectSummary?) async -> Bool {
    var projectID = project?.id
    if let project, projectID == nil {
      guard let promoted = await renameProject(project, to: project.name) else { return false }
      projectID = promoted.id
    }
    let moved = await edit(sessionID, .project(projectId: projectID))
    // A label-only folder disappears once its last session leaves it.
    if moved { await loadProjects() }
    return moved
  }

  /// Creates an empty project.
  /// - Parameters:
  ///   - name: Its name.
  ///   - icon: An emoji icon, or `nil`.
  /// - Returns: The project, or `nil` on failure.
  @discardableResult
  public func createProject(named name: String, icon: String? = nil) async -> ProjectSummary? {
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
  @discardableResult
  public func setProjectMuted(_ project: ProjectSummary, _ muted: Bool) async -> Bool {
    await perform { core in
      _ = try await core.setProjectMuted(project: project, muted: muted)
    }
  }

  /// Renames `project` when `name` differs and sets its icon when `icon` differs.
  /// - Parameters:
  ///   - project: The project.
  ///   - name: The name.
  ///   - icon: The emoji icon, or `nil` for the folder.
  /// - Returns: Whether every change was saved.
  @discardableResult
  public func editProject(_ project: ProjectSummary, name: String, icon: String?) async -> Bool {
    var current = project
    let succeeded = await perform { core in
      if name != project.name {
        current = try await core.renameProject(project: current, name: name)
      }
      if icon != project.icon {
        current = try await core.setProjectIcon(project: current, icon: icon)
      }
    }
    await loadProjects()
    return succeeded
  }

  /// Sorts projects by name, or keeps `projects` (their order on screen) as the manual order.
  /// - Parameters:
  ///   - mode: The sort mode.
  ///   - projects: The projects in display order, saved for a manual order.
  /// - Returns: Whether it saved.
  @discardableResult
  public func setProjectSortMode(_ mode: ProjectSortMode, projects: [ProjectSummary]) async
    -> Bool
  {
    switch mode {
    case .manual:
      return await saveProjectOrder(projects)
    case .alphabetical:
      let saved = await perform { core in try await core.sortProjectsAlphabetically() }
      await loadProjects()
      return saved
    }
  }

  /// Renames `project` and re-files its sessions.
  /// - Parameters:
  ///   - project: The project.
  ///   - name: The new name.
  /// - Returns: The renamed project, or `nil` on failure.
  @discardableResult
  public func renameProject(_ project: ProjectSummary, to name: String) async -> ProjectSummary? {
    var renamed: ProjectSummary?
    let succeeded = await perform { core in
      renamed = try await core.renameProject(project: project, name: name)
    }
    if succeeded { await loadProjects() }
    return renamed
  }

  /// Deletes `project` after archiving and unfiling its sessions (never deleting them).
  /// - Parameter project: The project.
  /// - Returns: Whether it was deleted.
  @discardableResult
  public func deleteProject(_ project: ProjectSummary) async -> Bool {
    let deleted = await perform { core in try await core.deleteProject(project: project) }
    await loadProjects()
    return deleted
  }

  /// Moves `sessionID` into `targetID`'s slot of the Pinned section, pinning it if needed.
  /// - Parameters:
  ///   - sessionID: The dragged session.
  ///   - targetID: The pinned session it was dropped on.
  /// - Returns: Whether every write was saved.
  @discardableResult
  public func movePin(_ sessionID: String, slotOf targetID: String) async -> Bool {
    await perform { core in try await core.movePin(sessionId: sessionID, targetId: targetID) }
  }

  /// Puts the pinned sessions named in `sessionIDs` into that order, in the slots they hold now
  /// in the Pinned section; pins that are not named keep their place.
  /// - Parameter sessionIDs: The pinned sessions, in their new order.
  /// - Returns: Whether every write was saved.
  @discardableResult
  public func setPinOrder(_ sessionIDs: [String]) async -> Bool {
    await perform { core in try await core.setPinOrder(sessionIds: sessionIDs) }
  }

  /// Saves `projects` as the project order (promoting label-only ones), then re-reads them.
  /// - Parameter projects: The projects, in their new order.
  /// - Returns: Whether the order was saved.
  @discardableResult
  public func saveProjectOrder(_ projects: [ProjectSummary]) async -> Bool {
    let previous = self.projects
    self.projects = projects
    let saved = await perform { core in _ = try await core.saveProjectOrder(projects: projects) }
    if !saved { self.projects = previous }
    await loadProjects()
    return saved
  }

  /// Records whether `sessionID`'s composer holds a draft.
  /// - Parameters:
  ///   - sessionID: The session.
  ///   - hasDraft: Whether it does.
  public func setDraft(_ sessionID: String, _ hasDraft: Bool) {
    guard draftSessionIDs.contains(sessionID) != hasDraft else { return }
    if hasDraft {
      draftSessionIDs.insert(sessionID)
    } else {
      draftSessionIDs.remove(sessionID)
    }
  }

  /// The visible session ids in each project, in display order: sessions the viewer owns that
  /// carry the project's id or legacy label (the core's `projectMembers`).
  /// - Parameter sessions: The sessions to group, in display order.
  /// - Returns: One id list per entry of ``projects``.
  public func members(of sessions: [SessionSummary]) -> [[String]] {
    projectMembers(projects: projects, sessions: sessions, viewerId: viewerID)
  }

  /// Whether the viewer owns `session` (an unreported owner counts as the viewer's).
  /// - Parameter session: The session.
  /// - Returns: Whether it is the viewer's own.
  public func isOwned(_ session: SessionSummary) -> Bool {
    sessionIsOwnedBy(session: session, viewerId: viewerID)
  }

  /// Sessions on the server whose title, or message content, matches `query` (archived
  /// included), beyond the loaded list.
  /// - Parameters:
  ///   - query: The search text.
  ///   - inMessages: Match message content instead of titles; previews are the snippets.
  ///   - limit: The most to return.
  /// - Returns: The matches, most recent first.
  /// - Throws: The core's error.
  public func search(_ query: String, inMessages: Bool, limit: UInt32 = 10) async throws(CoreError)
    -> [SessionSummary]
  {
    guard let core else {
      throw .InvalidState(message: "Connect to a server before searching sessions.")
    }
    do {
      return try await core.searchSessions(query: query, inMessages: inMessages, limit: limit)
    } catch {
      throw coreError(error)
    }
  }

  /// Runs `operation`, returning once the list shows what the core changed before answering:
  /// the new rows on success, and on a refusal the rows put back before the failure is reported.
  func perform(_ operation: (ClientCore) async throws -> Void) async -> Bool {
    guard let core else {
      setEditError(.InvalidState(message: "Connect to a server before editing sessions."))
      return false
    }
    do {
      try await operation(core)
      await eventsBeforeAnswer()
      setEditError(nil)
      return true
    } catch {
      await eventsBeforeAnswer()
      setEditError(coreError(error))
      return false
    }
  }

  /// Offers the edit that just failed again, in the alert for ``editError``. Without a failure
  /// on record there is nothing to offer it beside.
  /// - Parameters:
  ///   - title: The alert's title, naming what failed.
  ///   - run: Makes the edit again.
  public func offerRetry(_ title: String, _ run: @escaping () -> Void) {
    guard editError != nil else { return }
    editRetry = EditRetry(title: title, run: run)
  }

  /// Counts `sessionIDs` as ``departing`` until `operation` has the server's answer and the
  /// rows show it.
  private func whileDeparting<Answer>(
    _ sessionIDs: [String], _ operation: () async -> Answer
  ) async -> Answer {
    if !sessionIDs.isEmpty { departing.formUnion(sessionIDs) }
    let answer = await operation()
    await eventsBeforeAnswer()
    if !sessionIDs.isEmpty { departing.subtract(sessionIDs) }
    return answer
  }

  // MARK: - Session Families

  /// Moves `sessionID` into the nest of `destinationID`, or out of its own with `nil`. The rows
  /// of both nests change once the server answers.
  /// - Parameters:
  ///   - sessionID: The session.
  ///   - destinationID: A session of the nest it joins, or `nil`.
  /// - Returns: Whether it moved; a failure is in ``editError``.
  @discardableResult
  public func moveToNest(_ sessionID: String, destinationID: String?) async -> Bool {
    await perform { core in
      try await core.moveToNest(sessionId: sessionID, destinationId: destinationID)
    }
  }

  /// A page of sessions not archived whose title matches `query`, for the Nests picker.
  /// - Parameters:
  ///   - query: The search text.
  ///   - after: The cursor of the page to read; `nil` for the first.
  ///   - limit: The most to return.
  /// - Returns: The matches, most recent first, and the next page's cursor.
  /// - Throws: The core's error.
  public func searchTitles(_ query: String, after: String?, limit: UInt32 = 20)
    async throws(CoreError) -> SessionSearchPage
  {
    guard let core else {
      throw .InvalidState(message: "Connect to a server before searching sessions.")
    }
    do {
      return try await core.searchSessionTitles(query: query, after: after, limit: limit)
    } catch {
      throw coreError(error)
    }
  }

  /// Files `sessionIDs` into `project`, or removes them from their project, as one change of
  /// the list (the bulk bar's Move to project). A label-only project is promoted first. A nested
  /// family member moves with its representative, which must be among them
  /// (`sessionsCanMoveTogether`); otherwise every move is refused before any request.
  /// - Parameters:
  ///   - sessionIDs: The sessions.
  ///   - project: The project, or `nil`.
  /// - Returns: The sessions that did not move; the first failure is in ``editError``.
  @discardableResult
  public func move(_ sessionIDs: [String], to project: ProjectSummary?) async -> Set<String> {
    guard let core else {
      setEditError(.InvalidState(message: "Connect to a server before editing sessions."))
      return Set(sessionIDs)
    }
    var projectID = project?.id
    if let project, projectID == nil {
      guard let promoted = await renameProject(project, to: project.name) else {
        return Set(sessionIDs)
      }
      projectID = promoted.id
    }
    let edits = sessionIDs.map { sessionID in
      SessionEdit(sessionId: sessionID, change: .project(projectId: projectID))
    }
    let failures = await core.editSessions(edits: edits)
    await eventsBeforeAnswer()
    setEditError(failures.first?.error)
    // A label-only folder disappears once its last session leaves it.
    if failures.count < sessionIDs.count { await loadProjects() }
    return Set(failures.map(\.sessionId))
  }

  // MARK: - Repository & Folder Projects

  /// Makes a project from a repository: cloned onto a host first, or saved for a sandbox.
  /// - Returns: The project, or the words to show in the sheet; nothing goes to ``editError``.
  public func createRepositoryProject(_ request: RepositoryProjectRequest) async -> Result<
    ProjectSummary, CoreError
  > {
    guard let core else {
      return .failure(.InvalidState(message: "Connect to a server before creating a project."))
    }
    do {
      let project = try await core.createRepositoryProject(request: request)
      await loadProjects()
      return .success(project)
    } catch {
      return .failure(coreError(error))
    }
  }

  /// Creates the folder `~/<name>` on a host for a new project's working directory.
  /// - Returns: The folder's absolute path, or the words to show in the sheet.
  public func createProjectFolder(hostID: String, name: String) async -> Result<
    String, CoreError
  > {
    guard let core else {
      return .failure(.InvalidState(message: "Connect to a server before creating a project."))
    }
    do {
      return .success(try await core.createProjectFolder(hostId: hostID, name: name))
    } catch {
      return .failure(coreError(error))
    }
  }

  /// Makes a project whose sessions start on a host, in a working directory when one is given.
  /// - Returns: The project, or the words to show in the sheet; nothing goes to ``editError``.
  public func createFolderProject(_ request: FolderProjectRequest) async -> Result<
    ProjectSummary, CoreError
  > {
    guard let core else {
      return .failure(.InvalidState(message: "Connect to a server before creating a project."))
    }
    do {
      let project = try await core.createFolderProject(request: request)
      await loadProjects()
      return .success(project)
    } catch {
      return .failure(coreError(error))
    }
  }
}

// MARK: - EditRetry, ListStatusExpectation & SessionGoalScope

/// An edit that failed, for the alert that reports it to offer again.
public struct EditRetry {
  /// The alert's title, naming what failed.
  public let title: String
  /// Makes the edit again.
  public let run: () -> Void
}

/// Lets a conversation's stores tell the session list what status an action leads to, before
/// the server's row says so (see ``SessionListStore/expect(_:for:)``).
struct ListStatusExpectation {
  /// An expectation that can be taken back when its action fails.
  struct Pending {
    let withdraw: @MainActor () -> Void
  }

  private let record: (@MainActor (SessionListStatus) -> Pending)?

  /// One that records nothing, for stores without a list.
  init() {
    record = nil
  }

  /// One that records on `list` for `sessionID`.
  /// - Parameters:
  ///   - list: The session list; held weakly.
  ///   - sessionID: The session.
  init(list: SessionListStore, sessionID: String) {
    record = { [weak list] status in
      guard let list, let token = list.expect(status, for: sessionID) else {
        return Pending {}
      }
      return Pending { [weak list] in list?.withdrawExpectation(token, for: sessionID) }
    }
  }

  /// Shows `status` for the session until its next server row.
  /// - Parameter status: The expected status.
  /// - Returns: The way to take it back.
  func expect(_ status: SessionListStatus) -> Pending {
    record?(status) ?? Pending {}
  }
}

/// Native goals belong to the terminal that reported them. Sparse legacy rows have no owner.
enum SessionGoalScope: Equatable {
  case unknown
  case unsupported
  case terminal(String)

  init(harness: String?, wrapper: String?) {
    if harness == nil && wrapper == nil {
      self = .unknown
      return
    }
    switch goalControl(wrapper: wrapper, harness: harness, agentName: nil, parentId: nil) {
    case .managed: self = .terminal("codex-native")
    case .command: self = .terminal("claude-native")
    case nil: self = .unsupported
    }
  }

  func accepts(_ source: String) -> Bool {
    self == .unknown || self == .terminal(source)
  }

  var source: String? {
    if case .terminal(let source) = self { return source }
    return nil
  }
}

extension SessionSummary {
  var goalScope: SessionGoalScope {
    .init(harness: configuration?.harness, wrapper: configuration?.wrapper)
  }

  /// The goal observation for the session's current terminal.
  public var currentGoalObservation: SessionGoalObservation? {
    goalObservation.flatMap { goalScope.accepts($0.source) ? $0 : nil }
  }
}
