import Foundation
public import Observation
public import OmnigentCoreFFI

/// One server's settings for the Settings window.
@Observable
public final class ServerSettingsStore {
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
  private let core: ClientCore
  private var archivedCursor: String?

  static let archivedPageSize: UInt32 = 50

  init(core: ClientCore) {
    self.core = core
    archiveProjects = ArchivedProjectsStore(core: core)
  }

  /// Reads what the server offers and the caller may manage.
  public func loadInfo() async {
    await loadSlot(on: self, \.info) { try await core.serverSettingsInfo() }
  }

  /// Reads the caller's title instructions.
  public func loadTitleInstructions() async {
    await loadSlot(on: self, \.titleInstructions) { try await core.sessionTitleInstructions() }
  }

  /// Saves the caller's title instructions; `nil` or blank clears them.
  @discardableResult
  public func saveTitleInstructions(_ instructions: String?) async -> Bool {
    guard
      let saved = await write({
        try await $0.saveSessionTitleInstructions(instructions: instructions)
      })
    else { return false }
    titleInstructions = .loaded(saved)
    return true
  }

  /// Reads the accounts.
  public func loadMembers() async {
    await loadSlot(on: self, \.members) { try await core.serverMembers() }
  }

  /// Reads the default policies.
  public func loadPolicies() async {
    await loadSlot(on: self, \.policies) { try await core.defaultPolicies() }
  }

  /// Reads the policy registry, unless it is loaded.
  public func loadPolicyRegistry() async {
    await loadSlot(on: self, \.policyRegistry, options: .skipIfLoaded) {
      try await core.policyRegistry()
    }
  }

  /// Adds a default policy from the registry, then reloads the list.
  @discardableResult
  public func addPolicy(_ entry: PolicyRegistryEntry, name: String, values: [String: String])
    async -> Bool
  {
    await writeAndReload(loadPolicies) {
      _ = try await $0.addDefaultPolicy(entry: entry, name: name, values: values)
    }
  }

  /// Mints a single-use invite link for a new account.
  public func invite(isAdmin: Bool) async -> MemberInvite? {
    await write { try await $0.inviteMember(isAdmin: isAdmin) }
  }

  /// Reads sharing.
  public func loadSharing() async {
    await loadSlot(on: self, \.sharing) { try await core.sharingSettings() }
  }

  /// Reads the MCP registry.
  public func loadMCPServices() async {
    await loadSlot(on: self, \.mcpServices) { try await core.mcpServices() }
  }

  /// Reads each provider connection the server offers.
  public func loadConnections(_ providers: [String]) async {
    await loadSlot(on: self, \.connections) {
      var rows: [ProviderConnectionRecord] = []
      for provider in providers {
        rows.append(try await core.providerConnection(provider: provider))
      }
      return rows
    }
  }

  /// Reads the hosts that can import.
  public func loadImportHosts() async {
    await loadSlot(on: self, \.importHosts) { try await core.importHosts() }
  }

  /// Removes an account, then reloads the list.
  public func removeMember(_ userID: String) async {
    await writeAndReload(loadMembers) { try await $0.removeServerMember(userId: userID) }
  }

  /// Resets an account's password.
  public func resetPassword(_ userID: String) async -> String? {
    await write { try await $0.resetServerMemberPassword(userId: userID) }
  }

  /// Changes the caller's password.
  @discardableResult
  public func changePassword(current: String, new: String) async -> Bool {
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
  @discardableResult
  public func connectMCPService(_ serviceID: String, token: String) async -> Bool {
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
    try await mapCoreError { try await core.testMcpService(serviceId: serviceID) }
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
    await bulk(sessionIDs, verb: "unarchive") { core, id in
      _ = try await core.editSession(
        sessionId: id, change: .archived(archived: false, deleteWorktree: false))
    }
  }

  /// Deletes sessions and their history one at a time; they leave the list.
  public func delete(_ sessionIDs: [String]) async {
    await bulk(sessionIDs, verb: "delete") { core, id in
      try await core.deleteSession(sessionId: id)
    }
  }

  private func bulk(
    _ sessionIDs: [String], verb: String,
    _ operation: (ClientCore, String) async throws -> Void
  ) async {
    isSaving = true
    error = nil
    var done: Set<String> = []
    var failures: [CoreError] = []
    for id in sessionIDs {
      do {
        try await operation(core, id)
        done.insert(id)
      } catch {
        failures.append(coreError(error))
      }
    }
    if !done.isEmpty {
      archiveProjects.invalidate()
      if let rows = archived.value {
        archivedRequest = UUID()
        readingArchivedPage = false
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
    isSaving = false
  }

  @discardableResult
  private func write<Value>(_ operation: (ClientCore) async throws -> Value) async -> Value? {
    await performSaving(on: self, busy: \.isSaving, error: \.error) { try await operation(core) }
  }

  @discardableResult
  private func writeAndReload(
    _ reload: () async -> Void, _ operation: (ClientCore) async throws -> Void
  ) async -> Bool {
    guard await write(operation) != nil else { return false }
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
    archivedProject = project
    archivedRequest = UUID()
    readingArchivedPage = false
    archived = .loading
    archivedCursor = nil
    hasMoreArchived = false
    await readArchivedPage(appending: [])
  }

  /// Reads the next page of archived sessions.
  public func loadMoreArchived() async {
    guard !readingArchivedPage, hasMoreArchived, let loaded = archived.value else { return }
    error = nil
    await readArchivedPage(appending: loaded)
  }

  private func readArchivedPage(appending loaded: [SessionSummary]) async {
    let request = archivedRequest
    let cursor = archivedCursor
    readingArchivedPage = true
    defer { if request == archivedRequest { readingArchivedPage = false } }
    do {
      let page =
        if let project = archivedProject {
          try await core.archivedSessionsInProject(
            project: project, after: cursor, limit: Self.archivedPageSize)
        } else {
          try await core.archivedSessions(after: cursor, limit: Self.archivedPageSize)
        }
      guard request == archivedRequest, !Task.isCancelled else { return }
      archived = .loaded(loaded.appendingUnseen(page.sessions, by: \.id))
      archivedCursor = page.nextCursor
      hasMoreArchived = page.nextCursor != nil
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

// MARK: - ArchivedProjectsStore

/// A short-lived index of archived project memberships. The archive pane owns the scanning task.
@Observable
public final class ArchivedProjectsStore {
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

  func invalidate() {
    completed = nil
    scan = UUID()
    revision += 1
  }

  func refresh() async -> Bool {
    if let completed, completed.duration(to: .now) < .seconds(60) { return true }
    let request = UUID()
    scan = request
    error = nil
    do {
      var ids = Set<String>()
      var labels = Set<String>()
      var cursors = Set<String>()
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
      choices = .loaded(
        projects.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending })
      completed = .now
      return true
    } catch {
      if scan == request, !Task.isCancelled { self.error = coreError(error) }
      return false
    }
  }
}
