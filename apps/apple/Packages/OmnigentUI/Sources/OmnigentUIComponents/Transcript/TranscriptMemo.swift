import Foundation
import Observation
import OmnigentCoreFFI
import OmnigentPlatform
import os

nonisolated struct SegmentEntry: Hashable, Sendable, Identifiable {
  let segment: TurnSegment
  let decorations: [String: MessageDecoration]
  let duration: TimeInterval?
  var id: String { segment.id }
}
@MainActor final class TranscriptLayoutMemo {
  private struct Inputs: Equatable {
    var revision: UInt64
    var sessionID: String
    var viewerName: String?
    var rows: [Row]
    var isRunning, isShared: Bool
    var timestamps: [String: Date]
    var turnDurations: [String: TimeInterval]
    var pullRequests: ChatPullRequestReferences
    init(_ state: ConvState) {
      (revision, sessionID, viewerName, rows) = (state.revision, state.header.id, state.viewerName, state.rows)
      (isRunning, isShared, timestamps, turnDurations, pullRequests) = (
        state.header.status == .running, state.isShared, state.timestamps, state.turnDurations, state.chatPullRequestReferences
      )
    }
  }
  struct DecorationInputs: Equatable {
    var lastAnswerID, activePromptID, viewerName: String?
    var timestamps: [String: Date]
    var turnDurations: [String: TimeInterval]
    var isShared: Bool
    var pullRequests: ChatPullRequestReferences
  }
  struct Prefix {
    var rows: ArraySlice<Row>
    var decorations: DecorationInputs
    var responseIDs, callIDs: Set<String>
    var entries: [SegmentEntry]
    var turns: [TranscriptTurn]
    var blocks: [CLIBlockEntry] = []
    var footerFormat: CLIFooterFormat?
    var tableHistory: (isCLI: Bool, history: TranscriptTableHistory)?
  }
  struct CLIFooterFormat: Equatable {
    let (calendar, locale, day): (Calendar, Locale, Date)
    init(at date: Date) { (calendar, locale, day) = (.current, .current, Calendar.current.startOfDay(for: date)) }
  }
  var (toolRuns, prefix, tailEntries) = (ToolRunPresentation(), nil as Prefix?, [] as [SegmentEntry])
  private var (inputs, cachedIDs) = (nil as Inputs?, nil as (isCLI: Bool, ids: [String])?)
  private var (tailBlocks, cachedBlocks, cachedEntries, cachedTurns) = ([] as [CLIBlockEntry], [] as [CLIBlockEntry], [] as [SegmentEntry], [] as [TranscriptTurn])
  private var (tailTurns, turnsUsePrefix) = ([] as [TranscriptTurn], false)
  private(set) var (computations, prefixReuses) = (0, 0)
  func entries(for state: ConvState) -> [SegmentEntry] {
    refresh(state)
    if cachedEntries.isEmpty { cachedEntries = prefix.map { $0.entries + tailEntries } ?? tailEntries }
    return cachedEntries
  }
  func blocks(for state: ConvState) -> [CLIBlockEntry] {
    refresh(state)
    if cachedBlocks.isEmpty {
      let tail = openBlocks(for: state)
      cachedBlocks = prefix.map { $0.blocks + tail } ?? tail
    }
    return cachedBlocks
  }
  func openBlocks(for state: ConvState) -> [CLIBlockEntry] {
    if !tailBlocks.isEmpty { return tailBlocks }
    let lastAns = state.header.status == .running ? nil : TranscriptView.lastAnswerID(state.rows)
    if let entries = prefix?.entries, prefix?.blocks.isEmpty == true {
      let now = Date()
      prefix?.blocks = Self.cliBlocks(entries[...], state: state, lastAnswerID: lastAns, closesLastTurn: true, now: now)
      prefix?.footerFormat = CLIFooterFormat(at: now)
    }
    tailBlocks = Self.cliBlocks(tailEntries[...], state: state, lastAnswerID: lastAns)
    return tailBlocks
  }
  func rowIDs(for state: ConvState, isCLI: Bool) -> [String] {
    refresh(state)
    if let cachedIDs, cachedIDs.isCLI == isCLI { return cachedIDs.ids }
    let ids = isCLI ? blocks(for: state).map(\.id) : entries(for: state).map(\.id)
    cachedIDs = (isCLI, ids)
    return ids
  }
  static func cliBlocks(_ entries: ArraySlice<SegmentEntry>, state: ConvState, lastAnswerID: String?, closesLastTurn: Bool = false, now: Date = Date()) -> [CLIBlockEntry] {
    CLILayout.blocks(entries.map(\.segment), durations: state.turnDurations, timestamps: state.timestamps, isRunning: state.header.status == .running, closesLastTurn: closesLastTurn, now: now)
      .map { CLIBlockEntry(block: $0, decorations: Self.cliDecorations(for: $0, state: state, lastAnswerID: lastAnswerID)) }
  }
  func refresh(_ state: ConvState) {
    let current = Inputs(state)
    guard current != inputs else { return }
    let signpost = PerformanceSignposts.transcript.beginInterval("layout")
    defer { PerformanceSignposts.transcript.endInterval("layout", signpost) }
    if inputs?.sessionID != current.sessionID { (toolRuns, prefix) = (ToolRunPresentation(), nil) }
    (inputs, computations) = (current, computations + 1)
    (cachedEntries, cachedBlocks, tailBlocks, cachedIDs) = ([], [], [], nil)
    let reused = layOut(state, isRunning: current.isRunning)
    let tail = Self.turns(tailEntries[...])
    if let prefix {
      if !reused || !turnsUsePrefix || tail != tailTurns { (cachedTurns, tailTurns, turnsUsePrefix) = (prefix.turns + tail, tail, true) }
    } else {
      (cachedTurns, turnsUsePrefix) = (tail, false)
    }
  }
  private static func activePromptID(in rows: [Row], isRunning: Bool) -> String? {
    guard isRunning else { return nil }
    return rows.last { $0.role == .user && !$0.isActivityOnly && !$0.isEphemeral && $0.startupDelivery == nil && $0.awaitingAgentSince == nil }?.id
  }
  private func layOut(_ state: ConvState, isRunning: Bool) -> Bool {
    let dec = DecorationInputs(
      lastAnswerID: isRunning ? nil : TranscriptView.lastAnswerID(state.rows),
      activePromptID: Self.activePromptID(in: state.rows, isRunning: isRunning),
      viewerName: state.viewerName, timestamps: state.timestamps, turnDurations: state.turnDurations,
      isShared: state.isShared, pullRequests: state.chatPullRequestReferences)
    func segs(_ rows: [Row], closes: Bool = false) -> [TurnSegment] {
      toolRuns.segments(for: rows, timestamps: state.timestamps, isRunning: isRunning, closesLastTurn: closes)
    }
    guard let split = state.rows.lastIndex(where: { $0.role == .user && !$0.isActivityOnly }), split > 0 else {
      (prefix, tailEntries) = (nil, Self.entries(segs(state.rows), state, dec))
      return false
    }
    let tailRows = state.rows[split...]
    let (tail, tailResp) = (segs(Array(tailRows)), Set(tailRows.compactMap(\.responseId)))
    if let prefix, prefix.decorations == dec, prefix.rows.count == split, prefix.responseIDs.isDisjoint(with: tailResp), Self.sameRows(state.rows[..<split], prefix.rows) {
      (prefixReuses, tailEntries) = (prefixReuses + 1, Self.entries(tail, state, dec))
      return true
    }
    if prependHistory(state, split: split, decorations: dec, tailResponses: tailResp) {
      tailEntries = Self.entries(tail, state, dec)
      return false
    }
    let prefixRows = Array(state.rows[..<split])
    let (head, responses) = (segs(prefixRows, closes: true), Set(prefixRows.compactMap(\.responseId)))
    guard responses.isDisjoint(with: tailResp) else {
      (prefix, tailEntries) = (nil, Self.entries(segs(state.rows), state, dec))
      return false
    }
    let headEntries = Self.entries(head, state, dec)
    prefix = Prefix(rows: state.rows[..<split], decorations: dec, responseIDs: responses, callIDs: Set(prefixRows.compactMap(\.callId)), entries: headEntries, turns: Self.turns(headEntries[...]))
    tailEntries = Self.entries(tail, state, dec)
    return false
  }
  func turns(for state: ConvState) -> [TranscriptTurn] {
    refresh(state)
    return cachedTurns
  }
  static func turns(_ entries: ArraySlice<SegmentEntry>) -> [TranscriptTurn] {
    entries.compactMap { entry in
      guard case .item(.message(let row)) = entry.segment, row.role == .user else { return nil }
      return TranscriptTurn(id: entry.id, text: row.text)
    }
  }
  static func entries(_ segments: [TurnSegment], _ state: ConvState, _ inputs: DecorationInputs) -> [SegmentEntry] {
    let (answers, workDurs) = (lastAnswerIDs(segments), TurnLayout.workDurations(segments, byResponse: inputs.turnDurations, timestamps: inputs.timestamps))
    return segments.map { seg in
      let dur: TimeInterval? = if case .worked(let id, _, _, _) = seg { workDurs[id] } else { nil }
      var decs = Self.decorations(for: seg.items, state: state, lastAnswerID: inputs.lastAnswerID, activePromptID: inputs.activePromptID)
      if case .item(.message(let row)) = seg, row.role == .assistant, !row.isStreaming, let respID = row.responseId, answers[respID] == row.id {
        decs[row.id]?.workedFor = inputs.turnDurations[respID]
      }
      return SegmentEntry(segment: seg, decorations: decs, duration: dur)
    }
  }
  static func lastAnswerIDs(_ segments: [TurnSegment]) -> [String: String] {
    var result: [String: String] = [:]
    for case .item(.message(let row)) in segments where row.role == .assistant { if let respID = row.responseId { result[respID] = row.id } }
    return result
  }
  private static func decorations(for items: [TranscriptItem], state: ConvState, lastAnswerID: String?, activePromptID: String? = nil) -> [String: MessageDecoration] {
    var result: [String: MessageDecoration] = [:]
    let refs = state.chatPullRequestReferences
    for case .message(let row) in items {
      let promptState: PromptRunState? =
        row.role != .user ? nil
        : row.id == activePromptID ? .running
        : row.isQueuedPending ? .queued
        : row.awaitingAgentSince != nil || (row.isEphemeral && row.startupDelivery == nil) ? .submitted : nil
      let other = state.isShared && row.role == .user && row.author != nil && row.author != state.viewerName
      result[row.id] = MessageDecoration(
        timestamp: state.timestamps[row.id] ?? row.createdAt, showsActions: row.id == lastAnswerID,
        showsAvatar: other, linkedText: row.role == .assistant ? refs.resolve(row.text) : nil,
        promptReferences: row.role == .user && row.text.contains("#") ? refs : nil, promptState: promptState)
    }
    return result
  }
  static func cliDecorations(for block: CLIBlock, state: ConvState, lastAnswerID: String?) -> [String: MessageDecoration] {
    guard case .segment(let seg) = block else { return [:] }
    return decorations(for: seg.items, state: state, lastAnswerID: lastAnswerID, activePromptID: activePromptID(in: state.rows, isRunning: state.header.status == .running))
  }
  func tableRows(for state: ConvState, isCLI: Bool, offersOlder: Bool) -> TrRows {
    func build(_ settled: TranscriptTableHistory.Rows, _ open: [TrRow]) -> TrRows {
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
      let header = TrRow.header(for: state, isCLI: isCLI, isEmpty: settled.isEmpty && open.isEmpty, offersOlder)
      return TrRows(header: TrRow(.header(header)), history: history, tail: open + [TrRow(.footer(TrRow.footer(for: state, isCLI: isCLI)))])
    }
    refresh(state)
    return isCLI
      ? build(.blocks(prefix?.blocks ?? []), openBlocks(for: state).map { .init(.block($0)) })
      : build(.segments(prefix?.entries ?? []), tailEntries.map { .init(.segment($0)) })
  }
  nonisolated static func sameRows(_ lhs: ArraySlice<Row>, _ rhs: ArraySlice<Row>) -> Bool {
    let (cur, prev) = (lhs.span, rhs.span)
    guard cur.count == prev.count else { return false }
    if cur.isIdentical(to: prev) { return true }
    for idx in cur.indices where cur[idx] != prev[idx] { return false }
    return true
  }
  func prependHistory(_ state: ConvState, split: Int, decorations: DecorationInputs, tailResponses: Set<String>) -> Bool {
    guard let prev = prefix, prev.decorations == decorations else { return false }
    let added = split - prev.rows.count
    guard added > 0, state.rows[added..<split].first?.id == prev.rows.first?.id,
      Self.sameRows(state.rows[added..<split], prev.rows),
      let firstUser = prev.rows.firstIndex(where: { $0.role == .user && !$0.isActivityOnly }),
      let firstEntry = prev.entries.firstIndex(where: { $0.id == prev.rows[firstUser].id })
    else { return false }
    let (earlier, retained) = (state.rows[..<(added + firstUser)], prev.rows[firstUser...])
    let (retResp, retCalls) = (firstUser == 0 ? prev.responseIDs : Set(retained.compactMap(\.responseId)), firstUser == 0 ? prev.callIDs : Set(retained.compactMap(\.callId)))
    let (earlyCalls, earlyResp) = (Set(earlier.compactMap(\.callId)), Set(earlier.compactMap(\.responseId)))
    let responses = retResp.union(earlyResp)
    guard responses.isDisjoint(with: tailResponses), retResp.isDisjoint(with: earlyResp), retCalls.isDisjoint(with: earlyCalls) else { return false }
    let leading = Self.entries(toolRuns.segments(for: Array(earlier), timestamps: state.timestamps, isRunning: state.header.status == .running, closesLastTurn: true), state, decorations)
    var ext = Prefix(
      rows: state.rows[..<split], decorations: decorations, responseIDs: responses,
      callIDs: retCalls.union(earlyCalls), entries: leading + prev.entries[firstEntry...],
      turns: Self.turns(leading[...]) + prev.turns)
    if let known = prev.tableHistory {
      if known.isCLI {
        let now = Date()
        let (fmt, firstUserID) = (CLIFooterFormat(at: now), prev.rows[firstUser].id)
        if prev.footerFormat == fmt,
          let first = prev.blocks.firstIndex(where: { if case .segment(let seg) = $0.block { seg.isUserMessage && seg.id == firstUserID } else { false } })
        {
          let added = Self.cliBlocks(leading[...], state: state, lastAnswerID: ext.decorations.lastAnswerID, closesLastTurn: true, now: now)
          (ext.blocks, ext.footerFormat) = (added + prev.blocks[first...], fmt)
          ext.tableHistory = (true, TranscriptTableHistory(.blocks(ext.blocks), retained: .init(identity: known.history.identity, oldStart: first, newStart: added.count)))
        }
      } else {
        ext.tableHistory = (false, TranscriptTableHistory(.segments(ext.entries), retained: .init(identity: known.history.identity, oldStart: firstEntry, newStart: leading.count)))
      }
    }
    prefix = ext
    return true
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
    var copy = Self()
    (copy.forkUnavailableReason, copy.viewerID) = (forkUnavailableReason, viewerID)
    for path: WritableKeyPath<Self, (@MainActor () -> Void)?> in [\.loadOlder, \.dismissError, \.retry, \.resume, \.share] where self[keyPath: path] != nil {
      copy[keyPath: path] = { latest()?[keyPath: path]?() }
    }
    func fwd1<Arg>(_ paths: WritableKeyPath<Self, (@MainActor (Arg) -> Void)?>...) {
      for path in paths where self[keyPath: path] != nil { copy[keyPath: path] = { latest()?[keyPath: path]?($0) } }
    }
    func fwdR<Arg, Out>(_ path: WritableKeyPath<Self, (@MainActor (Arg) -> Out?)?>) {
      if self[keyPath: path] != nil { copy[keyPath: path] = { latest()?[keyPath: path]?($0) } }
    }
    fwd1(\.openSession, \.openChild, \.replyWithSelection, \.askInSideChat, \.typeIntoComposer)
    fwd1(\.forkFrom, \.openSideChat, \.retryFailedTurn, \.editSentMessage)
    fwd1(\.openAttachment)
    fwd1(\.openURL)
    fwd1(\.forkToRecover)
    fwdR(\.messageURL)
    fwdR(\.pendingSubmission)
    fwdR(\.sessionTitle)
    if respond != nil { copy.respond = { latest()?.respond?($0, $1) } }
    if validateForm != nil { copy.validateForm = { latest()?.validateForm?($0, $1) } }
    if openSignIn != nil { copy.openSignIn = { await latest()?.openSignIn?() ?? .notPending } }
    return copy
  }
}
extension TranscriptView {
  static func lastAnswerID(_ rows: [Row]) -> String? { rows.last { $0.role == .assistant && !$0.isStreaming && !$0.text.isEmpty }?.id }
}
nonisolated struct CLIBlockEntry: Hashable, Sendable, Identifiable {
  let block: CLIBlock
  let decorations: [String: MessageDecoration]
  var id: String { block.id }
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
  init(interval: Duration = defaultInterval, preparingLimit: Duration = .milliseconds(400)) { (self.interval, self.preparingLimit) = (interval, preparingLimit) }
  func rows(from reader: LiveTranscriptRows, trackingPublications: Bool = true) -> Rows {
    self.reader = reader
    if lastPublished == nil { (latest, lastPublished) = (track(reader), clock.now) }
    if trackingPublications { _ = published }
    return latest
  }
  func state(_ state: ConvState, reading liveRows: LiveTranscriptRows?, trackingPublications: Bool = true) -> ConvState {
    if sessionID != state.header.id {
      if sessionID != nil { resetRows() }
      sessionID = state.header.id
    }
    guard let liveRows else {
      if reader != nil { resetRows() }
      return state
    }
    var copy = state
    let live = rows(from: liveRows, trackingPublications: trackingPublications)
    (copy.rows, copy.revision) = (live.rows, live.revision)
    if isPreparing { copy.isHydrating = true }
    return copy
  }
  private func resetRows() {
    cancelTask(&pending)
    observation &+= 1
    isTrackingReader = false
    (reader, lastPublished, latest) = (nil, nil, ([], 0))
    (warmup, hasPrepared, isHeld, isStale) = (MarkdownWarmup(), false, false, false)
    if isPreparing { isPreparing = false }
  }
  func setShown(_ isShown: Bool) {
    self.isShown = isShown
    flushPending(deferEmpty: true)
  }
  func hold() { isHeld = true }
  func release() {
    guard isHeld else { return }
    isHeld = false
    flushPending(deferEmpty: false)
  }
  private func flushPending(deferEmpty: Bool) {
    guard isShown, isStale || (reader.map { $0.read().revision != latest.revision } ?? false) else { return }
    isStale = false
    if deferEmpty, latest.rows.isEmpty {
      schedule(after: .zero)
      return
    }
    cancelTask(&pending)
    publish()
  }
  func flushImmediately(from reader: LiveTranscriptRows?) {
    guard isShown, !isHeld, let reader else { return }
    self.reader = reader
    cancelTask(&pending)
    isStale = false
    if isPreparing { isPreparing = false }
    (latest, lastPublished, published) = (track(reader), clock.now, published + 1)
  }
  func showCompletedPage(from reader: LiveTranscriptRows) {
    guard isShown, !isHeld, let first = latest.rows.first?.id, let lastPublished, clock.now - lastPublished < interval else { return }
    let page = reader.read()
    let added = page.rows.count - latest.rows.count
    guard page.revision != latest.revision, added > 0, page.rows.first?.id != first, page.rows[added].id == first else { return }
    self.reader = reader
    schedule(after: .zero)
  }
  @ObservationIgnored private var isTrackingReader = false
  private func track(_ reader: LiveTranscriptRows) -> Rows {
    if isTrackingReader { return reader.read() }
    observation &+= 1
    let current = observation
    isTrackingReader = true
    return withObservationTracking { reader.read() } onChange: { [weak self] in
      Task { @MainActor in
        guard let self, self.observation == current else { return }
        self.isTrackingReader = false
        guard self.isShown, !self.isHeld else {
          self.isStale = true
          return
        }
        guard self.pending == nil else { return }
        self.schedule(after: max(.zero, self.interval - (self.lastPublished.map { self.clock.now - $0 } ?? self.interval)))
      }
    }
  }
  func schedule(after delay: Duration) {
    cancelTask(&pending)
    pending = Task { [weak self] in
      if delay > .zero, !(await pauseFor(delay)) { return }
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
      (hasPrepared, isPreparing) = (true, true)
      nativeList?.rowsDidChange()
      let limit = preparingLimit
      pending = Task { [weak self] in
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
          let once = ResumeOnce(cont)
          Task { @MainActor in
            await ready.value
            once.resume()
          }
          Task { @MainActor in
            _ = await pauseFor(limit)
            once.resume()
          }
        }
        guard let self, !Task.isCancelled else { return }
        isPreparing = false
        publish()
      }
      return
    }
    if isPreparing { isPreparing = false }
    (latest, lastPublished, published) = (track(reader), clock.now, published + 1)
    nativeList?.rowsDidChange()
    PerformanceSignposts.transcript.emitEvent("rows published")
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
    case started(Date), finished(TimeInterval)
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
    case (true, .started), (false, nil): return nil
    case (true, _):
      choices["reasoning-\(row.id)"]?.isExpanded = nil
      reasoning[row.id] = .started(Date())
      return nil
    case (false, .started(let start)):
      let dur = Date().timeIntervalSince(start)
      reasoning[row.id] = .finished(dur)
      return dur
    case (false, .finished(let dur)): return dur
    }
  }
  func reset() { (choices, reasoning) = ([:], [:]) }
}
extension NativeViewContext {
  var transcriptDisclosures: TranscriptDisclosures? {
    get { self[TypeKey<TranscriptDisclosures>.self] }
    set { self[TypeKey<TranscriptDisclosures>.self] = newValue }
  }
}
@MainActor struct RowDisclosure {
  let store: TranscriptDisclosures
  init(_ ctx: TabCtx = .init()) { store = ctx.transcriptDisclosures ?? TranscriptDisclosures() }
  func isExpanded(_ key: String, default fallback: Bool = false) -> Bool { store.choice(key).isExpanded ?? fallback }
  func choose(_ expanded: Bool, for key: String) {
    store.choice(key).isExpanded = expanded
    store.changed()
  }
  func forget(_ key: String) {
    store.choice(key).isExpanded = nil
    store.changed()
  }
  func binding(_ key: String) -> NativeValue<Bool> { NativeValue({ isExpanded(key) }, { choose($0, for: key) }) }
}
