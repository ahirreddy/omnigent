import CoreGraphics

#if os(iOS)
  import UIKit
  typealias WindowSizeClass = UIUserInterfaceSizeClass
#else
  nonisolated enum WindowSizeClass { case compact, regular }
#endif

extension LayoutWidth {
  /// Points past the threshold a compact layout must grow before it is regular again: the
  /// compact layout can be a little narrower (a scroll bar, a column's minimum), and without
  /// the slack the class would flip on every layout pass at the threshold.
  nonisolated static let regularSlack: CGFloat = 24

  /// The class of a container `width` points wide, after `previous`.
  nonisolated static func measuring(_ width: CGFloat, compactBelow: CGFloat, previous: Self) -> Self
  {
    let threshold = previous == .compact ? compactBelow + regularSlack : compactBelow
    return width < threshold ? .compact : .regular
  }
}

nonisolated enum ShortWindowLayout {
  /// The horizontal size class to lay out by: compact whenever the window is short.
  static func horizontalClass(
    horizontal: WindowSizeClass?, vertical: WindowSizeClass?
  ) -> WindowSizeClass? {
    vertical == .compact ? .compact : horizontal
  }
}
