#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// A small frame-based row or column. Hidden children take no space.
/// Long lists use the platform tables and collections instead.
@MainActor public final class NativeStack: NativeLayoutView {
  /// The direction in which the stack arranges children.
  public enum Axis { case horizontal, vertical }
  /// Child placement across the stack’s minor axis.
  public enum Alignment { case start, center, end, fill }

  private struct Item {
    let view: NativeView
    var share: CGFloat
    var fixed: CGFloat?
  }

  /// The stack’s direction, fixed for its lifetime.
  public let axis: Axis
  /// The gap between adjacent visible items in points.
  public var spacing: CGFloat { didSet { if spacing != oldValue { invalidateMeasurement() } } }
  /// Padding inside the stack’s bounds.
  public var insets: ContentInsets { didSet { if insets != oldValue { invalidateMeasurement() } } }
  /// The position of children on the cross axis.
  public var alignment: Alignment { didSet { if alignment != oldValue { requestLayout() } } }
  private var items: [Item] = []

  /// An optional background, excluded from measurement.
  public var backdrop: NativeView? {
    didSet {
      guard backdrop !== oldValue else { return }
      oldValue?.removeFromSuperview()
      guard let backdrop else { return }
      #if os(macOS)
        addSubview(backdrop, positioned: .below, relativeTo: nil)
      #else
        insertSubview(backdrop, at: 0)
      #endif
      requestLayout()
    }
  }

  /// Create an empty row or column.
  public init(
    _ axis: Axis = .vertical, spacing: CGFloat = 0, insets: ContentInsets = .zero,
    alignment: Alignment? = nil, views: [NativeView] = []
  ) {
    self.axis = axis
    self.alignment = alignment ?? (axis == .vertical ? .fill : .center)
    self.spacing = spacing
    self.insets = insets
    super.init(frame: .zero)
    for view in views { append(view) }
  }

  /// Remaining space is divided between flexible children in proportion to their shares.
  public func append(_ view: NativeView, share: CGFloat = 0, fixed: CGFloat? = nil) {
    items.append(Item(view: view, share: max(0, share), fixed: fixed.map { max(0, $0) }))
    addSubview(view)
    invalidateMeasurement()
  }

  /// Adds a flexible gap without a focusable control.
  public func appendSpace(_ share: CGFloat = 1) {
    let gap = NativeView(frame: .zero)
    #if os(iOS)
      gap.isUserInteractionEnabled = false
    #endif
    append(gap, share: share)
  }

  /// Reorders retained children without interrupting text input or detaching their controllers.
  /// Newly inserted views are measured at their preferred size.
  public func setViews(_ views: [NativeView]) {
    if items.count == views.count, zip(items, views).allSatisfy({ $0.view === $1 }) { return }
    var existing: [ObjectIdentifier: Item] = [:]
    for item in items { existing[ObjectIdentifier(item.view)] = item }
    var seen = Set<ObjectIdentifier>()
    items = views.compactMap { view in
      let identity = ObjectIdentifier(view)
      guard seen.insert(identity).inserted else { return nil }
      if let item = existing.removeValue(forKey: identity) { return item }
      addSubview(view)
      return Item(view: view, share: 0, fixed: nil)
    }
    for item in existing.values { item.view.removeFromSuperview() }
    invalidateMeasurement()
  }

  /// Detach all arranged children while keeping the backdrop.
  public func reset() {
    for item in items { item.view.removeFromSuperview() }
    items.removeAll(keepingCapacity: true)
    invalidateMeasurement()
  }

  /// Detach an arranged child, if present.
  public func remove(_ view: NativeView) {
    guard let index = items.firstIndex(where: { $0.view === view }) else { return }
    items.remove(at: index).view.removeFromSuperview()
    invalidateMeasurement()
  }

  public override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    compute(limit, placing: nil)
  }

  public override func arrange(in rect: CGRect) {
    backdrop?.place(in: rect)
    _ = compute(.init(rect.size), placing: rect)
  }

  private func compute(_ limit: ControlSizeLimit, placing rect: CGRect?) -> CGSize {
    let vertical = axis == .vertical
    let children = items.filter { !$0.view.isHidden }
    let gaps = CGFloat(max(0, children.count - 1)) * spacing
    let width = limit.width.map { max(0, $0 - insets.horizontal) }
    let height = limit.height.map { max(0, $0 - insets.vertical) }
    let available = (vertical ? height : width).flatMap { $0.isFinite ? $0 : nil }
    var lengths = [CGFloat](repeating: 0, count: children.count)
    var breadths = lengths
    var occupied = gaps
    var shares: CGFloat = 0
    var widest: CGFloat = 0
    for (index, item) in children.enumerated() {
      if item.share > 0 && item.fixed == nil && available != nil {
        shares += item.share
        continue
      }
      let measurement = item.view.contentSizeThatFits(width: vertical ? width : item.fixed)
      let length = item.fixed ?? (vertical ? measurement.height : measurement.width)
      let breadth = vertical ? measurement.width : measurement.height
      lengths[index] = length
      breadths[index] = breadth
      widest = max(widest, breadth)
      occupied += length
    }
    if shares > 0, let available {
      let free = max(0, available - occupied)
      for (index, item) in children.enumerated() where item.share > 0 && item.fixed == nil {
        let length = free * item.share / shares
        let measurement = item.view.contentSizeThatFits(
          width: vertical ? width : length, height: vertical ? length : nil)
        let breadth = vertical ? measurement.width : measurement.height
        lengths[index] = length
        breadths[index] = breadth
        widest = max(widest, breadth)
      }
      occupied += free
    }
    if let rect {
      place(children, lengths: lengths, breadths: breadths, rect: rect)
    }
    return CGSize(
      width: (vertical ? widest : occupied) + insets.horizontal,
      height: (vertical ? occupied : widest) + insets.vertical)
  }

  private func place(_ children: [Item], lengths: [CGFloat], breadths: [CGFloat], rect: CGRect) {
    let rtl = isLayoutRightToLeft
    let area = insets.inset(rect, rtl: rtl)
    let vertical = axis == .vertical
    var cursor: CGFloat = 0
    for index in children.indices {
      let span = vertical ? area.width : area.height
      let breadth = alignment == .fill ? span : min(span, breadths[index])
      let offset: CGFloat =
        switch alignment {
        case .fill, .start: 0
        case .center: floor((span - breadth) / 2)
        case .end: span - breadth
        }
      let leading = vertical ? offset : cursor
      let width = vertical ? breadth : lengths[index]
      children[index].view.place(
        in: CGRect(
          x: rtl ? area.maxX - leading - width : area.minX + leading,
          y: area.minY + (vertical ? cursor : offset),
          width: width, height: vertical ? lengths[index] : breadth))
      cursor += lengths[index] + spacing
    }
  }
}
