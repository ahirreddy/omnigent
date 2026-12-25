#if os(macOS)
  import AppKit
  import OmnigentCoreFFI
  import OmnigentPlatform
  private typealias OverviewSource = NSCollectionViewDiffableDataSource<Int, MacTabOverviewRow.ID>
  extension TabOverviewAnchor {
    func presentOverview(
      _ state: TabsState, _ actions: TabActions, _ dismiss: @escaping @MainActor () -> Void,
      _ ctx: TabCtx
    ) {
      mount(
        MacAttachedPanel<MacSheetPanel<MacOverviewSheetContent>>(
          make: { _ in
            let view = MacOverviewSheetContent()
            return MacSheetPanel(
              view, size: NSSize(width: 470, height: 420), style: [.titled, .docModalWindow],
              defaultButton: view.done, firstResponder: view.search, layoutNow: true)
          },
          update: { $0.content.show(state: state, actions: actions, dismiss: dismiss, env: $1) },
          dismissed: dismiss), in: ctx)
    }
    func stopOverview() { content = nil }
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
    var id: ID { meta.id }
    var title: String { meta.title }
    var identifier: String { meta.identifier }
    var isTab: Bool { if case .tab = self { true } else { false } }
    private var meta: (id: ID, title: String, identifier: String) {
      switch self {
      case .tab(let tab): (.tab(tab.id), tab.displayTitle, "tab-overview-row-\(tab.id)")
      case .newTab: (.newTab, sloc("New Tab"), "tab-overview-new")
      case .heading:
        (.heading, sloc("Recently Closed"), "tab-overview-recently-closed")
      case .closed(let tab): (.closed(tab.id), tab.displayTitle, "reopen-tab-\(tab.id)")
      case .reopen: (.reopen, sloc("Reopen Closed Tab"), "tab-overview-reopen")
      }
    }
    static func rows(matches: [TabItemState], closed: [TabItemState], canReopen: Bool) -> [Self] {
      var list = matches.map(Self.tab) + [.newTab]
      guard canReopen, !closed.isEmpty else { return list }
      var seen: Set<String> = []
      list.append(.heading)
      for tab in closed where seen.insert(tab.id).inserted {
        list.append(.closed(tab))
        if seen.count == 10 { break }
      }
      return list + [.reopen]
    }
    @MainActor func activate(with actions: TabActions, dismiss: () -> Void) {
      let run: (() -> Void)? =
        switch self {
        case .tab(let tab): { actions.select(tab.id) }
        case .newTab: actions.newTab
        case .closed(let tab): actions.reopenTab.map { act in { act(tab.id) } }
        case .reopen: actions.reopenClosed
        case .heading: nil
        }
      guard let run else { return }
      run()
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
    private var dist: CGFloat = 0
    override func scrollWheel(with event: NSEvent) {
      guard event.hasPreciseScrollingDeltas,
        abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY),
        let col = documentView as? NSCollectionView,
        let path = col.indexPathForItem(at: col.convert(event.locationInWindow, from: nil)),
        let item = col.item(at: path) as? MacOverviewItem
      else {
        super.scrollWheel(with: event)
        return
      }
      if event.phase.contains(.began) || swiped !== item.card {
        swiped?.revealClose(false)
        (swiped, dist) = (item.card, 0)
      }
      dist += event.scrollingDeltaX
      if abs(dist) >= 24 { item.card.revealClose(isLayoutRightToLeft ? dist > 0 : dist < 0) }
    }
  }
  final class MacOverviewCollectionView: NSCollectionView {
    override func keyDown(with event: NSEvent) {
      guard event.modifierFlags.isDisjoint(with: [.command, .control, .option]),
        event.keyCode == 49,
        let path = selectionIndexPaths.first, let item = item(at: path) as? MacOverviewItem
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
    private struct Key: Equatable {
      let (row, sel, canReopen, app): (MacTabOverviewRow, Bool, Bool, TabThemeAppearance)
    }
    private var last: Key?
    let card = MacOverviewCard()
    override func loadView() { view = card }
    func show(_ row: MacTabOverviewRow, selected: String?, canReopen: Bool, env: TabCtx) {
      let sel = row.id == selected.map(MacTabOverviewRow.ID.tab)
      let next = Key(row: row, sel: sel, canReopen: canReopen, app: TabThemeAppearance(env))
      guard last != next else { return }
      if row.id != rowID { card.revealClose(false) }
      (last, rowID) = (next, row.id)
      card.show(row, selected: selected, canReopen: canReopen, env: env)
    }
    override func prepareForReuse() {
      super.prepareForReuse()
      (rowID, last) = (nil, nil)
      card.clear()
    }
  }
  final class MacOverviewCard: NSView, NSGestureRecognizerDelegate {
    private let (icon, auxIcon, name) = (TabFaceIcon(), NativeIcon(), NativeLabel(lines: 1))
    private let detail = NativeLabel(
      font: .preferredFont(forTextStyle: .caption1), secondary: true, lines: 1)
    private let pin = NativeIcon(symbol: "pin.fill", pointSize: 10, tintColor: .secondaryLabelColor)
    private let check = NativeIcon(symbol: "checkmark", pointSize: 12, tintColor: .labelColor)
    private let status = TabStatusMarkView()
    private let close = NativeButton("", symbol: "xmark", id: nil, iconOnly: true)
    private var (acceptsPress, closable, hovered, revealed, fullRow) = (
      false, false, false, false, false
    )
    private var hoverTracker: NativeHoverTracker?
    var (activate, closeTab, tabMenu): (() -> Void, () -> Void, () -> NSMenu?) = ({}, {}, { nil })
    @objc var drawnText: String { name.value + "\t" + detail.value }
    override init(frame: NSRect) {
      super.init(frame: frame)
      close.image = .sym("xmark", 10, .semibold)
      close.setHelp(sloc("Close Tab"))
      close.onPress = { [weak self] in if self?.closable == true { self?.closeTab() } }
      addPassive([icon, auxIcon, name, detail, pin, check, status])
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
    func show(_ row: MacTabOverviewRow, selected: String?, canReopen: Bool, env: TabCtx) {
      var (sym, badge, isPin, isSel, head) = (String?.none, TabStatus.none, false, false, false)
      (closable, fullRow, acceptsPress, detail.value) = (false, false, true, "")
      switch row {
      case .tab(let tab):
        (fullRow, isSel, isPin, badge, closable) = (
          true, tab.id == selected, tab.isPinned, tab.status, tab.isClosable
        )
        detail.value = TabOverviewSheet.detail(tab)
        icon.show(tab, sel: isSel, env: env)
        close.identify("tab-overview-close-\(tab.id)", label: "Close \(tab.displayTitle)")
      case .newTab: sym = "plus"
      case .reopen: sym = "arrow.uturn.backward"
      case .closed(let tab): (sym, acceptsPress) = (tab.kind.systemImage, canReopen)
      case .heading: (head, acceptsPress) = (true, false)
      }
      (name.value, name.isSecondary) = (row.title, head)
      name.font = .preferredFont(forTextStyle: head ? .headline : .body)
      (auxIcon.isHidden, icon.isHidden, detail.isHidden, pin.isHidden, check.isHidden) = (
        sym == nil, !fullRow, !fullRow, !isPin, !isSel
      )
      if let sym { auxIcon.image = .sym(sym, 13) }
      status.show(badge, env: env)
      setAccessibilityCustomActions(closable ? [closeAction] : [])
      refreshClose()
      let lbl = tabJoin([row.title, fullRow ? detail.value : nil, isPin ? "Pinned" : nil])
      let role: NativeAccessibilityRole = head ? .header : (acceptsPress ? .button : .staticText)
      configureAccessibility(id: row.identifier, label: lbl, role: role, selected: isSel)
      needsLayout = true
    }
    func clear() {
      (activate, closeTab, tabMenu, hovered) = ({}, {}, { nil }, false)
      revealClose(false)
      status.show(.none, env: .init())
    }
    func revealClose(_ reveal: Bool) {
      guard !reveal || closable, revealed != reveal else { return }
      revealed = reveal
      refreshClose()
    }
    private func refreshClose() {
      let hid = !closable || !(hovered || revealed)
      if close.isHidden != hid { (close.isHidden, needsLayout) = (hid, true) }
    }
    @objc private func pressed() { if acceptsPress { activate() } }
    override func accessibilityPerformPress() -> Bool {
      guard acceptsPress else { return false }
      activate()
      return true
    }
    private lazy var closeAction = NSAccessibilityCustomAction(name: sloc("Close Tab")) {
      [weak self] in
      guard let self, closable else { return false }
      closeTab()
      return true
    }
    override func menu(for event: NSEvent) -> NSMenu? { tabMenu() ?? super.menu(for: event) }
    func gestureRecognizer(_ rec: NSGestureRecognizer, shouldAttemptToRecognizeWith event: NSEvent)
      -> Bool
    {
      acceptsPress
        && (close.isHidden || !close.frame.contains(convert(event.locationInWindow, from: nil)))
    }
    override func layout() {
      super.layout()
      let (rtl, iconW) = (isLayoutRightToLeft, Theme.Control.icon)
      icon.frame = bounds.tabSlot(8, iconW, iconW, rtl)
      auxIcon.frame = icon.frame
      let lead = !fullRow && auxIcon.isHidden ? 8 : 8 + iconW + Space.medium
      var trail = bounds.width - 8
      for (view, size) in [(close, 22), (check, 14), (status, status.preferredWidth), (pin, 12)]
        as [(NSView, CGFloat)]
      where !view.isHidden && size > 0 {
        trail -= size
        view.frame = bounds.tabSlot(trail, size, size, rtl)
        trail -= 6
      }
      let wid = max(0, trail - lead)
      let (nameH, detH) = (name.intrinsicContentSize.height, detail.intrinsicContentSize.height)
      name.frame = bounds.tabSlot(lead, wid, nameH, rtl, yOff: fullRow ? (detH + 2) / 2 : 0)
      if fullRow { detail.frame = bounds.tabSlot(lead, wid, detH, rtl, yOff: -(nameH + 2) / 2) }
    }
  }
  final class MacOverviewSheetContent: NativeLayoutView, NSCollectionViewDelegateFlowLayout,
    NSSearchFieldDelegate
  {
    private static let dragType = NSPasteboard.PasteboardType("ai.omnigent.tab-overview-row")
    let search = NSSearchField()
    let done = NativeButton("", role: .primary, id: "tab-overview-done")
    private let empty = NativeStack(.vertical, spacing: 6, alignment: .center)
    private let (scroll, col) = (MacOverviewScrollView(), MacOverviewCollectionView())
    private let title = NativeLabel(font: .preferredFont(forTextStyle: .headline), lines: 1)
    private let noTabs = NativeLabel(font: .preferredFont(forTextStyle: .headline), lines: 1)
    private let hint = NativeLabel(secondary: true, lines: 0)
    private var (data, index): (OverviewSource?, TabOverviewSearchIndex) = (nil, .init())
    private var state: TabsState = .init()
    private var (actions, dismiss): (TabActions, @MainActor () -> Void) = (.init(), {})
    private var rows: [MacTabOverviewRow] = []
    private var byID: [MacTabOverviewRow.ID: MacTabOverviewRow] = [:]
    private var (env, locale): (TabCtx, Locale?) = (.init(), nil)
    override init(frame: CGRect) {
      super.init(frame: frame)
      let lay = MacOverviewFlowLayout()
      lay.minimumLineSpacing = 2
      lay.sectionInset = .init(top: 8, left: 10, bottom: 8, right: 10)
      scroll.hasVerticalScroller = true
      (scroll.autohidesScrollers, scroll.drawsBackground) = (true, false)
      (col.collectionViewLayout, col.autoresizingMask) = (lay, [.width])
      (col.backgroundColors, col.delegate) = ([.clear], self)
      (col.isSelectable, col.allowsMultipleSelection, scroll.documentView) = (true, false, col)
      (search.sendsSearchStringImmediately, search.delegate) = (true, self)
      col.register(MacOverviewItem.self, forItemWithIdentifier: MacOverviewItem.reuseID)
      col.registerForDraggedTypes([Self.dragType])
      col.setDraggingSourceOperationMask(.move, forLocal: true)
      col.setDraggingSourceOperationMask([], forLocal: false)
      data = OverviewSource(collectionView: col) { [weak self] list, path, id in
        let item = list.makeItem(withIdentifier: MacOverviewItem.reuseID, for: path)
        if let item = item as? MacOverviewItem { self?.configure(item, id: id) }
        return item
      }
      hint.align(.center)
      let icon = NativeIcon(
        symbol: "square.on.square", pointSize: 24, tintColor: .secondaryLabelColor)
      empty.setViews([icon, noTabs, hint])
      configureAccessibility(id: "tab-overview-sheet", role: .group, isElement: true)
      search.identify("tab-overview-search")
      done.onPress = { [weak self] in self?.dismiss() }
      addSubviews([title, search, scroll, empty, done])
    }
    func show(
      state: TabsState, actions: TabActions, dismiss: @escaping @MainActor () -> Void, env: TabCtx
    ) {
      localize(env.locale)
      empty.isHidden =
        !state.tabs.isEmpty || (!state.recentlyClosed.isEmpty && actions.reopenClosed != nil)
      index.setTabs(state.tabs)
      (self.state, self.actions, self.dismiss, self.env) = (state, actions, dismiss, env)
      refreshRows()
    }
    private func refreshRows() {
      rows = MacTabOverviewRow.rows(
        matches: index.matches, closed: state.recentlyClosed, canReopen: actions.reopenClosed != nil
      )
      byID = rows.keyed(by: \.id)
      let ids = rows.map(\.id)
      if ids != data?.snapshot().itemIdentifiers {
        data?.apply(tabSnap(ids), animatingDifferences: false)
      }
      for case let item as MacOverviewItem in col.visibleItems() {
        if let id = item.rowID { configure(item, id: id) }
      }
    }
    private func configure(_ item: MacOverviewItem, id: MacTabOverviewRow.ID) {
      guard let row = byID[id] else { return }
      item.show(row, selected: state.selectedID, canReopen: actions.reopenTab != nil, env: env)
      item.card.activate = { [weak self] in
        if let self, let cur = byID[id] { cur.activate(with: actions, dismiss: dismiss) }
      }
      item.card.closeTab = { [weak self] in
        if let self, case .tab(let tab) = byID[id], tab.isClosable { actions.close(tab.id) }
      }
      item.card.tabMenu = { [weak self] in
        guard let self, case .tab(let tab) = byID[id] else { return nil }
        return state.tabContextMenu(for: tab, actions: actions).tabMacMenu(
          copy: env.copyWithConfirmation)
      }
    }
    func controlTextDidChange(_ note: Notification) {
      if let fld = note.object as? NSSearchField, index.setQuery(fld.stringValue) { refreshRows() }
    }
    func control(_ ctrl: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
      guard sel == #selector(NSResponder.insertNewline(_:)), !textView.hasMarkedText() else {
        return false
      }
      dismiss()
      return true
    }
    func collectionView(
      _ list: NSCollectionView, layout: NSCollectionViewLayout, sizeForItemAt path: IndexPath
    ) -> NSSize {
      let ins = (layout as? NSCollectionViewFlowLayout)?.sectionInset ?? .init()
      let hgt: CGFloat = rows.indices.contains(path.item) && rows[path.item].isTab ? 44 : 30
      return NSSize(width: max(1, list.bounds.width - ins.left - ins.right), height: hgt)
    }
    func collectionView(_ list: NSCollectionView, pasteboardWriterForItemAt path: IndexPath)
      -> (any NSPasteboardWriting)?
    {
      guard rows.indices.contains(path.item), case .tab(let tab) = rows[path.item] else {
        return nil
      }
      let item = NSPasteboardItem()
      item.setString(tab.id, forType: Self.dragType)
      return item
    }
    func collectionView(
      _ list: NSCollectionView, validateDrop info: any NSDraggingInfo,
      proposedIndexPath dst: AutoreleasingUnsafeMutablePointer<IndexPath.ReferenceType>,
      dropOperation dropOp: UnsafeMutablePointer<NSCollectionView.DropOperation>
    ) -> NSDragOperation {
      guard move(for: info, in: list, to: unsafe dst.pointee.item) != nil else { return [] }
      unsafe dropOp.pointee = .before
      return .move
    }
    func collectionView(
      _ list: NSCollectionView, acceptDrop info: any NSDraggingInfo, indexPath: IndexPath,
      dropOperation: NSCollectionView.DropOperation
    ) -> Bool {
      guard let hit = move(for: info, in: list, to: indexPath.item) else { return false }
      actions.move(hit.id, hit.index)
      return true
    }
    private func move(for info: any NSDraggingInfo, in list: NSCollectionView, to target: Int)
      -> (id: String, index: Int)?
    {
      let matches = index.matches
      guard info.draggingSource as? NSCollectionView === list, (0...matches.count).contains(target),
        let id = info.draggingPasteboard.string(forType: Self.dragType),
        let from = matches.firstIndex(where: { $0.id == id })
      else { return nil }
      return TabOverviewSheet.move(
        from: IndexSet(integer: from), to: target, visible: matches, in: state.tabs)
    }
    override func arrange(in rect: CGRect) {
      let (ins, inner) = (CGFloat(16), max(0, rect.width - 32))
      let titleH = title.height(for: inner)
      let (searchH, doneS) = (max(22, search.fittingSize.height), done.fittingSize)
      title.place(x: ins, y: ins, width: inner, height: titleH)
      search.place(x: ins, y: title.frame.maxY + 8, width: inner, height: searchH)
      let doneY = max(search.frame.maxY + 8, rect.maxY - 12 - doneS.height)
      done.place(
        x: isLayoutRightToLeft ? ins : rect.maxX - ins - doneS.width, y: doneY, width: doneS.width,
        height: doneS.height)
      let top = search.frame.maxY + 8
      scroll.place(x: rect.minX, y: top, width: rect.width, height: doneY - 8 - top)
      let emptyS = empty.preferredSize(in: .init(width: inner))
      let (box, wid, hgt) = (scroll.frame, emptyS.width, emptyS.height)
      empty.place(x: box.midX - wid / 2, y: box.midY - hgt / 2, width: wid, height: hgt)
    }
    private func localize(_ loc: Locale) {
      guard locale != loc else { return }
      locale = loc
      (title.value, noTabs.value) = (loc.loc("Tabs"), loc.loc("No Tabs"))
      hint.value = loc.loc("Open a session from the sidebar, or start a new tab.")
      done.setTitle(loc.loc("Done"))
      let prompt = loc.loc("Search tabs")
      search.placeholderString = prompt
      search.setAccessibilityLabel(prompt)
      requestLayout()
    }
    override func cancelOperation(_ sender: Any?) { done.performClick(sender) }
  }
  struct MacAttachedPanel<Panel: NSPanel>: NativeControlConfiguration {
    typealias Dismiss = ((() -> Void)?) -> Void
    typealias Coordinator = Void
    typealias Control = Anchor
    let make: (@escaping Dismiss) -> Panel
    let update: (Panel, TabCtx) -> Void
    let dismissed: () -> Void
    func makeControl(context: Context) -> Anchor {
      Anchor().tabWith { $0.setAccessibilityElement(false) }
    }
    func refresh(_ anchor: Anchor, context: Context) { anchor.show(self, in: context.environment) }
    static func releaseControl(_ anchor: Anchor, coordinator: ()) { anchor.stop() }
    final class Anchor: NSView {
      private var request: MacAttachedPanel?
      private var (env, scheduled): (TabCtx, Bool) = (.init(), false)
      private var (panel, afterDismiss): (Panel?, (() -> Void)?) = (nil, nil)
      override func hitTest(_ point: CGPoint) -> NSView? { nil }
      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        schedule()
      }
      fileprivate func show(_ req: MacAttachedPanel, in env: TabCtx) {
        (request, self.env) = (req, env)
        if let panel { req.update(panel, env) } else { schedule() }
      }
      private func schedule() {
        guard request != nil, panel == nil, !scheduled, unsafe window != nil else { return }
        scheduled = true
        MainRunLoop.onMain { [weak self] in self?.present() }
      }
      private func present() {
        scheduled = false
        guard let req = request, panel == nil, let owner = unsafe window else { return }
        let sheet = req.make { [weak self] act in
          self?.afterDismiss = act
          if let cur = self?.panel { cur.sheetParent?.endSheet(cur) }
        }
        panel = sheet
        req.update(sheet, env)
        owner.beginSheet(sheet) { [weak self, weak sheet] _ in
          guard let self, let sheet, panel === sheet else { return }
          let (act, cur) = (afterDismiss, request)
          (afterDismiss, panel, request) = (nil, nil, nil)
          cur?.dismissed()
          act?()
        }
      }
      fileprivate func stop() {
        (request, afterDismiss) = (nil, nil)
        if let cur = panel {
          panel = nil
          cur.sheetParent?.endSheet(cur)
        }
      }
    }
  }
#endif
