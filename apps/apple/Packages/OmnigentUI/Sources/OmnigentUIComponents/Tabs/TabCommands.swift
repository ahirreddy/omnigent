public import OmnigentPlatform

/// What the key window's tabs can do from the menu bar and the keyboard. A `nil` action disables its item.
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

extension NativeViewContext {
  /// The key window's tab commands.
  public var tabCommands: TabCommandActions? {
    get { self[TabCommandsOption.self] }
    set { self[TabCommandsOption.self] = newValue }
  }

  private enum TabCommandsOption: NativeContextKey {
    static let defaultValue: TabCommandActions? = nil
  }
  /// A page's own Back, such as an automation's page returning to the list; Back takes it
  /// before the window's history.
  public var pageBack: PageBackAction? {
    get { self[PageBackOption.self] }
    set { self[PageBackOption.self] = newValue }
  }

  private enum PageBackOption: NativeContextKey {
    static let defaultValue: PageBackAction? = nil
  }
}

/// What a page's own Back does (see ``NativeViewContext/pageBack``).
public struct PageBackAction {
  /// Goes back within the page.
  public let perform: @MainActor () -> Void

  /// Creates the action.
  /// - Parameter perform: Goes back within the page.
  public init(_ perform: @escaping @MainActor () -> Void) {
    self.perform = perform
  }
}

extension OmnigentCommands {
  /// The primary chat cannot close. Command-W only falls through to the window when it has no tabs.
  func close(_ actions: TabCommandActions?) -> [WindowMenuCommand] {
    let close = actions?.closeTab ?? ((actions?.count ?? 0) == 0 ? closeWindow : nil)
    var items = [WindowMenuCommand("Close Tab", AppShortcuts.closeTab, close)]
    if let closeWindow {
      items.append(.init("Close Window", AppShortcuts.closeWindow, closeWindow))
    }
    return items
  }

  static func tabs(_ actions: TabCommandActions?) -> [WindowMenuCommand] {
    var items: [WindowMenuCommand] = [
      .init("Reopen Closed Tab", AppShortcuts.reopenClosedTab, actions?.reopenClosedTab),
      .divider,
      .init("Show Next Tab", AppShortcuts.nextTab, actions?.selectNextTab),
      .init("Show Previous Tab", AppShortcuts.previousTab, actions?.selectPreviousTab),
      .init("Show All Tabs", AppShortcuts.showAllTabs, actions?.showAllTabs),
      .divider,
    ]
    for index in 0..<9 {
      let title = index == 8 ? "Select Last Tab" : "Select Tab \(index + 1)"
      let canSelect = (actions?.count ?? 0) > (index == 8 ? 0 : index)
      let select: (@MainActor () -> Void)?
      if let actions, canSelect {
        select = { actions.selectTab(index) }
      } else {
        select = nil
      }
      items.append(.init(title, AppShortcuts.selectTab(index), select))
    }
    items += [
      .divider,
      .init("Show Terminal", AppShortcuts.showTerminal, actions?.toggleTerminal),
      .init("New Shell", AppShortcuts.newShell, actions?.newShell),
      .init("Pin or Unpin Tab", nil, actions?.togglePinned),
      .init("Duplicate Tab", nil, actions?.duplicateTab),
    ]
    if let move = actions?.moveTabToNewWindow {
      items.append(.init("Move Tab to New Window", nil, move))
    }
    if let actions, actions.supportsSplit {
      let title = actions.hasNumberedLayout ? "Swap with Next Pane" : "Move Tab to Other Pane"
      items.append(.init(title, nil, actions.moveTabToOtherPane))
    }
    return items
  }

  static func split(_ actions: TabCommandActions?) -> [WindowMenuCommand] {
    guard let actions, actions.supportsSplit else { return [] }
    var items: [WindowMenuCommand] = []
    if let split = actions.splitPane {
      items.append(.init("Split Right", nil, { split(.columns) }, symbol: "rectangle.split.2x1"))
      items.append(.init("Split Down", nil, { split(.rows) }, symbol: "rectangle.split.1x2"))
    }
    let previous = actions.hasNumberedLayout ? "Focus Previous Pane" : "Focus Left Pane"
    let next = actions.hasNumberedLayout ? "Focus Next Pane" : "Focus Right Pane"
    func focus(_ pane: TabPane) -> (@MainActor () -> Void)? {
      guard let focus = actions.focusPane else { return nil }
      return { focus(pane) }
    }
    return items + [
      .init(
        actions.isSplit ? "Hide Split View" : "Show Split View", AppShortcuts.toggleSplit,
        actions.toggleSplit),
      .init(previous, AppShortcuts.focusLeftPane, focus(.leading)),
      .init(next, AppShortcuts.focusRightPane, focus(.trailing)),
    ]
  }
}
