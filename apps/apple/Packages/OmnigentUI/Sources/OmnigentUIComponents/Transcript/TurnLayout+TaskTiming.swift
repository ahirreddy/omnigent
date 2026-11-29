import Foundation

extension TurnLayout {
  /// Individual fold durations. A marker delimits the work done for a task.
  static func workDurations(
    _ segments: [TurnSegment], byResponse: [String: TimeInterval], timestamps: [String: Date]
  ) -> [String: TimeInterval] {
    var result: [String: TimeInterval] = [:]
    for turn in segments.split(whereSeparator: \.isTurnBoundary) {
      if turn.contains(where: { $0.taskMarkerRow != nil }) {
        timeTaskStretches(turn, timestamps: timestamps, into: &result)
      } else {
        for case .worked(let id, let response?, _, _) in turn {
          result[id] = byResponse[response]
        }
      }
    }
    return result
  }

  private static func timeTaskStretches(
    _ turn: ArraySlice<TurnSegment>, timestamps: [String: Date],
    into result: inout [String: TimeInterval]
  ) {
    guard let first = turn.first?.items.first?.rows.first,
      let last = turn.last?.items.last?.rows.last
    else { return }
    // Use one clock for the entire turn. Local observations and server stamps can differ.
    let serverClock = first.createdAt != nil && last.createdAt != nil
    func stamp(_ row: Row) -> Date? { serverClock ? row.createdAt : timestamps[row.id] }
    var start = stamp(first)
    var work: [String] = []
    func finish(at end: Date?) {
      if work.count == 1, let start, let end, end >= start {
        result[work[0]] = end.timeIntervalSince(start)
      }
      start = end
      work.removeAll(keepingCapacity: true)
    }
    for segment in turn {
      if let marker = segment.taskMarkerRow {
        finish(at: stamp(marker))
      } else if case .worked(let id, _, _, _) = segment {
        work.append(id)
      }
    }
    if !turn.contains(where: \.isStreaming) { finish(at: stamp(last)) }
  }
}

extension TurnSegment {
  fileprivate var taskMarkerRow: Row? {
    guard case .item(.activity(let row)) = self, row.activity?.kind == .taskMarker else {
      return nil
    }
    return row
  }
}
