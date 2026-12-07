public import SwiftUI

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
  var visibility: NavigationSplitViewVisibility {
    didSet { saved?.remember(visibility) }
  }
  private let saved: WindowSidebarVisibility?
  let stripSpace: TitlebarStripSpace
  #if os(macOS)
    /// The split view's sidebar, once the shell is in a window (``SidebarSlideAnchor``).
    weak var sidebar: NSSplitViewItem?
  #endif

  init(_ visibility: NavigationSplitViewVisibility, saved: WindowSidebarVisibility? = nil) {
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
    func applySidebarRequest(_ visibility: NavigationSplitViewVisibility, in window: NSWindow?)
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
      to visibility: NavigationSplitViewVisibility, holdsAnimations: Bool, liveResize: Bool
    ) -> Bool {
      liveResize || !holdsAnimations || !splitViewShows(visibility)
    }
  #endif

  /// Whether the split view shows `visibility` already, as when AppKit collapsed the sidebar
  /// and tells the binding. SwiftUI's own sidebar button sets the binding first, and the split
  /// view takes the value only as the shell renders.
  func splitViewShows(_ visibility: NavigationSplitViewVisibility) -> Bool {
    #if os(macOS)
      guard let sidebar else { return false }
      return sidebar.isCollapsed == (visibility == .detailOnly)
    #else
      return false
    #endif
  }
}

/// What the detail column is built from.
enum ShellDetail<Detail: View> {
  /// A detail for the selected destination.
  case selected((SidebarDestination?) -> Detail)
  /// A detail that reads what it shows itself.
  case unselected(() -> Detail)
}

/// A detail built for the selection, which it reads here.
struct SelectedDetail<Detail: View>: View {
  @Binding var selection: SidebarDestination?
  let detail: (SidebarDestination?) -> Detail

  var body: some View {
    detail(selection)
  }
}

extension EnvironmentValues {
  /// True in every reported fold posture, independent of the current pane's size class.
  var hasDeviceHinge: Bool { hingePosture != .unavailable }
}

/// Places the tabs in a phone's portrait strip, the window titlebar, or a compact switcher.
struct TitlebarTabs: ViewModifier {
  let tabs: ShellTabs?
  let space: TitlebarStripSpace

  @Environment(\.horizontalSizeClass) private var sizeClass
  @Environment(\.hasDeviceHinge) private var hasHinge

  #if os(iOS)
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.usesVerticalSessionToolbar) private var verticalToolbar
    @Environment(\.verticalSizeClass) private var verticalSize
  #endif

  private var showsPhoneStrip: Bool {
    #if os(iOS)
      if hasHinge { return !verticalToolbar }
      return UIDevice.current.userInterfaceIdiom == .phone && verticalSize == .regular
    #else
      return false
    #endif
  }

  func body(content: Content) -> some View {
    // Chats sit under the strip at this width whether or not a page covers them, so a page
    // that comes or goes changes nothing they read.
    let hasStrip = tabs != nil && sizeClass != .compact && !hasHinge && !showsPhoneStrip
    let shown = tabs.flatMap { $0.isShown() ? $0.content : nil }
    let showsStrip = hasStrip && shown != nil
    return
      content
      .environment(\.tabsInTitlebar, hasStrip || (showsPhoneStrip && shown != nil))
      #if os(iOS)
        .environment(\.usesPhoneTabMenu, showsPhoneStrip && shown != nil)
        .backgroundPreferenceValue(PhoneTabSessionKey.self) { session in
          if showsPhoneStrip, let shown {
            Color.clear
            .toolbarBackgroundVisibility(
              reduceTransparency ? .visible : .hidden, for: .navigationBar
            )
            .toolbar {
              ToolbarItem(placement: .principal) {
                ObservationScope("phone tab strip") {
                  let tabs = shown()
                  TabStrip(
                    state: tabs.state, actions: tabs.actions, isInTitlebar: true,
                    includesControls: false
                  )
                  .environment(\.usesPhoneTabMenu, true)
                  .padding(.horizontal, Theme.Spacing.extraSmall)
                  .padding(.vertical, Theme.Spacing.extraSmall)
                  .glassEffect(.regular, in: .capsule)
                  .frame(minWidth: 0, idealWidth: 2 * TabMetrics.maxWidth, maxWidth: .infinity)
                }
              }
              .sharedBackgroundVisibility(.hidden)
              ToolbarItem(placement: .topBarTrailing) { newTab(shown) }
              ToolbarItem(placement: .topBarTrailing) {
                ObservationScope("phone tab menu") {
                  TabStripControls(menuFor: shown(), session: session)
                }
              }
            }
          }
        }
      #endif
      .toolbar { toolbar(showsPhoneStrip ? nil : shown, showsStrip: showsStrip) }
      .modifier(TitlelessToolbar(isActive: showsStrip))
  }

  @ToolbarContentBuilder
  private func toolbar(_ tabs: (() -> TabStripContent)?, showsStrip: Bool) -> some ToolbarContent {
    if let tabs {
      if showsStrip {
        // Two branches with the same items: changing branch makes them new items, which the
        // toolbar fits again (see `TitlebarStripAnchorView`).
        if space.stripOffer.isMultiple(of: 2) {
          stripItems(tabs)
        } else {
          // coverage:off a toolbar folds its strip only in a window on screen; the relaunch flow
          stripItems(tabs)
          // coverage:on
        }
      } else {
        ToolbarItem(placement: Self.switcherPlacement) {
          ObservationScope("tab switcher") {
            let tabs = tabs()
            #if os(iOS)
              if hasHinge {
                TabStripControls(switcherFor: tabs).tint(.primary)
              } else {
                TabSwitcherButton(state: tabs.state, actions: tabs.actions)
              }
            #else
              TabSwitcherButton(state: tabs.state, actions: tabs.actions)
            #endif
          }
        }
        #if os(iOS)
          if #available(iOS 27.1, *), hasHinge {
            ToolbarItem(placement: .topBarTrailing) { newTab(tabs) }
              .axisBehavior(.verticalPreferred)
              .visibilityPriority(.low)
          }
        #endif
      }
    }
  }

  #if os(iOS)
    private func newTab(_ tabs: @escaping () -> TabStripContent) -> some View {
      Button("New Tab", systemImage: "plus") { tabs().actions.newTab() }
        .imageScale(.small)
        .tint(.primary)
        .accessibilityIdentifier("phone-new-tab")
    }
  #endif

  /// The strip, then New Tab and the overview menu by the trailing items.
  @ToolbarContentBuilder
  private func stripItems(_ tabs: @escaping () -> TabStripContent) -> some ToolbarContent {
    ToolbarItem(placement: .navigation) {
      TitlebarTabStrip(tabs: tabs, space: space)
    }
    .sharedBackgroundVisibility(.hidden)
    ToolbarSpacer(.flexible)
    // New Tab sits by the trailing items, not wherever the tabs end.
    ToolbarItem(placement: .primaryAction) {
      ObservationScope("tab controls") {
        let tabs = tabs()
        TabStripControls(state: tabs.state, actions: tabs.actions)
      }
    }
    .sharedBackgroundVisibility(.hidden)
  }

  /// Compact widths: beside the back button, where the bar never folds it into its overflow.
  private static var switcherPlacement: ToolbarItemPlacement {
    #if os(iOS)
      .topBarLeading
    #else
      .automatic
    #endif
  }
}
