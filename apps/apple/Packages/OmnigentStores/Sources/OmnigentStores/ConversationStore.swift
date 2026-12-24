public import Foundation
public import Observation
public import OmnigentCoreFFI

/// One open conversation, updated in place from the core’s transcript events.
@Observable
public final class ConversationStore {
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
      let settings = header?.settings
      composer.mcp.updateSession(.init(settings))
      if settings.map(composer.acceptsTerminalSettings) != false {
        tools.scopeGoal(to: .init(harness: settings?.harness, wrapper: settings?.wrapper))
        tools.observeGoal(header?.goalObservation)
      }
      relayTerminalReports(after: oldValue)
      let online = header?.settings?.hostOnline
      if online == true, online != oldValue?.settings?.hostOnline { composer.hostCameOnline() }
      if runnerUnavailable != nil,
        header?.settings?.runnerOnline == true || header?.status == .running
      {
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
  @ObservationIgnored let rowChangeReaders = NSHashTable<ConversationRowChanges>
    .weakObjects()
  @ObservationIgnored private var rowWatches = RowWatches()

  init(
    sessionID: String, core: ClientCore,
    pendingComposer: ComposerStore? = nil,
    listStatus: ListStatusExpectation = ListStatusExpectation()
  ) {
    self.sessionID = sessionID
    self.core = core
    self.listStatus = listStatus
    decisions = DecisionStore(sessionID: sessionID, core: core, listStatus: listStatus)
    composer = pendingComposer ?? ComposerStore(sessionID: sessionID, core: core)
    tools = SessionToolsStore(sessionID: sessionID, core: core)
    composer.conversationFacts = { [weak self] in self?.composerFacts }
    composer.transcript = self
  }

  private var composerFacts: ConversationFacts {
    let usage = sections.first { $0.id == "usage" }
    let settings = header?.settings
    func number(_ id: String) -> UInt64? {
      usage?.details.first { $0.id == id }.flatMap { UInt64($0.text) }
    }
    return ConversationFacts(
      tokensUsed: number("context_tokens"), contextWindow: number("context_window"),
      items: transcriptRows.count, isRunning: isRunning, hostOnline: settings?.hostOnline ?? false,
      permissionLevel: header?.permissionLevel)
  }

  /// Observes the row `rowID` on its own, for a view that shows only that row (see ``RowWatch``).
  public func watchRow(_ rowID: String) -> RowWatch {
    // `_rows` is the untracked storage: a body calling this must not depend on every row.
    rowWatches.watch(rowID) { _rows }
  }

  /// What the transcript shows: ``rows``, then the messages still waiting for their echo.
  public var displayRows: [Row] {
    pendingMessages.entries.isEmpty ? rows : rows + pendingMessages.rows
  }

  /// Changes whenever ``displayRows`` does.
  public var displayRevision: UInt64 { revision &+ pendingMessages.generation }

  /// Rows that belong in the transcript.
  public var transcriptRows: [Row] { rows.filter { !$0.isActivityOnly } }

  /// Routine bookkeeping rows for an activity drawer.
  public var activityRows: [Row] { rows.filter(\.isActivityOnly) }

  /// Whether a turn is running.
  public var isRunning: Bool { header?.status == .running }

  /// Stops the active turn.
  public func interrupt() async {
    let expectation = listStatus.expect(.idle)
    do {
      try await core.interrupt(sessionId: sessionID)
    } catch {
      expectation.withdraw()
      record(coreError(error))
    }
  }

  /// The session's metadata and full history as JSON Lines, in the web's export format.
  public func exportTranscript() async throws(CoreError) -> String {
    try await mapCoreError { try await core.exportTranscript(sessionId: sessionID) }
  }

  /// The bytes of one of the session's uploaded files, for an inline preview.
  public func attachmentPreview(reference: String) async throws(CoreError) -> Data {
    try await mapCoreError {
      try await core.attachmentPreview(sessionId: sessionID, reference: reference).data
    }
  }

  /// Recovers the failed turn as `recovery` says (the error card's Retry).
  public func recoverTurn(_ recovery: FailureRecovery) async {
    do {
      guard try await !core.recoverTurn(sessionId: sessionID, recovery: recovery) else { return }
      record(
        .InvalidState(
          message: recovery == .resume
            ? "The session is already connected; nothing was recovered."
            : "The retry was not accepted."))
    } catch {
      record(coreError(error))
    }
  }

  /// Reads the Agent info of this session's agent `agentID`. A failure is kept in ``errors``.
  public func loadAgentInfo(agentID: String) async {
    do {
      let info = try await core.agentInfo(sessionId: sessionID, agentId: agentID)
      if info != agentInfo { agentInfo = info }
    } catch {
      record(coreError(error))
    }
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
    self.revision = revision
    self.rows = rows
    let header = Self.known(header)
    if header != self.header { self.header = header }
    if sections != self.sections { self.sections = sections }
    relayReportedMode()
    decisions.replace(cards)
    retireEchoedMessages()
    publishRowChanges(.reset)
    rowWatches.refreshAll(from: rows)
    timeTurn(observed: false)
    digestRows()
  }

  func apply(revision: UInt64, change: TranscriptChange) {
    let refreshDigest = TranscriptDigest.isAffected(by: change.rows, in: rows)
    let pendingGeneration = pendingMessages.generation
    do throws(RowOpMismatch) {
      if !change.rows.isEmpty { try applyRowOps(change.rows, to: &rows) }
    } catch {
      // The store diverged from the core; reopening asks the core for a full reset.
      publishRowChanges(.reset)
      record(.RowOps(message: error.detail))
      core.openSession(sessionId: sessionID)
      return
    }
    // Setting an observed property notifies even when the value is unchanged.
    if let header = Self.known(change.header), header != self.header { self.header = header }
    if let sections = change.sections, sections != self.sections {
      self.sections = sections
      relayReportedMode()
    }
    self.revision = revision
    retireEchoedMessages()
    if !change.rows.isEmpty { publishRowChanges(.patch(change.rows)) }
    rowWatches.refresh(touchedBy: change.rows, in: rows)
    timeTurn(observed: true)
    if refreshDigest || pendingGeneration != pendingMessages.generation { digestRows() }
  }

  private func retireEchoedMessages() {
    composer.settleConfirmedSend()
    if !pendingMessages.entries.isEmpty { pendingMessages.retireEchoes(in: rows) }
  }

  private static func known(_ header: SessionHeader?) -> SessionHeader? {
    header?.isPlaceholder == true ? nil : header
  }

  private func digestRows() {
    let digest = TranscriptDigest(rows: displayRows)
    if digest != transcriptDigest { transcriptDigest = digest }
  }

  private func timeTurn(observed: Bool) {
    let running = isRunning
    var timer = turnTimer
    timer.update(isRunning: running, observed: observed, responseIDs: latestTurnResponseIDs())
    if timer != turnTimer { turnTimer = timer }
  }

  private func latestTurnResponseIDs() -> [String] {
    let start = rows.lastIndex { $0.role == .user }.map { $0 + 1 } ?? rows.startIndex
    var seen = Set<String>()
    return rows[start...].compactMap(\.responseId).filter { seen.insert($0).inserted }
  }

  func linkChanged(_ state: LinkState) {
    if state != link { link = state }
    if state != .live, isHydrated { isHydrated = false }
    switch state {
    case .live: connectionRecovered()
    case .reconnecting(let reason, _, _) where reason.isSessionNotFound: recordStreamFailure(reason)
    case .failed(let error):
      recordStreamFailure(error)
      if error.isSessionNotFound { closed() }
    default: break
    }
  }

  func hydrated() {
    if !isHydrated { isHydrated = true }
    if answeredNotFoundBeforeLoading { answeredNotFoundBeforeLoading = false }
    hasLoaded = true
    composer.streamReady()
  }

  func historyPagingChanged(hasOlder: Bool, isLoading: Bool) {
    if hasOlder != hasOlderHistory { hasOlderHistory = hasOlder }
    guard isLoading != isLoadingOlderHistory else { return }
    isLoadingOlderHistory = isLoading
    if !isLoading { olderHistoryReads += 1 }
  }

  func failure(_ message: String) { if message != lastFailure { lastFailure = message } }

  func closed() {
    if !isClosed { isClosed = true }
    if isHydrated { isHydrated = false }
  }

  func superseded(by target: String) { if target != supersededBy { supersededBy = target } }

  func recordStreamFailure(_ error: CoreError) {
    if error.isSessionNotFound {
      if !hasLoaded { answeredNotFoundBeforeLoading = true }
      return
    }
    if !error.isConnectivityProblem { record(error) }
  }

  func record(_ error: CoreError) {
    if error.isRunnerUnavailable {
      if error != runnerUnavailable { runnerUnavailable = error }
      return
    }
    errors.append(error)
    if errors.count > 50 { errors.removeFirst(errors.count - 50) }
  }

  // MARK: - Relays, Logs, Costs, Hosts & Sandbox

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

  func offlineChanged(_ offline: Bool) { if offline != isOffline { isOffline = offline } }

  func connectionRecovered() {
    if errors.contains(where: \.isConnectivityProblem) {
      errors.removeAll { $0.isConnectivityProblem }
    }
    if let error = composer.lastError, error.isConnectivityProblem, !composer.isBlocked {
      composer.lastError = nil
    }
  }

  func showSending(_ text: String, attachments: [Attachment] = []) -> String? {
    sendCount += 1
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

  private func relayTerminalReports(after previous: SessionHeader?) {
    let settings = header?.settings
    guard
      settings?.baseModel != previous?.settings?.baseModel
        || settings?.reportedReasoningEffort != previous?.settings?.reportedReasoningEffort
        || settings?.agentId != previous?.settings?.agentId
        || settings?.harness != previous?.settings?.harness
        || settings?.wrapper != previous?.settings?.wrapper
    else { return }
    composer.adoptTerminalReports(settings)
  }

  private func relayReportedMode() {
    let settings = header?.settings
    if let settings, !composer.acceptsTerminalSettings(settings) { return }
    let wrapper = settings?.wrapper ?? composer.configuration?.wrapper
    let control = goalControl(
      wrapper: wrapper, harness: settings?.harness, agentName: nil, parentId: nil)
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
    try await mapCoreError {
      try await core.agentCostTags(sessionId: sessionID)?.keyedFirst { ($0.id, $0.label) }
    }
  }
  // swiftlint:enable discouraged_optional_collection

  /// A page of `sessionID`'s items as raw JSON, oldest first, after `cursor`.
  public func executionLogPage(
    of sessionID: String, after cursor: String?
  ) async throws(CoreError) -> RawSessionItemsPage {
    try await mapCoreError { try await core.rawSessionItems(sessionId: sessionID, after: cursor) }
  }

  /// The events kept from `sessionID`'s open stream, those after the `after` index only.
  public func streamLog(of sessionID: String, after: UInt64?) -> [StreamLogEvent] {
    core.sessionStreamLog(sessionId: sessionID, after: after)
  }

  /// Asks the server to wake the session's sandbox and start its agent, or to stop the agent.
  @discardableResult
  public func performSandboxOperation(
    _ operation: SandboxOperation
  ) async throws(CoreError) -> SandboxOperationOutcome {
    try await mapCoreError {
      try await core.sandboxOperation(sessionId: sessionID, operation: operation)
    }
  }

  /// The server's hosts, for Switch Host and Resume on a Machine.
  public func hosts() async throws(CoreError) -> [CreationHost] {
    try await mapCoreError { try await core.hosts() }
  }

  /// A folder on `hostID` (its home when `path` is `nil`).
  public func hostDirectory(
    hostID: String, path: String?
  ) async throws(CoreError) -> HostDirectoryListing {
    try await mapCoreError { try await core.hostDirectory(hostId: hostID, path: path) }
  }

  /// Stops the session where it runs now, as a switch away from an online host does first.
  public func stopForHostSwitch() async throws(CoreError) {
    try await mapCoreError { try await core.stopSession(sessionId: sessionID) }
  }

  /// Moves the session to `hostID`, starting its runner in `workspace` there.
  public func switchHost(
    to hostID: String, workspace: String
  ) async throws(CoreError) -> RunnerLaunch {
    try await mapCoreError {
      try await core.switchSessionHost(sessionId: sessionID, hostId: hostID, workspace: workspace)
    }
  }

  /// The new sandboxes Switch Host offers: providers that take a moved session.
  public func sandboxMoveOptions() async throws(CoreError) -> [SandboxProviderOption] {
    try await mapCoreError { try await core.sandboxMoveOptions() }
  }

  /// Moves the session into a new sandbox of `provider`, cloning `repository` at `branch`.
  public func moveToSandbox(
    provider: String, repository: String, branch: String
  ) async throws(CoreError) -> SandboxMoveOutcome {
    try await mapCoreError {
      try await core.moveSessionToSandbox(
        sessionId: sessionID, provider: provider, repository: repository, branch: branch)
    }
  }

  /// Starts the session, bound to no host, on `hostID` in `workspace`.
  public func resume(
    onHost hostID: String, workspace: String, git: CreationGit?
  ) async throws(CoreError) {
    try await mapCoreError {
      _ = try await core.resumeSessionOnHost(
        sessionId: sessionID, hostId: hostID, workspace: workspace, git: git)
    }
  }

  /// The sign-in the session's terminal waits on now.
  public func signInLink() async throws(CoreError) -> SessionSignInLink {
    try await mapCoreError { try await core.sessionSignInLink(sessionId: sessionID) }
  }
}

// MARK: - TranscriptDigest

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
    ops.contains { operation in
      guard case .update(let index, let updated) = operation, rows.indices.contains(Int(index))
      else { return true }
      let previous = rows[Int(index)]
      if previous.role == .user || updated.role == .user { return previous != updated }
      return previous.isActivityOnly != updated.isActivityOnly
        || previous.interrupted != updated.interrupted
        || previous.activity?.status != updated.activity?.status
        || previous.activity?.title != updated.activity?.title
    }
  }

  /// The digest of `rows`.
  public init(rows: [Row]) {
    let transcript = rows.lazy.filter { !$0.isActivityOnly }
    isEmpty = transcript.isEmpty
    lastInterrupted = transcript.last?.interrupted == true
    if let input = transcript.last(where: {
      $0.role == .user && !$0.isEphemeral && $0.startupDelivery == nil
    }) {
      lastConsumedPrompt = input.text.isEmpty ? input.attachments.first?.title : input.text
    }
    activityTitle =
      transcript.last { $0.activity?.status == "in_progress" }?.activity?.title
  }
}

// MARK: - ConversationRowChanges & RowWatch

/// The row operations since one transcript reader's last publication.
@Observable
public final class ConversationRowChanges {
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
    guard case .patch(let operations) = batch, pending.count + operations.count <= 512 else {
      needsReset = true
      pending.removeAll()
      return
    }
    pending.append(contentsOf: operations)
  }

  /// Consumes a batch. A reset asks the reader to use the authoritative rows.
  public func takeChanges() -> Batch {
    defer {
      needsReset = false
      pending = []
    }
    return needsReset ? .reset : .patch(pending)
  }
}

/// One row of a conversation, observed apart from the others.
@Observable
public final class RowWatch {
  /// The watched row's id.
  public let rowID: String
  /// The row, or `nil` while the transcript does not have it.
  public private(set) var row: Row?

  init(rowID: String, row: Row?) {
    self.rowID = rowID
    self.row = row
  }

  func refresh(from rows: [Row]) {
    let current = rows.first { $0.id == rowID }
    if current != row { row = current }
  }
}

struct RowWatches {
  private var watches: [String: RowWatch] = [:]

  mutating func watch(_ rowID: String, rows: () -> [Row]) -> RowWatch {
    if let watch = watches[rowID] { return watch }
    let watch = RowWatch(rowID: rowID, row: rows().first { $0.id == rowID })
    watches[rowID] = watch
    return watch
  }

  func refreshAll(from rows: [Row]) { for watch in watches.values { watch.refresh(from: rows) } }

  func refresh(touchedBy ops: [RowOp], in rows: [Row]) {
    guard !watches.isEmpty else { return }
    var touched = Set<String>()
    for operation in ops {
      switch operation {
      case .insert(_, let row), .update(_, let row): touched.insert(row.id)
      case .remove(let id): touched.insert(id)
      }
    }
    for id in touched { watches[id]?.refresh(from: rows) }
  }
}

// MARK: - TranscriptRowOps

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
  let inserted = prependHistory(ops, to: &rows, project: project)
  for operation in ops.dropFirst(inserted) {
    switch operation {
    case .insert(let index, let row):
      let position = Int(index)
      guard position <= rows.count else {
        throw RowOpMismatch(detail: "insert at \(index) is past \(rows.count) rows")
      }
      rows.insert(project(row), at: position)
    case .update(let index, let row):
      let position = Int(index)
      guard position < rows.count else {
        throw RowOpMismatch(detail: "update at \(index) is past \(rows.count) rows")
      }
      guard rows[position][keyPath: id] == row.id else {
        throw RowOpMismatch(
          detail: "update at \(index) targets \(rows[position][keyPath: id]), not \(row.id)")
      }
      rows[position] = project(row)
    case .remove(let removed):
      guard let position = rows.firstIndex(where: { $0[keyPath: id] == removed }) else {
        throw RowOpMismatch(detail: "no row \(removed) to remove")
      }
      rows.remove(at: position)
    }
  }
}

private func prependHistory<Value>(
  _ ops: [RowOp], to rows: inout [Value], project: (Row) -> Value
) -> Int {
  // A history page arrives as adjacent inserts at the start. Move the retained suffix once.
  var prefix: [Value] = []
  for operation in ops {
    guard case .insert(let index, let row) = operation, Int(index) == prefix.count else { break }
    prefix.append(project(row))
  }
  if !prefix.isEmpty { rows.insert(contentsOf: prefix, at: 0) }
  return prefix.count
}

// MARK: - PlanStop & TurnTimer

/// The plan's Stop, from its press until the session is seen to stop working.
public struct PlanStop: Equatable, Sendable {
  /// Tells one Stop from the next.
  public let id: Int
  /// The transcript's latest request when Stop was pressed.
  public let baselineRequestID: String?
  /// The session took the stop message.
  public var sent = false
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
    guard let row = rows.last(where: { $0.role == .user }) else { return nil }
    return Self(id: row.id, isStop: isStopPlanMessage(text: row.text))
  }
}

struct PlanStopSettlement {
  private var stopIDs: Set<Int> = []
  private var messageIDs: Set<String> = []

  mutating func stopping(_ stop: PlanStop?, working: Bool, latest: LatestRequest?) -> Bool {
    if let stop, !stopIDs.contains(stop.id) {
      let followed = latest.map { !$0.isStop && $0.id != stop.baselineRequestID } ?? false
      if !followed, !stop.sent || working { return true }
      stopIDs.insert(stop.id)
      if !followed, let latest, latest.isStop { messageIDs.insert(latest.id) }
      return false
    }
    // Only an echoed stop message stands in: one still on its way may yet fail.
    guard let latest, latest.isStop, !latest.isPending, !messageIDs.contains(latest.id) else {
      return false
    }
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
  private var isRunning = false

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
