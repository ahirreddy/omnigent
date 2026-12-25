#if os(macOS)
  public import AppKit
  import OmnigentCoreFFI
  public import OmnigentPlatform

  private typealias OverviewSource = NSCollectionViewDiffableDataSource<Int, MacTabOverviewRow.ID>

  struct MacTabOverviewCollection: NativeControlConfiguration {
    let state: TabsState
    let actions: TabActions
    let dismiss: @MainActor () -> Void
    typealias Coordinator = Void
    typealias Control = MacOverviewSheetContent
    func makeControl(context: Context) -> MacOverviewSheetContent { MacOverviewSheetContent() }
    func refresh(_ content: MacOverviewSheetContent, context: Context) {
      content.show(self, environment: context.environment)
    }
  }

  final class MacTabOverviewPanel: NSPanel {
    let overview = MacOverviewSheetContent()

    init() {
      super.init(
        contentRect: NSRect(origin: .zero, size: NSSize(width: 470, height: 420)),
        styleMask: [.titled, .docModalWindow], backing: .buffered, defer: false)
      (isReleasedWhenClosed, isRestorable, contentView) = (false, false, overview)
      overview.layoutNow()
      (defaultButtonCell, initialFirstResponder) = (
        overview.done.cell as? NSButtonCell, overview.search
      )
    }
    override func cancelOperation(_ sender: Any?) { sheetParent?.endSheet(self) }
  }

  enum MacTabOverviewRow: Hashable {
    nonisolated enum ID: Hashable, Sendable {
      case tab(String)
      case closed(String)
      case newTab, heading, reopen
    }
    case tab(TabItemState)
    case closed(TabItemState)
    case newTab, heading, reopen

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
      var rows = matches.map(Self.tab) + [.newTab]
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

  private final class MacOverviewFlowLayout: NSCollectionViewFlowLayout {
    override func shouldInvalidateLayout(forBoundsChange newBounds: NSRect) -> Bool {
      newBounds.width != collectionView?.bounds.width
    }
  }

  private final class MacOverviewScrollView: NSScrollView {
    private weak var swiped: MacOverviewCard?
    private var distance: CGFloat = 0

    override func scrollWheel(with event: NSEvent) {
      guard event.hasPreciseScrollingDeltas,
        abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY),
        let collection = documentView as? NSCollectionView,
        let path = collection.indexPathForItem(
          at: collection.convert(event.locationInWindow, from: nil)),
        let item = collection.item(at: path) as? MacOverviewItem
      else {
        super.scrollWheel(with: event)
        return
      }
      if event.phase.contains(.began) || swiped !== item.card {
        swiped?.resetSwipe()
        (swiped, distance) = (item.card, 0)
      }
      distance += event.scrollingDeltaX
      if abs(distance) >= 24 {
        item.card.revealClose(
          userInterfaceLayoutDirection == .rightToLeft ? distance > 0 : distance < 0)
      }
    }
  }

  final class MacOverviewCollectionView: NSCollectionView {
    override func keyDown(with event: NSEvent) {
      guard event.modifierFlags.isDisjoint(with: [.command, .control, .option]),
        event.keyCode == 49, let path = selectionIndexPaths.first,
        let item = item(at: path) as? MacOverviewItem
      else {
        super.keyDown(with: event)
        return
      }
      _ = item.card.accessibilityPerformPress()
    }
  }

  final class MacOverviewItem: NSCollectionViewItem {
    static let reuseID = NSUserInterfaceItemIdentifier("tab-overview-item")
    private(set) var rowID: MacTabOverviewRow.ID?
    private struct Display: Equatable {
      let row: MacTabOverviewRow
      let selected: Bool
      let canReopen: Bool
      let appearance: TabThemeAppearance
    }
    private var display: Display?
    let card = MacOverviewCard()
    override func loadView() { view = card }

    func show(
      _ row: MacTabOverviewRow, selected: String?, canReopen: Bool, environment: NativeViewContext
    ) {
      let next = Display(
        row: row, selected: row.id == selected.map(MacTabOverviewRow.ID.tab), canReopen: canReopen,
        appearance: TabThemeAppearance(environment))
      guard display != next else { return }
      display = next
      if row.id != rowID { card.resetSwipe() }
      rowID = row.id
      card.show(row, selected: selected, canReopen: canReopen, environment: environment)
    }

    override func prepareForReuse() {
      super.prepareForReuse()
      (rowID, display) = (nil, nil)
      card.clear()
    }
  }

  final class MacOverviewCard: NSView, NSGestureRecognizerDelegate {
    private let icon = TabFaceIcon(frame: .zero)
    private let auxiliaryIcon = NativeIcon()
    private let name = NativeLabel(lines: 1)
    private let detail = NativeLabel(
      font: .preferredFont(forTextStyle: .caption1), secondary: true, lines: 1)
    private let pin = NativeIcon(symbol: "pin.fill", pointSize: 10, tintColor: .secondaryLabelColor)
    private let check = NativeIcon(symbol: "checkmark", pointSize: 12, tintColor: .labelColor)
    private let status = TabStatusMarkView(frame: .zero)
    private let close = NativeButton("", symbol: "xmark", id: nil, iconOnly: true)
    private var acceptsPress = false
    private var closable = false
    private var hoverTracker: NativeHoverTracker?
    private var hovered = false
    private var revealed = false
    private var fullRow = false
    var activate: () -> Void = {}
    var closeTab: () -> Void = {}
    var tabMenu: () -> NSMenu? = { nil }
    @objc var drawnText: String { name.value + "\t" + detail.value }

    override init(frame: NSRect) {
      super.init(frame: frame)
      close.image = NativeImage.symbol("xmark", pointSize: 10, weight: .semibold)
      close.setHelp(String(localized: "Close Tab"))
      close.onPress = { [weak self] in if self?.closable == true { self?.closeTab() } }
      for child in [icon, auxiliaryIcon, name, detail, pin, check, status] as [NativeView] {
        child.setAccessibilityElement(false)
        addSubview(child)
      }
      addSubview(close)
      let click = NSClickGestureRecognizer(target: self, action: #selector(pressed))
      (click.delaysPrimaryMouseButtonEvents, click.delegate) = (false, self)
      addGestureRecognizer(click)
      setAccessibilityElement(true)
      hoverTracker = onHover { [weak self] inside in
        self?.hovered = inside
        self?.refreshClose()
      }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    func show(
      _ row: MacTabOverviewRow, selected: String?, canReopen: Bool, environment: NativeViewContext
    ) {
      var (symbol, badge, isPinned, isSelected, heading) = (
        String?.none, TabStatus.none, false, false, false
      )
      (closable, fullRow, acceptsPress, detail.value) = (false, false, true, "")
      switch row {
      case .tab(let tab):
        (fullRow, isSelected, isPinned, badge, closable, detail.value) = (
          true, tab.id == selected, tab.isPinned, tab.status, tab.isClosable,
          TabOverviewSheet.detail(tab)
        )
        icon.show(tab, selected: isSelected, environment: environment)
        close.identify("tab-overview-close-\(tab.id)", label: "Close \(tab.displayTitle)")
      case .newTab: symbol = "plus"
      case .reopen: symbol = "arrow.uturn.backward"
      case .closed(let tab): (symbol, acceptsPress) = (tab.kind.systemImage, canReopen)
      case .heading: (heading, acceptsPress) = (true, false)
      }
      (name.value, name.font, name.isSecondary, auxiliaryIcon.isHidden, icon.isHidden,
        detail.isHidden, pin.isHidden, check.isHidden) = (
        row.title,
        heading ? .preferredFont(forTextStyle: .headline) : .preferredFont(forTextStyle: .body),
        heading, symbol == nil, !fullRow, !fullRow, !isPinned, !isSelected
      )
      if let symbol { auxiliaryIcon.image = NativeImage.symbol(symbol, pointSize: 13) }
      status.show(badge, environment: environment)
      setAccessibilityCustomActions(closable ? [closeAction] : [])
      refreshClose()
      configureAccessibility(
        id: row.identifier,
        label: [row.title, fullRow ? detail.value : nil, isPinned ? "Pinned" : nil].compactMap(
          \.self
        ).joined(separator: ", "),
        role: heading ? .header : (acceptsPress ? .button : .staticText), selected: isSelected)
      needsLayout = true
    }

    func clear() {
      activate = {}
      closeTab = {}
      tabMenu = { nil }
      hovered = false
      resetSwipe()
      status.show(.none, environment: .init())
    }

    func revealClose(_ reveal: Bool) {
      guard closable, revealed != reveal else { return }
      revealed = reveal
      refreshClose()
    }

    func resetSwipe() {
      revealed = false
      refreshClose()
    }

    private func refreshClose() {
      let hidden = !closable || !(hovered || revealed)
      if close.isHidden != hidden { (close.isHidden, needsLayout) = (hidden, true) }
    }

    @objc private func pressed() { if acceptsPress { activate() } }
    override func accessibilityPerformPress() -> Bool {
      guard acceptsPress else { return false }
      activate()
      return true
    }

    private lazy var closeAction = NSAccessibilityCustomAction(name: String(localized: "Close Tab"))
    { [weak self] in
      guard let self, closable else { return false }
      closeTab()
      return true
    }

    override func menu(for event: NSEvent) -> NSMenu? { tabMenu() ?? super.menu(for: event) }

    func gestureRecognizer(
      _ gestureRecognizer: NSGestureRecognizer, shouldAttemptToRecognizeWith event: NSEvent
    ) -> Bool {
      acceptsPress
        && (close.isHidden || !close.frame.contains(convert(event.locationInWindow, from: nil)))
    }

    override func layout() {
      super.layout()
      let (rtl, iconSize) = (userInterfaceLayoutDirection == .rightToLeft, Theme.Control.icon)
      icon.frame = bounds.horizontalSlot(8, width: iconSize, height: iconSize, rtl: rtl)
      auxiliaryIcon.frame = icon.frame
      let leading = !fullRow && auxiliaryIcon.isHidden ? 8 : 8 + iconSize + Theme.Spacing.medium
      var trailing = bounds.width - 8
      for (view, size) in [
        (close as NSView, CGFloat(22)), (check, 14), (status, status.preferredWidth), (pin, 12),
      ] where !view.isHidden && size > 0 {
        trailing -= size
        view.frame = bounds.horizontalSlot(trailing, width: size, height: size, rtl: rtl)
        trailing -= 6
      }
      let width = max(0, trailing - leading)
      let (nameHeight, detailHeight) = (
        name.intrinsicContentSize.height, detail.intrinsicContentSize.height
      )
      name.frame = bounds.horizontalSlot(
        leading, width: width, height: nameHeight, rtl: rtl,
        yOffset: fullRow ? (detailHeight + 2) / 2 : 0)
      if fullRow {
        detail.frame = bounds.horizontalSlot(
          leading, width: width, height: detailHeight, rtl: rtl, yOffset: -(nameHeight + 2) / 2)
      }
    }
  }

  final class MacOverviewSheetContent: NativeLayoutView, NSCollectionViewDelegateFlowLayout,
    NSSearchFieldDelegate
  {
    private static let dragType = NSPasteboard.PasteboardType("ai.omnigent.tab-overview-row")
    let search = NSSearchField()
    let done = NativeButton("", role: .primary, id: "tab-overview-done")
    private let empty = NativeStack(.vertical, spacing: 6, alignment: .center)
    private let scroll = MacOverviewScrollView()
    private let collection = MacOverviewCollectionView()
    private let title = NativeLabel(font: .preferredFont(forTextStyle: .headline), lines: 1)
    private let noTabs = NativeLabel(font: .preferredFont(forTextStyle: .headline), lines: 1)
    private let hint = NativeLabel(secondary: true, lines: 0)
    private var data: OverviewSource?
    private var searchIndex = TabOverviewSearchIndex()
    private var query = ""
    private var matches: [TabItemState] = []
    private var source: MacTabOverviewCollection?
    private var rows: [MacTabOverviewRow] = []
    private var byID: [MacTabOverviewRow.ID: MacTabOverviewRow] = [:]
    private var environment = NativeViewContext()
    private var locale: Locale?

    override init(frame: CGRect) {
      super.init(frame: frame)
      let layout = MacOverviewFlowLayout()
      (
        layout.minimumLineSpacing, layout.sectionInset, scroll.hasVerticalScroller,
        scroll.autohidesScrollers, scroll.drawsBackground, collection.collectionViewLayout,
        collection.autoresizingMask, collection.isSelectable, collection.allowsMultipleSelection,
        collection.backgroundColors, collection.delegate, scroll.documentView,
        search.sendsSearchStringImmediately, search.delegate
      ) = (
        2, NSEdgeInsets(top: 8, left: 10, bottom: 8, right: 10), true, true, false, layout,
        [.width], true, false, [.clear], self, collection, true, self
      )
      collection.register(MacOverviewItem.self, forItemWithIdentifier: MacOverviewItem.reuseID)
      collection.registerForDraggedTypes([Self.dragType])
      collection.setDraggingSourceOperationMask(.move, forLocal: true)
      collection.setDraggingSourceOperationMask([], forLocal: false)
      data = OverviewSource(collectionView: collection) { [weak self] collection, path, id in
        let item = collection.makeItem(withIdentifier: MacOverviewItem.reuseID, for: path)
        if let item = item as? MacOverviewItem { self?.configure(item, id: id) }
        return item
      }
      hint.align(.center)
      empty.setViews([
        NativeIcon(symbol: "square.on.square", pointSize: 24, tintColor: .secondaryLabelColor),
        noTabs, hint,
      ])
      configureAccessibility(id: "tab-overview-sheet", role: .group, isElement: true)
      search.identify("tab-overview-search")
      done.onPress = { [weak self] in self?.source?.dismiss() }
      for child in [title, search, scroll, empty, done] as [NSView] { addSubview(child) }
    }

    func show(_ next: MacTabOverviewCollection, environment: NativeViewContext) {
      localize(environment.locale)
      empty.isHidden =
        !next.state.tabs.isEmpty
        || (!next.state.recentlyClosed.isEmpty && next.actions.reopenClosed != nil)
      if source?.state.tabs != next.state.tabs {
        searchIndex.replaceTabs(next.state.tabs)
        matches = searchIndex.matches(query)
      }
      (source, self.environment) = (next, environment)
      refreshRows()
    }

    private func refreshRows() {
      guard let source else { return }
      rows = MacTabOverviewRow.rows(
        matches: matches, closed: source.state.recentlyClosed,
        canReopen: source.actions.reopenClosed != nil)
      byID = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
      let ids = rows.map(\.id)
      if ids != data?.snapshot().itemIdentifiers {
        data?.apply(singleSectionSnapshot(ids), animatingDifferences: false)
      }
      for case let item as MacOverviewItem in collection.visibleItems() {
        if let id = item.rowID { configure(item, id: id) }
      }
    }

    private func configure(_ item: MacOverviewItem, id: MacTabOverviewRow.ID) {
      guard let row = byID[id], let source else { return }
      item.show(
        row, selected: source.state.selectedID, canReopen: source.actions.reopenTab != nil,
        environment: environment)
      item.card.activate = { [weak self] in
        guard let self, let source = self.source, let current = byID[id] else { return }
        current.activate(with: source.actions, dismiss: source.dismiss)
      }
      item.card.closeTab = { [weak self] in
        if let self, case .tab(let tab) = byID[id], tab.isClosable {
          self.source?.actions.close(tab.id)
        }
      }
      item.card.tabMenu = { [weak self] in
        guard let self, let source = self.source, case .tab(let tab) = byID[id] else { return nil }
        return TabContextMenu(
          tab: tab, actions: source.actions,
          canCloseToRight: source.state.unpinned.last?.id != tab.id,
          isSplit: source.state.split != nil, numberedPanes: source.state.numberedPanes
        ).macMenu(copy: environment.copyWithConfirmation)
      }
    }

    func controlTextDidChange(_ notification: Notification) {
      guard let field = notification.object as? NSSearchField, field.stringValue != query else {
        return
      }
      query = field.stringValue
      matches = searchIndex.matches(query)
      refreshRows()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool
    {
      guard selector == #selector(NSResponder.insertNewline(_:)), !textView.hasMarkedText() else {
        return false
      }
      source?.dismiss()
      return true
    }

    func collectionView(
      _ collectionView: NSCollectionView, layout: NSCollectionViewLayout,
      sizeForItemAt indexPath: IndexPath
    ) -> NSSize {
      let insets = (layout as? NSCollectionViewFlowLayout)?.sectionInset ?? .init()
      let width = max(1, collectionView.bounds.width - insets.left - insets.right)
      let isTab =
        rows.indices.contains(indexPath.item)
        && { if case .tab = rows[indexPath.item] { true } else { false } }()
      return NSSize(width: width, height: isTab ? 44 : 30)
    }

    func collectionView(
      _ collectionView: NSCollectionView, pasteboardWriterForItemAt indexPath: IndexPath
    ) -> (any NSPasteboardWriting)? {
      guard rows.indices.contains(indexPath.item), case .tab(let tab) = rows[indexPath.item] else {
        return nil
      }
      let writer = NSPasteboardItem()
      writer.setString(tab.id, forType: Self.dragType)
      return writer
    }

    func collectionView(
      _ collectionView: NSCollectionView, validateDrop draggingInfo: any NSDraggingInfo,
      proposedIndexPath proposedDropIndexPath: AutoreleasingUnsafeMutablePointer<
        IndexPath.ReferenceType
      >,
      dropOperation proposedDropOperation: UnsafeMutablePointer<NSCollectionView.DropOperation>
    ) -> NSDragOperation {
      guard
        move(for: draggingInfo, in: collectionView, to: unsafe proposedDropIndexPath.pointee.item)
          != nil
      else { return [] }
      unsafe proposedDropOperation.pointee = .before
      return .move
    }

    func collectionView(
      _ collectionView: NSCollectionView, acceptDrop draggingInfo: any NSDraggingInfo,
      indexPath: IndexPath, dropOperation: NSCollectionView.DropOperation
    ) -> Bool {
      guard let move = move(for: draggingInfo, in: collectionView, to: indexPath.item) else {
        return false
      }
      source?.actions.move(move.id, move.index)
      return true
    }

    private func move(
      for info: any NSDraggingInfo, in collection: NSCollectionView, to target: Int
    ) -> (id: String, index: Int)? {
      guard let source, info.draggingSource as? NSCollectionView === collection,
        (0...matches.count).contains(target),
        let id = info.draggingPasteboard.string(forType: Self.dragType),
        let from = matches.firstIndex(where: { $0.id == id })
      else { return nil }
      return TabOverviewSheet.move(
        from: IndexSet(integer: from), to: target, visible: matches, in: source.state.tabs)
    }

    override func arrange(in rect: CGRect) {
      let inset: CGFloat = 16
      let inner = max(0, rect.width - 2 * inset)
      let (titleHeight, searchHeight, doneSize) = (
        title.height(for: inner), max(22, search.fittingSize.height), done.fittingSize
      )
      title.place(x: inset, y: inset, width: inner, height: titleHeight)
      search.place(x: inset, y: title.frame.maxY + 8, width: inner, height: searchHeight)
      let doneY = max(search.frame.maxY + 8, rect.maxY - 12 - doneSize.height)
      done.place(
        x: isLayoutRightToLeft ? inset : rect.maxX - inset - doneSize.width, y: doneY,
        width: doneSize.width, height: doneSize.height)
      let scrollTop = search.frame.maxY + 8
      scroll.place(
        x: rect.minX, y: scrollTop, width: rect.width, height: max(0, doneY - 8 - scrollTop))
      let emptySize = empty.preferredSize(in: .init(width: inner))
      empty.place(
        x: scroll.frame.midX - emptySize.width / 2, y: scroll.frame.midY - emptySize.height / 2,
        width: emptySize.width, height: emptySize.height)
    }

    private func localize(_ locale: Locale) {
      guard self.locale != locale else { return }
      self.locale = locale
      (title.value, noTabs.value, hint.value) = (
        String(localized: "Tabs", locale: locale), String(localized: "No Tabs", locale: locale),
        String(localized: "Open a session from the sidebar, or start a new tab.", locale: locale)
      )
      done.setTitle(String(localized: "Done", locale: locale))
      let prompt = String(localized: "Search tabs", locale: locale)
      search.placeholderString = prompt
      search.setAccessibilityLabel(prompt)
      requestLayout()
    }

    override func cancelOperation(_ sender: Any?) { done.performClick(sender) }
  }

  /// Presents a native sheet on the window containing this anchor.
  public struct MacAttachedPanel<Panel: NSPanel>: NativeControlConfiguration {
    /// Closes the sheet and runs the optional post-dismissal callback.
    public typealias Dismiss = ((() -> Void)?) -> Void
    private let make: (@escaping Dismiss) -> Panel
    private let update: (Panel, NativeViewContext) -> Void
    private let dismissed: () -> Void

    /// Creates a sheet presenter that updates its panel in the active environment.
    public init(
      make: @escaping (@escaping Dismiss) -> Panel,
      update: @escaping (Panel, NativeViewContext) -> Void, dismissed: @escaping () -> Void
    ) {
      self.make = make
      self.update = update
      self.dismissed = dismissed
    }

    /// Coordinator type (unused).
    public typealias Coordinator = Void
    /// Invisible view anchoring the sheet to the presenting window.
    public typealias Control = Anchor

    /// Creates the invisible anchor for the presenting window.
    public func makeControl(context: Context) -> Anchor {
      let anchor = Anchor()
      anchor.setAccessibilityElement(false)
      return anchor
    }

    /// Updates the presented panel with the latest request and environment.
    public func refresh(_ anchor: Anchor, context: Context) {
      anchor.show(self, in: context.environment)
    }

    /// Ends the sheet when the anchor leaves the view hierarchy.
    public static func releaseControl(_ anchor: Anchor, coordinator: ()) { anchor.stop() }

    /// Anchor view binding the sheet to the window containing it.
    public final class Anchor: NSView {
      private var request: MacAttachedPanel?
      private var environment = NativeViewContext()
      private var scheduled = false
      private var panel: Panel?
      private var afterDismiss: (() -> Void)?

      override public func hitTest(_ point: CGPoint) -> NSView? { nil }
      override public func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        schedule()
      }

      fileprivate func show(_ request: MacAttachedPanel, in environment: NativeViewContext) {
        (self.request, self.environment) = (request, environment)
        if let panel { request.update(panel, environment) } else { schedule() }
      }

      private func schedule() {
        guard request != nil, panel == nil, !scheduled, unsafe window != nil else { return }
        scheduled = true
        MainRunLoop.perform { [weak self] in MainActor.assumeIsolated { self?.present() } }
      }

      private func present() {
        scheduled = false
        guard let request, panel == nil, let owner = unsafe window else { return }
        let panel = request.make { [weak self] action in
          self?.afterDismiss = action
          if let sheet = self?.panel { sheet.sheetParent?.endSheet(sheet) }
        }
        self.panel = panel
        request.update(panel, environment)
        owner.beginSheet(panel) { [weak self, weak panel] _ in
          guard let self, let panel, self.panel === panel else { return }
          let action = afterDismiss
          afterDismiss = nil
          self.panel = nil
          self.request?.dismissed()
          self.request = nil
          action?()
        }
      }

      fileprivate func stop() {
        request = nil
        afterDismiss = nil
        if let panel {
          self.panel = nil
          panel.sheetParent?.endSheet(panel)
        }
      }
    }
  }
#endif
