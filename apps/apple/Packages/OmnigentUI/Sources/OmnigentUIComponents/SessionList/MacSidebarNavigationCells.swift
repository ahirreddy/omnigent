#if os(macOS)
  import AppKit
  import OmnigentCoreFFI
  import OmnigentPlatform

  /// The table selects destinations; quick filters are independent buttons and keep that selection.
  final class MacSidebarNavigationButton: NSButton {
    private let glyph = NSImageView()
    private let name = NSTextField(labelWithString: "")
    private let count = NSTextField(labelWithString: "")
    private var source: SidebarNavigationSource?
    private struct Style: Equatable {
      let item: SidebarNavigationItem
      let selected: Bool
      let fonts: MacSidebarNavigationCell.Fonts
      let canDeleteGrid: Bool
      let bold: Bool
      let enabled: Bool
      let direction: InterfaceDirection
      let selection: NativeColor
      let hover: NativeColor
      let outline: NativeColor?
      let contrast: ThemeContrast.Key
    }
    private var style: Style?
    private var badgeFill: NSColor = .clear
    private var press: @MainActor () -> Void = {}
    private var tracking: NSTrackingArea?
    private var hovered = false
    private var symbol: String?
    private var symbolSize: CGFloat = 0
    private var symbolWeight = NSFont.Weight.regular

    @objc var drawnText: String { name.stringValue + "\t" + count.stringValue }

    override init(frame: NSRect) {
      super.init(frame: frame)
      title = ""
      isBordered = false
      setButtonType(.momentaryPushIn)
      focusRingType = .exterior
      target = self
      action = #selector(activate)
      glyph.imageScaling = .scaleProportionallyDown
      name.lineBreakMode = .byTruncatingTail
      count.alignment = .center
      for view in [glyph, name, count] as [NSView] {
        view.setAccessibilityElement(false)
        addSubview(view)
      }
      setAccessibilityElement(true)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func activate() { press() }

    func show(
      _ source: SidebarNavigationSource, environment: NativeViewContext,
      fonts: MacSidebarNavigationCell.Fonts, press: @escaping @MainActor () -> Void
    ) {
      self.press = press
      self.source = source
      let selection = environment.appearsActive ? Theme.selection : ThemeColor.primary.opacity(0.08)
      let contrast = ThemeContrast.Key(
        palette: environment.omnigentTheme.palette(for: environment.colorScheme),
        dark: environment.colorScheme == .dark,
        increased: environment.colorSchemeContrast == .increased)
      let style = Style(
        item: source.item, selected: source.selected, fonts: fonts,
        canDeleteGrid: source.deleteGrid != nil, bold: environment.legibilityWeight == .bold,
        enabled: environment.isEnabled,
        direction: environment.layoutDirection, selection: selection.resolve(in: environment),
        hover: ThemeColor.hover.resolve(in: environment),
        outline: environment.colorSchemeContrast == .increased
          ? ThemeColor.border.resolve(in: environment) : nil,
        contrast: contrast)
      toolTip = source.help
      setAccessibilityHelp(source.hint)
      guard self.style != style else { return }
      self.style = style
      updateAppearance(for: source, style: style, in: environment)
      setAccessibilityIdentifier(source.label.identifier)
      setAccessibilityLabel(source.label.title)
      setAccessibilitySelected(source.selected)
      updateGridAccessibility(identifier: source.label.identifier, canDelete: style.canDeleteGrid)
      needsLayout = true
      needsDisplay = true
    }

    func showBadge(_ text: String?) {
      let value = text ?? ""
      if count.stringValue != value {
        count.stringValue = value
        setAccessibilityValue(text)
        needsLayout = true
        needsDisplay = true
      }
    }

    override func accessibilityPerformPress() -> Bool {
      guard isEnabled else { return false }
      press()
      return true
    }

    override func menu(for event: NSEvent) -> NSMenu? {
      gadgetMenu() ?? super.menu(for: event)
    }

    func gridMenu() -> NSMenu? {
      guard isEnabled, let source, source.deleteGrid != nil else { return nil }
      let item = NSMenuItem(
        title: SidebarGrid.deleteTitle, action: #selector(deleteFromMenu(_:)), keyEquivalent: "")
      item.target = self
      item.representedObject = source.label.identifier
      item.image = NSImage(systemSymbolName: "trash", accessibilityDescription: nil)
      let menu = NSMenu()
      menu.addItem(item)
      return menu
    }

    @objc private func deleteFromMenu(_ item: NSMenuItem) {
      if let id = item.representedObject as? String { _ = deleteGrid(id) }
    }

    private func updateGridAccessibility(identifier: String, canDelete: Bool) {
      let actions: [NSAccessibilityCustomAction] =
        canDelete
        ? [
          NSAccessibilityCustomAction(name: SidebarGrid.deleteTitle) { [weak self] in
            self?.deleteGrid(identifier) == true
          }
        ] : []
      setAccessibilityCustomActions(actions)
    }

    private func deleteGrid(_ identifier: String) -> Bool {
      guard isEnabled, let source, source.label.identifier == identifier,
        let delete = source.deleteGrid
      else { return false }
      delete()
      return true
    }

    override var acceptsFirstResponder: Bool {
      source?.toggle != nil && super.acceptsFirstResponder
    }

    override var intrinsicContentSize: NSSize {
      NSSize(
        width: NSView.noIntrinsicMetric,
        height: max(Theme.Control.sidebarRow, name.intrinsicContentSize.height + 4))
    }

    override func layout() {
      super.layout()
      var content = bounds.insetBy(dx: Theme.Spacing.medium, dy: 0)
      let indent = source?.item.indent ?? 0
      if style?.direction != .rightToLeft { content.origin.x += indent }
      content.size.width -= indent
      guard !content.isEmpty else {
        glyph.frame = .zero
        name.frame = .zero
        count.frame = .zero
        return
      }
      let iconWidth = min(ceil(symbolSize * 1.4), content.width)
      let statusWidth = Theme.Control.icon + 2 * Theme.Spacing.extraSmall
      let badgeWidth =
        count.stringValue.isEmpty
        ? 0
        : min(
          content.width / 2, content.width - iconWidth,
          max(statusWidth, ceil(count.intrinsicContentSize.width) + Theme.Spacing.extraSmall))
      let spacing = Theme.Spacing.small
      let reverse = style?.direction == .rightToLeft
      func rect(_ leading: CGFloat, _ width: CGFloat, _ height: CGFloat) -> NSRect {
        let height = min(height, content.height)
        return NSRect(
          x: reverse ? content.maxX - leading - width : content.minX + leading,
          y: floor(content.midY - height / 2), width: width, height: height)
      }
      glyph.frame = rect(0, iconWidth, iconWidth)
      name.alignment = reverse ? .right : .left
      name.frame = rect(
        min(iconWidth + spacing, content.width),
        max(0, content.width - iconWidth - spacing - badgeWidth - (badgeWidth > 0 ? spacing : 0)),
        name.intrinsicContentSize.height)
      let overhang = min(Theme.Spacing.extraSmall, max(0, badgeWidth - statusWidth) / 2)
      count.frame = rect(
        content.width - badgeWidth + overhang, badgeWidth, count.intrinsicContentSize.height)
    }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      guard tracking == nil else { return }
      let area = NSTrackingArea(
        rect: .zero, options: [.activeInActiveApp, .inVisibleRect, .mouseEnteredAndExited],
        owner: self)
      addTrackingArea(area)
      tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
      hovered = true
      needsDisplay = true
    }
    override func mouseExited(with event: NSEvent) {
      hovered = false
      needsDisplay = true
    }

    override var focusRingMaskBounds: NSRect {
      let rect = bounds.insetBy(dx: Theme.Spacing.medium, dy: 1)
      return rect.isEmpty ? .zero : rect
    }

    override func drawFocusRingMask() {
      let rect = focusRingMaskBounds
      guard !rect.isEmpty else { return }
      NSBezierPath(
        roundedRect: rect, xRadius: Theme.Radius.small, yRadius: Theme.Radius.small
      ).fill()
    }

    override func draw(_ dirtyRect: NSRect) {
      guard let source, let style else { return }
      let rect = focusRingMaskBounds
      guard !rect.isEmpty else { return }
      let radius = Theme.Radius.small
      let fill = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
      if source.selected {
        style.selection.setFill()
        fill.fill()
      }
      let hover = style.hover
      if hovered || isHighlighted {
        hover.setFill()
        fill.fill()
      }
      if source.selected, let outline = style.outline {
        outline.setStroke()
        fill.stroke()
      }
      if !count.stringValue.isEmpty {
        let capsule = count.frame.insetBy(dx: 0, dy: -Theme.Spacing.tiny)
        badgeFill.setFill()
        NSBezierPath(roundedRect: capsule, xRadius: capsule.height / 2, yRadius: capsule.height / 2)
          .fill()
      }
    }
  }

  extension MacSidebarNavigationButton {
    private func updateAppearance(
      for source: SidebarNavigationSource, style: Style, in environment: NativeViewContext
    ) {
      let fonts = style.fonts
      let contrast = style.contrast
      let weight: NSFont.Weight
      if environment.legibilityWeight == .bold || (source.toggle != nil && source.selected) {
        weight = .semibold
      } else {
        weight = source.item == .newSession ? .medium : .regular
      }
      let font = NSFont.systemFont(ofSize: fonts.body, weight: weight)
      if name.font != font {
        name.font = font
        invalidateIntrinsicContentSize()
      }
      if symbol != source.label.symbol || symbolSize != fonts.body || symbolWeight != weight {
        symbol = source.label.symbol
        symbolSize = fonts.body
        symbolWeight = weight
        glyph.image = NSImage(systemSymbolName: source.label.symbol, accessibilityDescription: nil)?
          .withSymbolConfiguration(.init(pointSize: fonts.body, weight: weight))
      }
      name.stringValue = source.label.title
      isEnabled = environment.isEnabled
      let ink = isEnabled ? NSColor.labelColor : .disabledControlTextColor
      name.textColor = ink
      glyph.contentTintColor = ink
      count.font = .monospacedDigitSystemFont(ofSize: fonts.badge, weight: .semibold)
      switch source.item {
      case .inbox, .filter(.running):
        let tint = source.item == .inbox ? Theme.unread : Theme.success
        let badge = ThemeContrast.attention(
          SRGB(tint.resolve(in: environment)), key: contrast,
          minimum: ThemeContrast.textMinimum(increased: contrast.increased))
        count.textColor = badge.color.color
        badgeFill = badge.color.color.withAlphaComponent(badge.capsuleOpacity)
      case .filter(.needsResponse):
        count.textColor = Theme.attention.resolve(in: environment)
        badgeFill = ThemeColor.attentionFill.resolve(in: environment)
      default:
        count.textColor = .secondaryLabelColor
        badgeFill = .clear
      }
    }

    func gadgetMenu() -> NSMenu? {
      guard isEnabled, let source, let refresh = source.refreshPins else { return nil }
      let menu = NSMenu.sidebarMenu()
      if let failure = source.help {
        menu.addItem(withTitle: failure, action: nil, keyEquivalent: "").isEnabled = false
      }
      menu.sidebarAction(
        SidebarGadgets.refreshTitle, symbol: "arrow.clockwise", enabled: true, perform: refresh)
      return menu
    }
  }

  // MARK: - MacSidebarNavigationCell

  final class MacSidebarNavigationCell: NSTableCellView {
    struct Fonts: Equatable {
      var body = NSFont.preferredFont(forTextStyle: .body).pointSize
      var badge = NSFont.preferredFont(forTextStyle: .caption1).pointSize
    }

    private let observation = SidebarCellObservation()
    let button = MacSidebarNavigationButton()
    private var source: SidebarNavigationSource?

    override init(frame: NSRect) {
      super.init(frame: frame)
      button.translatesAutoresizingMaskIntoConstraints = false
      addSubview(button)
      NSLayoutConstraint.activate([
        button.leadingAnchor.constraint(equalTo: leadingAnchor),
        button.trailingAnchor.constraint(equalTo: trailingAnchor),
        button.topAnchor.constraint(equalTo: topAnchor),
        button.bottomAnchor.constraint(equalTo: bottomAnchor),
      ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(
      _ source: SidebarNavigationSource, environment: NativeViewContext, fonts: Fonts,
      select: @escaping @MainActor () -> Void
    ) {
      let reused = self.source?.item != source.item
      self.source = source
      button.show(source, environment: environment, fonts: fonts, press: source.toggle ?? select)
      if reused || source.liveBadge == nil { button.showBadge(source.snapshotBadge) }
      if let liveBadge = source.liveBadge {
        observation.observe(liveBadge) { [weak button] value in button?.showBadge(value) }
      } else {
        observation.cancel()
      }
    }

    override func viewWillDraw() {
      observation.startIfNeeded()
      super.viewWillDraw()
    }

    override func prepareForReuse() {
      super.prepareForReuse()
      observation.cancel()
      source = nil
    }

    // Destination clicks belong to the table, including its first-responder and bulk selection.
    override func hitTest(_ point: NSPoint) -> NSView? {
      guard source?.toggle != nil else { return nil }
      return super.hitTest(point) == nil ? nil : button
    }
  }
#endif
