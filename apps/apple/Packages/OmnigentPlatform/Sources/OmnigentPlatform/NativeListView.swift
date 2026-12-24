public import Foundation

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

// MARK: - Supporting Types

/// Section header representation for ``NativeListView``.
public nonisolated enum NativeListHeader: Equatable, Sendable {
  case title(String)
  case custom(reuseID: String, height: CGFloat? = nil)
}

/// One logical section of rows in a ``NativeListView``.
public nonisolated struct NativeListSection<SectionID: Hashable, RowID: Hashable>: Equatable {
  /// Stable section identity.
  public let id: SectionID
  /// Optional header displayed above the section's rows.
  public let header: NativeListHeader?
  /// Optional footer caption displayed below the section's rows.
  public let footer: String?
  /// Ordered row identifiers belonging to this section.
  public let rows: [RowID]

  /// Creates a list section.
  public init(
    id: SectionID, header: NativeListHeader? = nil, footer: String? = nil, rows: [RowID]
  ) {
    self.id = id
    self.header = header
    self.footer = footer
    self.rows = rows
  }
}

extension NativeListSection: Sendable where SectionID: Sendable, RowID: Sendable {}

/// Scroll alignment used by ``NativeListView/reveal(_:position:)``.
public nonisolated enum NativeListRevealPosition: Equatable, Sendable {
  case nearest
  case top
  case center
  case bottom
}

/// Selection policy enforced by ``NativeListView``.
public nonisolated enum NativeListSelectionMode: Equatable, Sendable {
  case none
  case single(allowsEmpty: Bool = true)
  case multiple
}

/// System or custom row selection highlight treatment.
public nonisolated enum NativeListHighlightStyle: Equatable, Sendable {
  case system
  case none
}

/// Input mechanism that triggered a row activation.
public nonisolated enum NativeListActivationTrigger: Equatable, Sendable {
  case click
  case doubleClick
  case keyboard
}

/// Details of a row activation event.
public nonisolated struct NativeListActivation: Equatable, Sendable {
  /// Input trigger that activated the row.
  public let trigger: NativeListActivationTrigger
  /// Whether the Command modifier was held during activation.
  public let commandModifier: Bool

  /// Creates a row activation payload.
  public init(trigger: NativeListActivationTrigger, commandModifier: Bool = false) {
    self.trigger = trigger
    self.commandModifier = commandModifier
  }
}

/// Pointer activation trigger policy.
public nonisolated enum NativeListActivationPolicy: Equatable, Sendable {
  case none
  case singleClick
  case doubleClick
}

/// Platform table presentation chrome.
public nonisolated enum NativeListStyle: Equatable, Sendable {
  case plain
  case inset
  case insetGrouped
}

/// Row sizing strategy for ``NativeListView``.
public enum NativeListRowHeight<RowID: Hashable> {
  case fixed(CGFloat)
  case measured(estimated: CGFloat, measure: @MainActor (RowID, CGFloat) -> CGFloat)
  case automatic(estimated: CGFloat)
}

/// Per-row presentation state passed to ``NativeListView/configureRow``.
public nonisolated struct NativeListRowState: Equatable, Sendable {
  /// Whether the row is currently selected.
  public let isSelected: Bool
  /// Whether the enclosing list accepts interaction.
  public let isEnabled: Bool
  /// Current row width in points.
  public let width: CGFloat

  /// Creates a row presentation state snapshot.
  public init(isSelected: Bool, isEnabled: Bool, width: CGFloat) {
    self.isSelected = isSelected
    self.isEnabled = isEnabled
    self.width = width
  }
}

/// Keyboard event intercepted by ``NativeListView/onKeyDown``.
public nonisolated enum NativeListKey: Sendable, Equatable {
  case up
  case down
  case left
  case right
  case activate
  case escape
  case character(String)
}

/// Action entry for list context menus and swipe actions.
public struct NativeListAction {
  /// User-facing action title.
  public var title: String
  /// Optional SF Symbol name.
  public var symbol: String?
  /// Optional accessibility / UI identifier.
  public var identifier: String?
  /// Marks the action as destructive.
  public var isDestructive: Bool
  /// Whether the action can be invoked.
  public var isEnabled: Bool
  /// Inserts a visual separator immediately before this item in menus.
  public var separatorBefore: Bool
  /// Main-actor closure executed when the action runs.
  public var perform: @MainActor () -> Void

  /// Creates a list menu or swipe action.
  public init(
    title: String, symbol: String? = nil, identifier: String? = nil, isDestructive: Bool = false,
    isEnabled: Bool = true, separatorBefore: Bool = false,
    perform: @escaping @MainActor () -> Void
  ) {
    self.title = title
    self.symbol = symbol
    self.identifier = identifier
    self.isDestructive = isDestructive
    self.isEnabled = isEnabled
    self.separatorBefore = separatorBefore
    self.perform = perform
  }
}

// MARK: - NativeListView

/// Cross-platform table list backed directly by `NSTableView` on macOS and `UITableView` on iOS.
@MainActor
public final class NativeListView<SectionID: Hashable, RowID: Hashable>: NativeLayoutView {
  #if os(macOS)
    /// Enclosing scroll view, or `nil` when ``scrolls`` is false.
    public let scrollView: NSScrollView?
    /// Underlying AppKit table view escape hatch.
    public let tableView: NSTableView
    let listTable: NativeListNSTableView
    let column: NSTableColumn
    let automaticBridge = MacTableBridge()
    let explicitHeightBridge = MacExplicitHeightTableBridge()
    enum FlatKey: Hashable {
      case titleHeader(SectionID)
      case customHeader(SectionID, String)
      case row(RowID)
      case footer(SectionID)
    }
    enum FlatEntry {
      case header(SectionID, NativeListHeader)
      case row(SectionID, RowID)
      case footer(SectionID, String)
    }
    var entries: [FlatEntry] = []
    var entryKeys: [FlatKey] = []
    var rowToFlatIndex: [RowID: Int] = [:]
  #else
    /// Underlying UIKit table view escape hatch.
    public let tableView: UITableView
    let listTable: NativeListUITableView
    let bridge = TouchTableBridge()
    var rowToIndexPath: [RowID: IndexPath] = [:]
    var doubleTapRecognizer: UITapGestureRecognizer?
    var lastLayoutWidth: CGFloat = 0
  #endif

  /// Fixed table chrome style.
  public let style: NativeListStyle
  /// Whether the list owns scrolling internally.
  public let scrolls: Bool
  /// Whether macOS uses ``NativeInnerScrollView`` for nested gesture routing.
  public let nestedScrolling: Bool

  /// Current sections snapshot applied to the table.
  public private(set) var sections: [NativeListSection<SectionID, RowID>] = []
  /// Current selected row identifiers.
  public internal(set) var selection: Set<RowID> = []

  // MARK: Configuration properties

  /// Preserves the top visible row position across structural diffs.
  public var preserveScrollAnchor = false
  /// Optional filter selecting which rows may serve as scroll anchors.
  public var isAnchorCandidate: ((RowID) -> Bool)?

  /// Pins group/section headers to the top edge while scrolling.
  public var floatsGroupRows = false {
    didSet {
      #if os(macOS)
        tableView.floatsGroupRows = floatsGroupRows
      #endif
    }
  }

  /// Row sizing mode (fixed, measured callback, or automatic).
  public var rowHeight: NativeListRowHeight<RowID> {
    didSet { applyRowHeightMode() }
  }

  /// Default height for section headers when not overridden by `.custom(..., height:)`.
  public var headerHeight: CGFloat?

  /// Maps a row ID to a cell reuse identifier (defaults to `"row"`).
  public var reuseID: ((RowID) -> String)?
  /// Creates a reusable row view for a reuse identifier.
  public var makeRow: @MainActor (String) -> NativeView
  /// Rebinds a row view to the current row ID and state.
  public var configureRow: @MainActor (NativeView, RowID, NativeListRowState) -> Void
  /// Optional factory for `.custom` section header views.
  public var makeHeader: (@MainActor (String) -> NativeView)?
  /// Optional binder for `.custom` section header views.
  public var configureHeader: (@MainActor (NativeView, SectionID) -> Void)?

  #if os(iOS)
    /// Optional iOS hook to construct a native `UITableViewCell` (e.g., `UIListContentConfiguration`).
    public var makeUIKitCell: (@MainActor (UITableView, String) -> UITableViewCell)?
    /// Optional iOS hook to configure a native `UITableViewCell` directly.
    public var configureUIKitCell:
      (@MainActor (UITableViewCell, RowID, NativeListRowState) -> Void)?
  #endif

  /// Selection cardinality policy.
  public var selectionMode: NativeListSelectionMode = .none {
    didSet {
      if selectionMode != oldValue { applySelectionPolicy() }
    }
  }

  /// System or none selection highlight style.
  public var highlightStyle: NativeListHighlightStyle = .system {
    didSet {
      if highlightStyle != oldValue { applyHighlightStyle() }
    }
  }

  /// Optional per-row selectability filter.
  public var canSelect: ((RowID) -> Bool)?
  /// Fired when user interaction changes selection (suppressed during programmatic updates).
  public var onSelectionChanged: ((Set<RowID>) -> Void)?

  /// Pointer activation policy.
  public var activationPolicy: NativeListActivationPolicy = .none {
    didSet {
      #if os(iOS)
        applySelectionPolicy()
        syncDoubleTapGesture()
      #endif
    }
  }
  /// Activates the selected row on Return / Enter.
  public var activatesOnReturn = false
  /// Activates the selected row on Space.
  public var activatesOnSpace = false
  /// Fired when a row is activated via pointer or keyboard.
  public var onActivate: ((RowID, NativeListActivation) -> Void)?
  /// Optional keyboard interceptor; return `true` to consume the key event.
  public var onKeyDown: ((NativeListKey) -> Bool)?

  #if os(macOS)
    private var allowsFirstResponder = true
    /// Controls whether the table view accepts first responder status.
    public override var acceptsFirstResponder: Bool {
      get { allowsFirstResponder }
      set {
        allowsFirstResponder = newValue
        listTable.canAcceptFirstResponder = newValue
      }
    }
  #else
    /// Controls whether the list accepts keyboard focus where supported.
    public var acceptsFirstResponder = true {
      didSet { listTable.canAcceptFirstResponder = acceptsFirstResponder }
    }
  #endif

  /// Allows embedded controls (buttons, text fields) inside rows to take focus on macOS.
  public var allowsInnerControlFocus = false {
    didSet {
      #if os(macOS)
        listTable.allowsInnerControlFocus = allowsInnerControlFocus
      #endif
    }
  }

  /// Type-ahead selection string provider on macOS.
  public var typeSelectString: ((RowID) -> String?)?

  /// Context menu items for a data row.
  public var contextMenu: ((RowID) -> [NativeListAction])?
  /// Context menu items for a section header.
  public var sectionContextMenu: ((SectionID) -> [NativeListAction])?
  /// Trailing-edge swipe actions for a data row.
  public var trailingSwipeActions: ((RowID) -> [NativeListAction])?
  /// Leading-edge swipe actions for a data row.
  public var leadingSwipeActions: ((RowID) -> [NativeListAction])?

  /// Shows horizontal separator lines between rows.
  public var showsSeparators = false {
    didSet { applySeparators() }
  }

  /// Enables alternating row background fills on macOS.
  public var usesAlternatingRowBackgrounds = false {
    didSet {
      #if os(macOS)
        tableView.usesAlternatingRowBackgroundColors = usesAlternatingRowBackgrounds
      #endif
    }
  }

  /// Inter-cell spacing applied on macOS.
  public var intercellSpacing: CGSize = .zero {
    didSet {
      #if os(macOS)
        tableView.intercellSpacing = intercellSpacing
      #endif
    }
  }

  /// Insets around scrollable content.
  public var contentInsets: ContentInsets = .zero {
    didSet { applyContentInsets() }
  }

  /// Optional maximum height when measuring inside an enclosing stack.
  public var maximumHeight: CGFloat? {
    didSet { if maximumHeight != oldValue { invalidateMeasurement() } }
  }

  /// Placeholder view shown over the table when all sections contain zero rows.
  public var emptyView: NativeView? {
    didSet {
      guard emptyView !== oldValue else { return }
      oldValue?.removeFromSuperview()
      if let emptyView { addSubview(emptyView) }
      syncEmptyState()
      requestLayout()
    }
  }

  /// Fired when a row view is displayed/added to the table.
  public var onRowDisplayed: ((RowID) -> Void)?
  /// Fired for each visible row view when the column/table width changes.
  public var onWidthChanged: ((NativeView, CGFloat) -> Void)?

  /// Enables or disables interaction across the list and propagates to ``NativeListRowState``.
  public var isEnabled = true {
    didSet {
      guard isEnabled != oldValue else { return }
      #if os(macOS)
        tableView.isEnabled = isEnabled
      #else
        applySelectionPolicy()
      #endif
      reconfigureVisible()
    }
  }

  var isUpdatingSelection = false
  private var pendingReveal: (id: RowID, position: NativeListRevealPosition)?

  // MARK: Initializer

  /// Creates a native table-backed list view.
  public init(
    style: NativeListStyle = .plain,
    scrolls: Bool = true,
    nestedScrolling: Bool = false,
    rowHeight: NativeListRowHeight<RowID> = .automatic(estimated: 44),
    makeRow: @escaping @MainActor (String) -> NativeView = { _ in NativeView(frame: .zero) },
    configureRow: @escaping @MainActor (NativeView, RowID, NativeListRowState) -> Void = {
      _, _, _ in
    }
  ) {
    self.style = style
    self.scrolls = scrolls
    self.nestedScrolling = nestedScrolling
    self.rowHeight = rowHeight
    self.makeRow = makeRow
    self.configureRow = configureRow

    #if os(macOS)
      let table = NativeListNSTableView()
      let tableColumn = NSTableColumn(identifier: .init("column"))
      tableColumn.minWidth = 0
      tableColumn.resizingMask = .autoresizingMask
      table.addTableColumn(tableColumn)
      table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
      table.headerView = nil
      table.backgroundColor = .clear
      table.rowSizeStyle = .custom
      table.intercellSpacing = .zero
      table.style = style == .plain ? .plain : .inset
      listTable = table
      tableView = table
      column = tableColumn
      if scrolls {
        let scroller: NSScrollView = nestedScrolling ? NativeInnerScrollView() : NSScrollView()
        scroller.drawsBackground = false
        scroller.contentView.drawsBackground = false
        scroller.hasVerticalScroller = true
        scroller.autohidesScrollers = true
        scroller.documentView = table
        scrollView = scroller
      } else {
        scrollView = nil
      }
    #else
      let uiStyle: UITableView.Style = style == .plain ? .plain : .insetGrouped
      let table = NativeListUITableView(frame: .zero, style: uiStyle)
      table.isScrollEnabled = scrolls
      table.backgroundColor = .clear
      table.tableFooterView = UIView(frame: .zero)
      table.sectionHeaderTopPadding = 0
      table.selfSizingInvalidation = .enabledIncludingConstraints
      listTable = table
      tableView = table
    #endif

    super.init(frame: .zero)

    #if os(macOS)
      automaticBridge.owner = self
      explicitHeightBridge.owner = self
      listTable.owner = self
      tableView.dataSource = automaticBridge
      tableView.delegate = activeMacBridge
      tableView.target = automaticBridge
      tableView.action = #selector(MacTableBridge.handleSingleClick)
      tableView.doubleAction = #selector(MacTableBridge.handleDoubleClick)
      addSubview(scrollView ?? tableView)
    #else
      bridge.owner = self
      listTable.owner = self
      tableView.dataSource = bridge
      tableView.delegate = bridge
      addSubview(tableView)
    #endif

    applyRowHeightMode()
    applySelectionPolicy()
    applyHighlightStyle()
    applySeparators()
    applyContentInsets()
  }

  // MARK: Data Updates

  /// Applies a sectioned snapshot using minimal diff updates and rebinds visible rows in place.
  public func apply(
    sections next: [NativeListSection<SectionID, RowID>], forceReload: Bool = false
  ) {
    let previous = sections
    sections = next

    #if os(macOS)
      applyMac(from: previous, to: next, forceReload: forceReload)
    #else
      applyTouch(from: previous, to: next, forceReload: forceReload)
    #endif

    syncPlatformSelection()
    reconfigureVisible()
    syncEmptyState()
    if !scrolls || maximumHeight != nil { invalidateMeasurement() }
    flushPendingReveal()
  }

  /// Replaces the selected row IDs without emitting ``onSelectionChanged``.
  public func setSelection(_ next: Set<RowID>) {
    let previous = selection
    guard previous != next else { return }
    selection = next
    syncPlatformSelection()
    reconfigureRows(previous.symmetricDifference(next))
  }

  // MARK: Geometry & Helpers

  /// Frame of `id` in table view coordinates, or `nil` if not present.
  public func rowRect(for id: RowID) -> CGRect? {
    #if os(macOS)
      guard let index = rowToFlatIndex[id] else { return nil }
      return tableView.rect(ofRow: index)
    #else
      guard let path = rowToIndexPath[id] else { return nil }
      return tableView.rectForRow(at: path)
    #endif
  }

  /// Returns the currently mounted row view for `id`, if visible.
  public func visibleRowView(for id: RowID) -> NativeView? {
    #if os(macOS)
      guard let index = rowToFlatIndex[id] else { return nil }
      return tableView.view(atColumn: 0, row: index, makeIfNecessary: false)
    #else
      guard let path = rowToIndexPath[id], let cell = tableView.cellForRow(at: path) else {
        return nil
      }
      return (cell as? NativeListHostCell)?.content ?? cell
    #endif
  }

  /// Rebinds all currently visible row and custom header views in place.
  public func reconfigureVisible() {
    #if os(macOS)
      let width = currentColumnWidth
      tableView.enumerateAvailableRowViews { [self] rowView, index in
        guard entries.indices.contains(index),
          let view = rowView.view(atColumn: 0) as? NSView
        else { return }
        switch entries[index] {
        case .row(_, let id):
          configureRow(view, id, rowState(for: id, width: width))
        case .header(let sectionID, .custom):
          configureHeader?(view, sectionID)
        case .header(_, .title(let text)):
          (view as? NSTextField)?.stringValue = text
        case .footer(_, let text):
          (view as? NSTextField)?.stringValue = text
        }
      }
    #else
      let width = tableView.bounds.width
      for cell in tableView.visibleCells {
        guard let path = tableView.indexPath(for: cell), let id = rowID(at: path) else { continue }
        let state = rowState(for: id, width: width)
        if let configureUIKitCell {
          configureUIKitCell(cell, id, state)
        } else if let host = cell as? NativeListHostCell {
          configureRow(host.content, id, state)
        }
      }
    #endif
  }

  /// Recalculates heights for all rows in the list.
  public func invalidateRowHeights() {
    #if os(macOS)
      let indexes = IndexSet(integersIn: 0..<tableView.numberOfRows)
      guard !indexes.isEmpty else { return }
      noteMacRowHeightsChanged(indexes)
    #else
      UIView.performWithoutAnimation {
        tableView.beginUpdates()
        tableView.endUpdates()
      }
    #endif
    if !scrolls || maximumHeight != nil { invalidateMeasurement() }
  }

  /// Recalculates heights for the specified row identifiers.
  public func invalidateRowHeights(_ ids: Set<RowID>) {
    guard !ids.isEmpty else { return }
    #if os(macOS)
      var indexes = IndexSet()
      for id in ids {
        if let index = rowToFlatIndex[id] { indexes.insert(index) }
      }
      guard !indexes.isEmpty else { return }
      noteMacRowHeightsChanged(indexes)
    #else
      UIView.performWithoutAnimation {
        tableView.beginUpdates()
        tableView.endUpdates()
      }
    #endif
    if !scrolls || maximumHeight != nil { invalidateMeasurement() }
  }

  /// Scrolls to reveal `id` at `position`, deferring automatically if the viewport has zero height.
  public func reveal(_ id: RowID, position: NativeListRevealPosition = .nearest) {
    #if os(macOS)
      guard let index = rowToFlatIndex[id] else { return }
      let viewportHeight = scrollView?.contentSize.height ?? bounds.height
      guard viewportHeight > 0, index < tableView.numberOfRows else {
        pendingReveal = (id, position)
        return
      }
      pendingReveal = nil
      if position == .nearest || scrollView == nil {
        tableView.scrollRowToVisible(index)
        return
      }
      guard let scrollView else { return }
      let clip = scrollView.contentView
      let rowRect = tableView.rect(ofRow: index)
      var target = clip.bounds
      switch position {
      case .nearest: break
      case .top: target.origin.y = rowRect.minY
      case .center: target.origin.y = rowRect.midY - target.height / 2
      case .bottom: target.origin.y = rowRect.maxY - target.height
      }
      let constrained = clip.constrainBoundsRect(target).origin
      clip.scroll(to: constrained)
      scrollView.reflectScrolledClipView(clip)
    #else
      guard let path = rowToIndexPath[id] else { return }
      guard tableView.bounds.height > 0 else {
        pendingReveal = (id, position)
        return
      }
      pendingReveal = nil
      let scrollPosition: UITableView.ScrollPosition =
        switch position {
        case .nearest: .none
        case .top: .top
        case .center: .middle
        case .bottom: .bottom
        }
      tableView.scrollToRow(at: path, at: scrollPosition, animated: false)
    #endif
  }

  /// Moves selection by `delta` selectable rows, revealing the target and notifying ``onSelectionChanged``.
  @discardableResult
  public func moveSelection(by delta: Int) -> RowID? {
    guard isEnabled else { return nil }
    let selectable = sections.flatMap(\.rows).filter { canSelect?($0) ?? true }
    guard !selectable.isEmpty else { return nil }
    let nextIndex: Int
    if let current = selectable.firstIndex(where: { selection.contains($0) }) {
      nextIndex = min(selectable.count - 1, max(0, current + delta))
    } else if delta >= 0 {
      nextIndex = min(selectable.count - 1, max(0, delta - 1))
    } else {
      nextIndex = max(0, selectable.count + delta)
    }
    let target = selectable[nextIndex]
    let next: Set<RowID> = [target]
    let changed = selection != next
    setSelection(next)
    reveal(target, position: .nearest)
    if changed { onSelectionChanged?(next) }
    return target
  }

  /// Requests keyboard focus for the list.
  public func requestFocus() {
    guard acceptsFirstResponder, isEnabled else { return }
    #if os(macOS)
      unsafe window?.makeFirstResponder(tableView)
    #else
      _ = tableView.becomeFirstResponder()
    #endif
  }

  /// Scrolls immediately to the top of the list.
  public func scrollToTop() {
    #if os(macOS)
      guard let scrollView else { return }
      let clip = scrollView.contentView
      var target = clip.bounds
      target.origin.y = -scrollView.contentInsets.top
      clip.scroll(to: clip.constrainBoundsRect(target).origin)
      scrollView.reflectScrolledClipView(clip)
    #else
      let topOffset = CGPoint(x: 0, y: -tableView.adjustedContentInset.top)
      tableView.setContentOffset(topOffset, animated: false)
    #endif
  }

  /// Scrolls immediately to the bottom of the list.
  public func scrollToBottom() {
    #if os(macOS)
      guard let scrollView else { return }
      let clip = scrollView.contentView
      var target = clip.bounds
      let maxY = tableView.bounds.height - target.height + scrollView.contentInsets.bottom
      target.origin.y = max(0, maxY)
      clip.scroll(to: clip.constrainBoundsRect(target).origin)
      scrollView.reflectScrolledClipView(clip)
    #else
      let contentBottom =
        tableView.contentSize.height - tableView.bounds.height
        + tableView.adjustedContentInset.bottom
      let bottom = max(-tableView.adjustedContentInset.top, contentBottom)
      tableView.setContentOffset(CGPoint(x: 0, y: bottom), animated: false)
    #endif
  }

  // MARK: Layout & Sizing

  public override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? bounds.width
    guard !scrolls || maximumHeight != nil || limit.height == nil else {
      return CGSize(width: width, height: limit.height ?? bounds.height)
    }
    let naturalHeight = measureTotalHeight(for: width)
    let capped = min(maximumHeight ?? naturalHeight, naturalHeight)
    return CGSize(width: width, height: min(limit.height ?? capped, capped))
  }

  public override func arrange(in rect: CGRect) {
    #if os(macOS)
      if let scrollView {
        scrollView.place(in: rect)
      } else {
        let area = contentInsets.inset(rect, rtl: isLayoutRightToLeft)
        tableView.place(in: area)
        if area.width > 0 && column.width != area.width {
          column.width = area.width
        }
      }
    #else
      tableView.place(in: rect)
      if rect.width > 0 && lastLayoutWidth != rect.width {
        lastLayoutWidth = rect.width
        notifyWidthChanged(rect.width)
      }
    #endif
    emptyView?.place(in: rect)
    flushPendingReveal()
  }

  // MARK: Internal Helpers

  func rowState(for id: RowID, width: CGFloat) -> NativeListRowState {
    NativeListRowState(isSelected: selection.contains(id), isEnabled: isEnabled, width: width)
  }

  func reconfigureRows(_ ids: Set<RowID>) {
    guard !ids.isEmpty else { return }
    #if os(macOS)
      let width = currentColumnWidth
      for id in ids {
        guard let index = rowToFlatIndex[id],
          let view = tableView.view(atColumn: 0, row: index, makeIfNecessary: false)
        else { continue }
        configureRow(view, id, rowState(for: id, width: width))
      }
    #else
      let width = tableView.bounds.width
      for id in ids {
        guard let path = rowToIndexPath[id], let cell = tableView.cellForRow(at: path) else {
          continue
        }
        let state = rowState(for: id, width: width)
        if let configureUIKitCell {
          configureUIKitCell(cell, id, state)
        } else if let host = cell as? NativeListHostCell {
          configureRow(host.content, id, state)
        }
      }
    #endif
  }

  func applySelectionPolicy() {
    #if os(macOS)
      switch selectionMode {
      case .none:
        tableView.allowsMultipleSelection = false
        tableView.allowsEmptySelection = true
      case .single(let allowsEmpty):
        tableView.allowsMultipleSelection = false
        tableView.allowsEmptySelection = allowsEmpty
      case .multiple:
        tableView.allowsMultipleSelection = true
        tableView.allowsEmptySelection = true
      }
    #else
      tableView.allowsSelection = isEnabled && (selectionMode != .none || activationPolicy != .none)
      tableView.allowsMultipleSelection = selectionMode == .multiple
    #endif
  }

  private func syncEmptyState() {
    emptyView?.isHidden = !sections.allSatisfy { $0.rows.isEmpty }
  }

  private func flushPendingReveal() {
    guard let pending = pendingReveal else { return }
    #if os(macOS)
      let height = scrollView?.contentSize.height ?? bounds.height
    #else
      let height = tableView.bounds.height
    #endif
    guard height > 0 else { return }
    reveal(pending.id, position: pending.position)
  }

  private func applyRowHeightMode() {
    #if os(macOS)
      switch rowHeight {
      case .fixed(let height):
        tableView.usesAutomaticRowHeights = false
        tableView.rowHeight = height
      case .measured(let estimated, _):
        tableView.usesAutomaticRowHeights = false
        tableView.rowHeight = estimated
      case .automatic(let estimated):
        tableView.usesAutomaticRowHeights = true
        tableView.rowHeight = estimated
      }
      tableView.delegate = activeMacBridge
    #else
      switch rowHeight {
      case .fixed(let height):
        tableView.rowHeight = height
        tableView.estimatedRowHeight = height
      case .measured(let estimated, _):
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = estimated
      case .automatic(let estimated):
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = estimated
      }
    #endif
  }

  private func applyHighlightStyle() {
    #if os(macOS)
      tableView.selectionHighlightStyle = highlightStyle == .system ? .regular : .none
    #else
      for cell in tableView.visibleCells { cell.selectionStyle = cellSelectionStyle }
    #endif
  }

  private func applySeparators() {
    #if os(macOS)
      tableView.gridStyleMask = showsSeparators ? .solidHorizontalGridLineMask : []
    #else
      tableView.separatorStyle = showsSeparators ? .singleLine : .none
    #endif
  }

  private func applyContentInsets() {
    let rtl = isLayoutRightToLeft
    #if os(macOS)
      if let scrollView {
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsets(
          top: contentInsets.top, left: rtl ? contentInsets.trailing : contentInsets.leading,
          bottom: contentInsets.bottom, right: rtl ? contentInsets.leading : contentInsets.trailing)
      }
    #else
      tableView.contentInset = UIEdgeInsets(
        top: contentInsets.top, left: rtl ? contentInsets.trailing : contentInsets.leading,
        bottom: contentInsets.bottom, right: rtl ? contentInsets.leading : contentInsets.trailing)
    #endif
  }

  private func measureTotalHeight(for width: CGFloat) -> CGFloat {
    let effectiveWidth = max(0, width - contentInsets.horizontal)
    #if os(macOS)
      if case .automatic = rowHeight, tableView.numberOfRows == entries.count,
        !entries.isEmpty, tableView.bounds.width > 0
      {
        let last = tableView.rect(ofRow: entries.count - 1)
        if last.maxY > 0 { return ceil(last.maxY + contentInsets.vertical) }
      }
      var total: CGFloat = 0
      for index in entries.indices {
        total += heightForEntry(at: index, width: effectiveWidth) + intercellSpacing.height
      }
      return ceil(total + contentInsets.vertical)
    #else
      if case .automatic = rowHeight, tableView.contentSize.height > 0 {
        return ceil(tableView.contentSize.height + contentInsets.vertical)
      }
      var total: CGFloat = 0
      for section in sections {
        if let header = section.header {
          switch header {
          case .title: total += headerHeight ?? 28
          case .custom(_, let height): total += height ?? headerHeight ?? 28
          }
        }
        for id in section.rows {
          switch rowHeight {
          case .fixed(let height): total += height
          case .measured(let estimated, let measure):
            total += effectiveWidth > 0 ? max(1, measure(id, effectiveWidth)) : estimated
          case .automatic(let estimated): total += estimated
          }
        }
      }
      return ceil(total + contentInsets.vertical)
    #endif
  }

  private func syncPlatformSelection() {
    isUpdatingSelection = true
    defer { isUpdatingSelection = false }
    #if os(macOS)
      guard selectionMode != .none else {
        if !tableView.selectedRowIndexes.isEmpty { tableView.deselectAll(nil) }
        return
      }
      var indexes = IndexSet()
      for id in selection {
        if let index = rowToFlatIndex[id] { indexes.insert(index) }
      }
      if tableView.selectedRowIndexes != indexes {
        tableView.selectRowIndexes(indexes, byExtendingSelection: false)
      }
    #else
      guard selectionMode != .none else {
        for path in tableView.indexPathsForSelectedRows ?? [] {
          tableView.deselectRow(at: path, animated: false)
        }
        return
      }
      let targetPaths = Set(selection.compactMap { rowToIndexPath[$0] })
      let currentPaths = Set(tableView.indexPathsForSelectedRows ?? [])
      for path in currentPaths.subtracting(targetPaths) {
        tableView.deselectRow(at: path, animated: false)
      }
      for path in targetPaths.subtracting(currentPaths) {
        tableView.selectRow(at: path, animated: false, scrollPosition: .none)
      }
    #endif
  }
}

// MARK: - Flat Convenience Overload

extension NativeListView where SectionID == Int {
  /// Applies a flat list of rows without section headers or footers.
  public func apply(rows: [RowID], forceReload: Bool = false) {
    let next = rows.isEmpty ? [] : [NativeListSection<Int, RowID>(id: 0, rows: rows)]
    apply(sections: next, forceReload: forceReload)
  }
}
