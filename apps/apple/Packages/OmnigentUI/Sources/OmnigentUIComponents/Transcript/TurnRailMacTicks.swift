#if os(macOS)
  import AppKit
  import QuartzCore

  /// The rail document keeps the visible turns in real buttons at their fixed positions.
  enum TurnRailMacTicks {
    final class Document: NSView {
      private var turns: [TranscriptTurn] = []
      private var firstTickY: CGFloat = 0
      private var indices: [String: Int] = [:]
      private var activeID: String?
      private var hoveredID: String?
      private var buttonsEnabled = true
      private var jump: (String) -> Void = { _ in }
      private var buttons: [String: Tick] = [:]
      private var spare: [Tick] = []
      private static let overscan = 8
      private weak var clip: NSClipView?
      private var drawnRange: Range<Int>?
      private var accessibleTurns: [String: AccessibleTurn] = [:]
      private var accessibleOrder: [AccessibleTurn] = []
      override var isFlipped: Bool { true }

      func show(_ content: TurnRailContent, enabled: Bool) {
        jump = content.jump
        let changed = turns != content.turns
        let reload = changed || buttonsEnabled != enabled
        let previousActive = activeID
        let previousHover = hoveredID
        guard
          changed || activeID != content.markedID || hoveredID != content.hoveredID
            || buttonsEnabled != enabled
        else { return }
        if changed {
          if content.turns.first?.id != turns.first?.id {
            // Keep retained buttons at their local coordinates as older turns arrive.
            if content.turns.count > turns.count, let first = turns.first,
              let nextIndex = content.indices[first.id]
            {
              firstTickY -= CGFloat(nextIndex) * TurnRail.pitch
            } else {
              firstTickY = 0
            }
          }
          turns = content.turns
          indices = content.indices
          accessibleOrder = []
        }
        activeID = content.markedID
        hoveredID = content.hoveredID
        buttonsEnabled = enabled
        if reload {
          drawnRange = nil
          needsLayout = true
        } else {
          let affected = Set(
            [previousActive, previousHover, activeID, hoveredID].compactMap { $0 })
          for id in affected {
            if let button = buttons[id], let turn = button.turn {
              button.show(turn, active: id == activeID, hovered: id == hoveredID)
            }
          }
        }
      }

      func fit(to rect: NSRect) {
        if frame != rect { frame = rect }
        if bounds.origin.y != firstTickY { setBoundsOrigin(NSPoint(x: 0, y: firstTickY)) }
      }

      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        bindClip()
        drawnRange = nil
        needsLayout = true
      }

      override func layout() {
        super.layout()
        bindClip()
        tile()
      }

      private func bindClip() {
        let next = unsafe window == nil ? nil : enclosingScrollView?.contentView
        guard next !== clip else { return }
        let center = NotificationCenter.default
        if let clip {
          center.removeObserver(self, name: NSView.boundsDidChangeNotification, object: clip)
        }
        clip = next
        if let next {
          next.postsBoundsChangedNotifications = true
          center.addObserver(
            self, selector: #selector(clipChanged(_:)), name: NSView.boundsDidChangeNotification,
            object: next)
        }
      }

      @objc private func clipChanged(_ notification: Notification) { tile() }

      private func tile() {
        guard let clip else { return }
        let viewport = convert(clip.bounds, from: clip).offsetBy(dx: 0, dy: -bounds.minY)
        let range = TurnRailContent.visibleRange(
          in: viewport, count: turns.count, overscan: Self.overscan)
        guard drawnRange != range else { return }
        drawnRange = range
        let rows = turns[range]
        var reusable = inactiveButtons(excluding: Set(rows.map(\.id)))
        for (offset, turn) in rows.enumerated() {
          let rect = frame(at: range.lowerBound + offset)
          let button: Tick
          if let existing = buttons[turn.id] {
            button = existing
          } else {
            button = reusable.popLast() ?? spare.popLast() ?? Tick(frame: rect)
            button.target = self
            button.action = #selector(press(_:))
            if unsafe button.superview !== self { addSubview(button) }
            buttons[turn.id] = button
          }
          if button.frame != rect { button.frame = rect }
          if button.isEnabled != buttonsEnabled { button.isEnabled = buttonsEnabled }
          button.show(turn, active: turn.id == activeID, hovered: turn.id == hoveredID)
        }
        for button in reusable {
          button.removeFromSuperview()
          if spare.count < 2 * Self.overscan { spare.append(button) }
        }
      }

      /// Keep the keyboard target attached while the viewport moves past it.
      private func inactiveButtons(excluding wanted: Set<String>) -> [Tick] {
        var reusable: [Tick] = []
        let focused = unsafe window?.firstResponder as? Tick
        for (id, button) in buttons where !wanted.contains(id) {
          if focused === button, let index = indices[id] {
            let rect = frame(at: index)
            if button.frame != rect { button.frame = rect }
            if button.isEnabled != buttonsEnabled { button.isEnabled = buttonsEnabled }
            button.show(turns[index], active: id == activeID, hovered: id == hoveredID)
            continue
          }
          buttons[id] = nil
          reusable.append(button)
        }
        return reusable
      }

      private func frame(at index: Int) -> NSRect {
        NSRect(
          x: 0, y: bounds.minY + CGFloat(index) * TurnRail.pitch, width: TurnRail.tickWidth,
          height: TurnRail.pitch)
      }

      @objc private func press(_ sender: Tick) {
        if let id = sender.turn?.id { jump(id) }
      }

      override func isAccessibilityElement() -> Bool { true }
      override func accessibilityRole() -> NSAccessibility.Role? { .group }
      override func accessibilityChildren() -> [Any] {
        if !accessibleOrder.isEmpty { return accessibleOrder }
        var updated: [String: AccessibleTurn] = [:]
        let children = turns.map { turn in
          let element = accessibleTurns[turn.id] ?? AccessibleTurn(id: turn.id, owner: self)
          element.show(turn.text)
          updated[turn.id] = element
          return element
        }
        accessibleTurns = updated
        accessibleOrder = children
        return children
      }

      fileprivate func moveFocus(from turn: TranscriptTurn, backwards: Bool) -> Bool {
        guard let index = indices[turn.id] else { return false }
        let next = backwards ? index - 1 : index + 1
        guard turns.indices.contains(next) else { return false }
        return focus(turns[next].id)
      }

      @discardableResult
      private func focus(_ id: String) -> Bool {
        guard buttonsEnabled, let index = indices[id],
          let window = unsafe window
        else { return false }
        scrollToVisible(frame(at: index))
        tile()
        guard let button = buttons[id] else { return false }
        return window.makeFirstResponder(button)
      }

    }

  }

  extension TurnRailMacTicks {
    fileprivate final class Tick: NSButton {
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
          setAccessibilityLabel(TurnRailContent.label(turn.text))
          setAccessibilityIdentifier(TurnRailContent.identifier(turn.id))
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

      // Recycled buttons have no stable AppKit key-view order as the visible range shifts.
      override func keyDown(with event: NSEvent) {
        if event.keyCode == 48,
          event.modifierFlags.isDisjoint(with: [.command, .control, .option]),
          let turn, let owner = unsafe superview as? Document,
          owner.moveFocus(from: turn, backwards: event.modifierFlags.contains(.shift))
        {
          return
        }
        super.keyDown(with: event)
      }

      override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        scrollToVisible(bounds)
        return true
      }

      override func draw(_ dirtyRect: NSRect) {
        let tint =
          active || hovered
          ? NSColor.labelColor : NSColor.secondaryLabelColor.withAlphaComponent(0.4)
        (isEnabled ? tint : NSColor.disabledControlTextColor).setFill()
        let rtl = userInterfaceLayoutDirection == .rightToLeft
        let line = NSRect(
          x: rtl ? bounds.maxX - markWidth : 0, y: bounds.midY - 1, width: markWidth, height: 2)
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
  extension TurnRailMacTicks.Document {
    // An assistive client can retain a turn while its visual button is reused for another.
    fileprivate nonisolated final class AccessibleTurn: NSAccessibilityElement {
      let id: String
      private weak var owner: TurnRailMacTicks.Document?
      private var text: String?

      init(id: String, owner: TurnRailMacTicks.Document) {
        self.id = id
        self.owner = owner
        super.init()
        setAccessibilityRole(.button)
        setAccessibilityIdentifier(TurnRailContent.identifier(id))
      }

      func show(_ text: String) {
        guard self.text != text else { return }
        self.text = text
        setAccessibilityLabel(TurnRailContent.label(text))
      }

      override func accessibilityParent() -> Any? { owner }
      override func isAccessibilityElement() -> Bool { true }
      override func isAccessibilitySelected() -> Bool {
        MainActor.assumeIsolated { [owner, id] in owner?.activeID == id }
      }
      override func isAccessibilityEnabled() -> Bool {
        MainActor.assumeIsolated { [owner] in owner?.buttonsEnabled == true }
      }
      override func isAccessibilityFocused() -> Bool {
        MainActor.assumeIsolated { [owner, id] in
          guard let button = owner?.buttons[id] else { return false }
          return unsafe owner?.window?.firstResponder === button
        }
      }
      override func setAccessibilityFocused(_ focused: Bool) {
        if focused { MainActor.assumeIsolated { [owner, id] in _ = owner?.focus(id) } }
      }
      override func accessibilityPerformPress() -> Bool {
        MainActor.assumeIsolated { [owner, id] in
          guard let owner, owner.buttonsEnabled, owner.indices[id] != nil
          else { return false }
          owner.jump(id)
          return true
        }
      }

      override func accessibilityFrame() -> NSRect {
        MainActor.assumeIsolated { [owner, id] in
          guard let owner, let window = unsafe owner.window,
            let index = owner.indices[id]
          else { return .zero }
          let rect = owner.frame(at: index)
          return window.convertToScreen(owner.convert(rect, to: nil))
        }
      }
    }
  }
#endif
