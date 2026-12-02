#if os(macOS)
  import AppKit
  import SwiftUI

  /// A retained automation face inside the page's scroll view.
  final class MacAutomationCard: NSVisualEffectView, NSMenuDelegate {
    let title = NSTextField(labelWithString: "")
    let detail = NSTextField(labelWithString: "")
    let menuButton = NSPopUpButton(frame: .zero, pullsDown: true)
    let warning = NSImageView()
    let paused = NSTextField(labelWithString: String(localized: "Paused"))
    let activity = NSProgressIndicator()
    private var row: AutomationRow?
    private var actions = AutomationRowView.Actions()
    private var isHovered = false
    private var tracking: NSTrackingArea?
    var rightToLeft = false

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { primaryAction != nil }

    override init(frame: NSRect) {
      super.init(frame: frame)
      material = .popover
      blendingMode = .withinWindow
      wantsLayer = true
      layer?.cornerRadius = AutomationStyle.cardRadius
      layer?.cornerCurve = .continuous
      layer?.masksToBounds = true
      layer?.borderWidth = 0.5
      focusRingType = .exterior
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
      title.font = Self.titleFont
      detail.font = Self.detailFont
      detail.textColor = .secondaryLabelColor
      for label in [title, detail] {
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        addSubview(label)
      }
      menuButton.isBordered = false
      (menuButton.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
      menuButton.addItem(withTitle: "")
      menuButton.menu?.autoenablesItems = false
      menuButton.menu?.delegate = self
      menuButton.imagePosition = .imageOnly
      menuButton.item(at: 0)?.image = NSImage(
        systemSymbolName: "ellipsis.circle", accessibilityDescription: nil)
      menuButton.synchronizeTitleAndSelectedItem()
      menuButton.symbolConfiguration = .init(pointSize: 15, weight: .regular)
      menuButton.toolTip = String(localized: "Actions")
      menuButton.setAccessibilityRole(.popUpButton)
      addSubview(menuButton)
      configureStatus()
      updateColors(hovered: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    private func configureStatus() {
      let failure = String(localized: "Last run failed")
      warning.image = NSImage(
        systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: failure)
      warning.symbolConfiguration = .init(pointSize: 10, weight: .regular)
      warning.contentTintColor = .systemRed
      warning.toolTip = failure
      warning.setAccessibilityElement(true)
      warning.setAccessibilityRole(.image)
      warning.setAccessibilityLabel(failure)
      paused.alignment = .center
      paused.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
      paused.textColor = .secondaryLabelColor
      paused.wantsLayer = true
      paused.layer?.cornerRadius = ceil(paused.intrinsicContentSize.height) / 2
      activity.style = .spinning
      activity.controlSize = .small
      activity.isDisplayedWhenStopped = false
    }

    func show(row: AutomationRow, actions: AutomationRowView.Actions, rightToLeft: Bool) {
      self.actions = actions
      guard self.row != row || self.rightToLeft != rightToLeft else { return }
      self.row = row
      self.rightToLeft = rightToLeft
      let alignment: NSTextAlignment = rightToLeft ? .right : .left
      for label in [title, detail] { label.alignment = alignment }
      title.stringValue = row.name
      detail.stringValue = row.subtitle
      title.setAccessibilityLabel(row.name)
      detail.setAccessibilityIdentifier("automation-schedule-\(row.id)")
      detail.cell?.setAccessibilityIdentifier("automation-schedule-\(row.id)")
      warning.setAccessibilityIdentifier("automation-failed-\(row.id)")
      paused.setAccessibilityIdentifier("automation-paused-\(row.id)")
      paused.cell?.setAccessibilityIdentifier("automation-paused-\(row.id)")
      menuButton.setAccessibilityIdentifier("automation-menu-\(row.id)")
      let menuLabel = String(localized: "Actions for \(row.name)")
      menuButton.setAccessibilityLabel(menuLabel)
      menuButton.cell?.setAccessibilityIdentifier("automation-menu-\(row.id)")
      menuButton.cell?.setAccessibilityLabel(menuLabel)
      menuButton.isEnabled = !row.isBusy
      setAccessibilityIdentifier("automation-\(row.id)")
      setAccessibilityLabel(row.name)
      for (view, visible) in [(warning as NSView, row.lastRunFailed), (paused, row.isPaused)] {
        if visible, unsafe view.superview == nil { addSubview(view) }
        if !visible { view.removeFromSuperview() }
      }
      if row.isBusy, unsafe activity.superview == nil {
        addSubview(activity)
        activity.startAnimation(nil)
      } else if !row.isBusy, unsafe activity.superview != nil {
        activity.stopAnimation(nil)
        activity.removeFromSuperview()
      }
      needsLayout = true
    }

    private var primaryAction: (@MainActor () -> Void)? {
      actions.open ?? (row?.isReadOnly == false ? actions.edit : nil)
    }

    override func accessibilityPerformPress() -> Bool {
      guard let primaryAction else { return false }
      primaryAction()
      return true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
      guard let hit = super.hitTest(point) else { return nil }
      return hit === menuButton || hit.isDescendant(of: menuButton) ? hit : self
    }

    override func mouseUp(with event: NSEvent) {
      guard event.clickCount == (actions.open == nil ? 2 : 1),
        bounds.contains(convert(event.locationInWindow, from: nil))
      else { return }
      _ = accessibilityPerformPress()
    }

    override func mouseDown(with event: NSEvent) {
      if acceptsFirstResponder { unsafe window?.makeFirstResponder(self) }
    }

    override func keyDown(with event: NSEvent) {
      if event.modifierFlags.isDisjoint(with: [.command, .control, .option]),
        [36, 49, 76].contains(event.keyCode), accessibilityPerformPress()
      {
        return
      }
      super.keyDown(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? { actionMenu() }

    func menuNeedsUpdate(_ menu: NSMenu) {
      while menu.items.count > 1 { menu.removeItem(at: menu.items.count - 1) }
      if let row, !row.isBusy { appendCommands(for: row, to: menu) }
    }

    func actionMenu() -> NSMenu? {
      guard let row, !row.isBusy else { return nil }
      let menu = NSMenu()
      menu.autoenablesItems = false
      appendCommands(for: row, to: menu)
      return menu
    }

    private func appendCommands(for row: AutomationRow, to menu: NSMenu) {
      for command in actions.commands(for: row) {
        if command.destructive { menu.addItem(.separator()) }
        let item = NSMenuItem(
          title: String(localized: String.LocalizationValue(command.title)),
          action: #selector(performCommand(_:)), keyEquivalent: "")
        item.image = NSImage(systemSymbolName: command.symbol, accessibilityDescription: nil)
        item.identifier = .init(command.id)
        item.setAccessibilityIdentifier("automation-\(command.id)")
        item.toolTip = command.reason
        item.setAccessibilityHelp(command.reason)
        item.isEnabled = command.perform != nil
        if command.destructive, item.isEnabled {
          item.attributedTitle = NSAttributedString(
            string: item.title, attributes: [.foregroundColor: NSColor.systemRed])
        }
        item.representedObject = row.id
        item.target = self
        menu.addItem(item)
      }
    }

    @objc private func performCommand(_ item: NSMenuItem) {
      guard let row, !row.isBusy, item.representedObject as? String == row.id else { return }
      actions.commands(for: row).first { $0.id == item.identifier?.rawValue }?.perform?()
    }

    override func updateTrackingAreas() {
      if let tracking { removeTrackingArea(tracking) }
      super.updateTrackingAreas()
      let area = NSTrackingArea(
        rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
        owner: self)
      addTrackingArea(area)
      tracking = area
    }

    override func mouseEntered(with event: NSEvent) { updateColors(hovered: true) }
    override func mouseExited(with event: NSEvent) { updateColors(hovered: false) }

    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      updateColors(hovered: isHovered)
    }

    override func draw(_ dirtyRect: NSRect) {
      super.draw(dirtyRect)
      if isHovered {
        NSColor.quaternaryLabelColor.withAlphaComponent(0.05).setFill()
        dirtyRect.fill()
      }
    }

    private func updateColors(hovered: Bool) {
      if isHovered != hovered { needsDisplay = true }
      isHovered = hovered
      menuButton.contentTintColor = hovered ? .labelColor : .secondaryLabelColor
      effectiveAppearance.performAsCurrentDrawingAppearance {
        layer?.borderColor = NSColor.separatorColor.cgColor
        paused.layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
      }
    }
  }
#endif
