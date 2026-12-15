import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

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
