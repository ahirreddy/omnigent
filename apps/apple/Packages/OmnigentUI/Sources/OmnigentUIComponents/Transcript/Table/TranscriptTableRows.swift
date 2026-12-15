/// A validated sequence of settled table rows. Retained spans let a page prepend skip older comparisons.
nonisolated final class TranscriptTableHistory: Sendable {
  final class Identity: Sendable {}
  struct Retained: Sendable {
    let identity: Identity
    let oldStart: Int
    let newStart: Int
  }
  enum Rows: RandomAccessCollection, Sendable {
    case segments([SegmentEntry])
    case blocks([CLIBlockEntry])

    var startIndex: Int { 0 }
    var endIndex: Int {
      switch self {
      case .segments(let entries): entries.count
      case .blocks(let blocks): blocks.count
      }
    }

    subscript(index: Int) -> TranscriptTableRow {
      switch self {
      case .segments(let entries): TranscriptTableRow(.segment(entries[index]))
      case .blocks(let blocks): TranscriptTableRow(.block(blocks[index]))
      }
    }
  }

  let identity = Identity()
  let rows: Rows
  let retained: Retained?

  init(_ rows: Rows, retained: Retained? = nil) {
    self.rows = rows
    self.retained = retained
  }
}

/// The table can share already folded and decorated turns between output updates.
nonisolated struct TranscriptTableRows: RandomAccessCollection, Sendable {
  var header: TranscriptTableRow?
  var history: TranscriptTableHistory?
  var tail: [TranscriptTableRow] = []
  let startIndex = 0
  var endIndex: Int { (header == nil ? 0 : 1) + (history?.rows.count ?? 0) + tail.count }

  /// Open at the newest prompt unless the reader needs the actions at the end of the chat.
  func openingPrompt(isCLI: Bool) -> Int? {
    guard !isCLI, last?.showsPendingRequest != true else { return nil }
    return lastIndex(where: \.isUserMessage)
  }

  func userMessage(_ direction: TranscriptNavigation.Direction, from visible: Range<Int>) -> String?
  {
    TranscriptNavigation.target(
      direction, in: self, from: visible.clamped(to: startIndex..<endIndex).first,
      isUserMessage: \.isUserMessage
    )?.id
  }

  subscript(index: Int) -> TranscriptTableRow {
    if index == 0, let header { return header }
    let offset = index - (header == nil ? 0 : 1)
    if let history, offset < history.rows.count { return history.rows[offset] }
    return tail[offset - (history?.rows.count ?? 0)]
  }
}

extension TranscriptTableModel {
  /// During a history update the controller can still index the previous page.
  func directMessageID(_ messageID: String, in displayed: TranscriptTableRows) -> String? {
    guard let position = index(of: messageID), displayed.indices.contains(position) else {
      return nil
    }
    let row = displayed[position]
    return row.id == messageID && row.segment != nil ? messageID : nil
  }

  /// Read the displayed turn without materializing historical segments to find its start.
  func responsePreview(after turnID: String) -> String {
    let start = rowIndex.hasRepeatedIDs ? rows.firstIndex { $0.id == turnID } : index(of: turnID)
    guard let start else { return "" }
    let segments = rows[(start + 1)...].lazy.compactMap(\.segment)
    return TurnRailModel.responsePreview(in: segments)
  }
}

/// How the table's rows changed between two updates: one run of rows replaced (rows added at
/// either end, a page of history above, a sent row's echo), and the rows kept whose content
/// changed (a streamed answer, a decoration that moved).
nonisolated struct TranscriptTableChange: Equatable, Sendable {
  /// Old indices of the rows taken out.
  var removed: Range<Int>
  /// New indices of the rows put in their place.
  var inserted: Range<Int>
  /// New indices of kept rows whose content changed.
  var changed: [Int]

  var orderChanged: Bool { !removed.isEmpty || !inserted.isEmpty }
  var isEmpty: Bool { !orderChanged && changed.isEmpty }

  /// The change from `old` to `new`, matched by id from both ends.
  static func between(_ old: TranscriptTableRows, _ new: TranscriptTableRows) -> Self {
    if let retained = new.history?.retained, retained.identity === old.history?.identity,
      old.tail.count == new.tail.count,
      zip(old.tail, new.tail).allSatisfy({ $0.id == $1.id })
    {
      var changed = old.header == new.header ? [] : [0]
      let tailStart = new.endIndex - new.tail.count
      for index in new.tail.indices where old.tail[index] != new.tail[index] {
        changed.append(tailStart + index)
      }
      return Self(
        removed: 1..<(1 + retained.oldStart), inserted: 1..<(1 + retained.newStart),
        changed: changed)
    }
    let shorter = min(old.count, new.count)
    // The header can change independently of a reused history and always keeps its id.
    let settledEnd = old.history.flatMap { $0 === new.history ? 1 + $0.rows.count : nil } ?? 0
    var prefix = settledEnd
    while prefix < shorter, old[prefix].id == new[prefix].id { prefix += 1 }
    var suffix = 0
    while suffix < shorter - prefix,
      old[old.count - 1 - suffix].id == new[new.count - 1 - suffix].id
    {
      suffix += 1
    }
    var changed: [Int] = []
    if settledEnd > 0, old.header != new.header { changed.append(0) }
    for index in settledEnd..<prefix where old[index].content != new[index].content {
      changed.append(index)
    }
    for offset in 0..<suffix {
      let oldIndex = old.count - suffix + offset
      let newIndex = new.count - suffix + offset
      if old[oldIndex].content != new[newIndex].content { changed.append(newIndex) }
    }
    return Self(
      removed: prefix..<(old.count - suffix), inserted: prefix..<(new.count - suffix),
      changed: changed)
  }
}
