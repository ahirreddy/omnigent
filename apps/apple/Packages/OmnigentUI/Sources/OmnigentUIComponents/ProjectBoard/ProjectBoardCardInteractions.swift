#if os(macOS)
  import AppKit
  import OmnigentPlatform

  extension ProjectBoardCardView: NSDraggingSource {
    func updateAccessibility(_ card: ProjectBoardCard) {
      let id = card.id
      identify("project-board-card-\(id)")
      setAccessibilityLabel(ProjectBoardCardMeta.label(card))
      more.setAccessibilityLabel("Actions for \(card.session.title)")
      peek.setAccessibilityLabel("Quick view \(card.session.title)")
      var actions = (rowMenu?.accessibleActions ?? []).filter(\.enabled)
      if board?.actions.quickView != nil {
        actions.append(
          .init(title: "Quick view", perform: { [weak self] in self?.openQuickView() }))
      }
      setAccessibilityCustomActions(
        actions.map { action in
          NSAccessibilityCustomAction(name: action.title) { [weak self] in
            MainActor.assumeIsolated {
              guard self?.card?.id == id, self?.board?.context.isEnabled == true else {
                return false
              }
              action.perform()
              return true
            }
          }
        })
    }

    override func accessibilityPerformPress() -> Bool { open() }

    override func menu(for event: NSEvent) -> NSMenu? {
      guard let board else { return nil }
      return rowMenu?.nativeMenu(in: board.context, includesGadgets: false)
    }

    func showActions() {
      guard let board, let rowMenu else { return }
      rowMenu.nativeMenu(in: board.context, includesGadgets: false).popUp(
        positioning: nil,
        at: CGPoint(x: 0, y: more.bounds.maxY), in: more)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
      guard let hit = super.hitTest(point) else { return nil }
      return hit === more || hit === peek ? hit : self
    }

    override func mouseEntered(with event: NSEvent) { setHover(true) }
    override func mouseExited(with event: NSEvent) { setHover(false) }

    override func mouseDown(with event: NSEvent) {
      guard let board, let card, board.context.isEnabled else { return }
      _ = unsafe window?.makeFirstResponder(board)
      board.moveFocus(to: card.id)
      start = event.locationInWindow
    }

    override func mouseUp(with event: NSEvent) {
      defer { start = nil }
      if start != nil, bounds.contains(convert(event.locationInWindow, from: nil)) { open() }
    }

    override func mouseDragged(with event: NSEvent) {
      let point = event.locationInWindow
      guard let start, hypot(point.x - start.x, point.y - start.y) >= 4,
        let board, let card
      else { return }
      self.start = nil
      let pasteboard = NSPasteboardItem()
      pasteboard.setString(ProjectBoardDrag.payload(card.id), forType: .string)
      let item = NSDraggingItem(pasteboardWriter: pasteboard)
      let image = NSImage(size: bounds.size)
      if let bitmap = bitmapImageRepForCachingDisplay(in: bounds) {
        cacheDisplay(in: bounds, to: bitmap)
        image.addRepresentation(bitmap)
      }
      item.setDraggingFrame(bounds, contents: image)
      board.drag(card.id)
      _ = beginDraggingSession(with: [item], event: event, source: self)
    }

    func draggingSession(
      _ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation { context == .withinApplication ? .move : [] }

    func draggingSession(
      _ session: NSDraggingSession, endedAt point: NSPoint,
      operation: NSDragOperation
    ) {
      board?.finishDrag()
    }
  }
#else
  import OmnigentPlatform
  import UIKit
  import UniformTypeIdentifiers

  extension ProjectBoardCardView: UIDragInteractionDelegate, UIContextMenuInteractionDelegate {
    func installInteractions() {
      surface.addTarget(self, action: #selector(activate), for: .primaryActionTriggered)
      surface.addInteraction(UIContextMenuInteraction(delegate: self))
      let drag = UIDragInteraction(delegate: self)
      drag.isEnabled = true
      surface.addInteraction(drag)
      addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hover(_:))))
      more.showsMenuAsPrimaryAction = true
    }

    @objc private func activate() {
      if let card {
        _ = board?.becomeFirstResponder()
        board?.moveFocus(to: card.id)
      }
      open()
    }

    @objc private func hover(_ gesture: UIHoverGestureRecognizer) {
      setHover(gesture.state == .began || gesture.state == .changed)
    }

    func updateAccessibility(_ card: ProjectBoardCard) {
      let id = card.id
      surface.identify("project-board-card-\(id)")
      surface.accessibilityLabel = ProjectBoardCardMeta.label(card)
      surface.isEnabled = board?.context.isEnabled == true
      more.accessibilityLabel = "Actions for \(card.session.title)"
      peek.accessibilityLabel = "Quick view \(card.session.title)"
      var actions = (rowMenu?.accessibleActions ?? []).filter(\.enabled)
      if board?.actions.quickView != nil, board?.isPaged == false {
        actions.append(
          .init(title: "Quick view", perform: { [weak self] in self?.openQuickView() }))
      }
      surface.accessibilityCustomActions = actions.map { action in
        UIAccessibilityCustomAction(name: action.title) { [weak self] _ in
          guard self?.card?.id == id, self?.board?.context.isEnabled == true else { return false }
          action.perform()
          return true
        }
      }
      showActions()
    }

    func showActions() {
      more.menu = UIMenu(children: [
        UIDeferredMenuElement.uncached { [weak self] complete in
          MainActor.assumeIsolated { complete(self?.actionsMenu()?.children ?? []) }
        }
      ])
    }

    private func actionsMenu() -> UIMenu? {
      guard let board, let card else { return nil }
      return rowMenu?.nativeMenu(in: board.context, includesGadgets: false) { [weak self] in
        self?.card?.id == card.id
      }
    }

    func contextMenuInteraction(
      _ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
      UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
        self?.actionsMenu()
      }
    }

    func dragInteraction(
      _ interaction: UIDragInteraction, itemsForBeginning session: any UIDragSession
    ) -> [UIDragItem] {
      guard let card, let board, board.context.isEnabled else { return [] }
      let payload = ProjectBoardDrag.payload(card.id)
      let provider = NSItemProvider()
      provider.registerDataRepresentation(
        forTypeIdentifier: UTType.utf8PlainText.identifier,
        visibility: .ownProcess
      ) { completion in
        completion(Data(payload.utf8), nil)
        return nil
      }
      let item = UIDragItem(itemProvider: provider)
      item.localObject = payload
      board.drag(card.id)
      return [item]
    }

    func dragInteraction(
      _ interaction: UIDragInteraction, session: any UIDragSession,
      didEndWith operation: UIDropOperation
    ) {
      board?.finishDrag()
    }
  }
#endif
