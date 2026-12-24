#if os(macOS)
  public import AppKit
  import OmnigentCoreFFI
  public import OmnigentPlatform

  private typealias OverviewSource = NSCollectionViewDiffableDataSource<Int, MacTabOverviewRow.ID>

  /// The Mac overview filters and reuses its cards within a single AppKit view.
  struct MacTabOverviewCollection: NativeControlConfiguration {
    let state: TabsState
    let actions: TabActions
    let dismiss: @MainActor () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    typealias Control = MacOverviewSheetContent
    func makeControl(context: Context) -> MacOverviewSheetContent {
      makeContent(coordinator: context.coordinator)
    }

    func makeContent(coordinator: Coordinator) -> MacOverviewSheetContent {
      let scroll = MacOverviewScrollView()
      scroll.hasVerticalScroller = true
      scroll.autohidesScrollers = true
      scroll.drawsBackground = false
      let collection = MacOverviewCollectionView(frame: scroll.contentView.bounds)
      let layout = MacOverviewFlowLayout()
      layout.minimumLineSpacing = 2
      layout.sectionInset = NSEdgeInsets(top: 8, left: 10, bottom: 8, right: 10)
      collection.collectionViewLayout = layout
      collection.autoresizingMask = [.width]
      collection.isSelectable = true
      collection.allowsMultipleSelection = false
      collection.backgroundColors = [.clear]
      collection.delegate = coordinator
      collection.register(MacOverviewItem.self, forItemWithIdentifier: MacOverviewItem.reuseID)
      collection.registerForDraggedTypes([Coordinator.dragType])
      collection.setDraggingSourceOperationMask(.move, forLocal: true)
      collection.setDraggingSourceOperationMask([], forLocal: false)
      scroll.documentView = collection
      coordinator.attach(collection)
      let content = MacOverviewSheetContent(scroll: scroll)
      content.search.delegate = coordinator
      content.done.target = coordinator
      content.done.action = #selector(Coordinator.finish)
      return content
    }

    func refresh(_ content: MacOverviewSheetContent, context: Context) {
      show(content, coordinator: context.coordinator, environment: context.environment)
    }

    func show(
      _ content: MacOverviewSheetContent, coordinator: Coordinator, environment: NativeViewContext
    ) {
      content.localize(environment.locale)
      content.empty.isHidden =
        !state.tabs.isEmpty || (!state.recentlyClosed.isEmpty && actions.reopenClosed != nil)
      coordinator.update(self, environment: environment)
    }

    @MainActor
    final class Coordinator: NSObject, NSCollectionViewDelegateFlowLayout, NSSearchFieldDelegate {
      static let dragType = NSPasteboard.PasteboardType("ai.omnigent.tab-overview-row")
      private var data: OverviewSource?
      private weak var collection: MacOverviewCollectionView?
      private var searchIndex = TabOverviewSearchIndex()
      private var query = ""
      private var matches: [TabItemState]
      private var parent: MacTabOverviewCollection
      private var rows: [MacTabOverviewRow] = []
      private var byID: [MacTabOverviewRow.ID: MacTabOverviewRow] = [:]
      private var environment = NativeViewContext()

      init(_ parent: MacTabOverviewCollection) {
        self.parent = parent
        matches = parent.state.tabs
        searchIndex.replaceTabs(parent.state.tabs)
      }

      @objc func finish() { parent.dismiss() }

      func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSSearchField, field.stringValue != query else {
          return
        }
        query = field.stringValue
        matches = searchIndex.matches(query)
        refresh()
      }

      func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector)
        -> Bool
      {
        guard selector == #selector(NSResponder.insertNewline(_:)), !textView.hasMarkedText() else {
          return false
        }
        finish()
        return true
      }

      func attach(_ collection: MacOverviewCollectionView) {
        self.collection = collection
        data = OverviewSource(collectionView: collection) { [weak self] collection, path, id in
          let item = collection.makeItem(withIdentifier: MacOverviewItem.reuseID, for: path)
          if let item = item as? MacOverviewItem { self?.configure(item, id: id) }
          return item
        }
      }

      func update(
        _ parent: MacTabOverviewCollection, environment: NativeViewContext
      ) {
        if self.parent.state.tabs != parent.state.tabs {
          searchIndex.replaceTabs(parent.state.tabs)
          matches = searchIndex.matches(query)
        }
        self.parent = parent
        self.environment = environment
        refresh()
      }

      private func refresh() {
        guard let collection else { return }
        rows = MacTabOverviewRow.rows(
          matches: matches, closed: parent.state.recentlyClosed,
          canReopen: parent.actions.reopenClosed != nil)
        byID = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
        let ids = rows.map(\.id)
        if ids != data?.snapshot().itemIdentifiers {
          var snapshot = NSDiffableDataSourceSnapshot<Int, MacTabOverviewRow.ID>()
          snapshot.appendSections([0])
          snapshot.appendItems(ids)
          data?.apply(snapshot, animatingDifferences: false)
        }
        for case let item as MacOverviewItem in collection.visibleItems() {
          if let id = item.rowID { configure(item, id: id) }
        }
      }

      private func configure(_ item: MacOverviewItem, id: MacTabOverviewRow.ID) {
        guard let row = byID[id] else { return }
        item.show(
          row, selected: parent.state.selectedID, canReopen: parent.actions.reopenTab != nil,
          environment: environment)
        item.card.activate = { [weak self] in
          guard let self, let current = self.byID[id] else { return }
          current.activate(with: self.parent.actions, dismiss: self.parent.dismiss)
        }
        item.card.closeTab = { [weak self] in
          guard let self, case .tab(let tab) = self.byID[id], tab.isClosable else { return }
          self.parent.actions.close(tab.id)
        }
        item.card.tabMenu = { [weak self] in
          guard let self, case .tab(let tab) = self.byID[id] else { return nil }
          return TabContextMenu(
            tab: tab, actions: self.parent.actions,
            canCloseToRight: self.parent.state.unpinned.last?.id != tab.id,
            isSplit: self.parent.state.split != nil,
            numberedPanes: self.parent.state.numberedPanes
          ).macMenu(copy: self.environment.copyWithConfirmation)
        }
      }

      func collectionView(
        _ collectionView: NSCollectionView, layout: NSCollectionViewLayout,
        sizeForItemAt indexPath: IndexPath
      ) -> NSSize {
        let insets = (layout as? NSCollectionViewFlowLayout)?.sectionInset ?? .init()
        let width = max(1, collectionView.bounds.width - insets.left - insets.right)
        if rows.indices.contains(indexPath.item), case .tab = rows[indexPath.item] {
          return NSSize(width: width, height: 44)
        }
        return NSSize(width: width, height: 30)
      }

      func collectionView(
        _ collectionView: NSCollectionView, pasteboardWriterForItemAt indexPath: IndexPath
      ) -> (any NSPasteboardWriting)? {
        guard rows.indices.contains(indexPath.item), case .tab(let tab) = rows[indexPath.item]
        else { return nil }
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
        let target = unsafe proposedDropIndexPath.pointee.item
        guard move(for: draggingInfo, in: collectionView, to: target) != nil else { return [] }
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
        parent.actions.move(move.id, move.index)
        return true
      }

      private func move(
        for info: any NSDraggingInfo, in collection: NSCollectionView, to target: Int
      ) -> (id: String, index: Int)? {
        guard info.draggingSource as? NSCollectionView === collection,
          (0...matches.count).contains(target),
          let id = info.draggingPasteboard.string(forType: Self.dragType),
          let from = matches.firstIndex(where: { $0.id == id })
        else { return nil }
        return TabOverviewSheet.move(
          from: IndexSet(integer: from), to: target, visible: matches, in: parent.state.tabs)
      }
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
        swiped = item.card
        distance = 0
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

  // MARK: - MacOverviewItem

  final class MacOverviewItem: NSCollectionViewItem {
    static let reuseID = NSUserInterfaceItemIdentifier("tab-overview-item")
    private(set) var rowID: MacTabOverviewRow.ID?
    private struct Display: Equatable {
      let row: MacTabOverviewRow
      let selected: Bool
      let canReopen: Bool
      let scheme: InterfaceScheme
      let contrast: InterfaceContrast
      let theme: OmnigentTheme
      let active: Bool
      let reduceMotion: Bool
    }
    private var display: Display?
    let card = MacOverviewCard()

    override func loadView() { view = card }

    func show(
      _ row: MacTabOverviewRow, selected: String?, canReopen: Bool, environment: NativeViewContext
    ) {
      let next = Display(
        row: row, selected: row.id == selected.map(MacTabOverviewRow.ID.tab), canReopen: canReopen,
        scheme: environment.colorScheme, contrast: environment.colorSchemeContrast,
        theme: environment.omnigentTheme,
        active: environment.appearsActive && environment.windowIsActive,
        reduceMotion: environment.accessibilityReduceMotion)
      guard display != next else { return }
      display = next
      if row.id != rowID { card.resetSwipe() }
      rowID = row.id
      card.show(row, selected: selected, canReopen: canReopen, environment: environment)
    }

    override func prepareForReuse() {
      super.prepareForReuse()
      rowID = nil
      display = nil
      card.clear()
    }
  }

  final class MacOverviewCard: NSView, NSGestureRecognizerDelegate {
    private let icon = MacTabFaceIcon()
    private let auxiliaryIcon = NSImageView()
    private let name = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    private let pin = NSImageView()
    private let check = NSImageView()
    private let status = MacTabStatusViews()
    private let close = NSButton()
    private var acceptsPress = false
    private var closable = false
    private var tracking: NSTrackingArea?
    private var hovered = false
    private var revealed = false
    private var fullRow = false
    var activate: () -> Void = {}
    var closeTab: () -> Void = {}
    var tabMenu: () -> NSMenu? = { nil }

    @objc var drawnText: String { name.stringValue + "\t" + detail.stringValue }

    override init(frame: NSRect) {
      super.init(frame: frame)
      name.lineBreakMode = .byTruncatingTail
      detail.lineBreakMode = .byTruncatingTail
      detail.font = .preferredFont(forTextStyle: .caption1)
      detail.textColor = .secondaryLabelColor
      pin.image = MacTabFaceView.symbol("pin.fill", size: 10)
      pin.contentTintColor = .secondaryLabelColor
      check.image = MacTabFaceView.symbol("checkmark", size: 12)
      close.image = MacTabFaceView.symbol("xmark", size: 10, weight: .semibold)
      close.isBordered = false
      close.title = ""
      close.imagePosition = .imageOnly
      close.target = self
      close.action = #selector(closePressed)
      close.toolTip = String(localized: "Close Tab")
      for child in [icon, auxiliaryIcon, name, detail, pin, check, status.image] {
        child.setAccessibilityElement(false)
        addSubview(child)
      }
      addSubview(close)
      let click = NSClickGestureRecognizer(target: self, action: #selector(pressed))
      click.delaysPrimaryMouseButtonEvents = false
      click.delegate = self
      addGestureRecognizer(click)
      setAccessibilityElement(true)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(
      _ row: MacTabOverviewRow, selected: String?, canReopen: Bool, environment: NativeViewContext
    ) {
      var symbol: String?
      var badge: TabStatus = .none
      var isPinned = false
      var isSelected = false
      var heading = false
      closable = false
      fullRow = false
      acceptsPress = true
      detail.stringValue = ""
      switch row {
      case .tab(let tab):
        fullRow = true
        isSelected = tab.id == selected
        isPinned = tab.isPinned
        badge = tab.status
        closable = tab.isClosable
        detail.stringValue = TabOverviewSheet.detail(tab)
        icon.show(tab, selected: isSelected, environment: environment)
        close.setAccessibilityIdentifier("tab-overview-close-\(tab.id)")
        close.setAccessibilityLabel("Close \(tab.displayTitle)")
      case .newTab: symbol = "plus"
      case .reopen: symbol = "arrow.uturn.backward"
      case .closed(let tab):
        symbol = tab.kind.systemImage
        acceptsPress = canReopen
      case .heading:
        heading = true
        acceptsPress = false
      }
      name.stringValue = row.title
      name.font =
        heading ? .preferredFont(forTextStyle: .headline) : .preferredFont(forTextStyle: .body)
      name.textColor = heading ? .secondaryLabelColor : .labelColor
      auxiliaryIcon.isHidden = symbol == nil
      if let symbol { auxiliaryIcon.image = MacTabFaceView.symbol(symbol, size: 13) }
      icon.isHidden = !fullRow
      detail.isHidden = !fullRow
      pin.isHidden = !isPinned
      check.isHidden = !isSelected
      status.show(badge, in: self, environment: environment)
      setAccessibilityCustomActions(closable ? [closeAction] : [])
      refreshClose()
      setAccessibilityIdentifier(row.identifier)
      setAccessibilityRole(
        heading ? .init(rawValue: "AXHeading") : acceptsPress ? .button : .staticText)
      setAccessibilityLabel(
        [row.title, fullRow ? detail.stringValue : nil, isPinned ? "Pinned" : nil]
          .compactMap(\.self).joined(separator: ", "))
      setAccessibilitySelected(isSelected)
      needsLayout = true
    }

    func clear() {
      activate = {}
      closeTab = {}
      tabMenu = { nil }
      hovered = false
      resetSwipe()
      status.show(.none, in: self, environment: .init())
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
      if close.isHidden != hidden {
        close.isHidden = hidden
        needsLayout = true
      }
    }

    @objc private func pressed() { if acceptsPress { activate() } }
    @objc private func closePressed() { if closable { closeTab() } }

    override func accessibilityPerformPress() -> Bool {
      guard acceptsPress else { return false }
      activate()
      return true
    }

    private lazy var closeAction = NSAccessibilityCustomAction(name: String(localized: "Close Tab"))
    { [weak self] in
      guard let self, self.closable else { return false }
      self.closeTab()
      return true
    }

    override func menu(for event: NSEvent) -> NSMenu? { tabMenu() ?? super.menu(for: event) }

    func gestureRecognizer(
      _ gestureRecognizer: NSGestureRecognizer, shouldAttemptToRecognizeWith event: NSEvent
    ) -> Bool {
      acceptsPress
        && (close.isHidden || !close.frame.contains(convert(event.locationInWindow, from: nil)))
    }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let tracking { removeTrackingArea(tracking) }
      let area = NSTrackingArea(
        rect: .zero, options: [.inVisibleRect, .activeInActiveApp, .mouseEnteredAndExited],
        owner: self)
      tracking = area
      addTrackingArea(area)
    }

    override func mouseEntered(with event: NSEvent) {
      hovered = true
      refreshClose()
    }
    override func mouseExited(with event: NSEvent) {
      hovered = false
      refreshClose()
    }

    override func layout() {
      super.layout()
      let rtl = userInterfaceLayoutDirection == .rightToLeft
      func slot(_ leading: CGFloat, _ width: CGFloat, _ height: CGFloat, _ offset: CGFloat = 0)
        -> NSRect
      {
        NSRect(
          x: rtl ? bounds.width - leading - width : leading,
          y: floor((bounds.height - height) / 2 + offset),
          width: width, height: height)
      }
      let iconSize = Theme.Control.icon
      icon.frame = slot(8, iconSize, iconSize)
      auxiliaryIcon.frame = icon.frame
      let leading = !fullRow && auxiliaryIcon.isHidden ? 8 : 8 + iconSize + Theme.Spacing.medium
      var trailing = bounds.width - 8
      for (view, size) in [
        (close as NSView, CGFloat(22)), (check, 14), (status.image, status.width), (pin, 12),
      ] {
        if view === status.image {
          if size > 0 {
            trailing -= size
            status.layout(in: slot(trailing, size, size))
            trailing -= 6
          }
        } else if !view.isHidden {
          trailing -= size
          view.frame = slot(trailing, size, size)
          trailing -= 6
        }
      }
      let width = max(0, trailing - leading)
      let nameHeight = name.intrinsicContentSize.height
      let detailHeight = detail.intrinsicContentSize.height
      name.frame = slot(leading, width, nameHeight, fullRow ? (detailHeight + 2) / 2 : 0)
      if fullRow { detail.frame = slot(leading, width, detailHeight, -(nameHeight + 2) / 2) }
    }
  }

  // MARK: - MacOverviewSheetContent

  final class MacOverviewSheetContent: NSView {
    let search = NSSearchField()
    let done = NSButton(title: "", target: nil, action: nil)
    let empty = NSStackView()
    private let title = NSTextField(labelWithString: "")
    private let noTabs = NSTextField(labelWithString: "")
    private let hint = NSTextField(wrappingLabelWithString: "")
    private var locale: Locale?

    init(scroll: NSScrollView) {
      super.init(frame: .zero)
      title.font = .preferredFont(forTextStyle: .headline, options: [:])
      noTabs.font = title.font
      hint.alignment = .center
      hint.textColor = .secondaryLabelColor
      let symbol = NSImageView(
        image: NSImage(systemSymbolName: "square.on.square", accessibilityDescription: nil)
          ?? NSImage())
      symbol.contentTintColor = .secondaryLabelColor
      symbol.symbolConfiguration = .init(pointSize: 24, weight: .regular)
      for label in [symbol, noTabs, hint] { empty.addArrangedSubview(label) }
      empty.orientation = .vertical
      empty.alignment = .centerX
      setAccessibilityElement(true)
      setAccessibilityIdentifier("tab-overview-sheet")
      setAccessibilityRole(.group)
      search.setAccessibilityIdentifier("tab-overview-search")
      search.sendsSearchStringImmediately = true
      done.setAccessibilityIdentifier("tab-overview-done")
      done.bezelStyle = .rounded
      done.keyEquivalent = "\r"
      for child in [title, search, scroll, empty, done] {
        child.translatesAutoresizingMaskIntoConstraints = false
        addSubview(child)
      }
      NSLayoutConstraint.activate([
        title.topAnchor.constraint(equalTo: topAnchor, constant: 16),
        title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
        search.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 8),
        search.leadingAnchor.constraint(equalTo: title.leadingAnchor),
        search.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
        scroll.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 8),
        scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
        scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
        scroll.bottomAnchor.constraint(equalTo: done.topAnchor, constant: -8),
        done.trailingAnchor.constraint(equalTo: search.trailingAnchor),
        done.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
        empty.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
        empty.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
        empty.widthAnchor.constraint(lessThanOrEqualTo: scroll.widthAnchor, constant: -32),
      ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func localize(_ locale: Locale) {
      guard self.locale != locale else { return }
      self.locale = locale
      title.stringValue = String(localized: "Tabs", locale: locale)
      noTabs.stringValue = String(localized: "No Tabs", locale: locale)
      hint.stringValue = String(
        localized: "Open a session from the sidebar, or start a new tab.", locale: locale)
      done.title = String(localized: "Done", locale: locale)
      let prompt = String(localized: "Search tabs", locale: locale)
      search.placeholderString = prompt
      search.setAccessibilityLabel(prompt)
    }

    override func cancelOperation(_ sender: Any?) { done.performClick(sender) }
  }

  // MARK: - MacTabOverviewMenu

  struct MacTabOverviewMenu: NativeControlConfiguration {
    let state: TabsState
    let actions: TabActions
    let showAll: () -> Void

    typealias Coordinator = Void
    typealias Control = Button
    func makeControl(context: Context) -> Button { Button(frame: .zero, pullsDown: true) }

    func refresh(_ button: Button, context: Context) {
      button.configure(self, locale: context.environment.locale)
    }

    final class Button: NSPopUpButton, NSMenuDelegate {
      private var overview: MacTabOverviewMenu?
      private var needsItems = true
      private var locale = Locale.current

      override init(frame: NSRect, pullsDown flag: Bool) {
        super.init(frame: frame, pullsDown: flag)
        configureTabMenuFace("chevron.down", size: 12, weight: .semibold, id: "tab-overview")
        menu?.delegate = self
      }

      @available(*, unavailable)
      required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

      func configure(_ overview: MacTabOverviewMenu, locale: Locale) {
        let count = overview.state.tabs.count
        if self.overview?.state.tabs.count != count || self.locale != locale {
          let label = String(localized: "Tab overview, \(count) tabs", locale: locale)
          toolTip = String(localized: "Search and switch tabs", locale: locale)
          setAccessibilityLabel(label)
          cell?.setAccessibilityLabel(label)
        }
        self.locale = locale
        self.overview = overview
        needsItems = true
      }

      func menuNeedsUpdate(_ menu: NSMenu) {
        guard needsItems, let overview else { return }
        needsItems = false
        // A pull-down reserves its first item for the button face.
        while menu.numberOfItems > 1 { menu.removeItem(at: menu.numberOfItems - 1) }
        for tab in overview.state.tabs {
          let item = append(
            tab.displayTitle, tab.kind.systemImage, #selector(selectTab(_:)), to: menu)
          item.representedObject = tab.id
          item.state = tab.id == overview.state.selectedID ? .on : .off
        }
        if !overview.state.tabs.isEmpty { menu.addItem(.separator()) }
        _ = append(
          String(localized: "Show All Tabs", locale: locale), "square.grid.2x2",
          #selector(openOverview), to: menu)
        if overview.actions.reopenClosed != nil {
          _ = append(
            String(localized: "Reopen Closed Tab", locale: locale), "arrow.uturn.backward",
            #selector(reopenClosed), to: menu)
        }
        if !overview.state.recentlyClosed.isEmpty {
          menu.addItem(.separator())
          menu.addItem(.sectionHeader(title: String(localized: "Recently Closed", locale: locale)))
          for tab in overview.state.recentlyClosed.prefix(8) {
            let item = append(
              tab.displayTitle, tab.kind.systemImage, #selector(reopenTab(_:)), to: menu)
            item.representedObject = tab.id
            item.setAccessibilityIdentifier("reopen-tab-\(tab.id)")
            item.isEnabled = overview.actions.reopenTab != nil
          }
        }
      }

      private func append(_ title: String, _ symbol: String, _ action: Selector, to menu: NSMenu)
        -> NSMenuItem
      {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        menu.addItem(item)
        return item
      }

      @objc private func selectTab(_ item: NSMenuItem) {
        guard let overview, let id = item.representedObject as? String,
          overview.state.tabs.contains(where: { $0.id == id })
        else { return }
        overview.actions.select(id)
      }

      @objc private func reopenTab(_ item: NSMenuItem) {
        guard let overview, let id = item.representedObject as? String,
          overview.state.recentlyClosed.contains(where: { $0.id == id })
        else { return }
        overview.actions.reopenTab?(id)
      }

      @objc private func openOverview() { overview?.showAll() }
      @objc private func reopenClosed() { overview?.actions.reopenClosed?() }
    }
  }

  // MARK: - MacAttachedPanel

  /// Presents a native sheet on the window that contains this anchor.
  public struct MacAttachedPanel<Panel: NSPanel>: NativeControlConfiguration {
    /// Closes the sheet and runs the supplied action after dismissal.
    public typealias Dismiss = ((() -> Void)?) -> Void

    private let make: (@escaping Dismiss) -> Panel
    private let update: (Panel, NativeViewContext) -> Void
    private let dismissed: () -> Void

    /// Creates a presenter that updates its panel in the current environment.
    public init(
      make: @escaping (@escaping Dismiss) -> Panel,
      update: @escaping (Panel, NativeViewContext) -> Void, dismissed: @escaping () -> Void
    ) {
      self.make = make
      self.update = update
      self.dismissed = dismissed
    }

    /// The anchor manages its own panel without a separate coordinator.
    public typealias Coordinator = Void
    /// The view that locates the presenting window.
    public typealias Control = Anchor

    /// Creates the invisible anchor for the presenting window.
    public func makeControl(context: Context) -> Anchor {
      let anchor = Anchor()
      anchor.setAccessibilityElement(false)
      return anchor
    }

    /// Keeps the panel and its callbacks in sync with the current request.
    public func refresh(_ anchor: Anchor, context: Context) {
      anchor.show(self, in: context.environment)
    }

    /// Ends the sheet when its presenting view leaves the hierarchy.
    public static func releaseControl(_ anchor: Anchor, coordinator: ()) { anchor.stop() }

    /// Connects the native sheet to the window containing the presenter.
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
        self.request = request
        self.environment = environment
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
