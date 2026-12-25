import Foundation
import Observation
import OmnigentCoreFFI
import OmnigentPlatform
import os

nonisolated struct SegmentEntry: Hashable, Sendable, Identifiable {
  let id: String
  let segment: TurnSegment
  let decorations: [String: MessageDecoration]
  let duration: TimeInterval?
  init(segment: TurnSegment, decorations: [String: MessageDecoration], duration: TimeInterval?) {
    id = segment.id
    (self.segment, self.decorations, self.duration) = (segment, decorations, duration)
  }
}

@MainActor final class TranscriptLayoutMemo {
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
      (revision, sessionID, rows, isRunning) = (
        state.revision, state.header.id, state.rows, state.header.status == .running
      )
      (timestamps, turnDurations, isShared, viewerName, pullRequests) = (
        state.timestamps, state.turnDurations, state.isShared, state.viewerName,
        state.chatPullRequestReferences
      )
    }
  }

  struct DecorationInputs: Equatable {
    var lastAnswerID: String?
    var activePromptID: String?
    var timestamps: [String: Date]
    var turnDurations: [String: TimeInterval]
    var isShared: Bool
    var viewerName: String?
    var pullRequests: ChatPullRequestReferences
  }

  struct Prefix {
    var rows: ArraySlice<Row>
    var decorations: DecorationInputs
    var responseIDs: Set<String>
    var callIDs: Set<String>
    var entries: [SegmentEntry]
    var turns: [TranscriptTurn]
    var blocks: [CLIBlockEntry] = []
    var footerFormat: CLIFooterFormat?
    var tableHistory: (isCLI: Bool, history: TranscriptTableHistory)?
  }
  var toolRuns = ToolRunPresentation()
  private var inputs: Inputs?
  var prefix: Prefix?
  var tailEntries: [SegmentEntry] = []
  private var tailBlocks: [CLIBlockEntry] = []
  private var cachedEntries: [SegmentEntry] = []
  private var cachedBlocks: [CLIBlockEntry] = []
  private var cachedTurns: [TranscriptTurn] = []
  private var tailTurns: [TranscriptTurn] = []
  private var turnsUsePrefix = false
  private var cachedIDs: (isCLI: Bool, ids: [String])?
  private(set) var computations = 0
  private(set) var prefixReuses = 0
  func entries(for state: ConversationViewState) -> [SegmentEntry] {
    refresh(state)
    if !cachedEntries.isEmpty { return cachedEntries }
    let entries = prefix.map { $0.entries + tailEntries } ?? tailEntries
    cachedEntries = entries
    return entries
  }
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
    ).map { block in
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
    (cachedEntries, cachedBlocks, tailBlocks, cachedIDs) = ([], [], [], nil)
    let reusedPrefix = layOut(state, isRunning: current.isRunning)
    updateTurns(reusedPrefix: reusedPrefix)
  }
  private static func activePromptID(in rows: [Row], isRunning: Bool) -> String? {
    guard isRunning else { return nil }
    return rows.last {
      $0.role == .user && !$0.isActivityOnly && !$0.isEphemeral && $0.startupDelivery == nil
        && $0.awaitingAgentSince == nil
    }?.id
  }
  private func layOut(_ state: ConversationViewState, isRunning: Bool) -> Bool {
    let decorations = DecorationInputs(
      lastAnswerID: isRunning ? nil : TranscriptView.lastAnswerID(state.rows),
      activePromptID: Self.activePromptID(in: state.rows, isRunning: isRunning),
      timestamps: state.timestamps, turnDurations: state.turnDurations, isShared: state.isShared,
      viewerName: state.viewerName, pullRequests: state.chatPullRequestReferences)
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
  func turns(for state: ConversationViewState) -> [TranscriptTurn] {
    refresh(state)
    return cachedTurns
  }
  private func updateTurns(reusedPrefix: Bool) {
    guard let prefix else {
      cachedTurns = Self.turns(tailEntries[...])
      turnsUsePrefix = false
      return
    }
    let tail = Self.turns(tailEntries[...])
    if reusedPrefix, turnsUsePrefix, tail == tailTurns { return }
    cachedTurns = prefix.turns + tail
    (tailTurns, turnsUsePrefix) = (tail, true)
  }
  static func turns(_ entries: ArraySlice<SegmentEntry>) -> [TranscriptTurn] {
    entries.compactMap { entry in
      guard case .item(.message(let row)) = entry.segment, row.role == .user else { return nil }
      return TranscriptTurn(id: entry.id, text: row.text)
    }
  }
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
        for: segment.items, state: state, lastAnswerID: inputs.lastAnswerID,
        activePromptID: inputs.activePromptID)
      if case .item(.message(let row)) = segment, row.role == .assistant, !row.isStreaming,
        let responseID = row.responseId, turnAnswers[responseID] == row.id
      {
        decorations[row.id]?.workedFor = inputs.turnDurations[responseID]
      }
      return SegmentEntry(segment: segment, decorations: decorations, duration: duration)
    }
  }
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
    for items: [TranscriptItem], state: ConversationViewState, lastAnswerID: String?,
    activePromptID: String? = nil
  ) -> [String: MessageDecoration] {
    var result: [String: MessageDecoration] = [:]
    for item in items {
      guard case .message(let row) = item else { continue }
      let promptState: PromptRunState? =
        if row.role != .user {
          nil
        } else if row.id == activePromptID {
          .running
        } else if row.isQueuedPending {
          .queued
        } else if row.awaitingAgentSince != nil || (row.isEphemeral && row.startupDelivery == nil) {
          .submitted
        } else {
          nil
        }
      result[row.id] = MessageDecoration(
        timestamp: state.timestamps[row.id] ?? row.createdAt, showsActions: row.id == lastAnswerID,
        showsAvatar: isOtherAuthor(row, state: state),
        linkedText: row.role == .assistant
          ? state.chatPullRequestReferences.resolve(row.text) : nil,
        promptReferences: row.role == .user && row.text.contains("#")
          ? state.chatPullRequestReferences : nil,
        promptState: promptState)
    }
    return result
  }
  static func cliDecorations(
    for block: CLIBlock, state: ConversationViewState, lastAnswerID: String?
  ) -> [String: MessageDecoration] {
    guard case .segment(let segment) = block else { return [:] }
    let activeID = activePromptID(in: state.rows, isRunning: state.header.status == .running)
    return decorations(
      for: segment.items, state: state, lastAnswerID: lastAnswerID, activePromptID: activeID)
  }
  private static func isOtherAuthor(_ row: Row, state: ConversationViewState) -> Bool {
    state.isShared && row.role == .user && row.author != nil && row.author != state.viewerName
  }
}

extension ConversationActions: FocusedActions {
  /// Which actions exist; rows show or hide controls by it.
  public var menuSignature: [Bool] {
    [
      loadOlder != nil, openSession != nil, openAttachment != nil, openURL != nil, respond != nil,
      validateForm != nil, dismissError != nil, retry != nil, forkFrom != nil, messageURL != nil,
      resume != nil, share != nil, openSideChat != nil, openChild != nil, retryFailedTurn != nil,
      replyWithSelection != nil, askInSideChat != nil, forkUnavailableReason != nil,
      forkToRecover != nil, openSignIn != nil, sessionTitle != nil, editSentMessage != nil,
      typeIntoComposer != nil, pendingSubmission != nil,
    ]
  }

  /// Forwards the available actions to the most recent conversation controls.
  public func forwarding(to latest: @escaping @MainActor () -> Self?) -> Self {
    func forward1<Input>(_ path: KeyPath<Self, (@MainActor (Input) -> Void)?>) -> (
      @MainActor (Input) -> Void
    )? {
      guard self[keyPath: path] != nil else { return nil }
      return { latest()?[keyPath: path]?($0) }
    }
    func forward1R<Input, Output>(_ path: KeyPath<Self, (@MainActor (Input) -> Output?)?>) -> (
      @MainActor (Input) -> Output?
    )? {
      guard self[keyPath: path] != nil else { return nil }
      return { latest()?[keyPath: path]?($0) }
    }
    func forward2<First, Second>(_ path: KeyPath<Self, (@MainActor (First, Second) -> Void)?>) -> (
      @MainActor (First, Second) -> Void
    )? {
      guard self[keyPath: path] != nil else { return nil }
      return { latest()?[keyPath: path]?($0, $1) }
    }
    var copy = Self(
      loadOlder: Self.forward(loadOlder, \.loadOlder, to: latest),
      dismissError: Self.forward(dismissError, \.dismissError, to: latest),
      retry: Self.forward(retry, \.retry, to: latest),
      resume: Self.forward(resume, \.resume, to: latest),
      share: Self.forward(share, \.share, to: latest))
    copy.openSession = forward1(\.openSession)
    copy.openAttachment = forward1(\.openAttachment)
    copy.openURL = forward1(\.openURL)
    copy.respond = forward2(\.respond)
    if validateForm != nil { copy.validateForm = { latest()?.validateForm?($0, $1) } }
    copy.forkFrom = forward1(\.forkFrom)
    copy.forkUnavailableReason = forkUnavailableReason
    copy.messageURL = forward1R(\.messageURL)
    copy.openSideChat = forward1(\.openSideChat)
    copy.openChild = forward1(\.openChild)
    copy.retryFailedTurn = forward1(\.retryFailedTurn)
    copy.replyWithSelection = forward1(\.replyWithSelection)
    copy.askInSideChat = forward1(\.askInSideChat)
    copy.editSentMessage = forward1(\.editSentMessage)
    copy.typeIntoComposer = forward1(\.typeIntoComposer)
    copy.pendingSubmission = forward1R(\.pendingSubmission)
    copy.forkToRecover = forward1(\.forkToRecover)
    if openSignIn != nil { copy.openSignIn = { await latest()?.openSignIn?() ?? .notPending } }
    copy.sessionTitle = forward1R(\.sessionTitle)
    copy.viewerID = viewerID
    return copy
  }
}

extension TranscriptView {
  static func lastAnswerID(_ rows: [Row]) -> String? {
    rows.last { $0.role == .assistant && !$0.isStreaming && !$0.text.isEmpty }?.id
  }
}

nonisolated struct CLIBlockEntry: Hashable, Sendable, Identifiable {
  let block: CLIBlock
  let decorations: [String: MessageDecoration]
  var id: String { block.id }
}

extension TranscriptLayoutMemo {
  struct CLIFooterFormat: Equatable {
    let calendar = Calendar.current
    let locale = Locale.current
    let day: Date
    init(at date: Date) { day = calendar.startOfDay(for: date) }
  }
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
      for: Array(earlier), timestamps: state.timestamps, isRunning: state.header.status == .running,
      closesLastTurn: true)
    let leading = Self.entries(segments, state, decorations)
    var extended = Prefix(
      rows: state.rows[..<split], decorations: decorations, responseIDs: responses,
      callIDs: retainedCalls.union(earlierCalls),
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

@MainActor @Observable final class TranscriptRowsPacer {
  typealias Rows = (rows: [Row], revision: UInt64)
  static let defaultInterval: Duration = .milliseconds(50)
  private(set) var published = 0
  private(set) var isPreparing = false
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
  init(interval: Duration = defaultInterval, preparingLimit: Duration = .milliseconds(400)) {
    self.interval = interval
    self.preparingLimit = preparingLimit
  }
  func rows(from reader: LiveTranscriptRows, trackingPublications: Bool = true) -> Rows {
    self.reader = reader
    if lastPublished == nil {
      latest = track(reader)
      lastPublished = clock.now
    }
    if trackingPublications { _ = published }
    return latest
  }
  func state(
    _ state: ConversationViewState, reading liveRows: LiveTranscriptRows?,
    trackingPublications: Bool = true
  ) -> ConversationViewState {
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
  private func resetRows() {
    pending?.cancel()
    observation &+= 1
    (pending, reader, lastPublished, latest) = (nil, nil, nil, ([], 0))
    (warmup, hasPrepared, isHeld, isStale) = (MarkdownWarmup(), false, false, false)
    if isPreparing { isPreparing = false }
  }
  func setShown(_ isShown: Bool) {
    self.isShown = isShown
    guard isShown, isStale || hasUnreadRevision else { return }
    isStale = false
    guard !latest.rows.isEmpty else {
      schedule(after: .zero)
      return
    }
    pending?.cancel()
    publish()
  }
  func hold() { isHeld = true }
  func release() {
    guard isHeld else { return }
    isHeld = false
    guard isShown, isStale || hasUnreadRevision else { return }
    isStale = false
    pending?.cancel()
    publish()
  }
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
  private var hasUnreadRevision: Bool {
    guard let reader else { return false }
    return reader.read().revision != latest.revision
  }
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
  func schedule(after delay: Duration) {
    pending?.cancel()
    pending = Task { [weak self] in
      if delay > .zero {
        do { try await Task.sleep(for: Theme.Timing.pause(delay)) } catch { return }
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

@MainActor protocol TranscriptRowsSubscriber: AnyObject {
  func flushPendingRows()
  func rowsDidChange()
}

@MainActor private final class ResumeOnce {
  private var continuation: CheckedContinuation<Void, Never>?
  init(_ continuation: CheckedContinuation<Void, Never>) { self.continuation = continuation }
  func resume() {
    continuation?.resume()
    continuation = nil
  }
}

@MainActor @Observable final class TranscriptDisclosures {
  @MainActor @Observable final class Choice {
    // swiftlint:disable:next discouraged_optional_boolean
    var isExpanded: Bool?
  }

  private enum ReasoningTime {
    case started(Date)
    case finished(TimeInterval)
  }
  @ObservationIgnored private var reasoning: [String: ReasoningTime] = [:]
  @ObservationIgnored private var choices: [String: Choice] = [:]
  @ObservationIgnored var changed: () -> Void = {}
  func choice(_ key: String) -> Choice {
    if let choice = choices[key] { return choice }
    let choice = Choice()
    choices[key] = choice
    return choice
  }
  func madeChoice(_ key: String) -> Bool? {  // swiftlint:disable:this discouraged_optional_boolean
    choices[key]?.isExpanded
  }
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
  func reset() { (choices, reasoning) = ([:], [:]) }
}

extension NativeViewContext {
  private enum TranscriptDisclosuresOption: NativeContextKey {
    static let defaultValue: TranscriptDisclosures? = nil
  }
  var transcriptDisclosures: TranscriptDisclosures? {
    get { self[TranscriptDisclosuresOption.self] }
    set { self[TranscriptDisclosuresOption.self] = newValue }
  }
}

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
  func binding(_ key: String) -> NativeValue<Bool> {
    NativeValue(get: { isExpanded(key) }, set: { choose($0, for: key) })
  }
}
