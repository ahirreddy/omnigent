import Foundation
import OmnigentPlatform
import SwiftUI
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

/// The transcript's folded layout, computed once per change of the rows and the values the
/// decorations read, not on every body pass. Between changes the same arrays are returned, so
/// SwiftUI's comparison of the row lists is an identity check instead of a deep one.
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
    ]
  }

  /// A copy whose actions call `latest`'s.
  /// - Parameter latest: The newest actions.
  /// - Returns: The forwarding copy.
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
    forwardQuotes(into: &copy, to: latest)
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

  /// Reply and Ask in side chat, which quote text from the transcript.
  private func forwardQuotes(into copy: inout Self, to latest: @escaping @MainActor () -> Self?) {
    if replyWithSelection != nil {
      copy.replyWithSelection = { latest()?.replyWithSelection?($0) }
    }
    if askInSideChat != nil { copy.askInSideChat = { latest()?.askInSideChat?($0) } }
    if editSentMessage != nil { copy.editSentMessage = { latest()?.editSentMessage?($0) } }
    if typeIntoComposer != nil { copy.typeIntoComposer = { latest()?.typeIntoComposer?($0) } }
    copy.viewerID = viewerID
  }
}

extension TranscriptView {
  /// The last settled assistant answer, whose actions stay visible while idle.
  static func lastAnswerID(_ rows: [Row]) -> String? {
    rows.last { $0.role == .assistant && !$0.isStreaming && !$0.text.isEmpty }?.id
  }
}
