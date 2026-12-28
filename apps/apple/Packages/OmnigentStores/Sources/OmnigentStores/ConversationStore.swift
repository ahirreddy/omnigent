public import Foundation
public import Observation
public import OmnigentCoreFFI

/// One open conversation, updated in place from the core’s transcript events.
@Observable public final class ConversationStore: SessionCoreStore {
  /// The session.
  public let sessionID: String
  /// Every row, in order: transcript and activity rows.
  public private(set) var rows: [Row] = []
  /// Messages sent here that the server has not echoed yet.
  public internal(set) var pendingMessages = PendingMessages()
  /// How many messages and commands were posted from here.
  public internal(set) var sendCount = 0
  /// The session header, once known.
  public private(set) var header: SessionHeader? {
    didSet {
      let (settings, prior) = (header?.settings, oldValue?.settings)
      composer.mcp.updateSession(.init(settings))
      if settings.map(composer.acceptsTerminalSettings) != false {
        tools.scopeGoal(to: .init(harness: settings?.harness, wrapper: settings?.wrapper))
        tools.observeGoal(header?.goalObservation)
      }
      if settings?.baseModel != prior?.baseModel
        || settings?.reportedReasoningEffort != prior?.reportedReasoningEffort
        || settings?.agentId != prior?.agentId || settings?.harness != prior?.harness
        || settings?.wrapper != prior?.wrapper
      {
        composer.adoptTerminalReports(settings)
      }
      if settings?.hostOnline == true, prior?.hostOnline != true { composer.hostCameOnline() }
      if runnerUnavailable != nil, settings?.runnerOnline == true || header?.status == .running {
        runnerUnavailable = nil
      }
    }
  }
  /// Session sections (usage, plan, changed files, ...).
  public private(set) var sections: [EventSection] = []
  /// The revision of the applied state.
  public private(set) var revision: UInt64 = 0
  /// The stream's state.
  public private(set) var link: LinkState = .idle
  /// The stream disruption once it has lasted past the brief-flake grace window.
  public private(set) var visibleLinkDisruption: LinkState?
  /// History has loaded; sends are possible.
  public private(set) var isHydrated = false
  /// The latest readable turn failure.
  public private(set) var lastFailure: String?
  /// Failures in this session, newest last; connection failures go once it is back.
  public internal(set) var errors: [CoreError] = []
  /// The server answered 404 for a session never loaded here, as a stale saved tab's does.
  public private(set) var answeredNotFoundBeforeLoading = false
  /// Whether a snapshot has been received for this conversation.
  public private(set) var hasLoaded = false
  /// The last terminal or browser read found the runner offline.
  public private(set) var runnerUnavailable: CoreError?
  /// The core closed the session (removed or access lost).
  public private(set) var isClosed = false
  /// The session the conversation continues in, when superseded.
  public private(set) var supersededBy: String?
  /// The rows are what this device saved, because the server cannot be reached.
  public internal(set) var isOffline = false
  /// Offline state gated by the grace window when transitioning off a live session.
  public private(set) var visibleOffline = false
  /// When the running turn started and how long finished turns worked.
  public private(set) var turnTimer = TurnTimer()
  /// What the status line needs from the rows.
  public private(set) var transcriptDigest = TranscriptDigest(rows: [])
  /// Decision cards.
  public let decisions: DecisionStore
  /// The composer.
  public let composer: ComposerStore
  /// The Add (+) menu's side chat, plan mode and goal.
  public let tools: SessionToolsStore
  /// Older history exists above ``rows``; ``loadOlderHistory()`` reads the next page.
  public private(set) var hasOlderHistory = false
  /// A page of older history is loading.
  public private(set) var isLoadingOlderHistory = false
  /// Counts the reads of older history that ended.
  public private(set) var olderHistoryReads = 0
  /// The agent's MCP servers and the session's policies, once ``loadAgentInfo`` read them.
  public private(set) var agentInfo: AgentInfo?
  let core: ClientCore
  let listStatus: ListStatusExpectation
  @ObservationIgnored private var sendingListStatus: [String: ListStatusExpectation.Pending] = [:]
  @ObservationIgnored let rowChangeReaders = NSHashTable<ConversationRowChanges>.weakObjects()
  @ObservationIgnored private var rowWatches: [String: RowWatch] = [:]
  @ObservationIgnored private var inProgressActivityRowIDs: Set<String> = []
  @ObservationIgnored var streamWarningDelay: Duration = .seconds(10)
  @ObservationIgnored private var linkGraceTask: Task<Void, Never>?
  @ObservationIgnored private var offlineGraceTask: Task<Void, Never>?
  init(
    sessionID: String, core: ClientCore, pendingComposer: ComposerStore? = nil,
    listStatus: ListStatusExpectation = ListStatusExpectation()
  ) {
    (self.sessionID, self.core, self.listStatus) = (sessionID, core, listStatus)
    decisions = DecisionStore(sessionID: sessionID, core: core, listStatus: listStatus)
    composer = pendingComposer ?? ComposerStore(sessionID: sessionID, core: core)
    tools = SessionToolsStore(sessionID: sessionID, core: core)
    composer.conversationFacts = { [weak self] in self?.composerFacts }
    composer.transcript = self
  }
  isolated deinit {
    linkGraceTask?.cancel()
    offlineGraceTask?.cancel()
  }
  private var composerFacts: ConversationFacts {
    let usage = sections.first { $0.id == "usage" }
    let num: (String) -> UInt64? = { id in
      usage?.details.first { $0.id == id }.flatMap { UInt64($0.text) }
    }
    return ConversationFacts(
      tokensUsed: num("context_tokens"), contextWindow: num("context_window"),
      items: rows.count { !$0.isActivityOnly }, isRunning: isRunning,
      hostOnline: header?.settings?.hostOnline ?? false, permissionLevel: header?.permissionLevel)
  }
  /// Observes the row `rowID` on its own, for a view that shows only that row (see ``RowWatch``).
  public func watchRow(_ rowID: String) -> RowWatch {
    if let watch = rowWatches[rowID] { return watch }
    let watch = RowWatch(rowID: rowID, row: _rows.first { $0.id == rowID })
    rowWatches[rowID] = watch
    return watch
  }
  /// What the transcript shows: ``rows``, then the messages still waiting for their echo.
  public var displayRows: [Row] {
    pendingMessages.entries.isEmpty ? rows : rows + pendingMessages.rows
  }
  /// Changes whenever ``displayRows`` does.
  public var displayRevision: UInt64 { revision &+ pendingMessages.generation }
  /// Rows that belong in the transcript.
  public var transcriptRows: [Row] { rows.filter { !$0.isActivityOnly } }
  /// Whether a turn is running.
  public var isRunning: Bool { header?.status == .running }
  /// Stops the active turn.
  public func interrupt() async {
    let expectation = listStatus.expect(.idle)
    do { try await core.interrupt(sessionId: sessionID) } catch {
      expectation.withdraw()
      record(coreError(error))
    }
  }
  /// The session's metadata and full history as JSON Lines, in the web's export format.
  public func exportTranscript() async throws(CoreError) -> String {
    try await sCall(Core.exportTranscript)
  }
  /// The bytes of one of the session's uploaded files, for an inline preview.
  public func attachmentPreview(reference: String) async throws(CoreError) -> Data {
    try await sessionCall {
      try await $0.attachmentPreview(sessionId: $1, reference: reference).data
    }
  }
  /// Recovers the failed turn as `recovery` says (the error card's Retry).
  public func recoverTurn(_ recovery: FailureRecovery) async {
    do {
      guard try await !core.recoverTurn(sessionId: sessionID, recovery: recovery) else { return }
      let msg =
        recovery == .resume
        ? "The session is already connected; nothing was recovered." : "The retry was not accepted."
      record(.InvalidState(message: msg))
    } catch { record(coreError(error)) }
  }
  /// Reads the Agent info of this session's agent `agentID`. A failure is kept in ``errors``.
  public func loadAgentInfo(agentID: String) async {
    do { set(\.agentInfo, try await core.agentInfo(sessionId: sessionID, agentId: agentID)) } catch
    { recordStreamFailure(coreError(error)) }
  }
  /// Reads the page of history above ``rows``; it arrives as rows inserted at the top.
  public func loadOlderHistory() {
    if hasOlderHistory, !isLoadingOlderHistory { core.loadOlderHistory(sessionId: sessionID) }
  }
  /// Clears ``errors`` after the user has seen them.
  public func dismissErrors() { errors = [] }
  func reset(
    revision: UInt64, rows: [Row], header: SessionHeader?, sections: [EventSection],
    decisions cards: [DecisionCard]
  ) {
    (self.revision, self.rows) = (revision, rows)
    inProgressActivityRowIDs.removeAll(keepingCapacity: true)
    for row in rows where Self.isInProgressActivity(row) { inProgressActivityRowIDs.insert(row.id) }
    set(\.header, Self.known(header))
    set(\.sections, sections)
    relayReportedMode()
    decisions.replace(cards)
    retireEchoedMessages()
    publishRowChanges(.reset)
    for watch in rowWatches.values { watch.refresh(from: rows) }
    timeTurn(observed: false)
    digestRows()
  }
  func apply(revision: UInt64, change: TranscriptChange) {
    let refreshDigest = TranscriptDigest.isAffected(by: change.rows, in: rows)
    let pendingGen = pendingMessages.generation
    do throws(RowOpMismatch) {
      if !change.rows.isEmpty { try applyRowOps(change.rows, to: &rows) }
    } catch {
      publishRowChanges(.reset)
      record(.RowOps(message: error.detail))
      core.openSession(sessionId: sessionID)
      return
    }
    for op in change.rows {
      switch op {
      case .insert(_, let row), .update(_, let row):
        if Self.isInProgressActivity(row) {
          inProgressActivityRowIDs.insert(row.id)
        } else {
          inProgressActivityRowIDs.remove(row.id)
        }
      case .remove(let id): inProgressActivityRowIDs.remove(id)
      }
    }
    if let header = Self.known(change.header) { set(\.header, header) }
    if let sections = change.sections, sections != self.sections {
      self.sections = sections
      relayReportedMode()
    }
    self.revision = revision
    retireEchoedMessages()
    if !change.rows.isEmpty { publishRowChanges(.patch(change.rows)) }
    if !rowWatches.isEmpty {
      let touched = Set(
        change.rows.map {
          switch $0 {
          case .insert(_, let row), .update(_, let row): row.id
          case .remove(let id): id
          }
        })
      for id in touched { rowWatches[id]?.refresh(from: rows) }
    }
    timeTurn(observed: true)
    if refreshDigest || pendingGen != pendingMessages.generation { digestRows() }
  }
  private func retireEchoedMessages() {
    composer.settleConfirmedSend()
    guard !pendingMessages.entries.isEmpty else { return }
    let retired = pendingMessages.retireEchoes(in: rows)
    guard !retired.isEmpty else { return }
    let matched = PendingMessages.matchedQueueInfo(for: retired, in: composer.nativeQueue)
    composer.retireNativeQueueItems(ids: matched.ids, texts: matched.texts)
  }
  private static func known(_ header: SessionHeader?) -> SessionHeader? {
    header?.isPlaceholder == true ? nil : header
  }
  private static func isInProgressActivity(_ row: Row) -> Bool {
    !row.isActivityOnly && row.activity?.status == "in_progress"
  }
  private func digestRows() {
    let pending = pendingMessages.entries.isEmpty ? [] : pendingMessages.rows
    let digest = TranscriptDigest(
      rows: rows, pending: pending, hasInProgressActivity: !inProgressActivityRowIDs.isEmpty)
    if digest.activityTitle == nil, !inProgressActivityRowIDs.isEmpty {
      inProgressActivityRowIDs.removeAll(keepingCapacity: true)
    }
    set(\.transcriptDigest, digest)
  }
  private func timeTurn(observed: Bool) {
    let running = isRunning
    guard turnTimer.isRunning != running else { return }
    var timer = turnTimer
    timer.update(
      isRunning: running, observed: observed,
      responseIDs: {
        let start = rows.lastIndex { $0.role == .user }.map { $0 + 1 } ?? rows.startIndex
        var seen = Set<String>()
        return rows[start...].compactMap(\.responseId).filter { seen.insert($0).inserted }
      }())
    set(\.turnTimer, timer)
  }
  func linkChanged(_ state: LinkState) {
    set(\.link, state)
    if state != .live, isHydrated { isHydrated = false }
    updateVisibleLinkDisruption(for: state)
    switch state {
    case .live: connectionRecovered()
    case .reconnecting(let reason, _, _) where reason.isSessionNotFound: recordStreamFailure(reason)
    case .failed(let error):
      recordStreamFailure(error)
      if error.isSessionNotFound { closed() }
    default: break
    }
  }
  private func updateVisibleLinkDisruption(for state: LinkState) {
    switch state {
    case .live, .idle, .connecting:
      linkGraceTask?.cancel()
      linkGraceTask = nil
      set(\.visibleLinkDisruption, nil)
    case .closed, .stopped:
      linkGraceTask?.cancel()
      linkGraceTask = nil
      set(\.visibleLinkDisruption, state)
    case .failed(let error) where !error.isConnectivityProblem:
      linkGraceTask?.cancel()
      linkGraceTask = nil
      set(\.visibleLinkDisruption, state)
    case .reconnecting, .failed:
      if visibleLinkDisruption != nil || streamWarningDelay == .zero {
        linkGraceTask?.cancel()
        linkGraceTask = nil
        set(\.visibleLinkDisruption, state)
      } else if linkGraceTask == nil {
        let delay = streamWarningDelay
        linkGraceTask = Task { [weak self] in
          guard await sleepIfNotCancelled(for: delay), let self else { return }
          self.linkGraceTask = nil
          if case .reconnecting = self.link {
            self.set(\.visibleLinkDisruption, self.link)
          } else if case .failed = self.link {
            self.set(\.visibleLinkDisruption, self.link)
          }
        }
      }
    }
  }
  func hydrated() {
    linkGraceTask?.cancel()
    offlineGraceTask?.cancel()
    (linkGraceTask, offlineGraceTask) = (nil, nil)
    set(\.visibleLinkDisruption, nil)
    set(\.visibleOffline, false)
    set(\.isHydrated, true)
    set(\.answeredNotFoundBeforeLoading, false)
    hasLoaded = true
    composer.streamReady()
  }
  func historyPagingChanged(hasOlder: Bool, isLoading: Bool) {
    set(\.hasOlderHistory, hasOlder)
    guard isLoading != isLoadingOlderHistory else { return }
    isLoadingOlderHistory = isLoading
    if !isLoading { olderHistoryReads += 1 }
  }
  func failure(_ message: String) { set(\.lastFailure, message) }
  func closed() { (isClosed, isHydrated) = (true, false) }
  func superseded(by target: String) { set(\.supersededBy, target) }
  func recordStreamFailure(_ error: CoreError) {
    if error.isSessionNotFound {
      if !hasLoaded { answeredNotFoundBeforeLoading = true }
      return
    }
    if !error.isConnectivityProblem { record(error) }
  }
  func record(_ error: CoreError) {
    if error.isRunnerUnavailable {
      set(\.runnerUnavailable, error)
    } else {
      errors.appendCapped(error, limit: 50)
    }
  }
  /// The store holds readers weakly. Only a transcript that has actually read rows tracks changes.
  public func observeRowChanges() -> ConversationRowChanges {
    let reader = ConversationRowChanges()
    rowChangeReaders.add(reader)
    return reader
  }
  private func publishRowChanges(_ batch: ConversationRowChanges.Batch) {
    for reader in rowChangeReaders.allObjects { reader.record(batch) }
  }
  /// The transcript's latest request, which tells the plan's Stop what followed it.
  public var latestRequest: LatestRequest? {
    LatestRequest.of(rows: rows, pending: pendingMessages.rows)
  }
  func offlineChanged(_ offline: Bool) {
    set(\.isOffline, offline)
    if !offline {
      offlineGraceTask?.cancel()
      offlineGraceTask = nil
      set(\.visibleOffline, false)
    } else if !hasLoaded || streamWarningDelay == .zero || visibleOffline {
      offlineGraceTask?.cancel()
      offlineGraceTask = nil
      set(\.visibleOffline, true)
    } else if offlineGraceTask == nil {
      let delay = streamWarningDelay
      offlineGraceTask = Task { [weak self] in
        guard await sleepIfNotCancelled(for: delay), let self else { return }
        self.offlineGraceTask = nil
        if self.isOffline { self.set(\.visibleOffline, true) }
      }
    }
  }
  func connectionRecovered() {
    if errors.contains(where: \.isConnectivityProblem) {
      errors.removeAll(where: \.isConnectivityProblem)
    }
    if let err = composer.lastError, err.isConnectivityProblem, !composer.isBlocked {
      composer.lastError = nil
    }
  }
  func showSending(_ text: String, attachments: [Attachment] = []) -> String? {
    sendCount += 1
    composer.noteNewPendingMessage(text)
    let settings = header?.settings
    let awaitsRead =
      isRunning
      && (isNativeTerminalHarness(settings?.wrapper ?? composer.configuration?.wrapper)
        || isNativeTerminalHarness(settings?.harness ?? composer.configuration?.harness))
    let rowID = pendingMessages.add(
      text: text, attachments: attachments, transcript: rows,
      awaitingAgentSince: awaitsRead ? Date() : nil)
    if let rowID, !isRunning { sendingListStatus[rowID] = listStatus.expect(.running) }
    digestRows()
    return rowID
  }
  func commandPosted() { sendCount += 1 }
  func messageAccepted(_ rowID: String?, _ sent: MessageSent, queued: Bool = false) {
    guard let rowID else { return }
    sendingListStatus[rowID] = nil
    pendingMessages.acknowledge(
      rowID, itemID: sent.itemId, pendingID: sent.pendingId, queued: queued)
    retireEchoedMessages()
    digestRows()
  }
  func messageNotSent(_ rowID: String?) {
    guard let rowID else { return }
    sendingListStatus.removeValue(forKey: rowID)?.withdraw()
    pendingMessages.withdraw(rowID)
    digestRows()
  }
  private func relayReportedMode() {
    let settings = header?.settings
    if let settings, !composer.acceptsTerminalSettings(settings) { return }
    let control = goalControl(
      wrapper: settings?.wrapper ?? composer.configuration?.wrapper, harness: settings?.harness,
      agentName: nil, parentId: nil)
    let section =
      switch control {
      case .managed: sections.first { $0.id == "approval" }
      case .command: sections.first { $0.id == "permission" }
      case nil: sections.first { $0.id == "approval" } ?? sections.first { $0.id == "permission" }
      }
    composer.harnessReported(mode: section?.details.first { $0.id == "mode" }?.text)
  }
  // swiftlint:disable discouraged_optional_collection
  /// The cost tags of this session and every agent under it, by session id.
  public func agentCostTags() async throws(CoreError) -> [String: String]? {
    try await sessionCall {
      try await $0.agentCostTags(sessionId: $1)?.keyedFirst { ($0.id, $0.label) }
    }
  }
  // swiftlint:enable discouraged_optional_collection
  /// A page of `sessionID`'s items as raw JSON, oldest first, after `cursor`.
  public func executionLogPage(of sessionID: String, after cursor: String?) async throws(CoreError)
    -> RawSessionItemsPage
  { try await call { try await $0.rawSessionItems(sessionId: sessionID, after: cursor) } }
  /// The events kept from `sessionID`'s open stream, those after the `after` index only.
  public func streamLog(of sessionID: String, after: UInt64?) -> [StreamLogEvent] {
    core.sessionStreamLog(sessionId: sessionID, after: after)
  }
  /// Asks the server to wake the session's sandbox and start its agent, or to stop the agent.
  @discardableResult public func performSandboxOperation(_ operation: SandboxOperation)
    async throws(CoreError) -> SandboxOperationOutcome
  { try await sessionCall { try await $0.sandboxOperation(sessionId: $1, operation: operation) } }
  /// The server's hosts, for Switch Host and Resume on a Machine.
  public func hosts() async throws(CoreError) -> [CreationHost] { try await invoke(Core.hosts) }
  /// A folder on `hostID` (its home when `path` is `nil`).
  public func hostDirectory(hostID: String, path: String?) async throws(CoreError)
    -> HostDirectoryListing
  { try await call { try await $0.hostDirectory(hostId: hostID, path: path) } }
  /// Stops the session where it runs now, as a switch away from an online host does first.
  public func stopForHostSwitch() async throws(CoreError) { try await sCall(Core.stopSession) }
  /// Moves the session to `hostID`, starting its runner in `workspace` there.
  public func switchHost(to hostID: String, workspace: String) async throws(CoreError)
    -> RunnerLaunch
  {
    try await sessionCall {
      try await $0.switchSessionHost(sessionId: $1, hostId: hostID, workspace: workspace)
    }
  }
  /// The new sandboxes Switch Host offers: providers that take a moved session.
  public func sandboxMoveOptions() async throws(CoreError) -> [SandboxProviderOption] {
    try await invoke(Core.sandboxMoveOptions)
  }
  /// Moves the session into a new sandbox of `provider`, cloning `repository` at `branch`.
  public func moveToSandbox(provider: String, repository: String, branch: String)
    async throws(CoreError) -> SandboxMoveOutcome
  {
    try await sessionCall {
      try await $0.moveSessionToSandbox(
        sessionId: $1, provider: provider, repository: repository, branch: branch)
    }
  }
  /// Starts the session, bound to no host, on `hostID` in `workspace`.
  public func resume(onHost hostID: String, workspace: String, git: CreationGit?)
    async throws(CoreError)
  {
    try await sessionCall {
      _ = try await $0.resumeSessionOnHost(
        sessionId: $1, hostId: hostID, workspace: workspace, git: git)
    }
  }
  /// The sign-in the session's terminal waits on now.
  public func signInLink() async throws(CoreError) -> SessionSignInLink {
    try await sCall(Core.sessionSignInLink)
  }
}
/// The transcript facts the session status line reads.
public struct TranscriptDigest: Equatable, Sendable {
  /// No transcript rows yet.
  public var isEmpty: Bool
  /// The last transcript row was interrupted.
  public var lastInterrupted: Bool
  /// The latest user input echoed by the harness, excluding local previews and failed deliveries.
  public var lastConsumedPrompt: String?
  /// The latest in-progress tool's title.
  public var activityTitle: String?
  static func isAffected(by ops: [RowOp], in rows: [Row]) -> Bool {
    ops.contains { op in
      guard case .update(let idx, let updated) = op, rows.indices.contains(Int(idx))
      else { return true }
      let prev = rows[Int(idx)]
      if prev.role == .user || updated.role == .user { return prev != updated }
      return prev.isActivityOnly != updated.isActivityOnly
        || prev.interrupted != updated.interrupted
        || prev.activity?.status != updated.activity?.status
        || prev.activity?.title != updated.activity?.title
    }
  }
  /// The digest of `rows`.
  public init(rows: [Row]) {
    self.init(rows: rows, pending: [], hasInProgressActivity: true)
  }
  init(rows: [Row], pending: [Row], hasInProgressActivity: Bool) {
    var (foundRow, interrupted, foundPrompt, foundActivity) = (false, false, false, !hasInProgressActivity)
    var (consumedPrompt, activeTitle): (String?, String?) = (nil, nil)
    func visit(_ slice: [Row]) -> Bool {
      for index in slice.indices.reversed() {
        let row = slice[index]
        guard !row.isActivityOnly else { continue }
        if !foundRow {
          (foundRow, interrupted) = (true, row.interrupted)
        }
        if !foundPrompt, row.role == .user, !row.isEphemeral, row.startupDelivery == nil {
          foundPrompt = true
          consumedPrompt = row.text.isEmpty ? row.attachments.first?.title : row.text
        }
        if !foundActivity, row.activity?.status == "in_progress" {
          foundActivity = true
          activeTitle = row.activity?.title
        }
        if foundPrompt, foundActivity { return true }
      }
      return false
    }
    if !visit(pending) { _ = visit(rows) }
    (isEmpty, lastInterrupted, lastConsumedPrompt, activityTitle) = (!foundRow, interrupted, consumedPrompt, activeTitle)
  }
}
/// The row operations since one transcript reader's last publication.
@Observable public final class ConversationRowChanges {
  /// A full replacement or the ordered edits since this reader last read its rows.
  public enum Batch {
    case reset
    case patch([RowOp])
  }
  /// Changes for every row patch or replacement, even when the core reopens at an earlier revision.
  public private(set) var generation: UInt64 = 0
  @ObservationIgnored private var needsReset = true
  @ObservationIgnored private var pending: [RowOp] = []
  fileprivate func record(_ batch: Batch) {
    generation &+= 1
    guard !needsReset else { return }
    guard case .patch(let ops) = batch, pending.count + ops.count <= 512 else {
      (needsReset, pending) = (true, [])
      return
    }
    pending.append(contentsOf: ops)
  }
  /// Consumes a batch. A reset asks the reader to use the authoritative rows.
  public func takeChanges() -> Batch {
    defer { (needsReset, pending) = (false, []) }
    return needsReset ? .reset : .patch(pending)
  }
}
/// One row of a conversation, observed apart from the others.
@Observable public final class RowWatch {
  /// The watched row's id.
  public let rowID: String
  /// The row, or `nil` while the transcript does not have it.
  public private(set) var row: Row?
  init(rowID: String, row: Row?) { (self.rowID, self.row) = (rowID, row) }
  func refresh(from rows: [Row]) { setIfChanged(self, \.row, rows.first { $0.id == rowID }) }
}
/// Why a row operation did not fit the rows it was applied to.
public struct RowOpMismatch: Error, Equatable, Sendable {
  /// What did not fit.
  public let detail: String
}
/// Applies `ops` to `rows` in order, with the core's reference semantics (`apply_row_ops`).
public func applyRowOps(_ ops: [RowOp], to rows: inout [Row]) throws(RowOpMismatch) {
  try applyRowOps(ops, to: &rows, id: \.id, project: { $0 })
}
/// Applies the same ordered operations to a view's mirror.
public func applyRowOps<Value>(
  _ ops: [RowOp], to rows: inout [Value], id: KeyPath<Value, String>, project: (Row) -> Value
) throws(RowOpMismatch) {
  var prefix: [Value] = []
  for op in ops {
    guard case .insert(let index, let row) = op, Int(index) == prefix.count else { break }
    prefix.append(project(row))
  }
  if !prefix.isEmpty { rows.insert(contentsOf: prefix, at: 0) }
  for op in ops.dropFirst(prefix.count) {
    switch op {
    case .insert(let index, let row):
      let pos = Int(index)
      guard pos <= rows.count
      else { throw RowOpMismatch(detail: "insert at \(index) is past \(rows.count) rows") }
      rows.insert(project(row), at: pos)
    case .update(let index, let row):
      let pos = Int(index)
      guard pos < rows.count
      else { throw RowOpMismatch(detail: "update at \(index) is past \(rows.count) rows") }
      guard rows[pos][keyPath: id] == row.id else {
        throw RowOpMismatch(
          detail: "update at \(index) targets \(rows[pos][keyPath: id]), not \(row.id)")
      }
      rows[pos] = project(row)
    case .remove(let removed):
      guard let pos = rows.firstIndex(where: { $0[keyPath: id] == removed })
      else { throw RowOpMismatch(detail: "no row \(removed) to remove") }
      rows.remove(at: pos)
    }
  }
}
/// The transcript's latest request.
public struct LatestRequest: Equatable, Sendable {
  /// Its row.
  public var id: String
  /// It is the plan's stop message.
  public var isStop: Bool
  /// A message sent here that the server hasn't echoed yet.
  public var isPending = false
  /// The latest request: the newest message waiting for its echo, else the newest user row.
  public static func of(rows: [Row], pending: [Row]) -> Self? {
    if let row = pending.last {
      return Self(id: row.id, isStop: isStopPlanMessage(text: row.text), isPending: true)
    }
    return rows.last { $0.role == .user }.map {
      Self(id: $0.id, isStop: isStopPlanMessage(text: $0.text))
    }
  }
}
struct PlanStopSettlement {
  private var messageIDs: Set<String> = []
  mutating func stopping(working: Bool, latest: LatestRequest?) -> Bool {
    guard let latest, latest.isStop, !latest.isPending, !messageIDs.contains(latest.id)
    else { return false }
    if working { return true }
    messageIDs.insert(latest.id)
    return false
  }
}
/// Times the turns a conversation sees run.
public struct TurnTimer: Equatable, Sendable {
  /// When the running turn started, when this client saw it start.
  public private(set) var startedAt: Date?
  /// How long each timed turn worked, by the response ids its rows carry.
  public private(set) var durations: [String: TimeInterval] = [:]
  fileprivate var isRunning = false
  /// Creates a timer with no turns.
  public init() {}
  /// Records the conversation's state.
  public mutating func update(
    isRunning running: Bool, observed: Bool, responseIDs: @autoclosure () -> [String],
    now: Date = Date()
  ) {
    defer { isRunning = running }
    if running {
      if !isRunning, observed { startedAt = now }
      return
    }
    if isRunning, let start = startedAt {
      let worked = max(0, now.timeIntervalSince(start))
      for id in responseIDs() { durations[id] = worked }
    }
    startedAt = nil
  }
}
