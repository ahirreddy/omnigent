#if os(macOS)
  import AppKit
  import OmnigentPlatform

  struct MacWorkspaceDividers: NativeControlConfiguration {
    let layout: WorkspaceDividerLayout
    let source: WorkspaceDividerLayout
    let drag: ([Int], Double) -> Void
    let commit: ([Int], Double) -> Void

    typealias Coordinator = Void
    typealias Control = WorkspaceDividerOverlay
    func makeControl(context: Context) -> WorkspaceDividerOverlay { WorkspaceDividerOverlay() }

    func refresh(_ view: WorkspaceDividerOverlay, context: Context) {
      let color = ThemeColor.border.resolve(in: context.environment)
      view.update(
        layout, source: source, color: NSColor(cgColor: color.cgColor) ?? .separatorColor,
        drag: drag,
        commit: commit)
    }
  }

  final class WorkspaceDividerOverlay: NSView {
    private var model: WorkspaceDividerLayout?
    private var source: WorkspaceDividerLayout?
    private var color = NSColor.separatorColor
    private var grips: [[Int]: WorkspaceDividerGrip] = [:]
    fileprivate var drag: (([Int], Double) -> Void)?
    fileprivate var commit: (([Int], Double) -> Void)?

    override var isFlipped: Bool { true }

    func update(
      _ model: WorkspaceDividerLayout, source: WorkspaceDividerLayout, color: NSColor,
      drag: @escaping ([Int], Double) -> Void, commit: @escaping ([Int], Double) -> Void
    ) {
      if self.source != source {
        self.source = source
        for grip in grips.values { grip.cancelDrag() }
      }
      self.drag = drag
      self.commit = commit
      guard model != self.model || color != self.color else { return }
      self.model = model
      self.color = color
      placeGrips()
    }

    override func setFrameSize(_ size: NSSize) {
      let changed = size != frame.size
      super.setFrameSize(size)
      if changed { placeGrips() }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
      let hit = super.hitTest(point)
      return hit === self ? nil : hit
    }

    private func placeGrips() {
      guard let model else { return }
      let placements = model.grips(in: bounds)
      let paths = Set(placements.map(\.divider.path))
      for path in grips.keys where !paths.contains(path) {
        grips.removeValue(forKey: path)?.removeFromSuperview()
      }
      for placement in placements {
        let divider = placement.divider
        let grip: WorkspaceDividerGrip
        if let existing = grips[divider.path] {
          grip = existing
        } else {
          grip = WorkspaceDividerGrip()
          grips[divider.path] = grip
          addSubview(grip)
        }
        grip.show(placement, color: color)
      }
    }

    fileprivate func focusNeighbor(of path: [Int], backwards: Bool) -> Bool {
      guard let model else { return false }
      let paths = model.grips(in: bounds).map(\.divider.path)
      guard let index = paths.firstIndex(of: path) else { return false }
      let neighbor = index + (backwards ? -1 : 1)
      guard paths.indices.contains(neighbor), let grip = grips[paths[neighbor]],
        let window = unsafe window
      else { return false }
      return window.makeFirstResponder(grip)
    }
  }

  final class WorkspaceDividerGrip: NSView {
    private var placement: WorkspaceDividerGeometry?
    private var divider: PaneDivider? { placement?.divider }
    private var color = NSColor.separatorColor
    private var gesture: WorkspaceDividerDrag?
    var isDraggingColumn: Bool { gesture != nil && divider?.axis == .columns }
    private var owner: WorkspaceDividerOverlay? { unsafe superview as? WorkspaceDividerOverlay }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    // Keep the whole divider draggable, but draw keyboard focus at its midpoint.
    override var focusRingMaskBounds: NSRect {
      let vertical = divider?.axis == .columns
      let width = min(bounds.width, vertical ? 3 : 36)
      let height = min(bounds.height, vertical ? 36 : 3)
      return NSRect(
        x: bounds.midX - width / 2, y: bounds.midY - height / 2,
        width: width, height: height)
    }

    override func drawFocusRingMask() {
      NSBezierPath(roundedRect: focusRingMaskBounds, xRadius: 1.5, yRadius: 1.5).fill()
    }

    func show(_ next: WorkspaceDividerGeometry, color: NSColor) {
      guard placement != next || self.color != color else { return }
      let previous = placement
      placement = next
      self.color = color
      frame = next.frame
      if previous?.frame.size != next.frame.size || previous?.divider.axis != next.divider.axis {
        noteFocusRingMaskChanged()
      }
      if previous == nil {
        setAccessibilityElement(true)
        setAccessibilityRole(.splitter)
      }
      if previous?.divider.axis != next.divider.axis {
        setAccessibilityOrientation(next.divider.axis == .columns ? .vertical : .horizontal)
        unsafe window?.invalidateCursorRects(for: self)
      }
      if previous?.identifier != next.identifier {
        setAccessibilityIdentifier(next.identifier)
        setAccessibilityLabel(next.label)
      }
      if previous?.divider.ratio != next.divider.ratio || previous?.isClassic != next.isClassic {
        setAccessibilityValue(next.value)
      }
      needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
      color.setFill()
      let thickness = TabSplitMetrics.divider
      if divider?.axis == .columns {
        NSRect(x: bounds.midX - thickness / 2, y: 0, width: thickness, height: bounds.height).fill()
      } else {
        NSRect(x: 0, y: bounds.midY - thickness / 2, width: bounds.width, height: thickness).fill()
      }
    }

    override func resetCursorRects() {
      super.resetCursorRects()
      addCursorRect(bounds, cursor: divider?.axis == .columns ? .resizeLeftRight : .resizeUpDown)
    }

    override func mouseDown(with event: NSEvent) {
      if let window = unsafe window { window.makeFirstResponder(self) }
      gesture = location(of: event).map { WorkspaceDividerDrag(start: $0) }
    }

    fileprivate func cancelDrag() { gesture = nil }

    private func location(of event: NSEvent) -> CGPoint? {
      owner?.convert(event.locationInWindow, from: nil)
    }

    override func mouseDragged(with event: NSEvent) {
      guard let placement, let point = location(of: event),
        let ratio = gesture?.move(to: point, in: placement)
      else { return }
      owner?.drag?(placement.divider.path, ratio)
    }

    override func mouseUp(with event: NSEvent) {
      defer { cancelDrag() }
      guard let placement, let point = location(of: event),
        let ratio = gesture?.finish(at: point, in: placement)
      else { return }
      owner?.commit?(placement.divider.path, ratio)
    }

    override func keyDown(with event: NSEvent) {
      let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
      if event.keyCode == 48, modifiers.subtracting(.shift).isEmpty, let divider {
        if owner?.focusNeighbor(of: divider.path, backwards: modifiers.contains(.shift)) == true {
          return
        }
        if let window = unsafe window {
          if modifiers.contains(.shift) {
            window.selectKeyView(preceding: self)
          } else {
            window.selectKeyView(following: self)
          }
          return
        }
      }
      if modifiers.isEmpty, let divider {
        switch (divider.axis, event.keyCode) {
        case (.columns, 123), (.rows, 126):
          _ = adjust(.decrement)
          return
        case (.columns, 124), (.rows, 125):
          _ = adjust(.increment)
          return
        default: break
        }
      }
      super.keyDown(with: event)
    }

    override func accessibilityPerformIncrement() -> Bool { adjust(.increment) }
    override func accessibilityPerformDecrement() -> Bool { adjust(.decrement) }

    private func adjust(_ direction: AdjustmentStep) -> Bool {
      guard let placement, let commit = owner?.commit else { return false }
      commit(placement.divider.path, placement.adjusted(direction))
      return true
    }
  }
#endif
