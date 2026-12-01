/// The table's ordered IDs and their lookup positions. Moving the origin lets a history page
/// retain the positions of every row following the page.
nonisolated struct TranscriptRowIndex: Sendable {
  private(set) var ids: [String] = []
  private var places: [String: Int] = [:]
  private var origin = 0

  var hasRepeatedIDs: Bool { places.count != ids.count }

  func index(of id: String) -> Int? {
    places[id].map { $0 - origin }
  }

  mutating func replace(_ removed: Range<Int>, with incoming: [String]) {
    let hadRepeats = hasRepeatedIDs
    for id in ids[removed] { places[id] = nil }
    ids.replaceSubrange(removed, with: incoming)
    let end = removed.lowerBound + incoming.count
    let delta = incoming.count - removed.count
    let changed: Range<Int>
    if delta != 0 && removed.lowerBound < ids.count - end {
      // The suffix moved by delta. Keep its stored positions and reindex the shorter prefix.
      origin -= delta
      changed = 0..<end
    } else {
      changed = removed.lowerBound..<(delta == 0 ? end : ids.count)
    }
    for index in changed { places[ids[index]] = index + origin }

    // Ambiguous IDs keep the last occurrence in display order.
    if hadRepeats || hasRepeatedIDs {
      origin = 0
      places.removeAll(keepingCapacity: true)
      for index in ids.indices { places[ids[index]] = index }
    }
  }
}
