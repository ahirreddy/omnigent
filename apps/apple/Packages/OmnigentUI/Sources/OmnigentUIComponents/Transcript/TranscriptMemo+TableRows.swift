import Foundation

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
