import OmnigentCoreFFI

#if os(macOS)
  import AppKit
#else
  import OmnigentPlatform
  import UIKit
#endif

#if os(macOS)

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

// MARK: - MacAutomationCard+Layout

#if os(macOS)

  extension MacAutomationCard {
    static let titleFont = NSFont.preferredFont(forTextStyle: .headline, options: [:])
    static let detailFont = NSFont.preferredFont(forTextStyle: .subheadline, options: [:])

    private static func lineHeight(_ font: NSFont) -> CGFloat {
      ceil(font.ascender - font.descender + font.leading)
    }

    static var height: CGFloat {
      let lines = lineHeight(titleFont) + Theme.Spacing.tiny + lineHeight(detailFont)
      return max(Theme.Control.target, lines) + 2 * Theme.Spacing.medium
    }

    override func layout() {
      super.layout()
      let target = Theme.Control.target
      let gap = Theme.Spacing.small
      let leading = Theme.Spacing.large
      var trailing = max(0, bounds.width - gap - target)
      func place(
        _ view: NSView, _ start: CGFloat, _ top: CGFloat, _ width: CGFloat, _ height: CGFloat
      ) {
        view.frame = NSRect(
          x: rightToLeft ? bounds.width - start - width : start, y: top, width: width,
          height: height)
      }
      place(menuButton, trailing, (bounds.height - target) / 2, target, target)
      if unsafe activity.superview != nil {
        let size = activity.fittingSize
        trailing -= size.width + Theme.Spacing.medium
        place(activity, trailing, (bounds.height - size.height) / 2, size.width, size.height)
      }
      let available = max(0, trailing - Theme.Spacing.medium - leading)
      let titleHeight = Self.lineHeight(Self.titleFont)
      let detailHeight = Self.lineHeight(Self.detailFont)
      let titleTop = floor((bounds.height - titleHeight - Theme.Spacing.tiny - detailHeight) / 2)
      let badgeWidth = unsafe paused.superview == nil ? 0 : paused.intrinsicContentSize.width + 12
      let warningWidth: CGFloat = unsafe warning.superview == nil ? 0 : 13
      let marks =
        (badgeWidth > 0 ? badgeWidth + gap : 0) + (warningWidth > 0 ? warningWidth + gap : 0)
      let labelInset: CGFloat = 2
      let desired = ceil(title.cell?.cellSize.width ?? title.intrinsicContentSize.width)
      let nameWidth = min(desired, max(0, available - marks + labelInset))
      let textStart = leading - labelInset
      place(title, textStart, titleTop, nameWidth, titleHeight)
      var markX = textStart + nameWidth + gap
      if warningWidth > 0 {
        place(warning, markX, titleTop, warningWidth, titleHeight)
        markX += gap + warningWidth
      }
      if badgeWidth > 0 {
        let height = paused.intrinsicContentSize.height
        place(paused, markX, titleTop + floor((titleHeight - height) / 2), badgeWidth, height)
      }
      place(detail, textStart, titleTop + titleHeight + Theme.Spacing.tiny, available, detailHeight)
    }

    override var focusRingMaskBounds: NSRect { bounds }

    override func drawFocusRingMask() {
      NSBezierPath(
        roundedRect: bounds, xRadius: AutomationStyle.cardRadius,
        yRadius: AutomationStyle.cardRadius
      ).fill()
    }
  }
#endif

// MARK: - AutomationTouchCard

#if os(iOS)

  /// The action button is a separate hit target and accessibility element from the row's menu.
  final class AutomationTouchCard: UIView, UIContextMenuInteractionDelegate {
    private let primary = AutomationCardOpenButton(type: .custom)
    private let title = UILabel()
    private let detail = UILabel()
    private lazy var warning: UIImageView = {
      let warning = UIImageView(image: UIImage(systemName: "exclamationmark.triangle.fill"))
      warning.contentMode = .scaleAspectFit
      warning.tintColor = .systemRed
      warning.isAccessibilityElement = true
      warning.accessibilityLabel = String(localized: "Last run failed")
      return warning
    }()
    private lazy var paused: UILabel = {
      let paused = UILabel()
      paused.text = String(localized: "Paused")
      paused.textColor = .secondaryLabel
      paused.backgroundColor = .quaternarySystemFill
      paused.textAlignment = .center
      paused.layer.masksToBounds = true
      paused.adjustsFontForContentSizeCategory = true
      return paused
    }()
    private lazy var activity = UIActivityIndicatorView(style: .medium)
    private let menuButton = UIButton(type: .system)
    private var row: AutomationRow?
    private var actions = AutomationRowView.Actions()
    private var rtl = false
    private lazy var editTap: UITapGestureRecognizer = {
      let tap = UITapGestureRecognizer(target: self, action: #selector(edit))
      tap.numberOfTapsRequired = 2
      tap.cancelsTouchesInView = false
      return tap
    }()

    override init(frame: CGRect) {
      super.init(frame: frame)
      layer.cornerRadius = AutomationStyle.cardRadius
      layer.cornerCurve = .continuous
      layer.borderWidth = 0.5
      clipsToBounds = true
      primary.addTarget(self, action: #selector(open), for: .primaryActionTriggered)
      primary.activate = { [weak self] in self?.activate() ?? false }
      primary.addGestureRecognizer(editTap)
      primary.isPointerInteractionEnabled = true
      menuButton.isPointerInteractionEnabled = true
      menuButton.showsMenuAsPrimaryAction = true
      menuButton.setImage(UIImage(systemName: "ellipsis.circle"), for: .normal)
      menuButton.tintColor = .secondaryLabel
      detail.textColor = .secondaryLabel
      for label in [title, detail] {
        label.adjustsFontForContentSizeCategory = true
        label.lineBreakMode = .byTruncatingTail
      }
      title.isAccessibilityElement = false
      for child in [primary, title, detail, menuButton] {
        addSubview(child)
      }
      addInteraction(UIContextMenuInteraction(delegate: self))
      addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hover(_:))))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    static func height(for traits: UITraitCollection) -> CGFloat {
      let title = UIFont.preferredFont(forTextStyle: .headline, compatibleWith: traits)
      let detail = UIFont.preferredFont(forTextStyle: .subheadline, compatibleWith: traits)
      let lines = ceil(title.lineHeight) + Theme.Spacing.tiny + ceil(detail.lineHeight)
      return max(lines, Theme.Control.target) + 2 * Theme.Spacing.medium
    }

    func show(
      row: AutomationRow, actions: AutomationRowView.Actions, layoutDirection: InterfaceDirection
    ) {
      let previous = self.row
      self.row = row
      self.actions = actions
      rtl = layoutDirection == .rightToLeft
      title.font = .preferredFont(forTextStyle: .headline, compatibleWith: traitCollection)
      detail.font = .preferredFont(forTextStyle: .subheadline, compatibleWith: traitCollection)
      title.text = row.name
      detail.text = row.subtitle
      updateIndicators(row, previous: previous)
      primary.accessibilityLabel = row.name
      primary.accessibilityIdentifier = "automation-\(row.id)"
      let editable = !row.isReadOnly && actions.edit != nil
      primary.isEnabled = actions.open != nil || editable
      primary.accessibilityTraits = primary.isEnabled ? .button : .staticText
      editTap.isEnabled = actions.open == nil && editable
      detail.accessibilityIdentifier = "automation-schedule-\(row.id)"
      menuButton.accessibilityLabel = String(localized: "Actions for \(row.name)")
      menuButton.accessibilityIdentifier = "automation-menu-\(row.id)"
      menuButton.isEnabled = !row.isBusy
      menuButton.menu = row.isBusy ? nil : commandMenu()
      var elements: [UIView] = [primary]
      if row.lastRunFailed { elements.append(warning) }
      if row.isPaused { elements.append(paused) }
      accessibilityElements = elements + [detail, menuButton]
      setNeedsLayout()
    }

    private func updateIndicators(_ row: AutomationRow, previous: AutomationRow?) {
      if row.lastRunFailed {
        warning.accessibilityIdentifier = "automation-failed-\(row.id)"
        if warning.superview == nil { addSubview(warning) }
      } else if previous?.lastRunFailed == true {
        warning.removeFromSuperview()
      }
      if row.isPaused {
        paused.font = .preferredFont(forTextStyle: .caption1, compatibleWith: traitCollection)
        paused.accessibilityIdentifier = "automation-paused-\(row.id)"
        if paused.superview == nil { addSubview(paused) }
      } else if previous?.isPaused == true {
        paused.removeFromSuperview()
      }
      if row.isBusy {
        activity.startAnimating()
        if activity.superview == nil { addSubview(activity) }
      } else if previous?.isBusy == true {
        activity.stopAnimating()
        activity.removeFromSuperview()
      }
    }

    @objc private func open() { actions.open?() }

    private func activate() -> Bool {
      guard let action = actions.open ?? (row?.isReadOnly == false ? actions.edit : nil) else {
        return false
      }
      action()
      return true
    }

    @objc private func edit() {
      guard actions.open == nil, row?.isReadOnly == false else { return }
      actions.edit?()
    }

    @objc private func hover(_ gesture: UIHoverGestureRecognizer) {
      let over = gesture.state == .began || gesture.state == .changed
      backgroundColor = over ? .quaternarySystemFill : .clear
      menuButton.tintColor = over ? .label : .secondaryLabel
    }

    private func commandMenu() -> UIMenu {
      guard let row else { return UIMenu() }
      let items: [UIMenuElement] = actions.commands(for: row).map { command in
        var attributes: UIMenuElement.Attributes = command.perform == nil ? [.disabled] : []
        if command.destructive { attributes.insert(.destructive) }
        let item = UIAction(
          title: String(localized: String.LocalizationValue(command.title)),
          image: UIImage(systemName: command.symbol),
          identifier: .init("automation-\(command.id)"), attributes: attributes
        ) { _ in command.perform?() }
        item.subtitle = command.reason
        return command.destructive ? UIMenu(options: .displayInline, children: [item]) : item
      }
      return UIMenu(children: items)
    }

    func contextMenuInteraction(
      _ interaction: UIContextMenuInteraction,
      configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
      guard let menu = menuButton.menu, menuButton.isEnabled else { return nil }
      return UIContextMenuConfiguration(actionProvider: { _ in menu })
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      layer.borderColor = UIColor.separator.resolvedColor(with: traitCollection).cgColor
      let pad = Theme.Spacing.medium
      let start = Theme.Spacing.large
      let gap = Theme.Spacing.small
      let target = Theme.Control.target
      let trailing = bounds.width - gap - target
      menuButton.frame = rect(trailing, (bounds.height - target) / 2, target, target)
      primary.frame = rect(0, 0, max(0, trailing), bounds.height)
      var textEnd = trailing - pad
      if row?.isBusy == true {
        let size = activity.intrinsicContentSize
        textEnd -= size.width
        activity.frame = rect(textEnd, (bounds.height - size.height) / 2, size.width, size.height)
        textEnd -= pad
      }
      let width = max(0, textEnd - start)
      let titleHeight = ceil(title.font.lineHeight)
      let detailHeight = ceil(detail.font.lineHeight)
      let badgeHeight = row?.isPaused == true ? ceil(paused.font.lineHeight) + 2 : 0
      let line = max(titleHeight, badgeHeight)
      let top = (bounds.height - line - Theme.Spacing.tiny - detailHeight) / 2
      let symbol = ceil(detail.font.pointSize)
      let badge = badgeHeight > 0 ? min(width, ceil(paused.intrinsicContentSize.width) + 12) : 0
      let marks = (row?.lastRunFailed == true ? gap + symbol : 0) + (badge > 0 ? gap + badge : 0)
      let name = min(max(0, width - marks), ceil(title.intrinsicContentSize.width))
      title.frame = rect(start, top + (line - titleHeight) / 2, name, titleHeight)
      var cursor = start + name
      if row?.lastRunFailed == true {
        cursor += gap
        warning.frame = rect(cursor, top + (line - symbol) / 2, symbol, symbol)
        cursor += symbol
      }
      if badge > 0 {
        paused.frame = rect(cursor + gap, top + (line - badgeHeight) / 2, badge, badgeHeight)
        paused.layer.cornerRadius = badgeHeight / 2
      }
      detail.frame = rect(start, top + line + Theme.Spacing.tiny, width, detailHeight)
      title.textAlignment = rtl ? .right : .left
      detail.textAlignment = rtl ? .right : .left
    }

    private func rect(_ leading: CGFloat, _ top: CGFloat, _ width: CGFloat, _ height: CGFloat)
      -> CGRect
    {
      CGRect(
        x: rtl ? bounds.width - leading - width : leading, y: top, width: width, height: height)
    }
  }
  private final class AutomationCardOpenButton: UIButton {
    var activate: (() -> Bool)?
    override func accessibilityActivate() -> Bool { activate?() ?? false }
  }
#endif
