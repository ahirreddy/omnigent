#if os(macOS)
  import AppKit
  import QuartzCore
  import SwiftUI

  /// A fixed-height rail group with a native, keyboard- and accessibility-operable button per turn.
  struct TurnRailMacTicks: NSViewRepresentable {
    let turns: ArraySlice<TranscriptTurn>
    let activeID: String?
    let hoveredID: String?
    let jump: (String) -> Void

    func makeNSView(context: Context) -> Group { Group() }

    func updateNSView(_ group: Group, context: Context) {
      group.show(
        turns, activeID: activeID, hoveredID: hoveredID, enabled: context.environment.isEnabled,
        jump: jump)
    }

    final class Group: NSView {
      private var buttons: [String: Tick] = [:]
      var jump: (String) -> Void = { _ in }
      override var isFlipped: Bool { true }

      func show(
        _ turns: ArraySlice<TranscriptTurn>, activeID: String?, hoveredID: String?, enabled: Bool,
        jump: @escaping (String) -> Void
      ) {
        self.jump = jump
        let retained = Set(turns.map(\.id))
        for id in buttons.keys where !retained.contains(id) {
          buttons.removeValue(forKey: id)?.removeFromSuperview()
        }
        for (index, turn) in turns.enumerated() {
          let frame = NSRect(
            x: 0, y: CGFloat(index) * TurnRail.pitch, width: TurnRail.tickWidth,
            height: TurnRail.pitch)
          let button: Tick
          if let reused = buttons[turn.id] {
            button = reused
            if button.frame != frame { button.frame = frame }
          } else {
            button = Tick(frame: frame)
            button.target = self
            button.action = #selector(press(_:))
            addSubview(button)
            buttons[turn.id] = button
          }
          if button.isEnabled != enabled { button.isEnabled = enabled }
          button.show(turn, active: turn.id == activeID, hovered: turn.id == hoveredID)
        }
      }

      @objc private func press(_ sender: Tick) {
        if let id = sender.turn?.id { jump(id) }
      }
    }

    private final class Tick: NSButton {
      private(set) var turn: TranscriptTurn?
      private var active = false
      private var hovered = false
      @objc dynamic var markWidth: CGFloat = TurnRail.restingTickWidth {
        didSet { needsDisplay = true }
      }

      override static func defaultAnimation(forKey key: NSAnimatablePropertyKey) -> Any? {
        if key == #keyPath(markWidth) { return CABasicAnimation() }
        return super.defaultAnimation(forKey: key)
      }

      override init(frame: NSRect) {
        super.init(frame: frame)
        title = ""
        isBordered = false
        focusRingType = .exterior
        // Expose the labelled button itself in the hosting view's accessibility tree.
        setAccessibilityElement(true)
        cell?.setAccessibilityElement(false)
      }

      @available(*, unavailable)
      required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

      func show(_ turn: TranscriptTurn, active: Bool, hovered: Bool) {
        if self.turn != turn {
          self.turn = turn
          setAccessibilityLabel(String(localized: "Jump to: \(turn.text.prefix(80))"))
          setAccessibilityIdentifier("turn-rail-tick-\(turn.id)")
        }
        if self.active != active { setAccessibilitySelected(active) }
        if self.hovered != hovered {
          let width = hovered ? TurnRail.tickWidth : TurnRail.restingTickWidth
          if Theme.Motion.isEnabled, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            NSAnimationContext.runAnimationGroup { context in
              context.duration = 0.15
              context.timingFunction = CAMediaTimingFunction(name: .easeOut)
              animator().markWidth = width
            }
          } else {
            markWidth = width
          }
        }
        if self.active != active || self.hovered != hovered {
          self.active = active
          self.hovered = hovered
          needsDisplay = true
        }
      }

      override func draw(_ dirtyRect: NSRect) {
        let tint =
          active || hovered
          ? NSColor.labelColor : NSColor.secondaryLabelColor.withAlphaComponent(0.4)
        (isEnabled ? tint : NSColor.disabledControlTextColor).setFill()
        let line = NSRect(x: 0, y: bounds.midY - 1, width: markWidth, height: 2)
        NSBezierPath(roundedRect: line, xRadius: 1, yRadius: 1).fill()
      }

      override func accessibilityRole() -> NSAccessibility.Role? { .button }

      override func accessibilityPerformPress() -> Bool {
        guard isEnabled, let action else { return false }
        return sendAction(action, to: target)
      }

      override var focusRingMaskBounds: NSRect { bounds }

      override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 2, yRadius: 2).fill()
      }
    }
  }
#endif
