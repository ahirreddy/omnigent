import Observation
import SwiftUI

/// One user turn on the turn rail: the user message's segment id and its text.
nonisolated struct TranscriptTurn: Hashable, Sendable, Identifiable {
  let id: String
  let text: String
}

/// What the turn rail shows. Only the rail reads it, so the transcript publishes turns and the
/// active turn here without re-rendering itself.
@MainActor
@Observable
final class TurnRailModel {
  private(set) var turns: [TranscriptTurn] = []
  /// The turn owning the middle of the screen.
  private(set) var activeID: String?
  @ObservationIgnored private(set) var indices: [String: Int] = [:]
  /// The rows' and turns' places in the last order the active turn was found in.
  @ObservationIgnored private var places: TurnPlaces?

  func setTurns(_ turns: [TranscriptTurn]) {
    guard turns != self.turns else { return }
    indices = Dictionary(
      turns.enumerated().lazy.map { ($0.element.id, $0.offset) },
      uniquingKeysWith: { first, _ in first })
    self.turns = turns
  }

  func setActive(_ id: String?) {
    if id != activeID { activeID = id }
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
      let start = max(0, middle - max(1, shown.count))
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
struct TurnRail: View {
  let model: TurnRailModel
  let jump: (String) -> Void
  let preview: (String) -> String
  let loadOlder: () -> Void

  @State private var hoveredID: String?
  @State private var previewY: CGFloat = 0
  @State private var tracker = TurnRailScroll()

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

  var body: some View {
    if model.turns.count >= 2 {
      rail
        .overlay(alignment: .topLeading) { previewBox }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Turns")
        .accessibilityIdentifier("turn-rail")
    }
  }

  private var rail: some View {
    let content = TurnRailContent(
      turns: model.turns, indices: model.indices, activeID: model.activeID, hoveredID: hoveredID,
      jump: jump, offsetChanged: { tracker.offset = $0 }, loadOlder: loadOlder)
    return TurnRailNativeViewport(content: content)
      .frame(width: Self.width, height: min(Self.maxHeight, content.documentHeight))
      .onContinuousHover { phase in hover(phase) }
  }

  /// The preview beside the hovered tick. The guides sit on the stack, not on the preview: an
  /// overlay ignores the guides of a view inside an `if`.
  private var previewBox: some View {
    ZStack(alignment: .topLeading) {
      if let hoveredID, let index = model.indices[hoveredID] {
        let turn = model.turns[index]
        TurnPreview(text: turn.text, response: preview(turn.id))
          .allowsHitTesting(false)
          .transition(.opacity)
      }
    }
    .alignmentGuide(.top) { $0[VerticalAlignment.center] - previewY }
    .alignmentGuide(.leading) { _ in -32 }
  }

  /// Picks the tick under the pointer from its height in the rail and the rail's scroll.
  private func hover(_ phase: HoverPhase) {
    guard case .active(let location) = phase else {
      if hoveredID != nil { hoveredID = nil }
      return
    }
    let index = Int(((location.y + tracker.offset - Self.fade) / Self.pitch).rounded(.down))
    guard model.turns.indices.contains(index) else {
      if hoveredID != nil { hoveredID = nil }
      return
    }
    let id = model.turns[index].id
    if id != hoveredID {
      hoveredID = id
      previewY = Self.fade + (CGFloat(index) + 0.5) * Self.pitch - tracker.offset
    }
  }
}

/// The pointer reads the native scroll offset without invalidating the overlay as it scrolls.
@MainActor
private final class TurnRailScroll {
  var offset: CGFloat = 0
}

/// The hover preview: the user's message, then the start of the reply.
private struct TurnPreview: View {
  let text: String
  let response: String

  var body: some View {
    VStack(alignment: .leading, spacing: Theme.Spacing.extraSmall) {
      Text(text.isEmpty ? "(no text)" : text)
        .font(.callout.weight(.medium))
        .lineLimit(2)
      if !response.isEmpty {
        Text(response).font(.callout).foregroundStyle(.secondary).lineLimit(3)
      }
    }
    .padding(.horizontal, Theme.Spacing.medium)
    .padding(.vertical, Theme.Spacing.small)
    .frame(width: 320, alignment: .leading)
    .background(.background, in: RoundedRectangle(cornerRadius: Theme.Radius.medium))
    .overlay {
      RoundedRectangle(cornerRadius: Theme.Radius.medium).strokeBorder(.separator)
    }
    .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
    .accessibilityHidden(true)
  }
}

/// Puts the ``TurnRail`` at the transcript's leading edge, vertically centered, wherever the
/// width is regular (Mac, iPad); compact widths leave it out, as the web does on phones.
struct TurnRailOverlay: ViewModifier {
  let model: TurnRailModel
  let jump: (String) -> Void
  let preview: (String) -> String
  let loadOlder: () -> Void
  @Environment(\.layoutWidth) private var layoutWidth

  func body(content: Content) -> some View {
    content.overlay(alignment: .leading) {
      if layoutWidth == .regular {
        TurnRail(model: model, jump: jump, preview: preview, loadOlder: loadOlder)
      }
    }
  }
}
