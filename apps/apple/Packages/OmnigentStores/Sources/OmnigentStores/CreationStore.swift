public import Foundation
public import Observation
public import OmnigentCoreFFI

/// One load the new-session form waits for.
public enum CreationLoad<Value: Sendable & Equatable>: Equatable, Sendable {
  /// Not requested.
  case idle
  /// In flight.
  case loading
  /// Loaded.
  case loaded(Value)
  /// Failed.
  case failed(CoreError)

  /// The loaded value.
  public var value: Value? {
    if case .loaded(let value) = self { return value }
    return nil
  }
}

/// Where a creation request stands.
public enum CreationPhase: Equatable, Sendable {
  /// Editing the form.
  case editing
  /// The request is in flight.
  case creating
  /// The server rejected it, or the selection is unavailable; nothing was created.
  case failed(CoreError)
  /// The server may have created the session, but confirmation was lost. Creation stays
  /// blocked until ``CreationStore/acknowledgeUncertain()``: it is never retried automatically.
  case uncertain(CoreError)
  /// Created. When the first message failed, retry it with ``CreationStore/retryFirstMessage()``,
  /// which sends to the created session and never creates another.
  case created(sessionID: String, firstMessageError: CoreError?)
}

/// The new-session form: the catalog, the selected host's folders and models, validation by
/// the core, and one creation at a time that is never repeated.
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
  /// The server-configured MCP services a session can start with, where the catalog says the
  /// server has the registry (``loadMcpServices()``).
  public internal(set) var mcpServices: CreationLoad<[McpServiceRecord]> = .idle
  /// The request state.
  public private(set) var phase: CreationPhase = .editing
  /// Files to send with the first message.
  public internal(set) var attachments: [PendingAttachment] = []
  /// The project the sidebar's "New session in project" chose: the new session is filed there
  /// and the form takes its defaults. The form clears it once read.
  public var pendingProject: ProjectSummary?
  /// The project the open New session page files into, for the sidebar's row in its folder.
  public var composingProject: ProjectSummary?
  /// Composer text kept per Add nested agent source, and under `""` a draft handed to the next
  /// new session's page ("Continue in a new session").
  public var composerDrafts: [String: String] = [:]
  /// A saved workflow the next new session's page runs or plans, handed from the Workflows page.
  public var workflowLaunch: WorkflowLaunch?
  /// The provisional sidebar rows of the open Add nested agent composers.
  public internal(set) var nestedDrafts: [NestedSessionDraft] = []

  /// The conversation of a new session, to show its first message as soon as it is sent.
  @ObservationIgnored var conversation: (@MainActor (String) -> ConversationStore?)?

  let core: ClientCore
  private var pendingFirstMessage: String?
  /// Files already added to the created session's draft, so a retry doesn't add them twice.
  private var stagedItems: [UUID: UInt64] = [:]
  private var uploadComposer: ComposerStore?
  private var selectionGeneration = 0
  private var worktreeGeneration = 0

  init(core: ClientCore) {
    self.core = core
  }

  /// Whether a creation can start now (none in flight, none unacknowledged as uncertain).
  public var canCreate: Bool {
    switch phase {
    case .creating, .uncertain: false
    case .editing, .failed, .created: true
    }
  }

  /// Loads the hosts and agents.
  public func loadCatalog() async {
    catalog = .loading
    do {
      catalog = .loaded(try await core.creationCatalog())
    } catch {
      catalog = .failed(coreError(error))
    }
  }

  /// Reloads the catalog with what's on screen left in place until the answer arrives.
  public func refreshCatalog() async {
    do {
      catalog = .loaded(try await core.creationCatalog())
    } catch {
      catalog = .failed(coreError(error))
    }
  }

  /// The host or agent changed: loads the host's folders and the agent's models on it. On a new
  /// sandbox, which has no folders and no host to ask, the models are its provider's preview
  /// for the agent. A newer selection supersedes an older one's results.
  /// - Parameters:
  ///   - selection: The current selection.
  ///   - sandbox: The new sandbox the session starts on, when it does.
  public func selectionChanged(
    _ selection: CreationSelection, sandbox: NewSandboxChoice? = nil
  ) async {
    selectionGeneration += 1
    let generation = selectionGeneration
    workspaces = .loading
    models = .loading
    let folders: CreationLoad<[CreationWorkspace]>
    do {
      folders = .loaded(
        sandbox == nil ? try await core.creationWorkspaces(hostId: selection.hostId) : [])
    } catch {
      folders = .failed(coreError(error))
    }
    guard generation == selectionGeneration else { return }
    workspaces = folders
    let advertised: CreationLoad<[ModelChoice]>
    do {
      advertised = .loaded(try await offeredModels(selection, sandbox))
    } catch {
      advertised = .failed(coreError(error))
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

  /// The folder changed: loads its repository's worktrees on `hostID`. A newer folder supersedes
  /// an older one's result; an empty folder clears them.
  /// - Parameters:
  ///   - hostID: The host.
  ///   - path: The folder.
  public func folderChanged(hostID: String, path: String) async {
    worktreeGeneration += 1
    let generation = worktreeGeneration
    let trimmed = path.trimmingCharacters(in: .whitespaces)
    guard trimmed.hasPrefix("/"), !hostID.isEmpty else {
      worktrees = .idle
      return
    }
    worktrees = .loading
    let result: CreationLoad<[HostWorktree]>
    do {
      result = .loaded(try await core.hostWorktrees(hostId: hostID, path: trimmed))
    } catch {
      result = .failed(coreError(error))
    }
    guard generation == worktreeGeneration else { return }
    worktrees = result
  }

  /// `project`'s stored new-session defaults (Project settings), to fill in the form.
  /// - Parameter project: The project.
  /// - Returns: The defaults, or why they could not be read.
  public func projectSettings(_ project: ProjectSummary) async -> Result<
    ProjectSettings, CoreError
  > {
    do {
      return .success(try await core.projectSettings(project: project))
    } catch {
      return .failure(coreError(error))
    }
  }

  /// Creates the session with `calls`, then sends `firstMessage` to it when it is not blank.
  /// Creation is never retried: an unclear outcome becomes ``CreationPhase/uncertain(_:)``.
  /// Staged files are uploaded to the new session and sent with the first message.
  func create(firstMessage: String, _ calls: CreationCalls) async {
    if case .created(_, .some) = phase {
      pendingFirstMessage = firstMessage
      await retryFirstMessage()
      return
    }
    guard canCreate else { return }
    phase = .creating
    let text = firstMessage.trimmingCharacters(in: .whitespacesAndNewlines)
    do {
      if !attachments.isEmpty {
        let receipt = try await calls.forMessage(core)
        pendingFirstMessage = firstMessage
        do {
          try await sendWithAttachments(sessionID: receipt.sessionId, text: firstMessage)
          phase = .created(sessionID: receipt.sessionId, firstMessageError: nil)
        } catch {
          phase = .created(sessionID: receipt.sessionId, firstMessageError: coreError(error))
        }
      } else if text.isEmpty {
        let receipt = try await calls.bare(core)
        pendingFirstMessage = nil
        phase = .created(sessionID: receipt.sessionId, firstMessageError: nil)
      } else {
        let created = try await calls.andSend(core)
        switch created.firstMessage {
        case .sent(let sent):
          pendingFirstMessage = nil
          showFirstMessage(firstMessage, sent: sent, sessionID: created.receipt.sessionId)
          phase = .created(sessionID: created.receipt.sessionId, firstMessageError: nil)
        case .failed(let error):
          pendingFirstMessage = firstMessage
          phase = .created(sessionID: created.receipt.sessionId, firstMessageError: error)
        }
      }
    } catch {
      let error = coreError(error)
      phase = error.isDeliveryUncertain ? .uncertain(error) : .failed(error)
    }
  }

  /// Creates a session for `selection`'s agent, effort and approval mode on a new sandbox the
  /// server provisions as `target` describes (provider, profile, repositories). Like
  /// ``create(_:title:firstMessage:)`` it is never retried; the sandbox registers after the
  /// session exists.
  /// - Parameters:
  ///   - selection: The agent and run configuration; its host and workspace are not used.
  ///   - target: The sandbox.
  ///   - title: The session name; may be empty.
  ///   - firstMessage: Sent once the session exists; may be empty.
  public func createInSandbox(
    _ selection: CreationSelection, target: SandboxTarget, title: String,
    firstMessage: String = ""
  ) async {
    await createThenSend(firstMessage: firstMessage) { core in
      let receipt = try await core.createSandboxSession(
        selection: selection, target: target, title: title)
      return (receipt.sessionId, nil)
    }
  }

  /// Runs `create`, then sends `firstMessage` (when not blank) to the session it made. A failed
  /// send, or a start `create` reports as failed, leaves the session created with the error;
  /// creation is never repeated.
  func createThenSend(
    firstMessage: String,
    _ create: (ClientCore) async throws -> (sessionID: String, startError: CoreError?)
  ) async {
    guard canCreate else { return }
    phase = .creating
    do {
      let (sessionID, startError) = try await create(core)
      if let startError {
        pendingFirstMessage = firstMessage
        phase = .created(sessionID: sessionID, firstMessageError: startError)
        return
      }
      let text = firstMessage.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !text.isEmpty else {
        pendingFirstMessage = nil
        phase = .created(sessionID: sessionID, firstMessageError: nil)
        return
      }
      pendingFirstMessage = firstMessage
      let store = conversation?(sessionID)
      let pendingRow = store?.showSending(firstMessage)
      phase = .created(sessionID: sessionID, firstMessageError: nil)
      do {
        // The session isn't open yet, so this can't wait for its live stream.
        let sent = try await core.sendFirstMessage(sessionId: sessionID, text: firstMessage)
        store?.messageAccepted(pendingRow, sent)
        pendingFirstMessage = nil
      } catch {
        store?.messageNotSent(pendingRow)
        phase = .created(sessionID: sessionID, firstMessageError: coreError(error))
      }
    } catch {
      let error = coreError(error)
      phase = error.isDeliveryUncertain ? .uncertain(error) : .failed(error)
    }
  }

  /// Opens the session with its accepted first message on show: the conversation hydrates after
  /// this, and the server's echo can take seconds longer.
  private func showFirstMessage(_ text: String, sent: MessageSent, sessionID: String) {
    let store = conversation?(sessionID)
    store?.messageAccepted(store?.showSending(text), sent)
  }

  /// Uploads the files still staged to `sessionID`, then sends `text` with them. Each file
  /// leaves the form once uploaded, so a retry resumes with the ones that failed.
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
    do {
      try await sendWithAttachments(sessionID: sessionID, text: text)
      phase = .created(sessionID: sessionID, firstMessageError: nil)
    } catch {
      phase = .created(sessionID: sessionID, firstMessageError: coreError(error))
    }
  }

  /// The user checked Sessions after an uncertain creation; another creation may start.
  public func acknowledgeUncertain() {
    if case .uncertain = phase { phase = .editing }
  }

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
}

extension CreationStore {
  // MARK: - Attachments

  /// Stages a file for the first message.
  public func stageAttachment(_ attachment: PendingAttachment) {
    attachments.append(attachment)
  }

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
    if let item = stagedItems.removeValue(forKey: id) {
      uploadComposer?.removeAttachment(item)
    }
    attachments.removeAll { $0.id == id }
  }

  /// The transfer state of a file after its session was created.
  public func attachmentStatus(_ id: UUID) -> UploadStatus? {
    guard let item = stagedItems[id] else { return nil }
    return uploadComposer?.attachments.items.first { $0.id == item }?.status
  }

  /// Takes every staged file away, for a composer that keeps them while it is not shown.
  /// - Returns: The files, in the order they were staged.
  public func takeAttachments() -> [PendingAttachment] {
    defer { attachments = [] }
    return attachments
  }

  /// Stages files a composer kept, after any staged now.
  /// - Parameter kept: The files.
  public func restoreAttachments(_ kept: [PendingAttachment]) {
    attachments += kept
  }
}

// MARK: - Calls

/// The core calls one creation makes, by what goes with it.
struct CreationCalls {
  /// Creates the session for a first message sent next, after its attachments upload.
  let forMessage: (ClientCore) async throws -> CreationReceipt
  /// Creates the session with no first message.
  let bare: (ClientCore) async throws -> CreationReceipt
  /// Creates the session and sends the first message.
  let andSend: (ClientCore) async throws -> CreatedSession
}

extension CreationStore {
  /// The directories in `path` on `hostID` (its home when `nil`), for the folder browser.
  /// - Parameters:
  ///   - hostID: The host.
  ///   - path: An absolute folder, or `nil` for the home folder.
  /// - Returns: The listing, or why it could not be read.
  public func directory(hostID: String, path: String?) async -> Result<
    HostDirectoryListing, CoreError
  > {
    do {
      return .success(try await core.hostDirectory(hostId: hostID, path: path))
    } catch {
      return .failure(coreError(error))
    }
  }

  /// The worktrees of the repository at `path` on `hostID`; empty when it isn't one.
  /// - Parameters:
  ///   - hostID: The host.
  ///   - path: An absolute folder.
  /// - Returns: The worktrees, or why they could not be read.
  public func worktrees(hostID: String, path: String) async -> Result<[HostWorktree], CoreError> {
    do {
      return .success(try await core.hostWorktrees(hostId: hostID, path: path))
    } catch {
      return .failure(coreError(error))
    }
  }

  /// Leaves `text` in a created session's composer instead of sending it, as a planning chat's
  /// prompt waits there for the user (web `sideChatDrafts`).
  public func leaveDraft(_ text: String, inSession sessionID: String) {
    conversation?(sessionID)?.composer.text = text
  }

  /// Creates the session, then sends `firstMessage` to it when it is not blank. Creation is
  /// never retried: an unclear outcome becomes ``CreationPhase/uncertain(_:)``. Staged files
  /// are uploaded to the new session and sent with the first message.
  /// - Parameters:
  ///   - selection: Host, agent, workspace and model.
  ///   - title: The session name; may be empty.
  ///   - firstMessage: The first message; may be empty.
  public func create(_ selection: CreationSelection, title: String, firstMessage: String) async {
    await create(
      firstMessage: firstMessage,
      CreationCalls(
        forMessage: { core in
          try await core.createSessionForMessage(
            selection: selection, title: title, text: firstMessage)
        },
        bare: { core in try await core.createSession(selection: selection, title: title) },
        andSend: { core in
          try await core.createSessionAndSend(
            selection: selection, title: title, text: firstMessage)
        }))
  }
}

extension CreationStore {
  // MARK: - Custom Agent

  /// Creates a session running the unsaved custom agent `draft` (uploaded with the session, as
  /// the web does), starts it on `selection`'s host, then sends `firstMessage`. A start that
  /// failed leaves the session created with that error and the message unsent.
  /// - Parameters:
  ///   - draft: The agent form.
  ///   - selection: Host, workspace and worktree; its agent is not used.
  ///   - firstMessage: Sent once the session runs; may be empty.
  public func create(
    agent draft: AgentDraft, _ selection: CreationSelection, firstMessage: String
  ) async {
    await createThenSend(firstMessage: firstMessage) { core in
      let created = try await core.createSessionWithAgent(
        draft: draft, selection: selection, title: "")
      if case .failed(let error) = created.launch {
        return (created.receipt.sessionId, error)
      }
      return (created.receipt.sessionId, nil)
    }
  }

  // MARK: - MCP

  // The server-configured MCP services a new session can start with (the web's
  // `useMcpRegistryCatalog`).
  /// Reads the MCP registry's services once the catalog says the server has one; a server
  /// without it leaves them idle. A list already read stays shown while it reloads.
  public func loadMcpServices() async {
    guard catalog.value?.mcpRegistry == true else {
      mcpServices = .idle
      return
    }
    if mcpServices.value == nil { mcpServices = .loading }
    do {
      mcpServices = .loaded(try await core.mcpServices())
    } catch {
      mcpServices = .failed(coreError(error))
    }
  }
}

// MARK: - Nested

/// The session an Add nested agent create starts beside, and the create's own token.
public struct NestedSource: Equatable, Sendable {
  /// The source session.
  public var sessionID: String
  /// Its host: its sandbox may be reused, and the server's policy always allows it.
  public var hostID: String?
  /// This create's `omnigent.client_create_token`, which ties the provisional row to the row the
  /// server sends.
  public var token: String

  /// Creates a source.
  /// - Parameters:
  ///   - sessionID: The source session.
  ///   - hostID: Its host.
  ///   - token: A fresh token for this create.
  public init(sessionID: String, hostID: String?, token: String) {
    self.sessionID = sessionID
    self.hostID = hostID
    self.token = token
  }

  /// The core's request fields.
  var request: NestedRequest {
    NestedRequest(sourceId: sessionID, sourceHostId: hostID, clientToken: token)
  }
}

extension CreationStore {
  /// Reads the composer's source session fresh, for its title, host, folder and branch.
  /// - Parameter sessionID: The source session.
  /// - Returns: The session, or why it could not be read.
  public func nestedSource(_ sessionID: String) async -> Result<SessionSummary, CoreError> {
    do {
      return .success(try await core.nestedSource(sessionId: sessionID))
    } catch {
      return .failure(coreError(error))
    }
  }

  /// Creates a nested agent beside `source` on `selection`'s host, then sends `firstMessage` as
  /// ``create(_:title:firstMessage:)`` does: the session opens as soon as it exists, and
  /// creation is never repeated.
  /// - Parameters:
  ///   - selection: Host, agent, folder and model; its project is never sent.
  ///   - source: The source session and this create's token.
  ///   - title: The session name; may be empty.
  ///   - firstMessage: The first message; may be empty.
  public func createNested(
    _ selection: CreationSelection, beside source: NestedSource, title: String,
    firstMessage: String
  ) async {
    let request = source.request
    await create(
      firstMessage: firstMessage,
      CreationCalls(
        forMessage: { core in
          try await core.createNestedSession(
            selection: selection, request: request, title: title, firstMessage: firstMessage)
        },
        bare: { core in
          try await core.createNestedSession(
            selection: selection, request: request, title: title, firstMessage: nil)
        },
        andSend: { core in
          try await core.createNestedSessionAndSend(
            selection: selection, request: request, title: title, text: firstMessage)
        }))
  }

  /// Creates a nested agent beside `source` on a new sandbox as `target` describes, then sends
  /// `firstMessage` once it exists, as ``createInSandbox(_:target:title:firstMessage:)`` does.
  /// - Parameters:
  ///   - selection: The agent and run configuration; its host and folder are not used.
  ///   - target: The sandbox.
  ///   - source: The source session and this create's token.
  ///   - title: The session name; may be empty.
  ///   - firstMessage: Sent once the session exists; may be empty.
  public func createNestedInSandbox(
    _ selection: CreationSelection, target: SandboxTarget, beside source: NestedSource,
    title: String, firstMessage: String
  ) async {
    let request = source.request
    await createThenSend(firstMessage: firstMessage) { core in
      let receipt = try await core.createNestedSandboxSession(
        selection: selection, target: target, request: request, title: title)
      return (receipt.sessionId, nil)
    }
  }

  /// A fresh token for one nested create: 32 lowercase hex digits, as the web makes them.
  public static func newCreateToken() -> String {
    UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
  }
}

// MARK: - Validation

/// The new sandbox a session starts on, as far as reading its choices goes.
public struct NewSandboxChoice: Hashable, Sendable {
  /// The sandbox's provider; `nil` when the server names none.
  public var provider: String?

  /// Creates a choice.
  /// - Parameter provider: The provider.
  public init(provider: String?) {
    self.provider = provider
  }
}

extension CreationStore {
  /// Why `selection` cannot be created now (the core's validation against the loaded catalog
  /// and models), or `nil` when it can.
  /// - Parameter selection: The selection.
  /// - Returns: The reason to show.
  public func unavailableReason(_ selection: CreationSelection) -> String? {
    guard let catalog = catalog.value else { return "The host and agent list has not loaded." }
    return creationValidationError(
      catalog: catalog, selection: selection, models: models.value ?? [])
  }

  /// Why a nested agent on `selection`'s host cannot be created now: the capability, the
  /// server's destination policy, then the checks of ``unavailableReason(_:)`` with the source's
  /// own sandbox host allowed.
  /// - Parameters:
  ///   - selection: The selection.
  ///   - sourceHostID: The source session's host.
  /// - Returns: The reason to show, or `nil` when it can be created.
  public func nestedUnavailableReason(
    _ selection: CreationSelection, sourceHostID: String?
  ) -> String? {
    guard let catalog = catalog.value else { return "The host and agent list has not loaded." }
    return nestedCreationValidationError(
      catalog: catalog, selection: selection, models: models.value ?? [],
      sourceHostId: sourceHostID)
  }
}

// MARK: - NestedSessionDraft

/// The provisional sidebar row of an open Add nested agent composer (the web's nested session
/// draft): the last member of its source's family until the real session takes its place.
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

  /// The row's id: the composer's key, then the created session's, so the row the server sends
  /// for it takes the draft's place under the same identity.
  public var id: String { createdSessionID ?? key }

  /// Whether `session` is the server's row for this draft: the created session, or a row that
  /// carries the token of the create in flight.
  public func isReplaced(by session: SessionSummary) -> Bool {
    session.id == createdSessionID || session.clientCreateToken == token
  }
}

extension CreationStore {
  /// Shows the provisional row of the composer `key` beside `source`, or updates it.
  /// - Parameters:
  ///   - key: The composer's key.
  ///   - source: The source session.
  ///   - token: The token its next create carries.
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
    guard let index = nestedDrafts.firstIndex(where: { $0.key == key }) else { return }
    nestedDrafts[index].createdSessionID = sessionID
  }

  /// The composer `key` left: a row whose session was never created goes with it.
  public func closeNestedDraft(key: String) {
    nestedDrafts.removeAll { $0.key == key && $0.createdSessionID == nil }
  }

  /// Drops the rows the list now shows for real (the created session with its family, or a row
  /// carrying a draft's token), and those whose source was archived before anything was created.
  /// - Parameter listed: Looks a session up in the list.
  public func retireNestedDrafts(listed: (String) -> SessionSummary?) {
    nestedDrafts.removeAll { draft in
      if let created = draft.createdSessionID {
        return listed(created)?.family != nil
      }
      return listed(draft.source.id)?.isArchived == true
    }
  }
}
