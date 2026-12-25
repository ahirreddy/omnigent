#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Frame-based horizontal or vertical stack layout container.
@MainActor public final class NativeStack: NativeLayoutView {
  /// Direction along which the stack arranges its children.
  public enum Axis { case horizontal, vertical }
  /// Child placement along the stack's cross axis.
  public enum Alignment { case start, center, end, fill }
  private struct Item {
    let view: NativeView
    var share: CGFloat
    var fixed: CGFloat?
    var hugs: Bool = false
  }
  /// Primary stack direction, fixed for the stack's lifetime.
  public let axis: Axis
  /// Gap between adjacent visible items in points.
  public var spacing: CGFloat { didSet { if spacing != oldValue { invalidateMeasurement() } } }
  /// Padding inside the stack's bounds.
  public var insets: ContentInsets { didSet { if insets != oldValue { invalidateMeasurement() } } }
  /// Position of children along the cross axis.
  public var alignment: Alignment { didSet { if alignment != oldValue { requestLayout() } } }
  private var items: [Item] = []
  /// Optional background view excluded from measurement.
  public var backdrop: NativeView? {
    didSet {
      guard backdrop !== oldValue else { return }
      oldValue?.removeFromSuperview()
      guard let backdrop else { return }
      insertAtBack(backdrop)
      requestLayout()
    }
  }
  /// Creates a stack with the given axis, spacing, insets, alignment, and initial views.
  public init(
    _ axis: Axis = .vertical, spacing: CGFloat = 0, insets: ContentInsets = .zero,
    alignment: Alignment? = nil, views: [NativeView] = []
  ) {
    (self.axis, self.alignment, self.spacing, self.insets) = (
      axis, alignment ?? (axis == .vertical ? .fill : .center), spacing, insets
    )
    super.init(frame: .zero)
    for view in views { append(view) }
  }
  /// Appends `view` with optional flexible share weight, fixed primary-axis length, or hugging cap.
  public func append(
    _ view: NativeView, share: CGFloat = 0, fixed: CGFloat? = nil, hugs: Bool = false
  ) {
    items.append(Item(view: view, share: max(0, share), fixed: fixed.map { max(0, $0) }, hugs: hugs))
    addSubview(view)
    invalidateMeasurement()
  }
  /// Appends a non-interactive flexible spacer.
  public func appendSpace(_ share: CGFloat = 1) {
    let gap = NativeView(frame: .zero)
    gap.setInteractionEnabled(false)
    append(gap, share: share)
  }
  /// Reorders and replaces arranged children in place without detaching retained views.
  public func setViews(_ views: [NativeView]) {
    if items.count == views.count, zip(items, views).allSatisfy({ $0.view === $1 }) { return }
    var existing = Dictionary(uniqueKeysWithValues: items.map { (ObjectIdentifier($0.view), $0) })
    var seen = Set<ObjectIdentifier>()
    items = views.compactMap { view in
      let id = ObjectIdentifier(view)
      guard seen.insert(id).inserted else { return nil }
      if let item = existing.removeValue(forKey: id) { return item }
      addSubview(view)
      return Item(view: view, share: 0, fixed: nil)
    }
    for item in existing.values { item.view.removeFromSuperview() }
    invalidateMeasurement()
  }
  /// Detaches all arranged children while keeping ``backdrop``.
  public func reset() {
    for item in items { item.view.removeFromSuperview() }
    items.removeAll(keepingCapacity: true)
    invalidateMeasurement()
  }
  /// Detaches an arranged child view if present.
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
    let width = limit.width.map { max(0, $0 - insets.horizontal) }
    let height = limit.height.map { max(0, $0 - insets.vertical) }
    let available = (vertical ? height : width).flatMap { $0.isFinite ? $0 : nil }
    var (lengths, breadths) = ([CGFloat](repeating: 0, count: children.count), [CGFloat](repeating: 0, count: children.count))
    var (occupied, shares, widest) = (CGFloat(max(0, children.count - 1)) * spacing, CGFloat(0), CGFloat(0))
    for (index, item) in children.enumerated() {
      if item.share > 0 && item.fixed == nil && available != nil {
        shares += item.share
        continue
      }
      let measured = item.view.contentSizeThatFits(width: vertical ? width : item.fixed)
      let length = item.fixed ?? (vertical ? measured.height : measured.width)
      let breadth = vertical ? measured.width : measured.height
      (lengths[index], breadths[index], widest, occupied) = (length, breadth, max(widest, breadth), occupied + length)
    }
    if shares > 0, let available {
      let free = max(0, available - occupied)
      for (index, item) in children.enumerated() where item.share > 0 && item.fixed == nil {
        let budget = free * item.share / shares
        let length: CGFloat =
          if item.hugs {
            min(
              budget,
              vertical
                ? item.view.contentSizeThatFits(width: width, height: nil).height
                : item.view.contentSizeThatFits(width: nil, height: height).width)
          } else {
            budget
          }
        let measured = item.view.contentSizeThatFits(
          width: vertical ? width : length, height: vertical ? length : nil)
        let breadth = vertical ? measured.width : measured.height
        (lengths[index], breadths[index], widest, occupied) = (length, breadth, max(widest, breadth), occupied + length)
      }
    }
    if let rect { place(children, lengths: lengths, breadths: breadths, rect: rect) }
    return CGSize(
      width: (vertical ? widest : occupied) + insets.horizontal,
      height: (vertical ? occupied : widest) + insets.vertical)
  }
  private func place(_ children: [Item], lengths: [CGFloat], breadths: [CGFloat], rect: CGRect) {
    let (rtl, vertical) = (isLayoutRightToLeft, axis == .vertical)
    let area = insets.inset(rect, rtl: rtl)
    let span = vertical ? area.width : area.height
    var cursor: CGFloat = 0
    for index in children.indices {
      let breadth = alignment == .fill ? span : min(span, breadths[index])
      let offset: CGFloat =
        switch alignment {
        case .fill, .start: 0
        case .center: floor((span - breadth) / 2)
        case .end: span - breadth
        }
      let (leading, width) = (vertical ? offset : cursor, vertical ? breadth : lengths[index])
      children[index].view.place(
        in: CGRect(
          x: rtl ? area.maxX - leading - width : area.minX + leading,
          y: area.minY + (vertical ? cursor : offset),
          width: width, height: vertical ? lengths[index] : breadth))
      cursor += lengths[index] + spacing
    }
  }
}
