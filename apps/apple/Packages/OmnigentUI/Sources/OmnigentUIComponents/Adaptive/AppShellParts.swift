import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#endif

// The parts of the shell that read what the window shows, each in a body of its own: the
// selection and the tabs then render the part that shows them, and not the shell.

/// The shell's column sizes.
enum AppShellMetrics {
  static let sidebarMinWidth: CGFloat = 220
  static let sidebarIdealWidth: CGFloat = 248
  static let sidebarMaxWidth: CGFloat = 320
}

/// The window's tabs, for the views that show them to read.
public struct ShellTabs {
  let isShown: () -> Bool
  let content: () -> TabStripContent

  /// Creates the tabs.
  /// - Parameters:
  ///   - isShown: Whether the window shows tabs now; a page without a session has none.
  ///   - content: The tabs and their actions, read by the strip and its controls.
  public init(isShown: @escaping () -> Bool, content: @escaping () -> TabStripContent) {
    self.isShown = isShown
    self.content = content
  }
}

/// Where the shell keeps the sidebar's visibility, for the split view's binding to read and
/// write. It is not observed: the shell's body renders for a change only when the split view
/// has yet to show it, and the views that show the visibility read
/// ``TitlebarStripSpace/isSidebarHidden``.
@MainActor
final class ShellColumns {
  var visibility: SidebarVisibility {
    didSet { saved?.remember(visibility) }
  }
  private let saved: WindowSidebarVisibility?
  let stripSpace: TitlebarStripSpace
  #if os(macOS)
    /// The split view's sidebar, once the shell is in a window (``SidebarSlideAnchor``).
    weak var sidebar: NSSplitViewItem?
  #endif

  init(_ visibility: SidebarVisibility, saved: WindowSidebarVisibility? = nil) {
    self.visibility = visibility
    stripSpace = TitlebarStripSpace(isSidebarHidden: visibility == .detailOnly)
    self.saved = saved
  }

  convenience init(launchingWith saved: WindowSidebarVisibility?) {
    let override = SidebarLaunchState.current != nil
    let hidden = override || saved?.isHidden == true
    self.init(hidden ? .detailOnly : .all, saved: override ? nil : saved)
  }

  #if os(macOS)
    /// Applies a toolbar request to this window's one-step sidebar, just as its View menu does.
    func applySidebarRequest(_ visibility: SidebarVisibility, in window: NSWindow?)
      -> Bool
    {
      guard let window, window.isVisible, !window.inLiveResize,
        visibility == .all || visibility == .detailOnly,
        let sidebar, sidebar.canCollapse, SidebarSlide.collapsesAtOnce(sidebar),
        !splitViewShows(visibility),
        let controller = sidebar.viewController.parent as? NSSplitViewController
      else { return false }
      controller.toggleSidebar(nil)
      return splitViewShows(visibility)
    }

    /// A requested change or a concurrent resize must settle safely on both sides of the write.
    func needsLayoutAroundToggle(
      to visibility: SidebarVisibility, holdsAnimations: Bool, liveResize: Bool
    ) -> Bool {
      liveResize || !holdsAnimations || !splitViewShows(visibility)
    }
  #endif

  /// The split view can finish a collapse before its owner receives the new visibility.
  func splitViewShows(_ visibility: SidebarVisibility) -> Bool {
    #if os(macOS)
      guard let sidebar else { return false }
      return sidebar.isCollapsed == (visibility == .detailOnly)
    #else
      return false
    #endif
  }
}

extension NativeViewContext {
  var hasDeviceHinge: Bool { hingePosture != .unavailable }
}

@MainActor
@Observable
final class TitlebarStripSpace {
  /// The detail column's width.
  var detailWidth: CGFloat = 0
  /// Whether the sidebar is hidden, which the strip and the sidebar's peek read.
  var isSidebarHidden: Bool
  /// The button widths the shown screen's trailing toolbar items take, if it reports them.
  var trailingItems: Int?
  /// Minimum space for the mounted controls before AppKit lays out their groups.
  var controlWidth: CGFloat = 0
  #if os(macOS)
    /// The part of the detail width outside the strip after AppKit placed the toolbar.
    var measuredRoom: (reserved: CGFloat, sidebarHidden: Bool)?
  #endif

  /// Uses the estimate until the toolbar has laid out its controls in this sidebar state.
  func stripWidth(sidebarHidden: Bool) -> CGFloat {
    #if os(macOS)
      if let room = measuredRoom, room.sidebarHidden == sidebarHidden {
        return max(TitlebarMetrics.minimumStrip, (detailWidth - room.reserved).rounded(.down))
      }
    #endif
    return TitlebarMetrics.stripWidth(
      detailWidth: detailWidth, isSidebarHidden: sidebarHidden, trailingItems: trailingItems,
      controlWidth: controlWidth)
  }

  /// Counts the times the strip was offered to the toolbar again, as a new item, after the
  /// toolbar left it out. Only the titlebar's items read it.
  var stripOffer = 0
  /// The strip width the last offer was made at, until the toolbar takes the strip.
  @ObservationIgnored var offeredWidth: CGFloat?

  init(isSidebarHidden: Bool = false) {
    self.isSidebarHidden = isSidebarHidden
  }
}

/// Room around the tab strip in the titlebar row.
enum TitlebarMetrics {
  #if os(macOS)
    /// Traffic lights and the sidebar toggle, when the sidebar is hidden.
    static let collapsedLeading: CGFloat = 150
    /// The trailing cluster (viewers, Info, the session menu, the right-panel toggle) and the
    /// toolbar's own margins.
    static let trailingReserve: CGFloat = 236
  #else
    static let collapsedLeading: CGFloat = 64
    /// The navigation bar's trailing group needs more room than the Mac toolbar's.
    static let trailingReserve: CGFloat = 300
  #endif
  /// The strip never gets narrower than this; the toolbar then moves trailing items to its
  /// overflow menu.
  static let minimumStrip: CGFloat = 220
  /// New Tab and the overview menu, beside the trailing items.
  static let newTabControls: CGFloat = 64

  /// Toolbar items take their ideal width, so the strip is given the detail column's width less
  /// what sits around it: the traffic lights and sidebar toggle when the sidebar is hidden, and
  /// the screen's trailing items (as many as it reports, else room for all of them).
  /// - Parameters:
  ///   - detailWidth: The detail column's width.
  ///   - isSidebarHidden: The sidebar is hidden.
  ///   - trailingItems: The screen's trailing button widths, if it reports them.
  ///   - controlWidth: The mounted controls including the toolbar margins.
  /// - Returns: The strip's width.
  static func stripWidth(
    detailWidth: CGFloat, isSidebarHidden: Bool, trailingItems: Int?, controlWidth: CGFloat = 0
  ) -> CGFloat {
    let leading = isSidebarHidden ? collapsedLeading : 0
    let trailing = trailingItems.map { trailingWidth(items: $0) } ?? trailingReserve
    let width = detailWidth - leading - max(trailing + newTabControls, controlWidth)
    return max(minimumStrip, width.rounded(.down))
  }

  /// Room for `items` trailing toolbar buttons and the toolbar's margins.
  /// - Parameter items: Button widths (a viewer stack counts as two).
  /// - Returns: The width to keep clear of the strip.
  static func trailingWidth(items: Int) -> CGFloat {
    #if os(macOS)
      32 + 36 * CGFloat(items)
    #else
      trailingReserve
    #endif
  }
}

/// How many button widths the detail's trailing toolbar items take, so the titlebar's tab strip
/// reaches them instead of stopping short. `nil` when the detail does not say.
enum TitlebarTrailingItems {
  static let defaultValue: Int? = nil

  static func reduce(value: inout Int?, nextValue: () -> Int?) {
    value = nextValue() ?? value
  }
}
