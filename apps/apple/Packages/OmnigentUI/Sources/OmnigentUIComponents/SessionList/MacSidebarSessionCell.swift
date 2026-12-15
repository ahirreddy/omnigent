#if os(macOS)
  import AppKit
  import OmnigentPlatform
  import UniformTypeIdentifiers

  final class MacSidebarSessionCell: NSTableCellView {
    private var creatorLookup: SidebarCreatorTooltip?
    private let feed = SidebarSessionFeed()
    let face = MacSidebarSessionFace()
    private var source: SidebarSessionSource?
    private var rowID: MacSidebarTable.RowID?
    private var environment = NativeViewContext()
    private var current: SessionRow?
    var bindBeforeInteraction: (() -> Void)?
    var canDeferBinding: Bool {
      current != nil && !hovered && face.editing.field == nil
        && face.dropTarget == nil
    }
    /// A standalone row outside a project keeps its position in its group when a family folds.
    func retainsStandaloneSession(_ id: MacSidebarTable.RowID) -> Bool {
      guard case .session = id, rowID == id, let source else { return false }
      return source.snapshot.session.family == nil
    }
    weak var table: NSTableView?
    var quickActions = true
    private var hovered = false
    private var area: NSTrackingArea?

    override init(frame: NSRect) {
      super.init(frame: frame)
      // Give the table the shorter height back when a live goal or metadata line disappears.
      setContentHuggingPriority(.defaultHigh, for: .vertical)
      addSubview(face)
      face.willReadActions = { [weak self] in self?.bindIfNeeded() }
      face.selectSession = { [weak self] in
        guard let self, current != nil, environment.isEnabled, let table, table.isEnabled else {
          return false
        }
        let index = table.row(for: self)
        guard index >= 0 else { return false }
        table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        return true
      }
      registerForDraggedTypes([.string])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(
      _ source: SidebarSessionSource, id: MacSidebarTable.RowID, environment: NativeViewContext
    ) {
      bindBeforeInteraction = nil
      let reusing = rowID != id
      self.source = source
      rowID = id
      self.environment = environment
      if reusing { face.dropTarget = nil }
      feed.follow(source) { [weak self] row in
        self?.current = row
        self?.refresh()
      }
    }

    override func viewWillDraw() {
      feed.startIfNeeded()
      super.viewWillDraw()
    }

    override func prepareForReuse() {
      super.prepareForReuse()
      table = nil
      bindBeforeInteraction = nil
      feed.cancel()
      clearCreatorTooltip()
      face.editing.closeField(in: face)
      face.dropTarget = nil
      current = nil
      source = nil
      rowID = nil
      hovered = false
    }

    private func refresh() {
      guard let source, let row = current else { return }
      face.projectBox = source.box
      face.hasNestTarget = source.drag.joinsNest
      let previousHeight = face.intrinsicContentSize.height
      face.show(row, in: environment)
      if previousHeight != face.intrinsicContentSize.height { invalidateIntrinsicContentSize() }
      updateFaceInteraction()
    }

    func tick() {
      if let current { face.updateAge(current) }
    }

    override var intrinsicContentSize: NSSize { face.intrinsicContentSize }

    override func layout() {
      super.layout()
      if face.frame != bounds { face.frame = bounds }
    }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      guard area == nil else { return }
      let area = NSTrackingArea(
        rect: .zero, options: [.inVisibleRect, .activeInActiveApp, .mouseEnteredAndExited],
        owner: self)
      addTrackingArea(area)
      self.area = area
    }

    override func mouseEntered(with event: NSEvent) {
      guard !hovered else { return }
      hovered = true
      bindIfNeeded()
      updateFaceInteraction()
    }

    override func mouseExited(with event: NSEvent) {
      guard hovered else { return }
      hovered = false
      updateFaceInteraction()
    }

    private func bindIfNeeded() {
      guard let update = bindBeforeInteraction else { return }
      bindBeforeInteraction = nil
      update()
      feed.startIfNeeded()
    }

    private func updateFaceInteraction() {
      updateCreatorTooltip()
      face.updateInteraction(
        selected: source?.selected == true, hovered: hovered,
        quickActions: quickActions, in: environment)
    }

    private func updateCreatorTooltip() {
      guard let row = current, let lookup = row.creatorLookup,
        let request = lookup.request(
          for: row.session.id, creator: row.info.creatorSessionID, hovered: hovered)
      else {
        clearCreatorTooltip()
        return
      }
      if creatorLookup?.request == request { return }
      face.creatorTitle = "…"
      face.updateAge(row)
      creatorLookup = SidebarCreatorTooltip(request, lookup: lookup) { [weak self] title in
        guard let self, self.creatorLookup?.request == request, let current = self.current else {
          return
        }
        self.face.creatorTitle = title
        self.face.updateAge(current)
      }
    }

    private func clearCreatorTooltip() {
      guard creatorLookup != nil else { return }
      creatorLookup = nil
      face.creatorTitle = nil
      if let current { face.updateAge(current) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
      bindIfNeeded()
      guard let current else { return super.menu(for: event) }
      return current.menu.nativeMenu(in: environment)
    }

    func dragWriter() -> NSPasteboardItem? {
      bindIfNeeded()
      guard let drag = source?.drag, let payload = drag.payload else { return nil }
      let item = NSPasteboardItem()
      item.setString(payload, forType: .string)
      if let account = drag.gridAccount,
        let data = try? JSONEncoder().encode(GridSessionDrag(id: drag.id, account: account))
      {
        item.setData(data, forType: .init(UTType.gridSession.identifier))
      }
      return item
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
      bindIfNeeded()
      guard droppedItem(sender) != nil else { return [] }
      let mask = sender.draggingSourceOperationMask
      let operation: NSDragOperation = mask.contains(.move) ? .move : mask.intersection(.copy)
      if !operation.isEmpty {
        face.dropTarget =
          face.hasNestTarget
          ? NativeColor.systemAccent : ThemeColor.border.resolve(in: environment)
      }
      return operation
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
      face.dropTarget = nil
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
      face.dropTarget = nil
      guard let item = droppedItem(sender) else { return false }
      return drop(item, at: face.convert(sender.draggingLocation, from: nil).y)
    }

    func drop(_ item: SidebarDragItem, at offset: CGFloat) -> Bool {
      bindIfNeeded()
      guard let source else { return false }
      let zone =
        source.drag.joinsNest
        ? SidebarRowDropZone.at(offset, height: Theme.Control.sidebarRow) : .row
      return source.drop(item, zone)
    }

    private func droppedItem(_ sender: any NSDraggingInfo) -> SidebarDragItem? {
      sender.draggingPasteboard.string(forType: .string).flatMap(SidebarDragItem.init(payload:))
    }
  }
#endif
