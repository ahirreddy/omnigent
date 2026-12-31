public import Foundation
public import Observation
public import OmnigentCoreFFI

/// Custom agent bundle imports on one server.
@Observable public final class CustomAgentsStore: CoreBackedStore {
  /// A write is in flight.
  public private(set) var isSaving = false
  /// The last write's failure.
  public private(set) var error: CoreError?
  let core: ClientCore
  init(core: ClientCore) { self.core = core }
  /// Installs a `.tar.gz` bundle the user picked.
  public func importBundle(_ data: Data, filename: String) async -> ManagedAgent? {
    await write { try await $0.installAgentBundle(bundle: data, filename: filename) }
  }
  /// Records a bundle the app could not read before installing it.
  public func recordImportFailure(_ message: String) { error = .InvalidState(message: message) }
  /// Clears the last failure.
  public func dismissMessages() { error = nil }
  private func write<Value>(_ body: (ClientCore) async throws -> Value) async -> Value? {
    await save(busy: \.isSaving, error: \.error, reject: true, body)
  }
}
/// The review of what a newly connected host carries over.
@MainActor @Observable public final class ImportReviewStore {
  /// Where the review stands.
  public enum Phase: Equatable {
    case connecting, checking
    case loaded(ImportReview)
    case failed(String)
  }
  /// Where the review stands.
  public private(set) var phase = Phase.connecting
  /// The host.
  public let hostID: String
  private let core: ClientCore
  private let retryDelay: Duration
  init(core: ClientCore, hostID: String, retryDelay: Duration = .seconds(2)) {
    (self.core, self.hostID, self.retryDelay) = (core, hostID, retryDelay)
  }
  /// Reads the review.
  public func load() async {
    while !Task.isCancelled {
      if case .loaded = phase { return }
      do {
        let review = try await core.importReview(hostId: hostID)
        if review.online {
          phase = .loaded(review)
          return
        }
        phase = .connecting
      } catch {
        let err = coreError(error)
        guard case .HttpStatus(409, _) = err else {
          phase = .failed(err.message)
          return
        }
        phase = .checking
      }
      guard await sleepIfNotCancelled(for: retryDelay) else { return }
    }
  }
}
/// One project's Project settings sheet.
@Observable public final class ProjectSettingsStore: CoreBackedStore {
  /// The project; a label-only one gains an id when saved.
  public private(set) var project: ProjectSummary
  /// The stored defaults.
  public private(set) var settings: CreationLoad<ProjectSettings> = .idle
  /// Hosts and agents.
  public private(set) var catalog: CreationLoad<CreationCatalog> = .idle
  /// The chosen agent's models on the chosen (or first online) host.
  public private(set) var models: CreationLoad<[ModelChoice]> = .idle
  /// Saving now.
  public private(set) var isSaving = false
  /// Why the last save failed.
  public private(set) var saveError: CoreError?
  let core: ClientCore
  private var loadGeneration = 0
  private var modelsGeneration = 0
  init(core: ClientCore, project: ProjectSummary) { (self.core, self.project) = (core, project) }
  /// Loads the stored defaults and the catalog in parallel.
  public func load() async {
    let gen = bump(\.loadGeneration)
    (settings, catalog) = (.loading, .loading)
    let core = self.core
    let project = self.project
    let settingsTask = Task { await Load.fetch { try await core.projectSettings(project: project) } }
    let catalogTask = Task { await Load.fetch { try await core.creationCatalog() } }
    let (loadedSettings, loadedCatalog) = (await settingsTask.value, await catalogTask.value)
    guard gen == loadGeneration else { return }
    (settings, catalog) = (loadedSettings, loadedCatalog)
  }
  /// Loads `agentID`'s models on `hostID`; a newer request supersedes an older one.
  public func loadModels(agentID: String?, hostID: String?) async {
    guard let agentID, let hostID else {
      (modelsGeneration, models) = (modelsGeneration + 1, .idle)
      return
    }
    await load(\.models, gen: \.modelsGeneration) {
      try await $0.creationModels(agentId: agentID, hostId: hostID)
    }
  }
  /// Saves `settings`, keeping any other stored keys.
  public func save(_ settings: ProjectSettings, alwaysUseWorktree: Bool) async -> Bool {
    guard case .loaded = self.settings,
      let saved = await save(
        busy: \.isSaving, error: \.saveError, reject: true,
        {
          try await $0.saveProjectSettings(
            project: project, settings: settings, alwaysUseWorktree: alwaysUseWorktree)
        })
    else { return false }
    project = saved
    return true
  }
}
/// What a new sandbox can launch with on one server.
@Observable public final class SandboxStore: CoreBackedStore {
  /// Profiles by provider.
  public private(set) var profiles: [String: CreationLoad<SandboxProfilePage>] = [:]
  /// The caller's GitHub repositories.
  public private(set) var githubRepos: CreationLoad<GithubRepoList> = .idle
  /// Branches by `owner/name`.
  public private(set) var branches: [String: CreationLoad<[String]>] = [:]
  /// A fork's starting repositories and profile, by source session.
  public private(set) var forkDefaults: [String: CreationLoad<ForkSandboxDefaults>] = [:]
  /// Profiles looked up by id, by ``profileKey``.
  public private(set) var profileChecks: [String: CreationLoad<SandboxProfile?>] = [:]
  let core: ClientCore
  @ObservationIgnored private var profileTasks: [String: Task<Load<SandboxProfilePage>, Never>] = [:]
  @ObservationIgnored private var profileCheckTasks: [String: Task<Load<SandboxProfile?>, Never>] =
    [:]
  @ObservationIgnored private var githubReposTask: Task<Load<GithubRepoList>, Never>?
  @ObservationIgnored private var branchTasks: [String: Task<Load<[String]>, Never>] = [:]
  @ObservationIgnored private var forkDefaultsTasks:
    [String: Task<Load<ForkSandboxDefaults>, Never>] = [:]
  @ObservationIgnored private var profileGenerations: [String: Int] = [:]
  @ObservationIgnored private var checkGenerations: [String: Int] = [:]
  init(core: ClientCore) { self.core = core }
  /// Loads `provider`'s profiles once (again after a failure), coalescing concurrent callers.
  public func loadProfiles(_ provider: String) async {
    if profiles[provider]?.isLoaded == true { return }
    if let running = profileTasks[provider] {
      _ = await running.value
      return
    }
    let gen = (profileGenerations[provider] ?? 0) + 1
    profileGenerations[provider] = gen
    profiles[provider] = .loading
    let core = self.core
    let task = Task {
      await Load.fetch {
        try await core.sandboxProfiles(provider: provider, search: "", profileId: nil)
      }
    }
    profileTasks[provider] = task
    let result = await task.value
    if profileTasks[provider] == task { profileTasks[provider] = nil }
    if profileGenerations[provider] == gen, profiles[provider] != result {
      profiles[provider] = result
    }
  }
  /// The key of a profile looked up by id.
  public static func profileKey(provider: String, id: String) -> String { "\(provider)\n\(id)" }
  /// Looks `id` up by id, for its current revision.
  public func checkProfile(_ provider: String, id: String, force: Bool = false) async {
    let key = Self.profileKey(provider: provider, id: id)
    if !force {
      if profileChecks[key]?.isLoaded == true { return }
      if let running = profileCheckTasks[key] {
        _ = await running.value
        return
      }
    }
    let gen = (checkGenerations[key] ?? 0) + 1
    checkGenerations[key] = gen
    profileChecks[key] = .loading
    let core = self.core
    let task = Task {
      await Load.fetch {
        try await core.sandboxProfiles(provider: provider, search: "", profileId: id).profiles
          .first { $0.id == id }
      }
    }
    profileCheckTasks[key] = task
    let result = await task.value
    if profileCheckTasks[key] == task { profileCheckTasks[key] = nil }
    if checkGenerations[key] == gen, profileChecks[key] != result {
      profileChecks[key] = result
    }
  }
  /// Reads `provider`'s profiles again, and each one looked up in parallel, after the server refused a launch.
  public func reloadProfiles(_ provider: String) async {
    let gen = (profileGenerations[provider] ?? 0) + 1
    profileGenerations[provider] = gen
    profiles[provider] = .loading
    let core = self.core
    let listTask = Task {
      await Load.fetch {
        try await core.sandboxProfiles(provider: provider, search: "", profileId: nil)
      }
    }
    profileTasks[provider] = listTask
    let prefix = Self.profileKey(provider: provider, id: "")
    let checkIDs = profileChecks.keys.compactMap {
      $0.hasPrefix(prefix) ? String($0.dropFirst(prefix.count)) : nil
    }
    let checkTasks = checkIDs.map { id in
      Task { @MainActor in await self.checkProfile(provider, id: id, force: true) }
    }
    let result = await listTask.value
    if profileTasks[provider] == listTask { profileTasks[provider] = nil }
    if profileGenerations[provider] == gen, profiles[provider] != result {
      profiles[provider] = result
    }
    for task in checkTasks { await task.value }
  }
  /// `provider`'s profiles matching `text`, for the picker's search field.
  public func searchProfiles(_ provider: String, text: String) async -> Result<
    SandboxProfilePage, CoreError
  > {
    await tryCore { try await $0.sandboxProfiles(provider: provider, search: text, profileId: nil) }
  }
  /// Loads the caller's GitHub repositories once (again after a failure), coalescing concurrent callers.
  public func loadGithubRepos() async {
    if githubRepos.isLoaded { return }
    if let running = githubReposTask {
      _ = await running.value
      return
    }
    githubRepos = .loading
    let core = self.core
    let task = Task { await Load.fetch { try await core.githubRepos() } }
    githubReposTask = task
    let result = await task.value
    if githubReposTask == task { githubReposTask = nil }
    if githubRepos != result { githubRepos = result }
  }
  /// Loads the branches of `fullName` (`owner/name`) once, coalescing concurrent callers.
  public func loadBranches(_ fullName: String) async {
    if branches[fullName]?.isLoaded == true { return }
    if let running = branchTasks[fullName] {
      _ = await running.value
      return
    }
    branches[fullName] = .loading
    let core = self.core
    let task = Task { await Load.fetch { try await core.githubBranches(fullName: fullName) } }
    branchTasks[fullName] = task
    let result = await task.value
    if branchTasks[fullName] == task { branchTasks[fullName] = nil }
    if branches[fullName] != result { branches[fullName] = result }
  }
  /// Loads what a fork of `sourceID` onto a new sandbox starts from, coalescing concurrent callers.
  public func loadForkDefaults(_ sourceID: String) async {
    if forkDefaults[sourceID]?.isLoaded == true { return }
    if let running = forkDefaultsTasks[sourceID] {
      _ = await running.value
      return
    }
    forkDefaults[sourceID] = .loading
    let core = self.core
    let task = Task {
      await Load.fetch { try await core.forkSandboxDefaults(sourceId: sourceID) }
    }
    forkDefaultsTasks[sourceID] = task
    let result = await task.value
    if forkDefaultsTasks[sourceID] == task { forkDefaultsTasks[sourceID] = nil }
    if forkDefaults[sourceID] != result { forkDefaults[sourceID] = result }
  }
}
/// One session's sharing: its grants, and granting, changing and revoking access through the core.
@Observable public final class ShareStore: CoreBackedStore {
  /// The session.
  public let sessionID: String
  /// The grants, the owner's included.
  public private(set) var grants: CreationLoad<[SessionGrant]> = .idle
  /// The automation whose runs replace the grants with its own list, when one does.
  public private(set) var managedBy: ManagingAutomation?
  /// Whether read access includes the session's files, and its folder; `nil` until read.
  public private(set) var workspaceFiles: WorkspaceSharing?
  /// Why ``workspaceFiles`` could not be read.
  public private(set) var workspaceFilesError: CoreError?
  /// A change is in flight.
  public private(set) var isSaving = false
  /// The last change's failure.
  public private(set) var error: CoreError?
  /// What the server lets sessions be shared with: public links and read-only modes.
  public var policy: ServerPages?
  /// The session's working directory, which a restricted server may refuse to share.
  public var workspace: String?
  let core: ClientCore
  init(core: ClientCore, sessionID: String) { (self.core, self.sessionID) = (core, sessionID) }
  /// Anyone with the link can read.
  public var isPublic: Bool { publicLevel != nil }
  /// What anyone with the link may do: 1 read, 2 edit; `nil` when the link opens nothing.
  public var publicLevel: UInt8? { grants.value?.first { $0.userId == publicGrantee() }?.level }
  /// Reads the grants, the automation that keeps them.
  public func load() async {
    await load(\.grants) {
      let perms = try await $0.sessionPermissions(sessionId: sessionID)
      managedBy = perms.managedBy
      return perms.grants
    }
    await run(error: \.workspaceFilesError) {
      workspaceFiles = try await $0.workspaceSharing(sessionId: sessionID)
    }
  }
  /// Lets people with read access browse the session's files, or stops it.
  public func setWorkspaceFiles(_ enabled: Bool) async {
    await change {
      workspaceFiles = try await $0.setWorkspaceSharing(sessionId: sessionID, enabled: enabled)
    }
  }
  /// Grants `userID` `level` (1 read, 2 edit, 3 manage), or changes it, then reloads.
  public func grant(_ userID: String, level: UInt8) async {
    await change {
      _ = try await $0.grantSessionAccess(sessionId: sessionID, userId: userID, level: level)
    }
  }
  /// Removes `userID`'s access, then reloads.
  public func revoke(_ userID: String) async {
    await change { try await $0.revokeSessionAccess(sessionId: sessionID, userId: userID) }
  }
  /// Lets anyone with the link read (1) or edit (2) the session, or stops it (`nil`).
  public func setPublicLevel(_ level: UInt8?) async {
    if let level {
      await grant(publicGrantee(), level: level)
    } else {
      await revoke(publicGrantee())
    }
  }
  private func change(_ write: (ClientCore) async throws -> Void) async {
    await save(busy: \.isSaving, error: \.error) {
      try await write($0)
      await load()
    }
  }
}
/// The server's installed extensions (the web's `ExtensionProvider`).
@Observable public final class ExtensionsStore {
  /// The enabled extensions; empty until read, or when the read failed.
  public private(set) var extensions: [Extension] = []
  /// The first read for this server and account is in flight, so a page link can't be resolved yet.
  public private(set) var isLoading = false
  /// Why the last read failed, until one succeeds.
  public private(set) var loadError: CoreError?
  private let core: ClientCore
  @ObservationIgnored private var owner: String?
  @ObservationIgnored private var generation = 0
  init(core: ClientCore) { self.core = core }
  /// The sidebar entries, by order then id, each with the page it opens.
  public var navigationEntries: [ExtensionNavigationEntry] {
    extensionNavigationEntries(extensions: extensions)
  }
  /// Extension `extensionID`'s page at `route`.
  public func page(extensionID: String, route: String) -> (Extension, ExtensionPage)? {
    guard let ext = extensions.first(where: { $0.id == extensionID }),
      let page = ext.pages.first(where: { $0.route == route })
    else { return nil }
    return (ext, page)
  }
  func belong(to owner: String) {
    guard owner != self.owner else { return }
    (self.owner, generation, extensions, loadError, isLoading) = (
      owner, generation + 1, [], nil, true
    )
  }
  /// Reads the catalog; the extensions last read stay until it answers.
  @discardableResult public func reload() async -> [Extension] {
    let gen = generation
    if extensions.isEmpty { isLoading = true }
    defer { if gen == generation { isLoading = false } }
    do {
      let read = try await core.extensions()
      if gen == generation { (extensions, loadError) = (read, nil) }
    } catch { if gen == generation { loadError = coreError(error) } }
    return extensions
  }
}
/// The new-session composer's `/` skills and `@` mentions before a session exists.
@Observable public final class LaunchCompletionsStore {
  /// Where skills and files are read from.
  public struct Target: Hashable, Sendable {
    /// The host.
    public var hostID: String
    /// The harness the session will run, which decides the skills and the `$` prefix.
    public var harness: String?
    /// The agent, for its bundled skills.
    public var agentID: String?
    /// The absolute folder the session works in.
    public var folder: String
    /// Creates a target.
    public init(hostID: String, harness: String?, agentID: String?, folder: String) {
      (self.hostID, self.harness, self.agentID, self.folder) = (hostID, harness, agentID, folder)
    }
  }
  /// Skills for the `/` menu.
  public private(set) var skills: [SlashCommand] = []
  /// Why the `/` menu has no or partial skills; `nil` when complete.
  public private(set) var skillsNote: String?
  /// Folder paths for the `@` menu, relative to the target's folder; folders end in `/`.
  public internal(set) var mentionCandidates: [String] = []
  /// Paths tagged with `@`, shown as chips.
  public internal(set) var mentions: [String] = []
  @ObservationIgnored let mentionHistory = DraftMentionHistory()
  /// Why the `@` menu has no results.
  public internal(set) var mentionProblem: String?
  private struct EntriesKey: Hashable {
    let hostID: String
    let path: String
  }
  private let core: ClientCore
  @ObservationIgnored private var skillsTarget: Target?
  @ObservationIgnored private var skillsGeneration = 0
  @ObservationIgnored private var skillsCache: [Target: SkillCatalog] = [:]
  @ObservationIgnored private var slashOptionsTask: Task<Bool?, Never>?
  @ObservationIgnored private var hostEntriesCache: [EntriesKey: [HostEntry]] = [:]
  @ObservationIgnored private var mentionTarget: Target?
  @ObservationIgnored var mentionQuery: String?
  @ObservationIgnored var mentionTask: Task<Void, Never>?
  @ObservationIgnored private var offersWorkflows = false
  @ObservationIgnored private var readWorkflows = false
  init(core: ClientCore) { self.core = core }
  private func loadOffersWorkflows() async -> Bool {
    if readWorkflows { return offersWorkflows }
    if let running = slashOptionsTask {
      return await running.value ?? offersWorkflows
    }
    let core = self.core
    let task = Task<Bool?, Never> { (try? await core.slashOptions())?.workflows }
    slashOptionsTask = task
    let value = await task.value
    if slashOptionsTask == task { slashOptionsTask = nil }
    if let value {
      offersWorkflows = value
      readWorkflows = true
      return value
    }
    return offersWorkflows
  }
  /// Reads the skills for `target`, or says why there are none (`unavailable`, in the web's words).
  public func loadSkills(_ target: Target?, unavailable: String?) async {
    guard let target, unavailable == nil else {
      skillsGeneration += 1
      skillsTarget = nil
      setIfChanged(self, \.skills, [])
      setIfChanged(self, \.skillsNote, unavailable)
      return
    }
    if target == skillsTarget, readWorkflows { return }
    skillsTarget = target
    skillsGeneration += 1
    let gen = skillsGeneration
    if let cached = skillsCache[target], readWorkflows {
      applySkills(cached, target: target, offersWorkflows: offersWorkflows)
      return
    }
    let core = self.core
    let cachedCatalog = skillsCache[target]
    let workflowsTask = Task { @MainActor in await self.loadOffersWorkflows() }
    let catalogTask = Task<SkillCatalog, any Error> {
      if let cachedCatalog { return cachedCatalog }
      return try await core.hostSkills(
        hostId: target.hostID, harness: target.harness ?? "", path: target.folder,
        agentId: target.agentID)
    }
    do {
      let catalog = try await catalogTask.value
      let workflows = await workflowsTask.value
      guard gen == skillsGeneration, skillsTarget == target else { return }
      if skillsCache.count >= 32 { skillsCache.removeAll(keepingCapacity: true) }
      skillsCache[target] = catalog
      applySkills(catalog, target: target, offersWorkflows: workflows)
    } catch is CancellationError {
      if gen == skillsGeneration, skillsTarget == target { skillsTarget = nil }
    } catch {
      if gen == skillsGeneration, skillsTarget == target {
        skillsTarget = nil
        setIfChanged(self, \.skills, [])
        setIfChanged(self, \.skillsNote, String.skillsUnavailable(error))
      }
    }
  }
  private func applySkills(_ catalog: SkillCatalog, target: Target, offersWorkflows: Bool) {
    let shown = catalog.skills.filter {
      offersWorkflows || !OmnigentCoreFFI.isWorkflowSkill(name: $0.name)
    }
    setIfChanged(
      self, \.skills, OmnigentCoreFFI.skillCommands(harness: target.harness, skills: shown))
    setIfChanged(self, \.skillsNote, String.skillsWarning(catalog.warnings))
  }
  /// Lists the target's folder for the `@` mention being typed at the end of `draft`.
  public func draftChanged(_ draft: String, target: Target?) {
    if target != mentionTarget {
      mentionTarget = target
      mentionTask?.cancel()
      mentionTask = nil
      mentionQuery = nil
      if !mentionCandidates.isEmpty { mentionCandidates = [] }
      if mentionProblem != nil { mentionProblem = nil }
    }
    let query = target == nil ? nil : ComposerStore.mentionQuery(in: draft)
    updateMentionSearch(query: query, errorPrefix: "Could not list the folder") { query in
      guard let target else { return [] }
      let root =
        target.folder == "/"
        ? "/"
        : (target.folder.hasSuffix("/") ? String(target.folder.dropLast()) : target.folder)
      let folder = query.lastIndex(of: "/").map { String(query[..<$0]) } ?? ""
      let dirPath = folder.isEmpty ? root : (root == "/" ? "/\(folder)" : "\(root)/\(folder)")
      let cacheKey = EntriesKey(hostID: target.hostID, path: dirPath)
      let entries: [HostEntry]
      if let cached = self.hostEntriesCache[cacheKey] {
        entries = cached
      } else {
        entries = try await self.core.hostEntries(hostId: target.hostID, path: dirPath)
        if self.hostEntriesCache.count >= 64 { self.hostEntriesCache.removeAll(keepingCapacity: true) }
        self.hostEntriesCache[cacheKey] = entries
      }
      return ComposerStore.mentionRows(
        query: query,
        listing: entries.map {
          MentionEntry(
            path: Self.relative($0.path, to: root), name: $0.name, isDirectory: $0.isDirectory)
        })
    }
  }
  static func relative(_ path: String, to root: String) -> String {
    let prefix = root == "/" ? "/" : root + "/"
    return path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : path
  }
  /// Tags `path` (a file, or a folder ending in `/`) to go with the first message.
  public func addMention(_ path: String) { addUniqueMention(path) }
  /// Untags `path`.
  public func removeMention(_ path: String, undoManager: UndoManager? = nil) {
    mentionHistory.remove(path, from: self, using: undoManager)
  }
  /// Clears the tags after the session started.
  public func clearMentions() {
    mentionHistory.reset()
    setIfChanged(self, \.mentions, [])
  }
  /// `text` with the tagged paths' marker lines ahead of it, worded for `harness`.
  public func message(_ text: String, harness: String?) -> String {
    mentions.isEmpty
      ? text : OmnigentCoreFFI.mentionPreamble(harness: harness, paths: mentions) + text
  }
}
/// A started session's `/mcp` panel.
@Observable public final class McpPanelStore {
  struct Session: Equatable {
    var agentID, harness, hostID, parentID: String?
    var hostOnline = false
    init(_ settings: SessionSettings? = nil) {
      (agentID, harness, hostID, parentID) = (
        settings?.agentId, settings?.harness, settings?.hostId, settings?.parentId
      )
      hostOnline = settings?.hostOnline == true
    }
  }
  /// A reconnect that did not leave its server connected.
  public struct ReconnectFailure: Hashable, Sendable {
    /// The harness's name for the server.
    public let name: String
    /// Why.
    public let message: String
    /// A failure.
    public init(name: String, message: String) { (self.name, self.message) = (name, message) }
  }
  /// The panel, once read.
  public private(set) var panel: McpPanel?
  /// The harness's name of the server reconnecting now.
  public private(set) var reconnecting: String?
  /// The latest reconnect that failed, until the panel closes.
  public private(set) var reconnectFailure: ReconnectFailure?
  /// Changes when a different session binding needs its own inventory.
  public private(set) var scopeID = UUID()
  /// A sign-in page that the system browser could not open.
  public private(set) var signInFailed = false
  private var details = Session()
  @ObservationIgnored private var latestRead: UUID?
  private let sessionID: String
  private let core: ClientCore
  init(sessionID: String, core: ClientCore) { (self.sessionID, self.core) = (sessionID, core) }
  func updateSession(_ session: Session) {
    guard session != details else { return }
    (details, scopeID, panel, reconnectFailure, reconnecting, signInFailed) = (
      session, UUID(), nil, nil, nil, false
    )
  }
  /// Opens a host or registry sign-in page and keeps a failure on its originating panel.
  public func signIn(open: @MainActor () async -> Bool) async {
    let scope = scopeID
    signInFailed = false
    let opened = await open()
    if scope == scopeID { signInFailed = !opened }
  }
  /// Reads the panel, then again after each delay the core asks for.
  public func watch() async {
    (reconnectFailure, signInFailed) = (nil, false)
    let scope = scopeID
    while scope == scopeID, !Task.isCancelled {
      guard let delay = await load() else { return }
      await sleepUnlessCancelled(for: .milliseconds(delay))
    }
  }
  /// Reconnects the live server `name`, then reads the panel again.
  public func reconnect(_ name: String) async {
    guard reconnecting == nil else { return }
    let scope = scopeID
    (reconnecting, reconnectFailure) = (name, nil)
    do {
      if let refusal = try await core.reconnectLiveMcpServer(sessionId: sessionID, name: name),
        scope == scopeID
      {
        reconnectFailure = ReconnectFailure(name: name, message: refusal)
      }
    } catch {
      guard scope == scopeID else { return }
      let msg = coreError(error).message
      reconnectFailure = ReconnectFailure(
        name: name, message: msg.isEmpty ? "Couldn\u{2019}t reconnect. Try again." : msg)
    }
    guard scope == scopeID else { return }
    await load()
    if scope == scopeID { reconnecting = nil }
  }
  @discardableResult func load() async -> UInt32? {
    let (scope, read) = (scopeID, UUID())
    latestRead = read
    let result: McpPanel
    do {
      result = try await core.sessionMcpPanel(
        sessionId: sessionID, agentId: details.agentID, harness: details.harness,
        hostId: details.hostID)
    } catch { result = McpPanel(rows: [], status: coreError(error).message, pollAfterMs: nil) }
    guard scope == scopeID, latestRead == read, !Task.isCancelled else { return nil }
    panel = result
    return result.pollAfterMs
  }
}
/// Runs one agent browser action.
public protocol BrowserActionPerforming: AnyObject {
  func perform(_ request: BrowserActionRequest) async throws -> Data
}
extension BrowserActionRequest {
  /// The raw event object `{"type": "browser.action_request", "action_id", "action", "args"}`.
  public func eventJSON() throws -> Data {
    let args = try JSONSerialization.jsonObject(with: Data(argsJson.utf8))
    let event: [String: Any] = [
      "type": "browser.action_request", "action_id": actionId, "action": action, "args": args,
    ]
    return try JSONSerialization.data(withJSONObject: event, options: [.sortedKeys])
  }
}
private struct FailureResult: Encodable {
  var ok = false
  let error: String
}
/// Executes the server's `browser.action_request` events.
@Observable public final class BrowserActionStore {
  /// Runs claimed actions.
  @ObservationIgnored public var performer: (any BrowserActionPerforming)?
  /// Answers the agent DevTools proxy's directory requests (`devtools.<op>`) about this browser.
  @ObservationIgnored public var devToolsPerformer: (any BrowserActionPerforming)?
  /// The action prefix of a DevTools directory request.
  public static let devToolsActionPrefix = "devtools."
  /// Reads the desktop's switch before an action, including one queued before a preference change.
  @ObservationIgnored public var advancedToolsEnabled: (@MainActor () -> Bool)?
  private let core: ClientCore
  init(core: ClientCore) { self.core = core }
  /// Handles one request: claim, perform, post. Returns when it is finished.
  public func handle(_ request: BrowserActionRequest) async {
    let (session, actionID, isDevTools) = (
      request.sessionId, request.actionId, request.action.hasPrefix(Self.devToolsActionPrefix)
    )
    guard let performer = isDevTools ? devToolsPerformer : self.performer else { return }
    do {
      guard
        case .claimed(let token) = try await core.claimBrowserAction(
          sessionId: session, actionId: actionID)
      else { return }
      let resultJSON: String
      if !isDevTools, let advancedToolsEnabled,
        let refusal = try await core.browserRelayRefusal(
          sessionId: session, action: request.action, argsJson: request.argsJson,
          advancedEnabled: advancedToolsEnabled())
      {
        resultJSON = try Self.failureJSON(FailureResult(error: refusal)).get()
      } else {
        let output: Data
        do { output = try await performer.perform(request) } catch {
          output = Data(
            try Self.failureJSON(
              FailureResult(error: "The browser could not run \(request.action): \(error)")
            ).get().utf8)
        }
        guard let decoded = String(bytes: output, encoding: .utf8)
        else { throw CoreError.Decode(message: "The browser action result is not UTF-8 JSON.") }
        resultJSON = decoded
      }
      _ = try await core.postBrowserActionResult(
        sessionId: session, actionId: actionID, claimToken: token, resultJson: resultJSON)
    } catch {}
  }
  static func failureJSON(_ failure: some Encodable) -> Result<String, CoreError> {
    do {
      // swiftlint:disable:next optional_data_string_conversion
      return .success(String(decoding: try JSONEncoder().encode(failure), as: UTF8.self))
    } catch {
      return .failure(
        .InvalidState(message: "Could not encode the browser action failure: \(error)"))
    }
  }
}
extension ConnectionStore {
  /// Custom agents for this server: a new store each time a sheet or Settings opens.
  public func customAgents() -> CustomAgentsStore? { core.map(CustomAgentsStore.init) }
  /// The import review of `hostID`, a new store each time it shows.
  public func importReview(hostID: String) -> ImportReviewStore? {
    core.map { ImportReviewStore(core: $0, hostID: hostID) }
  }
  /// A store for `project`'s Project settings sheet.
  public func projectSettings(_ project: ProjectSummary) -> ProjectSettingsStore? {
    core.map { ProjectSettingsStore(core: $0, project: project) }
  }
  /// The shared sandbox store for this server, reset when switching accounts.
  public func sandboxes() -> SandboxStore? {
    if let sharedSandboxStore { return sharedSandboxStore }
    guard let core else { return nil }
    let store = SandboxStore(core: core)
    sharedSandboxStore = store
    return store
  }
  /// The new-session composer's skills and mentions; `nil` without a core.
  public func launchCompletions() -> LaunchCompletionsStore? {
    core.map(LaunchCompletionsStore.init)
  }
}
