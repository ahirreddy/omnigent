import CoreGraphics
import Foundation
import OmnigentPlatform
import QuartzCore

#if os(macOS)
  import AppKit
  class WorkspaceDividerGripBase: NativeLayoutView { override func arrange(in rect: CGRect) {} }
#else
  import UIKit
  typealias WorkspaceDividerGripBase = UIControl
#endif
final class WorkspaceDividerLayer: NativeLayoutView {
  fileprivate var (model, source): (WorkspaceDividerLayout?, WorkspaceDividerLayout?) = (nil, nil)
  private var color = NativeColor.separator
  fileprivate var grips: [[Int]: WorkspaceDividerGrip] = [:]
  fileprivate var drag: (([Int], Double) -> Void)?
  fileprivate var commit: (([Int], Double) -> Void)?
  fileprivate var cancel: (() -> Void)?
  fileprivate weak var trackingGrip: WorkspaceDividerGrip?
  override init(frame: CGRect) {
    super.init(frame: frame)
    hitTestBehavior = .passThroughBackground
    attachmentDidChange = { [weak self] attached in if !attached { self?.cancel?() } }
  }
  func show(_ ctrls: WorkspacePaneDividers?, in ctx: TabCtx, cancel: @escaping () -> Void) {
    let changed = source != nil && source != ctrls?.source
    source = ctrls?.source
    if changed {
      for grip in grips.values { grip.cancelActiveDrag() }
      self.cancel?()
    }
    (self.cancel, isHidden) = (cancel, ctrls == nil)
    guard let ctrls else {
      model = nil
      tabPrune(in: &grips, keep: [])
      return
    }
    (drag, commit) = (ctrls.drag, ctrls.commit)
    let nextColor = ctx.tint(.border)
    let nextLay = changed ? ctrls.source : ctrls.layout
    guard model != nextLay || color != nextColor else { return }
    (model, color) = (nextLay, nextColor)
    placeGrips()
  }
  override func arrange(in rect: CGRect) { placeGrips() }
  private func placeGrips() {
    guard let model else { return }
    let list = model.grips(in: bounds)
    tabPrune(in: &grips, keep: Set(list.map(\.divider.path)))
    for item in list {
      tabSync(in: &grips, item.divider.path) { WorkspaceDividerGrip() }.show(item, color: color)
    }
    setAccessibleElements(list.compactMap { $0.isLocked ? nil : grips[$0.divider.path] })
  }
}
final class WorkspaceDividerGrip: WorkspaceDividerGripBase {
  private let line = CALayer()
  fileprivate var placement: WorkspaceDividerGeometry?
  fileprivate var gesture: WorkspaceDividerDrag?
  fileprivate var divider: PaneDivider? { placement?.divider }
  private var color = NativeColor.separator
  fileprivate var owner: WorkspaceDividerLayer? { contentParent as? WorkspaceDividerLayer }
  override init(frame: CGRect) {
    super.init(frame: frame)
    addSublayer(line)
    #if os(iOS)
      accessibilityTraits = .adjustable
    #endif
  }
  @available(*, unavailable) required init?(coder: NSCoder) { nil }
  fileprivate func show(_ next: WorkspaceDividerGeometry, color: NativeColor) {
    let (colChg, layChg) = (self.color != color || placement == nil, placement != next)
    guard colChg || layChg else { return }
    let prev = placement
    (self.color, placement) = (color, next)
    if layChg { place(in: next.frame) }
    let wid = TabSplitMetrics.divider
    withoutLayerAnimations {
      if colChg { line.backgroundColor = color.cgColor }
      if layChg {
        line.frame =
          next.divider.axis == .columns
          ? CGRect(x: bounds.midX - wid / 2, y: 0, width: wid, height: bounds.height)
          : CGRect(x: 0, y: bounds.midY - wid / 2, width: bounds.width, height: wid)
      }
    }
    if layChg { applyGripA11y(prev, next) }
  }
  fileprivate func moveDrag(to point: CGPoint) {
    if let placement, let ratio = gesture?.move(to: point, in: placement) {
      owner?.drag?(placement.divider.path, ratio)
    }
  }
  fileprivate func endDrag(at point: CGPoint) {
    let ratio = placement.flatMap { gesture?.finish(at: point, in: $0) }
    cancelActiveDrag()
    if let placement, let ratio { owner?.commit?(placement.divider.path, ratio) }
  }
  fileprivate func cancelActiveDrag() {
    gesture = nil
    if owner?.trackingGrip === self { owner?.trackingGrip = nil }
  }
  @discardableResult fileprivate func adjust(_ dir: AdjustmentStep) -> Bool {
    guard let placement, !placement.isLocked, let commit = owner?.commit else { return false }
    commit(placement.divider.path, placement.adjusted(dir))
    return true
  }
}
final class WorkspacePaneOverlay: NativeLayoutView {
  struct Presentation {
    let (dividers, classic): (WorkspacePaneDividers?, TabSplitState?)
    let (fraction, isTiled): (Double, Bool)
    let (drop, actions): (PaneLayout<String>?, TabActions)
  }
  private let (dividers, highlight) = (WorkspaceDividerLayer(), WorkspaceDropHighlight())
  private let obs = NativeObservation()
  private var markers: [TabPane: NativeLayoutView] = [:]
  fileprivate var classic: TabSplitState?
  fileprivate var (drop, actions): (PaneLayout<String>?, TabActions?) = (nil, nil)
  private var (hinge, fraction, isTiled): (CGRect?, Double, Bool) = (nil, 0.5, false)
  fileprivate var (focus, ctx): ((@MainActor (CGPoint) -> Void)?, TabCtx) = (nil, .init())
  fileprivate var (focusControl, fallbackTracker): (AnyObject?, TabDragTracker?) = (nil, nil)
  private var classicLayout: TabSplitLayout {
    TabSplitLayout(width: bounds.width, fraction: classic == nil ? 0.5 : fraction, hinge: hinge)
  }
  fileprivate var activeTracker: TabDragTracker? {
    ctx.isTabContentHidden ? nil : (ctx.tabDragTracker ?? fallbackTracker)
  }
  override init(frame: CGRect) {
    super.init(frame: frame)
    hitTestBehavior = .passThroughBackground
    addSubviews([dividers, highlight])
    highlight.isHidden = true
  }
  func show(
    _ pres: Presentation, in ctx: TabCtx, focus: @escaping @MainActor (CGPoint) -> Void,
    cancel: @escaping () -> Void
  ) {
    (self.ctx, classic, fraction, isTiled) = (ctx, pres.classic, pres.fraction, pres.isTiled)
    (drop, actions, self.focus) = (pres.drop, pres.actions, focus)
    dividers.show(pres.dividers, in: ctx, cancel: cancel)
    hinge = if case .classic(_, let rect) = pres.dividers?.layout { rect } else { nil }
    syncFocusTracking(!ctx.isTabContentHidden && (classic != nil || isTiled))
    updateMarkers()
    obs.observe { [weak self] in self?.updateDropPreview() }
  }
  override func arrange(in rect: CGRect) {
    dividers.place(in: rect)
    (focusControl as? NativeView)?.place(in: rect)
    updateMarkers()
    updateDropPreview()
  }
  private func updateMarkers() {
    guard let focused = classic?.focused else {
      tabPrune(in: &markers, keep: [])
      return
    }
    let frames = classicLayout
    for pane in TabPane.allCases {
      let mark = tabSync(in: &markers, pane) {
        NativeLayoutView().tabWith { $0.hitTestBehavior = .ignoreAll }
      }
      let lbl = ctx.locale.loc(
        focused == pane ? "\(pane.label) pane, focused" : "\(pane.label) pane")
      mark.configureAccessibility(
        id: "tab-pane-\(pane.rawValue)", label: lbl, role: .group, isElement: true)
      mark.place(in: frames.frame(of: pane, in: bounds))
    }
  }
  private func updateDropPreview() {
    guard let trk = activeTracker, trk.draggedID != nil else {
      highlight.isHidden = true
      return
    }
    let (revealing, accent) = (highlight.isHidden, ctx.tint(.focus))
    if let tile = trk.tileTarget {
      highlight.isHidden = false
      highlight.place(in: tile.highlight)
      highlight.show(tile: true, pane: nil, accent: accent, in: ctx)
    } else if !isTiled, let pane = trk.target {
      highlight.isHidden = false
      let pad = Space.small
      highlight.place(in: classicLayout.frame(of: pane, in: bounds).insetBy(dx: pad, dy: pad))
      highlight.show(tile: false, pane: pane, accent: accent, in: ctx)
      if revealing, !ctx.accessibilityReduceMotion && Theme.Motion.isEnabled {
        let fade = CABasicAnimation(keyPath: "opacity")
        (fade.fromValue, fade.toValue, fade.duration) = (0, 1, 0.16)
        highlight.backingLayer?.add(fade, forKey: "tabDrop")
      }
    } else {
      highlight.isHidden = true
    }
  }
}
private final class WorkspaceDropHighlight: NativeLayoutView {
  private let backdrop = ThemeBackdrop(.glass(), in: .init(), radius: 15)
  private let icon = NativeIcon(symbol: "rectangle.split.2x1", pointSize: 13)
  private let label = NativeLabel(lines: 1)
  private let row = NativeStack(
    .horizontal, spacing: Space.small,
    insets: .init(horizontal: Space.medium, vertical: Space.small), alignment: .center)
  override init(frame: CGRect) {
    super.init(frame: frame)
    (hitTestBehavior, row.backdrop) = (.ignoreAll, backdrop)
    row.setViews([icon, label])
    row.configureAccessibility(role: .staticText, isElement: true)
    row.setAccessibleElements([])
    addSubview(row)
  }
  func show(tile: Bool, pane: TabPane?, accent: NativeColor, in ctx: TabCtx) {
    setSurface(
      background: accent.withAlphaComponent(tile ? 0.18 : 0.12),
      border: tile ? nil : accent.withAlphaComponent(0.6), borderWidth: tile ? 0 : 2,
      cornerRadius: Theme.Radius.medium)
    if let pane {
      let text = ctx.locale.loc("\(pane.label) Pane")
      (label.font, label.value, row.isHidden) = (ctx.font(.callout, weight: .medium), text, false)
      row.configureAccessibility(id: "tab-drop-\(pane.rawValue)", label: text)
      backdrop.configure(.glass(), in: ctx, radius: 15)
    } else {
      row.isHidden = true
    }
    requestLayout()
  }
  override func arrange(in rect: CGRect) {
    guard !row.isHidden else { return }
    let fit = row.preferredSize(in: .init(rect.size))
    let (wid, hgt) = (min(rect.width, fit.width), min(rect.height, fit.height))
    row.place(x: rect.midX - wid / 2, y: rect.midY - hgt / 2, width: wid, height: hgt)
  }
}
#if os(macOS)
  extension WorkspaceDividerGrip {
    var isDraggingColumn: Bool { gesture != nil && divider?.axis == .columns }
    override var acceptsFirstResponder: Bool { true }
    fileprivate func applyGripA11y(
      _ prev: WorkspaceDividerGeometry?, _ next: WorkspaceDividerGeometry
    ) {
      if prev?.frame.size != next.frame.size || prev?.divider.axis != next.divider.axis {
        noteFocusRingMaskChanged()
      }
      if prev == nil {
        setAccessibilityElement(true)
        setAccessibilityRole(.splitter)
      }
      if prev?.divider.axis != next.divider.axis {
        setAccessibilityOrientation(next.divider.axis == .columns ? .vertical : .horizontal)
        unsafe window?.invalidateCursorRects(for: self)
      }
      if prev?.identifier != next.identifier {
        setAccessibilityIdentifier(next.identifier)
        setAccessibilityLabel(next.label)
      }
      if prev?.divider.ratio != next.divider.ratio || prev?.isClassic != next.isClassic {
        setAccessibilityValue(next.value)
      }
    }
    override var focusRingMaskBounds: NSRect {
      let vert = divider?.axis == .columns
      let (wid, hgt) = (min(bounds.width, vert ? 3 : 36), min(bounds.height, vert ? 36 : 3))
      return NSRect(x: bounds.midX - wid / 2, y: bounds.midY - hgt / 2, width: wid, height: hgt)
    }
    override func drawFocusRingMask() {
      NSBezierPath(roundedRect: focusRingMaskBounds, xRadius: 1.5, yRadius: 1.5).fill()
    }
    override func resetCursorRects() {
      super.resetCursorRects()
      addCursorRect(bounds, cursor: divider?.axis == .columns ? .resizeLeftRight : .resizeUpDown)
    }
    override func mouseDown(with event: NSEvent) {
      if let win = unsafe window { win.makeFirstResponder(self) }
      gesture = owner.map {
        WorkspaceDividerDrag(start: $0.convert(event.locationInWindow, from: nil))
      }
    }
    override func mouseDragged(with event: NSEvent) {
      if let pos = owner?.convert(event.locationInWindow, from: nil) { moveDrag(to: pos) }
    }
    override func mouseUp(with event: NSEvent) {
      if let pos = owner?.convert(event.locationInWindow, from: nil) {
        endDrag(at: pos)
      } else {
        gesture = nil
      }
    }
    override func keyDown(with event: NSEvent) {
      let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
      if event.keyCode == 48, mods.subtracting(.shift).isEmpty, let div = divider {
        if owner?.focusNeighbor(of: div.path, back: mods.contains(.shift)) == true { return }
        if let win = unsafe window {
          if mods.contains(.shift) {
            win.selectKeyView(preceding: self)
          } else {
            win.selectKeyView(following: self)
          }
          return
        }
      }
      if mods.isEmpty, let div = divider {
        let step: AdjustmentStep? =
          switch (div.axis, event.keyCode) {
          case (.columns, 123), (.rows, 126): .decrement
          case (.columns, 124), (.rows, 125): .increment
          default: nil
          }
        if let step {
          _ = adjust(step)
          return
        }
      }
      super.keyDown(with: event)
    }
    override func accessibilityPerformIncrement() -> Bool { adjust(.increment) }
    override func accessibilityPerformDecrement() -> Bool { adjust(.decrement) }
  }
  extension WorkspaceDividerLayer {
    fileprivate func focusNeighbor(of path: [Int], back: Bool) -> Bool {
      guard let model else { return false }
      let paths = model.grips(in: bounds).map(\.divider.path)
      guard let idx = paths.firstIndex(of: path), paths.indices.contains(idx + (back ? -1 : 1)),
        let grip = grips[paths[idx + (back ? -1 : 1)]], let win = unsafe window
      else { return false }
      return win.makeFirstResponder(grip)
    }
  }
  extension WorkspacePaneOverlay {
    func observeInteractions(on parent: NativeView) {}
    fileprivate func syncFocusTracking(_ enabled: Bool) {
      if enabled {
        let mon =
          (focusControl as? PaneClickMonitor)
          ?? PaneClickMonitor(frame: bounds).tabWith { addSubview($0) }
        focusControl = mon
        mon.onClick = focus
      } else {
        (focusControl as? PaneClickMonitor)?.removeFromSuperview()
        focusControl = nil
      }
    }
  }
#else
  extension WorkspaceDividerGrip {
    fileprivate func applyGripA11y(_: WorkspaceDividerGeometry?, _ next: WorkspaceDividerGeometry) {
      let active = !next.isLocked
      (isAccessibilityElement, isUserInteractionEnabled) = (active, active)
      accessibilityIdentifier = active ? next.identifier : nil
      (accessibilityLabel, accessibilityValue) = (next.label, next.value)
      if next.isLocked { cancelDrag() }
    }
    private func cancelDrag() {
      let previewed = gesture?.lastRatio != nil
      cancelActiveDrag()
      if previewed { owner?.cancel?() }
    }
    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
      guard placement?.isLocked == false, let owner, owner.trackingGrip == nil else { return false }
      (gesture, owner.trackingGrip) = (.init(start: touch.location(in: owner)), self)
      return true
    }
    override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
      moveDrag(to: touch.location(in: owner))
      return gesture != nil
    }
    override func endTracking(_ touch: UITouch?, with event: UIEvent?) {
      if let touch { endDrag(at: touch.location(in: owner)) } else { cancelDrag() }
    }
    override func cancelTracking(with event: UIEvent?) { cancelDrag() }
    override func accessibilityIncrement() { adjust(.increment) }
    override func accessibilityDecrement() { adjust(.decrement) }
  }
  extension WorkspacePaneOverlay: UIDropInteractionDelegate {
    func observeInteractions(on parent: NativeView) {
      let tap = PaneTapRecognizer()
      tap.addTarget(self, action: #selector(tapped))
      (focusControl, fallbackTracker) = (tap, TabDragTracker())
      parent.addGestureRecognizer(tap)
      parent.addInteraction(UIDropInteraction(delegate: self))
    }
    @objc private func tapped() {
      if let tap = focusControl as? PaneTapRecognizer, tap.state == .ended {
        focus?(tap.location(in: self))
      }
    }
    fileprivate func syncFocusTracking(_ enabled: Bool) {
      if let tap = focusControl as? PaneTapRecognizer, tap.isEnabled != enabled {
        tap.isEnabled = enabled
      }
      if ctx.tabDragTracker == nil, let trk = fallbackTracker {
        (trk.tileLayout, trk.contentFrame, trk.isSplit) = (drop, tabCoordinates, classic != nil)
      }
    }
    private func source(_ ses: any UIDropSession) -> String? {
      ses.items.count == 1 ? (ses.items.first?.localObject as? TabReorderDrag)?.tab : nil
    }
    func dropInteraction(_ inter: UIDropInteraction, canHandle ses: any UIDropSession) -> Bool {
      !ctx.isTabContentHidden && actions?.showInPane != nil && source(ses) != nil
    }
    func dropInteraction(_ inter: UIDropInteraction, sessionDidUpdate ses: any UIDropSession)
      -> UIDropProposal
    {
      guard let key = source(ses) else { return UIDropProposal(operation: .forbidden) }
      let pane = TabPane.allCases.first { classic?.activeID($0) == key }
      activeTracker?.update(id: key, pane: pane, location: convert(ses.location(in: self), to: nil))
      return UIDropProposal(
        operation: drop != nil && activeTracker?.tileTarget == nil ? .forbidden : .move)
    }
    func dropInteraction(_ inter: UIDropInteraction, sessionDidExit ses: any UIDropSession) {
      activeTracker?.end()
    }
    func dropInteraction(_ inter: UIDropInteraction, sessionDidEnd ses: any UIDropSession) {
      activeTracker?.end()
    }
    func dropInteraction(_ inter: UIDropInteraction, performDrop ses: any UIDropSession) {
      defer { activeTracker?.end() }
      guard let key = source(ses), let actions, let show = actions.showInPane else { return }
      let pos = ses.location(in: self)
      if let drop {
        _ = TabTileDrop.find(in: drop, size: bounds.size, at: pos)?.perform(key, actions: actions)
      } else {
        show(key, pos.x < bounds.midX ? .leading : .trailing)
      }
    }
  }
#endif
