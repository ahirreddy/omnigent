import CoreGraphics
import Foundation
import OmnigentPlatform
import QuartzCore

#if os(macOS)
  import AppKit
  class WorkspaceDividerGripBase: NativeLayoutView {
    override func arrange(in rect: CGRect) {}
  }
#else
  import UIKit
  typealias WorkspaceDividerGripBase = UIControl
#endif

final class WorkspaceDividerLayer: PassthroughLayoutView {
  fileprivate var model: WorkspaceDividerLayout?
  private var source: WorkspaceDividerLayout?
  private var color = NativeColor.separator
  fileprivate var grips: [[Int]: WorkspaceDividerGrip] = [:]
  fileprivate var drag: (([Int], Double) -> Void)?
  fileprivate var commit: (([Int], Double) -> Void)?
  fileprivate var cancel: (() -> Void)?
  fileprivate weak var trackingGrip: WorkspaceDividerGrip?

  override init(frame: CGRect) {
    super.init(frame: frame)
    attachmentDidChange = { [weak self] attached in if !attached { self?.cancel?() } }
  }

  func show(
    _ controls: WorkspacePaneDividers?, in context: NativeViewContext, cancel: @escaping () -> Void
  ) {
    let sourceChanged = source != nil && source != controls?.source
    source = controls?.source
    if sourceChanged {
      for grip in grips.values { grip.cancelActiveDrag() }
      self.cancel?()
    }
    self.cancel = cancel
    isHidden = controls == nil
    guard let controls else {
      model = nil
      for grip in grips.values { grip.removeFromSuperview() }
      grips.removeAll()
      return
    }
    drag = controls.drag
    commit = controls.commit
    let nextColor = ThemeColor.border.resolve(in: context)
    let nextLayout = sourceChanged ? controls.source : controls.layout
    guard model != nextLayout || color != nextColor else { return }
    model = nextLayout
    color = nextColor
    placeGrips()
  }

  override func arrange(in rect: CGRect) { placeGrips() }

  private func placeGrips() {
    guard let model else { return }
    let placements = model.grips(in: bounds)
    let paths = Set(placements.map(\.divider.path))
    for path in grips.keys where !paths.contains(path) {
      grips.removeValue(forKey: path)?.removeFromSuperview()
    }
    for placement in placements {
      let path = placement.divider.path
      let grip = grips[path] ?? WorkspaceDividerGrip(frame: .zero)
      if grips[path] == nil {
        grips[path] = grip
        addSubview(grip)
      }
      grip.show(placement, color: color)
    }
    setAccessibleElements(placements.compactMap { $0.isLocked ? nil : grips[$0.divider.path] })
  }
}

final class WorkspaceDividerGrip: WorkspaceDividerGripBase {
  private let line = CALayer()
  fileprivate var placement: WorkspaceDividerGeometry?
  fileprivate var divider: PaneDivider? { placement?.divider }
  private var color = NativeColor.separator
  fileprivate var gesture: WorkspaceDividerDrag?
  fileprivate var owner: WorkspaceDividerLayer? { contentParent as? WorkspaceDividerLayer }

  override init(frame: CGRect) {
    super.init(frame: frame)
    addOverlayLayer(line)
    configureGripPlatform()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  fileprivate func show(_ next: WorkspaceDividerGeometry, color: NativeColor) {
    let colorChanged = self.color != color || placement == nil
    if colorChanged { self.color = color }
    let layoutChanged = placement != next
    guard colorChanged || layoutChanged else { return }
    let previous = placement
    placement = next
    if layoutChanged { place(in: next.frame) }
    let thickness = TabSplitMetrics.divider
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    if colorChanged { line.backgroundColor = color.cgColor }
    if layoutChanged {
      line.frame =
        next.divider.axis == .columns
        ? CGRect(x: bounds.midX - thickness / 2, y: 0, width: thickness, height: bounds.height)
        : CGRect(x: 0, y: bounds.midY - thickness / 2, width: bounds.width, height: thickness)
    }
    CATransaction.commit()
    guard layoutChanged else { return }
    applyGripAccessibility(previous: previous, next: next)
  }

  fileprivate func cancelActiveDrag() {
    gesture = nil
    if owner?.trackingGrip === self { owner?.trackingGrip = nil }
  }

  @discardableResult
  fileprivate func adjust(_ direction: AdjustmentStep) -> Bool {
    guard let placement, !placement.isLocked, let commit = owner?.commit else { return false }
    commit(placement.divider.path, placement.adjusted(direction))
    return true
  }
}

final class WorkspacePaneOverlay: PassthroughLayoutView {
  struct Presentation {
    let dividers: WorkspacePaneDividers?
    let classic: TabSplitState?
    let fraction: Double
    let isTiled: Bool
    let drop: PaneLayout<String>?
    let actions: TabActions
  }

  private let dividers = WorkspaceDividerLayer(frame: .zero)
  private let highlight = WorkspaceDropHighlight(frame: .zero)
  private let observation = NativeObservation()
  private var markers: [TabPane: NativeView] = [:]
  fileprivate var classic: TabSplitState?
  private var hinge: CGRect?
  private var fraction = 0.5
  private var isTiled = false
  fileprivate var drop: PaneLayout<String>?
  fileprivate var actions: TabActions?
  fileprivate var focus: (@MainActor (CGPoint) -> Void)?
  fileprivate var context = NativeViewContext()
  fileprivate var platformFocusControl: AnyObject?
  fileprivate var fallbackTracker: TabDragTracker?

  private enum DropTarget: Equatable {
    case pane(TabPane)
    case tile(CGRect)
  }

  override var hitTestDelegateView: NativeView? { dividers.isHidden ? nil : dividers }

  private var classicLayout: TabSplitLayout {
    TabSplitLayout(width: bounds.width, fraction: classic == nil ? 0.5 : fraction, hinge: hinge)
  }

  fileprivate var activeTracker: TabDragTracker? {
    context.isTabContentHidden ? nil : (context.tabDragTracker ?? fallbackTracker)
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(dividers)
    addSubview(highlight)
    highlight.isHidden = true
  }

  func show(
    _ presentation: Presentation, in context: NativeViewContext,
    focus: @escaping @MainActor (CGPoint) -> Void, cancel: @escaping () -> Void
  ) {
    self.context = context
    classic = presentation.classic
    fraction = presentation.fraction
    isTiled = presentation.isTiled
    drop = presentation.drop
    actions = presentation.actions
    self.focus = focus
    dividers.show(presentation.dividers, in: context, cancel: cancel)
    hinge =
      if case .classic(_, let hingeRect) = presentation.dividers?.layout { hingeRect } else { nil }
    syncFocusTracking(enabled: !context.isTabContentHidden && (classic != nil || isTiled))
    updateMarkers()
    observation.observe { [weak self] in self?.updateDropPreview() }
  }

  override func arrange(in rect: CGRect) {
    dividers.place(in: rect)
    (platformFocusControl as? NativeView)?.place(in: rect)
    updateMarkers()
    updateDropPreview()
  }

  private func updateMarkers() {
    guard let focused = classic?.focused else {
      for marker in markers.values { marker.removeFromSuperview() }
      markers.removeAll()
      return
    }
    let frames = classicLayout
    for pane in TabPane.allCases {
      let marker = markers[pane] ?? NativeView(frame: .zero)
      if markers[pane] == nil {
        marker.setInteractionEnabled(false)
        addSubview(marker)
        markers[pane] = marker
      }
      let description: String.LocalizationValue =
        focused == pane ? "\(pane.label) pane, focused" : "\(pane.label) pane"
      marker.configureAccessibility(
        id: "tab-pane-\(pane.rawValue)",
        label: String(localized: description, locale: context.locale),
        role: .group, isElement: true)
      marker.place(in: frames.frame(of: pane, in: bounds))
    }
  }

  private func updateDropPreview() {
    let target: DropTarget? =
      if let tracker = activeTracker, tracker.draggedID != nil {
        if let tile = tracker.tileTarget {
          .tile(tile.highlight)
        } else if !isTiled, let pane = tracker.target {
          .pane(pane)
        } else {
          nil
        }
      } else { nil }
    let revealing = highlight.isHidden && target != nil
    guard let target else {
      highlight.isHidden = true
      return
    }
    let accent = ThemeColor.focus.resolve(in: context)
    highlight.isHidden = false
    switch target {
    case .tile(let rect):
      highlight.place(in: rect)
      highlight.show(tile: true, pane: nil, accent: accent, in: context)
    case .pane(let pane):
      let inset = Theme.Spacing.small
      highlight.place(in: classicLayout.frame(of: pane, in: bounds).insetBy(dx: inset, dy: inset))
      highlight.show(tile: false, pane: pane, accent: accent, in: context)
      if revealing, !context.accessibilityReduceMotion && Theme.Motion.isEnabled {
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = 0.16
        highlight.addLayerAnimation(fade, forKey: "tabDrop")
      }
    }
  }
}

private final class WorkspaceDropHighlight: NativeLayoutView {
  private let badgeBackdrop = ThemeBackdrop(.glass(), in: .init(), radius: 15)
  private let badgeIcon = NativeIcon(symbol: "rectangle.split.2x1", pointSize: 13)
  private let badgeLabel = NativeLabel(lines: 1)
  private let badgeRow = NativeStack(
    .horizontal, spacing: Theme.Spacing.small,
    insets: .init(horizontal: Theme.Spacing.medium, vertical: Theme.Spacing.small),
    alignment: .center)

  override init(frame: CGRect) {
    super.init(frame: frame)
    setInteractionEnabled(false)
    badgeRow.backdrop = badgeBackdrop
    badgeRow.append(badgeIcon)
    badgeRow.append(badgeLabel)
    badgeRow.configureAccessibility(role: .staticText, isElement: true)
    badgeRow.setAccessibleElements([])
    addSubview(badgeRow)
  }

  func show(tile: Bool, pane: TabPane?, accent: NativeColor, in context: NativeViewContext) {
    setSurface(
      background: accent.withAlphaComponent(tile ? 0.18 : 0.12),
      border: tile ? nil : accent.withAlphaComponent(0.6), borderWidth: tile ? 0 : 2,
      cornerRadius: Theme.Radius.medium)
    if let pane {
      let text = String(localized: "\(pane.label) Pane", locale: context.locale)
      badgeLabel.font = context.font(.callout, weight: .medium)
      badgeLabel.value = text
      badgeRow.isHidden = false
      badgeRow.configureAccessibility(id: "tab-drop-\(pane.rawValue)", label: text)
      badgeBackdrop.configure(.glass(), in: context, radius: 15)
    } else {
      badgeRow.isHidden = true
    }
    requestLayout()
  }

  override func arrange(in rect: CGRect) {
    guard !badgeRow.isHidden else { return }
    let ideal = badgeRow.preferredSize(in: .init(width: rect.width, height: rect.height))
    let width = min(rect.width, ideal.width)
    let height = min(rect.height, ideal.height)
    badgeRow.place(
      x: rect.midX - width / 2, y: rect.midY - height / 2, width: width, height: height)
  }
}

#if os(macOS)
  extension WorkspaceDividerGrip {
    var isDraggingColumn: Bool { gesture != nil && divider?.axis == .columns }
    override var acceptsFirstResponder: Bool { true }
    fileprivate func configureGripPlatform() {}

    fileprivate func applyGripAccessibility(
      previous: WorkspaceDividerGeometry?, next: WorkspaceDividerGeometry
    ) {
      if previous?.frame.size != next.frame.size || previous?.divider.axis != next.divider.axis {
        noteFocusRingMaskChanged()
      }
      if previous == nil {
        setAccessibilityElement(true)
        setAccessibilityRole(.splitter)
      }
      if previous?.divider.axis != next.divider.axis {
        setAccessibilityOrientation(next.divider.axis == .columns ? .vertical : .horizontal)
        unsafe window?.invalidateCursorRects(for: self)
      }
      if previous?.identifier != next.identifier {
        setAccessibilityIdentifier(next.identifier)
        setAccessibilityLabel(next.label)
      }
      if previous?.divider.ratio != next.divider.ratio || previous?.isClassic != next.isClassic {
        setAccessibilityValue(next.value)
      }
    }

    override var focusRingMaskBounds: NSRect {
      let vertical = divider?.axis == .columns
      let width = min(bounds.width, vertical ? 3 : 36)
      let height = min(bounds.height, vertical ? 36 : 3)
      return NSRect(
        x: bounds.midX - width / 2, y: bounds.midY - height / 2, width: width, height: height)
    }

    override func drawFocusRingMask() {
      NSBezierPath(roundedRect: focusRingMaskBounds, xRadius: 1.5, yRadius: 1.5).fill()
    }

    override func resetCursorRects() {
      super.resetCursorRects()
      addCursorRect(bounds, cursor: divider?.axis == .columns ? .resizeLeftRight : .resizeUpDown)
    }

    override func mouseDown(with event: NSEvent) {
      if let window = unsafe window { window.makeFirstResponder(self) }
      gesture = owner.map { WorkspaceDividerDrag(start: $0.convert(event.locationInWindow, from: nil)) }
    }

    override func mouseDragged(with event: NSEvent) {
      guard let placement, let point = owner?.convert(event.locationInWindow, from: nil),
        let ratio = gesture?.move(to: point, in: placement)
      else { return }
      owner?.drag?(placement.divider.path, ratio)
    }

    override func mouseUp(with event: NSEvent) {
      defer { gesture = nil }
      guard let placement, let point = owner?.convert(event.locationInWindow, from: nil),
        let ratio = gesture?.finish(at: point, in: placement)
      else { return }
      owner?.commit?(placement.divider.path, ratio)
    }

    override func keyDown(with event: NSEvent) {
      let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
      if event.keyCode == 48, modifiers.subtracting(.shift).isEmpty, let divider {
        if owner?.focusNeighbor(of: divider.path, backwards: modifiers.contains(.shift)) == true {
          return
        }
        if let window = unsafe window {
          if modifiers.contains(.shift) {
            window.selectKeyView(preceding: self)
          } else {
            window.selectKeyView(following: self)
          }
          return
        }
      }
      if modifiers.isEmpty, let divider {
        switch (divider.axis, event.keyCode) {
        case (.columns, 123), (.rows, 126):
          _ = adjust(.decrement)
          return
        case (.columns, 124), (.rows, 125):
          _ = adjust(.increment)
          return
        default: break
        }
      }
      super.keyDown(with: event)
    }

    override func accessibilityPerformIncrement() -> Bool { adjust(.increment) }
    override func accessibilityPerformDecrement() -> Bool { adjust(.decrement) }
  }

  extension WorkspaceDividerLayer {
    fileprivate func focusNeighbor(of path: [Int], backwards: Bool) -> Bool {
      guard let model else { return false }
      let paths = model.grips(in: bounds).map(\.divider.path)
      guard let index = paths.firstIndex(of: path) else { return false }
      let neighbor = index + (backwards ? -1 : 1)
      guard paths.indices.contains(neighbor), let grip = grips[paths[neighbor]],
        let window = unsafe window
      else { return false }
      return window.makeFirstResponder(grip)
    }
  }

  extension WorkspacePaneOverlay {
    func observeInteractions(on parent: NativeView) {}

    fileprivate func syncFocusTracking(enabled: Bool) {
      if enabled {
        let monitor = (platformFocusControl as? PaneClickMonitor) ?? PaneClickMonitor(frame: bounds)
        if platformFocusControl == nil {
          addSubview(monitor)
          platformFocusControl = monitor
        }
        monitor.onClick = focus
      } else {
        (platformFocusControl as? PaneClickMonitor)?.removeFromSuperview()
        platformFocusControl = nil
      }
    }
  }
#else
  extension WorkspaceDividerGrip {
    fileprivate func configureGripPlatform() { accessibilityTraits = .adjustable }

    fileprivate func applyGripAccessibility(
      previous _: WorkspaceDividerGeometry?, next: WorkspaceDividerGeometry
    ) {
      isAccessibilityElement = !next.isLocked
      isUserInteractionEnabled = !next.isLocked
      accessibilityIdentifier = next.isLocked ? nil : next.identifier
      accessibilityLabel = next.label
      accessibilityValue = next.value
      if next.isLocked { cancelDrag() }
    }

    func begin(at point: CGPoint) -> Bool {
      guard placement?.isLocked == false, let owner, owner.trackingGrip == nil else { return false }
      gesture = .init(start: point)
      owner.trackingGrip = self
      return true
    }

    func move(to point: CGPoint) {
      guard let placement, let ratio = gesture?.move(to: point, in: placement) else { return }
      owner?.drag?(placement.divider.path, ratio)
    }

    func end(at point: CGPoint) {
      let ratio = placement.flatMap { gesture?.finish(at: point, in: $0) }
      cancelActiveDrag()
      if let placement, let ratio { owner?.commit?(placement.divider.path, ratio) }
    }

    func cancelDrag() {
      let previewed = gesture?.lastRatio != nil
      cancelActiveDrag()
      if previewed { owner?.cancel?() }
    }

    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
      begin(at: touch.location(in: owner))
    }
    override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
      move(to: touch.location(in: owner))
      return gesture != nil
    }
    override func endTracking(_ touch: UITouch?, with event: UIEvent?) {
      if let touch { end(at: touch.location(in: owner)) } else { cancelDrag() }
    }
    override func cancelTracking(with event: UIEvent?) { cancelDrag() }
    override func accessibilityIncrement() { adjust(.increment) }
    override func accessibilityDecrement() { adjust(.decrement) }
  }

  extension WorkspacePaneOverlay: UIDropInteractionDelegate {
    func observeInteractions(on parent: NativeView) {
      let tap = PaneTapRecognizer()
      tap.addTarget(self, action: #selector(tapped))
      platformFocusControl = tap
      fallbackTracker = TabDragTracker()
      parent.addGestureRecognizer(tap)
      parent.addInteraction(UIDropInteraction(delegate: self))
    }

    @objc private func tapped() {
      guard let tap = platformFocusControl as? PaneTapRecognizer, tap.state == .ended else {
        return
      }
      focus?(tap.location(in: self))
    }

    fileprivate func syncFocusTracking(enabled: Bool) {
      if let tap = platformFocusControl as? PaneTapRecognizer, tap.isEnabled != enabled {
        tap.isEnabled = enabled
      }
      if context.tabDragTracker == nil, let fallbackTracker {
        fallbackTracker.tileLayout = drop
        fallbackTracker.contentFrame = tabCoordinates
        fallbackTracker.isSplit = classic != nil
      }
    }

    private func source(_ session: any UIDropSession) -> String? {
      session.items.count == 1 ? (session.items.first?.localObject as? TabReorderDrag)?.tab : nil
    }

    func dropInteraction(_ interaction: UIDropInteraction, canHandle session: any UIDropSession)
      -> Bool
    {
      !context.isTabContentHidden && actions?.showInPane != nil && source(session) != nil
    }

    func dropInteraction(
      _ interaction: UIDropInteraction, sessionDidUpdate session: any UIDropSession
    ) -> UIDropProposal {
      guard let key = source(session) else { return UIDropProposal(operation: .forbidden) }
      let pane = TabPane.allCases.first { classic?.activeID($0) == key }
      activeTracker?.update(
        id: key, pane: pane, location: convert(session.location(in: self), to: nil))
      return UIDropProposal(
        operation: drop != nil && activeTracker?.tileTarget == nil ? .forbidden : .move)
    }

    func dropInteraction(
      _ interaction: UIDropInteraction, sessionDidExit session: any UIDropSession
    ) { activeTracker?.end() }
    func dropInteraction(_ interaction: UIDropInteraction, sessionDidEnd session: any UIDropSession)
    { activeTracker?.end() }

    func dropInteraction(_ interaction: UIDropInteraction, performDrop session: any UIDropSession) {
      defer { activeTracker?.end() }
      guard let key = source(session), let actions, let show = actions.showInPane else { return }
      let point = session.location(in: self)
      if let drop {
        _ = TabTileDrop.find(in: drop, size: bounds.size, at: point)?.perform(key, actions: actions)
      } else {
        show(key, point.x < bounds.midX ? .leading : .trailing)
      }
    }
  }
#endif
