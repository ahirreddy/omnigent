#if os(macOS)
  import AppKit
  import QuartzCore

  /// Draw the fold as one accessible control so scrolling mounts just one view per button.
  final class TranscriptTableFoldButton: NSView {
    var toggled: (() -> Void)?
    let title = NSTextFieldCell(textCell: "")
    private var titleSize: NSSize = .zero
    private var area: NSTrackingArea?
    private var isHovered = false
    private var hoverColor: NSColor?
    private var size: CGFloat = 0
    @objc dynamic private var hoverOpacity: CGFloat = 0 {
      didSet { needsDisplay = true }
    }
    @objc dynamic private var chevronAngle: CGFloat = 0 {
      didSet { needsDisplay = true }
    }

    override static func defaultAnimation(forKey key: NSAnimatablePropertyKey) -> Any? {
      if key == #keyPath(chevronAngle) || key == #keyPath(hoverOpacity) {
        return CABasicAnimation()
      }
      return super.defaultAnimation(forKey: key)
    }

    /// The inset between the field's frame and the first glyph.
    static let labelInset: CGFloat = 2

    var isExpanded = false {
      didSet {
        guard isExpanded != oldValue else { return }
        chevronAngle = isExpanded ? -.pi / 2 : 0
        setAccessibilityValue(isExpanded ? "Expanded" : "Collapsed")
      }
    }

    init() {
      super.init(frame: .zero)
      title.textColor = Self.labelColor
      title.lineBreakMode = .byClipping
      title.usesSingleLineMode = true
      setAccessibilityElement(true)
      setAccessibilityRole(.button)
      setAccessibilityValue("Collapsed")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
      fatalError("init(coder:) is not supported")
    }

    /// Shows a fold's title at the transcript's label size.
    func show(
      title text: String, identifier: String, tooltip: String?, size: CGFloat, hover: NSColor?
    ) {
      if title.stringValue != text || size != self.size {
        title.stringValue = text
        if size != self.size {
          self.size = size
          title.font = .systemFont(ofSize: size)
        }
        let measured = title.attributedStringValue.size()
        titleSize = NSSize(width: ceil(measured.width), height: ceil(measured.height))
        needsDisplay = true
      }
      toolTip = tooltip
      hoverColor = hover
      if isHovered { needsDisplay = true }
      setAccessibilityLabel(text)
      setAccessibilityIdentifier("worked-fold-\(identifier)")
    }

    private static let labelColor = NSColor(name: nil) { _ in
      NSColor.labelColor.withAlphaComponent(0.76)
    }
    private static let symbolStyle = NSImage.SymbolConfiguration(
      pointSize: NSFont.preferredFont(forTextStyle: .caption2).pointSize, weight: .semibold)
    static let chevronImage = NSImage(
      systemSymbolName: "chevron.right", accessibilityDescription: nil)?
      .withSymbolConfiguration(symbolStyle)
    private static let tintedChevron = chevronImage?.withSymbolConfiguration(
      symbolStyle.applying(.init(paletteColors: [.labelColor])))

    static func controlHeight(font: NSFont) -> CGFloat {
      let text = (font.ascender - font.descender + font.leading).rounded(.up)
      let content = max(text, chevronImage?.size.height ?? 0)
      return max(Theme.Control.target, content + 2 * Theme.Spacing.extraSmall)
    }

    override var fittingSize: NSSize {
      let font = title.font ?? .systemFont(ofSize: size)
      // The expanded arrow is wider than the upright symbol.
      let symbol = Self.chevronImage?.size ?? .zero
      return NSSize(
        width: titleSize.width + Theme.Spacing.small + max(symbol.width, symbol.height),
        height: Self.controlHeight(font: font))
    }

    override func draw(_ dirtyRect: NSRect) {
      if hoverOpacity > 0, let hoverColor {
        hoverColor.withAlphaComponent(hoverColor.alphaComponent * hoverOpacity).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: Theme.Radius.small, yRadius: Theme.Radius.small)
          .fill()
      }
      let label = CGRect(
        x: -Self.labelInset, y: ((bounds.height - titleSize.height) / 2).rounded(),
        width: titleSize.width + 2 * Self.labelInset, height: titleSize.height)
      title.draw(withFrame: label, in: self)
      guard let image = Self.tintedChevron, let context = NSGraphicsContext.current?.cgContext
      else {
        return
      }
      let rect = CGRect(
        x: titleSize.width + Theme.Spacing.small,
        y: ((bounds.height - image.size.height) / 2).rounded(),
        width: image.size.width, height: image.size.height)
      context.saveGState()
      defer { context.restoreGState() }
      if chevronAngle != 0 {
        context.translateBy(x: rect.midX, y: rect.midY)
        context.rotate(by: chevronAngle)
        context.translateBy(x: -rect.midX, y: -rect.midY)
      }
      image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 0.7)
    }

    /// Fades `content` in as the fold opens, and turns the chevron, unless motion is reduced.
    func reveal(_ content: NSView) {
      guard Self.animates else { return }
      let rotation = chevronAngle
      chevronAngle = isExpanded ? 0 : -.pi / 2
      content.alphaValue = 0
      NSAnimationContext.runAnimationGroup { context in
        context.duration = 0.2
        context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        animator().chevronAngle = rotation
        content.animator().alphaValue = 1
      }
    }

    /// Whether views animate: not with reduced motion, nor in tests.
    static var animates: Bool {
      Theme.Motion.isEnabled && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    // MARK: Pointer

    override func hitTest(_ point: NSPoint) -> NSView? {
      frame.contains(point) ? self : nil
    }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      // One area that follows the visible rect, so scrolling rebuilds nothing.
      guard area == nil else { return }
      let area = NSTrackingArea(
        rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
        owner: self)
      addTrackingArea(area)
      self.area = area
    }

    override func mouseEntered(with event: NSEvent) { setHovered(true) }

    override func mouseExited(with event: NSEvent) { setHovered(false) }

    private func setHovered(_ hovered: Bool) {
      guard hovered != isHovered else { return }
      isHovered = hovered
      let alpha: CGFloat = hovered ? 1 : 0
      guard Self.animates else {
        hoverOpacity = alpha
        return
      }
      NSAnimationContext.runAnimationGroup { context in
        context.duration = 0.16
        context.timingFunction = CAMediaTimingFunction(name: .easeOut)
        animator().hoverOpacity = alpha
      }
    }

    override func mouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
      guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
      toggled?()
    }

    override func accessibilityPerformPress() -> Bool {
      toggled?()
      return true
    }
  }

  /// A separator hairline below the fold header.
  final class TranscriptTableRuleView: NSView {
    init() {
      super.init(frame: .zero)
      wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
      fatalError("init(coder:) is not supported")
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
      // The effective appearance is current here, so the color resolves for it.
      layer?.backgroundColor = NSColor.separatorColor.cgColor
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  }

  /// The space below a transcript with an empty footer.
  final class TranscriptTableSpacerCell: NSView, TranscriptTableCell {
    private(set) var shown: TranscriptTableShown?
    private(set) var kind: TranscriptTableCellKind?
    var idealSizeChanged: ((any TranscriptTableCell) -> Void)?

    private(set) var idealHeight: CGFloat = 0

    func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
      shown = TranscriptTableShown(id: row.id, version: version, width: width)
      kind = .native(row.kind)
      switch row.content {
      case .footer(let footer):
        idealHeight = TranscriptTableFooterView.bottomPadding(
          isCLI: footer.isCLI, hasContent: false)
      case .segment, .block, .header: idealHeight = 0
      }
    }

    func settle() {}

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  }
#endif
