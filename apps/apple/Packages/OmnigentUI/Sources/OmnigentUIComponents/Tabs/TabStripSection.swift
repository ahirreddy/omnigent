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
    #if os(macOS)
      GeometryReader { frame in
        MacTabStripSection(section: self, origin: frame.frame(in: .global).origin)
      }
    #else
      HStack(spacing: Theme.Spacing.extraSmall) {
        let pinned = tabs.filter(\.isPinned)
        if !pinned.isEmpty {
          MobileTabStripGroup(section: self, tabs: pinned, scope: reorderScope, pinned: true)
            .frame(
              width: TabMetrics.pinnedGroupWidth(count: pinned.count), height: TabMetrics.height)
          Divider().frame(height: TabMetrics.height - 12)
        }
        MobileTabStripGroup(
          section: self, tabs: tabs.filter { !$0.isPinned }, scope: reorderScope, pinned: false
        )
        .frame(maxWidth: .infinity)
        .frame(height: TabMetrics.height)
        .padding(.trailing, Theme.Spacing.extraSmall)
      }
    #endif
  }
}
