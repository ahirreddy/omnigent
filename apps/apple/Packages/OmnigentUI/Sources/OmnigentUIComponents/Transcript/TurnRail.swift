import Foundation

/// One user turn on the turn rail: the user message's segment id and its text.
nonisolated struct TranscriptTurn: Hashable, Sendable, Identifiable {
  let id: String
  let text: String
}

/// What the turn rail shows. Only the rail reads it, so the transcript publishes turns and the
/// active turn here without re-rendering itself.
@MainActor
final class TurnRailModel {
  private(set) var turns: [TranscriptTurn] = []
  /// The turn owning the middle of the screen.
  private(set) var activeID: String?
  weak var surface: TurnRailSurface?
  private(set) var indices: [String: Int] = [:]
  /// The rows' and turns' places in the last order the active turn was found in.
  private(set) var places: TurnPlaces?

  func setTurns(_ turns: [TranscriptTurn]) {
    guard turns != self.turns else { return }
    indices = Dictionary(
      turns.enumerated().lazy.map { ($0.element.id, $0.offset) },
      uniquingKeysWith: { first, _ in first })
    self.turns = turns
    surface?.refreshTurns()
  }

  func setActive(_ id: String?) {
    guard id != activeID else { return }
    activeID = id
    surface?.refreshTicks()
  }

  /// Marks the turn owning the middle of the visible rows (``activeTurn(order:turns:visible:)``).
  /// While `order` and the turns are the arrays of the last call, that costs the rows on screen.
  /// - Parameters:
  ///   - order: Every rendered row id, top to bottom.
  ///   - visible: The ids on screen.
  func setActive(order: [String], visible: Set<String>) {
    if places?.order != order || places?.turns != turns {
      places = TurnPlaces(order: order, turns: turns)
    }
    setActive(places?.activeTurn(visible: visible))
  }

  /// Native lists already know the visible row positions. Resolve a nearby user turn directly
  /// so appending messages or prepending a page need not rebuild the whole transcript index.
  func setActive(in rows: TranscriptRowIndex, visible: Range<Int>) {
    let shown = visible.clamped(to: rows.ids.indices)
    guard !shown.isEmpty else {
      setActive(nil)
      return
    }
    if !rows.hasRepeatedIDs {
      let middle = shown.lowerBound + shown.count / 2
      // A tall answer can fill the viewport while several tool rows separate it from its prompt.
      let start = max(0, middle - max(32, shown.count))
      if let owner = rows.ids[start...middle].last(where: { indices[$0] != nil }) {
        setActive(owner)
        return
      }
    }
    // Long tool runs use the cached index. Repeated IDs retain the visibility-by-ID behavior.
    setActive(order: rows.ids, visible: Set(rows.ids[shown]))
  }

  /// The turn owning the middle of the visible rows: the nearest user turn at or above it, or
  /// the first turn when every visible row sits above them all (the web's `activeTurnId`).
  /// - Parameters:
  ///   - order: Every rendered row id, top to bottom.
  ///   - turns: The ids in `order` that are user turns.
  ///   - visible: The ids on screen.
  /// - Returns: The active turn, or `nil` with nothing on screen.
  nonisolated static func activeTurn(
    order: [String], turns: Set<String>, visible: Set<String>
  ) -> String? {
    let shown = order.indices.filter { visible.contains(order[$0]) }
    guard !shown.isEmpty else { return nil }
    let middle = shown[shown.count / 2]
    if let owner = order[...middle].last(where: turns.contains) { return owner }
    return order.first(where: turns.contains)
  }

  /// The leading text of the reply after `turnID`: its first non-empty assistant message.
  /// - Parameters:
  ///   - turnID: The user turn.
  ///   - entries: The transcript's segments.
  /// - Returns: Up to 240 characters, or `""` without a reply yet.
  nonisolated static func responsePreview(after turnID: String, in entries: [SegmentEntry])
    -> String
  {
    guard let start = entries.firstIndex(where: { $0.id == turnID }) else { return "" }
    return responsePreview(in: entries[(start + 1)...].lazy.map(\.segment))
  }

  nonisolated static func responsePreview(in segments: some Sequence<TurnSegment>) -> String {
    for segment in segments {
      guard case .item(.message(let row)) = segment else { continue }
      if row.role == .user { return "" }
      let text = row.text.trimmingCharacters(in: .whitespacesAndNewlines)
      if row.role == .assistant, !text.isEmpty { return String(text.prefix(240)) }
    }
    return ""
  }
}

/// Where each row and each user turn sits in the transcript's order, so the active turn is found
/// from the rows on screen instead of a walk over every row.
nonisolated struct TurnPlaces {
  let order: [String]
  let turns: [TranscriptTurn]
  /// Each row's place in ``order``.
  private let places: [String: Int]
  /// An id repeats in ``order``, so ``places`` holds only one of its places.
  private let hasRepeats: Bool
  /// The places of the rows that are turns, top to bottom.
  private let turnPlaces: [Int]

  init(order: [String], turns: [TranscriptTurn]) {
    self.order = order
    self.turns = turns
    let turnIDs = Set(turns.map(\.id))
    var places = [String: Int](minimumCapacity: order.count)
    var turnPlaces: [Int] = []
    var hasRepeats = false
    for (place, id) in order.enumerated() {
      if places.updateValue(place, forKey: id) != nil { hasRepeats = true }
      if turnIDs.contains(id) { turnPlaces.append(place) }
    }
    self.places = places
    self.hasRepeats = hasRepeats
    self.turnPlaces = turnPlaces
  }

  /// The turn owning the middle of the visible rows, as
  /// ``TurnRailModel/activeTurn(order:turns:visible:)`` finds it.
  /// - Parameter visible: The ids on screen.
  /// - Returns: The active turn, or `nil` with nothing on screen.
  func activeTurn(visible: Set<String>) -> String? {
    guard !hasRepeats else {
      return TurnRailModel.activeTurn(
        order: order, turns: Set(turns.map(\.id)), visible: visible)
    }
    let shown = visible.compactMap { places[$0] }.sorted()
    guard !shown.isEmpty else { return nil }
    let middle = shown[shown.count / 2]
    // The first turn below the middle, by halving: the one before it owns the middle.
    var low = 0
    var high = turnPlaces.count
    while low < high {
      let probe = (low + high) / 2
      if turnPlaces[probe] <= middle { low = probe + 1 } else { high = probe }
    }
    let owner = low > 0 ? turnPlaces[low - 1] : turnPlaces.first
    return owner.map { order[$0] }
  }
}

/// The web's turn rail: a minimap at the transcript's leading edge with one tick per user turn.
/// Pointing at a tick previews the turn; clicking scrolls to it. Left out at compact widths (the
/// web hides it on phones). Scrolling the rail to its top pages in older history.
struct TurnRail {
  let model: TurnRailModel
  let jump: (String) -> Void
  let preview: (String) -> String
  let loadOlder: () -> Void

  /// Each tick's band, the whole of it clickable.
  static let pitch: CGFloat = 8
  /// The faded inset above and below the ticks.
  static let fade: CGFloat = 24
  static let maxHeight: CGFloat = 288
  /// The rows' gutter: a wider rail would take clicks meant for the start of a row beside it.
  static let width = Theme.Spacing.gutter
  /// A tick's clickable width, from the rail's leading inset to its trailing edge.
  static let tickWidth = width - Theme.Spacing.small
  /// A tick's drawn width while the pointer is elsewhere.
  static let restingTickWidth: CGFloat = 7
  /// Where a resting tick ends, from the transcript's leading edge.
  static let restingEdge = Theme.Spacing.small + restingTickWidth

  var height: CGFloat {
    min(Self.maxHeight, 2 * Self.fade + CGFloat(model.turns.count) * Self.pitch)
  }
}
