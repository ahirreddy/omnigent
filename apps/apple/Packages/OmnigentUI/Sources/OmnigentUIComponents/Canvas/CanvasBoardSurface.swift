import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// A board starts fitted. A user pan or zoom keeps a separate viewport for that board.
final class CanvasBoardSurface: NativeLayoutView {
  private struct Viewport {
    let zoom: CGFloat
    let origin: CGPoint
  }

  private let grid = CanvasDotGrid(frame: .zero)
  private let scroll = CanvasScrollView(frame: .zero)
  private let controls = NativeSlot()
  private let create = NativeSlot()
  private let empty = NativeSlot()
  private var state: CanvasViewState?
  private var actions = CanvasActions()
  private var context = NativeViewContext()
  private var geometry = CanvasGeometry(cards: [])
  private var zoom: CGFloat = 1
  private var followsFit = true
  private var previous: CanvasScroll?
  private var viewports: [String: Viewport] = [:]
  private var destination: CGPoint?
  private var refit = false
  private var updating = false
  private var cards: [String: CanvasCardView] = [:]
  private var dragOffset = CGSize.zero
  private(set) var dragging: String?
  private var margin = CGPoint.zero

  override init(frame: CGRect) {
    super.init(frame: frame)
    scroll.board = self
    addSubview(grid)
    addSubview(scroll)
    addSubview(empty)
    addSubview(controls)
    addSubview(create)
    identify("canvas")
  }

  func show(_ state: CanvasViewState, actions: CanvasActions, in context: NativeViewContext) {
    if let current = self.state?.activeBoard, state.activeBoard != current {
      switchBoard(from: current, to: state.activeBoard)
    }
    if self.state?.cards.map(\.id) != state.cards.map(\.id) { refit = true }
    if self.state?.cards != state.cards { geometry = CanvasGeometry(cards: state.cards) }
    let refreshControls =
      self.state == nil
      || (self.actions.resetLayout == nil) != (actions.resetLayout == nil)
      || (self.actions.newSession == nil) != (actions.newSession == nil)
      || self.context.isEnabled != context.isEnabled || self.context.isDark != context.isDark
    self.state = state
    self.actions = actions
    self.context = context
    empty.isHidden = !state.cards.isEmpty
    if !empty.isHidden {
      empty.content = contentLabel(
        state.emptyTitle, font: context.font(.headline),
        color: .secondaryText
      ).named("canvas-empty")
    }
    if refreshControls { setupActions() }
    requestLayout()
  }

  private func switchBoard(from previous: String, to board: String) {
    viewports[previous] = followsFit ? nil : Viewport(zoom: zoom, origin: scroll.visible.origin)
    dragging = nil
    dragOffset = .zero
    let saved = viewports[board]
    followsFit = saved == nil
    refit = followsFit
    if let saved { zoom = saved.zoom }
    destination = saved?.origin ?? .zero
  }

  override func arrange(in rect: CGRect) {
    guard rect.width > 0, rect.height > 0 else { return }
    updating = true
    defer { updating = false }
    grid.place(in: rect)
    scroll.place(in: rect)
    let size = scroll.visible.size
    guard size.width > 0, size.height > 0 else { return }
    let resized = previous?.container != size
    if followsFit && (resized || refit) { zoom = geometry.fitZoom(size) }
    refit = false
    let scaled = CGSize(width: geometry.size.width * zoom, height: geometry.size.height * zoom)
    margin = CGPoint(
      x: max(0, (size.width - scaled.width) / 2), y: max(0, (size.height - scaled.height) / 2))
    // The store clamps positions to this extent. Protect native backing stores from corrupt input.
    let limit =
      (CGFloat(CanvasGeometry.maxCoordinate) * 2 + CanvasGeometry.cardWidth
        + CanvasGeometry.margin * 2) * CanvasGeometry.maxZoom
    scroll.resize(
      CGSize(
        width: min(limit, max(size.width, scaled.width)),
        height: min(limit, max(size.height, scaled.height))))
    if let destination {
      scroll.go(to: destination)
      self.destination = nil
    } else if !followsFit, resized, let previous {
      scroll.go(to: CanvasGeometry.recentered(previous.offset, from: previous.container, to: size))
    }
    previous = report
    updateVisible(refresh: true)
    layoutControls(in: rect)
  }

  private var report: CanvasScroll {
    let visible = scroll.visible
    return CanvasScroll(
      offset: visible.origin, content: scroll.canvas.frame.size,
      container: visible.size, visible: visible)
  }

  func didScroll() {
    guard !updating, let previous, previous.container == scroll.visible.size else { return }
    let current = report
    guard current != previous else { return }
    if CanvasGeometry.isUserScroll(from: previous, to: current) { followsFit = false }
    self.previous = current
    updateVisible()
  }

  private func updateVisible(refresh: Bool = false) {
    guard let state else { return }
    let visible = scroll.visible.offsetBy(dx: -margin.x, dy: -margin.y)
    grid.draw(
      geometry, zoom: zoom, offset: CGPoint(x: -visible.minX, y: -visible.minY),
      empty: state.cards.isEmpty)
    var displayed = Set<String>()
    for card in state.cards
    where dragging == card.id || geometry.isVisible(card, zoom: zoom, in: visible) {
      displayed.insert(card.id)
      let view: CanvasCardView
      if let current = cards[card.id] {
        if !refresh { continue }
        view = current
      } else {
        view = CanvasCardView(frame: .zero)
        view.board = self
        scroll.canvas.addSubview(view)
        cards[card.id] = view
      }
      view.show(card, selected: card.id == state.quickViewID, in: context)
      position(view, card: card)
    }
    if displayed.count < cards.count {
      for id in cards.keys where !displayed.contains(id) {
        cards.removeValue(forKey: id)?.removeFromSuperview()
      }
    }
  }

  private func position(_ view: CanvasCardView, card: CanvasCard) {
    let delta = card.id == dragging ? dragOffset : .zero
    let base = geometry.offset(of: card)
    let frame = CGRect(
      x: margin.x + (base.width + delta.width) * zoom,
      y: margin.y + (base.height + delta.height) * zoom,
      width: CanvasGeometry.cardWidth * zoom, height: CanvasGeometry.cardHeight * zoom)
    view.position(at: frame, zoom: zoom)
  }

  func select(_ id: String) {
    guard context.isEnabled else { return }
    if let quickView = actions.quickView { quickView(id) } else { actions.open?(id) }
  }

  func openLink(_ url: URL) { context.openURL(url) }

  func drag(_ card: CanvasCard, delta: CGSize, ended: Bool) {
    guard context.isEnabled, let view = cards[card.id] else { return }
    let movement = CGSize(width: delta.width / zoom, height: delta.height / zoom)
    if ended {
      cancelDrag()
      actions.move?(
        card.id, CanvasGeometry.moved(card.left, by: movement.width),
        CanvasGeometry.moved(card.top, by: movement.height))
    } else {
      dragging = card.id
      dragOffset = CanvasGeometry.snappedOffset(left: card.left, top: card.top, by: movement)
      position(view, card: card)
      setZPosition(1, on: view)
    }
  }

  func cancelDrag() {
    if let dragging, let view = cards[dragging], let card = view.card {
      self.dragging = nil
      dragOffset = .zero
      position(view, card: card)
      setZPosition(0, on: view)
    }
  }

  private func setZPosition(_ value: CGFloat, on view: NativeView) {
    #if os(macOS)
      view.layer?.zPosition = value
    #else
      view.layer.zPosition = value
    #endif
  }

  func magnify(by factor: CGFloat) {
    guard factor.isFinite, factor > 0 else { return }
    followsFit = false
    let next = CanvasGeometry.clamp(zoom * factor)
    destination = CanvasGeometry.scrolled(scroll.visible, from: zoom, to: next)
    zoom = next
    requestLayout()
  }

  private func fit() {
    followsFit = true
    refit = true
    destination = .zero
    requestLayout()
  }

}

extension CanvasBoardSurface {
  private func layoutControls(in rect: CGRect) {
    let rtl = context.isRightToLeft
    let area = ContentInsets(Theme.Spacing.medium).inset(rect, rtl: rtl)
    let size = controls.contentSizeThatFits(width: area.width, height: area.height)
    controls.place(
      in: CGRect(
        x: rtl ? area.maxX - size.width : area.minX, y: area.maxY - size.height,
        width: size.width, height: size.height))
    let corner = ContentInsets(Theme.Spacing.large).inset(rect, rtl: rtl)
    if !create.isHidden {
      create.place(
        in: CGRect(
          x: rtl ? corner.minX : corner.maxX - 40,
          y: corner.maxY - 40, width: 40, height: 40))
    }
    if !empty.isHidden {
      let label = empty.contentSizeThatFits(width: area.width)
      empty.place(
        in: CGRect(
          x: area.midX - label.width / 2, y: area.midY - label.height / 2,
          width: label.width, height: label.height))
    }
  }

  private func setupActions() {
    let stack = NativeStack(spacing: Theme.Spacing.extraSmall)
    func add(_ title: String, symbol: String, action: @escaping @MainActor () -> Void) {
      let button = ContentAction(title, symbol: symbol, iconOnly: true, in: context, action: action)
      button.identify("canvas-\(title.lowercased().replacingOccurrences(of: " ", with: "-"))")
      #if os(macOS)
        button.isBordered = true
        button.bezelStyle = .regularSquare
        stack.append(SizedContent(button, width: 30, height: 28))
      #else
        button.configuration?.background.backgroundColor = .secondarySystemBackground
        stack.append(SizedContent(button, width: 40, height: 40))
      #endif
    }
    add("Zoom in", symbol: "plus.magnifyingglass") { [weak self] in
      self?.magnify(by: CanvasGeometry.zoomStep)
    }
    add("Zoom out", symbol: "minus.magnifyingglass") { [weak self] in
      self?.magnify(by: 1 / CanvasGeometry.zoomStep)
    }
    add("Fit view", symbol: "arrow.up.left.and.arrow.down.right") { [weak self] in self?.fit() }
    if actions.resetLayout != nil {
      add("Reset layout", symbol: "arrow.counterclockwise") { [weak self] in
        self?.fit()
        self?.actions.resetLayout?()
      }
    }
    controls.content = stack
    create.isHidden = actions.newSession == nil
    if !create.isHidden {
      let button = ContentAction(
        "New session", symbol: "plus", iconOnly: true, in: context
      ) { [weak self] in
        self?.actions.newSession?()
      }
      button.identify("canvas-new-session")
      #if os(macOS)
        button.isBordered = true
        button.bezelStyle = .circular
        button.bezelColor = context.controlAccent
        button.controlSize = .large
      #else
        button.configuration?.cornerStyle = .capsule
        button.configuration?.background.backgroundColor = context.controlAccent
        button.configuration?.baseForegroundColor = .white
      #endif
      create.content = button
    }
  }
}

/// Scroll in screen coordinates. Scale individual visible cards, including when the full
/// board is too large to allocate a single layer or backing image for it.
final class CanvasScrollView: NativeScrollView {
  weak var board: CanvasBoardSurface?
  let canvas = CanvasDocument(frame: .zero)
  #if os(iOS)
    private weak var moving: CanvasCardView?
    private let drag = UIPanGestureRecognizer()
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(macOS)
      drawsBackground = false
      hasHorizontalScroller = true
      hasVerticalScroller = true
      autohidesScrollers = true
      scrollerStyle = .overlay
      documentView = canvas
      canvas.scroll = self
    #else
      contentInsetAdjustmentBehavior = .never
      delegate = self
      addSubview(canvas)
      let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched))
      addGestureRecognizer(pinch)
      drag.maximumNumberOfTouches = 1
      drag.addTarget(self, action: #selector(dragged))
      drag.delegate = self
      addGestureRecognizer(drag)
      panGestureRecognizer.require(toFail: drag)
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  var visible: CGRect {
    #if os(macOS)
      contentView.bounds
    #else
      bounds
    #endif
  }

  func resize(_ size: CGSize) {
    canvas.place(in: CGRect(origin: .zero, size: size))
    #if os(iOS)
      if contentSize != size { contentSize = size }
    #endif
  }

  func go(to point: CGPoint) {
    let horizontal = min(max(0, canvas.frame.width - visible.width), max(0, point.x))
    let vertical = min(max(0, canvas.frame.height - visible.height), max(0, point.y))
    let next = CGPoint(x: horizontal, y: vertical)
    guard next != visible.origin else { return }
    #if os(macOS)
      contentView.scroll(to: next)
      reflectScrolledClipView(contentView)
    #else
      contentOffset = next
    #endif
  }

  #if os(macOS)
    override func reflectScrolledClipView(_ clipView: NSClipView) {
      super.reflectScrolledClipView(clipView)
      board?.didScroll()
    }

    override func magnify(with event: NSEvent) {
      if event.magnification != 0 { board?.magnify(by: 1 + event.magnification) }
    }
  #else
    @objc private func pinched(_ recognizer: UIPinchGestureRecognizer) {
      guard recognizer.state == .changed else { return }
      board?.magnify(by: recognizer.scale)
      recognizer.scale = 1
    }

    @objc private func dragged(_ recognizer: UIPanGestureRecognizer) {
      if recognizer.state == .failed || recognizer.state == .cancelled {
        moving = nil
        board?.cancelDrag()
        return
      }
      guard let card = moving?.card else { return }
      let delta = recognizer.translation(in: self)
      let done = recognizer.state == .ended
      board?.drag(card, delta: CGSize(width: delta.x, height: delta.y), ended: done)
      if done { moving = nil }
    }
  #endif
}

#if os(iOS)
  extension CanvasScrollView: UIScrollViewDelegate, UIGestureRecognizerDelegate {
    func scrollViewDidScroll(_ scrollView: UIScrollView) { board?.didScroll() }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch)
      -> Bool
    {
      guard gestureRecognizer === drag else { return true }
      var view = touch.view
      while let current = view {
        if current is UIControl { return false }
        if let card = current as? CanvasCardView {
          moving = card
          return true
        }
        view = current.superview
      }
      return false
    }
  }
#endif

final class CanvasDocument: NativeView {
  #if os(macOS)
    weak var scroll: CanvasScrollView?
    private var start: CGPoint?
    private var origin = CGPoint.zero

    override var isFlipped: Bool { true }

    override func mouseDown(with event: NSEvent) {
      start = event.locationInWindow
      origin = scroll?.visible.origin ?? .zero
    }

    override func mouseDragged(with event: NSEvent) {
      guard let start else { return }
      let point = event.locationInWindow
      let delta = CGPoint(x: point.x - start.x, y: start.y - point.y)
      guard hypot(delta.x, delta.y) >= 3 else { return }
      scroll?.go(to: CGPoint(x: origin.x - delta.x, y: origin.y - delta.y))
    }

    override func mouseUp(with event: NSEvent) { start = nil }
  #endif
}

/// Only paint dots intersecting the viewport. The lattice follows the board's snap grid.
final class CanvasDotGrid: NativeView {
  private let dots = CAShapeLayer()
  private var drawn: Grid?

  private struct Grid: Equatable {
    let columns: Int
    let rows: Int
    let zoom: CGFloat

    var path: CGPath {
      let distance = CanvasGeometry.gridStep * zoom
      let result = CGMutablePath()
      for column in 0..<columns {
        for row in 0..<rows {
          result.addEllipse(
            in: CGRect(
              x: CGFloat(column) * distance - zoom,
              y: CGFloat(row) * distance - zoom, width: 2 * zoom, height: 2 * zoom))
        }
      }
      return result
    }
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(macOS)
      wantsLayer = true
      layer?.addSublayer(dots)
      layer?.masksToBounds = true
    #else
      isUserInteractionEnabled = false
      layer.addSublayer(dots)
      clipsToBounds = true
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func draw(_ geometry: CanvasGeometry, zoom: CGFloat, offset: CGPoint, empty: Bool) {
    guard !empty, let lattice = CanvasGeometry.dotLattice(in: geometry.size) else {
      drawn = nil
      dots.path = nil
      return
    }
    let step = CanvasGeometry.gridStep
    let distance = step * zoom
    let left =
      ((geometry.origin.x / step).rounded(.up) * step - geometry.origin.x) * zoom + offset.x
    let top = ((geometry.origin.y / step).rounded(.up) * step - geometry.origin.y) * zoom + offset.y
    func indices(_ first: CGFloat, extent: CGFloat, count: Int) -> Range<Int> {
      let lower = max(0, Int((-first / distance).rounded(.down)))
      let upper = min(count, Int(((extent - first) / distance).rounded(.up)) + 1)
      return lower..<max(lower, upper)
    }
    let rows = indices(top, extent: bounds.height, count: lattice.rows)
    let columns = indices(left, extent: bounds.width, count: lattice.columns)
    let grid = Grid(columns: columns.count, rows: rows.count, zoom: zoom)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    let start = CGPoint(
      x: left + CGFloat(columns.lowerBound) * distance,
      y: top + CGFloat(rows.lowerBound) * distance)
    dots.frame = CGRect(origin: start, size: bounds.size)
    dots.fillColor = NativeColor.secondaryText.withAlphaComponent(0.3).cgColor
    if drawn != grid {
      drawn = grid
      dots.path = grid.path
    }
    CATransaction.commit()
  }

  #if os(macOS)
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  #endif
}
