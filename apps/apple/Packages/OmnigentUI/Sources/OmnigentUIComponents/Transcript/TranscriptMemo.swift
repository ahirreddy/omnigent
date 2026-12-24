import Foundation
import Observation
import OmnigentCoreFFI
import OmnigentPlatform
import os

/// One folded segment with what its row needs: message decorations and the turn's duration.
nonisolated struct SegmentEntry: Hashable, Sendable, Identifiable {
  /// The segment's id, kept: the lazy stack reads every row's on each measuring pass.
  let id: String
  let segment: TurnSegment
  let decorations: [String: MessageDecoration]
  let duration: TimeInterval?

  init(segment: TurnSegment, decorations: [String: MessageDecoration], duration: TimeInterval?) {
    id = segment.id
    self.segment = segment
    self.decorations = decorations
    self.duration = duration
  }
}

/// Reuse the folded layout and its row arrays until the contents or decorations change.
@MainActor
final class TranscriptLayoutMemo {
  private struct Inputs: Equatable {
    var revision: UInt64
    var sessionID: String
    var rows: [Row]
    var isRunning: Bool
    var timestamps: [String: Date]
    var turnDurations: [String: TimeInterval]
    var isShared: Bool
    var viewerName: String?
    var pullRequests: ChatPullRequestReferences

    init(_ state: ConversationViewState) {
      revision = state.revision
      sessionID = state.header.id
      rows = state.rows
      isRunning = state.header.status == .running
      timestamps = state.timestamps
      turnDurations = state.turnDurations
      isShared = state.isShared
      viewerName = state.viewerName
      pullRequests = state.chatPullRequestReferences
    }
  }

  /// What message decorations read besides the rows.
  struct DecorationInputs: Equatable {
    var lastAnswerID: String?
    var timestamps: [String: Date]
    var turnDurations: [String: TimeInterval]
    var isShared: Bool
    var viewerName: String?
    var pullRequests: ChatPullRequestReferences
  }

  /// The rows before the last user message, folded and decorated. While they and their
  /// decorations are unchanged, a streamed delta folds only the open turn instead of the whole
  /// transcript.
  struct Prefix {
    var rows: ArraySlice<Row>
    var decorations: DecorationInputs
    var responseIDs: Set<String>
    var callIDs: Set<String>
    var entries: [SegmentEntry]
    var turns: [TranscriptTurn]
    /// The CLI blocks of ``entries``, made the first time the CLI style asks (never empty
    /// once made: the prefix holds at least one turn).
    var blocks: [CLIBlockEntry] = []
    var footerFormat: CLIFooterFormat?
    var tableHistory: (isCLI: Bool, history: TranscriptTableHistory)?
  }

  var toolRuns = ToolRunPresentation()
  private var inputs: Inputs?
  var prefix: Prefix?
  /// The table reads the prefix and open turn separately. The fallback stack asks for a flat list.
  var tailEntries: [SegmentEntry] = []
  private var tailBlocks: [CLIBlockEntry] = []
  private var cachedEntries: [SegmentEntry] = []
  private var cachedBlocks: [CLIBlockEntry] = []
  /// The user turns; kept (the same array) while a delta changes only the open answer.
  private var cachedTurns: [TranscriptTurn] = []
  /// The turns after the prefix's, and whether ``cachedTurns`` start with the prefix's.
  private var tailTurns: [TranscriptTurn] = []
  private var turnsUsePrefix = false
  /// The ids ``rowIDs(for:isCLI:)`` returns, and the style they are for.
  private var cachedIDs: (isCLI: Bool, ids: [String])?
  /// How many times the layout was computed, for tests.
  private(set) var computations = 0
  /// How many of those reused the folded prefix, for tests.
  private(set) var prefixReuses = 0

  /// The chat transcript's segments for `state`.
  /// - Parameter state: The conversation.
  /// - Returns: The segments, the same array while the inputs are unchanged.
  func entries(for state: ConversationViewState) -> [SegmentEntry] {
    refresh(state)
    if !cachedEntries.isEmpty { return cachedEntries }
    let entries = prefix.map { $0.entries + tailEntries } ?? tailEntries
    cachedEntries = entries
    return entries
  }

  /// The CLI transcript's blocks for `state`.
  /// - Parameter state: The conversation.
  /// - Returns: The blocks, the same array while the inputs are unchanged.
  func blocks(for state: ConversationViewState) -> [CLIBlockEntry] {
    refresh(state)
    if !cachedBlocks.isEmpty { return cachedBlocks }
    let tail = openBlocks(for: state)
    let blocks = prefix.map { $0.blocks + tail } ?? tail
    cachedBlocks = blocks
    return blocks
  }

  func openBlocks(for state: ConversationViewState) -> [CLIBlockEntry] {
    if !tailBlocks.isEmpty { return tailBlocks }
    let lastAnswerID =
      state.header.status == .running ? nil : TranscriptView.lastAnswerID(state.rows)
    if let entries = prefix?.entries, prefix?.blocks.isEmpty == true {
      let now = Date()
      prefix?.blocks = Self.cliBlocks(
        entries[...], state: state, lastAnswerID: lastAnswerID, closesLastTurn: true, now: now)
      prefix?.footerFormat = CLIFooterFormat(at: now)
    }
    let tail = Self.cliBlocks(tailEntries[...], state: state, lastAnswerID: lastAnswerID)
    tailBlocks = tail
    return tail
  }

  /// The rows' ids, top to bottom (the CLI blocks' in the CLI style): the same array while the
  /// inputs and the style are unchanged.
  func rowIDs(for state: ConversationViewState, isCLI: Bool) -> [String] {
    refresh(state)
    if let cachedIDs, cachedIDs.isCLI == isCLI { return cachedIDs.ids }
    let ids = isCLI ? blocks(for: state).map(\.id) : entries(for: state).map(\.id)
    cachedIDs = (isCLI, ids)
    return ids
  }

  static func cliBlocks(
    _ entries: ArraySlice<SegmentEntry>, state: ConversationViewState, lastAnswerID: String?,
    closesLastTurn: Bool = false, now: Date = Date()
  ) -> [CLIBlockEntry] {
    CLILayout.blocks(
      entries.map(\.segment), durations: state.turnDurations, timestamps: state.timestamps,
      isRunning: state.header.status == .running, closesLastTurn: closesLastTurn, now: now
    )
    .map { block in
      CLIBlockEntry(
        block: block,
        decorations: Self.cliDecorations(for: block, state: state, lastAnswerID: lastAnswerID))
    }
  }

  func refresh(_ state: ConversationViewState) {
    let current = Inputs(state)
    guard current != inputs else { return }
    let signpost = PerformanceSignposts.transcript.beginInterval("layout")
    defer { PerformanceSignposts.transcript.endInterval("layout", signpost) }
    if inputs?.sessionID != current.sessionID {
      toolRuns = ToolRunPresentation()
      prefix = nil
    }
    inputs = current
    computations += 1
    cachedEntries = []
    cachedBlocks = []
    tailBlocks = []
    cachedIDs = nil
    let reusedPrefix = layOut(state, isRunning: current.isRunning)
    updateTurns(reusedPrefix: reusedPrefix)
  }

  /// Folds and decorates the settled turns and the open turn.
  /// - Returns: Whether the folded prefix was reused.
  private func layOut(_ state: ConversationViewState, isRunning: Bool) -> Bool {
    let decorations = DecorationInputs(
      lastAnswerID: isRunning ? nil : TranscriptView.lastAnswerID(state.rows),
      timestamps: state.timestamps, turnDurations: state.turnDurations,
      isShared: state.isShared, viewerName: state.viewerName,
      pullRequests: state.chatPullRequestReferences)
    guard let split = state.rows.lastIndex(where: { $0.role == .user && !$0.isActivityOnly }),
      split > 0
    else {
      prefix = nil
      let segments = toolRuns.segments(
        for: state.rows, timestamps: state.timestamps, isRunning: isRunning)
      tailEntries = Self.entries(segments, state, decorations)
      return false
    }
    let tailRows = state.rows[split...]
    let tail = toolRuns.segments(
      for: Array(tailRows), timestamps: state.timestamps, isRunning: isRunning)
    let tailResponses = Set(tailRows.compactMap(\.responseId))
    if let prefix, prefix.decorations == decorations, prefix.rows.count == split,
      prefix.responseIDs.isDisjoint(with: tailResponses),
      Self.sameRows(state.rows[..<split], prefix.rows)
    {
      prefixReuses += 1
      tailEntries = Self.entries(tail, state, decorations)
      return true
    }
    if prependHistory(state, split: split, decorations: decorations, tailResponses: tailResponses) {
      tailEntries = Self.entries(tail, state, decorations)
      return false
    }
    let prefixRows = Array(state.rows[..<split])
    let head = toolRuns.segments(
      for: prefixRows, timestamps: state.timestamps, isRunning: isRunning, closesLastTurn: true)
    let responses = Set(prefixRows.compactMap(\.responseId))
    guard responses.isDisjoint(with: tailResponses) else {
      // A response continues past the user's message (a steer): its "Worked for" belongs to the
      // answer after it, so the turns are decorated together and nothing is kept.
      self.prefix = nil
      let all = toolRuns.segments(
        for: state.rows, timestamps: state.timestamps, isRunning: isRunning)
      tailEntries = Self.entries(all, state, decorations)
      return false
    }
    let headEntries = Self.entries(head, state, decorations)
    self.prefix = Prefix(
      rows: state.rows[..<split], decorations: decorations, responseIDs: responses,
      callIDs: Set(prefixRows.compactMap(\.callId)), entries: headEntries,
      turns: Self.turns(headEntries[...]))
    tailEntries = Self.entries(tail, state, decorations)
    return false
  }

  /// The turn rail's turns for `state`.
  /// - Parameter state: The conversation.
  /// - Returns: The user turns, the same array while a delta changes only the open answer.
  func turns(for state: ConversationViewState) -> [TranscriptTurn] {
    refresh(state)
    return cachedTurns
  }

  /// Keeps ``cachedTurns`` when the reused prefix is the one they were built from and the tail's
  /// turns are unchanged, so a streamed delta allocates nothing.
  private func updateTurns(reusedPrefix: Bool) {
    guard let prefix else {
      cachedTurns = Self.turns(tailEntries[...])
      turnsUsePrefix = false
      return
    }
    let tail = Self.turns(tailEntries[...])
    if reusedPrefix, turnsUsePrefix, tail == tailTurns { return }
    cachedTurns = prefix.turns + tail
    tailTurns = tail
    turnsUsePrefix = true
  }

  /// The user messages among `entries`, in order.
  static func turns(_ entries: ArraySlice<SegmentEntry>) -> [TranscriptTurn] {
    entries.compactMap { entry in
      guard case .item(.message(let row)) = entry.segment, row.role == .user else { return nil }
      return TranscriptTurn(id: entry.id, text: row.text)
    }
  }

  /// `segments` with their message decorations and turn durations.
  static func entries(
    _ segments: [TurnSegment], _ state: ConversationViewState, _ inputs: DecorationInputs
  ) -> [SegmentEntry] {
    let turnAnswers = lastAnswerIDs(segments)
    let workDurations = TurnLayout.workDurations(
      segments, byResponse: inputs.turnDurations, timestamps: inputs.timestamps)
    return segments.map { segment in
      var duration: TimeInterval?
      if case .worked(let id, _, _, _) = segment { duration = workDurations[id] }
      var decorations = Self.decorations(
        for: segment.items, state: state, lastAnswerID: inputs.lastAnswerID)
      // A turn's last settled answer carries its "Worked for".
      if case .item(.message(let row)) = segment, row.role == .assistant, !row.isStreaming,
        let responseID = row.responseId, turnAnswers[responseID] == row.id
      {
        decorations[row.id]?.workedFor = inputs.turnDurations[responseID]
      }
      return SegmentEntry(segment: segment, decorations: decorations, duration: duration)
    }
  }

  /// The last visible assistant message of each response.
  static func lastAnswerIDs(_ segments: [TurnSegment]) -> [String: String] {
    var result: [String: String] = [:]
    for segment in segments {
      if case .item(.message(let row)) = segment, row.role == .assistant,
        let responseID = row.responseId
      {
        result[responseID] = row.id
      }
    }
    return result
  }

  private static func decorations(
    for items: [TranscriptItem], state: ConversationViewState, lastAnswerID: String?
  ) -> [String: MessageDecoration] {
    var result: [String: MessageDecoration] = [:]
    for item in items {
      guard case .message(let row) = item else { continue }
      result[row.id] = MessageDecoration(
        timestamp: state.timestamps[row.id] ?? row.createdAt, showsActions: row.id == lastAnswerID,
        showsAvatar: isOtherAuthor(row, state: state),
        linkedText: row.role == .assistant
          ? state.chatPullRequestReferences.resolve(row.text) : nil,
        promptReferences: row.role == .user && row.text.contains("#")
          ? state.chatPullRequestReferences : nil
      )
    }
    return result
  }

  /// Timestamps for the hover action row, the shared-session author, and the latest answer
  /// whose actions stay shown on touch, as in chat.
  static func cliDecorations(
    for block: CLIBlock, state: ConversationViewState, lastAnswerID: String?
  ) -> [String: MessageDecoration] {
    guard case .segment(let segment) = block else { return [:] }
    return decorations(for: segment.items, state: state, lastAnswerID: lastAnswerID)
  }

  private static func isOtherAuthor(_ row: Row, state: ConversationViewState) -> Bool {
    state.isShared && row.role == .user && row.author != nil && row.author != state.viewerName
  }
}

extension ConversationActions: FocusedActions {
  /// Which actions exist; rows show or hide controls by it.
  public var menuSignature: [Bool] {
    [
      loadOlder != nil, openSession != nil, openAttachment != nil, openURL != nil,
      respond != nil, validateForm != nil, dismissError != nil, retry != nil, forkFrom != nil,
      messageURL != nil, resume != nil, share != nil, openSideChat != nil, openChild != nil,
      retryFailedTurn != nil, replyWithSelection != nil, askInSideChat != nil,
      forkUnavailableReason != nil, forkToRecover != nil, openSignIn != nil,
      sessionTitle != nil, editSentMessage != nil, typeIntoComposer != nil,
      pendingSubmission != nil,
    ]
  }

  /// Forwards the available actions to the most recent conversation controls.
  public func forwarding(to latest: @escaping @MainActor () -> Self?) -> Self {
    var copy = Self(
      loadOlder: Self.forward(loadOlder, \.loadOlder, to: latest),
      dismissError: Self.forward(dismissError, \.dismissError, to: latest),
      retry: Self.forward(retry, \.retry, to: latest),
      resume: Self.forward(resume, \.resume, to: latest),
      share: Self.forward(share, \.share, to: latest))
    if openSession != nil { copy.openSession = { latest()?.openSession?($0) } }
    if openAttachment != nil { copy.openAttachment = { latest()?.openAttachment?($0) } }
    if openURL != nil { copy.openURL = { latest()?.openURL?($0) } }
    if respond != nil { copy.respond = { latest()?.respond?($0, $1) } }
    if validateForm != nil { copy.validateForm = { latest()?.validateForm?($0, $1) } }
    if forkFrom != nil { copy.forkFrom = { latest()?.forkFrom?($0) } }
    copy.forkUnavailableReason = forkUnavailableReason
    if messageURL != nil { copy.messageURL = { latest()?.messageURL?($0) } }
    if openSideChat != nil { copy.openSideChat = { latest()?.openSideChat?($0) } }
    if openChild != nil { copy.openChild = { latest()?.openChild?($0) } }
    if retryFailedTurn != nil { copy.retryFailedTurn = { latest()?.retryFailedTurn?($0) } }
    forwardPrompts(into: &copy, to: latest)
    forwardRecovery(into: &copy, to: latest)
    return copy
  }

  /// The error card's recovery fork and sign-in link.
  private func forwardRecovery(
    into copy: inout Self, to latest: @escaping @MainActor () -> Self?
  ) {
    if forkToRecover != nil { copy.forkToRecover = { latest()?.forkToRecover?($0) } }
    if openSignIn != nil {
      copy.openSignIn = { await latest()?.openSignIn?() ?? .notPending }
    }
    if sessionTitle != nil { copy.sessionTitle = { latest()?.sessionTitle?($0) } }
  }

  /// Composer and queue actions available from a message.
  private func forwardPrompts(into copy: inout Self, to latest: @escaping @MainActor () -> Self?) {
    if replyWithSelection != nil {
      copy.replyWithSelection = { latest()?.replyWithSelection?($0) }
    }
    if askInSideChat != nil { copy.askInSideChat = { latest()?.askInSideChat?($0) } }
    if editSentMessage != nil { copy.editSentMessage = { latest()?.editSentMessage?($0) } }
    if typeIntoComposer != nil { copy.typeIntoComposer = { latest()?.typeIntoComposer?($0) } }
    if pendingSubmission != nil {
      copy.pendingSubmission = { latest()?.pendingSubmission?($0) }
    }
    copy.viewerID = viewerID
  }
}

extension TranscriptView {
  /// The last settled assistant answer, whose actions stay visible while idle.
  static func lastAnswerID(_ rows: [Row]) -> String? {
    rows.last { $0.role == .assistant && !$0.isStreaming && !$0.text.isEmpty }?.id
  }
}

// MARK: - TableRows

/// One CLI block with its message decorations.
nonisolated struct CLIBlockEntry: Hashable, Sendable, Identifiable {
  let block: CLIBlock
  let decorations: [String: MessageDecoration]

  var id: String { block.id }
}

extension TranscriptLayoutMemo {
  /// Settled CLI timestamp labels use the reader's local day and date formatting.
  struct CLIFooterFormat: Equatable {
    let calendar = Calendar.current
    let locale = Locale.current
    let day: Date

    init(at date: Date) {
      day = calendar.startOfDay(for: date)
    }
  }

  /// The native list's rows. A token arriving in the open turn can reuse the exact settled
  /// rows the list last displayed, including their decorations and content versions.
  func tableRows(for state: ConversationViewState, isCLI: Bool, offersOlder: Bool)
    -> TranscriptTableRows
  {
    func build(_ settled: TranscriptTableHistory.Rows, _ open: [TranscriptTableRow])
      -> TranscriptTableRows
    {
      var history: TranscriptTableHistory?
      if !settled.isEmpty {
        if let cached = prefix?.tableHistory, cached.isCLI == isCLI {
          history = cached.history
        } else {
          let made = TranscriptTableHistory(settled)
          prefix?.tableHistory = (isCLI, made)
          history = made
        }
      }
      let header = TranscriptTableRow.header(
        for: state, isCLI: isCLI, isEmpty: settled.isEmpty && open.isEmpty, offersOlder)
      var tail = open
      tail.append(TranscriptTableRow(.footer(TranscriptTableRow.footer(for: state, isCLI: isCLI))))
      return TranscriptTableRows(
        header: TranscriptTableRow(.header(header)), history: history, tail: tail)
    }

    refresh(state)
    if isCLI {
      let open = openBlocks(for: state).map { TranscriptTableRow(.block($0)) }
      return build(.blocks(prefix?.blocks ?? []), open)
    }
    return build(
      .segments(prefix?.entries ?? []), tailEntries.map { TranscriptTableRow(.segment($0)) })
  }

  /// Compare the retained messages in place. Iterating array slices copies each complete row.
  nonisolated static func sameRows(_ currentRows: ArraySlice<Row>, _ previousRows: ArraySlice<Row>)
    -> Bool
  {
    let current = currentRows.span
    let previous = previousRows.span
    guard current.count == previous.count else { return false }
    if current.isIdentical(to: previous) { return true }
    for index in current.indices where current[index] != previous[index] { return false }
    return true
  }

  /// An older page can complete the previously partial first turn. Fold through its boundary,
  /// retaining only whole turns whose rows, decorations and cross-turn tool pairings are unchanged.
  func prependHistory(
    _ state: ConversationViewState, split: Int, decorations: DecorationInputs,
    tailResponses: Set<String>
  ) -> Bool {
    guard let previous = prefix, previous.decorations == decorations else { return false }
    let added = split - previous.rows.count
    guard added > 0, state.rows[added..<split].first?.id == previous.rows.first?.id,
      Self.sameRows(state.rows[added..<split], previous.rows),
      let firstUser = previous.rows.firstIndex(where: { $0.role == .user && !$0.isActivityOnly }),
      let firstEntry = previous.entries.firstIndex(where: { $0.id == previous.rows[firstUser].id })
    else { return false }
    let earlier = state.rows[..<(added + firstUser)]
    let retained = previous.rows[firstUser...]
    let retainedResponses =
      firstUser == 0 ? previous.responseIDs : Set(retained.compactMap(\.responseId))
    let retainedCalls = firstUser == 0 ? previous.callIDs : Set(retained.compactMap(\.callId))
    let earlierCalls = Set(earlier.compactMap(\.callId))
    let earlierResponses = Set(earlier.compactMap(\.responseId))
    let responses = retainedResponses.union(earlierResponses)
    guard responses.isDisjoint(with: tailResponses),
      retainedResponses.isDisjoint(with: earlierResponses),
      retainedCalls.isDisjoint(with: earlierCalls)
    else { return false }

    let segments = toolRuns.segments(
      for: Array(earlier), timestamps: state.timestamps,
      isRunning: state.header.status == .running, closesLastTurn: true)
    let leading = Self.entries(segments, state, decorations)
    var extended = Prefix(
      rows: state.rows[..<split], decorations: decorations,
      responseIDs: responses, callIDs: retainedCalls.union(earlierCalls),
      entries: leading + previous.entries[firstEntry...],
      turns: Self.turns(leading[...]) + previous.turns)
    if let known = previous.tableHistory {
      if known.isCLI {
        if let history = Self.prependCLIBlocks(
          leading, before: previous.rows[firstUser].id, in: previous, state: state,
          extended: &extended)
        {
          extended.tableHistory = (true, history)
        }
      } else {
        extended.tableHistory = (
          false,
          TranscriptTableHistory(
            .segments(extended.entries),
            retained: .init(
              identity: known.history.identity, oldStart: firstEntry, newStart: leading.count))
        )
      }
    }
    prefix = extended
    return true
  }

  /// Join CLI blocks at a user turn so the preceding turn keeps its own elapsed-time footer.
  private static func prependCLIBlocks(
    _ leading: [SegmentEntry], before firstUserID: String, in previous: Prefix,
    state: ConversationViewState, extended: inout Prefix
  ) -> TranscriptTableHistory? {
    let now = Date()
    let format = CLIFooterFormat(at: now)
    guard let history = previous.tableHistory?.history, previous.footerFormat == format,
      let first = previous.blocks.firstIndex(where: {
        if case .segment(let segment) = $0.block {
          return segment.isUserMessage && segment.id == firstUserID
        }
        return false
      })
    else { return nil }
    let added = cliBlocks(
      leading[...], state: state, lastAnswerID: extended.decorations.lastAnswerID,
      closesLastTurn: true, now: now)
    extended.blocks = added + previous.blocks[first...]
    extended.footerFormat = format
    return TranscriptTableHistory(
      .blocks(extended.blocks),
      retained: .init(identity: history.identity, oldStart: first, newStart: added.count))
  }
}

// MARK: - TranscriptRowsPacer

/// Coalesces streamed changes, pauses hidden lists, and warms the first history page.
@MainActor
@Observable
final class TranscriptRowsPacer {
  typealias Rows = (rows: [Row], revision: UInt64)

  /// The shortest time between two updates: 20 a second.
  static let defaultInterval: Duration = .milliseconds(50)

  /// Counts published updates; the transcript reads it to be told about the next one.
  private(set) var published = 0
  /// A first page of rows waits for its markdown; the transcript still says it is loading.
  private(set) var isPreparing = false
  /// Parses the rows' markdown in the background, ahead of their first render.
  @ObservationIgnored private(set) var warmup = MarkdownWarmup()
  @ObservationIgnored weak var nativeList: (any TranscriptRowsSubscriber)?
  @ObservationIgnored private var hasPrepared = false
  @ObservationIgnored private var latest: Rows = ([], 0)
  @ObservationIgnored private var sessionID: String?
  @ObservationIgnored private var observation = 0
  @ObservationIgnored private var reader: LiveTranscriptRows?
  @ObservationIgnored private(set) var isShown = true
  @ObservationIgnored private var isStale = false
  @ObservationIgnored private var isHeld = false
  @ObservationIgnored private var lastPublished: ContinuousClock.Instant?
  @ObservationIgnored private var pending: Task<Void, Never>?
  @ObservationIgnored private let interval: Duration
  @ObservationIgnored private let preparingLimit: Duration
  @ObservationIgnored private let clock = ContinuousClock()

  /// Creates a pacer.
  /// - Parameters:
  ///   - interval: The shortest time between two updates.
  ///   - preparingLimit: The longest a first page of rows waits for its markdown.
  init(interval: Duration = defaultInterval, preparingLimit: Duration = .milliseconds(400)) {
    self.interval = interval
    self.preparingLimit = preparingLimit
  }

  /// The rows to render. Call it from the transcript's body, which is then told about the next
  /// update.
  /// - Parameters:
  ///   - reader: Reads the rows.
  ///   - trackingPublications: Whether this read observes the next paced publication.
  /// - Returns: The rows as of the last update.
  func rows(from reader: LiveTranscriptRows, trackingPublications: Bool = true) -> Rows {
    self.reader = reader
    if lastPublished == nil {
      latest = track(reader)
      lastPublished = clock.now
    }
    if trackingPublications { _ = published }
    return latest
  }

  /// The state with the live rows, when the transcript reads them itself.
  func state(
    _ state: ConversationViewState, reading liveRows: LiveTranscriptRows?,
    trackingPublications: Bool = true
  )
    -> ConversationViewState
  {
    if sessionID != state.header.id {
      if sessionID != nil { resetRows() }
      sessionID = state.header.id
    }
    guard let liveRows else {
      if reader != nil { resetRows() }
      return state
    }
    var state = state
    let live = rows(from: liveRows, trackingPublications: trackingPublications)
    state.rows = live.rows
    state.revision = live.revision
    if isPreparing { state.isHydrating = true }
    return state
  }

  /// A reused list may switch sessions while an older observation or warmup is still pending.
  private func resetRows() {
    pending?.cancel()
    pending = nil
    observation &+= 1
    reader = nil
    lastPublished = nil
    latest = ([], 0)
    warmup = MarkdownWarmup()
    hasPrepared = false
    if isPreparing { isPreparing = false }
    isHeld = false
    isStale = false
  }

  /// Says whether the transcript is on screen. A hidden one keeps the rows it last showed, and
  /// takes what it missed when it shows again, without its body running for the change itself.
  /// - Parameter isShown: The transcript is on screen.
  func setShown(_ isShown: Bool) {
    self.isShown = isShown
    guard isShown, isStale || hasUnreadRevision else { return }
    isStale = false
    // A first page waits for its markdown wherever it starts from.
    guard !latest.rows.isEmpty else {
      schedule(after: .zero)
      return
    }
    // In the pass that shows it: a later turn would draw the rows it hid with for a frame.
    pending?.cancel()
    publish()
  }

  /// Keeps the rows as they are until ``release()``: Jump to top reads the rest of the history
  /// page by page, and the list lays it out once, not once per page above the reader.
  func hold() {
    isHeld = true
  }

  /// Ends ``hold()`` and shows what changed meanwhile, in this pass.
  func release() {
    guard isHeld else { return }
    isHeld = false
    guard isShown, isStale || hasUnreadRevision else { return }
    isStale = false
    pending?.cancel()
    publish()
  }

  /// A completed older page can appear immediately while new output is still being paced.
  func showCompletedPage(from reader: LiveTranscriptRows) {
    guard isShown, !isHeld, let first = latest.rows.first?.id, let lastPublished,
      clock.now - lastPublished < interval
    else { return }
    let page = reader.read()
    let added = page.rows.count - latest.rows.count
    guard page.revision != latest.revision, added > 0, page.rows.first?.id != first,
      page.rows[added].id == first
    else { return }
    self.reader = reader
    schedule(after: .zero)
  }

  /// The rows changed since the last update, whether or not the change's notice has run yet.
  private var hasUnreadRevision: Bool {
    guard let reader else { return false }
    return reader.read().revision != latest.revision
  }

  /// Reads the rows and asks to hear about their next change.
  private func track(_ reader: LiveTranscriptRows) -> Rows {
    observation &+= 1
    let current = observation
    return withObservationTracking {
      reader.read()
    } onChange: { [weak self] in
      Task { @MainActor in
        guard let self, self.observation == current else { return }
        self.rowsChanged()
      }
    }
  }

  private func rowsChanged() {
    guard isShown, !isHeld else {
      isStale = true
      return
    }
    guard pending == nil else { return }
    let elapsed = lastPublished.map { clock.now - $0 } ?? interval
    schedule(after: max(.zero, interval - elapsed))
  }

  /// Publishes after `delay`, in place of any update already waiting.
  func schedule(after delay: Duration) {
    pending?.cancel()
    pending = Task { [weak self] in
      if delay > .zero {
        do {
          try await Task.sleep(for: Theme.Timing.pause(delay))
        } catch {
          // Cancelled by a newer schedule, which publishes instead.
          return
        }
      }
      if !Task.isCancelled { self?.publish() }
    }
  }

  private func publish() {
    pending = nil
    guard let reader else { return }
    guard isShown, !isHeld else {
      isStale = true
      return
    }
    if latest.rows.isEmpty, !hasPrepared, let ready = warmup.warm(reader.read().rows) {
      hasPrepared = true
      isPreparing = true
      nativeList?.rowsDidChange()
      let limit = preparingLimit
      pending = Task { [weak self] in
        await Self.wait(for: ready, atMost: limit)
        guard let self, !Task.isCancelled else { return }
        isPreparing = false
        publish()
      }
      return
    }
    if isPreparing { isPreparing = false }
    latest = track(reader)
    lastPublished = clock.now
    published += 1
    nativeList?.rowsDidChange()
    PerformanceSignposts.transcript.emitEvent("rows published")
  }

  /// Returns when `task` ends or `limit` passes, whichever comes first.
  private static func wait(for task: Task<Void, Never>, atMost limit: Duration) async {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      let once = ResumeOnce(continuation)
      Task { @MainActor in
        await task.value
        once.resume()
      }
      Task { @MainActor in
        try? await Task.sleep(for: Theme.Timing.pause(limit))
        once.resume()
      }
    }
  }
}

@MainActor
protocol TranscriptRowsSubscriber: AnyObject {
  func flushPendingRows()
  func rowsDidChange()
}

/// Resumes a continuation the first time it is asked to.
@MainActor
private final class ResumeOnce {
  private var continuation: CheckedContinuation<Void, Never>?

  init(_ continuation: CheckedContinuation<Void, Never>) {
    self.continuation = continuation
  }

  func resume() {
    continuation?.resume()
    continuation = nil
  }
}

// MARK: - TranscriptDisclosures

/// The reader's open and closed choices for the transcript's folds, by the id of what each
/// fold opens. The table transcript keeps them here: its cells are reused for other rows, and a
/// row shown again in another cell starts its views afresh. Each choice is observed on its own,
/// so a fold the reader opens renders that fold alone.
@MainActor
@Observable
final class TranscriptDisclosures {
  /// One fold's choice.
  @MainActor
  @Observable
  final class Choice {
    // `nil` until the reader chooses: the fold follows its row (open while live, say).
    // swiftlint:disable:next discouraged_optional_boolean
    var isExpanded: Bool?
  }

  private enum ReasoningTime {
    case started(Date)
    case finished(TimeInterval)
  }

  @ObservationIgnored private var reasoning: [String: ReasoningTime] = [:]
  @ObservationIgnored private var choices: [String: Choice] = [:]
  /// Told after the reader opens or closes a fold, which changes its row's height.
  @ObservationIgnored var changed: () -> Void = {}

  /// The choice for `key`, made the first time it is asked for.
  func choice(_ key: String) -> Choice {
    if let choice = choices[key] { return choice }
    let choice = Choice()
    choices[key] = choice
    return choice
  }

  /// The reader's choice for `key`, `nil` before they made one, without making a ``Choice``
  /// to observe: for the table's AppKit cells, which read it for every row they show.
  func madeChoice(_ key: String) -> Bool? {  // swiftlint:disable:this discouraged_optional_boolean
    choices[key]?.isExpanded
  }

  /// A thought can start inside a Worked fold and finish in a different cell.
  /// Only rows observed while streaming acquire a duration.
  func reasoningDuration(_ row: Row) -> TimeInterval? {
    switch (row.isStreaming, reasoning[row.id]) {
    case (true, .started): return nil
    case (true, _):
      choices["reasoning-\(row.id)"]?.isExpanded = nil
      reasoning[row.id] = .started(Date())
      return nil
    case (false, .started(let start)):
      let duration = Date().timeIntervalSince(start)
      reasoning[row.id] = .finished(duration)
      return duration
    case (false, .finished(let duration)): return duration
    case (false, nil): return nil
    }
  }

  /// Forgets every choice and timer when another session opens.
  func reset() {
    choices = [:]
    reasoning = [:]
  }
}

extension NativeViewContext {
  /// Where the transcript keeps its folds' choices; `nil` keeps each in its view's state.
  var transcriptDisclosures: TranscriptDisclosures? {
    get { self[TranscriptDisclosuresOption.self] }
    set { self[TranscriptDisclosuresOption.self] = newValue }
  }

  private enum TranscriptDisclosuresOption: NativeContextKey {
    static let defaultValue: TranscriptDisclosures? = nil
  }
}

/// Shares the transcript’s disclosure store, or owns one for a standalone detail.
@MainActor struct RowDisclosure {
  let store: TranscriptDisclosures
  init(_ context: NativeViewContext = .init()) {
    store = context.transcriptDisclosures ?? TranscriptDisclosures()
  }

  func isExpanded(_ key: String, default fallback: Bool = false) -> Bool {
    store.choice(key).isExpanded ?? fallback
  }

  func choose(_ expanded: Bool, for key: String) {
    store.choice(key).isExpanded = expanded
    store.changed()
  }

  func forget(_ key: String) {
    store.choice(key).isExpanded = nil
    store.changed()
  }

  /// A binding to the fold `key`'s open state, closed until the reader opens it.
  func binding(_ key: String) -> NativeValue<Bool> {
    NativeValue(get: { isExpanded(key) }, set: { choose($0, for: key) })
  }
}
