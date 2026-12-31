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
  /// The provisional sidebar rows of the open Add nested agent composers.
  public internal(set) var nestedDrafts: [NestedSessionDraft] = []
  @ObservationIgnored var conversation: (@MainActor (String) -> ConversationStore?)?
  let core: ClientCore
  private struct ModelsCacheKey: Hashable {
    let hostID: String
    let sandboxProvider: String?
    let targetID: String
  }
  /// Most recent submission token claimed on this store, so only the submitting screen handles completion.
  @ObservationIgnored public private(set) var lastSubmissionToken: UInt64?
  private var pendingFirstMessage: String?
  private var stagedItems: [UUID: UInt64] = [:]
  private var uploadComposer: ComposerStore?
  private var selectionGeneration = 0
  private var worktreeGeneration = 0
  @ObservationIgnored private var catalogGeneration: UInt64 = 0
  @ObservationIgnored private var workspacesCache: [String: [CreationWorkspace]] = [:]
  @ObservationIgnored private var modelsCache: [ModelsCacheKey: [ModelChoice]] = [:]
  @ObservationIgnored private var worktreesCache: [String: [HostWorktree]] = [:]
  @ObservationIgnored private var inFlightWorkspaces:
    [String: Task<Load<[CreationWorkspace]>, Never>] = [:]
  @ObservationIgnored private var inFlightModels:
    [ModelsCacheKey: Task<Load<[ModelChoice]>, Never>] = [:]
  @ObservationIgnored private var selectionWorkspacesTask: Task<Void, Never>?
  @ObservationIgnored private var selectionModelsTask: Task<Void, Never>?
  @ObservationIgnored private var catalogLoadTask: Task<Void, Never>?
  @ObservationIgnored private var mcpLoadTask: Task<Void, Never>?
  @ObservationIgnored private var nextSubmissionToken: UInt64 = 0
  @ObservationIgnored private var activeSubmissionToken: UInt64?
  init(core: ClientCore) { self.core = core }
  var canCreate: Bool {
    guard activeSubmissionToken == nil else { return false }
    switch phase {
    case .creating, .uncertain, .created(_, nil): return false
    case .editing, .failed, .created(_, .some): return true
    }
  }
  /// Synchronously claims a creation submission so rapid repeat clicks cannot spawn duplicate sessions.
  @discardableResult
  public func claimSubmission() -> UInt64? {
    guard canCreate else { return nil }
    nextSubmissionToken &+= 1
    let token = nextSubmissionToken
    activeSubmissionToken = token
    lastSubmissionToken = token
    if case .created(_, .some) = phase { return token }
    phase = .creating
    return token
  }
  private func invalidateSelectionCaches() {
    catalogGeneration &+= 1
    workspacesCache.removeAll(keepingCapacity: true)
    modelsCache.removeAll(keepingCapacity: true)
    worktreesCache.removeAll(keepingCapacity: true)
    inFlightWorkspaces.removeAll(keepingCapacity: true)
    inFlightModels.removeAll(keepingCapacity: true)
  }
  private func modelsCacheKey(
    agentID: String, hostID: String, sandbox: NewSandboxChoice?
  ) -> ModelsCacheKey {
    let targetID: String
    if sandbox == nil,
      let agent = catalog.value?.agents.first(where: { $0.id == agentID })
    {
      targetID = agent.harnessId.isEmpty ? (agent.harness ?? agentID) : agent.harnessId
    } else {
      targetID = agentID
    }
    return ModelsCacheKey(
      hostID: sandbox == nil ? hostID : "",
      sandboxProvider: sandbox?.provider,
      targetID: targetID)
  }
  /// Loads the hosts and agents, coalescing concurrent callers.
  public func loadCatalog() async {
    if let running = catalogLoadTask {
      await running.value
      return
    }
    let task = Task { @MainActor in
      invalidateSelectionCaches()
      await fetch(\.catalog, Core.creationCatalog)
    }
    catalogLoadTask = task
    await task.value
    if catalogLoadTask == task { catalogLoadTask = nil }
  }
  /// Reloads the catalog with what's on screen left in place until the answer arrives.
  public func refreshCatalog() async {
    if let running = catalogLoadTask {
      await running.value
      return
    }
    let previous = catalog.value
    let task = Task { @MainActor in
      let result: Load<CreationCatalog> = await .fetch { try await core.creationCatalog() }
      guard shouldWriteLoad(result, over: catalog, [.keepErr]) else { return }
      if case .loaded(let updated) = result, updated != previous {
        invalidateSelectionCaches()
      }
      catalog = result
    }
    catalogLoadTask = task
    await task.value
    if catalogLoadTask == task { catalogLoadTask = nil }
  }
  private func workspacesTask(for hostID: String, force: Bool)
    -> Task<Load<[CreationWorkspace]>, Never>
  {
    if !force, let existing = inFlightWorkspaces[hostID] { return existing }
    let catGen = catalogGeneration
    let core = self.core
    let task = Task<Load<[CreationWorkspace]>, Never> {
      let folders: Load<[CreationWorkspace]> = await .fetch {
        try await core.creationWorkspaces(hostId: hostID)
      }
      await MainActor.run {
        if case .loaded(let list) = folders, catGen == self.catalogGeneration {
          self.workspacesCache[hostID] = list
        }
      }
      return folders
    }
    inFlightWorkspaces[hostID] = task
    Task { @MainActor in
      _ = await task.value
      if self.inFlightWorkspaces[hostID] == task { self.inFlightWorkspaces[hostID] = nil }
    }
    return task
  }
  private func modelsTask(
    agentID: String, hostID: String, sandbox: NewSandboxChoice?, key: ModelsCacheKey, force: Bool
  ) -> Task<Load<[ModelChoice]>, Never> {
    if !force, let existing = inFlightModels[key] { return existing }
    let catGen = catalogGeneration
    let core = self.core
    let task = Task<Load<[ModelChoice]>, Never> {
      let advertised: Load<[ModelChoice]> = await .fetch {
        guard let sandbox else {
          return try await core.creationModels(agentId: agentID, hostId: hostID)
        }
        guard let provider = sandbox.provider, !agentID.isEmpty else { return [] }
        return try await core.sandboxCreationModels(agentId: agentID, provider: provider)
      }
      await MainActor.run {
        if case .loaded(let list) = advertised, catGen == self.catalogGeneration {
          self.modelsCache[key] = list
        }
      }
      return advertised
    }
    inFlightModels[key] = task
    Task { @MainActor in
      _ = await task.value
      if self.inFlightModels[key] == task { self.inFlightModels[key] = nil }
    }
    return task
  }
  /// The host or agent changed: loads the host's folders and the agent's models in parallel.
  public func selectionChanged(
    _ selection: CreationSelection, sandbox: NewSandboxChoice? = nil, force: Bool = false
  ) async {
    let gen = bump(\.selectionGeneration)
    selectionWorkspacesTask?.cancel()
    selectionModelsTask?.cancel()
    selectionWorkspacesTask = nil
    selectionModelsTask = nil

    let needsWorkspaces: Bool
    if sandbox != nil || selection.hostId.isEmpty {
      workspaces = .loaded([])
      needsWorkspaces = false
    } else if !force, let cached = workspacesCache[selection.hostId] {
      workspaces = .loaded(cached)
      needsWorkspaces = false
    } else {
      if force {
        workspacesCache[selection.hostId] = nil
        inFlightWorkspaces[selection.hostId] = nil
      }
      workspaces = .loading
      needsWorkspaces = true
    }

    let modelsKey = modelsCacheKey(
      agentID: selection.agentId, hostID: selection.hostId, sandbox: sandbox)
    let needsModels: Bool
    if selection.agentId.isEmpty || (sandbox != nil && sandbox?.provider == nil)
      || (sandbox == nil && selection.hostId.isEmpty)
    {
      models = .loaded([])
      needsModels = false
    } else if !force, let cached = modelsCache[modelsKey] {
      models = .loaded(cached)
      needsModels = false
    } else {
      if force {
        modelsCache[modelsKey] = nil
        inFlightModels[modelsKey] = nil
      }
      models = .loading
      needsModels = true
    }

    guard needsWorkspaces || needsModels else { return }
    let modelsWaiter: Task<Void, Never>? =
      needsModels
      ? Task { @MainActor in
        let fetch = modelsTask(
          agentID: selection.agentId, hostID: selection.hostId, sandbox: sandbox, key: modelsKey,
          force: force)
        let advertised = await fetch.value
        guard !Task.isCancelled, gen == self.selectionGeneration else { return }
        self.models = advertised
      } : nil
    let workspacesWaiter: Task<Void, Never>? =
      needsWorkspaces
      ? Task { @MainActor in
        let fetch = workspacesTask(for: selection.hostId, force: force)
        let folders = await fetch.value
        guard !Task.isCancelled, gen == self.selectionGeneration else { return }
        self.workspaces = folders
      } : nil
    selectionModelsTask = modelsWaiter
    selectionWorkspacesTask = workspacesWaiter
    await modelsWaiter?.value
    await workspacesWaiter?.value
  }
  /// Pre-warms host folders into the cache without disturbing an active selection.
  public func prewarmWorkspaces(hostID: String) async {
    guard !hostID.isEmpty, workspacesCache[hostID] == nil else { return }
    _ = await workspacesTask(for: hostID, force: false).value
  }
  /// Pre-warms advertised models for multiple agents in parallel into the cache.
  public func prewarmModels(
    agentIDs: [String], hostID: String, sandbox: NewSandboxChoice? = nil
  ) async {
    var seenKeys: Set<ModelsCacheKey> = []
    let targets = agentIDs.compactMap { agentID -> (String, ModelsCacheKey)? in
      guard !agentID.isEmpty else { return nil }
      if sandbox != nil, sandbox?.provider == nil { return nil }
      if sandbox == nil, hostID.isEmpty { return nil }
      let key = modelsCacheKey(agentID: agentID, hostID: hostID, sandbox: sandbox)
      guard modelsCache[key] == nil, seenKeys.insert(key).inserted else { return nil }
      return (agentID, key)
    }
    guard !targets.isEmpty else { return }
    let tasks = targets.map { agentID, key in
      modelsTask(agentID: agentID, hostID: hostID, sandbox: sandbox, key: key, force: false)
    }
    for task in tasks { _ = await task.value }
  }
  /// The folder changed: loads its repository's worktrees on `hostID`.
  public func folderChanged(hostID: String, path: String) async {
    let trimmed = path.trimmingCharacters(in: .whitespaces)
    guard trimmed.hasPrefix("/"), !hostID.isEmpty else {
      (worktreeGeneration, worktrees) = (worktreeGeneration + 1, .idle)
      return
    }
    let cacheKey = "\(hostID)\n\(trimmed)"
    if let cached = worktreesCache[cacheKey] {
      worktreeGeneration += 1
      worktrees = .loaded(cached)
      return
    }
    let catGen = catalogGeneration
    await load(\.worktrees, gen: \.worktreeGeneration) {
      try await $0.hostWorktrees(hostId: hostID, path: trimmed)
    }
    if case .loaded(let list) = worktrees, catGen == catalogGeneration {
      worktreesCache[cacheKey] = list
    }
  }
  /// `project`'s stored new-session defaults (Project settings), to fill in the form.
  public func projectSettings(_ project: ProjectSummary) async -> Result<ProjectSettings, CoreError>
  { await tryCore { try await $0.projectSettings(project: project) } }
  private func runCreation(_ body: () async throws -> Void) async {
    let token: UInt64
    if let existing = activeSubmissionToken {
      token = existing
    } else if let claimed = claimSubmission() {
      token = claimed
    } else {
      return
    }
    defer { if activeSubmissionToken == token { activeSubmissionToken = nil } }
    phase = .creating
    do { try await body() } catch {
      let err = coreError(error)
      phase = err.isDeliveryUncertain ? .uncertain(err) : .failed(err)
    }
  }
  private func created(_ sessionID: String, pending: String? = nil, error: CoreError? = nil) {
    pendingFirstMessage = pending
    phase = .created(sessionID: sessionID, firstMessageError: error)
  }
  private func finishFirstMessage(sessionID: String, text: String) async {
    let store = conversation?(sessionID)
    let composer =
      store?.composer ?? uploadComposer ?? ComposerStore(sessionID: sessionID, core: core)
    uploadComposer = composer
    let pendingRow = store?.showSending(
      text, attachments: attachments.map(PendingMessages.attachment))
    do {
      let snapshot = attachments
      var uploads: [(id: UUID, item: UInt64)] = []
      uploads.reserveCapacity(snapshot.count)
      for att in snapshot where attachments.contains(where: { $0.id == att.id }) {
        let item =
          try stagedItems[att.id]
          ?? core.addAttachment(
            sessionId: sessionID, filename: att.filename, mediaType: att.mediaType, data: att.data)
        stagedItems[att.id] = item
        uploads.append((att.id, item))
      }
      if !uploads.isEmpty {
        let tasks = uploads.map { entry in
          Task<(any Error)?, Never> { @MainActor in
            do {
              try await composer.transfer(entry.item, firstMessage: true)
              self.stagedItems[entry.id] = nil
              self.attachments.removeAll { $0.id == entry.id }
              return nil
            } catch is CancellationError {
              // Ignore cancellation when the user removed the staged file mid-upload.
              if !self.attachments.contains(where: { $0.id == entry.id }) { return nil }
              return CancellationError()
            } catch {
              return error
            }
          }
        }
        var firstError: (any Error)?
        for task in tasks {
          if let err = await task.value, firstError == nil { firstError = err }
        }
        if let firstError { throw firstError }
      }
      store?.messageAccepted(
        pendingRow, try await core.sendFirstMessage(sessionId: sessionID, text: text))
      created(sessionID)
    } catch {
      store?.messageNotSent(pendingRow)
      created(sessionID, pending: text, error: coreError(error))
    }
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
        let res = try await calls.andSend(core)
        switch res.firstMessage {
        case .sent(let sent):
          let store = conversation?(res.receipt.sessionId)
          store?.messageAccepted(store?.showSending(firstMessage), sent)
          created(res.receipt.sessionId)
        case .failed(let err): created(res.receipt.sessionId, pending: firstMessage, error: err)
        }
      }
    }
  }
  /// Creates a session for `selection`'s agent.
  public func createInSandbox(
    _ selection: CreationSelection, target: SandboxTarget, title: String, firstMessage: String = ""
  ) async {
    await createThenSend(firstMessage: firstMessage, withAttachments: false) {
      (
        try await $0.createSandboxSession(selection: selection, target: target, title: title)
          .sessionId, nil
      )
    }
  }
  func createThenSend(
    firstMessage: String,
    withAttachments: Bool = false,
    _ create: (ClientCore) async throws -> (sessionID: String, startError: CoreError?)
  ) async {
    if case .created(_, .some) = phase {
      pendingFirstMessage = firstMessage
      await retryFirstMessage()
      return
    }
    await runCreation {
      let (sessionID, startError) = try await create(core)
      if let startError { return created(sessionID, pending: firstMessage, error: startError) }
      if withAttachments, !attachments.isEmpty {
        pendingFirstMessage = firstMessage
        await finishFirstMessage(sessionID: sessionID, text: firstMessage)
        return
      }
      guard !firstMessage.trimmed.isEmpty else { return created(sessionID) }
      let store = conversation?(sessionID)
      let pendingRow = store?.showSending(firstMessage)
      do {
        store?.messageAccepted(
          pendingRow, try await core.sendFirstMessage(sessionId: sessionID, text: firstMessage))
        created(sessionID)
      } catch {
        store?.messageNotSent(pendingRow)
        created(sessionID, pending: firstMessage, error: coreError(error))
      }
    }
  }
  /// Sends the first message again to the session that was created. Never creates another.
  public func retryFirstMessage() async {
    guard case .created(let sessionID, .some) = phase, let text = pendingFirstMessage else {
      return
    }
    let token: UInt64
    if let existing = activeSubmissionToken {
      token = existing
    } else if let claimed = claimSubmission() {
      token = claimed
    } else {
      return
    }
    defer { if activeSubmissionToken == token { activeSubmissionToken = nil } }
    phase = .creating
    await finishFirstMessage(sessionID: sessionID, text: text)
  }
  /// The user checked Sessions after an uncertain creation; another creation may start.
  public func acknowledgeUncertain() { if case .uncertain = phase { phase = .editing } }
  /// Returns the form to editing after a failure or a finished creation.
  public func reset() {
    guard activeSubmissionToken == nil else { return }
    if case .creating = phase { return }
    if case .uncertain = phase { return }
    if case .created = phase { (attachments, stagedItems, uploadComposer) = ([], [:], nil) }
    (pendingFirstMessage, phase) = (nil, .editing)
  }
  /// Maximum staged attachment count and total size for a first message.
  public static let maxAttachmentCount = 8
  public static let maxAttachmentsBytes = 50 * 1_024 * 1_024
  /// Stages a file for the first message; returns `false` if upload limits would be exceeded.
  @discardableResult
  public func stageAttachment(_ attachment: PendingAttachment) -> Bool {
    guard attachments.count < Self.maxAttachmentCount,
      attachments.reduce(attachment.data.count, { $0 + $1.data.count }) <= Self.maxAttachmentsBytes
    else { return false }
    attachments.append(attachment)
    return true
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
    let mib = 1_024 * 1_024
    guard !isTextPaste || data.count <= 10 * mib else { return nil }
    let att = PendingAttachment(filename: filename, mediaType: mediaType, data: data)
    guard stageAttachment(att) else { return nil }
    return att.id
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
  > { await tryCore { try await $0.hostDirectory(hostId: hostID, path: path) } }
  /// Resolves `path` or `hostID`'s home directory without paginating all directory entries.
  public func probeDirectory(hostID: String, path: String?) async -> Result<String?, CoreError> {
    await tryCore { try await $0.probeHostDirectory(hostId: hostID, path: path) }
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
  public func create(
    agent draft: AgentDraft, _ selection: CreationSelection, title: String = "",
    firstMessage: String
  ) async {
    await createThenSend(firstMessage: firstMessage, withAttachments: true) {
      let created = try await $0.createSessionWithAgent(
        draft: draft, selection: selection, title: title)
      return (created.receipt.sessionId, created.launch.failureError)
    }
  }
  /// Reads the MCP registry's services once the catalog says the server has one.
  public func loadMcpServices() async {
    guard catalog.value?.mcpRegistry == true else {
      mcpServices = .idle
      return
    }
    if let running = mcpLoadTask {
      await running.value
      return
    }
    let task = Task { @MainActor in
      await fetch(\.mcpServices, .keep, Core.mcpServices)
    }
    mcpLoadTask = task
    await task.value
    if mcpLoadTask == task { mcpLoadTask = nil }
  }
  /// Reads the composer's source session fresh, for its title, host, folder and branch.
  public func nestedSource(_ sessionID: String) async -> Result<SessionSummary, CoreError> {
    await tryCore { try await $0.nestedSource(sessionId: sessionID) }
  }
  /// Creates a nested agent beside `source` on `selection`'s host.
  public func createNested(
    _ selection: CreationSelection, beside source: NestedSource, title: String, firstMessage: String
  ) async {
    let req = source.request
    await create(
      firstMessage: firstMessage,
      CreationCalls(
        forMessage: {
          try await $0.createNestedSession(
            selection: selection, request: req, title: title, firstMessage: firstMessage)
        },
        bare: {
          try await $0.createNestedSession(
            selection: selection, request: req, title: title, firstMessage: nil)
        },
        andSend: {
          try await $0.createNestedSessionAndSend(
            selection: selection, request: req, title: title, text: firstMessage)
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
      if selection.model != nil, !selection.smartRouting, models.isLoading {
        return "Loading models\u{2026}"
      }
      return creationValidationError(
        catalog: Self.slice($0, agentID: selection.agentId, hostID: selection.hostId),
        selection: selection, models: models.value ?? [])
    }
  }
  /// Why a nested agent on `selection`'s host cannot be created now.
  public func nestedUnavailableReason(_ selection: CreationSelection, sourceHostID: String?)
    -> String?
  {
    withCatalog {
      if selection.model != nil, !selection.smartRouting, models.isLoading {
        return "Loading models\u{2026}"
      }
      return nestedCreationValidationError(
        catalog: Self.slice($0, agentID: selection.agentId, hostID: selection.hostId),
        selection: selection, models: models.value ?? [], sourceHostId: sourceHostID)
    }
  }
  private static func slice(_ catalog: CreationCatalog, agentID: String, hostID: String)
    -> CreationCatalog
  {
    var sliced = catalog
    sliced.hosts = catalog.hosts.first { $0.hostId == hostID }.map { [$0] } ?? []
    sliced.agents = catalog.agents.first { $0.id == agentID }.map { [$0] } ?? []
    return sliced
  }
  private func withCatalog(_ validate: (CreationCatalog) -> String?) -> String? {
    catalog.value.map(validate) ?? "The host and agent list has not loaded."
  }
  /// Shows the provisional row of the composer `key` beside `source`, or updates it.
  public func openNestedDraft(key: String, source: SessionSummary, token: String) {
    if let idx = nestedDrafts.firstIndex(where: { $0.key == key }) {
      nestedDrafts[idx].source = source
      nestedDrafts[idx].token = token
      return
    }
    nestedDrafts.append(
      NestedSessionDraft(
        key: key, source: source, token: token, createdAt: Int64(Date().timeIntervalSince1970)))
  }
  /// The composer `key`'s create answered with `sessionID`: its row stands for that session now.
  public func nestedDraftCreated(key: String, sessionID: String) {
    if let idx = nestedDrafts.firstIndex(where: { $0.key == key }) {
      nestedDrafts[idx].createdSessionID = sessionID
    }
  }
  /// The composer `key` left: a row whose session was never created goes with it.
  public func closeNestedDraft(key: String) {
    nestedDrafts.removeAll { $0.key == key && $0.createdSessionID == nil }
  }
  /// Drops the rows the list now shows for real.
  public func retireNestedDrafts(listed: (String) -> SessionSummary?) {
    nestedDrafts.removeAll {
      if let created = $0.createdSessionID {
        listed(created)?.family != nil
      } else {
        listed($0.source.id)?.isArchived == true
      }
    }
  }
}
struct CreationCalls {
  let forMessage, bare: (ClientCore) async throws -> CreationReceipt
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
    .init(sourceId: sessionID, sourceHostId: hostID, clientToken: token)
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
  private struct ForkModelsKey: Hashable {
    let agentID: String
    let hostID: String?
    let newSandbox: Bool
    let provider: String?
  }
  private var catalogGeneration = 0
  private var modelsGeneration = 0
  @ObservationIgnored private var modelsCache: [ForkModelsKey: ForkModelCatalog] = [:]
  init(core: ClientCore, sandboxes: SandboxStore? = nil) {
    (self.core, self.sandboxes) = (core, sandboxes ?? SandboxStore(core: core))
  }
  /// Whether a fork can start now (none in flight, none finished, none unacknowledged as uncertain).
  public var canFork: Bool {
    switch phase {
    case .forking, .uncertain, .forked: false
    case .idle, .failed: true
    }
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
    let gen = bump(\.catalogGeneration)
    modelsCache.removeAll(keepingCapacity: true)
    catalog = .loading
    let core = self.core
    let sessionTask = Task<SessionSummary?, Never> {
      guard var source, let known = source.configuration,
        known.harness == nil || known.modelReported != true || known.inferenceConfigured == nil,
        let fresh = try? await core.configurationSnapshot(sessionId: source.id),
        fresh.id == source.id, let settings = fresh.configuration, settings.agentId == known.agentId
      else { return source }
      source.configuration = settings
      return source
    }
    let catalogTask = Task { await Load.fetch { try await core.creationCatalog() } }
    let (loadedOriginal, loadedCatalog) = (await sessionTask.value, await catalogTask.value)
    guard gen == catalogGeneration else { return }
    (original, catalog) = (loadedOriginal, loadedCatalog)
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
    let key = ForkModelsKey(
      agentID: agentID, hostID: newSandbox ? nil : hostID, newSandbox: newSandbox,
      provider: provider)
    if let cached = modelsCache[key] {
      modelsGeneration += 1
      models = .loaded(cached)
      return
    }
    let catGen = catalogGeneration
    await load(\.models, gen: \.modelsGeneration) {
      try await $0.forkModels(
        agent: agent, source: original?.configuration, hostId: newSandbox ? nil : hostID,
        provider: provider)
    }
    if case .loaded(let loaded) = models, catGen == catalogGeneration {
      modelsCache[key] = loaded
    }
  }
  /// Verifies a path or resolves the host's home without listing a whole directory.
  public func probeDirectory(hostID: String, path: String?) async -> Result<String?, CoreError> {
    await tryCore { try await $0.probeHostDirectory(hostId: hostID, path: path) }
  }
  /// The directories in `path` on `hostID` (its home when `nil`), for the folder browser.
  public func directory(hostID: String, path: String?) async -> Result<
    HostDirectoryListing, CoreError
  > { await tryCore { try await $0.hostDirectory(hostId: hostID, path: path) } }
  /// The sheet's choices for `source`, from the core.
  public func plan(for source: SessionSummary) -> ForkPlan {
    forkPlan(
      source: original.flatMap { $0.id == source.id ? $0 : nil } ?? source, catalog: catalog.value)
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
      let err = coreError(error)
      phase = err.isDeliveryUncertain ? .uncertain(err) : .failed(err)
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
extension RunnerLaunch {
  fileprivate var failureError: CoreError? { if case .failed(let err) = self { err } else { nil } }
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
  private let accountIsCurrent: @MainActor () -> Bool
  let core: ClientCore
  init(core: ClientCore, accountIsCurrent: @escaping @MainActor () -> Bool) {
    (self.core, self.accountIsCurrent) = (core, accountIsCurrent)
  }
  /// Reads the catalog; the hosts' readiness comes with it.
  public func load() async { await fetch(\.catalog, .keep, Core.harnessSetupCatalog) }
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
  /// Whether `harness` is installing on `hostID`.
  public func isInstalling(harness: String, hostID: String) -> Bool {
    installing.contains(Self.key(hostID, harness))
  }
  /// Installs `harness` on `hostID`, then applies the host's refreshed readiness.
  public func install(harness: String, label: String, hostID: String) async {
    await withBusy(\.installing, Self.key(hostID, harness), error: \.error) { core in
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
    await save(busy: \.isSavingCredential, error: \.error, reject: true) { core in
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
    if let cur = catalog.value {
      catalog = .loaded(
        harnessSetupCatalogApplying(catalog: cur, hostId: hostID, harnesses: readiness))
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
    let result: Load<[DetectedCredential]> = await .fetch {
      try await core.detectedCredentials(hostId: hostID)
    }
    guard accountIsCurrent(), detectionReads[hostID] == read else { return }
    if result.isLoaded { detectionTimes[hostID] = now }
    detected[hostID] = result
  }
  /// Clears the last write's failure and notice (the sheet closed).
  public func dismissMessages() { (error, notice) = (nil, nil) }
  /// Applies what a sign-in or refresh reported for `hostID`.
  public func apply(_ snapshot: HarnessHostSnapshot, hostID: String) {
    guard let cur = catalog.value else { return }
    let updated = harnessSetupCatalogApplyingSnapshot(
      catalog: cur, hostId: hostID, snapshot: snapshot)
    if updated != cur { catalog = .loaded(updated) }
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
}
/// Where harness sign-in stands.
public enum HarnessFixPhase: Equatable, Sendable {
  case idle, waitingForOtherSignIn
  case working(String)
  case deviceCode(HarnessLoginStart)
  case runCommand(String, stillNotReady: Bool)
  case managedGateway(stillNotReady: Bool)
  case needsSetup(String)
  case failed(String)
  case done(String)
}
/// Drives sign-in and readiness checks for a harness setup flow.
@Observable public final class HarnessFixStore: CoreBackedStore {
  /// The flow's phase.
  public private(set) var phase: HarnessFixPhase = .idle
  /// A Check Again is in flight.
  public var isChecking: Bool { checkingRun != nil }
  private var checkingRun: Int?
  @ObservationIgnored let core: ClientCore
  @ObservationIgnored private let setup: HarnessSetupStore
  @ObservationIgnored private let pollInterval: Duration
  @ObservationIgnored private var poll: Task<Void, Never>?
  @ObservationIgnored private var activeLogin:
    (hostID: String, harness: String, id: String, owned: Bool)?
  @ObservationIgnored private var run = 0
  init(core: ClientCore, setup: HarnessSetupStore, pollInterval: Duration = .seconds(2)) {
    (self.core, self.setup, self.pollInterval) = (core, setup, pollInterval)
  }
  isolated deinit {
    poll?.cancel()
    if let login = activeLogin, login.owned {
      let core = core
      Task {
        await Self.cancelLogin(
          core: core, hostID: login.hostID, harness: login.harness, loginID: login.id)
      }
    }
  }
  /// Starts signing in to `detail` on `hostID`.
  public func begin(detail: HarnessDetail, hostID: String) async {
    cancel()
    if detail.supportsDeviceLogin {
      await startDeviceLogin(detail: detail, hostID: hostID)
    } else {
      phase =
        detail.personalLoginCommand.map { .runCommand($0, stillNotReady: false) }
        ?? .needsSetup("Set up \(detail.name) on \(detail.hostName).")
    }
  }
  /// Shows the instructions for configuring a managed gateway on the host.
  public func beginManagedGateway() {
    cancel()
    phase = .managedGateway(stillNotReady: false)
  }
  private func startDeviceLogin(detail: HarnessDetail, hostID: String) async {
    let (name, host, kind) = (detail.name, detail.hostName, detail.harness)
    await runStep("Starting sign-in on \(host)\u{2026}") { id in
      let outcome = try await core.startHarnessLogin(hostId: hostID, harness: kind)
      let loginID: String
      let owned: Bool
      switch outcome {
      case .started(let login):
        (loginID, owned) = (login.loginId, true)
        if id == run { phase = .deviceCode(login) }
      case .busy(let busyID):
        (loginID, owned) = (busyID, false)
        if id == run { phase = .waitingForOtherSignIn }
      }
      guard id == run else {
        if owned { await cancelLogin(hostID: hostID, harness: kind, loginID: loginID) }
        return
      }
      activeLogin = (hostID, kind, loginID, owned)
      let interval = pollInterval
      poll = Task { [weak self] in
        var consecutiveErrors = 0
        while !Task.isCancelled {
          do {
            try await Task.sleep(for: interval)
          } catch { return }
          guard let self, id == self.run else { return }
          do {
            let status = try await self.core.harnessLoginStatus(
              hostId: hostID, harness: kind, loginId: loginID)
            guard id == self.run else { return }
            consecutiveErrors = 0
            switch status.state {
            case .pending: continue
            case .succeeded:
              self.activeLogin = nil
              var snapshot = status.snapshot
              if snapshot.harnesses == nil,
                let refreshed = try? await self.core.refreshHarnesses(hostId: hostID)
              {
                snapshot = refreshed
              }
              guard id == self.run else { return }
              self.setup.apply(snapshot, hostID: hostID)
              let identity = self.setup.detail(harness: kind, name: name, hostID: hostID)?.account?
                .identity
              self.phase = .done(
                "\(name) is ready on \(host)." + (identity.map { " Signed in as \($0)." } ?? ""))
            case .failed, .cancelled, .expired:
              (self.activeLogin, self.phase) = (
                nil, .failed(status.error ?? "The sign-in did not complete.")
              )
            }
            return
          } catch is CancellationError { return } catch {
            consecutiveErrors += 1
            if consecutiveErrors < 3 { continue }
            self.activeLogin = nil
            self.fail(error, run: id)
            return
          }
        }
      }
    }
  }
  /// Asks the host to check the harness again after a command run there.
  public func checkAgain(detail: HarnessDetail, hostID: String) async {
    guard checkingRun == nil else { return }
    let myRun = run
    checkingRun = myRun
    defer { if checkingRun == myRun { checkingRun = nil } }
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
  /// Stops the flow: stops polling and cancels a pending sign-in on the host.
  public func cancel() {
    run += 1
    checkingRun = nil
    poll?.cancel()
    poll = nil
    if let login = activeLogin {
      activeLogin = nil
      if login.owned {
        let core = core
        Task {
          await Self.cancelLogin(
            core: core, hostID: login.hostID, harness: login.harness, loginID: login.id)
        }
      }
    }
    set(\.phase, .idle)
  }
  private func runStep(_ message: String? = nil, _ body: (Int) async throws -> Void) async {
    if let message {
      poll?.cancel()
      (poll, run, phase) = (nil, run + 1, .working(message))
    }
    let id = run
    do { try await body(id) } catch { fail(error, run: id) }
  }
  private func cancelLogin(hostID: String, harness: String, loginID: String) async {
    await Self.cancelLogin(core: core, hostID: hostID, harness: harness, loginID: loginID)
  }
  private static func cancelLogin(
    core: ClientCore, hostID: String, harness: String, loginID: String
  ) async {
    do {
      try await core.cancelHarnessLogin(hostId: hostID, harness: harness, loginId: loginID)
    } catch {
      Self.logger.error("Cancelling sign-in \(loginID) failed: \(coreError(error).message)")
    }
  }
  private func fail(_ error: any Error, run id: Int) {
    if id == run { phase = .failed(coreError(error).message) }
  }
  private static let logger = Logger(subsystem: "ai.omnigent", category: "harness-fix")
}
extension ConnectionStore {
  /// A fork store for one sheet, sharing the server's sandbox cache.
  public func makeForkStore() -> ForkStore? {
    core.map { ForkStore(core: $0, sandboxes: sandboxes()) }
  }
  /// Harness setup for this server: a new store each time a setup sheet opens.
  public func harnessSetup() -> HarnessSetupStore? {
    guard let core else { return nil }
    let accountID = connectedServer?.accountId
    return HarnessSetupStore(core: core) {
      accountID != nil && self.connectedServer?.accountId == accountID
    }
  }
}
