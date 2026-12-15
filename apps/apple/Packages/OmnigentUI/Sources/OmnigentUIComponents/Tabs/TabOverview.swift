public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

extension TabsState {
  /// Matching cards keep their strip order so a search can also be used to rearrange them.
  func overviewTabs(matching query: String) -> [TabItemState] {
    let query = TabOverviewQuery(query)
    guard !query.isEmpty else { return tabs }
    return tabs.filter { query.matches(TabOverviewQuery.fields(for: $0)) }
  }

  /// Moves a tab within its pinned group and pane, preserving the current selection.
  @MainActor
  @discardableResult
  func reorder(_ source: String, onto target: String, using actions: TabActions) -> Bool {
    guard let index = overviewMoveIndex(for: source, onto: target) else { return false }
    actions.move(source, index)
    return true
  }

  /// The full-strip position for a drop. A group leader moves with its tabs.
  func overviewMoveIndex(for id: String, onto targetID: String) -> Int? {
    guard id != targetID, let from = tabs.firstIndex(where: { $0.id == id }),
      let to = tabs.firstIndex(where: { $0.id == targetID })
    else { return nil }
    let source = tabs[from]
    let target = tabs[to]
    guard source.isPinned == target.isPinned, source.pane == target.pane else { return nil }
    if let group = source.groupID {
      if source.leadsGroup && target.groupID == group { return nil }
      if to < from && tabs[to..<from].contains(where: { $0.leadsGroup && $0.groupID == group }) {
        return nil
      }
    }
    return to
  }
}

#if os(iOS)
  typealias TabOverviewMenu = MobileTabOverviewMenu

  extension TabGridOverview: NativeControlConfiguration {
    typealias Coordinator = Void
    typealias Control = MobileTabOverviewController

    func makeControl(context: Context) -> Control { Control() }
    func refresh(_ control: Control, context: Context) {
      control.show(self, environment: context.environment)
    }
  }
#else
  typealias TabOverviewMenu = MacTabOverviewMenu
#endif

/// The searchable collection, available as a page as well as a presented overview.
public struct TabOverviewSheet {
  private let state: TabsState
  private let actions: TabActions
  private let dismiss: @MainActor () -> Void

  /// Creates the sheet.
  /// - Parameters:
  ///   - state: The window's tabs.
  ///   - actions: What the tabs do.
  ///   - dismiss: Closes the sheet.
  public init(
    state: TabsState, actions: TabActions, dismiss: @escaping @MainActor () -> Void
  ) {
    self.state = state
    self.actions = actions
    self.dismiss = dismiss
  }

  /// Creates the searchable tab collection.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let slot = NativeSlot()
    update(slot, in: context)
    return slot
  }

  /// Updates the collection while preserving its search and selection.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    guard let slot = view as? NativeSlot else { return }
    #if os(macOS)
      slot.mount(
        MacTabOverviewCollection(state: state, actions: actions, dismiss: dismiss), in: context)
    #else
      slot.mount(TabGridOverview(state: state, actions: actions, dismiss: dismiss), in: context)
    #endif
  }

  /// The row's second line: the pane in a split window, the live state ("Needs you",
  /// "Running"), then the subtitle (the agent and project) or the kind.
  static func detail(_ tab: TabItemState) -> String {
    let pane = tab.paneNumber.map { "Pane \($0)" } ?? tab.pane.map { "\($0.label) pane" }
    return [pane, tab.status.label, tab.subtitle ?? tab.kind.label]
      .compactMap(\.self)
      .joined(separator: " \u{00B7} ")
  }

  /// A row of the list was dragged to `destination`.
  func move(from source: IndexSet, to destination: Int) {
    if let move = Self.move(from: source, to: destination, visible: state.tabs, in: state.tabs) {
      actions.move(move.id, move.index)
    }
  }

  /// Where a row dragged in the (filtered) list lands in the whole strip.
  /// - Parameters:
  ///   - source: The row's position in the list.
  ///   - destination: The list position it's inserted before.
  ///   - visible: The list's tabs.
  ///   - tabs: The whole strip.
  /// - Returns: The tab and the strip index it ends up at, or `nil` when it stays.
  static func move(
    from source: IndexSet, to destination: Int, visible: [TabItemState], in tabs: [TabItemState]
  ) -> (id: String, index: Int)? {
    guard let first = source.first, visible.indices.contains(first) else { return nil }
    let moved = visible[first]
    // `destination` inserts before a row of the (filtered) list; find that row in the whole
    // strip without the moved tab, which is the index the tab ends up at.
    let others = tabs.map(\.id).filter { $0 != moved.id }
    let index: Int
    if destination < visible.count {
      guard visible[destination].id != moved.id else { return nil }
      index = others.firstIndex(of: visible[destination].id) ?? others.count
    } else if let last = visible.last(where: { $0.id != moved.id }),
      let position = others.firstIndex(of: last.id)
    {
      index = position + 1
    } else {
      index = others.count
    }
    return (moved.id, index)
  }
}

/// A tab-count button for widths without a strip.
public struct TabSwitcherButton {
  private let state: TabsState
  private let actions: TabActions

  /// Creates the button.
  /// - Parameters:
  ///   - state: The window's tabs.
  ///   - actions: What the tabs do.
  public init(state: TabsState, actions: TabActions) {
    self.state = state
    self.actions = actions
  }

  /// Creates a button that opens this window’s tab overview.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let anchor = TabOverviewAnchor()
    let button = ContentAction(
      label, symbol: symbol, iconOnly: true, in: context
    ) { [weak anchor] in
      anchor?.open()
    }
    button.addSubview(anchor)
    button.identify("tab-switcher")
    button.explain("Show all tabs")
    anchor.show(state: state, actions: actions, in: context)
    return button
  }

  /// Refreshes the count and overview actions.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    guard let button = view as? ContentAction else { return }
    let anchor = view.subviews.compactMap { $0 as? TabOverviewAnchor }.first
    anchor?.show(state: state, actions: actions, in: context)
    button.isEnabled = context.isEnabled
    #if os(macOS)
      button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
      button.setAccessibilityLabel(label)
    #else
      button.configuration?.image = UIImage(systemName: symbol)
      button.accessibilityLabel = label
    #endif
  }

  private var label: String { "Tabs (\(state.tabs.count))" }
  private var symbol: String { Self.symbol(count: state.tabs.count) }

  /// `3.square` for 1 to 50 tabs, else the generic tabs symbol.
  static func symbol(count: Int) -> String {
    (1...50).contains(count) ? "\(count).square" : "square.on.square"
  }
}
