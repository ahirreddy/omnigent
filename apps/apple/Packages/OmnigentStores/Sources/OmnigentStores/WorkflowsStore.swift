import Foundation
public import Observation
public import OmnigentCoreFFI

/// Saved workflows for Chat's Run a workflow sheet, Tasks tab descendant runs, and deep links.
@Observable public final class WorkflowsStore: CoreBackedStore {
  /// The caller's workflows, drafts included, as far as paged.
  public private(set) var owned: CreationLoad<[SavedWorkflow]> = .idle
  /// The next page of ``owned``; `nil` on the last.
  public private(set) var ownedCursor: String?
  /// A further page of ``owned`` is being read.
  public private(set) var isLoadingMoreOwned = false
  /// The workflows shared with the caller, as far as paged.
  public private(set) var shared: CreationLoad<[SavedWorkflow]> = .idle
  /// The next page of ``shared``; `nil` on the last.
  public private(set) var sharedCursor: String?
  /// A further page of ``shared`` is being read.
  public private(set) var isLoadingMoreShared = false
  /// The last failed run or list action.
  public var actionError: CoreError?
  /// A workflow a deep link asked the Workflows page to open.
  public var requestedWorkflowID: String?
  /// The pages of runs below each run read after its first, by run id.
  public internal(set) var moreDescendants: [String: [WorkflowRun]] = [:]
  /// Where the next page of runs below each run starts, once one was read; `nil` after the last.
  public internal(set) var descendantCursors: [String: String?] = [:]
  /// Runs reading a further page of the runs below them.
  public internal(set) var loadingDescendants: Set<String> = []
  /// Runs whose Stop was taken, until their session is seen idle.
  public internal(set) var stoppingRuns: Set<String> = []
  /// Runs with a Stop or Continue in flight.
  public internal(set) var runActions: Set<String> = []
  /// Each session's current run of a workflow, by ``sessionRunKey(workflowID:sessionID:)``.
  public internal(set) var sessionRuns: [String: WorkflowRun] = [:]
  let core: ClientCore
  @ObservationIgnored private var owner: String?
  init(core: ClientCore) { self.core = core }
  func belong(to owner: String) {
    guard owner != self.owner else { return }
    self.owner = owner
    reset()
  }
  func reset() {
    (owned, ownedCursor, shared, sharedCursor) = (.idle, nil, .idle, nil)
    (actionError, requestedWorkflowID) = (nil, nil)
    (moreDescendants, descendantCursors, stoppingRuns, sessionRuns) = ([:], [:], [], [:])
  }
  /// The caller's workflow or one shared with them, from the lists.
  public func listed(_ id: String) -> SavedWorkflow? {
    owned.value?.first { $0.id == id } ?? shared.value?.first { $0.id == id }
  }
  private var ownedSlot: PagedSlot<WorkflowsStore, SavedWorkflow> {
    .init(
      items: \.owned, cursor: \.ownedCursor, loading: \.isLoadingMoreOwned, error: \.actionError)
  }
  private var sharedSlot: PagedSlot<WorkflowsStore, SavedWorkflow> {
    .init(
      items: \.shared, cursor: \.sharedCursor, loading: \.isLoadingMoreShared, error: \.actionError)
  }
  private func loadWorkflows(
    _ slot: PagedSlot<WorkflowsStore, SavedWorkflow>, _ fetch: (Core) async throws -> WorkflowPage
  ) async { await loadPage(slot, items: \.workflows, cursor: \.nextCursor, fetch) }
  private func loadMoreWorkflows(
    _ slot: PagedSlot<WorkflowsStore, SavedWorkflow>,
    _ fetch: (Core, String) async throws -> WorkflowPage
  ) async { await loadMore(slot, id: \.id, items: \.workflows, cursor: \.nextCursor, fetch) }
  /// Reads the first page of the caller's workflows and optionally shared workflows.
  public func loadLists(sharing: Bool) async {
    await loadOwned()
    if sharing { await loadShared() }
  }
  /// Reads the first page of the caller's workflows.
  public func loadOwned() async {
    await loadWorkflows(ownedSlot) { try await $0.workflows(after: nil) }
  }
  /// Reads the next page of the caller's workflows; a failure keeps the rows read.
  public func loadMoreOwned() async {
    await loadMoreWorkflows(ownedSlot) { try await $0.workflows(after: $1) }
  }
  /// Reads the first page of the workflows shared with the caller.
  public func loadShared() async {
    await loadWorkflows(sharedSlot) { try await $0.sharedWorkflows(after: nil) }
  }
  /// Reads the next page of shared workflows; a failure keeps the rows read.
  public func loadMoreShared() async {
    await loadMoreWorkflows(sharedSlot) { try await $0.sharedWorkflows(after: $1) }
  }
  /// The ``sessionRuns`` key of `sessionID`'s run of `workflowID`.
  public static func sessionRunKey(workflowID: String, sessionID: String) -> String {
    "\(workflowID)\n\(sessionID)"
  }
  /// Reads `sessionID`'s current run of `workflowID`.
  public func loadSessionRun(workflowID: String, sessionID: String) async {
    guard let page = try? await core.workflowRuns(id: workflowID, before: nil, sessionId: sessionID)
    else { return }
    sessionRuns[Self.sessionRunKey(workflowID: workflowID, sessionID: sessionID)] = page.runs.first(
      where: \.isCurrent)
    for run in page.runs where stoppingRuns.contains(run.id) && !isWorkflowRunWorking(run: run) {
      stoppingRuns.remove(run.id)
    }
  }
  /// The runs below `run`: its first page and those read since, each once.
  public func descendants(of run: WorkflowRun) -> [WorkflowRun] {
    mergeDescendantRuns(run: run, more: moreDescendants[run.id] ?? [])
  }
  /// Whether more runs below `run` can be read.
  public func hasMoreDescendants(of run: WorkflowRun) -> Bool {
    descendantCursors[run.id].map { $0 != nil } ?? (run.descendantRunsCursor != nil)
  }
  /// Reads the next page of the runs below `run` of `workflowID`; a failure keeps those read.
  public func loadMoreDescendants(of run: WorkflowRun, workflowID: String) async {
    guard let cursor = descendantCursors[run.id] ?? run.descendantRunsCursor else { return }
    await withBusy(\.loadingDescendants, run.id, error: \.actionError) { core in
      let page = try await core.workflowRunDescendants(
        workflowId: run.workflowId.isEmpty ? workflowID : run.workflowId, runId: run.id,
        sessionId: run.sessionId, after: cursor)
      moreDescendants[run.id, default: []].append(contentsOf: page.runs)
      descendantCursors[run.id] = page.nextCursor == cursor ? .some(nil) : .some(page.nextCursor)
    }
  }
  /// Asks a run's main agent to stop the plan and its workers.
  @discardableResult public func stop(_ run: WorkflowRun, planName: String?, workflowID: String?)
    async -> Bool
  {
    let sent = await message(run, stopPlanMessage(planName: planName))
    if sent { stoppingRuns.insert(run.id) }
    return sent
  }
  /// Asks a run's main agent to pick its plan back up; a failure is in ``actionError``.
  @discardableResult public func continuePlan(
    _ run: WorkflowRun, planName: String?, workflowID: String?
  ) async -> Bool {
    stoppingRuns.remove(run.id)
    return await message(run, continuePlanMessage(planName: planName))
  }
  private func message(_ run: WorkflowRun, _ text: String) async -> Bool {
    await withBusy(\.runActions, run.id) { core in
      let res = await coreResult {
        try await core.sendWorkflowRunMessage(
          sessionId: run.sessionId, workflowRunId: run.id, text: text)
      }
      if case .failure(let err) = res { actionError = err }
      return (try? res.get()) != nil
    } ?? false
  }
}
/// One server's settings for the Settings window.
@Observable public final class ServerSettingsStore: CoreBackedStore {
  /// What the server offers and the caller may manage.
  public private(set) var info: CreationLoad<ServerSettingsInfo> = .idle
  /// Accounts (admins only).
  public private(set) var members: CreationLoad<[ServerMemberRecord]> = .idle
  /// Default policies.
  public private(set) var policies: CreationLoad<[DefaultPolicyRecord]> = .idle
  /// The built-in policy handlers a default policy can be added from.
  public private(set) var policyRegistry: CreationLoad<[PolicyRegistryEntry]> = .idle
  /// Server-wide sharing (admins only).
  public private(set) var sharing: CreationLoad<SharingSettingsRecord> = .idle
  /// MCP registry services.
  public private(set) var mcpServices: CreationLoad<[McpServiceRecord]> = .idle
  /// Provider account connections, in the server's order.
  public private(set) var connections: CreationLoad<[ProviderConnectionRecord]> = .idle
  /// Hosts that can import their local sessions.
  public private(set) var importHosts: CreationLoad<[ImportHostRecord]> = .idle
  /// The caller's guidance for automatic session titles.
  public private(set) var titleInstructions: CreationLoad<SessionTitleInstructionsRecord> = .idle
  /// Archived sessions loaded so far, most recently updated first.
  public private(set) var archived: CreationLoad<[SessionSummary]> = .idle
  /// More archived sessions are on the server.
  public private(set) var hasMoreArchived = false
  /// A write is in flight.
  public private(set) var isSaving = false
  /// The last write's failure.
  public private(set) var error: CoreError?
  /// Project choices for the archive filter, scoped to this server and viewer.
  public let archiveProjects: ArchivedProjectsStore
  /// Project whose archive pages are shown. An absent filter shows all accessible archives.
  public private(set) var archivedProject: ProjectSummary?
  private var archivedRequest = UUID()
  private var readingArchivedPage = false
  let core: ClientCore
  private var archivedCursor: String?
  static let archivedPageSize: UInt32 = 50
  init(core: ClientCore) {
    (self.core, archiveProjects) = (core, ArchivedProjectsStore(core: core))
  }
  /// Reads what the server offers and the caller may manage.
  public func loadInfo() async { await fetch(\.info, Core.serverSettingsInfo) }
  /// Reads the caller's title instructions.
  public func loadTitleInstructions() async {
    await fetch(\.titleInstructions, Core.sessionTitleInstructions)
  }
  /// Saves the caller's title instructions; `nil` or blank clears them.
  @discardableResult public func saveTitleInstructions(_ instructions: String?) async -> Bool {
    guard
      let saved = await write({
        try await $0.saveSessionTitleInstructions(instructions: instructions)
      })
    else { return false }
    titleInstructions = .loaded(saved)
    return true
  }
  /// Reads the accounts.
  public func loadMembers() async { await fetch(\.members, Core.serverMembers) }
  /// Reads the default policies.
  public func loadPolicies() async { await fetch(\.policies, Core.defaultPolicies) }
  /// Reads the policy registry, unless it is loaded.
  public func loadPolicyRegistry() async {
    await fetch(\.policyRegistry, .skip, Core.policyRegistry)
  }
  /// Adds a default policy from the registry, then reloads the list.
  @discardableResult public func addPolicy(
    _ entry: PolicyRegistryEntry, name: String, values: [String: String]
  ) async -> Bool {
    await writeAndReload(loadPolicies) {
      _ = try await $0.addDefaultPolicy(entry: entry, name: name, values: values)
    }
  }
  /// Mints a single-use invite link for a new account.
  public func invite(isAdmin: Bool) async -> MemberInvite? {
    await write { try await $0.inviteMember(isAdmin: isAdmin) }
  }
  /// Reads sharing.
  public func loadSharing() async { await fetch(\.sharing, Core.sharingSettings) }
  /// Reads the MCP registry.
  public func loadMCPServices() async { await fetch(\.mcpServices, Core.mcpServices) }
  /// Reads each provider connection the server offers.
  public func loadConnections(_ providers: [String]) async {
    await load(\.connections) { core in
      var rows: [ProviderConnectionRecord] = []
      for provider in providers {
        rows.append(try await core.providerConnection(provider: provider))
      }
      return rows
    }
  }
  /// Reads the hosts that can import.
  public func loadImportHosts() async { await fetch(\.importHosts, Core.importHosts) }
  /// Removes an account, then reloads the list.
  public func removeMember(_ userID: String) async {
    await writeAndReload(loadMembers) { try await $0.removeServerMember(userId: userID) }
  }
  /// Resets an account's password.
  public func resetPassword(_ userID: String) async -> String? {
    await write { try await $0.resetServerMemberPassword(userId: userID) }
  }
  /// Changes the caller's password.
  @discardableResult public func changePassword(current: String, new: String) async -> Bool {
    await write { try await $0.changePassword(current: current, new: new) } != nil
  }
  /// Turns a default policy on or off.
  public func setPolicyEnabled(_ policyID: String, _ enabled: Bool) async {
    guard
      let updated = await write({
        try await $0.setDefaultPolicyEnabled(policyId: policyID, enabled: enabled)
      }), let rows = policies.value
    else { return }
    policies = .loaded(rows.map { $0.id == policyID ? updated : $0 })
  }
  /// Deletes a default policy, then reloads the list.
  public func deletePolicy(_ policyID: String) async {
    await writeAndReload(loadPolicies) { try await $0.deleteDefaultPolicy(policyId: policyID) }
  }
  /// Changes sharing; the server's answer replaces the shown settings.
  public func updateSharing(_ update: SharingUpdateRecord) async {
    if let updated = await write({ try await $0.updateSharing(update: update) }) {
      sharing = .loaded(updated)
    }
  }
  /// Connects an MCP service with a personal token, then reloads the registry.
  @discardableResult public func connectMCPService(_ serviceID: String, token: String) async -> Bool
  {
    await writeAndReload(loadMCPServices) {
      try await $0.connectMcpService(serviceId: serviceID, token: token)
    }
  }
  /// Disconnects the caller's account from an MCP service, then reloads the registry.
  public func disconnectMCPService(_ serviceID: String) async {
    await writeAndReload(loadMCPServices) {
      try await $0.disconnectMcpService(serviceId: serviceID)
    }
  }
  /// Checks an MCP service over the caller's account.
  public func testMCPService(_ serviceID: String) async throws(CoreError) -> [String] {
    try await call { try await $0.testMcpService(serviceId: serviceID) }
  }
  /// Removes the caller's account connection to `provider`, then reloads the connections.
  public func disconnectProvider(_ provider: String) async {
    guard await write({ try await $0.disconnectProvider(provider: provider) }) != nil else {
      return
    }
    await loadConnections(connections.value?.map(\.provider) ?? [provider])
  }
  /// Imports recent local sessions from a host, or one session by its harness id.
  public func importSessions(
    hostID: String, source: String, limit: UInt32, sessionID: String? = nil
  ) async -> ImportResultRecord? {
    await write {
      try await $0.importLocalSessions(
        hostId: hostID, source: source, limit: limit, sessionId: sessionID)
    }
  }
  /// Unarchives sessions one at a time; they leave the list.
  public func unarchive(_ sessionIDs: [String]) async {
    await bulk(sessionIDs, verb: "unarchive") {
      _ = try await $0.editSession(
        sessionId: $1, change: .archived(archived: false, deleteWorktree: false))
    }
  }
  /// Deletes sessions and their history one at a time; they leave the list.
  public func delete(_ sessionIDs: [String]) async {
    await bulk(sessionIDs, verb: "delete") { try await $0.deleteSession(sessionId: $1) }
  }
  private func bulk(
    _ sessionIDs: [String], verb: String, _ body: (ClientCore, String) async throws -> Void
  ) async {
    (isSaving, error) = (true, nil)
    defer { isSaving = false }
    var (done, failures) = (Set<String>(), [CoreError]())
    for id in sessionIDs {
      do {
        try await body(core, id)
        done.insert(id)
      } catch { failures.append(coreError(error)) }
    }
    if !done.isEmpty {
      archiveProjects.invalidate()
      if let rows = archived.value {
        (archivedRequest, readingArchivedPage) = (UUID(), false)
        archived = .loaded(rows.filter { !done.contains($0.id) })
      } else if case .loading = archived {
        await loadArchived()
      }
    }
    if let first = failures.first {
      error =
        failures.count == 1 && sessionIDs.count == 1
        ? first
        : .InvalidState(
          message:
            "Could not \(verb) \(failures.count) of \(sessionIDs.count) sessions: \(first.message)")
    }
  }
  @discardableResult private func write<Value>(_ body: (ClientCore) async throws -> Value) async
    -> Value?
  { await save(busy: \.isSaving, error: \.error, body) }
  @discardableResult private func writeAndReload(
    _ reload: () async -> Void, _ body: (ClientCore) async throws -> Void
  ) async -> Bool {
    guard await write(body) != nil else { return false }
    await reload()
    return true
  }
  /// Reads the first page of the current archive filter.
  public func loadArchived() async { await loadArchived(project: archivedProject) }
  /// Changes the filter and replaces the list with the first server page for this project.
  public func selectArchiveProject(_ project: ProjectSummary?) async {
    if project != archivedProject { await loadArchived(project: project) }
  }
  /// Discovers the options independently from the displayed pages, resetting a vanished selection.
  public func discoverArchivedProjects() async {
    guard await archiveProjects.refresh(), let project = archivedProject,
      archiveProjects.choices.value?.contains(where: { $0.name == project.name }) == false
    else { return }
    await selectArchiveProject(nil)
  }
  func loadArchived(project: ProjectSummary?) async {
    (archivedProject, archivedRequest, readingArchivedPage) = (project, UUID(), false)
    (archived, archivedCursor, hasMoreArchived) = (.loading, nil, false)
    await readArchivedPage(appending: [])
  }
  /// Reads the next page of archived sessions.
  public func loadMoreArchived() async {
    guard !readingArchivedPage, hasMoreArchived, let loaded = archived.value else { return }
    error = nil
    await readArchivedPage(appending: loaded)
  }
  private func readArchivedPage(appending loaded: [SessionSummary]) async {
    let (request, cursor) = (archivedRequest, archivedCursor)
    readingArchivedPage = true
    defer { if request == archivedRequest { readingArchivedPage = false } }
    do {
      let page =
        if let project = archivedProject {
          try await core.archivedSessionsInProject(
            project: project, after: cursor, limit: Self.archivedPageSize)
        } else { try await core.archivedSessions(after: cursor, limit: Self.archivedPageSize) }
      guard request == archivedRequest, !Task.isCancelled else { return }
      archived = .loaded(loaded.appendingUnseen(page.sessions, by: \.id))
      (archivedCursor, hasMoreArchived) = (page.nextCursor, page.nextCursor != nil)
    } catch {
      guard request == archivedRequest, !Task.isCancelled else { return }
      if cursor == nil {
        archived = .failed(coreError(error))
      } else {
        self.error = coreError(error)
      }
    }
  }
}
/// A short-lived index of archived project memberships. The archive pane owns the scanning task.
@Observable public final class ArchivedProjectsStore {
  /// Last successful scan, including legacy label projects.
  public private(set) var choices: CreationLoad<[ProjectSummary]> = .idle
  /// A discovery failure has its own Retry while the archive's sessions remain available.
  public private(set) var error: CoreError?
  /// Changes when a successful write may have removed a project's last archived session.
  public private(set) var revision = 0
  private let core: ClientCore
  private var completed: ContinuousClock.Instant?
  private var scan = UUID()
  init(core: ClientCore) { self.core = core }
  func invalidate() { (completed, scan, revision) = (nil, UUID(), revision + 1) }
  func refresh() async -> Bool {
    if let completed, completed.duration(to: .now) < .seconds(60) { return true }
    let request = UUID()
    (scan, error) = (request, nil)
    do {
      var (ids, labels, cursors) = (Set<String>(), Set<String>(), Set<String>())
      var cursor: String?
      repeat {
        guard scan == request, !Task.isCancelled else { return false }
        let page = try await core.archivedProjectMemberships(after: cursor, limit: 100)
        ids.formUnion(page.ids)
        labels.formUnion(page.labels)
        cursor = page.nextCursor
        if let cursor, !cursors.insert(cursor).inserted {
          throw CoreError.Decode(message: "The archived project list repeated a page.")
        }
      } while cursor != nil
      guard scan == request, !Task.isCancelled else { return false }
      let directory = ids.isEmpty ? [] : try await core.projects()
      guard scan == request, !Task.isCancelled else { return false }
      var projects = directory.filter { $0.id.map(ids.contains) == true }
      labels.subtract(projects.map(\.name))
      projects += labels.map { ProjectSummary(id: nil, name: $0, icon: nil) }
      let sorted = projects.sorted {
        $0.name.localizedStandardCompare($1.name) == .orderedAscending
      }
      (choices, completed) = (.loaded(sorted), .now)
      return true
    } catch {
      if scan == request, !Task.isCancelled { self.error = coreError(error) }
      return false
    }
  }
}
