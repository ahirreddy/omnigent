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
  /// How many messages and commands were posted from here. The transcript goes to its newest
  /// row for each one, which rows alone cannot tell from a message that arrived.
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
  /// The last terminal or browser read found the runner offline: the agent is asleep until a
  /// message relaunches it. A panel state, not a session error.
  public private(set) var runnerUnavailable: CoreError?
  /// The core closed the session (removed or access lost).
  public private(set) var isClosed = false
  /// The session the conversation continues in, when superseded.
  public private(set) var supersededBy: String?
  /// The rows are what this device saved, because the server cannot be reached.
  public internal(set) var isOffline = false
  /// When the running turn started and how long finished turns worked, for the turns this
  /// store saw start.
  public private(set) var turnTimer = TurnTimer()
  /// What the status line needs from the rows. Changes only when those facts do, so views that
  /// read it do not re-render for every streamed delta.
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
  /// Counts the reads of older history that ended. A read can start and end between two
  /// renders, so a view that acts when one ends watches this, not ``isLoadingOlderHistory``.
  public private(set) var olderHistoryReads = 0
  /// The agent's MCP servers and the session's policies, once ``loadAgentInfo(agentID:)`` read
  /// them.
  public private(set) var agentInfo: AgentInfo?

  let core: ClientCore
  let listStatus: ListStatusExpectation
  /// The running status each message being sent shows in the session list, by its row.
  @ObservationIgnored var sendingListStatus: [String: ListStatusExpectation.Pending] = [:]
  @ObservationIgnored let rowChangeReaders = NSHashTable<ConversationRowChanges>.weakObjects()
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

  /// What the composer's `/context` and held sends read. Read on demand, never while
  /// rendering.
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

  /// Observes the row `rowID` on its own, for a view that shows only that row (see
  /// ``RowWatch``). Reading it does not subscribe to ``rows``.
  /// - Parameter rowID: The row.
  /// - Returns: The watch, the same object on every call.
  public func watchRow(_ rowID: String) -> RowWatch {
    // `_rows` is the untracked storage: a body calling this must not depend on every row.
    rowWatches.watch(rowID) { _rows }
  }

  /// What the transcript shows: ``rows``, then the messages still waiting for their echo.
  public var displayRows: [Row] {
    pendingMessages.entries.isEmpty ? rows : rows + pendingMessages.rows
  }

  /// Changes whenever ``displayRows`` does, which ``revision`` alone misses for a message sent here.
  public var displayRevision: UInt64 { revision &+ pendingMessages.generation }

  /// Rows that belong in the transcript.
  public var transcriptRows: [Row] { rows.filter { !$0.isActivityOnly } }

  /// Routine bookkeeping rows for an activity drawer.
  public var activityRows: [Row] { rows.filter(\.isActivityOnly) }

  /// Whether a turn is running.
  public var isRunning: Bool { header?.status == .running }

  /// Stops the active turn. The session list shows it idle at once (see
  /// ``SessionListStore/expect(_:for:)``); a failure reverts that and is kept in ``errors``.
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
  /// - Returns: The file's text.
  /// - Throws: The core's read error.
  public func exportTranscript() async throws(CoreError) -> String {
    do {
      return try await core.exportTranscript(sessionId: sessionID)
    } catch {
      throw coreError(error)
    }
  }

  /// The bytes of one of the session's uploaded files, for an inline preview.
  /// - Parameter reference: The attachment's file id, or a path or URL of the session's file.
  /// - Returns: The file's bytes.
  /// - Throws: The core's error: not a session file, a refused type or size, or the read error.
  public func attachmentPreview(reference: String) async throws(CoreError) -> Data {
    do {
      return try await core.attachmentPreview(sessionId: sessionID, reference: reference).data
    } catch {
      throw coreError(error)
    }
  }

  /// Recovers the failed turn as `recovery` says (the error card's Retry). A failure, or a
  /// resume that found the runner already connected, is kept in ``errors``.
  /// - Parameter recovery: Continue the turn, or resume the session.
  public func recoverTurn(_ recovery: FailureRecovery) async {
    do {
      let recovered = try await core.recoverTurn(sessionId: sessionID, recovery: recovery)
      if !recovered {
        let message =
          recovery == .resume
          ? "The session is already connected; nothing was recovered."
          : "The retry was not accepted."
        record(.InvalidState(message: message))
      }
    } catch {
      record(coreError(error))
    }
  }

  /// Reads the Agent info of this session's agent `agentID`. A failure is kept in ``errors``.
  /// - Parameter agentID: The session's agent.
  public func loadAgentInfo(agentID: String) async {
    do {
      let info = try await core.agentInfo(sessionId: sessionID, agentId: agentID)
      if info != agentInfo { agentInfo = info }
    } catch {
      record(coreError(error))
    }
  }

  /// Reads the page of history above ``rows``; it arrives as rows inserted at the top. Does
  /// nothing without older history or while a page is loading.
  public func loadOlderHistory() {
    guard hasOlderHistory, !isLoadingOlderHistory else { return }
    core.loadOlderHistory(sessionId: sessionID)
  }

  /// Clears ``errors`` after the user has seen them.
  public func dismissErrors() {
    errors = []
  }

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

  func retireEchoedMessages() {
    composer.settleConfirmedSend()
    if !pendingMessages.entries.isEmpty { pendingMessages.retireEchoes(in: rows) }
  }

  /// The core's stand-in header, shown until the server's metadata loads, is no header: the
  /// session is still loading, not an empty read-only one titled "Conversation".
  private static func known(_ header: SessionHeader?) -> SessionHeader? {
    header?.isPlaceholder == true ? nil : header
  }

  func digestRows() {
    let digest = TranscriptDigest(rows: displayRows)
    if digest != transcriptDigest { transcriptDigest = digest }
  }

  private func timeTurn(observed: Bool) {
    let running = isRunning
    var timer = turnTimer
    timer.update(isRunning: running, observed: observed, responseIDs: latestTurnResponseIDs())
    if timer != turnTimer { turnTimer = timer }
  }

  /// The response ids of the rows after the last user message.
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

  func failure(_ message: String) {
    if message != lastFailure { lastFailure = message }
  }

  func closed() {
    if !isClosed { isClosed = true }
    if isHydrated { isHydrated = false }
  }

  func superseded(by target: String) {
    if target != supersededBy { supersededBy = target }
  }

  /// A failure of the session's stream or snapshot, rather than of something the user asked for.
  func recordStreamFailure(_ error: CoreError) {
    if error.isSessionNotFound {
      // The connection line says so while the core retries, and closing follows if it gives up.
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
}

/// The transcript facts the session status line reads: whether there are rows, whether the last
/// was interrupted, and the latest in-progress tool.
public struct TranscriptDigest: Equatable, Sendable {
  /// No transcript rows yet.
  public var isEmpty: Bool
  /// The last transcript row was interrupted.
  public var lastInterrupted: Bool
  /// The latest user input echoed by the harness, excluding local previews and failed deliveries.
  public var lastConsumedPrompt: String?
  /// The latest in-progress tool's title.
  public var activityTitle: String?

  /// Streaming text leaves the activity summary intact even in very long transcripts.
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
  /// - Parameter rows: Every row; activity-only rows are skipped.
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
