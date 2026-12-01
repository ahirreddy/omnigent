#if os(macOS)
  import AppKit
  import SwiftUI

  struct MacSessionFamilyDisclosure: NSViewRepresentable {
    let sessionID: String
    let isExpanded: Bool
    let toggle: @MainActor () -> Void

    func makeNSView(context: Context) -> MacSessionFamilyButton {
      MacSessionFamilyButton()
    }

    func updateNSView(_ button: MacSessionFamilyButton, context: Context) {
      button.show(sessionID: sessionID, expanded: isExpanded, toggle: toggle)
    }
  }

  final class MacSessionFamilyButton: NSButton {
    var willToggle: (() -> Void)?
    private var toggle: (@MainActor () -> Void)?
    private var sessionID: String?
    private var expanded = false

    init() {
      super.init(frame: .zero)
      title = ""
      isBordered = false
      setButtonType(.momentaryPushIn)
      setAccessibilityElement(true)
      setAccessibilityRole(.button)
      target = self
      action = #selector(toggleFamily)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: CGSize {
      CGSize(width: SessionFamilyMetrics.gutter, height: SessionFamilyMetrics.gutter)
    }

    func show(sessionID: String, expanded: Bool, toggle: @escaping @MainActor () -> Void) {
      self.toggle = toggle
      guard self.sessionID != sessionID || self.expanded != expanded else { return }
      self.sessionID = sessionID
      self.expanded = expanded
      toolTip = expanded ? "Collapse session family" : "Expand session family"
      setAccessibilityLabel(toolTip)
      setAccessibilityValue(expanded ? "Expanded" : "Collapsed")
      setAccessibilityIdentifier("session-family-toggle-\(sessionID)")
      needsDisplay = true
    }

    @objc private func toggleFamily() {
      willToggle?()
      if unsafe superview != nil || willToggle == nil { toggle?() }
    }

    override func draw(_ dirtyRect: NSRect) {
      let rightToLeft = userInterfaceLayoutDirection == .rightToLeft
      let span = SessionFamilyMetrics.chevronWidth
      let start = rightToLeft ? bounds.maxX : bounds.minX
      let direction: CGFloat = rightToLeft ? -1 : 1
      let center = CGPoint(x: start + direction * span / 2, y: bounds.midY)
      let path = NSBezierPath()
      if expanded {
        path.move(to: CGPoint(x: center.x - span / 2, y: center.y - span / 4))
        path.line(to: CGPoint(x: center.x, y: center.y + span / 4))
        path.line(to: CGPoint(x: center.x + span / 2, y: center.y - span / 4))
      } else {
        path.move(to: CGPoint(x: center.x - direction * span / 4, y: center.y - span / 2))
        path.line(to: CGPoint(x: center.x + direction * span / 4, y: center.y))
        path.line(to: CGPoint(x: center.x - direction * span / 4, y: center.y + span / 2))
      }
      path.lineJoinStyle = .round
      path.lineCapStyle = .round
      path.lineWidth = 1.5
      (isHighlighted ? NSColor.labelColor : .secondaryLabelColor).setStroke()
      path.stroke()
    }
  }
#endif
