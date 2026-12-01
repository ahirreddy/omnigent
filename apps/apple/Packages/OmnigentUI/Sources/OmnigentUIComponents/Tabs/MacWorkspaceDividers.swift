#if os(macOS)
  import AppKit
  import SwiftUI

  /// The workspace's dividers share a flipped coordinate space with the pane layout.
  enum WorkspaceDividerLayout: Equatable {
    case classic(Double)
    case tiled(PaneLayout<String>)

    func dividers(in area: CGRect) -> [PaneDivider] {
      switch self {
      case .classic(let fraction):
        [PaneDivider(path: [], axis: .columns, ratio: fraction, area: area)]
      case .tiled(let tree):
        tree.geometry(in: area).dividers
      }
    }

    var isClassic: Bool {
      if case .classic = self { return true }
      return false
    }
  }

  struct MacWorkspaceDividers: NSViewRepresentable {
    let layout: WorkspaceDividerLayout
    let drag: ([Int], Double) -> Void
    let commit: ([Int], Double) -> Void

    func makeNSView(context: Context) -> WorkspaceDividerOverlay { WorkspaceDividerOverlay() }

    func updateNSView(_ view: WorkspaceDividerOverlay, context: Context) {
      let color = ThemeColor.border.resolve(in: context.environment).resolve(
        in: context.environment)
      view.update(
        layout, color: NSColor(cgColor: color.cgColor) ?? .separatorColor, drag: drag,
        commit: commit)
    }
  }

  final class WorkspaceDividerOverlay: NSView {
    private var model: WorkspaceDividerLayout?
    private var color = NSColor.separatorColor
    private var grips: [[Int]: WorkspaceDividerGrip] = [:]
    fileprivate var drag: (([Int], Double) -> Void)?
    fileprivate var commit: (([Int], Double) -> Void)?

    override var isFlipped: Bool { true }

    func update(
      _ model: WorkspaceDividerLayout, color: NSColor,
      drag: @escaping ([Int], Double) -> Void, commit: @escaping ([Int], Double) -> Void
    ) {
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
      let dividers = model.dividers(in: bounds)
      let paths = Set(dividers.map(\.path))
      for path in grips.keys where !paths.contains(path) {
        grips.removeValue(forKey: path)?.removeFromSuperview()
      }
      for divider in dividers {
        let grip: WorkspaceDividerGrip
        if let existing = grips[divider.path] {
          grip = existing
        } else {
          grip = WorkspaceDividerGrip()
          grips[divider.path] = grip
          addSubview(grip)
        }
        grip.show(divider, classic: model.isClassic, color: color)
      }
    }

    fileprivate func focusNeighbor(of path: [Int], backwards: Bool) -> Bool {
      guard let model else { return false }
      let paths = model.dividers(in: bounds).map(\.path)
      guard let index = paths.firstIndex(of: path) else { return false }
      let neighbor = index + (backwards ? -1 : 1)
      guard paths.indices.contains(neighbor), let grip = grips[paths[neighbor]],
        let window = unsafe window
      else { return false }
      return window.makeFirstResponder(grip)
    }
  }

  final class WorkspaceDividerGrip: NSView {
    private var divider: PaneDivider?
    private var classic = false
    private var color = NSColor.separatorColor
    private var lastDrag: Double?
    private var owner: WorkspaceDividerOverlay? { unsafe superview as? WorkspaceDividerOverlay }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { bounds.fill() }

    func show(_ divider: PaneDivider, classic: Bool, color: NSColor) {
      guard self.divider != divider || self.classic != classic || self.color != color else {
        return
      }
      let previous = self.divider
      let modeChanged = previous == nil || self.classic != classic
      self.divider = divider
      self.classic = classic
      self.color = color
      let columns = divider.axis == .columns
      let center: CGFloat
      if classic {
        let layout = TabSplitLayout(width: divider.area.width, fraction: divider.ratio)
        center = divider.area.minX + layout.leading + layout.gap / 2
      } else {
        center = divider.offset
      }
      let half = TabSplitMetrics.handle / 2
      frame =
        columns
        ? NSRect(
          x: center - half, y: divider.area.minY, width: 2 * half, height: divider.area.height)
        : NSRect(
          x: divider.area.minX, y: center - half, width: divider.area.width, height: 2 * half)
      if previous == nil {
        setAccessibilityElement(true)
        setAccessibilityRole(.splitter)
      }
      if previous?.axis != divider.axis {
        setAccessibilityOrientation(columns ? .vertical : .horizontal)
        unsafe window?.invalidateCursorRects(for: self)
      }
      if modeChanged {
        setAccessibilityIdentifier(classic ? "tab-split-divider" : "tab-tiles-divider")
        setAccessibilityLabel(classic ? "Split divider" : "Resize tab panes")
      }
      if previous?.ratio != divider.ratio || modeChanged {
        let percent = divider.ratio * 100
        setAccessibilityValue("\(Int(classic ? percent : percent.rounded())) percent")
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
      lastDrag = nil
    }

    private func ratio(for event: NSEvent, divider: PaneDivider) -> Double? {
      guard let point = owner?.convert(event.locationInWindow, from: nil) else { return nil }
      return classic
        ? TabSplitLayout.fraction(at: point.x, width: divider.area.width)
        : divider.ratio(at: point)
    }

    override func mouseDragged(with event: NSEvent) {
      guard let divider, let ratio = ratio(for: event, divider: divider), ratio != lastDrag else {
        return
      }
      lastDrag = ratio
      owner?.drag?(divider.path, ratio)
    }

    override func mouseUp(with event: NSEvent) {
      guard lastDrag != nil, let divider, let ratio = ratio(for: event, divider: divider) else {
        return
      }
      lastDrag = nil
      owner?.commit?(divider.path, ratio)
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

    private func adjust(_ direction: AccessibilityAdjustmentDirection) -> Bool {
      guard let divider, let commit = owner?.commit else { return false }
      let ratio = TabSplitLayout.adjusted(
        divider.ratio, direction: direction, width: classic ? divider.area.width : nil)
      commit(divider.path, classic ? ratio : TerminalSplitLayout.clamped(ratio))
      return true
    }
  }
#endif
