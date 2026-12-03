public import SwiftUI

/// What the key window's tabs can do from the menu bar and the keyboard. Published by the
/// window with `focusedSceneValue(\.tabCommands, ...)`; a `nil` action disables its item.
public struct TabCommandActions {
  /// New tab (Command-T).
  public var newTab: @MainActor () -> Void
  /// Close the selected tab (Command-W); `nil` when the window has no tab.
  public var closeTab: (@MainActor () -> Void)?
  /// Reopen the last closed tab (Shift-Command-T).
  public var reopenClosedTab: (@MainActor () -> Void)?
  /// Select the tab at a position, 0-based; 8 selects the last tab (Command-1 through 9).
  public var selectTab: @MainActor (Int) -> Void
  /// The next tab, wrapping (Control-Tab).
  public var selectNextTab: (@MainActor () -> Void)?
  /// The previous tab, wrapping (Control-Shift-Tab).
  public var selectPreviousTab: (@MainActor () -> Void)?
  /// Pin or unpin the selected tab.
  public var togglePinned: (@MainActor () -> Void)?
  /// Duplicate the selected tab.
  public var duplicateTab: (@MainActor () -> Void)?
  /// Move the selected tab to a new window.
  public var moveTabToNewWindow: (@MainActor () -> Void)?
  /// Show every tab in a list (Shift-Command-\\).
  public var showAllTabs: (@MainActor () -> Void)?
  /// Open a browser tab (Option-Command-B).
  public var openBrowser: (@MainActor () -> Void)?
  /// Show the selected session's terminal, or back to its chat (Control-`).
  public var toggleTerminal: (@MainActor () -> Void)?
  /// How many tabs are open, for enabling Command-1 through 9.
  public var count: Int
  /// Whether the window can split; the split items are hidden when it cannot (compact widths).
  public var supportsSplit = false
  /// Whether the window is split, for the toggle's title.
  public var isSplit = false
  /// Whether pane navigation follows the numbers in a tiled layout.
  public var hasNumberedLayout = false
  /// Split the selected pane right or down.
  public var splitPane: (@MainActor (TerminalSplitAxis) -> Void)?
  /// Show or hide the split workspace.
  public var toggleSplit: (@MainActor () -> Void)?
  /// Focus a pane (Option-Command-Left and Right Arrow); `nil` when the window is not split.
  public var focusPane: (@MainActor (TabPane) -> Void)?
  /// Move the selected tab to the other pane, splitting the window when it is not.
  public var moveTabToOtherPane: (@MainActor () -> Void)?
  /// Start a shell in the selected session and show it (Option-Command-T).
  public var newShell: (@MainActor () -> Void)?
  /// The page shown before this one, or a browser tab's previous page (Command-[).
  public var goBack: (@MainActor () -> Void)?
  /// The page Back left, or a browser tab's next page (Command-]).
  public var goForward: (@MainActor () -> Void)?

  /// Handles Close Tab, including a protected selection. An empty window may handle Close itself.
  @MainActor public func handleCloseTab() -> Bool {
    if let closeTab {
      closeTab()
      return true
    }
    return count >= 1
  }

  /// Creates the actions.
  /// - Parameters:
  ///   - newTab: New tab.
  ///   - closeTab: Close tab.
  ///   - reopenClosedTab: Reopen closed tab.
  ///   - selectTab: Select by position.
  ///   - selectNextTab: Next tab.
  ///   - selectPreviousTab: Previous tab.
  ///   - togglePinned: Pin or unpin.
  ///   - duplicateTab: Duplicate.
  ///   - moveTabToNewWindow: Tear off.
  ///   - showAllTabs: The overview.
  ///   - openBrowser: Browser tab.
  ///   - toggleTerminal: Terminal and chat.
  ///   - count: Open tabs.
  public init(
    newTab: @escaping @MainActor () -> Void = {}, closeTab: (@MainActor () -> Void)? = nil,
    reopenClosedTab: (@MainActor () -> Void)? = nil,
    selectTab: @escaping @MainActor (Int) -> Void = { _ in },
    selectNextTab: (@MainActor () -> Void)? = nil,
    selectPreviousTab: (@MainActor () -> Void)? = nil,
    togglePinned: (@MainActor () -> Void)? = nil, duplicateTab: (@MainActor () -> Void)? = nil,
    moveTabToNewWindow: (@MainActor () -> Void)? = nil,
    showAllTabs: (@MainActor () -> Void)? = nil, openBrowser: (@MainActor () -> Void)? = nil,
    toggleTerminal: (@MainActor () -> Void)? = nil, count: Int = 0
  ) {
    self.newTab = newTab
    self.closeTab = closeTab
    self.reopenClosedTab = reopenClosedTab
    self.selectTab = selectTab
    self.selectNextTab = selectNextTab
    self.selectPreviousTab = selectPreviousTab
    self.togglePinned = togglePinned
    self.duplicateTab = duplicateTab
    self.moveTabToNewWindow = moveTabToNewWindow
    self.showAllTabs = showAllTabs
    self.openBrowser = openBrowser
    self.toggleTerminal = toggleTerminal
    self.count = count
  }
}

extension FocusedValues {
  /// The key window's tab commands.
  @Entry public var tabCommands: TabCommandActions?
  /// A page's own Back, such as an automation's page returning to the list; Back takes it
  /// before the window's history.
  @Entry public var pageBack: PageBackAction?
}

/// What a page's own Back does (see ``FocusedValues/pageBack``).
public struct PageBackAction {
  /// Goes back within the page.
  public let perform: @MainActor () -> Void

  /// Creates the action.
  /// - Parameter perform: Goes back within the page.
  public init(_ perform: @escaping @MainActor () -> Void) {
    self.perform = perform
  }
}

/// File > New Tab and Close Tab, a Tab menu (reopen, next and previous, Command-1 through 9,
/// pin, duplicate, move to a new window or the other pane, show all), and View > Split View with
/// pane focus. Add with `.commands { OmnigentTabCommands() }`.
///
/// Close Tab replaces File > Close (Command-W); without a tab it closes the window through
/// `closeWindow`, which is also File > Close Window (Shift-Command-W). A tab that cannot close (a
/// session's primary chat) disables Close Tab rather than closing the window.
public struct OmnigentTabCommands: Commands {
  @FocusedValue(\.tabCommands) private var focusedActions
  private let windowActions: TabCommandActions?
  private let resolveWindowActions: (@MainActor () -> TabCommandActions?)?
  private var actions: TabCommandActions? {
    resolveWindowActions == nil ? focusedActions : windowActions
  }
  private let closeWindow: (@MainActor () -> Void)?

  /// Creates the commands.
  /// - Parameters:
  ///   - windowActions: Commands for the key window when AppKit owns keyboard focus.
  ///   - resolveWindowActions: Looks up the active tab when a cached menu item is chosen.
  ///   - closeWindow: Closes the key window on platforms that support it.
  public init(
    windowActions: TabCommandActions? = nil,
    resolveWindowActions: (@MainActor () -> TabCommandActions?)? = nil,
    closeWindow: (@MainActor () -> Void)? = nil
  ) {
    self.windowActions = windowActions
    self.resolveWindowActions = resolveWindowActions
    self.closeWindow = closeWindow
  }

  /// The menus.
  public var body: some Commands {
    CommandGroup(after: .newItem) {
      NewTabMenuItem(actions: actions, resolve: resolveWindowActions)
    }
    CommandGroup(replacing: .saveItem) {
      CloseMenuItems(actions: actions, closeWindow: closeWindow, resolve: resolveWindowActions)
    }
    CommandMenu("Tab") {
      TabMenuItems(actions: actions, resolve: resolveWindowActions)
    }
    CommandGroup(after: .sidebar) {
      SplitMenuGroup(actions: actions, resolve: resolveWindowActions)
    }
  }
}

private protocol WindowTabMenu: View {
  var actions: TabCommandActions? { get }
  var resolve: (@MainActor () -> TabCommandActions?)? { get }
}

extension WindowTabMenu {
  fileprivate var target: TabCommandActions? {
    if let resolve { return resolve() }
    return actions
  }
}

/// File > New Tab.
struct NewTabMenuItem: WindowTabMenu {
  let actions: TabCommandActions?

  var resolve: (@MainActor () -> TabCommandActions?)?

  var body: some View {
    Button("New Tab") {
      target?.newTab()
    }
    .keyboardShortcut(AppShortcuts.newTab)
    .disabled(actions == nil)
  }
}

/// File > Close Tab, and Close Window where windows close.
struct CloseMenuItems: WindowTabMenu {
  let actions: TabCommandActions?
  let closeWindow: (@MainActor () -> Void)?

  var resolve: (@MainActor () -> TabCommandActions?)?

  var body: some View {
    Button("Close Tab") {
      if target?.handleCloseTab() != true { closeWindow?() }
    }
    .keyboardShortcut(AppShortcuts.closeTab)
    .disabled(actions?.closeTab == nil && (closeWindow == nil || (actions?.count ?? 0) > 0))
    if let closeWindow {
      Button("Close Window", action: closeWindow)
        .keyboardShortcut(AppShortcuts.closeWindow)
    }
  }
}

/// The Tab menu.
struct TabMenuItems: WindowTabMenu {
  let actions: TabCommandActions?
  var resolve: (@MainActor () -> TabCommandActions?)?

  var body: some View {
    Button("Reopen Closed Tab") { target?.reopenClosedTab?() }
      .keyboardShortcut(AppShortcuts.reopenClosedTab)
      .disabled(actions?.reopenClosedTab == nil)
    Divider()
    Button("Show Next Tab") { target?.selectNextTab?() }
      .keyboardShortcut(AppShortcuts.nextTab)
      .disabled(actions?.selectNextTab == nil)
    Button("Show Previous Tab") { target?.selectPreviousTab?() }
      .keyboardShortcut(AppShortcuts.previousTab)
      .disabled(actions?.selectPreviousTab == nil)
    Button("Show All Tabs") { target?.showAllTabs?() }
      .keyboardShortcut(AppShortcuts.showAllTabs)
      .disabled(actions?.showAllTabs == nil)
    Divider()
    ForEach(0..<9, id: \.self) { index in
      Button(index == 8 ? "Select Last Tab" : "Select Tab \(index + 1)") {
        guard let target, target.canSelect(position: index) else { return }
        target.selectTab(index)
      }
      .keyboardShortcut(AppShortcuts.selectTab(index))
      .disabled(actions?.canSelect(position: index) != true)
    }
    Divider()
    Button("Show Terminal") { target?.toggleTerminal?() }
      .keyboardShortcut(AppShortcuts.showTerminal)
      .disabled(actions?.toggleTerminal == nil)
    Button("New Shell") { target?.newShell?() }
      .keyboardShortcut(AppShortcuts.newShell)
      .disabled(actions?.newShell == nil)
    Button("Pin or Unpin Tab") { target?.togglePinned?() }
      .disabled(actions?.togglePinned == nil)
    Button("Duplicate Tab") { target?.duplicateTab?() }
      .disabled(actions?.duplicateTab == nil)
    // A session's tabs stay together; another window shows a session, not a tab.
    if actions?.moveTabToNewWindow != nil {
      Button("Move Tab to New Window") { target?.moveTabToNewWindow?() }
    }
    if actions?.supportsSplit == true {
      Button(actions?.hasNumberedLayout == true ? "Swap with Next Pane" : "Move Tab to Other Pane")
      {
        guard let target, target.supportsSplit,
          target.hasNumberedLayout == actions?.hasNumberedLayout
        else { return }
        target.moveTabToOtherPane?()
      }
      .disabled(actions?.moveTabToOtherPane == nil)
    }
  }
}

/// The split items, in a window that can split.
struct SplitMenuGroup: View {
  let actions: TabCommandActions?
  var resolve: (@MainActor () -> TabCommandActions?)?

  var body: some View {
    if actions?.supportsSplit == true {
      SplitMenuItems(actions: actions, resolve: resolve)
    }
  }
}

/// View > the split view and pane focus.
struct SplitMenuItems: WindowTabMenu {
  let actions: TabCommandActions?
  var resolve: (@MainActor () -> TabCommandActions?)?

  private var splitTarget: TabCommandActions? {
    guard let target, target.supportsSplit else { return nil }
    return target
  }

  private var focusTarget: TabCommandActions? {
    guard let splitTarget, splitTarget.hasNumberedLayout == actions?.hasNumberedLayout else {
      return nil
    }
    return splitTarget
  }

  var body: some View {
    if actions?.splitPane != nil {
      Button("Split Right", systemImage: "rectangle.split.2x1") {
        splitTarget?.splitPane?(.columns)
      }
      Button("Split Down", systemImage: "rectangle.split.1x2") { splitTarget?.splitPane?(.rows) }
    }
    Button(actions?.isSplit == true ? "Hide Split View" : "Show Split View") {
      guard let splitTarget, splitTarget.isSplit == actions?.isSplit else { return }
      splitTarget.toggleSplit?()
    }
    .keyboardShortcut(AppShortcuts.toggleSplit)
    .disabled(actions?.toggleSplit == nil)
    Button(actions?.hasNumberedLayout == true ? "Focus Previous Pane" : "Focus Left Pane") {
      focusTarget?.focusPane?(.leading)
    }
    .keyboardShortcut(AppShortcuts.focusLeftPane)
    .disabled(actions?.focusPane == nil)
    Button(actions?.hasNumberedLayout == true ? "Focus Next Pane" : "Focus Right Pane") {
      focusTarget?.focusPane?(.trailing)
    }
    .keyboardShortcut(AppShortcuts.focusRightPane)
    .disabled(actions?.focusPane == nil)
  }
}

extension TabCommandActions {
  fileprivate func canSelect(position: Int) -> Bool { count > (position == 8 ? 0 : position) }
}
