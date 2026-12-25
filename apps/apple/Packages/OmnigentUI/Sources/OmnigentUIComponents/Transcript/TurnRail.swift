import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import QuartzCore

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif
private typealias Rail = TurnRail
private typealias RailContent = TurnRailContent
nonisolated struct TranscriptTurn: Hashable, Sendable, Identifiable { let id, text: String }
@MainActor final class TurnRailModel {
  private(set) var (turns, activeID) = ([] as [TranscriptTurn], nil as String?)
  private(set) var (indices, places) = ([:] as [String: Int], nil as TurnPlaces?)
  weak var surface: TurnRailSurface?
  func setTurns(_ turns: [TranscriptTurn]) {
    guard turns != self.turns else { return }
    let pairs = turns.enumerated().lazy.map { ($0.element.id, $0.offset) }
    (indices, self.turns) = (Dictionary(pairs, uniquingKeysWith: { first, _ in first }), turns)
    surface?.refreshTurns()
  }
  func setActive(_ id: String?) {
    guard id != activeID else { return }
    activeID = id
    surface?.refreshTicks()
  }
  func setActive(order: [String], visible: Set<String>) {
    if places?.order != order || places?.turns != turns {
      places = .init(order: order, turns: turns)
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
      let mid = shown.lowerBound + shown.count / 2
      let slice = rows.ids[max(0, mid - max(32, shown.count))...mid]
      if let owner = slice.last(where: { indices[$0] != nil }) {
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
    return order[...shown[shown.count / 2]].last(where: turns.contains)
      ?? order.first(where: turns.contains)
  }
  nonisolated static func responsePreview(after id: String, in entries: [SegmentEntry]) -> String {
    entries.firstIndex { $0.id == id }.map {
      responsePreview(in: entries[($0 + 1)...].lazy.map(\.segment))
    } ?? ""
  }
  nonisolated static func responsePreview(in segments: some Sequence<TurnSegment>) -> String {
    for case .item(.message(let row)) in segments {
      if row.role == .user { return "" }
      let text = row.text.trimmed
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
    let ids = Set(turns.map(\.id))
    var (map, list, dup) = ([String: Int](minimumCapacity: order.count), [] as [Int], false)
    for (pos, id) in order.enumerated() {
      if map.updateValue(pos, forKey: id) != nil { dup = true }
      if ids.contains(id) { list.append(pos) }
    }
    (places, hasRepeats, turnPlaces) = (map, dup, list)
  }
  func activeTurn(visible: Set<String>) -> String? {
    if hasRepeats {
      return TurnRailModel.activeTurn(order: order, turns: Set(turns.map(\.id)), visible: visible)
    }
    let shown = visible.compactMap { places[$0] }.sorted()
    guard !shown.isEmpty else { return nil }
    var (mid, low, high) = (shown[shown.count / 2], 0, turnPlaces.count)
    while low < high {
      let probe = (low + high) / 2
      if turnPlaces[probe] <= mid { low = probe + 1 } else { high = probe }
    }
    return (low > 0 ? turnPlaces[low - 1] : turnPlaces.first).map { order[$0] }
  }
}
struct TurnRail {
  let model: TurnRailModel
  let jump: (String) -> Void
  let preview: (String) -> String
  let loadOlder: () -> Void
  static let (pitch, fade, maxHeight) = (CGFloat(8), CGFloat(24), CGFloat(288))
  static let (width, restingTickWidth) = (Gap.gutter, CGFloat(7))
  static let (tickWidth, restingEdge) = (width - Gap.small, Gap.small + restingTickWidth)
  var height: CGFloat { min(Self.maxHeight, Self.docHeight(model.turns.count)) }
  static func docHeight(_ count: Int) -> CGFloat { 2 * fade + CGFloat(count) * pitch }
  static func centerY(_ idx: Int) -> CGFloat { fade + (CGFloat(idx) + 0.5) * pitch }
  static func markRect(in bounds: CGRect, width: CGFloat, rtl: Bool) -> CGRect {
    .rtl(leading: 0, top: bounds.midY - 1, width: width, height: 2, in: bounds.maxX, rtl: rtl)
  }
}
struct TurnRailContent {
  let turns: [TranscriptTurn]
  let indices: [String: Int]
  let activeID, hoveredID: String?
  let jump: (String) -> Void
  let offsetChanged: (CGFloat) -> Void
  let loadOlder: () -> Void
  nonisolated static func identifier(_ id: String) -> String { "turn-rail-tick-\(id)" }
  nonisolated static func label(_ text: String) -> String { sloc("Jump to: \(text.prefix(80))") }
  @MainActor static func visibleRange(in view: CGRect, count: Int, overscan: Int) -> Range<Int> {
    let low = max(0, min(count, Int(floor(view.minY / Rail.pitch)) - overscan))
    return low..<max(low, min(count, Int(ceil(view.maxY / Rail.pitch)) + overscan))
  }
  var documentHeight: CGFloat { Rail.docHeight(turns.count) }
  var markedID: String? { hoveredID == nil ? activeID : nil }
}
struct TurnRailFollow {
  private var firstID, activeID: String?
  private var activeIndex: Int?
  mutating func target(
    for content: TurnRailContent, offset: CGFloat, height: CGFloat, scrolling: Bool
  ) -> CGFloat? {
    guard height > 0 else { return nil }
    let idx = content.activeID.flatMap { content.indices[$0] }
    defer { (firstID, activeID, activeIndex) = (content.turns.first?.id, content.activeID, idx) }
    let changed = content.activeID != activeID || idx != activeIndex
    if changed { LoopProbe.record("turn rail active", content.activeID ?? "none") }
    let prep = firstID == content.turns.first?.id ? nil : firstID.flatMap { content.indices[$0] }
    let moved = content.activeID != activeID || prep == nil
    let follow =
      changed && content.hoveredID == nil && !scrolling && moved
      ? idx.map { Rail.centerY($0) - height / 2 } : nil
    guard let next = follow ?? prep.map({ offset + CGFloat($0) * Rail.pitch }) else { return nil }
    let res = min(max(0, next), max(0, content.documentHeight - height))
    return res == offset ? nil : res
  }
}
extension CAGradientLayer {
  fileprivate static func railFade() -> Self {
    let (fade, clear, black) = (Self(), CGColor(gray: 0, alpha: 0), CGColor(gray: 0, alpha: 1))
    fade.colors = [clear, black, black, clear]
    (fade.startPoint, fade.endPoint) = (cgPoint(0.5, 0), cgPoint(0.5, 1))
    return fade
  }
  fileprivate func fitFade(_ bounds: CGRect) {
    guard !bounds.isEmpty, frame != bounds else { return }
    let frac = Double(min(0.5, Rail.fade / bounds.height))
    CATransaction.withoutActions {
      (frame, locations) = (bounds, [0, .init(value: frac), .init(value: 1 - frac), 1])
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
  private var (pointerY, offset, pending) = (nil as CGFloat?, CGFloat(0), false)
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
    let next = pointerY.map { posY -> Hit in
      let idx = Int(floor((posY + offset - Rail.fade) / Rail.pitch))
      return Hit(index: idx, centerY: Rail.centerY(idx) - offset)
    }
    guard hit != next else { return }
    hit = next
    changed?()
  }
}
final class TurnRailSurface: NativeLayoutView {
  private let pointer = TurnRailPointer()
  private var (scroll, rail, preview) = (nil as TurnRailScroll?, nil as Rail?, nil as RailPreview?)
  private var env = TabCtx()
  override init(frame: CGRect) {
    super.init(frame: frame)
    isHidden = true
    pointer.changed = { [weak self] in
      self?.refreshTicks()
      self?.refreshPreview()
    }
    #if os(macOS)
      configureAccessibility(id: "turn-rail", role: .group, isElement: true)
    #else
      configureAccessibility(id: "turn-rail")
      accessibilityContainerType = .list
    #endif
  }
  func mount(_ next: TurnRail, in parent: LoopingPlatformView, environment: TabCtx) {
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
  func show(_ next: TurnRail, environment: TabCtx) {
    if rail?.model !== next.model { detach() }
    (rail, next.model.surface, env) = (next, self, environment)
    a11y(label: env.locale.loc("Turns"))
    refreshTurns()
  }
  func refreshTurns() {
    guard let rail, rail.model.turns.count >= 2 else {
      clear()
      return
    }
    if scroll == nil {
      let created = TurnRailScroll()
      scroll = created
      addSubview(created)
      #if os(iOS)
        created.addGestureRecognizer(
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
    guard let oldScroll = scroll else { return }
    isHidden = true
    scroll = nil
    oldScroll.removeFromSuperview()
    #if os(macOS)
      if let tracking { removeTrackingArea(tracking) }
      tracking = nil
    #endif
    pointer.move(to: nil)
    pointer.scrolled(to: 0)
    if let oldPreview = preview {
      preview = nil
      oldPreview.removeFromSuperview()
    }
  }
  private var hoveredTurn: TranscriptTurn? {
    pointer.hit.flatMap { hit in
      rail.flatMap { $0.model.turns.indices.contains(hit.index) ? $0.model.turns[hit.index] : nil }
    }
  }
  func refreshTicks() {
    guard let rail, let scroll else { return }
    let mod = rail.model
    scroll.show(
      RailContent(
        turns: mod.turns, indices: mod.indices, activeID: mod.activeID, hoveredID: hoveredTurn?.id,
        jump: rail.jump, offsetChanged: pointer.scrolled, loadOlder: rail.loadOlder),
      enabled: env.isEnabled, reduceMotion: env.accessibilityReduceMotion)
  }
  func refreshPreview() {
    guard let turn = hoveredTurn, let rail else {
      preview?.isHidden = true
      return
    }
    let card: RailPreview
    if let existing = preview {
      if existing.parentView !== self { addSubview(existing) }
      card = existing
    } else {
      let created = RailPreview(frame: .zero)
      preview = created
      addSubview(created)
      card = created
    }
    card.show(turn.text, response: rail.preview(turn.id), env: env)
    card.isHidden = false
    positionPreview()
  }
  override func arrange(in rect: CGRect) { fitGutter() }
  private func fitGutter() {
    guard let scroll, let rail else { return }
    let (wid, hgt) = (min(bounds.width, Rail.width), min(bounds.height, rail.height))
    let box = CGRect.rtl(
      leading: 0, top: (bounds.height - hgt) / 2, width: wid, height: hgt, in: bounds.width,
      rtl: env.isRightToLeft)
    if scroll.frame != box {
      scroll.frame = box
      #if os(macOS)
        track(&tracking, rect: box, options: Self.trackOpts)
      #endif
    }
    positionPreview()
  }
  private func positionPreview() {
    guard let scroll, let preview, !preview.isHidden, let hit = pointer.hit else { return }
    let wid = max(0, min(bounds.width - 32, 320))
    let hgt = preview.height(at: wid)
    let top = scroll.frame.minY + hit.centerY - hgt / 2
    preview.place(
      in: .rtl(
        leading: 32, top: top, width: wid, height: hgt, in: bounds.width, rtl: env.isRightToLeft))
  }
  #if os(macOS)
    private static let trackOpts: NSTrackingArea.Options = [
      .mouseMoved, .mouseEnteredAndExited, .activeInActiveApp,
    ]
    private var tracking: NSTrackingArea?
    override func hitTest(_ point: NSPoint) -> NSView? {
      guard let scroll, !isHiddenOrHasHiddenAncestor else { return nil }
      return unsafe scroll.hitTest(convert(point, from: superview))
    }
    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let scroll { track(&tracking, rect: scroll.frame, options: Self.trackOpts) }
    }
    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseMoved(with event: NSEvent) {
      guard let scroll else { return }
      let pos = convert(event.locationInWindow, from: nil)
      pointer.move(to: scroll.frame.contains(pos) ? pos.y - scroll.frame.minY : nil)
    }
    override func mouseExited(with event: NSEvent) { pointer.move(to: nil) }
  #else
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
private final class RailPreview: NativeLayoutView {
  private struct Content: Equatable {
    let text, response: String
    let regular, medium: PlatformFont
  }
  private let (question, answer) = (NativeLabel(lines: 2), NativeLabel(secondary: true, lines: 3))
  private var (content, size) = (nil as Content?, nil as CGSize?)
  override init(frame: CGRect) {
    super.init(frame: frame)
    setInteractionEnabled(false)
    #if os(macOS)
      for label in [question, answer] { label.cell?.truncatesLastVisibleLine = true }
      addPassive([question, answer])
      wantsLayer = true
      configureAccessibility(isElement: false)
      setAccessibleElements([])
    #else
      addSubviews([question, answer])
      accessibilityElementsHidden = true
    #endif
    setLayerShadow(opacity: 0.12, radius: 8, offset: cgSize(0, 2))
  }
  func show(_ text: String, response: String, env: TabCtx) {
    let next = Content(
      text: text.isEmpty ? env.locale.loc("(no text)") : text, response: response,
      regular: env.font(.callout), medium: env.font(.callout, weight: .medium))
    setSurface(
      background: .windowBackground, border: .separator, borderWidth: 1,
      cornerRadius: Theme.Radius.medium, continuous: false)
    guard content != next else { return }
    (content, size, question.font, answer.font) = (next, nil, next.medium, next.regular)
    (answer.isHidden, question.value, answer.value) = (response.isEmpty, next.text, response)
  }
  override func arrange(in rect: CGRect) { _ = height(at: rect.width) }
  func height(at width: CGFloat) -> CGFloat {
    if let size, size.width == width { return size.height }
    let (inset, pad, avail) = (Gap.medium, Gap.small, max(0, width - 2 * Gap.medium))
    var bottom = pad
    for label in [question, answer] where !label.isHidden {
      if label === answer { bottom += Gap.extraSmall }
      label.place(x: inset, y: bottom, width: avail, height: label.height(for: avail))
      bottom = label.frame.maxY
    }
    size = cgSize(width, bottom + pad)
    return bottom + pad
  }
}
private final class RailScrollSync {
  var follow = TurnRailFollow()
  var positioning = false
  var lastOffset: CGFloat = 0
  func noteOffset(_ offset: CGFloat, content: RailContent?, loadOlder: Bool) -> Bool {
    guard lastOffset != offset else { return false }
    lastOffset = offset
    content?.offsetChanged(offset)
    if !positioning, loadOlder, offset < 40 { content?.loadOlder() }
    return true
  }
  func position(
    content: RailContent, view: CGRect, scrolling: Bool, body: (CGSize) -> Void,
    scrollTo: (CGFloat) -> Void
  ) {
    guard !positioning, !view.isEmpty else { return }
    positioning = true
    body(cgSize(view.width, content.documentHeight))
    if let dest = follow.target(
      for: content, offset: view.minY, height: view.height, scrolling: scrolling)
    {
      scrollTo(dest)
    }
    positioning = false
  }
}
final class TurnRailTicks: NativeView {
  struct Key: Hashable {
    let id: String
    let occurrence: Int
  }
  fileprivate(set) var (content, enabled) = (nil as TurnRailContent?, true)
  private var (reduceMotion, drawnRange, lastRTL) = (false, nil as Range<Int>?, false)
  private var (repeats, repIdx) = ([:] as [Int: Key], [:] as [Key: Int])
  fileprivate var buttons: [Key: RailTick] = [:]
  private var spare: [RailTick] = []
  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(iOS)
      (isAccessibilityElement, accessibilityContainerType) = (false, .list)
    #endif
  }
  required init?(coder: NSCoder) { nil }
  func show(_ next: TurnRailContent, enabled: Bool, reduceMotion: Bool = false) {
    let (prev, changed) = (content, content?.turns != next.turns)
    let marks = prev?.markedID != next.markedID || prev?.hoveredID != next.hoveredID
    let reload = changed || self.enabled != enabled || self.reduceMotion != reduceMotion
    guard reload || marks else { return }
    if changed {
      #if os(macOS)
        let old = prev?.turns ?? []
        if next.turns.first?.id != old.first?.id {
          let shift = next.turns.count > old.count ? old.first.flatMap { next.indices[$0.id] } : nil
          firstTickY = shift.map { firstTickY - CGFloat($0) * Rail.pitch } ?? 0
        }
        a11yOrder = []
      #endif
      (repeats, repIdx) = ([:], [:])
      if next.indices.count != next.turns.count {
        var counts: [String: Int] = [:]
        for (idx, turn) in next.turns.enumerated() where next.indices[turn.id] != idx {
          counts[turn.id, default: 0] += 1
          let key = Key(id: turn.id, occurrence: counts[turn.id, default: 0])
          (repeats[idx], repIdx[key]) = (key, idx)
        }
      }
    }
    (content, self.enabled, self.reduceMotion) = (next, enabled, reduceMotion)
    #if os(macOS)
      if reload {
        (drawnRange, needsLayout) = (nil, true)
        return
      }
      for id in Set(
        [prev?.markedID, prev?.hoveredID, next.markedID, next.hoveredID].compactMap(\.self))
      {
        let key = Key(id: id, occurrence: 0)
        if let btn = buttons[key], let turn = btn.turn {
          btn.show(turn, key: key, content: next, enabled: enabled, reduceMotion: reduceMotion)
        }
      }
    #else
      drawnRange = nil
      if changed, !a11y.isEmpty { a11y = a11y.filter { index(of: $0.key) != nil } }
    #endif
  }
  fileprivate func key(at idx: Int, in content: RailContent) -> Key {
    repeats[idx] ?? Key(id: content.turns[idx].id, occurrence: 0)
  }
  func index(of key: Key) -> Int? { key.occurrence == 0 ? content?.indices[key.id] : repIdx[key] }
  func rect(at idx: Int) -> CGRect {
    let (lead, top) = platformValue(
      mac: (CGFloat(0), bounds.minY), ios: (isLayoutRightToLeft ? 0 : Gap.small, Rail.fade))
    return cgRect(lead, top + CGFloat(idx) * Rail.pitch, Rail.tickWidth, Rail.pitch)
  }
  func tile(in viewport: CGRect) {
    guard let content else { return }
    let range = RailContent.visibleRange(
      in: platformValue(mac: viewport, ios: viewport.offsetBy(dx: 0, dy: -Rail.fade)),
      count: content.turns.count, overscan: platformValue(mac: 8, ios: 4))
    let rtl = isLayoutRightToLeft
    guard drawnRange != range || platformValue(mac: false, ios: lastRTL != rtl) else { return }
    (drawnRange, lastRTL) = (range, rtl)
    #if os(macOS)
      let focused = unsafe window?.firstResponder as? RailTick
      let isFocused: (RailTick) -> Bool = { focused === $0 }
    #else
      let isFocused: (RailTick) -> Bool = { $0.isFocused }
    #endif
    let wanted = Set(range.map { key(at: $0, in: content) })
    let maxSpare = platformValue(mac: 16, ios: range.count)
    var free: [RailTick] = []
    func place(_ btn: RailTick, _ idx: Int, _ key: Key) {
      btn.place(in: rect(at: idx))
      let turn = content.turns[idx]
      btn.show(turn, key: key, content: content, enabled: enabled, reduceMotion: reduceMotion)
    }
    for (key, btn) in buttons where !wanted.contains(key) {
      if isFocused(btn), let idx = index(of: key) {
        place(btn, idx, key)
      } else {
        buttons.removeValue(forKey: key)
        btn.retire()
        free.append(btn)
      }
    }
    for idx in range {
      let key = key(at: idx, in: content)
      let btn =
        buttons[key] ?? free.popLast() ?? spare.popLast()
        ?? RailTick(frame: platformValue(mac: rect(at: idx), ios: .zero)).tabWith {
          $0.setPrimaryAction(target: self, action: #selector(press(_:)))
        }
      if buttons[key] == nil {
        if btn.parentView !== self { addSubview(btn) }
        buttons[key] = btn
      }
      place(btn, idx, key)
    }
    for btn in free {
      btn.removeFromSuperview()
      if spare.count < maxSpare { spare.append(btn) }
    }
  }
  @objc private func press(_ sender: RailTick) {
    if let key = sender.key { _ = activate(key) }
  }
  func activate(_ key: Key) -> Bool {
    guard enabled, index(of: key) != nil, let content else { return false }
    content.jump(key.id)
    return true
  }
  #if os(macOS)
    private var firstTickY: CGFloat = 0
    private weak var clip: NSClipView?
    private var (a11yTurns, a11yOrder) = ([:] as [String: MacRailItem], [] as [MacRailItem])
    override var isFlipped: Bool { true }
    func fit(to rect: NSRect) {
      if frame != rect { frame = rect }
      if bounds.origin.y != firstTickY { setBoundsOrigin(cgPoint(0, firstTickY)) }
    }
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      bindClip()
      (drawnRange, needsLayout) = (nil, true)
    }
    override func layout() {
      super.layout()
      bindClip()
      tileClip()
    }
    private func tileClip() {
      if let clip { tile(in: convert(clip.bounds, from: clip).offsetBy(dx: 0, dy: -bounds.minY)) }
    }
    private func bindClip() {
      let next = unsafe window == nil ? nil : enclosingScrollView?.contentView
      guard next !== clip else { return }
      let (center, note) = (NotificationCenter.default, NSView.boundsDidChangeNotification)
      if let clip { center.removeObserver(self, name: note, object: clip) }
      clip = next
      guard let next else { return }
      next.postsBoundsChangedNotifications = true
      center.addObserver(self, selector: #selector(clipChanged(_:)), name: note, object: next)
    }
    @objc private func clipChanged(_ note: Notification) { tileClip() }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }
    override func accessibilityChildren() -> [Any] {
      if !a11yOrder.isEmpty { return a11yOrder }
      var updated: [String: MacRailItem] = [:]
      a11yOrder = (content?.turns ?? []).map { turn in
        let elem = a11yTurns[turn.id] ?? MacRailItem(id: turn.id, owner: self)
        elem.show(turn.text)
        updated[turn.id] = elem
        return elem
      }
      a11yTurns = updated
      return a11yOrder
    }
    fileprivate func moveFocus(from turn: TranscriptTurn, backwards: Bool) -> Bool {
      guard let content, let idx = content.indices[turn.id] else { return false }
      let next = backwards ? idx - 1 : idx + 1
      return content.turns.indices.contains(next) && focus(content.turns[next].id)
    }
    @discardableResult fileprivate func focus(_ id: String) -> Bool {
      guard enabled, let idx = content?.indices[id], let win = unsafe window else { return false }
      scrollToVisible(rect(at: idx))
      tileClip()
      return buttons[Key(id: id, occurrence: 0)].map { win.makeFirstResponder($0) } ?? false
    }
  #else
    private var a11y: [Key: MobileRailItem] = [:]
    override func accessibilityElementCount() -> Int { content?.turns.count ?? 0 }
    override func accessibilityElement(at idx: Int) -> Any? {
      guard let content, content.turns.indices.contains(idx) else { return nil }
      let key = key(at: idx, in: content)
      if let elem = a11y[key] { return elem }
      let elem = MobileRailItem(key: key, doc: self)
      a11y[key] = elem
      return elem
    }
    override func index(ofAccessibilityElement element: Any) -> Int {
      guard let elem = element as? MobileRailItem, elem.doc === self else { return NSNotFound }
      return index(of: elem.key) ?? NSNotFound
    }
  #endif
}
private final class RailTick: NativeButtonBase {
  typealias Key = TurnRailTicks.Key
  private(set) var key: Key?
  private(set) var turn: TranscriptTurn?
  private var (active, hovered) = (false, false)
  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(macOS)
      (title, isBordered, focusRingType) = ("", false, .exterior)
      setAccessibilityElement(true)
      cell?.setAccessibilityElement(false)
    #else
      configureAccessibility(isElement: false)
      mark.setInteractionEnabled(false)
      mark.setSurface(cornerRadius: 1, continuous: false)
      addSubview(mark)
    #endif
  }
  required init?(coder: NSCoder) { nil }
  func retire() { (key, isEnabled) = (nil, false) }
  func show(
    _ turn: TranscriptTurn, key: Key, content: RailContent, enabled: Bool, reduceMotion: Bool
  ) {
    let (act, hov) = (key.id == content.markedID, key.id == content.hoveredID)
    let same = self.key == key
    guard !same || self.turn != turn || active != act || hovered != hov || isEnabled != enabled
    else { return }
    self.key = key
    if self.turn != turn {
      self.turn = turn
      a11y(id: RailContent.identifier(turn.id), label: RailContent.label(turn.text))
    }
    if isEnabled != enabled { isEnabled = enabled }
    let (prevAct, prevHov) = (active, hovered)
    (active, hovered) = (act, hov)
    #if os(macOS)
      if prevAct != act { setAccessibilitySelected(act) }
      if prevHov != hov {
        let wid = hov ? Rail.tickWidth : Rail.restingTickWidth
        if Theme.Motion.isEnabled, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
          NSAnimationContext.runAnimationGroup { ctx in
            (ctx.duration, ctx.timingFunction) = (0.15, CAMediaTimingFunction(name: .easeOut))
            animator().markWidth = wid
          }
        } else {
          markWidth = wid
        }
      }
      if prevAct != act || prevHov != hov { needsDisplay = true }
    #else
      mark.backgroundColor =
        enabled && (act || hov) ? .label : UIColor.secondaryLabel.withAlphaComponent(0.4)
      guard prevHov != hov || !same else { return }
      if same, Theme.Motion.isEnabled, !reduceMotion {
        UIView.animate(
          withDuration: 0.15, delay: 0, options: [.beginFromCurrentState, .curveEaseOut]
        ) { self.placeMark() }
      } else {
        mark.layer.removeAllAnimations()
        placeMark()
      }
    #endif
  }
  #if os(macOS)
    @objc dynamic var markWidth: CGFloat = Rail.restingTickWidth { didSet { needsDisplay = true } }
    override static func defaultAnimation(forKey key: NSAnimatablePropertyKey) -> Any? {
      key == #keyPath(markWidth) ? CABasicAnimation() : super.defaultAnimation(forKey: key)
    }
    override func keyDown(with event: NSEvent) {
      if event.keyCode == 48, event.modifierFlags.isDisjoint(with: [.command, .control, .option]),
        let turn, let doc = unsafe superview as? TurnRailTicks,
        doc.moveFocus(from: turn, backwards: event.modifierFlags.contains(.shift))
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
      let tint: NSColor =
        active || hovered ? .labelColor : .secondaryLabelColor.withAlphaComponent(0.4)
      (isEnabled ? tint : .disabledControlTextColor).setFill()
      let line = Rail.markRect(in: bounds, width: markWidth, rtl: isLayoutRightToLeft)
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
  #else
    private let mark = UIView()
    override func layoutSubviews() {
      super.layoutSubviews()
      placeMark()
    }
    private func placeMark() {
      let wid = hovered ? Rail.tickWidth : Rail.restingTickWidth
      mark.frame = Rail.markRect(in: bounds, width: wid, rtl: isLayoutRightToLeft)
    }
  #endif
}
#if os(macOS)
  typealias TurnRailScroll = TurnRailMacScroll
  final class TurnRailMacScroll: NSScrollView {
    private let (page, ticks) = (TranscriptFlippedView(frame: .zero), TurnRailTicks())
    private let fade = CAGradientLayer.railFade()
    private var content: RailContent?
    private let sync = RailScrollSync()
    private var (live, wheel) = (false, false)
    init() {
      super.init(frame: .zero)
      (borderType, drawsBackground) = (.noBorder, false)
      (hasVerticalScroller, hasHorizontalScroller) = (false, false)
      (automaticallyAdjustsContentInsets, documentView, wantsLayer) = (false, page, true)
      page.addSubview(ticks)
      layer?.mask = fade
      contentView.postsBoundsChangedNotifications = true
      for (sel, name, obj) in [
        (#selector(moved(_:)), NSView.boundsDidChangeNotification, contentView as Any),
        (#selector(startLive(_:)), NSScrollView.willStartLiveScrollNotification, self),
        (#selector(endLive(_:)), NSScrollView.didEndLiveScrollNotification, self),
      ] { NotificationCenter.default.addObserver(self, selector: sel, name: name, object: obj) }
    }
    required init?(coder: NSCoder) { nil }
    func show(_ next: TurnRailContent, enabled: Bool, reduceMotion _: Bool = false) {
      content = next
      ticks.show(next, enabled: enabled)
      positionDoc()
    }
    override func layout() {
      super.layout()
      fade.fitFade(bounds)
      positionDoc()
    }
    private func positionDoc() {
      guard let content else { return }
      sync.position(content: content, view: contentView.bounds, scrolling: live || wheel) { size in
        if page.frame.size != size { page.setFrameSize(size) }
        let lead: CGFloat = isLayoutRightToLeft ? 0 : Gap.small
        let hgt = CGFloat(content.turns.count) * Rail.pitch
        ticks.fit(to: cgRect(lead, Rail.fade, Rail.tickWidth, hgt))
      } scrollTo: { target in
        contentView.scroll(to: cgPoint(0, target))
        reflectScrolledClipView(contentView)
      }
    }
    override func scrollWheel(with event: NSEvent) {
      wheel = true
      super.scrollWheel(with: event)
      wheel = false
    }
    @objc private func startLive(_ note: Notification) { live = true }
    @objc private func endLive(_ note: Notification) { live = false }
    @objc private func moved(_ note: Notification) {
      _ = sync.noteOffset(contentView.bounds.minY, content: content, loadOlder: live || wheel)
    }
  }
  private nonisolated final class MacRailItem: NSAccessibilityElement {
    let id: String
    private weak var owner: TurnRailTicks?
    private var text: String?
    init(id: String, owner: TurnRailTicks) {
      (self.id, self.owner) = (id, owner)
      super.init()
      setAccessibilityRole(.button)
      setAccessibilityIdentifier(RailContent.identifier(id))
    }
    func show(_ text: String) {
      guard self.text != text else { return }
      self.text = text
      setAccessibilityLabel(RailContent.label(text))
    }
    private func ask<Value: Sendable>(
      _ fallback: Value, _ body: @MainActor (TurnRailTicks, String) -> Value
    ) -> Value {
      let (owner, id) = (owner, id)
      return MainActor.assumeIsolated { owner.map { body($0, id) } ?? fallback }
    }
    override func accessibilityParent() -> Any? { owner }
    override func isAccessibilityElement() -> Bool { true }
    override func isAccessibilitySelected() -> Bool { ask(false) { $0.content?.markedID == $1 } }
    override func isAccessibilityEnabled() -> Bool { ask(false) { doc, _ in doc.enabled } }
    override func isAccessibilityFocused() -> Bool {
      ask(false) { doc, id in
        doc.buttons[.init(id: id, occurrence: 0)].map { unsafe doc.window?.firstResponder === $0 }
          ?? false
      }
    }
    override func setAccessibilityFocused(_ focused: Bool) {
      if focused { _ = ask(false) { $0.focus($1) } }
    }
    override func accessibilityPerformPress() -> Bool {
      ask(false) { doc, id in doc.activate(.init(id: id, occurrence: 0)) }
    }
    override func accessibilityFrame() -> NSRect {
      ask(.zero) { doc, id in
        guard let win = unsafe doc.window, let idx = doc.content?.indices[id] else { return .zero }
        return win.convertToScreen(doc.convert(doc.rect(at: idx), to: nil))
      }
    }
  }
#else
  typealias TurnRailScroll = TurnRailMobileScroll
  typealias TurnRailMobileTicks = TurnRailTicks
  final class TurnRailMobileScroll: UIView, UIScrollViewDelegate {
    private let (scroll, ticks) = (UIScrollView(), TurnRailTicks(frame: .zero))
    private let fade = CAGradientLayer.railFade()
    private let sync = RailScrollSync()
    init() {
      super.init(frame: .zero)
      (scroll.contentInsetAdjustmentBehavior, scroll.showsVerticalScrollIndicator) = (.never, false)
      (scroll.showsHorizontalScrollIndicator, scroll.scrollsToTop) = (false, false)
      (scroll.alwaysBounceVertical, scroll.delegate, layer.mask) = (true, self, fade)
      addSubview(scroll)
      scroll.addSubview(ticks)
    }
    required init?(coder: NSCoder) { nil }
    func show(_ next: RailContent, enabled: Bool, reduceMotion: Bool) {
      ticks.show(next, enabled: enabled, reduceMotion: reduceMotion)
      positionDoc()
    }
    override func layoutSubviews() {
      super.layoutSubviews()
      scroll.place(in: bounds)
      fade.fitFade(bounds)
      positionDoc()
    }
    private func positionDoc() {
      guard let content = ticks.content else { return }
      let active = scroll.isTracking || scroll.isDragging || scroll.isDecelerating
      sync.position(content: content, view: scroll.bounds, scrolling: active) { size in
        if ticks.frame.size != size { ticks.frame = CGRect(origin: .zero, size: size) }
        if scroll.contentSize != size { scroll.contentSize = size }
      } scrollTo: {
        scroll.contentOffset = cgPoint(0, $0)
      }
      ticks.tile(in: scroll.bounds)
    }
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
      let live = scrollView.isTracking || scrollView.isDragging
      if sync.noteOffset(scrollView.contentOffset.y, content: ticks.content, loadOlder: live),
        !sync.positioning
      {
        ticks.tile(in: scrollView.bounds)
      }
    }
  }
  private final class MobileRailItem: UIAccessibilityElement {
    typealias Key = TurnRailTicks.Key
    let key: Key
    private(set) weak var doc: TurnRailTicks?
    init(key: Key, doc: TurnRailTicks) {
      (self.key, self.doc) = (key, doc)
      super.init(accessibilityContainer: doc)
      (isAccessibilityElement, accessibilityIdentifier) = (true, RailContent.identifier(key.id))
    }
    override var accessibilityLabel: String? {
      get {
        guard let doc, let idx = doc.index(of: key), let cur = doc.content else { return nil }
        return RailContent.label(cur.turns[idx].text)
      }
      set { super.accessibilityLabel = newValue }
    }
    override var accessibilityTraits: UIAccessibilityTraits {
      get {
        let sel: UIAccessibilityTraits = doc?.content?.markedID == key.id ? .selected : .none
        return UIAccessibilityTraits([.button, sel, doc?.enabled != true ? .notEnabled : .none])
      }
      set { super.accessibilityTraits = newValue }
    }
    override var accessibilityFrameInContainerSpace: CGRect {
      get { doc.flatMap { owner in owner.index(of: key).map { owner.rect(at: $0) } } ?? .null }
      set { super.accessibilityFrameInContainerSpace = newValue }
    }
    override func accessibilityActivate() -> Bool { doc?.activate(key) == true }
    override func accessibilityElementDidBecomeFocused() {
      super.accessibilityElementDidBecomeFocused()
      if let doc, let scroll = doc.superview as? UIScrollView, let idx = doc.index(of: key) {
        scroll.scrollRectToVisible(doc.rect(at: idx), animated: false)
      }
    }
  }
#endif
