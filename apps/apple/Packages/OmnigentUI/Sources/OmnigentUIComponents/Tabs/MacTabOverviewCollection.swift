#if os(macOS)
  import AppKit
  import OmnigentPlatform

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
#endif
