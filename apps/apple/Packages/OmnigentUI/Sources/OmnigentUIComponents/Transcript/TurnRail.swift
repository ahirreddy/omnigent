import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import QuartzCore

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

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

// MARK: - TurnRailContent

struct TurnRailContent {
  let turns: [TranscriptTurn]
  let indices: [String: Int]
  let activeID: String?
  let hoveredID: String?
  let jump: (String) -> Void
  let offsetChanged: (CGFloat) -> Void
  let loadOlder: () -> Void

  nonisolated static func identifier(_ id: String) -> String { "turn-rail-tick-\(id)" }
  nonisolated static func label(_ text: String) -> String {
    String(localized: "Jump to: \(text.prefix(80))")
  }

  @MainActor static func visibleRange(in viewport: CGRect, count: Int, overscan: Int) -> Range<Int>
  {
    let lower = max(0, min(count, Int(floor(viewport.minY / TurnRail.pitch)) - overscan))
    let upper = max(lower, min(count, Int(ceil(viewport.maxY / TurnRail.pitch)) + overscan))
    return lower..<upper
  }

  var documentHeight: CGFloat { 2 * TurnRail.fade + CGFloat(turns.count) * TurnRail.pitch }
  var markedID: String? { hoveredID == nil ? activeID : nil }
}

struct TurnRailFollow {
  private var firstID: String?
  private var activeID: String?
  private var activeIndex: Int?

  /// Follow a new active turn, or keep the reader's position when history is inserted above it.
  mutating func target(
    for content: TurnRailContent, offset: CGFloat, height: CGFloat, scrolling: Bool
  ) -> CGFloat? {
    guard height > 0 else { return nil }
    let index = content.activeID.flatMap { content.indices[$0] }
    defer {
      firstID = content.turns.first?.id
      activeID = content.activeID
      activeIndex = index
    }
    let changed = content.activeID != activeID || index != activeIndex
    if changed { LoopProbe.record("turn rail active", content.activeID ?? "none") }
    let prepended =
      firstID == content.turns.first?.id ? nil : firstID.flatMap { content.indices[$0] }
    let next: CGFloat
    if let index, changed,
      content.hoveredID == nil, !scrolling, content.activeID != activeID || prepended == nil
    {
      let center = TurnRail.fade + (CGFloat(index) + 0.5) * TurnRail.pitch
      next = center - height / 2
    } else if let prepended {
      next = offset + CGFloat(prepended) * TurnRail.pitch
    } else {
      return nil
    }
    let result = min(max(0, next), max(0, content.documentHeight - height))
    return result == offset ? nil : result
  }
}

@MainActor
final class TurnRailFade {
  let layer = CAGradientLayer()

  init() {
    let clear = CGColor(gray: 0, alpha: 0)
    let black = CGColor(gray: 0, alpha: 1)
    layer.colors = [clear, black, black, clear]
    layer.startPoint = CGPoint(x: 0.5, y: 0)
    layer.endPoint = CGPoint(x: 0.5, y: 1)
  }

  func fit(_ bounds: CGRect) {
    guard !bounds.isEmpty, layer.frame != bounds else { return }
    let fraction = Double(min(0.5, TurnRail.fade / bounds.height))
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layer.frame = bounds
    layer.locations = [0, .init(value: fraction), .init(value: 1 - fraction), 1]
    CATransaction.commit()
  }
}

/// Keeps the preview under a stationary pointer as the native viewport scrolls.
@MainActor
final class TurnRailPointer {
  struct Hit: Equatable {
    let index: Int
    let centerY: CGFloat
  }

  private(set) var hit: Hit?
  var changed: (() -> Void)?
  private var pointerY: CGFloat?
  private var offset: CGFloat = 0
  private var pending = false

  func move(to locationY: CGFloat?) {
    pointerY = locationY
    updateHit()
  }

  func scrolled(to offset: CGFloat) {
    self.offset = offset
    guard pointerY != nil, !pending else { return }
    pending = true
    // Native scrolling can also happen inside layout. Publish once after that pass.
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      pending = false
      updateHit()
    }
  }

  private func updateHit() {
    let next = pointerY.map { locationY in
      let index = Int(floor((locationY + offset - TurnRail.fade) / TurnRail.pitch))
      return Hit(
        index: index, centerY: TurnRail.fade + (CGFloat(index) + 0.5) * TurnRail.pitch - offset)
    }
    guard hit != next else { return }
    hit = next
    changed?()
  }
}

// MARK: - TurnRailSurface

#if os(macOS)
  typealias TurnRailScroll = TurnRailMacScroll
  typealias TurnRailLabel = NSTextField
#else
  typealias TurnRailScroll = TurnRailMobileScroll
  typealias TurnRailLabel = UILabel
#endif

/// The scrollable gutter and a non-interactive preview beside it.
final class TurnRailSurface: LoopingPlatformView {
  private var scroll: TurnRailScroll?
  private let pointer = TurnRailPointer()
  private var rail: TurnRail?
  private var environment = NativeViewContext()
  private var preview: TurnRailPreview?
  #if os(macOS)
    private var tracking: NSTrackingArea?
    override var isFlipped: Bool { true }
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    isHidden = true
    pointer.changed = { [weak self] in
      self?.refreshTicks()
      self?.refreshPreview()
    }
    #if os(macOS)
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
      setAccessibilityIdentifier("turn-rail")
    #else
      accessibilityIdentifier = "turn-rail"
      accessibilityContainerType = .list
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func mount(_ next: TurnRail, in parent: LoopingPlatformView, environment: NativeViewContext) {
    guard environment.layoutWidth == .regular else {
      if rail != nil {
        detach()
        removeFromSuperview()
      }
      return
    }
    #if os(macOS)
      if unsafe superview == nil { parent.addSubview(self, positioned: .below, relativeTo: nil) }
    #else
      if superview == nil { parent.insertSubview(self, at: 0) }
    #endif
    if frame != parent.bounds { frame = parent.bounds }
    show(next, environment: environment)
  }

  func show(_ next: TurnRail, environment: NativeViewContext) {
    if rail?.model !== next.model { detach() }
    rail = next
    next.model.surface = self
    self.environment = environment
    let title = String(localized: "Turns", locale: environment.locale)
    #if os(macOS)
      setAccessibilityLabel(title)
    #else
      accessibilityLabel = title
    #endif
    refreshTurns()
  }

  func refreshTurns() {
    guard let rail, rail.model.turns.count >= 2 else {
      clear()
      return
    }
    if scroll == nil {
      let scroll = TurnRailScroll()
      self.scroll = scroll
      addSubview(scroll)
      #if os(iOS)
        scroll.addGestureRecognizer(
          UIHoverGestureRecognizer(target: self, action: #selector(hover)))
      #endif
    }
    isHidden = false
    fitGutter()
    refreshTicks()
    refreshPreview()
  }

  func detach() {
    if rail?.model.surface === self { rail?.model.surface = nil }
    rail = nil
    clear()
  }

  private func clear() {
    guard let scroll else { return }
    isHidden = true
    self.scroll = nil
    scroll.removeFromSuperview()
    #if os(macOS)
      if let tracking { removeTrackingArea(tracking) }
      tracking = nil
    #endif
    pointer.move(to: nil)
    pointer.scrolled(to: 0)
    preview?.removeFromSuperview()
    preview = nil
  }

  private var hoveredTurn: TranscriptTurn? {
    guard let hit = pointer.hit, let turns = rail?.model.turns, turns.indices.contains(hit.index)
    else { return nil }
    return turns[hit.index]
  }

  func refreshTicks() {
    guard let rail, let scroll else { return }
    let model = rail.model
    let content = TurnRailContent(
      turns: model.turns, indices: model.indices, activeID: model.activeID,
      hoveredID: hoveredTurn?.id, jump: rail.jump, offsetChanged: pointer.scrolled,
      loadOlder: rail.loadOlder)
    #if os(macOS)
      scroll.show(content, enabled: environment.isEnabled)
    #else
      scroll.show(
        content, enabled: environment.isEnabled, reduceMotion: environment.accessibilityReduceMotion
      )
    #endif
  }

  func refreshPreview() {
    guard let turn = hoveredTurn, let rail else {
      preview?.isHidden = true
      return
    }
    let card = preview ?? TurnRailPreview(frame: .zero)
    if preview == nil { addSubview(card) }
    preview = card
    card.show(turn.text, response: rail.preview(turn.id), environment: environment)
    card.isHidden = false
    positionPreview()
  }

  private var rtl: Bool { environment.layoutDirection == .rightToLeft }

  private func fitGutter() {
    guard let scroll, let rail else { return }
    let width = min(bounds.width, TurnRail.width)
    let height = min(bounds.height, rail.height)
    let frame = CGRect(
      x: rtl ? bounds.width - width : 0, y: (bounds.height - height) / 2,
      width: width, height: height)
    if scroll.frame != frame {
      scroll.frame = frame
      #if os(macOS)
        updateBand()
      #endif
    }
    positionPreview()
  }

  private func positionPreview() {
    guard let scroll, let preview, !preview.isHidden, let hit = pointer.hit else { return }
    let inset: CGFloat = 32
    let width = max(0, min(bounds.width - inset, 320))
    let height = preview.height(at: width)
    let frame = CGRect(
      x: rtl ? bounds.width - inset - width : inset,
      y: scroll.frame.minY + hit.centerY - height / 2, width: width,
      height: height)
    if preview.frame != frame { preview.frame = frame }
  }

  #if os(macOS)
    override func layout() {
      super.layout()
      fitGutter()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
      guard let scroll, !isHiddenOrHasHiddenAncestor else { return nil }
      return unsafe scroll.hitTest(convert(point, from: superview))
    }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      updateBand()
    }

    private func updateBand() {
      guard let scroll, scroll.frame != tracking?.rect else { return }
      if let tracking { removeTrackingArea(tracking) }
      let area = NSTrackingArea(
        rect: scroll.frame, options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp],
        owner: self)
      tracking = area
      addTrackingArea(area)
    }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }

    override func mouseMoved(with event: NSEvent) {
      guard let scroll else { return }
      let point = convert(event.locationInWindow, from: nil)
      pointer.move(to: scroll.frame.contains(point) ? point.y - scroll.frame.minY : nil)
    }

    override func mouseExited(with event: NSEvent) { pointer.move(to: nil) }
  #else
    override func layoutSubviews() {
      super.layoutSubviews()
      fitGutter()
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
      scroll?.frame.contains(point) == true
    }

    @objc private func hover(_ gesture: UIHoverGestureRecognizer) {
      guard let scroll else { return }
      let inside = gesture.state == .began || gesture.state == .changed
      pointer.move(to: inside ? gesture.location(in: scroll).y : nil)
    }
  #endif
}

private final class TurnRailPreview: LoopingPlatformView {
  private let question = makeLabel(lines: 2)
  private let answer = makeLabel(lines: 3)
  private var content: Content?
  private var size: CGSize?

  private struct Content: Equatable {
    let text: String
    let response: String
    let regular: PlatformFont
    let medium: PlatformFont
  }

  #if os(macOS)
    override var isFlipped: Bool { true }
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(question)
    addSubview(answer)
    #if os(macOS)
      wantsLayer = true
      setAccessibilityElement(false)
      setAccessibilityChildren([])
      guard let layer else { return }
    #else
      accessibilityElementsHidden = true
      isUserInteractionEnabled = false
    #endif
    layer.cornerRadius = Theme.Radius.medium
    layer.borderWidth = 1
    layer.shadowOpacity = 0.12
    layer.shadowOffset = CGSize(width: 0, height: 2)
    layer.shadowRadius = 8
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  private static func makeLabel(lines: Int) -> TurnRailLabel {
    #if os(macOS)
      let label = NSTextField(wrappingLabelWithString: "")
      label.maximumNumberOfLines = lines
      label.cell?.truncatesLastVisibleLine = true
      label.setAccessibilityElement(false)
    #else
      let label = UILabel()
      label.numberOfLines = lines
    #endif
    return label
  }

  func show(_ text: String, response: String, environment: NativeViewContext) {
    let context = environment
    let next = Content(
      text: text.isEmpty ? String(localized: "(no text)", locale: environment.locale) : text,
      response: response, regular: context.font(.callout),
      medium: context.font(.callout, weight: .medium))
    #if os(macOS)
      layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
      layer?.borderColor = NSColor.separatorColor.cgColor
      question.textColor = .labelColor
      answer.textColor = .secondaryLabelColor
    #else
      backgroundColor = .systemBackground
      layer.borderColor = UIColor.separator.resolvedColor(with: traitCollection).cgColor
      answer.textColor = .secondaryLabel
    #endif
    guard content != next else { return }
    content = next
    size = nil
    question.font = next.medium
    answer.font = next.regular
    answer.isHidden = response.isEmpty
    #if os(macOS)
      question.stringValue = next.text
      answer.stringValue = response
    #else
      question.text = next.text
      answer.text = response
    #endif
  }

  func height(at width: CGFloat) -> CGFloat {
    if let size, size.width == width { return size.height }
    let inset = Theme.Spacing.medium
    let padding = Theme.Spacing.small
    let available = CGSize(width: max(0, width - 2 * inset), height: .greatestFiniteMagnitude)
    var bottom = padding
    for label in [question, answer] where !label.isHidden {
      #if os(macOS)
        let measured =
          label.cell?.cellSize(forBounds: CGRect(origin: .zero, size: available)) ?? .zero
      #else
        let measured = label.sizeThatFits(available)
      #endif
      if label === answer { bottom += Theme.Spacing.extraSmall }
      label.frame = CGRect(
        x: inset, y: bottom, width: available.width, height: ceil(measured.height))
      bottom = label.frame.maxY
    }
    size = CGSize(width: width, height: bottom + padding)
    return bottom + padding
  }
}
