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
  func overviewTabs(matching query: String) -> [TabItemState] {
    let query = TabOverviewQuery(query)
    return query.isEmpty ? tabs : tabs.filter { query.matches(TabOverviewQuery.fields(for: $0)) }
  }

  @MainActor
  @discardableResult
  func reorder(_ source: String, onto target: String, using actions: TabActions) -> Bool {
    guard let index = overviewMoveIndex(for: source, onto: target) else { return false }
    actions.move(source, index)
    return true
  }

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

/// Searchable tab overview collection presented as a sheet or page.
public struct TabOverviewSheet {
  fileprivate let state: TabsState
  fileprivate let actions: TabActions
  fileprivate let dismiss: @MainActor () -> Void

  /// Creates the searchable tab overview sheet.
  public init(state: TabsState, actions: TabActions, dismiss: @escaping @MainActor () -> Void) {
    self.state = state
    self.actions = actions
    self.dismiss = dismiss
  }

  /// Creates the searchable tab collection.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let slot = NativeSlot(frame: .zero)
    update(slot, in: context)
    return slot
  }

  /// Updates the collection while preserving its search and selection.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    if let slot = view as? NativeSlot { mountOverview(in: slot, context: context) }
  }

  static func detail(_ tab: TabItemState) -> String {
    let pane = tab.paneNumber.map { "Pane \($0)" } ?? tab.pane.map { "\($0.label) pane" }
    return [pane, tab.status.label, tab.subtitle ?? tab.kind.label].compactMap(\.self).joined(
      separator: " \u{00B7} ")
  }

  func move(from source: IndexSet, to destination: Int) {
    if let move = Self.move(from: source, to: destination, visible: state.tabs, in: state.tabs) {
      actions.move(move.id, move.index)
    }
  }

  static func move(
    from source: IndexSet, to destination: Int, visible: [TabItemState], in tabs: [TabItemState]
  ) -> (id: String, index: Int)? {
    guard let first = source.first, visible.indices.contains(first) else { return nil }
    let moved = visible[first]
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

/// Tab-count toolbar button for widths without a visible tab strip.
public struct TabSwitcherButton {
  private let state: TabsState
  private let actions: TabActions

  /// Creates the tab switcher button.
  public init(state: TabsState, actions: TabActions) {
    self.state = state
    self.actions = actions
  }

  /// Creates a button that opens this window's tab overview.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let anchor = TabOverviewAnchor(frame: .zero)
    let button = ContentAction(label, symbol: symbol, iconOnly: true, in: context) {
      [weak anchor] in anchor?.open()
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
    view.subviews.compactMap { $0 as? TabOverviewAnchor }.first?.show(
      state: state, actions: actions, in: context)
    button.isEnabled = context.isEnabled
    button.setPresentation(symbol: symbol)
    button.configureAccessibility(label: label)
  }

  private var label: String { "Tabs (\(state.tabs.count))" }
  private var symbol: String { Self.symbol(count: state.tabs.count) }
  static func symbol(count: Int) -> String {
    (1...50).contains(count) ? "\(count).square" : "square.on.square"
  }
}

/// Opens a window's tab overview above its tabs.
@MainActor
public final class TabOverviewPresenter {
  /// Shows the overview; set by the owning window.
  public var open: (@MainActor () -> Void)?
  /// Creates a tab overview presenter.
  public init() {}
}

extension NativeViewContext {
  /// Window tab overview presenter, or `nil` to present locally from a switcher button.
  public var tabOverviewPresenter: TabOverviewPresenter? {
    get { self[TabOverviewPresenterOption.self] }
    set { self[TabOverviewPresenterOption.self] = newValue }
  }
  private enum TabOverviewPresenterOption: NativeContextKey {
    static let defaultValue: TabOverviewPresenter? = nil
  }
}

/// Window-owned presentation anchor that keeps the tab overview open when tabs close.
public struct TabOverviewPresentation {
  let isPresented: NativeValue<Bool>
  let state: TabsState
  let actions: TabActions

  /// Binds presentation to the window's state and current tab commands.
  public init(isPresented: NativeValue<Bool>, state: TabsState, actions: TabActions) {
    self.isPresented = isPresented
    self.state = state
    self.actions = actions
  }

  /// Creates a zero-size anchor for the presentation window.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let anchor = TabOverviewAnchor(frame: .zero)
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
  fileprivate var platformFallback: AnyObject?

  func show(state: TabsState, actions: TabActions, in context: NativeViewContext) {
    presenter = context.tabOverviewPresenter
    show(.init(isPresented: local, state: state, actions: actions), in: context)
  }

  func open() { if let open = presenter?.open { open() } else { local.value = true } }

  func show(_ model: TabOverviewPresentation, in context: NativeViewContext) {
    observation.bind {
      model.isPresented.value
    } update: { [weak self] presented in
      guard let self else { return }
      guard presented else {
        content = nil
        return
      }
      self.presentOverview(model, in: context) { model.isPresented.value = false }
    }
  }
}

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

/// Grid layout metrics for the mobile tab overview.
nonisolated public enum TabGridLayout {
  /// Space around the grid and between its cards.
  public static let spacing: CGFloat = 16
  /// Minimum card width before dropping a column.
  public static let minimumCardWidth: CGFloat = 240
  /// Maximum card width before centering the grid.
  public static let maximumCardWidth: CGFloat = 400
  /// Allowed column count range.
  public static let columnRange: ClosedRange<Int> = 2...4

  /// Returns the column count (2 to 4) for a grid of `width` points.
  public static func columns(width: CGFloat) -> Int {
    let fitting = Int(((width - spacing) / (minimumCardWidth + spacing)).rounded(.down))
    return min(columnRange.upperBound, max(columnRange.lowerBound, fitting))
  }

  /// Returns each card's width in a grid of `width` points, capped at ``maximumCardWidth``.
  public static func cardWidth(width: CGFloat) -> CGFloat {
    let count = CGFloat(columns(width: width))
    return max(0, min(maximumCardWidth, (width - spacing * (count + 1)) / count))
  }
}

#if os(macOS)
  extension TabOverviewSheet {
    fileprivate func mountOverview(in slot: NativeSlot, context: NativeViewContext) {
      slot.mount(
        MacTabOverviewCollection(state: state, actions: actions, dismiss: dismiss), in: context)
    }
  }

  extension TabOverviewAnchor {
    fileprivate func presentOverview(
      _ model: TabOverviewPresentation, in context: NativeViewContext,
      dismiss: @escaping @MainActor () -> Void
    ) {
      let overview = MacTabOverviewCollection(
        state: model.state, actions: model.actions, dismiss: dismiss)
      let panel = MacAttachedPanel(
        make: { _ in MacTabOverviewPanel(overview) },
        update: { panel, environment in
          overview.show(panel.overview, coordinator: panel.coordinator, environment: environment)
        }, dismissed: dismiss)
      mount(panel, in: context)
    }
  }

  final class MacTabOverviewPanel: NSPanel {
    let coordinator: MacTabOverviewCollection.Coordinator
    let overview: MacOverviewSheetContent

    init(_ source: MacTabOverviewCollection) {
      coordinator = source.makeCoordinator()
      overview = source.makeContent(coordinator: coordinator)
      super.init(
        contentRect: NSRect(origin: .zero, size: NSSize(width: 470, height: 420)),
        styleMask: [.titled, .docModalWindow], backing: .buffered, defer: false)
      isReleasedWhenClosed = false
      isRestorable = false
      contentView = overview
      overview.layoutNow()
      defaultButtonCell = overview.done.cell as? NSButtonCell
      initialFirstResponder = overview.search
    }

    override func cancelOperation(_ sender: Any?) { sheetParent?.endSheet(self) }
  }

  enum MacTabOverviewRow: Hashable {
    enum ID: Hashable, Sendable { case tab(String), newTab, heading, closed(String), reopen }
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
        var seen: Set<String> = []
        for tab in closed where seen.insert(tab.id).inserted {
          rows.append(.closed(tab))
          if seen.count == 10 { break }
        }
        rows.append(.reopen)
      }
      return rows
    }

    @MainActor func activate(with actions: TabActions, dismiss: () -> Void) {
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
#else
  extension TabOverviewSheet {
    fileprivate func mountOverview(in slot: NativeSlot, context: NativeViewContext) {
      slot.mount(TabGridOverview(state: state, actions: actions, dismiss: dismiss), in: context)
    }
  }

  extension TabOverviewAnchor {
    fileprivate func presentOverview(
      _ model: TabOverviewPresentation, in context: NativeViewContext,
      dismiss: @escaping @MainActor () -> Void
    ) {
      let fallback = (platformFallback as? TabPreviewCapture) ?? TabPreviewCapture()
      platformFallback = fallback
      mount(
        MobileTabOverviewPresentation(
          overview: TabGridOverview(state: model.state, actions: model.actions, dismiss: dismiss),
          fallback: fallback),
        in: context)
    }
  }

  extension TabGridOverview: NativeControlConfiguration {
    typealias Coordinator = Void
    typealias Control = MobileTabOverviewController
    func makeControl(context: Context) -> Control { Control() }
    func refresh(_ control: Control, context: Context) {
      control.show(self, environment: context.environment)
    }
  }
#endif
