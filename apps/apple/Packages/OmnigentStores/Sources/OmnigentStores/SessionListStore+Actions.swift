public import OmnigentCoreFFI

extension SessionListStore {
  /// Shows `error` where edit failures show, for a sidebar action that failed elsewhere.
  public func reportFailure(_ error: CoreError) { setEditError(error) }

  /// Clears ``editError`` after the user has seen it.
  public func dismissEditError() { setEditError(nil) }

  /// Renames `sessionID` (edit permission).
  @discardableResult
  public func rename(_ sessionID: String, to title: String) async -> Bool {
    await edit(sessionID, .title(title: title))
  }

  /// Pins or unpins `sessionID` (view permission). A pin is stamped with the current time.
  @discardableResult
  public func setPinned(_ sessionID: String, _ pinned: Bool) async -> Bool {
    await edit(sessionID, .pinned(pinned: pinned))
  }

  /// Mutes or unmutes `sessionID` for the caller alone (view permission).
  @discardableResult
  public func setMuted(_ sessionID: String, _ muted: Bool) async -> Bool {
    await edit(sessionID, .muted(muted: muted))
  }

  /// Archives or restores `sessionID` (owner permission).
  @discardableResult
  public func setArchived(_ sessionID: String, _ archived: Bool, deleteWorktree: Bool = false)
    async -> Bool
  {
    await setArchived([sessionID], archived, deletingWorktrees: deleteWorktree ? [sessionID] : [])
      .isEmpty
  }

  /// Archives or restores `sessionIDs` as one change of the list, with the writes side by side.
  @discardableResult
  public func setArchived(
    _ sessionIDs: [String], _ archived: Bool, deletingWorktrees: Set<String> = []
  ) async -> Set<String> {
    await editBatch(sessionIDs, departing: archived) {
      .archived(archived: archived, deleteWorktree: deletingWorktrees.contains($0))
    }
  }

  /// Marks `sessionID` unread, or read.
  @discardableResult
  public func setUnread(_ sessionID: String, _ unread: Bool) async -> Bool {
    await perform { try await $0.setSessionUnread(sessionId: sessionID, unread: unread) }
  }

  /// Ends the live process of `sessionID`; the transcript stays.
  @discardableResult
  public func stop(_ sessionID: String) async -> Bool {
    await perform { try await $0.stopSession(sessionId: sessionID) }
  }

  /// Deletes `sessionID` and its history (owner), after the automation that runs from it.
  @discardableResult
  public func delete(_ sessionID: String, automation: String? = nil) async -> Bool {
    await deleteSession(sessionID, automation: automation) {
      try await $0.deleteSession(sessionId: sessionID)
    }
  }

  /// Deletes `sessionID` and its history, and with `deleteBranch` its worktree's local git branch.
  @discardableResult
  public func delete(_ sessionID: String, deleteBranch: Bool, automation: String? = nil) async
    -> Bool
  {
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
  @discardableResult
  public func leave(_ sessionID: String) async -> Bool {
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
  @discardableResult
  public func move(_ sessionID: String, to project: ProjectSummary?) async -> Bool {
    let resolved = await promoteProject(project)
    guard resolved.ok else { return false }
    let moved = await edit(sessionID, .project(projectId: resolved.id))
    if moved { await loadProjects() }
    return moved
  }

  /// Creates an empty project.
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
    await perform { _ = try await $0.setProjectMuted(project: project, muted: muted) }
  }

  /// Renames `project` when `name` differs and sets its icon when `icon` differs.
  @discardableResult
  public func editProject(_ project: ProjectSummary, name: String, icon: String?) async -> Bool {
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
  @discardableResult
  public func setProjectSortMode(_ mode: ProjectSortMode, projects: [ProjectSummary]) async
    -> Bool
  {
    if mode == .manual { return await saveProjectOrder(projects) }
    return await performReloadingProjects { try await $0.sortProjectsAlphabetically() }
  }

  /// Renames `project` and re-files its sessions.
  @discardableResult
  public func renameProject(_ project: ProjectSummary, to name: String) async -> ProjectSummary? {
    let renamed = await performValue { try await $0.renameProject(project: project, name: name) }
    if renamed != nil { await loadProjects() }
    return renamed
  }

  /// Deletes `project` after archiving and unfiling its sessions (never deleting them).
  @discardableResult
  public func deleteProject(_ project: ProjectSummary) async -> Bool {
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
  @discardableResult
  public func movePin(_ sessionID: String, slotOf targetID: String) async -> Bool {
    await perform { try await $0.movePin(sessionId: sessionID, targetId: targetID) }
  }

  /// Puts the pinned sessions named in `sessionIDs` into that order.
  @discardableResult
  public func setPinOrder(_ sessionIDs: [String]) async -> Bool {
    await perform { try await $0.setPinOrder(sessionIds: sessionIDs) }
  }

  /// Saves `projects` as the project order (promoting label-only ones), then re-reads them.
  @discardableResult
  public func saveProjectOrder(_ projects: [ProjectSummary]) async -> Bool {
    let previous = self.projects
    self.projects = projects
    let saved = await perform { _ = try await $0.saveProjectOrder(projects: projects) }
    if !saved { self.projects = previous }
    await loadProjects()
    return saved
  }

  /// Records whether `sessionID`'s composer holds a draft.
  public func setDraft(_ sessionID: String, _ hasDraft: Bool) {
    guard draftSessionIDs.contains(sessionID) != hasDraft else { return }
    if hasDraft { draftSessionIDs.insert(sessionID) } else { draftSessionIDs.remove(sessionID) }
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

  func withCore<Value>(
    message: String, _ operation: (ClientCore) async throws -> Value
  ) async throws(CoreError) -> Value {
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

  /// Moves `sessionID` into the nest of `destinationID`, or out of its own with `nil`.
  @discardableResult
  public func moveToNest(_ sessionID: String, destinationID: String?) async -> Bool {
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
  @discardableResult
  public func move(_ sessionIDs: [String], to project: ProjectSummary?) async -> Set<String> {
    let resolved = await promoteProject(project)
    guard resolved.ok else { return Set(sessionIDs) }
    let failed = await editBatch(sessionIDs) { _ in .project(projectId: resolved.id) }
    if failed.count < sessionIDs.count { await loadProjects() }
    return failed
  }

  // MARK: - Repository & Folder Projects

  /// Makes a project from a repository: cloned onto a host first, or saved for a sandbox.
  public func createRepositoryProject(_ request: RepositoryProjectRequest) async -> Result<
    ProjectSummary, CoreError
  > {
    await createProjectAction(reloading: true) {
      try await $0.createRepositoryProject(request: request)
    }
  }

  /// Creates the folder `~/<name>` on a host for a new project's working directory.
  public func createProjectFolder(hostID: String, name: String) async -> Result<
    String, CoreError
  > {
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

// MARK: - EditRetry, ListStatusExpectation & SessionGoalScope

/// An edit that failed, for the alert that reports it to offer again.
public struct EditRetry {
  /// The alert's title, naming what failed.
  public let title: String
  /// Makes the edit again.
  public let run: () -> Void
}

struct ListStatusExpectation {
  struct Pending {
    let withdraw: @MainActor () -> Void
  }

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

  func accepts(_ source: String) -> Bool { self == .unknown || self == .terminal(source) }

  var source: String? { if case .terminal(let source) = self { source } else { nil } }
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
