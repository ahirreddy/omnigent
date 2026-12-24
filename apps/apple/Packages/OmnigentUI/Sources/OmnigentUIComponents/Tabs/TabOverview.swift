public import CoreGraphics
import Foundation
import OmnigentCoreFFI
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

// MARK: - TabOverviewPresentation

/// Opens a window's tab overview from any tab-count button in it. The window presents the
/// overview above its tabs, so closing the tab whose button opened it keeps the overview open.
@MainActor
public final class TabOverviewPresenter {
  /// Shows the overview; the window sets it.
  public var open: (@MainActor () -> Void)?

  /// Creates a presenter.
  public init() {}
}

extension NativeViewContext {
  /// The window's tab overview; `nil` lets ``TabSwitcherButton`` present its own.
  public var tabOverviewPresenter: TabOverviewPresenter? {
    get { self[TabOverviewPresenterOption.self] }
    set { self[TabOverviewPresenterOption.self] = newValue }
  }

  private enum TabOverviewPresenterOption: NativeContextKey {
    static let defaultValue: TabOverviewPresenter? = nil
  }
}

/// A window-owned anchor keeps the overview open when the tab that opened it closes.
public struct TabOverviewPresentation {
  let isPresented: NativeValue<Bool>
  let state: TabsState
  let actions: TabActions

  /// Binds presentation to the window’s state and current tab commands.
  public init(isPresented: NativeValue<Bool>, state: TabsState, actions: TabActions) {
    self.isPresented = isPresented
    self.state = state
    self.actions = actions
  }

  /// Creates a zero-size anchor for the presentation window.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let anchor = TabOverviewAnchor()
    anchor.show(self, in: context)
    return anchor
  }

  /// Refreshes an open overview and follows the presentation binding.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? TabOverviewAnchor)?.show(self, in: context)
  }
}

final class TabOverviewAnchor: NativeSlot {
  private let observation = NativeObservation()
  private let local = NativeValue<Bool>.local(false)
  private var presenter: TabOverviewPresenter?
  #if os(iOS)
    private let fallback = TabPreviewCapture()
  #endif

  func show(state: TabsState, actions: TabActions, in context: NativeViewContext) {
    presenter = context.tabOverviewPresenter
    show(.init(isPresented: local, state: state, actions: actions), in: context)
  }

  func open() {
    if let open = presenter?.open { open() } else { local.value = true }
  }

  func show(_ model: TabOverviewPresentation, in context: NativeViewContext) {
    observation.bind {
      model.isPresented.value
    } update: { [weak self] presented in
      guard let self else { return }
      guard presented else {
        content = nil
        return
      }
      let dismiss: @MainActor () -> Void = { model.isPresented.value = false }
      #if os(iOS)
        let overview = TabGridOverview(state: model.state, actions: model.actions, dismiss: dismiss)
        mount(MobileTabOverviewPresentation(overview: overview, fallback: fallback), in: context)
      #else
        let overview = MacTabOverviewCollection(
          state: model.state, actions: model.actions, dismiss: dismiss)
        let panel = MacAttachedPanel(
          make: { _ in MacTabOverviewPanel(overview) },
          update: { panel, environment in
            overview.show(panel.overview, coordinator: panel.coordinator, environment: environment)
          }, dismissed: dismiss)
        mount(panel, in: context)
      #endif
    }
  }
}

#if os(macOS)
  /// The window's Show All Tabs sheet, backed directly by its searchable AppKit collection.
  final class MacTabOverviewPanel: NSPanel {
    let coordinator: MacTabOverviewCollection.Coordinator
    let overview: MacOverviewSheetContent

    init(_ source: MacTabOverviewCollection) {
      coordinator = source.makeCoordinator()
      overview = source.makeContent(coordinator: coordinator)
      let size = NSSize(width: 470, height: 420)
      super.init(
        contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .docModalWindow],
        backing: .buffered, defer: false)
      isReleasedWhenClosed = false
      isRestorable = false
      contentView = overview
      // The first collection snapshot needs the viewport width to lay out its cards.
      overview.layoutSubtreeIfNeeded()
      defaultButtonCell = overview.done.cell as? NSButtonCell
      initialFirstResponder = overview.search
    }

    override func cancelOperation(_ sender: Any?) { sheetParent?.endSheet(self) }
  }
#endif

// MARK: - TabOverviewSearch

/// Matching keeps the strip's order and lets each token match a separate field.
nonisolated struct TabOverviewQuery {
  private let tokens: [[Character]]

  init(_ query: String) {
    tokens = query.split(whereSeparator: \.isWhitespace).map { QuickPickField.fold(String($0)) }
  }

  var isEmpty: Bool { tokens.isEmpty }

  func matches(_ fields: [QuickPickField]) -> Bool {
    tokens.allSatisfy { token in fields.contains { $0.match(token) != nil } }
  }

  static func fields(for tab: TabItemState) -> [QuickPickField] {
    [tab.displayTitle, tab.subtitle, tab.link?.absoluteString, tab.kind.label]
      .compactMap(\.self).map { QuickPickField($0, weight: 1, strategy: .fuzzy) }
  }
}

/// The open overview folds its search fields once, on the first nonempty query for a set of tabs.
struct TabOverviewSearchIndex {
  private var tabs: [TabItemState] = []
  private var fields: [[QuickPickField]] = []

  mutating func replaceTabs(_ tabs: [TabItemState]) {
    self.tabs = tabs
    fields = []
  }

  mutating func matches(_ text: String) -> [TabItemState] {
    let query = TabOverviewQuery(text)
    guard !query.isEmpty else { return tabs }
    if fields.count != tabs.count { fields = tabs.map(TabOverviewQuery.fields) }
    return tabs.indices.compactMap { query.matches(fields[$0]) ? tabs[$0] : nil }
  }
}

// MARK: - TabGridLayout

/// How the tab overview's grid fills its width, as Safari does: two columns on iPhone, three or
/// four on iPad, each card as wide as its share of the row within a minimum and a maximum.
nonisolated public enum TabGridLayout {
  /// Space around the grid and between its cards.
  public static let spacing: CGFloat = 16
  /// The narrowest a card may get before a row drops a column.
  public static let minimumCardWidth: CGFloat = 240
  /// The widest a card may get; wider windows center the grid.
  public static let maximumCardWidth: CGFloat = 400
  /// Columns kept however narrow or wide the window.
  public static let columnRange: ClosedRange<Int> = 2...4

  /// The number of columns for a grid `width` points wide (padding included).
  /// - Parameter width: The grid's width.
  /// - Returns: Between 2 and 4 columns.
  public static func columns(width: CGFloat) -> Int {
    let usable = width - spacing
    let fitting = Int((usable / (minimumCardWidth + spacing)).rounded(.down))
    return min(columnRange.upperBound, max(columnRange.lowerBound, fitting))
  }

  /// The width each card gets in a grid `width` points wide.
  /// - Parameter width: The grid's width.
  /// - Returns: The card width, at most ``maximumCardWidth``.
  public static func cardWidth(width: CGFloat) -> CGFloat {
    let count = CGFloat(columns(width: width))
    let share = (width - spacing * (count + 1)) / count
    return max(0, min(maximumCardWidth, share))
  }
}

// MARK: - MacTabOverviewRows

#if os(macOS)

  enum MacTabOverviewRow: Hashable {
    enum ID: Hashable, Sendable {
      case tab(String)
      case newTab, heading
      case closed(String)
      case reopen
    }

    case tab(TabItemState)
    case newTab, heading
    case closed(TabItemState)
    case reopen

    var id: ID {
      switch self {
      case .tab(let tab): .tab(tab.id)
      case .newTab: .newTab
      case .heading: .heading
      case .closed(let tab): .closed(tab.id)
      case .reopen: .reopen
      }
    }

    var title: String {
      switch self {
      case .tab(let tab), .closed(let tab): tab.displayTitle
      case .heading: String(localized: "Recently Closed")
      case .newTab: String(localized: "New Tab")
      case .reopen: String(localized: "Reopen Closed Tab")
      }
    }

    var identifier: String {
      switch self {
      case .tab(let tab): "tab-overview-row-\(tab.id)"
      case .newTab: "tab-overview-new"
      case .heading: "tab-overview-recently-closed"
      case .closed(let tab): "reopen-tab-\(tab.id)"
      case .reopen: "tab-overview-reopen"
      }
    }

    static func rows(matches: [TabItemState], closed: [TabItemState], canReopen: Bool) -> [Self] {
      var rows = matches.map(Self.tab)
      rows.append(.newTab)
      if canReopen, !closed.isEmpty {
        rows.append(.heading)
        // Restored histories can repeat an ID. Reopen resolves its newest occurrence.
        var seen: Set<String> = []
        for tab in closed where seen.insert(tab.id).inserted {
          rows.append(.closed(tab))
          if seen.count == 10 { break }
        }
        rows.append(.reopen)
      }
      return rows
    }

    @MainActor
    func activate(with actions: TabActions, dismiss: () -> Void) {
      switch self {
      case .tab(let tab): actions.select(tab.id)
      case .newTab: actions.newTab()
      case .closed(let tab):
        guard let reopen = actions.reopenTab else { return }
        reopen(tab.id)
      case .reopen:
        guard let reopen = actions.reopenClosed else { return }
        reopen()
      case .heading: return
      }
      dismiss()
    }
  }
#endif
