#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Wrapping horizontal flow container that keeps whole controls intact across lines.
@MainActor
public final class NativeWrapRow: NativeLayoutView {
  /// Horizontal gap between adjacent controls in a line.
  public var spacing: CGFloat = 6 {
    didSet { if spacing != oldValue { invalidateMeasurement() } }
  }
  /// Vertical gap between wrapped lines; defaults to ``spacing``.
  public var lineSpacing: CGFloat? {
    didSet { if lineSpacing != oldValue { invalidateMeasurement() } }
  }
  /// Aligns each line to the trailing edge instead of the leading edge.
  public var alignsTrailing = false {
    didSet { if alignsTrailing != oldValue { requestLayout() } }
  }
  /// Padding inside the container's bounds.
  public var insets: ContentInsets = .zero {
    didSet { if insets != oldValue { invalidateMeasurement() } }
  }
  /// Retained child views in visual reading order.
  public private(set) var views: [NativeView] = []

  public override init(frame: CGRect) {
    super.init(frame: frame)
  }

  /// Creates a wrap row with optional initial views and spacing.
  public convenience init(
    spacing: CGFloat = 6, alignsTrailing: Bool = false, insets: ContentInsets = .zero,
    views: [NativeView] = []
  ) {
    self.init(frame: .zero)
    self.spacing = spacing
    self.alignsTrailing = alignsTrailing
    self.insets = insets
    if !views.isEmpty { setViews(views) }
  }

  /// Replaces the visible children while keeping retained controls attached in place.
  public func setViews(_ next: [NativeView]) {
    if views.count == next.count, zip(views, next).allSatisfy({ $0 === $1 }) { return }
    for old in views where !next.contains(where: { $0 === old }) {
      old.removeFromSuperview()
    }
    views = next
    for child in next { display(child, when: true) }
    invalidateMeasurement()
  }

  /// Natural width needed to lay out all visible children on a single line.
  public var preferredWidth: CGFloat {
    let visible = views.filter { !$0.isHidden }
    let itemsWidth = visible.reduce(CGFloat(0)) { $0 + itemSize($1).width }
    let gaps = CGFloat(max(0, visible.count - 1)) * spacing
    return itemsWidth + gaps + insets.horizontal
  }

  /// Required height when wrapping children into `width` points.
  public func height(for width: CGFloat) -> CGFloat {
    layoutPass(in: CGRect(x: 0, y: 0, width: width, height: 0), placing: false).height
  }

  public override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? preferredWidth
    return layoutPass(in: CGRect(x: 0, y: 0, width: width, height: 0), placing: false)
  }

  public override func arrange(in rect: CGRect) {
    _ = layoutPass(in: rect, placing: true)
  }

  private func itemSize(_ child: NativeView) -> CGSize {
    let measured = child.contentSizeThatFits()
    #if os(macOS)
      let minimum: CGFloat = child is NSButton ? 22 : 0
    #else
      let minimum: CGFloat = child is UIControl ? 38 : 0
    #endif
    return CGSize(
      width: max(minimum, ceil(measured.width)), height: max(minimum, ceil(measured.height)))
  }

  private func layoutPass(in rect: CGRect, placing: Bool) -> CGSize {
    let rtl = isLayoutRightToLeft
    let area = insets.inset(rect, rtl: rtl)
    let available = area.width
    guard available > 0 else { return CGSize(width: insets.horizontal, height: insets.vertical) }
    let verticalGap = lineSpacing ?? spacing
    var top: CGFloat = 0
    var row: [(NativeView, CGSize)] = []
    var rowHeight: CGFloat = 0
    var occupied: CGFloat = 0
    var widestRow: CGFloat = 0

    func finishRow() {
      widestRow = max(widestRow, occupied)
      if placing {
        var leading = alignsTrailing ? available - occupied : 0
        for (child, size) in row {
          let originX = rtl ? area.maxX - leading - size.width : area.minX + leading
          child.place(
            x: originX, y: area.minY + top + floor((rowHeight - size.height) / 2),
            width: size.width, height: size.height)
          leading += size.width + spacing
        }
      }
      top += rowHeight + verticalGap
      rowHeight = 0
      occupied = 0
      row.removeAll(keepingCapacity: true)
    }

    for child in views where !child.isHidden {
      var size = itemSize(child)
      size.width = min(available, size.width)
      if !row.isEmpty && occupied + spacing + size.width > available { finishRow() }
      occupied += (row.isEmpty ? 0 : spacing) + size.width
      rowHeight = max(rowHeight, size.height)
      row.append((child, size))
    }
    if !row.isEmpty { finishRow() }
    let contentHeight = max(0, top - verticalGap)
    return CGSize(
      width: widestRow + insets.horizontal, height: contentHeight + insets.vertical)
  }
}
