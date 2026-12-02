#if os(macOS)
  import AppKit
  import SwiftUI
  import UniformTypeIdentifiers

  /// The table mounts the session's native face until editing or interaction calls for its full controls.
  final class MacSidebarSessionCell: NSTableCellView {
    private var creatorLookup: MacSidebarCreatorTooltip?
    private let observation = MacSidebarCellObservation()
    private let feed = MacSidebarSessionFeed()
    let face = MacSidebarSessionFace()
    private(set) var hosted: MacSidebarCell?
    private var source: MacSidebarSessionSource?
    private var rich: MacSidebarTable.Row?
    private var environment = EnvironmentValues()
    private var current: SessionRow?
    var bindBeforeInteraction: (() -> Void)?
    var canDeferBinding: Bool {
      current != nil && hosted == nil && !hovered && face.editing.field == nil
        && face.dropTarget == nil
    }
    /// A standalone row outside a project keeps its position in its group when a family folds.
    func retainsStandaloneSession(_ id: MacSidebarTable.RowID) -> Bool {
      guard case .session = id, rich?.id == id, let source else { return false }
      return source.snapshot.session.family == nil
    }
    var quickActions = true
    private var hovered = false
    private var area: NSTrackingArea?

    override init(frame: NSRect) {
      super.init(frame: frame)
      mount(face)
      face.willReadActions = { [weak self] in self?.bindIfNeeded() }
      registerForDraggedTypes([.string])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(
      _ source: MacSidebarSessionSource, rich: MacSidebarTable.Row, environment: EnvironmentValues
    ) {
      bindBeforeInteraction = nil
      let reusing = self.rich?.id != rich.id
      self.source = source
      self.rich = rich
      self.environment = environment
      if reusing || current == nil {
        face.dropTarget = nil
        current = source.row(source.snapshot)
        refresh()
      }
      feed.follow(source)
      let feed = feed
      observation.observe {
        source.row(feed.latest ?? source.snapshot)
      } apply: { [weak self] row in
        self?.current = row
        self?.refresh()
      }
    }

    override func viewWillDraw() {
      feed.startIfNeeded()
      observation.startIfNeeded()
      super.viewWillDraw()
    }

    override func prepareForReuse() {
      super.prepareForReuse()
      bindBeforeInteraction = nil
      observation.cancel()
      feed.cancel()
      clearCreatorTooltip()
      face.editing.closeField(in: face)
      face.dropTarget = nil
      current = nil
      source = nil
      rich = nil
      hovered = false
    }

    private func refresh() {
      guard let source, let rich, let row = current else { return }
      if face.supports(environment) {
        if let hosted {
          hosted.removeFromSuperview()
          self.hosted = nil
          registerForDraggedTypes([.string])
          mount(face)
        }
        face.projectBox = source.box
        face.hasNestTarget = source.drag.joinsNest
        face.show(row, in: environment)
        updateFaceInteraction()
      } else {
        let host = hosted ?? MacSidebarCell()
        if hosted == nil {
          clearCreatorTooltip()
          face.editing.closeField(in: face)
          face.dropTarget = nil
          face.removeFromSuperview()
          unregisterDraggedTypes()
          hosted = host
          mount(host)
        }
        host.show(rich, environment: environment, hovered: hovered)
      }
    }

    func tick() {
      if hosted == nil, let current { face.updateAge(current) }
    }

    private func mount(_ child: NSView) {
      child.translatesAutoresizingMaskIntoConstraints = false
      addSubview(child)
      NSLayoutConstraint.activate([
        child.leadingAnchor.constraint(equalTo: leadingAnchor),
        child.trailingAnchor.constraint(equalTo: trailingAnchor),
        child.topAnchor.constraint(equalTo: topAnchor),
        child.bottomAnchor.constraint(equalTo: bottomAnchor),
      ])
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
      updateHover()
    }

    override func mouseExited(with event: NSEvent) {
      guard hovered else { return }
      hovered = false
      if hosted == nil {
        updateFaceInteraction()
        return
      }
      // Keep the menu's owner alive through AppKit's tracking loop.
      RunLoop.main.perform(inModes: [.default]) { [weak self] in
        MainActor.assumeIsolated {
          guard let self, !self.hovered else { return }
          self.updateHover()
        }
      }
    }

    private func bindIfNeeded() {
      guard let update = bindBeforeInteraction else { return }
      bindBeforeInteraction = nil
      update()
      feed.startIfNeeded()
      observation.startIfNeeded()
    }

    private func updateHover() {
      bindIfNeeded()
      if let hosted, let rich {
        hosted.show(rich, environment: environment, hovered: hovered)
      } else {
        updateFaceInteraction()
      }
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
      creatorLookup = MacSidebarCreatorTooltip(request, lookup: lookup) { [weak self] title in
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
      guard hosted == nil, let current else { return super.menu(for: event) }
      return NSHostingMenu(
        rootView: SessionRowMenuItems(menu: current.menu).environment(\.self, environment))
    }

    func dragWriter() -> NSPasteboardItem? {
      bindIfNeeded()
      guard hosted == nil, let drag = source?.drag, let payload = drag.payload else { return nil }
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
      guard hosted == nil, droppedItem(sender) != nil else { return [] }
      let mask = sender.draggingSourceOperationMask
      let operation: NSDragOperation = mask.contains(.move) ? .move : mask.intersection(.copy)
      if !operation.isEmpty {
        face.dropTarget =
          face.hasNestTarget
          ? NSColor(Color.accentColor) : NSColor(ThemeColor.border.resolve(in: environment))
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
      guard hosted == nil, let source else { return false }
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
