#if os(macOS)
  import AppKit
  import Observation
  import SwiftUI
  import UniformTypeIdentifiers

  struct MacSidebarSessionSource {
    var selected: Bool
    var drag: SidebarRowDrag
    var box: SidebarBoxPart?
    var read: @MainActor () -> SessionRow
    var drop: @MainActor (SidebarDragItem) -> Bool
  }

  /// The table mounts the session's native face until editing or interaction calls for its full controls.
  final class MacSidebarSessionCell: NSTableCellView {
    @Observable fileprivate final class Watch { var generation = 0 }
    private let watch = Watch()
    let face = MacSidebarSessionFace()
    private(set) var hosted: MacSidebarCell?
    private var source: MacSidebarSessionSource?
    private var rich: MacSidebarTable.Row?
    private var environment = EnvironmentValues()
    private var current: SessionRow?
    var quickActions = true
    private var hovered = false
    private var area: NSTrackingArea?

    override init(frame: NSRect) {
      super.init(frame: frame)
      mount(face)
      registerForDraggedTypes([.string])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(
      _ source: MacSidebarSessionSource, rich: MacSidebarTable.Row, environment: EnvironmentValues
    ) {
      self.source = source
      self.rich = rich
      self.environment = environment
      refresh()
    }

    private func refresh() {
      guard let source, let rich else { return }
      watch.generation += 1
      let generation = watch.generation
      let row = withObservationTracking {
        _ = watch.generation
        return source.read()
      } onChange: { [weak self] in
        if Thread.isMainThread {
          MainActor.assumeIsolated { self?.scheduleRefresh(generation) }
        } else {
          MainRunLoop.perform { [weak self] in
            MainActor.assumeIsolated { self?.scheduleRefresh(generation) }
          }
        }
      }
      current = row
      if !source.drag.joinsNest, face.supports(row, in: environment) {
        if let hosted {
          hosted.removeFromSuperview()
          self.hosted = nil
          registerForDraggedTypes([.string])
          mount(face)
        }
        face.projectBox = source.box
        face.show(row, in: environment)
        updateFaceInteraction()
      } else {
        let host = hosted ?? MacSidebarCell()
        if hosted == nil {
          face.removeFromSuperview()
          unregisterDraggedTypes()
          hosted = host
          mount(host)
        }
        host.show(rich, environment: environment, hovered: hovered)
      }
    }

    private func scheduleRefresh(_ generation: Int) {
      guard watch.generation == generation else { return }
      MainRunLoop.perform { [weak self] in
        MainActor.assumeIsolated {
          guard let self, self.watch.generation == generation else { return }
          self.refresh()
        }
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

    private func updateHover() {
      if let hosted, let rich {
        hosted.show(rich, environment: environment, hovered: hovered)
      } else {
        updateFaceInteraction()
      }
    }

    private func updateFaceInteraction() {
      face.updateInteraction(
        selected: source?.selected == true, hovered: hovered,
        quickActions: quickActions, in: environment)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
      guard hosted == nil, let current else { return super.menu(for: event) }
      return NSHostingMenu(
        rootView: SessionRowMenuItems(menu: current.menu).environment(\.self, environment))
    }

    func dragWriter() -> NSPasteboardItem? {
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
      guard hosted == nil, droppedItem(sender) != nil else { return [] }
      let mask = sender.draggingSourceOperationMask
      return mask.contains(.move) ? .move : mask.intersection(.copy)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
      guard hosted == nil, let item = droppedItem(sender) else { return false }
      return source?.drop(item) == true
    }

    private func droppedItem(_ sender: any NSDraggingInfo) -> SidebarDragItem? {
      sender.draggingPasteboard.string(forType: .string).flatMap(SidebarDragItem.init(payload:))
    }
  }
#endif
