public import Foundation
#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif
/// Section header representation for ``NativeListView``.
public nonisolated enum NativeListHeader: Equatable, Sendable {
  case title(String)
  case custom(reuseID: String, height: CGFloat? = nil)
}
/// Logical section of rows in a ``NativeListView``.
public nonisolated struct NativeListSection<SectionID: Hashable, RowID: Hashable>: Equatable {
  /// Stable section identity.
  public let id: SectionID
  /// Optional header above the section's rows.
  public let header: NativeListHeader?
  /// Optional footer caption below the section's rows.
  public let footer: String?
  /// Ordered row identifiers in this section.
  public let rows: [RowID]
  /// Creates a list section.
  public init(id: SectionID, header: NativeListHeader? = nil, footer: String? = nil, rows: [RowID]) {
    (self.id, self.header, self.footer, self.rows) = (id, header, footer, rows)
  }
}
extension NativeListSection: Sendable where SectionID: Sendable, RowID: Sendable {}
/// Scroll alignment used by ``NativeListView/reveal(_:position:)``.
public nonisolated enum NativeListRevealPosition: Equatable, Sendable { case nearest, top, center, bottom }
/// Selection cardinality policy for ``NativeListView``.
public nonisolated enum NativeListSelectionMode: Equatable, Sendable {
  case none, multiple
  case single(allowsEmpty: Bool = true)
}
/// Row selection highlight chrome.
public nonisolated enum NativeListHighlightStyle: Equatable, Sendable { case system, none }
/// Input trigger that activated a row.
public nonisolated enum NativeListActivationTrigger: Equatable, Sendable { case click, doubleClick, keyboard }
/// Payload describing a row activation event.
public nonisolated struct NativeListActivation: Equatable, Sendable {
  /// Input trigger that activated the row.
  public let trigger: NativeListActivationTrigger
  /// Whether the Command modifier was held during activation.
  public let commandModifier: Bool
  /// Creates an activation payload.
  public init(trigger: NativeListActivationTrigger, commandModifier: Bool = false) {
    (self.trigger, self.commandModifier) = (trigger, commandModifier)
  }
}
/// Pointer click activation policy.
public nonisolated enum NativeListActivationPolicy: Equatable, Sendable { case none, singleClick, doubleClick }
/// Platform table presentation style.
public nonisolated enum NativeListStyle: Equatable, Sendable { case plain, inset, insetGrouped }
/// Row sizing strategy for ``NativeListView``.
public enum NativeListRowHeight<RowID: Hashable> {
  case fixed(CGFloat)
  case measured(estimated: CGFloat, measure: @MainActor (RowID, CGFloat) -> CGFloat)
  case automatic(estimated: CGFloat)
}
/// Per-row presentation state passed to ``NativeListView/configureRow``.
public nonisolated struct NativeListRowState: Equatable, Sendable {
  /// Whether the row is selected.
  public let isSelected: Bool
  /// Whether the enclosing list is enabled.
  public let isEnabled: Bool
  /// Current row width in points.
  public let width: CGFloat
  /// Creates a row state snapshot.
  public init(isSelected: Bool, isEnabled: Bool, width: CGFloat) {
    (self.isSelected, self.isEnabled, self.width) = (isSelected, isEnabled, width)
  }
}
/// Keyboard event intercepted by ``NativeListView/onKeyDown``.
public nonisolated enum NativeListKey: Sendable, Equatable {
  // swiftlint:disable:next identifier_name
  case up, down, left, right, activate, escape
  case character(String)
}
/// Action entry for list context menus and swipe actions.
public struct NativeListAction {
  /// User-facing action title.
  public var title: String
  /// Optional SF Symbol name.
  public var symbol: String?
  /// Optional accessibility or UI identifier.
  public var identifier: String?
  /// Whether the action is destructive.
  public var isDestructive: Bool
  /// Whether the action can be invoked.
  public var isEnabled: Bool
  /// Inserts a separator before this entry in menus.
  public var separatorBefore: Bool
  /// Main-actor handler invoked when triggered.
  public var perform: @MainActor () -> Void
  /// Creates a list menu or swipe action.
  public init(
    title: String, symbol: String? = nil, identifier: String? = nil, isDestructive: Bool = false,
    isEnabled: Bool = true, separatorBefore: Bool = false, perform: @escaping @MainActor () -> Void
  ) {
    (self.title, self.symbol, self.identifier, self.isDestructive, self.isEnabled, self.separatorBefore, self.perform) = (
      title, symbol, identifier, isDestructive, isEnabled, separatorBefore, perform)
  }
  var menuItem: NativeMenuItem {
    NativeMenuItem(title: title, symbol: symbol, identifier: identifier, isEnabled: isEnabled, isDestructive: isDestructive, separatorBefore: separatorBefore, perform: perform)
  }
}
/// Cross-platform table list backed by `NSTableView` on macOS and `UITableView` on iOS.
@MainActor
public final class NativeListView<SectionID: Hashable, RowID: Hashable>: NativeLayoutView {
  #if os(macOS)
    /// Enclosing scroll view, or `nil` when ``scrolls`` is false.
    public let scrollView: NSScrollView?
    /// Underlying AppKit table view.
    public let tableView: NSTableView
    let listTable: NativeListNSTableView
    let column: NSTableColumn
    let (automaticBridge, explicitHeightBridge) = (MacTableBridge(), MacExplicitHeightTableBridge())
    enum FlatKey: Hashable { case titleHeader(SectionID), customHeader(SectionID, String), row(RowID), footer(SectionID) }
    enum FlatEntry { case header(SectionID, NativeListHeader), row(SectionID, RowID), footer(SectionID, String) }
    var entries: [FlatEntry] = []
    var entryKeys: [FlatKey] = []
    var rowToFlatIndex: [RowID: Int] = [:]
    private var allowsFirstResponder = true
    public override var acceptsFirstResponder: Bool {
      get { allowsFirstResponder }
      set { (allowsFirstResponder, listTable.canAcceptFirstResponder) = (newValue, newValue) }
    }
  #else
    /// Underlying UIKit table view.
    public let tableView: UITableView
    let listTable: NativeListUITableView
    let bridge = TouchTableBridge()
    var rowToIndexPath: [RowID: IndexPath] = [:]
    var doubleTapRecognizer: UITapGestureRecognizer?
    var lastLayoutWidth: CGFloat = 0
    /// Optional iOS hook constructing a custom `UITableViewCell`.
    public var makeUIKitCell: (@MainActor (UITableView, String) -> UITableViewCell)?
    /// Optional iOS hook configuring a `UITableViewCell` directly.
    public var configureUIKitCell: (@MainActor (UITableViewCell, RowID, NativeListRowState) -> Void)?
    /// Whether the list accepts keyboard focus where supported.
    public var acceptsFirstResponder = true { didSet { listTable.canAcceptFirstResponder = acceptsFirstResponder } }
  #endif
  /// Fixed table chrome style.
  public let style: NativeListStyle
  /// Whether the list owns scrolling internally.
  public let scrolls: Bool
  /// Whether macOS uses ``NativeInnerScrollView`` for nested gestures.
  public let nestedScrolling: Bool
  /// Current sections snapshot.
  public private(set) var sections: [NativeListSection<SectionID, RowID>] = []
  /// Currently selected row identifiers.
  public internal(set) var selection: Set<RowID> = []
  /// Preserves the top visible row anchor across structural diffs.
  public var preserveScrollAnchor = false
  /// Optional filter choosing eligible scroll-anchor rows.
  public var isAnchorCandidate: ((RowID) -> Bool)?
  /// Pins group headers to the top edge while scrolling on macOS.
  public var floatsGroupRows = false { didSet { syncMacTableFlags() } }
  /// Row sizing mode.
  public var rowHeight: NativeListRowHeight<RowID> { didSet { applyRowHeightMode() } }
  /// Default section header height.
  public var headerHeight: CGFloat?
  /// Maps a row ID to its cell reuse identifier.
  public var reuseID: ((RowID) -> String)?
  /// Creates a reusable row view for a reuse identifier.
  public var makeRow: @MainActor (String) -> NativeView
  /// Rebinds a row view to its current row ID and state.
  public var configureRow: @MainActor (NativeView, RowID, NativeListRowState) -> Void
  /// Optional factory for custom section headers.
  public var makeHeader: (@MainActor (String) -> NativeView)?
  /// Optional binder for custom section headers.
  public var configureHeader: (@MainActor (NativeView, SectionID) -> Void)?
  /// Selection cardinality policy.
  public var selectionMode: NativeListSelectionMode = .none { didSet { if selectionMode != oldValue { applySelectionPolicy() } } }
  /// Row selection highlight style.
  public var highlightStyle: NativeListHighlightStyle = .system { didSet { if highlightStyle != oldValue { applyHighlightStyle() } } }
  /// Optional per-row selectability filter.
  public var canSelect: ((RowID) -> Bool)?
  /// Invoked when user interaction changes selection.
  public var onSelectionChanged: ((Set<RowID>) -> Void)?
  /// Pointer click activation policy.
  public var activationPolicy: NativeListActivationPolicy = .none { didSet { syncActivationPolicy() } }
  /// Activates the selected row on Return / Enter.
  public var activatesOnReturn = false
  /// Activates the selected row on Space.
  public var activatesOnSpace = false
  /// Invoked when a row is activated.
  public var onActivate: ((RowID, NativeListActivation) -> Void)?
  /// Optional keyboard interceptor; return `true` to consume.
  public var onKeyDown: ((NativeListKey) -> Bool)?
  /// Allows embedded controls inside rows to take focus on macOS.
  public var allowsInnerControlFocus = false { didSet { syncMacTableFlags() } }
  /// Type-ahead selection string provider on macOS.
  public var typeSelectString: ((RowID) -> String?)?
  /// Context menu actions for a row.
  public var contextMenu: ((RowID) -> [NativeListAction])?
  /// Context menu actions for a section header.
  public var sectionContextMenu: ((SectionID) -> [NativeListAction])?
  /// Trailing-edge swipe actions for a row.
  public var trailingSwipeActions: ((RowID) -> [NativeListAction])?
  /// Leading-edge swipe actions for a row.
  public var leadingSwipeActions: ((RowID) -> [NativeListAction])?
  /// Shows horizontal separator lines between rows.
  public var showsSeparators = false { didSet { applySeparators() } }
  /// Enables alternating row background fills on macOS.
  public var usesAlternatingRowBackgrounds = false { didSet { syncMacTableFlags() } }
  /// Inter-cell spacing applied on macOS.
  public var intercellSpacing: CGSize = .zero { didSet { syncMacTableFlags() } }
  /// Insets around scrollable content.
  public var contentInsets: ContentInsets = .zero { didSet { applyContentInsets() } }
  /// Optional maximum height when measured inside an enclosing layout.
  public var maximumHeight: CGFloat? { didSet { if maximumHeight != oldValue { invalidateMeasurement() } } }
  /// Placeholder view shown when all sections have zero rows.
  public var emptyView: NativeView? {
    didSet {
      guard emptyView !== oldValue else { return }
      oldValue?.removeFromSuperview()
      if let emptyView { addSubview(emptyView) }
      syncEmptyState()
      requestLayout()
    }
  }
  /// Invoked when a row view is displayed.
  public var onRowDisplayed: ((RowID) -> Void)?
  /// Invoked for visible row views when the list width changes.
  public var onWidthChanged: ((NativeView, CGFloat) -> Void)?
  /// Enables or disables interaction across the list.
  public var isEnabled = true {
    didSet {
      guard isEnabled != oldValue else { return }
      syncEnabledState()
      reconfigureVisible()
    }
  }
  var isUpdatingSelection = false
  var pendingReveal: (id: RowID, position: NativeListRevealPosition)?
  /// Creates a native table-backed list view.
  public init(
    style: NativeListStyle = .plain, scrolls: Bool = true, nestedScrolling: Bool = false,
    rowHeight: NativeListRowHeight<RowID> = .automatic(estimated: 44),
    makeRow: @escaping @MainActor (String) -> NativeView = { _ in NativeView(frame: .zero) },
    configureRow: @escaping @MainActor (NativeView, RowID, NativeListRowState) -> Void = { _, _, _ in }
  ) {
    (self.style, self.scrolls, self.nestedScrolling, self.rowHeight, self.makeRow, self.configureRow) = (
      style, scrolls, nestedScrolling, rowHeight, makeRow, configureRow)
    #if os(macOS)
      let (table, tableColumn) = (NativeListNSTableView(), NSTableColumn(identifier: .init("column")))
      (tableColumn.minWidth, tableColumn.resizingMask) = (0, .autoresizingMask)
      table.addTableColumn(tableColumn)
      (table.columnAutoresizingStyle, table.headerView, table.backgroundColor, table.rowSizeStyle, table.intercellSpacing, table.style) = (
        .uniformColumnAutoresizingStyle, nil, .clear, .custom, .zero, style == .plain ? .plain : .inset)
      (listTable, tableView, column) = (table, table, tableColumn)
      if scrolls {
        let scroller: NSScrollView = nestedScrolling ? NativeInnerScrollView() : NSScrollView()
        (scroller.drawsBackground, scroller.contentView.drawsBackground, scroller.hasVerticalScroller, scroller.autohidesScrollers, scroller.documentView) = (
          false, false, true, true, table)
        scrollView = scroller
      } else { scrollView = nil }
    #else
      let table = NativeListUITableView(frame: .zero, style: style == .plain ? .plain : .insetGrouped)
      (table.isScrollEnabled, table.backgroundColor, table.sectionHeaderTopPadding, table.tableFooterView, table.selfSizingInvalidation) = (
        scrolls, .clear, 0, UIView(frame: .zero), .enabledIncludingConstraints)
      (listTable, tableView) = (table, table)
    #endif
    super.init(frame: .zero)
    finishPlatformSetup()
    applyRowHeightMode()
    applySelectionPolicy()
    applyHighlightStyle()
    applySeparators()
    applyContentInsets()
  }
  /// Applies a sectioned snapshot using minimal diffs and rebinds visible rows.
  public func apply(sections next: [NativeListSection<SectionID, RowID>], forceReload: Bool = false) {
    let previous = sections
    sections = next
    applyPlatformSections(from: previous, to: next, forceReload: forceReload)
    syncPlatformSelection()
    reconfigureVisible()
    syncEmptyState()
    invalidateSelfSizingIfNeeded()
    flushPendingReveal()
  }
  /// Replaces ``selection`` without firing ``onSelectionChanged``.
  public func setSelection(_ next: Set<RowID>) {
    let previous = selection
    guard previous != next else { return }
    selection = next
    syncPlatformSelection()
    reconfigureRows(previous.symmetricDifference(next))
  }
  /// Moves selection by `delta` selectable rows and reveals the newly selected row.
  @discardableResult
  public func moveSelection(by delta: Int) -> RowID? {
    guard isEnabled else { return nil }
    let selectable = sections.flatMap(\.rows).filter { canSelect?($0) ?? true }
    guard !selectable.isEmpty else { return nil }
    let nextIndex =
      if let current = selectable.firstIndex(where: { selection.contains($0) }) { min(selectable.count - 1, max(0, current + delta)) }
      else if delta >= 0 { min(selectable.count - 1, max(0, delta - 1)) }
      else { max(0, selectable.count + delta) }
    let (target, next) = (selectable[nextIndex], Set([selectable[nextIndex]]))
    let changed = selection != next
    setSelection(next)
    reveal(target, position: .nearest)
    if changed { onSelectionChanged?(next) }
    return target
  }
  /// Frame of `id` in table coordinates, or `nil` when absent.
  public func rowRect(for id: RowID) -> CGRect? {
    #if os(macOS)
      rowToFlatIndex[id].map { tableView.rect(ofRow: $0) }
    #else
      rowToIndexPath[id].map { tableView.rectForRow(at: $0) }
    #endif
  }
  /// Currently mounted row view for `id`, if visible.
  public func visibleRowView(for id: RowID) -> NativeView? {
    #if os(macOS)
      rowToFlatIndex[id].flatMap { tableView.view(atColumn: 0, row: $0, makeIfNecessary: false) }
    #else
      rowToIndexPath[id].flatMap { tableView.cellForRow(at: $0) }.map { ($0 as? NativeListHostCell)?.content ?? $0 }
    #endif
  }
  /// Rebinds all visible row views in place.
  public func reconfigureVisible() { reconfigureVisiblePlatform() }
  /// Recalculates heights for all rows.
  public func invalidateRowHeights() { invalidateAllRowHeightsPlatform() }
  /// Recalculates heights for the specified row identifiers.
  public func invalidateRowHeights(_ ids: Set<RowID>) { invalidateRowHeightsPlatform(ids) }
  /// Scrolls to reveal `id` at `position`, deferring until viewport height is positive.
  public func reveal(_ id: RowID, position: NativeListRevealPosition = .nearest) { revealPlatform(id, position: position) }
  /// Scrolls immediately to the top of the list.
  public func scrollToTop() {
    #if os(macOS)
      if let scrollView { scrollMac(toY: -scrollView.contentInsets.top) }
    #else
      tableView.setContentOffset(CGPoint(x: 0, y: -tableView.adjustedContentInset.top), animated: false)
    #endif
  }
  /// Scrolls immediately to the bottom of the list.
  public func scrollToBottom() {
    #if os(macOS)
      guard let scrollView else { return }
      scrollMac(toY: max(0, tableView.bounds.height - scrollView.contentView.bounds.height + scrollView.contentInsets.bottom))
    #else
      let bottom = tableView.contentSize.height - tableView.bounds.height + tableView.adjustedContentInset.bottom
      tableView.setContentOffset(CGPoint(x: 0, y: max(-tableView.adjustedContentInset.top, bottom)), animated: false)
    #endif
  }
  /// Requests keyboard focus for the list.
  public func requestFocus() { if acceptsFirstResponder && isEnabled { tableView.focusKeyboard() } }
  public override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? bounds.width
    guard !scrolls || maximumHeight != nil || limit.height == nil else { return CGSize(width: width, height: limit.height ?? bounds.height) }
    let naturalHeight = measureTotalHeight(for: width)
    let capped = min(maximumHeight ?? naturalHeight, naturalHeight)
    return CGSize(width: width, height: min(limit.height ?? capped, capped))
  }
  public override func arrange(in rect: CGRect) {
    arrangePlatform(in: rect)
    emptyView?.place(in: rect)
    flushPendingReveal()
  }
  func commitUserSelection(_ next: Set<RowID>) {
    let previous = selection
    selection = next
    reconfigureRows(previous.symmetricDifference(next))
    if previous != next { onSelectionChanged?(next) }
  }
  func activateSelectedRow(preferred: RowID? = nil, trigger: NativeListActivationTrigger = .keyboard, command: Bool) -> Bool {
    guard isEnabled, let target = preferred ?? firstSelectedRow() else { return false }
    onActivate?(target, NativeListActivation(trigger: trigger, commandModifier: command))
    return true
  }
  func invalidateSelfSizingIfNeeded() { if !scrolls || maximumHeight != nil { invalidateMeasurement() } }
  func rowState(for id: RowID, width: CGFloat) -> NativeListRowState {
    NativeListRowState(isSelected: selection.contains(id), isEnabled: isEnabled, width: width)
  }
  func resolvedHeaderHeight(_ header: NativeListHeader, fallback: CGFloat) -> CGFloat {
    switch header {
    case .title: headerHeight ?? fallback
    case .custom(_, let height): height ?? headerHeight ?? fallback
    }
  }
  func resolvedRowHeight(for id: RowID, width: CGFloat) -> CGFloat {
    switch rowHeight {
    case .fixed(let height): height
    case .measured(let estimated, let measure): width > 0 ? max(1, measure(id, width)) : estimated
    case .automatic(let estimated): estimated
    }
  }
  #if os(macOS)
    func resolvedEdgeInsets() -> NSEdgeInsets {
      let rtl = isLayoutRightToLeft
      return NSEdgeInsets(top: contentInsets.top, left: rtl ? contentInsets.trailing : contentInsets.leading, bottom: contentInsets.bottom, right: rtl ? contentInsets.leading : contentInsets.trailing)
    }
  #else
    func resolvedEdgeInsets() -> UIEdgeInsets {
      let rtl = isLayoutRightToLeft
      return UIEdgeInsets(top: contentInsets.top, left: rtl ? contentInsets.trailing : contentInsets.leading, bottom: contentInsets.bottom, right: rtl ? contentInsets.leading : contentInsets.trailing)
    }
  #endif
  func handleKeyDown(_ key: NativeListKey) -> Bool { isEnabled ? (onKeyDown?(key) ?? false) : false }
  func firstSelectedRow() -> RowID? { sections.flatMap(\.rows).first { selection.contains($0) } }
  private func syncEmptyState() { emptyView?.isHidden = !sections.allSatisfy { $0.rows.isEmpty } }
  func flushPendingReveal() {
    if let pending = pendingReveal, platformViewportHeight > 0 { reveal(pending.id, position: pending.position) }
  }
}
extension NativeListView where SectionID == Int {
  /// Applies a flat list of rows without section headers or footers.
  public func apply(rows: [RowID], forceReload: Bool = false) {
    apply(sections: rows.isEmpty ? [] : [NativeListSection<Int, RowID>(id: 0, rows: rows)], forceReload: forceReload)
  }
}
