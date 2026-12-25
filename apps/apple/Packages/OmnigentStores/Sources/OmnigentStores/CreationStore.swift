public import Foundation
public import Observation
public import OmnigentCoreFFI
import os

/// One load the new-session form waits for.
public enum CreationLoad<Value: Sendable & Equatable>: Equatable, Sendable {
  case idle, loading
  case loaded(Value)
  case failed(CoreError)
  /// The loaded value.
  public var value: Value? { if case .loaded(let value) = self { value } else { nil } }
}
/// Where a creation request stands.
public enum CreationPhase: Equatable, Sendable {
  case editing, creating
  case failed(CoreError)
  case uncertain(CoreError)
  case created(sessionID: String, firstMessageError: CoreError?)
}
/// The new-session form.
@Observable public final class CreationStore: CoreBackedStore {
  /// Hosts and agents.
  public private(set) var catalog: CreationLoad<CreationCatalog> = .idle
  /// Folders offered on the selected host.
  public private(set) var workspaces: CreationLoad<[CreationWorkspace]> = .idle
  /// Models the selected host advertises for the selected agent.
  public private(set) var models: CreationLoad<[ModelChoice]> = .idle
  /// Git worktrees of the selected folder's repository; empty when it is not one.
  public private(set) var worktrees: CreationLoad<[HostWorktree]> = .idle
  /// The server-configured MCP services a session can start with.
  public internal(set) var mcpServices: CreationLoad<[McpServiceRecord]> = .idle
  /// The request state.
  public private(set) var phase: CreationPhase = .editing
  /// Files to send with the first message.
  public internal(set) var attachments: [PendingAttachment] = []
  /// The project the sidebar's "New session in project" chose.
  public var pendingProject: ProjectSummary?
  /// The project the open New session page files into, for the sidebar's row in its folder.
  public var composingProject: ProjectSummary?
  /// Composer text kept per Add nested agent source.
  public var composerDrafts: [String: String] = [:]
  /// A saved workflow the next new session's page runs or plans, handed from the Workflows page.
  public var workflowLaunch: WorkflowLaunch?
  /// The provisional sidebar rows of the open Add nested agent composers.
  public internal(set) var nestedDrafts: [NestedSessionDraft] = []
  @ObservationIgnored var conversation: (@MainActor (String) -> ConversationStore?)?
  let core: ClientCore
  private var pendingFirstMessage: String?
  private var stagedItems: [UUID: UInt64] = [:]
  private var uploadComposer: ComposerStore?
  private var selectionGeneration = 0
  private var worktreeGeneration = 0
  init(core: ClientCore) { self.core = core }
  /// Whether a creation can start now (none in flight, none unacknowledged as uncertain).
  public var canCreate: Bool {
    if case .creating = phase { false } else if case .uncertain = phase { false } else { true }
  }
  /// Loads the hosts and agents.
  public func loadCatalog() async { await loadSlot(\.catalog) { try await $0.creationCatalog() } }
  /// Reloads the catalog with what's on screen left in place until the answer arrives.
  public func refreshCatalog() async { catalog = await .fetch { try await core.creationCatalog() } }
  /// The host or agent changed: loads the host's folders and the agent's models on it.
  public func selectionChanged(_ selection: CreationSelection, sandbox: NewSandboxChoice? = nil)
    async
  {
    selectionGeneration += 1
    let generation = selectionGeneration
    (workspaces, models) = (.loading, .loading)
    let folders: CreationLoad<[CreationWorkspace]> = await .fetch {
      sandbox == nil ? try await core.creationWorkspaces(hostId: selection.hostId) : []
    }
    guard generation == selectionGeneration else { return }
    workspaces = folders
    let advertised: CreationLoad<[ModelChoice]> = await .fetch {
      guard let sandbox else {
        return try await core.creationModels(agentId: selection.agentId, hostId: selection.hostId)
      }
      guard let provider = sandbox.provider, !selection.agentId.isEmpty else { return [] }
      return try await core.sandboxCreationModels(agentId: selection.agentId, provider: provider)
    }
    if generation == selectionGeneration { models = advertised }
  }
  /// The folder changed: loads its repository's worktrees on `hostID`.
  public func folderChanged(hostID: String, path: String) async {
    let trimmed = path.trimmingCharacters(in: .whitespaces)
    guard trimmed.hasPrefix("/"), !hostID.isEmpty else {
      (worktreeGeneration, worktrees) = (worktreeGeneration + 1, .idle)
      return
    }
    await loadSlot(\.worktrees, generation: \.worktreeGeneration) {
      try await $0.hostWorktrees(hostId: hostID, path: trimmed)
    }
  }
  /// `project`'s stored new-session defaults (Project settings), to fill in the form.
  public func projectSettings(_ project: ProjectSummary) async -> Result<ProjectSettings, CoreError>
  { await coreTry { try await $0.projectSettings(project: project) } }
  private func runCreation(_ body: () async throws -> Void) async {
    guard canCreate else { return }
    phase = .creating
    do { try await body() } catch {
      let error = coreError(error)
      phase = error.isDeliveryUncertain ? .uncertain(error) : .failed(error)
    }
  }
  private func created(_ sessionID: String, pending: String? = nil, error: CoreError? = nil) {
    (pendingFirstMessage, phase) = (
      pending, .created(sessionID: sessionID, firstMessageError: error)
    )
  }
  private func finishFirstMessage(sessionID: String, text: String) async {
    do {
      try await sendWithAttachments(sessionID: sessionID, text: text)
      created(sessionID)
    } catch { created(sessionID, pending: text, error: coreError(error)) }
  }
  func create(firstMessage: String, _ calls: CreationCalls) async {
    if case .created(_, .some) = phase {
      pendingFirstMessage = firstMessage
      await retryFirstMessage()
      return
    }
    await runCreation {
      if !attachments.isEmpty {
        let receipt = try await calls.forMessage(core)
        pendingFirstMessage = firstMessage
        await finishFirstMessage(sessionID: receipt.sessionId, text: firstMessage)
      } else if firstMessage.trimmed.isEmpty {
        created(try await calls.bare(core).sessionId)
      } else {
        let createdSession = try await calls.andSend(core)
        switch createdSession.firstMessage {
        case .sent(let sent):
          let store = conversation?(createdSession.receipt.sessionId)
          store?.messageAccepted(store?.showSending(firstMessage), sent)
          created(createdSession.receipt.sessionId)
        case .failed(let error):
          created(createdSession.receipt.sessionId, pending: firstMessage, error: error)
        }
      }
    }
  }
  /// Creates a session for `selection`'s agent.
  public func createInSandbox(
    _ selection: CreationSelection, target: SandboxTarget, title: String, firstMessage: String = ""
  ) async {
    await createThenSend(firstMessage: firstMessage) {
      (
        try await $0.createSandboxSession(selection: selection, target: target, title: title)
          .sessionId, nil
      )
    }
  }
  func createThenSend(
    firstMessage: String,
    _ create: (ClientCore) async throws -> (sessionID: String, startError: CoreError?)
  ) async {
    await runCreation {
      let (sessionID, startError) = try await create(core)
      if let startError {
        created(sessionID, pending: firstMessage, error: startError)
        return
      }
      guard !firstMessage.trimmed.isEmpty else {
        created(sessionID)
        return
      }
      let store = conversation?(sessionID)
      let pendingRow = store?.showSending(firstMessage)
      created(sessionID, pending: firstMessage)
      do {
        let sent = try await core.sendFirstMessage(sessionId: sessionID, text: firstMessage)
        store?.messageAccepted(pendingRow, sent)
        pendingFirstMessage = nil
      } catch {
        store?.messageNotSent(pendingRow)
        created(sessionID, pending: firstMessage, error: coreError(error))
      }
    }
  }
  private func sendWithAttachments(sessionID: String, text: String) async throws {
    let store = conversation?(sessionID)
    let composer =
      store?.composer ?? uploadComposer ?? ComposerStore(sessionID: sessionID, core: core)
    uploadComposer = composer
    let pendingRow = store?.showSending(
      text, attachments: attachments.map(PendingMessages.attachment))
    do {
      for attachment in attachments where attachments.contains(where: { $0.id == attachment.id }) {
        let item =
          try stagedItems[attachment.id]
          ?? core.addAttachment(
            sessionId: sessionID, filename: attachment.filename, mediaType: attachment.mediaType,
            data: attachment.data)
        stagedItems[attachment.id] = item
        try await composer.transfer(item, firstMessage: true)
        stagedItems[attachment.id] = nil
        attachments.removeAll { $0.id == attachment.id }
      }
      let sent = try await core.sendFirstMessage(sessionId: sessionID, text: text)
      store?.messageAccepted(pendingRow, sent)
      pendingFirstMessage = nil
    } catch {
      store?.messageNotSent(pendingRow)
      throw error
    }
  }
  /// Sends the first message again to the session that was created. Never creates another.
  public func retryFirstMessage() async {
    guard case .created(let sessionID, .some) = phase, let text = pendingFirstMessage
    else { return }
    phase = .creating
    await finishFirstMessage(sessionID: sessionID, text: text)
  }
  /// The user checked Sessions after an uncertain creation; another creation may start.
  public func acknowledgeUncertain() { if case .uncertain = phase { phase = .editing } }
  /// Returns the form to editing after a failure or a finished creation.
  public func reset() {
    guard canCreate else { return }
    if case .created = phase { (attachments, stagedItems, uploadComposer) = ([], [:], nil) }
    (pendingFirstMessage, phase) = (nil, .editing)
  }
  /// Stages a file for the first message.
  public func stageAttachment(_ attachment: PendingAttachment) { attachments.append(attachment) }
  /// Stages a text paste within the limits of the first-message upload draft.
  public func stagePastedText(filename: String, data: Data) -> Bool {
    stagePastedFile(filename: filename, mediaType: "text/plain", data: data, isTextPaste: true)
      != nil
  }
  /// Stages a clipboard file for the first message and returns its tray ID.
  public func stagePastedFile(filename: String, mediaType: String?, data: Data, isTextPaste: Bool)
    -> UUID?
  {
    let mebibyte = 1_024 * 1_024
    guard attachments.count < 8, !isTextPaste || data.count <= 10 * mebibyte,
      attachments.reduce(data.count, { $0 + $1.data.count }) <= 50 * mebibyte
    else { return nil }
    let attachment = PendingAttachment(filename: filename, mediaType: mediaType, data: data)
    stageAttachment(attachment)
    return attachment.id
  }
  /// Removes a staged file.
  public func removeAttachment(_ id: UUID) {
    if let item = stagedItems.removeValue(forKey: id) { uploadComposer?.removeAttachment(item) }
    attachments.removeAll { $0.id == id }
  }
  /// The transfer state of a file after its session was created.
  public func attachmentStatus(_ id: UUID) -> UploadStatus? {
    stagedItems[id].flatMap { item in
      uploadComposer?.attachments.items.first { $0.id == item }?.status
    }
  }
  /// Takes every staged file away, for a composer that keeps them while it is not shown.
  public func takeAttachments() -> [PendingAttachment] {
    defer { attachments = [] }
    return attachments
  }
  /// Stages files a composer kept, after any staged now.
  public func restoreAttachments(_ kept: [PendingAttachment]) { attachments += kept }
  /// The directories in `path` on `hostID` (its home when `nil`), for the folder browser.
  public func directory(hostID: String, path: String?) async -> Result<
    HostDirectoryListing, CoreError
  > {
    await coreTry { try await $0.hostDirectory(hostId: hostID, path: path) }
  }
  /// The worktrees of the repository at `path` on `hostID`; empty when it isn't one.
  public func worktrees(hostID: String, path: String) async -> Result<[HostWorktree], CoreError> {
    await coreTry { try await $0.hostWorktrees(hostId: hostID, path: path) }
  }
  /// Leaves `text` in a created session's composer.
  public func leaveDraft(_ text: String, inSession sessionID: String) {
    conversation?(sessionID)?.composer.text = text
  }
  /// Creates the session, then sends `firstMessage` to it when it is not blank.
  public func create(_ selection: CreationSelection, title: String, firstMessage: String) async {
    await create(
      firstMessage: firstMessage,
      CreationCalls(
        forMessage: {
          try await $0.createSessionForMessage(
            selection: selection, title: title, text: firstMessage)
        }, bare: { try await $0.createSession(selection: selection, title: title) },
        andSend: {
          try await $0.createSessionAndSend(selection: selection, title: title, text: firstMessage)
        }))
  }
  /// Creates a session running the unsaved custom agent `draft`, starts it on `selection`'s host.
  public func create(agent draft: AgentDraft, _ selection: CreationSelection, firstMessage: String)
    async
  {
    await createThenSend(firstMessage: firstMessage) { core in
      let created = try await core.createSessionWithAgent(
        draft: draft, selection: selection, title: "")
      return (created.receipt.sessionId, created.launch.failureError)
    }
  }
  /// Reads the MCP registry's services once the catalog says the server has one.
  public func loadMcpServices() async {
    guard catalog.value?.mcpRegistry == true else {
      mcpServices = .idle
      return
    }
    await loadSlot(\.mcpServices, options: .keepExisting) { try await $0.mcpServices() }
  }
  /// Reads the composer's source session fresh, for its title, host, folder and branch.
  public func nestedSource(_ sessionID: String) async -> Result<SessionSummary, CoreError> {
    await coreTry { try await $0.nestedSource(sessionId: sessionID) }
  }
  /// Creates a nested agent beside `source` on `selection`'s host.
  public func createNested(
    _ selection: CreationSelection, beside source: NestedSource, title: String, firstMessage: String
  ) async {
    let request = source.request
    await create(
      firstMessage: firstMessage,
      CreationCalls(
        forMessage: {
          try await $0.createNestedSession(
            selection: selection, request: request, title: title, firstMessage: firstMessage)
        },
        bare: {
          try await $0.createNestedSession(
            selection: selection, request: request, title: title, firstMessage: nil)
        },
        andSend: {
          try await $0.createNestedSessionAndSend(
            selection: selection, request: request, title: title, text: firstMessage)
        }))
  }
  /// Creates a nested agent beside `source` on a new sandbox as `target` describes.
  public func createNestedInSandbox(
    _ selection: CreationSelection, target: SandboxTarget, beside source: NestedSource,
    title: String, firstMessage: String
  ) async {
    await createThenSend(firstMessage: firstMessage) {
      (
        try await $0.createNestedSandboxSession(
          selection: selection, target: target, request: source.request, title: title
        ).sessionId, nil
      )
    }
  }
  /// A fresh token for one nested create: 32 lowercase hex digits, as the web makes them.
  public static func newCreateToken() -> String {
    UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
  }
  /// Why `selection` cannot be created now, or `nil` when it can.
  public func unavailableReason(_ selection: CreationSelection) -> String? {
    withCatalog {
      creationValidationError(catalog: $0, selection: selection, models: models.value ?? [])
    }
  }
  /// Why a nested agent on `selection`'s host cannot be created now.
  public func nestedUnavailableReason(_ selection: CreationSelection, sourceHostID: String?)
    -> String?
  {
    withCatalog {
      nestedCreationValidationError(
        catalog: $0, selection: selection, models: models.value ?? [], sourceHostId: sourceHostID)
    }
  }
  private func withCatalog(_ validate: (CreationCatalog) -> String?) -> String? {
    catalog.value.map(validate) ?? "The host and agent list has not loaded."
  }
  /// Shows the provisional row of the composer `key` beside `source`, or updates it.
  public func openNestedDraft(key: String, source: SessionSummary, token: String) {
    if let index = nestedDrafts.firstIndex(where: { $0.key == key }) {
      (nestedDrafts[index].source, nestedDrafts[index].token) = (source, token)
      return
    }
    nestedDrafts.append(
      NestedSessionDraft(
        key: key, source: source, token: token, createdAt: Int64(Date().timeIntervalSince1970)))
  }
  /// The composer `key`'s create answered with `sessionID`: its row stands for that session now.
  public func nestedDraftCreated(key: String, sessionID: String) {
    if let index = nestedDrafts.firstIndex(where: { $0.key == key }) {
      nestedDrafts[index].createdSessionID = sessionID
    }
  }
  /// The composer `key` left: a row whose session was never created goes with it.
  public func closeNestedDraft(key: String) {
    nestedDrafts.removeAll { $0.key == key && $0.createdSessionID == nil }
  }
  /// Drops the rows the list now shows for real.
  public func retireNestedDrafts(listed: (String) -> SessionSummary?) {
    nestedDrafts.removeAll { draft in
      if let created = draft.createdSessionID { return listed(created)?.family != nil }
      return listed(draft.source.id)?.isArchived == true
    }
  }
}
struct CreationCalls {
  let forMessage: (ClientCore) async throws -> CreationReceipt
  let bare: (ClientCore) async throws -> CreationReceipt
  let andSend: (ClientCore) async throws -> CreatedSession
}
/// The session an Add nested agent create starts beside, and the create's own token.
public struct NestedSource: Equatable, Sendable {
  /// The source session.
  public var sessionID: String
  /// Its host: its sandbox may be reused, and the server's policy always allows it.
  public var hostID: String?
  /// This create's `omnigent.client_create_token`.
  public var token: String
  /// Creates a source.
  public init(sessionID: String, hostID: String?, token: String) {
    (self.sessionID, self.hostID, self.token) = (sessionID, hostID, token)
  }
  var request: NestedRequest {
    NestedRequest(sourceId: sessionID, sourceHostId: hostID, clientToken: token)
  }
}
/// The new sandbox a session starts on, as far as reading its choices goes.
public struct NewSandboxChoice: Hashable, Sendable {
  /// The sandbox's provider; `nil` when the server names none.
  public var provider: String?
  /// Creates a choice.
  public init(provider: String?) { self.provider = provider }
}
/// The provisional sidebar row of an open Add nested agent composer.
public struct NestedSessionDraft: Identifiable, Equatable, Sendable {
  /// What the row is called until the session has a title.
  public static let title = "New nested agent"
  /// The composer's key, kept from its opening until the real row replaces the draft.
  public let key: String
  /// The source session, as the composer read it.
  public var source: SessionSummary
  /// The token the next create carries, which the server's row for it carries too.
  public var token: String
  /// The created session, once the create answers.
  public var createdSessionID: String?
  /// When the composer opened, Unix seconds: the newest member, so the last of its family.
  public let createdAt: Int64
  /// The row's id.
  public var id: String { createdSessionID ?? key }
  /// Whether `session` is the server's row for this draft.
  public func isReplaced(by session: SessionSummary) -> Bool {
    session.id == createdSessionID || session.clientCreateToken == token
  }
}
/// Where a fork request stands.
public enum ForkPhase: Equatable, Sendable {
  case idle, forking
  case failed(CoreError)
  case uncertain(CoreError)
  case forked(sessionID: String, launchError: CoreError?)
}
private final class ForkReceipt: ForkListener {
  let open: @MainActor (String) -> Void
  init(_ open: @escaping @MainActor (String) -> Void) { self.open = open }
  func created(sessionId: String) async { await open(sessionId) }
}
/// The fork sheet.
@Observable public final class ForkStore: CoreBackedStore {
  /// Hosts and agents, for the sheet's agent list and the start host's state.
  public private(set) var catalog: CreationLoad<CreationCatalog> = .idle
  /// The request state.
  public private(set) var phase: ForkPhase = .idle
  /// The source settings, including fields omitted by the sidebar list.
  public private(set) var original: SessionSummary?
  /// The selected agent's models at the destination.
  public private(set) var models: CreationLoad<ForkModelCatalog> = .idle
  /// What a fork onto a new sandbox can launch with.
  public let sandboxes: SandboxStore
  let core: ClientCore
  private var modelsGeneration = 0
  init(core: ClientCore) { (self.core, sandboxes) = (core, SandboxStore(core: core)) }
  /// Whether a fork can start now (none in flight, none unacknowledged as uncertain).
  public var canFork: Bool {
    if case .forking = phase { false } else if case .uncertain = phase { false } else { true }
  }
  /// Why the request failed or may have landed, for the sheet.
  public var errorMessage: String? {
    switch phase {
    case .failed(let error), .uncertain(let error): error.message
    case .idle, .forking, .forked: nil
    }
  }
  /// Loads the hosts and agents.
  public func loadCatalog(for source: SessionSummary? = nil) async {
    catalog = .loading
    async let session = resolvedSource(source)
    let result: CreationLoad<CreationCatalog> = await .fetch { try await core.creationCatalog() }
    (original, catalog) = (await session, result)
  }
  private func resolvedSource(_ source: SessionSummary?) async -> SessionSummary? {
    guard var source, let known = source.configuration,
      known.harness == nil || known.modelReported != true || known.inferenceConfigured == nil,
      let fresh = try? await core.configurationSnapshot(sessionId: source.id),
      fresh.id == source.id, let settings = fresh.configuration, settings.agentId == known.agentId
    else { return source }
    source.configuration = settings
    return source
  }
  /// Loads the destination's models. The original agent may be private to its session.
  public func loadModels(
    agentID: String, hostID: String?, newSandbox: Bool = false, provider: String? = nil
  ) async {
    let agents = original.map { plan(for: $0).agents } ?? catalog.value?.agents
    guard newSandbox || hostID != nil, !agentID.isEmpty,
      let agent = agents?.first(where: { $0.id == agentID })
    else {
      (modelsGeneration, models) = (modelsGeneration + 1, .idle)
      return
    }
    await loadSlot(\.models, generation: \.modelsGeneration) {
      try await $0.forkModels(
        agent: agent, source: original?.configuration, hostId: newSandbox ? nil : hostID,
        provider: provider)
    }
  }
  /// Verifies a path or resolves the host's home without listing a whole directory.
  public func probeDirectory(hostID: String, path: String?) async -> Result<String?, CoreError> {
    await coreTry { try await $0.probeHostDirectory(hostId: hostID, path: path) }
  }
  /// The directories in `path` on `hostID` (its home when `nil`), for the folder browser.
  public func directory(hostID: String, path: String?) async -> Result<
    HostDirectoryListing, CoreError
  > {
    await coreTry { try await $0.hostDirectory(hostId: hostID, path: path) }
  }
  /// The sheet's choices for `source`, from the core.
  public func plan(for source: SessionSummary) -> ForkPlan {
    let resolved = original.flatMap { $0.id == source.id ? $0 : nil } ?? source
    return forkPlan(source: resolved, catalog: catalog.value)
  }
  /// Forks, and starts the fork when `request.start` is set.
  @discardableResult public func fork(
    _ request: ForkRequest, created: @escaping @MainActor (String) -> Void = { _ in }
  ) async -> String? {
    guard canFork else { return nil }
    phase = .forking
    do {
      let forked = try await core.forkSessionReporting(
        request: request, listener: ForkReceipt(created))
      phase = .forked(sessionID: forked.receipt.sessionId, launchError: forked.launch.failureError)
      return forked.receipt.sessionId
    } catch {
      let error = coreError(error)
      phase = error.isDeliveryUncertain ? .uncertain(error) : .failed(error)
      return nil
    }
  }
  /// The user checked Sessions after an uncertain fork; another fork may start.
  public func acknowledgeUncertain() { if case .uncertain = phase { phase = .idle } }
  /// Returns to idle after a failure or a finished fork.
  public func reset() {
    if case .failed = phase { phase = .idle } else if case .forked = phase { phase = .idle }
  }
}
extension ConnectionStore {
  /// A fork store for one sheet.
  public func makeForkStore() -> ForkStore? { core.map(ForkStore.init) }
}
extension RunnerLaunch {
  fileprivate var failureError: CoreError? {
    if case .failed(let error) = self { error } else { nil }
  }
}
/// Harness setup on one server.
@Observable public final class HarnessSetupStore: CoreBackedStore {
  /// The setup features, steps and hosts.
  public private(set) var catalog: CreationLoad<HarnessSetupCatalog> = .idle
  /// `host/harness` keys with an install in flight.
  public private(set) var installing: Set<String> = []
  /// A credential write is in flight.
  public private(set) var isSavingCredential = false
  /// Credentials found on each host, by host id.
  public private(set) var detected: [String: CreationLoad<[DetectedCredential]>] = [:]
  @ObservationIgnored private var detectionReads: [String: UUID] = [:]
  @ObservationIgnored private var detectionTimes: [String: ContinuousClock.Instant] = [:]
  /// The last write's failure.
  public private(set) var error: CoreError?
  /// What the last write did, for the sheet ("Codex is ready on Mac.").
  public private(set) var notice: String?
  /// The last failed account probe on each host. The previously reported accounts stay visible.
  public private(set) var accountErrors: [String: CoreError] = [:]
  @ObservationIgnored private var accountProbes: [String: UUID] = [:]
  private let accountIsCurrent: @MainActor () -> Bool
  let core: ClientCore
  /// Each harness's MCP servers, skills and plugins, by host and harness.
  public private(set) var catalogs: [String: CreationLoad<HarnessInventoryRecord>] = [:]
  /// MCP switch changes in flight and the state each asks for, by ``mcpToolsKey(_:_:_:)``.
  public internal(set) var mcpSwitching: [String: Bool] = [:]
  /// The last MCP switch change the host refused.
  public internal(set) var mcpSwitchError: CoreError?
  /// Skill pages read, by host, harness and skill.
  public private(set) var skillContents: [String: CreationLoad<SkillContentRecord>] = [:]
  /// MCP servers' tools as their hosts probed them, by host, harness and server row.
  public internal(set) var mcpTools: [String: CreationLoad<McpToolsRead>] = [:]
  init(core: ClientCore, accountIsCurrent: @escaping @MainActor () -> Bool) {
    (self.core, self.accountIsCurrent) = (core, accountIsCurrent)
  }
  /// Reads `harness`'s MCP servers, skills and plugins on `hostID`.
  public func loadCatalog(harness: String, hostID: String) async {
    await loadEntry(\.catalogs, for: Self.key(hostID, harness), options: .keepExisting) {
      try await $0.harnessCatalog(hostId: hostID, harness: harness)
    }
  }
  /// Reads a skill's contents for its page; each opening reads it again, as the web does.
  public func loadSkill(_ name: String, sourceID: String?, harness: String, hostID: String) async {
    await loadEntry(\.skillContents, for: Self.skillKey(hostID, harness, name)) {
      try await $0.harnessSkillContent(
        hostId: hostID, harness: harness, name: name, sourceId: sourceID)
    }
  }
  /// The key of a skill's page.
  public static func skillKey(_ hostID: String, _ harness: String, _ name: String) -> String {
    "\(hostID)/\(harness)/\(name)"
  }
  /// Reads the catalog; the hosts' readiness comes with it.
  public func load() async {
    await loadSlot(\.catalog, options: .keepExisting) { try await $0.harnessSetupCatalog() }
  }
  /// The selected host when its current inventory supports an online account probe.
  public func accountProbeHost(_ hostID: String?) -> String? {
    guard accountIsCurrent(), let hostID, let loaded = catalog.value, loaded.harnessInstall,
      let host = loaded.hosts.first(where: { $0.hostId == hostID }), host.accountsSupported,
      host.status == "online"
    else { return nil }
    return hostID
  }
  /// Refreshes the host's non-secret account labels, coalescing overlapping requests.
  public func refreshAccounts(hostID: String) async {
    guard accountProbeHost(hostID) != nil, accountProbes[hostID] == nil else { return }
    let token = UUID()
    accountProbes[hostID] = token
    defer { if accountProbes[hostID] == token { accountProbes[hostID] = nil } }
    do {
      let snapshot = try await core.refreshHarnessAccounts(hostId: hostID)
      guard accountProbes[hostID] == token, accountProbeHost(hostID) != nil else { return }
      accountErrors[hostID] = nil
      if let snapshot { apply(snapshot, hostID: hostID) }
    } catch {
      if accountProbes[hostID] == token, accountProbeHost(hostID) != nil {
        accountErrors[hostID] = coreError(error)
      }
    }
  }
  /// The setup sheet for `harness` on `hostID`, once the catalog loaded.
  public func plan(harness: String, hostID: String) -> HarnessSetupPlan? {
    catalog.value.map { harnessSetupPlan(catalog: $0, harness: harness, hostId: hostID) }
  }
  /// The selected host’s credential choices; nil when this host cannot authenticate the harness.
  public func authenticationChoices(harness: String, hostID: String)
    -> HarnessAuthenticationChoices?
  {
    guard accountIsCurrent(), let catalog = catalog.value else { return nil }
    return harnessAuthenticationChoices(
      catalog: catalog, harness: harness, hostId: hostID, detected: detected[hostID]?.value)
  }
  /// Drives sign-in and readiness checks for a setup sheet on this connection.
  public func authenticationFlow() -> HarnessFixStore { HarnessFixStore(core: core, setup: self) }
  /// The Settings harness list for `hostID`.
  public func inventory(hostID: String) -> [HarnessInventoryRow] {
    guard let catalog = catalog.value else { return [] }
    let rows = harnessInventory(catalog: catalog, hostId: hostID)
    guard catalog.harnessInstall else { return rows }
    return rows.map { row in
      guard row.ready, let detail = detail(harness: row.harness, name: row.name, hostID: hostID)
      else { return row }
      var configured = row
      configured.status = detail.status
      return configured
    }
  }
  /// Whether `harness` is installing on `hostID`.
  public func isInstalling(harness: String, hostID: String) -> Bool {
    installing.contains(Self.key(hostID, harness))
  }
  /// Installs `harness` on `hostID`, then applies the host's refreshed readiness.
  public func install(harness: String, label: String, hostID: String) async {
    await withBusy(\.installing, key: Self.key(hostID, harness), error: \.error) { core in
      (error, notice) = (nil, nil)
      let readiness = try await core.installHarness(hostId: hostID, harness: harness)
      let host = hostName(hostID)
      _ = applyReadiness(
        readiness, harness: harness, hostID: hostID, readyNotice: "\(label) is ready on \(host).",
        pendingNotice: "\(label) is installed on \(host). One more step to finish setup.")
    }
  }
  /// Writes a credential for `harness` on `hostID`, then applies the refreshed readiness.
  @discardableResult public func storeCredential(
    _ input: HarnessCredentialInput, harness: String, label: String, hostID: String
  ) async -> Bool {
    await performSaving(busy: \.isSavingCredential, error: \.error, rejectIfBusy: true) { core in
      notice = nil
      let readiness = try await core.storeHarnessCredential(
        hostId: hostID, harness: harness, input: input)
      (detectionReads[hostID], detected[hostID]) = (nil, nil)
      let host = hostName(hostID)
      return applyReadiness(
        readiness, harness: harness, hostID: hostID, readyNotice: "\(label) is ready on \(host).",
        pendingNotice: "Saved, but \(label) still needs setup on \(host). Try another option.")
    } ?? false
  }
  private func applyReadiness(
    _ readiness: [HarnessAvailabilityEntry], harness: String, hostID: String, readyNotice: String,
    pendingNotice: String
  ) -> Bool {
    if let current = catalog.value {
      catalog = .loaded(
        harnessSetupCatalogApplying(catalog: current, hostId: hostID, harnesses: readiness))
    }
    let ready = readiness.first { $0.harness == harness }?.availability == .ready
    notice = ready ? readyNotice : pendingNotice
    return ready
  }
  /// Reads non-secret credential descriptors. A fresh result can serve another setup sheet.
  public func loadDetected(hostID: String) async { await loadDetected(hostID: hostID, now: .now) }
  func loadDetected(hostID: String, now: ContinuousClock.Instant) async {
    guard accountIsCurrent(), detected[hostID] != .loading else { return }
    if case .loaded = detected[hostID], let last = detectionTimes[hostID],
      last.duration(to: now) < .seconds(30)
    {
      return
    }
    let read = UUID()
    (detectionReads[hostID], detected[hostID]) = (read, .loading)
    defer {
      if detectionReads[hostID] == read {
        detectionReads[hostID] = nil
        if detected[hostID] == .loading { detected[hostID] = nil }
      }
    }
    let result: CreationLoad<[DetectedCredential]> = await .fetch {
      try await core.detectedCredentials(hostId: hostID)
    }
    guard accountIsCurrent(), detectionReads[hostID] == read else { return }
    if result.isLoaded { detectionTimes[hostID] = now }
    detected[hostID] = result
  }
  /// Clears the last write's failure and notice (the sheet closed).
  public func dismissMessages() { (error, notice) = (nil, nil) }
  /// Applies what a sign-in, sign-out, update or refresh reported for `hostID`.
  public func apply(_ snapshot: HarnessHostSnapshot, hostID: String) {
    (accountProbes[hostID], accountErrors[hostID]) = (nil, nil)
    guard let current = catalog.value else { return }
    let updated = harnessSetupCatalogApplyingSnapshot(
      catalog: current, hostId: hostID, snapshot: snapshot)
    if updated != current { catalog = .loaded(updated) }
  }
  /// The details of `harness` on `hostID`, once the catalog loaded.
  public func detail(harness: String, name: String, hostID: String) -> HarnessDetail? {
    catalog.value.flatMap {
      harnessDetail(catalog: $0, harness: harness, name: name, hostId: hostID)
    }
  }
  private func hostName(_ hostID: String) -> String {
    catalog.value?.hosts.first { $0.hostId == hostID }?.name ?? "the host"
  }
  private static func key(_ hostID: String, _ harness: String) -> String { "\(hostID)/\(harness)" }
  /// The key of a server's probe.
  public static func mcpToolsKey(_ hostID: String, _ harness: String, _ serverID: String) -> String
  { "\(hostID)/\(harness)/\(serverID)" }
  /// Probes `server`'s tools on `hostID` unless a probe answered or runs.
  public func loadMcpTools(_ server: InventoryMcpServer, harness: String, hostID: String) async {
    guard let family = harnessInventoryFamily(harness: harness) else { return }
    let key = Self.mcpToolsKey(hostID, harness, server.id)
    switch mcpTools[key] {
    case .loading, .loaded(.probed), .loaded(.routeMissing), .loaded(.hostOutdated): return
    default: break
    }
    await loadEntry(\.mcpTools, for: key) {
      try await $0.mcpServerTools(
        hostId: hostID, harness: family, server: server.name, plugin: server.plugin,
        sourceId: server.sourceId)
    }
  }
  /// Turns `server` on or off for Omnigent sessions of `harness` on `hostID`.
  public func setMcpServerEnabled(
    _ server: InventoryMcpServer, enabled: Bool, harness: String, hostID: String
  ) async {
    let key = Self.mcpToolsKey(hostID, harness, server.id)
    guard mcpSwitching[key] == nil else { return }
    (mcpSwitching[key], mcpSwitchError) = (enabled, nil)
    defer { mcpSwitching[key] = nil }
    do {
      _ = try await core.setMcpServerEnabled(hostId: hostID, server: server, enabled: enabled)
      await loadCatalog(harness: harness, hostID: hostID)
    } catch { mcpSwitchError = coreError(error) }
  }
}
/// Where fixing a harness stands, as the web's `HarnessFixDialog` phases.
public enum HarnessFixPhase: Equatable, Sendable {
  case idle
  case confirmSwitch(account: String?)
  case working(String)
  case deviceCode(HarnessLoginStart)
  case waitingForOtherSignIn
  case runCommand(String, stillNotReady: Bool)
  case managedGateway(stillNotReady: Bool)
  case needsSetup(String)
  case failed(String)
  case done(String)
}
/// Fixes one harness on one host beyond first setup.
@Observable public final class HarnessFixStore: CoreBackedStore {
  /// The flow's phase.
  public private(set) var phase: HarnessFixPhase = .idle
  /// A Check Again is in flight.
  public private(set) var isChecking = false
  /// The harness's startup command on each `host/harness`.
  public private(set) var startup: [String: CreationLoad<HarnessStartupRead>] = [:]
  @ObservationIgnored let core: ClientCore
  @ObservationIgnored private let setup: HarnessSetupStore
  @ObservationIgnored private let pollInterval: Duration
  @ObservationIgnored private var poll: Task<Void, Never>?
  @ObservationIgnored private var activeLogin: PendingLogin?
  @ObservationIgnored private var run = 0
  init(core: ClientCore, setup: HarnessSetupStore, pollInterval: Duration = .seconds(2)) {
    (self.core, self.setup, self.pollInterval) = (core, setup, pollInterval)
  }
  /// Starts fixing `harness` on `hostID` in `mode`.
  public func begin(_ mode: HarnessFixMode, detail: HarnessDetail, hostID: String) async {
    cancel()
    switch mode {
    case .switch: phase = .confirmSwitch(account: detail.account?.identity)
    case .update, .install: await install(detail: detail, hostID: hostID, updating: mode == .update)
    case .reconfigure:
      await beginSignIn(
        detail: detail, hostID: hostID, command: detail.personalLoginCommand,
        fallback: "Set up \(detail.name) on \(detail.hostName).")
    }
  }
  private func beginSignIn(
    detail: HarnessDetail, hostID: String, command: String?, fallback: String
  ) async {
    if detail.supportsDeviceLogin {
      await startDeviceLogin(detail: detail, hostID: hostID)
    } else if let command {
      phase = .runCommand(command, stillNotReady: false)
    } else {
      phase = .needsSetup(fallback)
    }
  }
  /// Shows the instructions for configuring a managed gateway on the host.
  public func beginManagedGateway() {
    cancel()
    phase = .managedGateway(stillNotReady: false)
  }
  /// Signs the host out, then signs in again.
  public func confirmSwitch(detail: HarnessDetail, hostID: String, email: String?) async {
    await runStep("Signing out of \(detail.name) on \(detail.hostName)\u{2026}") { id in
      let snapshot = try await core.signOutHarness(hostId: hostID, harness: detail.harness)
      guard id == run else { return }
      setup.apply(snapshot, hostID: hostID)
      let command = setup.catalog.value.flatMap {
        harnessPersonalLoginCommand(catalog: $0, harness: detail.harness, email: email)
      }
      await beginSignIn(
        detail: detail, hostID: hostID, command: command,
        fallback: "Sign in to \(detail.name) on \(detail.hostName).")
    }
  }
  /// Starts Codex's device sign-in and polls it until it finishes.
  public func startDeviceLogin(detail: HarnessDetail, hostID: String) async {
    await runStep("Starting sign-in on \(detail.hostName)\u{2026}") { id in
      let outcome = try await core.startHarnessLogin(hostId: hostID, harness: detail.harness)
      let loginID: String
      switch outcome {
      case .started(let login):
        loginID = login.loginId
        if id == run { phase = .deviceCode(login) }
      case .busy(let busyID):
        loginID = busyID
        if id == run { phase = .waitingForOtherSignIn }
      }
      guard id == run else {
        await cancelLogin(hostID: hostID, harness: detail.harness, loginID: loginID)
        return
      }
      activeLogin = PendingLogin(hostID: hostID, harness: detail.harness, id: loginID)
      poll = Task { [weak self] in
        await self?.pollLogin(loginID, detail: detail, hostID: hostID, run: id)
      }
    }
  }
  /// Asks the host to check the harness again after a command run there.
  public func checkAgain(detail: HarnessDetail, hostID: String) async {
    guard !isChecking else { return }
    isChecking = true
    defer { isChecking = false }
    await runStep { id in
      let snapshot = try await core.refreshHarnesses(hostId: hostID)
      guard id == run else { return }
      setup.apply(snapshot, hostID: hostID)
      if harnessSnapshotIsReady(snapshot: snapshot, harness: detail.harness) {
        phase = .done("\(detail.name) is ready on \(detail.hostName).")
      } else if case .runCommand(let command, _) = phase {
        phase = .runCommand(command, stillNotReady: true)
      } else if case .managedGateway = phase {
        phase = .managedGateway(stillNotReady: true)
      }
    }
  }
  /// Reads `harness`'s startup command on `hostID` once.
  public func loadStartup(harness: String, hostID: String, hostName: String) async {
    let key = "\(hostID)/\(harness)"
    guard startup[key] == nil else { return }
    await loadEntry(\.startup, for: key) {
      try await $0.harnessStartup(hostId: hostID, harness: harness, hostName: hostName)
    }
  }
  /// Stops the flow: stops polling and cancels a pending sign-in on the host.
  public func cancel() {
    run += 1
    poll?.cancel()
    poll = nil
    if let login = activeLogin {
      activeLogin = nil
      Task { await cancelLogin(hostID: login.hostID, harness: login.harness, loginID: login.id) }
    }
    setIfChanged(on: self, \.phase, to: .idle)
  }
  private func install(detail: HarnessDetail, hostID: String, updating: Bool) async {
    let working =
      updating
      ? "Updating \(detail.name) to the latest version on \(detail.hostName)\u{2026}"
      : "Installing \(detail.name) on \(detail.hostName)\u{2026}"
    await runStep(working) { id in
      let outcome = try await core.installHarnessReporting(hostId: hostID, harness: detail.harness)
      guard id == run else { return }
      setup.apply(outcome.snapshot, hostID: hostID)
      if harnessSnapshotIsReady(snapshot: outcome.snapshot, harness: detail.harness) {
        let version = outcome.version.map { " \($0)" } ?? ""
        phase = .done("\(detail.name)\(version) is ready on \(detail.hostName).")
      } else {
        phase = .needsSetup(
          "\(detail.name) was \(updating ? "updated" : "installed") but still needs to be set up on \(detail.hostName)."
        )
      }
    }
  }
  private func runStep(_ message: String? = nil, _ body: (Int) async throws -> Void) async {
    let id = message == nil ? run : nextRun()
    if let message { phase = .working(message) }
    do { try await body(id) } catch { fail(error, run: id) }
  }
  private func pollLogin(_ loginID: String, detail: HarnessDetail, hostID: String, run id: Int)
    async
  {
    while !Task.isCancelled, id == run {
      do {
        try await Task.sleep(for: pollInterval)
        let status = try await core.harnessLoginStatus(
          hostId: hostID, harness: detail.harness, loginId: loginID)
        guard id == run else { return }
        switch status.state {
        case .pending: continue
        case .succeeded:
          activeLogin = nil
          await finishLogin(status.snapshot, detail: detail, hostID: hostID, run: id)
        case .failed, .cancelled, .expired:
          activeLogin = nil
          phase = .failed(status.error ?? "The sign-in did not complete.")
        }
        return
      } catch is CancellationError { return } catch {
        activeLogin = nil
        fail(error, run: id)
        return
      }
    }
  }
  private func finishLogin(
    _ reported: HarnessHostSnapshot, detail: HarnessDetail, hostID: String, run id: Int
  ) async {
    var snapshot = reported
    if snapshot.harnesses == nil {
      do { snapshot = try await core.refreshHarnesses(hostId: hostID) } catch {
        fail(error, run: id)
        return
      }
    }
    guard id == run else { return }
    setup.apply(snapshot, hostID: hostID)
    let identity = setup.detail(harness: detail.harness, name: detail.name, hostID: hostID)?
      .account?.identity
    phase = .done(
      "\(detail.name) is ready on \(detail.hostName)."
        + (identity.map { " Signed in as \($0)." } ?? ""))
  }
  private func cancelLogin(hostID: String, harness: String, loginID: String) async {
    do {
      try await core.cancelHarnessLogin(hostId: hostID, harness: harness, loginId: loginID)
    } catch {
      Self.logger.error("Cancelling sign-in \(loginID) failed: \(coreError(error).message)")
    }
  }
  private func nextRun() -> Int {
    poll?.cancel()
    (poll, run) = (nil, run + 1)
    return run
  }
  private func fail(_ error: any Error, run id: Int) {
    if id == run { phase = .failed(coreError(error).message) }
  }
  private static let logger = Logger(subsystem: "ai.omnigent", category: "harness-fix")
}
private struct PendingLogin {
  let hostID: String
  let harness: String
  let id: String
}
extension ConnectionStore {
  /// Harness setup for this server: a new store each time a setup sheet or Settings opens.
  public func harnessSetup() -> HarnessSetupStore? {
    guard let core else { return nil }
    let accountID = connectedServer?.accountId
    return HarnessSetupStore(core: core) {
      accountID != nil && self.connectedServer?.accountId == accountID
    }
  }
  /// Fixes for harnesses beyond setup, over `setup`'s catalog.
  public func harnessFix(setup: HarnessSetupStore) -> HarnessFixStore? {
    core.map { HarnessFixStore(core: $0, setup: setup) }
  }
}
