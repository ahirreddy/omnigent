public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// The window's tab strip: pinned tabs (icon only) on the left, then the other tabs, which
/// shrink to fit and scroll once they reach their minimum width, then New Tab and the tab
/// overview menu.
///
/// In the titlebar (``AppShell`` puts it in the window's toolbar row) it has no bar of its own;
/// its empty space drags the window and a double-click there zooms it, like the titlebar. As a
/// bar of its own it sits above the content.
///
/// A split window's strip has a section per pane, sized like the panes below it, so each tab
/// sits over the pane that shows it.
///
/// On the Mac, drag a tab sideways to reorder it, and onto the other section or the other pane
/// to move it there. In a window that is not split, either edge of the content shows it in that
/// pane and the middle of the content moves it to a new window.
public struct TabStrip {
  let state: TabsState
  let actions: TabActions
  let isInTitlebar: Bool
  let includesControls: Bool

  /// Creates the strip.
  /// - Parameters:
  ///   - state: The window's tabs.
  ///   - actions: What the tabs do.
  ///   - isInTitlebar: The strip sits in the titlebar row rather than in a bar of its own.
  ///   - includesControls: New Tab and the overview menu follow the tabs; `false` when the host
  ///     shows ``TabStripControls`` elsewhere (the titlebar puts them by its trailing items).
  public init(
    state: TabsState, actions: TabActions, isInTitlebar: Bool = false, includesControls: Bool = true
  ) {
    self.state = state
    self.actions = actions
    self.isInTitlebar = isInTitlebar
    self.includesControls = includesControls
  }

  /// Creates the pinned and scrolling tab sections.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let view = TabStripSurface()
    view.show(self, in: context)
    return view
  }

  /// Applies the latest selection and status to the existing tab buttons.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? TabStripSurface)?.show(self, in: context)
  }

  /// Widths for `count` unpinned tabs in `available` points: equal shares between the minimum
  /// and maximum width, except that once they shrink the selected tab keeps room for its title
  /// (the titlebar shows no other). Tabs that do not fit at the minimum scroll.
  /// - Parameters:
  ///   - available: The strip's width for unpinned tabs.
  ///   - count: Unpinned tabs.
  ///   - includesSelected: The selected tab is among them.
  ///   - compact: Phone title tabs share the width equally and keep their commands in More.
  /// - Returns: The selected tab's width and every other tab's.
  static func widths(available: CGFloat, count: Int, includesSelected: Bool, compact: Bool = false)
    -> (selected: CGFloat, other: CGFloat)
  {
    guard count > 0, available > 0 else { return (TabMetrics.maxWidth, TabMetrics.maxWidth) }
    let gaps = TabMetrics.spacing * CGFloat(count - 1)
    let share = ((available - gaps) / CGFloat(count)).rounded(.down)
    if compact {
      let width = min(available, TabMetrics.maxWidth, max(TabMetrics.compactMinWidth, share))
      return (width, width)
    }
    let even = clamp(share)
    guard includesSelected, count > 1, even < TabMetrics.selectedWidth else { return (even, even) }
    // The others never go below the minimum: past that the strip scrolls. The selected tab
    // never outgrows a narrow section, so its title stays in view.
    let selected = min(TabMetrics.selectedWidth, max(TabMetrics.minWidth, available))
    let other = clamp(((available - gaps - selected) / CGFloat(count - 1)).rounded(.down))
    return (selected, other)
  }

  private static func clamp(_ width: CGFloat) -> CGFloat {
    min(TabMetrics.maxWidth, max(TabMetrics.minWidth, width))
  }

  /// The left section's width: up to the panes' divider when it is under the strip, so each
  /// tab sits over its pane, else the left pane's share. Either section keeps at least
  /// ``TabMetrics/sectionMinWidth`` (where the strip is narrower than the panes, as in iPad
  /// portrait, the right section would otherwise clip its tab's title).
  /// - Parameters:
  ///   - sections: Both sections' frame, global.
  ///   - dividerX: The panes' divider, global.
  ///   - fraction: The left pane's share.
  /// - Returns: The width.
  static func leadingSectionWidth(sections: CGRect, dividerX: CGFloat?, fraction: Double)
    -> CGFloat
  {
    // The divider between the sections and the spacing either side of it.
    let gap = Theme.Spacing.extraSmall * 2 + 1
    let room = sections.width - gap
    let minimum = TabMetrics.sectionMinWidth
    guard room > minimum * 2 else { return max(0, room / 2).rounded(.down) }
    let wanted =
      dividerX.map { $0 - sections.minX - Theme.Spacing.extraSmall }
      ?? sections.width * fraction - Theme.Spacing.extraSmall
    return min(max(wanted, minimum), room - minimum).rounded(.down)
  }

  /// Whether a dragged tab may swap with its neighbour: a session's tabs never pass the primary
  /// chat that leads them.
  /// - Parameters:
  ///   - tab: The dragged tab.
  ///   - neighbour: The tab it would pass.
  ///   - forward: The drag is toward the end of the strip.
  /// - Returns: Whether the swap is allowed.
  static func canSwap(_ tab: TabItemState, with neighbour: TabItemState, forward: Bool) -> Bool {
    guard !forward, neighbour.leadsGroup, !tab.leadsGroup, let group = tab.groupID else {
      return true
    }
    return neighbour.groupID != group
  }

}

/// A tab being dragged.
struct TabDrag: Equatable {
  /// How far below the strip a release tears the tab off.
  static let tearDistance: CGFloat = 56

  let id: String
  /// Horizontal distance already absorbed by swaps with neighbours.
  var shift: CGFloat = 0
  var offset: CGFloat = 0
  var lift: CGFloat = 0
  var isTearing = false

  /// Where the pointer is.
  struct Pointer {
    /// The drag so far.
    var translation: CGSize
    /// The pointer, global.
    var location: CGPoint
  }

  /// Where the tab can land outside the strip.
  struct Drops {
    /// The content's view of the drag.
    var tracker: TabDragTracker?
    /// The other pane, while the pointer is over its section of the strip.
    var section: TabPane?
    /// A release on the content can show the tab in a pane.
    var canShowInPane: Bool
    /// A release below the strip can move the tab to a new window.
    var canTear: Bool
  }

  /// Follows the pointer. The tab swaps with a neighbour once it is dragged past half that
  /// neighbour's width; below the strip it stops swapping and reports where it is to the tracker.
  /// - Parameters:
  ///   - pointer: Where the pointer is.
  ///   - tab: The dragged tab.
  ///   - group: The tabs it can swap with, including itself.
  ///   - widthOf: A tab's width.
  ///   - drops: Where the tab can land outside the strip.
  /// - Returns: The neighbour to swap with.
  mutating func follow(
    _ pointer: Pointer, tab: TabItemState, group: [TabItemState],
    widthOf: (TabItemState) -> CGFloat, drops: Drops
  ) -> String? {
    let delta = pointer.translation.width - shift
    let isBelow = pointer.translation.height > Self.tearDistance
    var neighbour: String?
    if !isBelow, let index = group.firstIndex(where: { $0.id == tab.id }) {
      if index + 1 < group.count, TabStrip.canSwap(tab, with: group[index + 1], forward: true),
        case let step = widthOf(group[index + 1]) + TabMetrics.spacing, delta > step / 2
      {
        neighbour = group[index + 1].id
        shift += step
      } else if index > 0, TabStrip.canSwap(tab, with: group[index - 1], forward: false),
        case let step = widthOf(group[index - 1]) + TabMetrics.spacing, delta < -step / 2
      {
        neighbour = group[index - 1].id
        shift -= step
      }
    }
    offset = pointer.translation.width - shift
    lift = pointer.translation.height
    drops.tracker?.update(
      id: tab.id, pane: tab.pane, location: isBelow ? pointer.location : nil,
      section: drops.section)
    let dropsInPane =
      drops.canShowInPane && (drops.tracker?.target != nil || drops.tracker?.tileTarget != nil)
    let canLeave = drops.canTear && tab.isClosable && tab.canMoveToNewWindow
    isTearing = canLeave && isBelow && !dropsInPane
    return neighbour
  }
}

/// What releasing a dragged tab does.
enum TabDragRelease: Equatable {
  case show(TabPane)
  case newWindow
  case stay

  /// A release onto a pane the content offers shows the tab there, onto the other section moves
  /// it there, and well below the strip elsewhere moves it to a new window.
  /// - Parameters:
  ///   - target: The pane the content offers under the pointer.
  ///   - isTearing: The tab is torn off the strip.
  ///   - canShowInPane: The window can show a tab in a pane.
  ///   - isSplit: The window is split.
  ///   - pane: The tab's pane.
  ///   - isOverOtherSection: The pointer is over the other pane's strip section.
  init(
    target: TabPane?, isTearing: Bool, canShowInPane: Bool, isSplit: Bool, pane: TabPane?,
    isOverOtherSection: Bool
  ) {
    if canShowInPane, let target {
      self = .show(target)
    } else if canShowInPane, isSplit, let pane, isOverOtherSection {
      self = .show(pane.other)
    } else {
      self = isTearing ? .newWindow : .stay
    }
  }
}

#if os(macOS)
  /// What a double-click on the titlebar does, from the user's Desktop & Dock setting.
  enum TitlebarDoubleClick {
    @MainActor static func perform() {
      perform(
        on: NSApp.keyWindow ?? NSApp.mainWindow,
        setting: UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick"))
    }

    @MainActor static func perform(on window: NSWindow?, setting: String?) {
      guard let window else { return }
      switch setting {
      case "Minimize": window.performMiniaturize(nil)
      case "None": break
      default: window.performZoom(nil)
      }
    }
  }
#endif

/// Whether tabs are scrolled out of view at either end.
struct TabOverflow: Equatable {
  var leading = false
  var trailing = false
}

/// Width shared by the native scroll masks.
enum TabOverflowFade {
  static let width: CGFloat = 28
}
