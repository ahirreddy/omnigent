#if os(macOS)
  import AppKit
  import SwiftUI

  struct AgentGraphCardStyle: Equatable {
    let cell: AgentTreeCellStyle
    let running: Color
    let border: Color

    init(_ environment: EnvironmentValues) {
      cell = AgentTreeCellStyle(environment: environment)
      running = Theme.running.resolve(in: environment)
      border = ThemeColor.border.resolve(in: environment)
    }

    func outline(_ activity: AgentTreeActivity) -> NSColor {
      switch activity {
      case .needsYou, .failed: cell.tint(activity)
      case .working: NSColor(running)
      default: NSColor(border)
      }
    }
  }

  final class AgentGraphButton: MacPressButton {
    private(set) var node: AgentTreeNode?
    private var current = false
    private var style: AgentGraphCardStyle?
    private var identity: NSImage?
    private var tile: NSImage?
    private var spinner: NSProgressIndicator?

    private static let caption = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize - 1)
    private static let nameFont = NSFont.systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
    private static let costFont = NSFont.monospacedDigitSystemFont(
      ofSize: NSFont.smallSystemFontSize - 1, weight: .regular)
    private static let textStyle: NSParagraphStyle = {
      let paragraph = NSMutableParagraphStyle()
      paragraph.lineBreakMode = .byTruncatingTail
      return paragraph
    }()
    var showsActivity: Bool { node?.activity == .working || node?.activity == .launching }
    override var isFlipped: Bool { true }

    init() {
      super.init(frame: .zero)
      title = ""
      isBordered = false
      setButtonType(.momentaryPushIn)
      setAccessibilityRole(.button)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ node: AgentTreeNode, current: Bool, canOpen: Bool, style: AgentGraphCardStyle) {
      guard
        self.node != node || self.current != current || isEnabled != canOpen || self.style != style
      else { return }
      if self.node?.role != node.role || self.node?.harness != node.harness || self.style != style {
        if let harness = node.knownHarness {
          identity = AgentHarnessImageKey(
            identifier: harness.identifier, scheme: style.cell.scheme, scale: style.cell.scale
          ).image()
        } else {
          identity = symbol(node.role.systemImage, color: .secondaryLabelColor)
        }
      }
      if self.node?.activity != node.activity || self.style != style {
        tile = symbol(node.activity.tileSymbol, color: style.cell.tint(node.activity))
      }
      self.node = node
      self.current = current
      self.style = style
      isEnabled = canOpen
      toolTip = "\(node.name): \(node.statusHelp)"
      setAccessibilityIdentifier("agent-graph.\(node.id)")
      setAccessibilityLabel(node.accessibilityLabel)
      setAccessibilityValue(node.rowAccessibilityValue)
      setAccessibilitySelected(current)
      if !showsActivity { setSpinning(false) }
      needsDisplay = true
    }

    private func symbol(_ name: String, color: NSColor) -> NSImage? {
      NSImage(systemSymbolName: name, accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(paletteColors: [color]))
    }

    private func directed(_ rect: NSRect) -> NSRect {
      guard userInterfaceLayoutDirection == .rightToLeft else { return rect }
      return NSRect(
        x: bounds.width - rect.maxX, y: rect.minY, width: rect.width, height: rect.height)
    }

    private var tileFrame: NSRect {
      NSRect(x: bounds.maxX - Theme.Spacing.small - 18, y: titleY, width: 18, height: 18)
    }

    private var titleY: CGFloat {
      let lines = (node?.preview == nil ? 0 : 1) + (node?.isSettled == false ? 1 : 0)
      return ((bounds.height - 18 - CGFloat(lines) * 14) / 2).rounded(.down)
    }

    func setSpinning(_ active: Bool) {
      if active, spinner == nil {
        let view = NSProgressIndicator()
        view.style = .spinning
        view.controlSize = .mini
        view.setAccessibilityElement(false)
        addSubview(view)
        view.startAnimation(nil)
        spinner = view
      } else if !active, let spinner {
        spinner.stopAnimation(nil)
        spinner.removeFromSuperview()
        self.spinner = nil
      }
      if let spinner { spinner.frame = directed(tileFrame).insetBy(dx: 2, dy: 2) }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }

    override func becomeFirstResponder() -> Bool {
      guard super.becomeFirstResponder() else { return false }
      scrollToVisible(bounds)
      return true
    }

    override func draw(_ dirtyRect: NSRect) {
      guard let node, let style else { return }
      let borderWidth: CGFloat = current ? 2 : 1
      let rect = bounds.insetBy(dx: borderWidth / 2, dy: borderWidth / 2)
      let outline = NSBezierPath(
        roundedRect: rect, xRadius: Theme.Radius.small, yRadius: Theme.Radius.small)
      (isHighlighted ? NSColor.controlBackgroundColor : NSColor.windowBackgroundColor).setFill()
      outline.fill()
      style.outline(node.activity).setStroke()
      outline.lineWidth = borderWidth
      outline.stroke()
      let tile = directed(tileFrame)
      style.cell.tint(node.activity).withAlphaComponent(0.15).setFill()
      NSBezierPath(roundedRect: tile, xRadius: 5, yRadius: 5).fill()
      if !showsActivity { draw(self.tile, in: tile.insetBy(dx: 4, dy: 4)) }
      draw(
        identity, in: directed(NSRect(x: Theme.Spacing.small, y: titleY + 1, width: 16, height: 16))
      )
      drawLabels(node)
    }

    private func drawLabels(_ node: AgentTreeNode) {
      let inset = Theme.Spacing.small
      let titleX = inset + 16 + Theme.Spacing.extraSmall
      var end = tileFrame.minX - Theme.Spacing.extraSmall
      if let cost = node.costLabel {
        let width = min(end - titleX, ceil(cost.size(withAttributes: [.font: Self.costFont]).width))
        text(
          cost, at: NSRect(x: end - width, y: titleY + 2, width: width, height: 16),
          font: Self.costFont)
        end -= width + Theme.Spacing.extraSmall
      }
      text(
        node.name, at: NSRect(x: titleX, y: titleY, width: max(0, end - titleX), height: 18),
        font: Self.nameFont, color: .labelColor)
      var line = NSRect(x: inset, y: titleY + 19, width: bounds.width - 2 * inset, height: 14)
      if let preview = node.preview {
        text(preview, at: line, font: Self.caption)
        line.origin.y += 14
      }
      if !node.isSettled { text(node.statusLabel, at: line, font: Self.caption) }
    }

    private func text(
      _ string: String, at frame: NSRect, font: NSFont, color: NSColor = .secondaryLabelColor
    ) {
      string.draw(
        in: directed(frame),
        withAttributes: [
          .font: font, .foregroundColor: isEnabled ? color : NSColor.disabledControlTextColor,
          .paragraphStyle: Self.textStyle,
        ])
    }

    private func draw(_ image: NSImage?, in rect: NSRect) {
      image?.draw(
        in: rect, from: .zero, operation: .sourceOver, fraction: isEnabled ? 1 : 0.5,
        respectFlipped: true, hints: nil)
    }

    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() {
      NSBezierPath(roundedRect: bounds, xRadius: Theme.Radius.small, yRadius: Theme.Radius.small)
        .fill()
    }
  }
#endif
