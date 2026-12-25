import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import QuartzCore

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

nonisolated struct TranscriptTurn: Hashable, Sendable, Identifiable {
  let id: String
  let text: String
}

@MainActor final class TurnRailModel {
  private(set) var turns: [TranscriptTurn] = []
  private(set) var activeID: String?
  weak var surface: TurnRailSurface?
  private(set) var indices: [String: Int] = [:]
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
  func setActive(order: [String], visible: Set<String>) {
    if places?.order != order || places?.turns != turns {
      places = TurnPlaces(order: order, turns: turns)
    }
    setActive(places?.activeTurn(visible: visible))
  }
  func setActive(in rows: TranscriptRowIndex, visible: Range<Int>) {
    let shown = visible.clamped(to: rows.ids.indices)
    guard !shown.isEmpty else {
      setActive(nil)
      return
    }
    if !rows.hasRepeatedIDs {
      let middle = shown.lowerBound + shown.count / 2
      let start = max(0, middle - max(32, shown.count))
      if let owner = rows.ids[start...middle].last(where: { indices[$0] != nil }) {
        setActive(owner)
        return
      }
    }
    setActive(order: rows.ids, visible: Set(rows.ids[shown]))
  }
  nonisolated static func activeTurn(order: [String], turns: Set<String>, visible: Set<String>)
    -> String?
  {
    let shown = order.indices.filter { visible.contains(order[$0]) }
    guard !shown.isEmpty else { return nil }
    let middle = shown[shown.count / 2]
    if let owner = order[...middle].last(where: turns.contains) { return owner }
    return order.first(where: turns.contains)
  }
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

nonisolated struct TurnPlaces {
  let order: [String]
  let turns: [TranscriptTurn]
  private let places: [String: Int]
  private let hasRepeats: Bool
  private let turnPlaces: [Int]
  init(order: [String], turns: [TranscriptTurn]) {
    (self.order, self.turns) = (order, turns)
    let turnIDs = Set(turns.map(\.id))
    var places = [String: Int](minimumCapacity: order.count)
    var turnPlaces: [Int] = []
    var hasRepeats = false
    for (place, id) in order.enumerated() {
      if places.updateValue(place, forKey: id) != nil { hasRepeats = true }
      if turnIDs.contains(id) { turnPlaces.append(place) }
    }
    (self.places, self.hasRepeats, self.turnPlaces) = (places, hasRepeats, turnPlaces)
  }
  func activeTurn(visible: Set<String>) -> String? {
    guard !hasRepeats else {
      return TurnRailModel.activeTurn(order: order, turns: Set(turns.map(\.id)), visible: visible)
    }
    let shown = visible.compactMap { places[$0] }.sorted()
    guard !shown.isEmpty else { return nil }
    let middle = shown[shown.count / 2]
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

struct TurnRail {
  let model: TurnRailModel
  let jump: (String) -> Void
  let preview: (String) -> String
  let loadOlder: () -> Void
  static let pitch: CGFloat = 8
  static let fade: CGFloat = 24
  static let maxHeight: CGFloat = 288
  static let width = Theme.Spacing.gutter
  static let tickWidth = width - Theme.Spacing.small
  static let restingTickWidth: CGFloat = 7
  static let restingEdge = Theme.Spacing.small + restingTickWidth
  var height: CGFloat {
    min(Self.maxHeight, 2 * Self.fade + CGFloat(model.turns.count) * Self.pitch)
  }
}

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
    if let index, changed, content.hoveredID == nil, !scrolling,
      content.activeID != activeID || prepended == nil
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

@MainActor final class TurnRailFade {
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
    CATransaction.withoutActions {
      layer.frame = bounds
      layer.locations = [0, .init(value: fraction), .init(value: 1 - fraction), 1]
    }
  }
}

@MainActor final class TurnRailPointer {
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

final class TurnRailSurface: NativeLayoutView {
  private var scroll: TurnRailScroll?
  private let pointer = TurnRailPointer()
  private var rail: TurnRail?
  private var environment = NativeViewContext()
  private var preview: TurnRailPreview?
  override init(frame: CGRect) {
    super.init(frame: frame)
    isHidden = true
    pointer.changed = { [weak self] in
      self?.refreshTicks()
      self?.refreshPreview()
    }
    configureSurfaceAccessibility()
  }
  func mount(_ next: TurnRail, in parent: LoopingPlatformView, environment: NativeViewContext) {
    guard environment.layoutWidth == .regular else {
      if rail != nil {
        detach()
        removeFromSuperview()
      }
      return
    }
    if parentView == nil { parent.insertAtBack(self) }
    place(in: parent.bounds)
    show(next, environment: environment)
  }
  func show(_ next: TurnRail, environment: NativeViewContext) {
    if rail?.model !== next.model { detach() }
    rail = next
    next.model.surface = self
    self.environment = environment
    configureAccessibility(label: String(localized: "Turns", locale: environment.locale))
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
      attachHover(to: scroll)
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
    detachHover()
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
    scroll.show(
      content, enabled: environment.isEnabled, reduceMotion: environment.accessibilityReduceMotion)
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
  override func arrange(in rect: CGRect) { fitGutter() }
  private func fitGutter() {
    guard let scroll, let rail else { return }
    let width = min(bounds.width, TurnRail.width)
    let height = min(bounds.height, rail.height)
    let frame = CGRect(
      x: rtl ? bounds.width - width : 0, y: (bounds.height - height) / 2, width: width,
      height: height)
    if scroll.frame != frame {
      scroll.frame = frame
      updateHoverRegion()
    }
    positionPreview()
  }
  private func positionPreview() {
    guard let scroll, let preview, !preview.isHidden, let hit = pointer.hit else { return }
    let inset: CGFloat = 32
    let width = max(0, min(bounds.width - inset, 320))
    let height = preview.height(at: width)
    preview.place(
      x: rtl ? bounds.width - inset - width : inset,
      y: scroll.frame.minY + hit.centerY - height / 2, width: width, height: height)
  }

  #if os(macOS)
    private var tracking: NSTrackingArea?
    private func configureSurfaceAccessibility() {
      configureAccessibility(id: "turn-rail", role: .group, isElement: true)
    }
    private func attachHover(to scroll: TurnRailScroll) {}
    private func detachHover() {
      if let tracking { removeTrackingArea(tracking) }
      tracking = nil
    }
    override func hitTest(_ point: NSPoint) -> NSView? {
      guard let scroll, !isHiddenOrHasHiddenAncestor else { return nil }
      return unsafe scroll.hitTest(convert(point, from: superview))
    }
    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      updateHoverRegion()
    }
    private func updateHoverRegion() {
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
    private func configureSurfaceAccessibility() {
      configureAccessibility(id: "turn-rail")
      accessibilityContainerType = .list
    }
    private func attachHover(to scroll: TurnRailScroll) {
      scroll.addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hover)))
    }
    private func detachHover() {}
    private func updateHoverRegion() {}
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

private final class TurnRailPreview: NativeLayoutView {
  private let question = NativeLabel(lines: 2)
  private let answer = NativeLabel(secondary: true, lines: 3)
  private var content: Content?
  private var size: CGSize?
  private struct Content: Equatable {
    let text: String
    let response: String
    let regular: PlatformFont
    let medium: PlatformFont
  }
  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubviews([question, answer])
    setInteractionEnabled(false)
    configureChrome()
  }

  #if os(macOS)
    private func configureChrome() {
      for label in [question, answer] {
        label.cell?.truncatesLastVisibleLine = true
        label.configureAccessibility(isElement: false)
      }
      wantsLayer = true
      configureAccessibility(isElement: false)
      setAccessibleElements([])
      if let layer { applyShadow(to: layer) }
    }
  #else
    private func configureChrome() {
      accessibilityElementsHidden = true
      applyShadow(to: layer)
    }
  #endif

  private func applyShadow(to layer: CALayer) {
    layer.cornerRadius = Theme.Radius.medium
    layer.borderWidth = 1
    layer.shadowOpacity = 0.12
    layer.shadowOffset = CGSize(width: 0, height: 2)
    layer.shadowRadius = 8
  }
  func show(_ text: String, response: String, environment: NativeViewContext) {
    let next = Content(
      text: text.isEmpty ? String(localized: "(no text)", locale: environment.locale) : text,
      response: response, regular: environment.font(.callout),
      medium: environment.font(.callout, weight: .medium))
    setSurface(
      background: .windowBackground, border: .separator, borderWidth: 1,
      cornerRadius: Theme.Radius.medium, continuous: false)
    guard content != next else { return }
    (content, size) = (next, nil)
    (question.font, answer.font, answer.isHidden) = (next.medium, next.regular, response.isEmpty)
    (question.value, answer.value) = (next.text, response)
  }
  override func arrange(in rect: CGRect) { _ = height(at: rect.width) }
  func height(at width: CGFloat) -> CGFloat {
    if let size, size.width == width { return size.height }
    let inset = Theme.Spacing.medium
    let padding = Theme.Spacing.small
    let available = max(0, width - 2 * inset)
    var bottom = padding
    for label in [question, answer] where !label.isHidden {
      if label === answer { bottom += Theme.Spacing.extraSmall }
      let labelHeight = label.height(for: available)
      label.place(x: inset, y: bottom, width: available, height: labelHeight)
      bottom = label.frame.maxY
    }
    size = CGSize(width: width, height: bottom + padding)
    return bottom + padding
  }
}

private struct TurnRailScrollSync {
  var follow = TurnRailFollow()
  var positioning = false
  var lastOffset: CGFloat = 0
  mutating func noteOffset(_ offset: CGFloat, content: TurnRailContent?, loadOlder: Bool) -> Bool {
    guard lastOffset != offset else { return false }
    lastOffset = offset
    content?.offsetChanged(offset)
    if !positioning, loadOlder, offset < 40 { content?.loadOlder() }
    return true
  }
}

private enum TurnRailTickGeometry {
  static func markRect(in bounds: CGRect, width: CGFloat, rtl: Bool) -> CGRect {
    CGRect(x: rtl ? bounds.maxX - width : 0, y: bounds.midY - 1, width: width, height: 2)
  }
}

#if os(macOS)
  typealias TurnRailScroll = TurnRailMacScroll
  final class TurnRailMacScroll: NSScrollView {
    private let page = TranscriptFlippedView(frame: .zero)
    private let ticks = TurnRailMacTicks.Document()
    private let fade = TurnRailFade()
    private var content: TurnRailContent?
    private var sync = TurnRailScrollSync()
    private var live = false
    private var wheel = false
    init() {
      super.init(frame: .zero)
      (borderType, drawsBackground, hasVerticalScroller, hasHorizontalScroller) = (
        .noBorder, false, false, false
      )
      (automaticallyAdjustsContentInsets, documentView, wantsLayer) = (false, page, true)
      page.addSubview(ticks)
      layer?.mask = fade.layer
      contentView.postsBoundsChangedNotifications = true
      let center = NotificationCenter.default
      center.addObserver(
        self, selector: #selector(moved(_:)), name: NSView.boundsDidChangeNotification,
        object: contentView)
      center.addObserver(
        self, selector: #selector(startLive(_:)),
        name: NSScrollView.willStartLiveScrollNotification, object: self)
      center.addObserver(
        self, selector: #selector(endLive(_:)), name: NSScrollView.didEndLiveScrollNotification,
        object: self)
    }
    required init?(coder: NSCoder) { nil }
    func show(_ next: TurnRailContent, enabled: Bool, reduceMotion _: Bool = false) {
      content = next
      ticks.show(next, enabled: enabled)
      positionDocument()
    }
    override func layout() {
      super.layout()
      fade.fit(bounds)
      positionDocument()
    }
    private func positionDocument() {
      guard let content, !sync.positioning else { return }
      let viewport = contentView.bounds
      guard !viewport.isEmpty else { return }
      sync.positioning = true
      defer { sync.positioning = false }
      let size = NSSize(width: viewport.width, height: content.documentHeight)
      if page.frame.size != size { page.setFrameSize(size) }
      ticks.fit(
        to: NSRect(
          x: userInterfaceLayoutDirection == .rightToLeft ? 0 : Theme.Spacing.small,
          y: TurnRail.fade, width: TurnRail.tickWidth,
          height: CGFloat(content.turns.count) * TurnRail.pitch))
      if let target = sync.follow.target(
        for: content, offset: viewport.minY, height: viewport.height, scrolling: live || wheel)
      {
        contentView.scroll(to: NSPoint(x: 0, y: target))
        reflectScrolledClipView(contentView)
      }
    }
    override func scrollWheel(with event: NSEvent) {
      wheel = true
      super.scrollWheel(with: event)
      wheel = false
    }
    @objc private func startLive(_ notification: Notification) { live = true }
    @objc private func endLive(_ notification: Notification) { live = false }
    @objc private func moved(_ notification: Notification) {
      _ = sync.noteOffset(contentView.bounds.minY, content: content, loadOlder: live || wheel)
    }
  }

  enum TurnRailMacTicks {
    final class Document: NSView {
      private static let overscan = 8
      private var turns: [TranscriptTurn] = []
      private var firstTickY: CGFloat = 0
      private var indices: [String: Int] = [:]
      private var activeID: String?
      private var hoveredID: String?
      private var buttonsEnabled = true
      private var jump: (String) -> Void = { _ in }
      private var buttons: [String: Tick] = [:]
      private var spare: [Tick] = []
      private weak var clip: NSClipView?
      private var drawnRange: Range<Int>?
      private var accessibleTurns: [String: AccessibleTurn] = [:]
      private var accessibleOrder: [AccessibleTurn] = []
      override var isFlipped: Bool { true }
      func show(_ content: TurnRailContent, enabled: Bool) {
        jump = content.jump
        let changed = turns != content.turns
        let reload = changed || buttonsEnabled != enabled
        let (previousActive, previousHover) = (activeID, hoveredID)
        guard
          changed || activeID != content.markedID || hoveredID != content.hoveredID
            || buttonsEnabled != enabled
        else { return }
        if changed {
          if content.turns.first?.id != turns.first?.id {
            if content.turns.count > turns.count, let first = turns.first,
              let nextIndex = content.indices[first.id]
            {
              firstTickY -= CGFloat(nextIndex) * TurnRail.pitch
            } else {
              firstTickY = 0
            }
          }
          (turns, indices, accessibleOrder) = (content.turns, content.indices, [])
        }
        (activeID, hoveredID, buttonsEnabled) = (content.markedID, content.hoveredID, enabled)
        if reload {
          (drawnRange, needsLayout) = (nil, true)
        } else {
          for id in Set([previousActive, previousHover, activeID, hoveredID].compactMap { $0 }) {
            if let button = buttons[id], let turn = button.turn {
              button.show(turn, active: id == activeID, hovered: id == hoveredID)
            }
          }
        }
      }
      func fit(to rect: NSRect) {
        if frame != rect { frame = rect }
        if bounds.origin.y != firstTickY { setBoundsOrigin(NSPoint(x: 0, y: firstTickY)) }
      }
      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        bindClip()
        (drawnRange, needsLayout) = (nil, true)
      }
      override func layout() {
        super.layout()
        bindClip()
        tile()
      }
      private func bindClip() {
        let next = unsafe window == nil ? nil : enclosingScrollView?.contentView
        guard next !== clip else { return }
        let center = NotificationCenter.default
        if let clip {
          center.removeObserver(self, name: NSView.boundsDidChangeNotification, object: clip)
        }
        clip = next
        guard let next else { return }
        next.postsBoundsChangedNotifications = true
        center.addObserver(
          self, selector: #selector(clipChanged(_:)), name: NSView.boundsDidChangeNotification,
          object: next)
      }
      @objc private func clipChanged(_ notification: Notification) { tile() }
      private func tile() {
        guard let clip else { return }
        let viewport = convert(clip.bounds, from: clip).offsetBy(dx: 0, dy: -bounds.minY)
        let range = TurnRailContent.visibleRange(
          in: viewport, count: turns.count, overscan: Self.overscan)
        guard drawnRange != range else { return }
        drawnRange = range
        let rows = turns[range]
        var reusable = inactiveButtons(excluding: Set(rows.map(\.id)))
        for (offset, turn) in rows.enumerated() {
          let rect = frame(at: range.lowerBound + offset)
          let button: Tick
          if let existing = buttons[turn.id] {
            button = existing
          } else {
            button = reusable.popLast() ?? spare.popLast() ?? Tick(frame: rect)
            (button.target, button.action) = (self, #selector(press(_:)))
            if unsafe button.superview !== self { addSubview(button) }
            buttons[turn.id] = button
          }
          if button.frame != rect { button.frame = rect }
          if button.isEnabled != buttonsEnabled { button.isEnabled = buttonsEnabled }
          button.show(turn, active: turn.id == activeID, hovered: turn.id == hoveredID)
        }
        for button in reusable {
          button.removeFromSuperview()
          if spare.count < 2 * Self.overscan { spare.append(button) }
        }
      }
      private func inactiveButtons(excluding wanted: Set<String>) -> [Tick] {
        var reusable: [Tick] = []
        let focused = unsafe window?.firstResponder as? Tick
        for (id, button) in buttons where !wanted.contains(id) {
          if focused === button, let index = indices[id] {
            let rect = frame(at: index)
            if button.frame != rect { button.frame = rect }
            if button.isEnabled != buttonsEnabled { button.isEnabled = buttonsEnabled }
            button.show(turns[index], active: id == activeID, hovered: id == hoveredID)
            continue
          }
          buttons[id] = nil
          reusable.append(button)
        }
        return reusable
      }
      private func frame(at index: Int) -> NSRect {
        NSRect(
          x: 0, y: bounds.minY + CGFloat(index) * TurnRail.pitch, width: TurnRail.tickWidth,
          height: TurnRail.pitch)
      }
      @objc private func press(_ sender: Tick) { if let id = sender.turn?.id { jump(id) } }
      override func isAccessibilityElement() -> Bool { true }
      override func accessibilityRole() -> NSAccessibility.Role? { .group }
      override func accessibilityChildren() -> [Any] {
        if !accessibleOrder.isEmpty { return accessibleOrder }
        var updated: [String: AccessibleTurn] = [:]
        let children = turns.map { turn in
          let element = accessibleTurns[turn.id] ?? AccessibleTurn(id: turn.id, owner: self)
          element.show(turn.text)
          updated[turn.id] = element
          return element
        }
        (accessibleTurns, accessibleOrder) = (updated, children)
        return children
      }
      fileprivate func moveFocus(from turn: TranscriptTurn, backwards: Bool) -> Bool {
        guard let index = indices[turn.id] else { return false }
        let next = backwards ? index - 1 : index + 1
        return turns.indices.contains(next) && focus(turns[next].id)
      }
      @discardableResult private func focus(_ id: String) -> Bool {
        guard buttonsEnabled, let index = indices[id], let window = unsafe window else {
          return false
        }
        scrollToVisible(frame(at: index))
        tile()
        return buttons[id].map { window.makeFirstResponder($0) } ?? false
      }
    }
    fileprivate final class Tick: NSButton {
      private(set) var turn: TranscriptTurn?
      private var active = false
      private var hovered = false
      @objc dynamic var markWidth: CGFloat = TurnRail.restingTickWidth {
        didSet { needsDisplay = true }
      }
      override static func defaultAnimation(forKey key: NSAnimatablePropertyKey) -> Any? {
        key == #keyPath(markWidth) ? CABasicAnimation() : super.defaultAnimation(forKey: key)
      }
      override init(frame: NSRect) {
        super.init(frame: frame)
        (title, isBordered, focusRingType) = ("", false, .exterior)
        setAccessibilityElement(true)
        cell?.setAccessibilityElement(false)
      }
      @available(*, unavailable) required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
      }
      func show(_ turn: TranscriptTurn, active: Bool, hovered: Bool) {
        if self.turn != turn {
          self.turn = turn
          configureAccessibility(
            id: TurnRailContent.identifier(turn.id), label: TurnRailContent.label(turn.text))
        }
        if self.active != active { setAccessibilitySelected(active) }
        if self.hovered != hovered {
          let width = hovered ? TurnRail.tickWidth : TurnRail.restingTickWidth
          if Theme.Motion.isEnabled, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            NSAnimationContext.runAnimationGroup { context in
              (context.duration, context.timingFunction) = (
                0.15, CAMediaTimingFunction(name: .easeOut)
              )
              animator().markWidth = width
            }
          } else {
            markWidth = width
          }
        }
        if self.active != active || self.hovered != hovered {
          (self.active, self.hovered, needsDisplay) = (active, hovered, true)
        }
      }
      override func keyDown(with event: NSEvent) {
        if event.keyCode == 48,
          event.modifierFlags.isDisjoint(with: [.command, .control, .option]), let turn,
          let owner = unsafe superview as? Document,
          owner.moveFocus(from: turn, backwards: event.modifierFlags.contains(.shift))
        {
          return
        }
        super.keyDown(with: event)
      }
      override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        scrollToVisible(bounds)
        return true
      }
      override func draw(_ dirtyRect: NSRect) {
        let tint =
          active || hovered
          ? NSColor.labelColor : NSColor.secondaryLabelColor.withAlphaComponent(0.4)
        (isEnabled ? tint : NSColor.disabledControlTextColor).setFill()
        let line = TurnRailTickGeometry.markRect(
          in: bounds, width: markWidth, rtl: userInterfaceLayoutDirection == .rightToLeft)
        NSBezierPath(roundedRect: line, xRadius: 1, yRadius: 1).fill()
      }
      override func accessibilityRole() -> NSAccessibility.Role? { .button }
      override func accessibilityPerformPress() -> Bool {
        isEnabled && action.map { sendAction($0, to: target) } == true
      }
      override var focusRingMaskBounds: NSRect { bounds }
      override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 2, yRadius: 2).fill()
      }
    }
  }

  extension TurnRailMacTicks.Document {
    fileprivate nonisolated final class AccessibleTurn: NSAccessibilityElement {
      let id: String
      private weak var owner: TurnRailMacTicks.Document?
      private var text: String?
      init(id: String, owner: TurnRailMacTicks.Document) {
        (self.id, self.owner) = (id, owner)
        super.init()
        setAccessibilityRole(.button)
        setAccessibilityIdentifier(TurnRailContent.identifier(id))
      }
      func show(_ text: String) {
        guard self.text != text else { return }
        self.text = text
        setAccessibilityLabel(TurnRailContent.label(text))
      }
      override func accessibilityParent() -> Any? { owner }
      override func isAccessibilityElement() -> Bool { true }
      override func isAccessibilitySelected() -> Bool {
        MainActor.assumeIsolated { [owner, id] in owner?.activeID == id }
      }
      override func isAccessibilityEnabled() -> Bool {
        MainActor.assumeIsolated { [owner] in owner?.buttonsEnabled == true }
      }
      override func isAccessibilityFocused() -> Bool {
        MainActor.assumeIsolated { [owner, id] in
          guard let button = owner?.buttons[id] else { return false }
          return unsafe owner?.window?.firstResponder === button
        }
      }
      override func setAccessibilityFocused(_ focused: Bool) {
        if focused { MainActor.assumeIsolated { [owner, id] in _ = owner?.focus(id) } }
      }
      override func accessibilityPerformPress() -> Bool {
        MainActor.assumeIsolated { [owner, id] in
          guard let owner, owner.buttonsEnabled, owner.indices[id] != nil else { return false }
          owner.jump(id)
          return true
        }
      }
      override func accessibilityFrame() -> NSRect {
        MainActor.assumeIsolated { [owner, id] in
          guard let owner, let window = unsafe owner.window, let index = owner.indices[id] else {
            return .zero
          }
          return window.convertToScreen(owner.convert(owner.frame(at: index), to: nil))
        }
      }
    }
  }
#else
  typealias TurnRailScroll = TurnRailMobileScroll
  final class TurnRailMobileScroll: UIView, UIScrollViewDelegate {
    private let scroll = UIScrollView()
    private let ticks = TurnRailMobileTicks()
    private let fade = TurnRailFade()
    private var sync = TurnRailScrollSync()
    init() {
      super.init(frame: .zero)
      (scroll.contentInsetAdjustmentBehavior, scroll.showsVerticalScrollIndicator) = (.never, false)
      (scroll.showsHorizontalScrollIndicator, scroll.scrollsToTop, scroll.alwaysBounceVertical) = (
        false, false, true
      )
      scroll.delegate = self
      addSubview(scroll)
      scroll.addSubview(ticks)
      layer.mask = fade.layer
    }
    required init?(coder: NSCoder) { nil }
    func show(_ next: TurnRailContent, enabled: Bool, reduceMotion: Bool) {
      ticks.show(next, enabled: enabled, reduceMotion: reduceMotion)
      positionDocument()
    }
    override func layoutSubviews() {
      super.layoutSubviews()
      if scroll.frame != bounds { scroll.frame = bounds }
      fade.fit(bounds)
      positionDocument()
    }
    private func positionDocument() {
      guard !sync.positioning, let content = ticks.content, !scroll.bounds.isEmpty else { return }
      sync.positioning = true
      let size = CGSize(width: scroll.bounds.width, height: content.documentHeight)
      if ticks.frame.size != size { ticks.frame = CGRect(origin: .zero, size: size) }
      if scroll.contentSize != size { scroll.contentSize = size }
      if let target = sync.follow.target(
        for: content, offset: scroll.contentOffset.y, height: scroll.bounds.height,
        scrolling: scroll.isTracking || scroll.isDragging || scroll.isDecelerating)
      {
        scroll.contentOffset = CGPoint(x: 0, y: target)
      }
      sync.positioning = false
      ticks.tile(in: scroll.bounds)
    }
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
      let active = scrollView.isTracking || scrollView.isDragging
      if sync.noteOffset(scrollView.contentOffset.y, content: ticks.content, loadOlder: active),
        !sync.positioning
      {
        ticks.tile(in: scrollView.bounds)
      }
    }
  }

  final class TurnRailMobileTick: UIButton {
    private let mark = UIView()
    private(set) var key: TurnRailMobileTicks.Key?
    private var turn: TranscriptTurn?
    private var showsHover = false
    private var active = false
    override init(frame: CGRect) {
      super.init(frame: frame)
      configureAccessibility(isElement: false)
      mark.setInteractionEnabled(false)
      mark.setSurface(cornerRadius: 1, continuous: false)
      addSubview(mark)
    }
    required init?(coder: NSCoder) { nil }
    func show(
      _ turn: TranscriptTurn, key: TurnRailMobileTicks.Key, content: TurnRailContent, enabled: Bool,
      reduceMotion: Bool
    ) {
      let (active, hovered, sameTurn) = (
        key.id == content.markedID, key.id == content.hoveredID, self.key == key
      )
      guard
        !sameTurn || self.turn != turn || self.active != active || showsHover != hovered
          || isEnabled != enabled
      else { return }
      (self.key, self.active) = (key, active)
      if self.turn != turn {
        self.turn = turn
        configureAccessibility(
          id: TurnRailContent.identifier(turn.id), label: TurnRailContent.label(turn.text))
      }
      if isEnabled != enabled { isEnabled = enabled }
      mark.backgroundColor =
        enabled && (active || hovered) ? .label : UIColor.secondaryLabel.withAlphaComponent(0.4)
      guard showsHover != hovered else { return }
      showsHover = hovered
      if sameTurn, Theme.Motion.isEnabled, !reduceMotion {
        UIView.animate(
          withDuration: 0.15, delay: 0, options: [.beginFromCurrentState, .curveEaseOut]
        ) { self.placeMark() }
      } else {
        mark.layer.removeAllAnimations()
        placeMark()
      }
    }
    func retire() { (key, isEnabled) = (nil, false) }
    override func layoutSubviews() {
      super.layoutSubviews()
      placeMark()
    }
    private func placeMark() {
      mark.frame = TurnRailTickGeometry.markRect(
        in: bounds, width: showsHover ? TurnRail.tickWidth : TurnRail.restingTickWidth,
        rtl: effectiveUserInterfaceLayoutDirection == .rightToLeft)
    }
  }

  final class TurnRailMobileElement: UIAccessibilityElement {
    let key: TurnRailMobileTicks.Key
    private(set) weak var document: TurnRailMobileTicks?
    init(key: TurnRailMobileTicks.Key, document: TurnRailMobileTicks) {
      (self.key, self.document) = (key, document)
      super.init(accessibilityContainer: document)
      (isAccessibilityElement, accessibilityIdentifier) = (true, TurnRailContent.identifier(key.id))
    }
    override var accessibilityLabel: String? {
      get {
        guard let document, let index = document.index(of: key), let content = document.content
        else { return nil }
        return TurnRailContent.label(content.turns[index].text)
      }
      set { super.accessibilityLabel = newValue }
    }
    override var accessibilityTraits: UIAccessibilityTraits {
      get {
        var traits: UIAccessibilityTraits = [.button]
        if document?.content?.markedID == key.id { traits.insert(.selected) }
        if document?.buttonsEnabled != true { traits.insert(.notEnabled) }
        return traits
      }
      set { super.accessibilityTraits = newValue }
    }
    override var accessibilityFrameInContainerSpace: CGRect {
      get { document.flatMap { doc in doc.index(of: key).map { doc.rect(at: $0) } } ?? .null }
      set { super.accessibilityFrameInContainerSpace = newValue }
    }
    override func accessibilityActivate() -> Bool { document?.activate(key) == true }
    override func accessibilityElementDidBecomeFocused() {
      super.accessibilityElementDidBecomeFocused()
      guard let document, let scroll = document.superview as? UIScrollView,
        let index = document.index(of: key)
      else { return }
      scroll.scrollRectToVisible(document.rect(at: index), animated: false)
    }
  }

  final class TurnRailMobileTicks: UIView {
    struct Key: Hashable {
      let id: String
      let occurrence: Int
    }
    private static let overscan = 4
    private(set) var content: TurnRailContent?
    private(set) var buttonsEnabled = true
    private var reduceMotion = false
    private var repeats: [Int: Key] = [:]
    private var repeatIndices: [Key: Int] = [:]
    private var buttons: [Key: TurnRailMobileTick] = [:]
    private var spare: [TurnRailMobileTick] = []
    private var accessible: [Key: TurnRailMobileElement] = [:]
    private var drawnRange: Range<Int>?
    private var lastRTL = false
    override init(frame: CGRect) {
      super.init(frame: frame)
      (isAccessibilityElement, accessibilityContainerType) = (false, .list)
    }
    required init?(coder: NSCoder) { nil }
    func show(_ next: TurnRailContent, enabled: Bool, reduceMotion: Bool) {
      let changed = next.turns != content?.turns
      if changed || next.markedID != content?.markedID || next.hoveredID != content?.hoveredID
        || enabled != buttonsEnabled || reduceMotion != self.reduceMotion
      {
        drawnRange = nil
      }
      (content, buttonsEnabled, self.reduceMotion) = (next, enabled, reduceMotion)
      guard changed else { return }
      indexRepeatedTurns(in: next)
      if !accessible.isEmpty { accessible = accessible.filter { index(of: $0.key) != nil } }
    }
    private func indexRepeatedTurns(in content: TurnRailContent) {
      repeats.removeAll(keepingCapacity: true)
      repeatIndices.removeAll(keepingCapacity: true)
      guard content.indices.count != content.turns.count else { return }
      var counts: [String: Int] = [:]
      for (index, turn) in content.turns.enumerated() where content.indices[turn.id] != index {
        counts[turn.id, default: 0] += 1
        let key = Key(id: turn.id, occurrence: counts[turn.id, default: 0])
        (repeats[index], repeatIndices[key]) = (key, index)
      }
    }
    private func key(at index: Int, in content: TurnRailContent) -> Key {
      repeats[index] ?? Key(id: content.turns[index].id, occurrence: 0)
    }
    func index(of key: Key) -> Int? {
      key.occurrence == 0 ? content?.indices[key.id] : repeatIndices[key]
    }
    func rect(at index: Int) -> CGRect {
      CGRect(
        x: effectiveUserInterfaceLayoutDirection == .rightToLeft ? 0 : Theme.Spacing.small,
        y: TurnRail.fade + CGFloat(index) * TurnRail.pitch, width: TurnRail.tickWidth,
        height: TurnRail.pitch)
    }
    func tile(in viewport: CGRect) {
      guard let content else { return }
      let range = TurnRailContent.visibleRange(
        in: viewport.offsetBy(dx: 0, dy: -TurnRail.fade), count: content.turns.count,
        overscan: Self.overscan)
      let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
      guard drawnRange != range || lastRTL != rtl else { return }
      (drawnRange, lastRTL) = (range, rtl)
      let visible = Set(range.map { key(at: $0, in: content) })
      for key in buttons.keys.filter({ !visible.contains($0) }) {
        guard let button = buttons[key] else { continue }
        if button.isFocused, let index = index(of: key) {
          button.frame = rect(at: index)
          button.show(
            content.turns[index], key: key, content: content, enabled: buttonsEnabled,
            reduceMotion: reduceMotion)
          continue
        }
        buttons.removeValue(forKey: key)
        button.retire()
        button.removeFromSuperview()
        if spare.count < visible.count { spare.append(button) }
      }
      for index in range {
        let key = key(at: index, in: content)
        let button = buttons[key] ?? spare.popLast() ?? makeButton()
        if button.superview == nil {
          addSubview(button)
          buttons[key] = button
        }
        let frame = rect(at: index)
        if button.frame != frame { button.frame = frame }
        button.show(
          content.turns[index], key: key, content: content, enabled: buttonsEnabled,
          reduceMotion: reduceMotion)
      }
    }
    private func makeButton() -> TurnRailMobileTick {
      let button = TurnRailMobileTick(frame: .zero)
      button.addTarget(self, action: #selector(press(_:)), for: .primaryActionTriggered)
      return button
    }
    @objc private func press(_ sender: TurnRailMobileTick) {
      if let key = sender.key { _ = activate(key) }
    }
    func activate(_ key: Key) -> Bool {
      guard buttonsEnabled, index(of: key) != nil, let content else { return false }
      content.jump(key.id)
      return true
    }
    override func accessibilityElementCount() -> Int { content?.turns.count ?? 0 }
    override func accessibilityElement(at index: Int) -> Any? {
      guard let content, content.turns.indices.contains(index) else { return nil }
      let key = key(at: index, in: content)
      if let element = accessible[key] { return element }
      let element = TurnRailMobileElement(key: key, document: self)
      accessible[key] = element
      return element
    }
    override func index(ofAccessibilityElement element: Any) -> Int {
      guard let element = element as? TurnRailMobileElement, element.document === self else {
        return NSNotFound
      }
      return index(of: element.key) ?? NSNotFound
    }
  }
#endif
