public import Foundation
public import Observation
public import OmnigentCoreFFI

/// One load the new-session form waits for.
public enum CreationLoad<Value: Sendable & Equatable>: Equatable, Sendable {
  case idle
  case loading
  case loaded(Value)
  case failed(CoreError)

  /// The loaded value.
  public var value: Value? {
    if case .loaded(let value) = self { return value }
    return nil
  }
}

/// Where a creation request stands.
public enum CreationPhase: Equatable, Sendable {
  case editing
  case creating
  case failed(CoreError)
  case uncertain(CoreError)
  case created(sessionID: String, firstMessageError: CoreError?)
}

/// The new-session form.
@Observable
public final class CreationStore {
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
    switch phase {
    case .creating, .uncertain: false
    case .editing, .failed, .created: true
    }
  }

  /// Loads the hosts and agents.
  public func loadCatalog() async {
    await loadSlot(on: self, \.catalog) { try await core.creationCatalog() }
  }

  /// Reloads the catalog with what's on screen left in place until the answer arrives.
  public func refreshCatalog() async { catalog = await .fetch { try await core.creationCatalog() } }

  /// The host or agent changed: loads the host's folders and the agent's models on it.
  public func selectionChanged(
    _ selection: CreationSelection, sandbox: NewSandboxChoice? = nil
  ) async {
    selectionGeneration += 1
    let generation = selectionGeneration
    workspaces = .loading
    models = .loading
    let folders: CreationLoad<[CreationWorkspace]> = await .fetch {
      sandbox == nil ? try await core.creationWorkspaces(hostId: selection.hostId) : []
    }
    guard generation == selectionGeneration else { return }
    workspaces = folders
    let advertised: CreationLoad<[ModelChoice]> = await .fetch {
      try await offeredModels(selection, sandbox)
    }
    guard generation == selectionGeneration else { return }
    models = advertised
  }

  private func offeredModels(
    _ selection: CreationSelection, _ sandbox: NewSandboxChoice?
  ) async throws -> [ModelChoice] {
    guard let sandbox else {
      return try await core.creationModels(agentId: selection.agentId, hostId: selection.hostId)
    }
    // A server that names no provider previews no models.
    guard let provider = sandbox.provider, !selection.agentId.isEmpty else { return [] }
    return try await core.sandboxCreationModels(agentId: selection.agentId, provider: provider)
  }

  /// The folder changed: loads its repository's worktrees on `hostID`.
  public func folderChanged(hostID: String, path: String) async {
    let trimmed = path.trimmingCharacters(in: .whitespaces)
    guard trimmed.hasPrefix("/"), !hostID.isEmpty else {
      worktreeGeneration += 1
      worktrees = .idle
      return
    }
    await loadSlot(on: self, \.worktrees, generation: \.worktreeGeneration) {
      try await core.hostWorktrees(hostId: hostID, path: trimmed)
    }
  }

  /// `project`'s stored new-session defaults (Project settings), to fill in the form.
  public func projectSettings(_ project: ProjectSummary) async -> Result<
    ProjectSettings, CoreError
  > {
    await coreResult { try await core.projectSettings(project: project) }
  }

  private func runCreation(_ body: () async throws -> Void) async {
    guard canCreate else { return }
    phase = .creating
    do { try await body() } catch {
      let error = coreError(error)
      phase = error.isDeliveryUncertain ? .uncertain(error) : .failed(error)
    }
  }

  private func created(_ sessionID: String, pending: String? = nil, error: CoreError? = nil) {
    pendingFirstMessage = pending
    phase = .created(sessionID: sessionID, firstMessageError: error)
  }

  private func finishFirstMessage(sessionID: String, text: String) async {
    do {
      try await sendWithAttachments(sessionID: sessionID, text: text)
      created(sessionID)
    } catch {
      created(sessionID, pending: text, error: coreError(error))
    }
  }

  func create(firstMessage: String, _ calls: CreationCalls) async {
    if case .created(_, .some) = phase {
      pendingFirstMessage = firstMessage
      await retryFirstMessage()
      return
    }
    let text = firstMessage.trimmed
    await runCreation {
      if !attachments.isEmpty {
        let receipt = try await calls.forMessage(core)
        pendingFirstMessage = firstMessage
        await finishFirstMessage(sessionID: receipt.sessionId, text: firstMessage)
      } else if text.isEmpty {
        created(try await calls.bare(core).sessionId)
      } else {
        let createdSession = try await calls.andSend(core)
        switch createdSession.firstMessage {
        case .sent(let sent):
          showFirstMessage(firstMessage, sent: sent, sessionID: createdSession.receipt.sessionId)
          created(createdSession.receipt.sessionId)
        case .failed(let error):
          created(createdSession.receipt.sessionId, pending: firstMessage, error: error)
        }
      }
    }
  }

  /// Creates a session for `selection`'s agent.
  public func createInSandbox(
    _ selection: CreationSelection, target: SandboxTarget, title: String,
    firstMessage: String = ""
  ) async {
    await createThenSend(firstMessage: firstMessage) {
      let receipt = try await $0.createSandboxSession(
        selection: selection, target: target, title: title)
      return (receipt.sessionId, nil)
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

  private func showFirstMessage(_ text: String, sent: MessageSent, sessionID: String) {
    let store = conversation?(sessionID)
    store?.messageAccepted(store?.showSending(text), sent)
  }

  private func sendWithAttachments(sessionID: String, text: String) async throws {
    let store = conversation?(sessionID)
    let composer =
      store?.composer ?? uploadComposer ?? ComposerStore(sessionID: sessionID, core: core)
    uploadComposer = composer
    let pendingRow = store?.showSending(
      text, attachments: attachments.map(PendingMessages.attachment))
    do {
      for attachment in attachments {
        guard attachments.contains(where: { $0.id == attachment.id }) else { continue }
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
    guard case .created(let sessionID, .some) = phase, let text = pendingFirstMessage else {
      return
    }
    phase = .creating
    await finishFirstMessage(sessionID: sessionID, text: text)
  }

  /// The user checked Sessions after an uncertain creation; another creation may start.
  public func acknowledgeUncertain() { if case .uncertain = phase { phase = .editing } }

  /// Returns the form to editing after a failure or a finished creation.
  public func reset() {
    guard phase != .creating else { return }
    if case .uncertain = phase { return }
    // Files of a created session stay in its composer; they don't belong to the next one.
    if case .created = phase {
      attachments = []
      stagedItems = [:]
      uploadComposer = nil
    }
    pendingFirstMessage = nil
    phase = .editing
  }
  // MARK: - Attachments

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
    await coreResult { try await core.hostDirectory(hostId: hostID, path: path) }
  }

  /// The worktrees of the repository at `path` on `hostID`; empty when it isn't one.
  public func worktrees(hostID: String, path: String) async -> Result<[HostWorktree], CoreError> {
    await coreResult { try await core.hostWorktrees(hostId: hostID, path: path) }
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
        },
        bare: { try await $0.createSession(selection: selection, title: title) },
        andSend: {
          try await $0.createSessionAndSend(selection: selection, title: title, text: firstMessage)
        }))
  }

  // MARK: - Custom Agent

  /// Creates a session running the unsaved custom agent `draft`, starts it on `selection`'s host.
  public func create(
    agent draft: AgentDraft, _ selection: CreationSelection, firstMessage: String
  ) async {
    await createThenSend(firstMessage: firstMessage) { core in
      let created = try await core.createSessionWithAgent(
        draft: draft, selection: selection, title: "")
      let error: CoreError? = if case .failed(let error) = created.launch { error } else { nil }
      return (created.receipt.sessionId, error)
    }
  }

  // MARK: - MCP

  /// Reads the MCP registry's services once the catalog says the server has one.
  public func loadMcpServices() async {
    guard catalog.value?.mcpRegistry == true else {
      mcpServices = .idle
      return
    }
    await loadSlot(on: self, \.mcpServices, options: .keepExisting) { try await core.mcpServices() }
  }

  /// Reads the composer's source session fresh, for its title, host, folder and branch.
  public func nestedSource(_ sessionID: String) async -> Result<SessionSummary, CoreError> {
    await coreResult { try await core.nestedSource(sessionId: sessionID) }
  }

  /// Creates a nested agent beside `source` on `selection`'s host.
  public func createNested(
    _ selection: CreationSelection, beside source: NestedSource, title: String,
    firstMessage: String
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
    let request = source.request
    await createThenSend(firstMessage: firstMessage) {
      let receipt = try await $0.createNestedSandboxSession(
        selection: selection, target: target, request: request, title: title)
      return (receipt.sessionId, nil)
    }
  }

  /// A fresh token for one nested create: 32 lowercase hex digits, as the web makes them.
  public static func newCreateToken() -> String {
    UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
  }

  /// Why `selection` cannot be created now, or `nil` when it can.
  public func unavailableReason(_ selection: CreationSelection) -> String? {
    guard let catalog = catalog.value else { return "The host and agent list has not loaded." }
    return creationValidationError(
      catalog: catalog, selection: selection, models: models.value ?? [])
  }

  /// Why a nested agent on `selection`'s host cannot be created now.
  public func nestedUnavailableReason(
    _ selection: CreationSelection, sourceHostID: String?
  ) -> String? {
    guard let catalog = catalog.value else { return "The host and agent list has not loaded." }
    return nestedCreationValidationError(
      catalog: catalog, selection: selection, models: models.value ?? [],
      sourceHostId: sourceHostID)
  }

  /// Shows the provisional row of the composer `key` beside `source`, or updates it.
  public func openNestedDraft(key: String, source: SessionSummary, token: String) {
    if let index = nestedDrafts.firstIndex(where: { $0.key == key }) {
      nestedDrafts[index].source = source
      nestedDrafts[index].token = token
      return
    }
    nestedDrafts.append(
      NestedSessionDraft(
        key: key, source: source, token: token,
        createdAt: Int64(Date().timeIntervalSince1970)))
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

// MARK: - Supporting Types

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
    self.sessionID = sessionID
    self.hostID = hostID
    self.token = token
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
