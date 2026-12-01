import SwiftUI

/// One pane's tabs (or the window's, when it is not split): the pinned ones, then the others,
/// which scroll once they reach their minimum width.
struct TabStripSection: View {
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

  #if os(iOS)
    @State private var reorderScope = UUID()
  #endif

  var body: some View {
    HStack(spacing: Theme.Spacing.extraSmall) {
      let pinned = tabs.filter(\.isPinned)
      if !pinned.isEmpty {
        Group {
          #if os(macOS)
            nativeGroup(pinned, pinned: true)
          #else
            MobileTabStripGroup(section: self, tabs: pinned, scope: reorderScope, pinned: true)
          #endif
        }
        .frame(width: TabMetrics.pinnedGroupWidth(count: pinned.count), height: TabMetrics.height)
        Divider().frame(height: TabMetrics.height - 12)
      }
      #if os(macOS)
        nativeGroup(unpinned, pinned: false)
          .frame(maxWidth: .infinity)
          .padding(.trailing, Theme.Spacing.extraSmall)
      #else
        MobileTabStripGroup(section: self, tabs: unpinned, scope: reorderScope, pinned: false)
          .frame(maxWidth: .infinity)
          .frame(height: TabMetrics.height)
          .padding(.trailing, Theme.Spacing.extraSmall)
      #endif
    }
  }

  private var unpinned: [TabItemState] { tabs.filter { !$0.isPinned } }

  #if os(macOS)
    private func nativeGroup(_ tabs: [TabItemState], pinned: Bool) -> some View {
      GeometryReader { frame in
        MacTabStripGroup(
          tabs: tabs, activeID: activeID, isFocused: isFocused, isSplit: isSplit,
          isInTitlebar: isInTitlebar, numberedPanes: numberedPanes, actions: actions, drag: drag,
          origin: frame.frame(in: .global).origin, dragChanged: dragChanged, dragEnded: dragEnded,
          pinned: pinned)
      }
    }
  #endif
}
