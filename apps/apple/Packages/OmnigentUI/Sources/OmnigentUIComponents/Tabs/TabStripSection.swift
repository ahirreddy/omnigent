import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// One pane's tabs (or the window's, when it is not split): the pinned ones, then the others,
/// which scroll once they reach their minimum width.
struct TabStripSection {
  let tabs: [TabItemState]
  let numberedPanes: [TabItemState]
  /// The tab the pane shows.
  let activeID: String?
  /// The pane has focus, so its tab shows as selected rather than merely shown.
  let isFocused: Bool
  let isSplit: Bool
  let isInTitlebar: Bool
  let actions: TabActions
  let drag: TabDrag?
  let dragChanged:
    (TabDrag.Pointer, TabItemState, [TabItemState], (TabItemState) -> CGFloat) -> Void
  let dragEnded: (CGPoint, TabItemState) -> Void
  let moveDroppedTab: (String, String) -> Bool

  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    #if os(macOS)
      MacTabStripSection(section: self, origin: .zero).makeView(in: context)
    #else
      MobileTabStripSection(section: self).makeView(in: context)
    #endif
  }
}

/// Each pane has a fixed pinned rail and a scrolling rail. Labels and status never change their slots.
struct TabStripSectionLayout: Equatable {
  let pinnedCount: Int
  let rightToLeft: Bool
  let dividerWidth: CGFloat

  struct Frames {
    let pinned: CGRect
    let divider: CGRect
    let scrolling: CGRect
  }

  func frames(in bounds: CGRect) -> Frames {
    let gap = Theme.Spacing.extraSmall
    let pinnedWidth = TabMetrics.pinnedGroupWidth(count: pinnedCount)
    let leading = pinnedCount == 0 ? 0 : pinnedWidth + 2 * gap + dividerWidth
    func frame(_ start: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
      CGRect(
        x: rightToLeft ? bounds.maxX - start - width : bounds.minX + start,
        y: bounds.midY - height / 2, width: width, height: height)
    }
    return Frames(
      pinned: frame(0, pinnedWidth, TabMetrics.height),
      divider: frame(pinnedWidth + gap, dividerWidth, TabMetrics.height - 12),
      scrolling: frame(leading, max(0, bounds.width - leading - gap), bounds.height)
    )
  }
}
