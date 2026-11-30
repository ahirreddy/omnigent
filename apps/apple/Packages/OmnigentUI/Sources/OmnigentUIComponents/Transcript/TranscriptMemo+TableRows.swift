import Foundation

/// One CLI block with its message decorations.
nonisolated struct CLIBlockEntry: Hashable, Sendable, Identifiable {
  let block: CLIBlock
  let decorations: [String: MessageDecoration]

  var id: String { block.id }
}

extension TranscriptLayoutMemo {
  /// The native list's rows. A token arriving in the open turn can reuse the exact settled
  /// rows the list last displayed, including their decorations and content versions.
  func tableRows(for state: ConversationViewState, isCLI: Bool, offersOlder: Bool)
    -> TranscriptTableRows
  {
    func build<Entry>(_ settled: [Entry], _ open: [Entry], row: (Entry) -> TranscriptTableRow)
      -> TranscriptTableRows
    {
      var history: TranscriptTableHistory?
      if !settled.isEmpty {
        if let cached = prefix?.tableHistory, cached.isCLI == isCLI {
          history = cached.history
        } else {
          let made = TranscriptTableHistory(settled.map(row))
          prefix?.tableHistory = (isCLI, made)
          history = made
        }
      }
      let header = TranscriptTableRow.header(
        for: state, isCLI: isCLI, isEmpty: settled.isEmpty && open.isEmpty, offersOlder)
      var tail = open.map(row)
      tail.append(TranscriptTableRow(.footer(TranscriptTableRow.footer(for: state, isCLI: isCLI))))
      return TranscriptTableRows(
        header: TranscriptTableRow(.header(header)), history: history, tail: tail)
    }

    refresh(state)
    if isCLI {
      let open = openBlocks(for: state)
      return build(prefix?.blocks ?? [], open) { TranscriptTableRow(.block($0)) }
    }
    return build(prefix?.entries ?? [], tailEntries) { TranscriptTableRow(.segment($0)) }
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
      state.rows[added..<split] == previous.rows,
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
    if let known = previous.tableHistory, !known.isCLI {
      let earlierRows = leading.map { TranscriptTableRow(.segment($0)) }
      let history = TranscriptTableHistory(
        earlierRows + known.history.rows[firstEntry...],
        retained: .init(
          identity: known.history.identity, oldStart: firstEntry, newStart: earlierRows.count))
      extended.tableHistory = (false, history)
    }
    prefix = extended
    return true
  }
}
