public import Foundation
public import Observation
public import OmnigentCoreFFI

/// Custom agents on one server.
@Observable public final class CustomAgentsStore: CoreBackedStore {
  /// The server's agents.
  public private(set) var serverAgents: CreationLoad<[ManagedAgent]> = .idle
  /// The caller's own agents.
  public private(set) var myAgents: CreationLoad<[ManagedAgent]> = .idle
  /// The configuration being edited.
  public private(set) var config: CreationLoad<AgentConfig> = .idle
  /// A write is in flight.
  public private(set) var isSaving = false
  /// The last write's failure.
  public private(set) var error: CoreError?
  /// Set when a removal was refused because sessions still use the agent: the server's explanation.
  public private(set) var inUseMessage: String?
  let core: ClientCore
  init(core: ClientCore) { self.core = core }
  /// Reads both lists.
  public func load() async {
    async let server: CreationLoad<[ManagedAgent]> = .fetch {
      try await self.core.managedAgents(mine: false)
    }
    async let mine: CreationLoad<[ManagedAgent]> = .fetch {
      try await self.core.managedAgents(mine: true)
    }
    if serverAgents.value == nil { serverAgents = .loading }
    if myAgents.value == nil { myAgents = .loading }
    (serverAgents, myAgents) = await (server, mine)
  }
  /// Saves the form as the caller's agent (replacing one with the same name).
  public func create(_ draft: AgentDraft) async -> ManagedAgent? {
    await write { try await $0.installAgent(draft: draft) }
  }
  /// Installs a `.tar.gz` bundle the user picked.
  public func importBundle(_ data: Data, filename: String) async -> ManagedAgent? {
    await write { try await $0.installAgentBundle(bundle: data, filename: filename) }
  }
  /// Reads `agentID`'s configuration for editing.
  public func loadConfig(_ agentID: String) async {
    error = nil
    await loadSlot(\.config) { try await $0.agentConfig(agentId: agentID) }
  }
  /// Saves `edit` over the loaded configuration.
  @discardableResult public func save(_ edit: AgentConfigEdit) async -> Bool {
    guard let current = config.value,
      let saved = await write({ try await $0.updateAgentConfig(current: current, edit: edit) })
    else { return false }
    config = .loaded(saved)
    return true
  }
  /// Removes `agentID`.
  @discardableResult public func remove(_ agentID: String, force: Bool = false) async -> Bool {
    inUseMessage = nil
    guard let removal = await write({ try await $0.removeAgent(agentId: agentID, force: force) })
    else { return false }
    switch removal {
    case .removed:
      if case .loaded(let agents) = myAgents {
        myAgents = .loaded(agents.filter { $0.id != agentID })
      }
      return true
    case .inUse(let message):
      inUseMessage = message
      return false
    }
  }
  /// Records a bundle the app could not read before installing it.
  public func recordImportFailure(_ message: String) { error = .InvalidState(message: message) }
  /// Clears the last failure and in-use notice.
  public func dismissMessages() { (error, inUseMessage) = (nil, nil) }
  private func write<Value>(_ body: (ClientCore) async throws -> Value) async -> Value? {
    await performSaving(busy: \.isSaving, error: \.error, rejectIfBusy: true, body)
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
        let failure = coreError(error)
        guard case .HttpStatus(409, _) = failure else {
          phase = .failed(failure.message)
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
  private var modelsGeneration = 0
  init(core: ClientCore, project: ProjectSummary) { (self.core, self.project) = (core, project) }
  /// Loads the stored defaults and the catalog.
  public func load() async {
    (settings, catalog) = (.loading, .loading)
    settings = await .fetch { try await core.projectSettings(project: project) }
    catalog = await .fetch { try await core.creationCatalog() }
  }
  /// Loads `agentID`'s models on `hostID`; a newer request supersedes an older one.
  public func loadModels(agentID: String?, hostID: String?) async {
    guard let agentID, let hostID else {
      (modelsGeneration, models) = (modelsGeneration + 1, .idle)
      return
    }
    await loadSlot(\.models, generation: \.modelsGeneration) {
      try await $0.creationModels(agentId: agentID, hostId: hostID)
    }
  }
  /// Saves `settings`, keeping any other stored keys.
  public func save(_ settings: ProjectSettings, alwaysUseWorktree: Bool) async -> Bool {
    guard case .loaded = self.settings,
      let saved = await performSaving(
        busy: \.isSaving, error: \.saveError, rejectIfBusy: true,
        {
          try await $0.saveProjectSettings(
            project: project, settings: settings, alwaysUseWorktree: alwaysUseWorktree)
        })
    else { return false }
    project = saved
    return true
  }
}
/// The opening sentences of each board card's last reply (the core's `boardReplyPreview`).
@Observable public final class ProjectBoardPreviews {
  /// Each session's preview; `nil` when its newest items hold no reply.
  public private(set) var previews: [String: String] = [:]
  /// Why a session's last read failed, until it reads again.
  public private(set) var errors: [String: CoreError] = [:]
  @ObservationIgnored private var stamps: [String: Int64] = [:]
  @ObservationIgnored private let core: ClientCore?
  /// Creates the store.
  public init(core: ClientCore?) { self.core = core }
  /// Reads `sessionID`'s preview unless it is working or was read for this `updatedAt` already.
  public func load(_ sessionID: String, updatedAt: Int64, isWorking: Bool) async {
    guard !isWorking, stamps[sessionID] != updatedAt, let core else { return }
    stamps[sessionID] = updatedAt
    do {
      let preview = try await core.boardReplyPreview(sessionId: sessionID)
      if previews[sessionID] != preview { previews[sessionID] = preview }
      if errors[sessionID] != nil { errors[sessionID] = nil }
    } catch { (errors[sessionID], stamps[sessionID]) = (coreError(error), nil) }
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
  init(core: ClientCore) { self.core = core }
  /// Loads `provider`'s profiles once (again after a failure).
  public func loadProfiles(_ provider: String) async {
    await loadEntry(\.profiles, for: provider, options: .once) {
      try await $0.sandboxProfiles(provider: provider, search: "", profileId: nil)
    }
  }
  /// The key of a profile looked up by id.
  public static func profileKey(provider: String, id: String) -> String { "\(provider)\n\(id)" }
  /// Looks `id` up by id, for its current revision.
  public func checkProfile(_ provider: String, id: String, force: Bool = false) async {
    await loadEntry(
      \.profileChecks, for: Self.profileKey(provider: provider, id: id),
      options: force ? .skipIfLoading : .once
    ) {
      try await $0.sandboxProfiles(provider: provider, search: "", profileId: id).profiles.first {
        $0.id == id
      }
    }
  }
  /// Reads `provider`'s profiles again, and each one looked up, after the server refused a launch.
  public func reloadProfiles(_ provider: String) async {
    await loadEntry(\.profiles, for: provider) {
      try await $0.sandboxProfiles(provider: provider, search: "", profileId: nil)
    }
    let prefix = Self.profileKey(provider: provider, id: "")
    for key in profileChecks.keys where key.hasPrefix(prefix) {
      await checkProfile(provider, id: String(key.dropFirst(prefix.count)), force: true)
    }
  }
  /// `provider`'s profiles matching `text`, for the picker's search field.
  public func searchProfiles(_ provider: String, text: String) async -> Result<
    SandboxProfilePage, CoreError
  > {
    await coreTry { try await $0.sandboxProfiles(provider: provider, search: text, profileId: nil) }
  }
  /// Loads the caller's GitHub repositories once (again after a failure).
  public func loadGithubRepos() async {
    await loadSlot(\.githubRepos, options: .once) { try await $0.githubRepos() }
  }
  /// Loads the branches of `fullName` (`owner/name`) once.
  public func loadBranches(_ fullName: String) async {
    await loadEntry(\.branches, for: fullName, options: .once) {
      try await $0.githubBranches(fullName: fullName)
    }
  }
  /// Loads what a fork of `sourceID` onto a new sandbox starts from.
  public func loadForkDefaults(_ sourceID: String) async {
    await loadEntry(\.forkDefaults, for: sourceID, options: .skipIfLoaded) {
      try await $0.forkSandboxDefaults(sourceId: sourceID)
    }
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
    await loadSlot(\.grants) {
      let permissions = try await $0.sessionPermissions(sessionId: sessionID)
      managedBy = permissions.managedBy
      return permissions.grants
    }
    await runCatching(error: \.workspaceFilesError) {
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
  /// Lets anyone with the link read the session, or stops it.
  public func setPublic(_ isPublic: Bool) async { await setPublicLevel(isPublic ? 1 : nil) }
  /// Lets anyone with the link read (1) or edit (2) the session, or stops it (`nil`).
  public func setPublicLevel(_ level: UInt8?) async {
    if let level {
      await grant(publicGrantee(), level: level)
    } else {
      await revoke(publicGrantee())
    }
  }
  private func change(_ write: (ClientCore) async throws -> Void) async {
    await performSaving(busy: \.isSaving, error: \.error) {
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
    guard let extensionItem = extensions.first(where: { $0.id == extensionID }),
      let page = extensionItem.pages.first(where: { $0.route == route })
    else { return nil }
    return (extensionItem, page)
  }
  func belong(to owner: String) {
    guard owner != self.owner else { return }
    (self.owner, generation, extensions, loadError, isLoading) = (
      owner, generation + 1, [], nil, true
    )
  }
  /// Reads the catalog; the extensions last read stay until it answers.
  @discardableResult public func reload() async -> [Extension] {
    let generation = generation
    if extensions.isEmpty { isLoading = true }
    defer { if generation == self.generation { isLoading = false } }
    do {
      let read = try await core.extensions()
      guard generation == self.generation else { return extensions }
      (extensions, loadError) = (read, nil)
    } catch { if generation == self.generation { loadError = coreError(error) } }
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
  private let core: ClientCore
  @ObservationIgnored private var skillsTarget: Target?
  @ObservationIgnored var mentionQuery: String?
  @ObservationIgnored var mentionTask: Task<Void, Never>?
  @ObservationIgnored private var offersWorkflows = false
  @ObservationIgnored private var readWorkflows = false
  init(core: ClientCore) { self.core = core }
  /// Reads the skills for `target`, or says why there are none (`unavailable`, in the web's words).
  public func loadSkills(_ target: Target?, unavailable: String?) async {
    guard let target, unavailable == nil else {
      skillsTarget = nil
      setIfChanged(on: self, \.skills, to: [])
      setIfChanged(on: self, \.skillsNote, to: unavailable)
      return
    }
    guard target != skillsTarget else { return }
    skillsTarget = target
    do {
      let catalog = try await core.hostSkills(
        hostId: target.hostID, harness: target.harness ?? "", path: target.folder,
        agentId: target.agentID)
      if !readWorkflows {
        readWorkflows = true
        offersWorkflows = (try? await core.slashOptions())?.workflows ?? false
      }
      guard skillsTarget == target else { return }
      let shown = catalog.skills.filter {
        offersWorkflows || !OmnigentCoreFFI.isWorkflowSkill(name: $0.name)
      }
      (skills, skillsNote) = (
        OmnigentCoreFFI.skillCommands(harness: target.harness, skills: shown),
        String.skillsWarning(catalog.warnings)
      )
    } catch {
      guard skillsTarget == target else { return }
      (skillsTarget, skills, skillsNote) = (nil, [], String.skillsUnavailable(error))
    }
  }
  /// Lists the target's folder for the `@` mention being typed at the end of `draft`.
  public func draftChanged(_ draft: String, target: Target?) {
    let query = target == nil ? nil : ComposerStore.mentionQuery(in: draft)
    updateMentionSearch(query: query, errorPrefix: "Could not list the folder") { query in
      guard let target else { return [] }
      return try await self.listMentions(query, target: target)
    }
  }
  private func listMentions(_ query: String, target: Target) async throws -> [String] {
    let root = target.folder.hasSuffix("/") ? String(target.folder.dropLast()) : target.folder
    let folder = query.lastIndex(of: "/").map { String(query[..<$0]) } ?? ""
    let entries = try await core.hostEntries(
      hostId: target.hostID, path: folder.isEmpty ? root : "\(root)/\(folder)")
    let listing = entries.map {
      MentionEntry(
        path: Self.relative($0.path, to: root), name: $0.name, isDirectory: $0.isDirectory)
    }
    return ComposerStore.mentionRows(query: query, listing: listing)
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
    setIfChanged(on: self, \.mentions, to: [])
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
    var agentID: String?
    var harness: String?
    var hostID: String?
    var hostOnline = false
    var parentID: String?
    init(_ settings: SessionSettings? = nil) {
      (agentID, harness, hostID) = (settings?.agentId, settings?.harness, settings?.hostId)
      (hostOnline, parentID) = (settings?.hostOnline == true, settings?.parentId)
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
    (details, scopeID, panel) = (session, UUID(), nil)
    (reconnectFailure, reconnecting, signInFailed) = (nil, nil, false)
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
      let message = coreError(error).message
      reconnectFailure = ReconnectFailure(
        name: name, message: message.isEmpty ? "Couldn\u{2019}t reconnect. Try again." : message)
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
/// Where one agent browser action stands.
public enum BrowserActionPhase: Equatable, Sendable {
  case unhandled, claiming, notClaimed, performing, posting
  case delivered(BrowserActionDelivery)
  case failed(CoreError)
}
/// One agent browser action and its progress.
public struct BrowserActionRecord: Identifiable, Equatable, Sendable {
  /// The action.
  public let request: BrowserActionRequest
  /// Where it stands.
  public internal(set) var phase: BrowserActionPhase
  /// The performer's failure, when it produced no result and `{ok: false}` was posted instead.
  public internal(set) var performerError: String?
  /// The server's action id.
  public var id: String { request.actionId }
}
/// Executes the server's `browser.action_request` events.
@Observable public final class BrowserActionStore {
  /// Recent actions, oldest first (at most 50).
  public private(set) var actions: [BrowserActionRecord] = []
  /// The last failure, until ``dismissError()``.
  public private(set) var lastError: CoreError?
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
  /// Clears ``lastError`` after the user has seen it.
  public func dismissError() { lastError = nil }
  /// Handles one request: claim, perform, post. Returns when it is finished.
  public func handle(_ request: BrowserActionRequest) async {
    let isDevTools = request.action.hasPrefix(Self.devToolsActionPrefix)
    guard let performer = isDevTools ? devToolsPerformer : self.performer else {
      if !isDevTools { record(request, .unhandled) }
      return
    }
    if !isDevTools { record(request, .claiming) }
    do {
      guard
        case .claimed(let token) = try await core.claimBrowserAction(
          sessionId: request.sessionId, actionId: request.actionId)
      else {
        update(request.actionId) { $0.phase = .notClaimed }
        return
      }
      update(request.actionId) { $0.phase = .performing }
      let resultJSON = try await performedJSON(of: request, performer: performer).get()
      update(request.actionId) { $0.phase = .posting }
      let delivery = try await core.postBrowserActionResult(
        sessionId: request.sessionId, actionId: request.actionId, claimToken: token,
        resultJson: resultJSON)
      update(request.actionId) { $0.phase = .delivered(delivery) }
    } catch { fail(request.actionId, coreError(error)) }
  }
  private func performedJSON(
    of request: BrowserActionRequest, performer: any BrowserActionPerforming
  ) async -> Result<String, CoreError> {
    let result: Data
    do {
      if !request.action.hasPrefix(Self.devToolsActionPrefix), let advancedToolsEnabled,
        let refusal = try await core.browserRelayRefusal(
          sessionId: request.sessionId, action: request.action, argsJson: request.argsJson,
          advancedEnabled: advancedToolsEnabled())
      {
        return Self.failureJSON(FailureResult(error: refusal))
      }
      result = try await performer.perform(request)
    } catch {
      let message = "The browser could not run \(request.action): \(error)"
      update(request.actionId) { $0.performerError = message }
      return Self.failureJSON(FailureResult(error: message))
    }
    guard let resultJSON = String(bytes: result, encoding: .utf8)
    else { return .failure(.Decode(message: "The browser action result is not UTF-8 JSON.")) }
    return .success(resultJSON)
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
  private func record(_ request: BrowserActionRequest, _ phase: BrowserActionPhase) {
    actions.appendCapped(BrowserActionRecord(request: request, phase: phase), limit: 50)
  }
  private func update(_ actionID: String, _ change: (inout BrowserActionRecord) -> Void) {
    if let index = actions.lastIndex(where: { $0.id == actionID }) { change(&actions[index]) }
  }
  private func fail(_ actionID: String, _ error: CoreError) {
    update(actionID) { $0.phase = .failed(error) }
    lastError = error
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
  /// The sandbox reads for this server.
  public func sandboxes() -> SandboxStore? { core.map(SandboxStore.init) }
  /// The new-session composer's skills and mentions; `nil` without a core.
  public func launchCompletions() -> LaunchCompletionsStore? {
    core.map(LaunchCompletionsStore.init)
  }
}
