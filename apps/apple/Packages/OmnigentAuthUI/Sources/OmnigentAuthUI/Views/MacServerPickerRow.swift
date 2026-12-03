#if os(macOS)
  import AppKit

  /// The option remains a keyboard/VoiceOver button; decorative text is a single two-line label.
  final class MacServerPickerRow: NSView {
    var choose: (() -> Void)?
    var forget: (() -> Void)?
    private let primary = ChoiceButton()
    private let caption = NSTextField(labelWithString: "")
    private var remove: NSButton?
    private var managed: NSTextField?
    private var option: ServerPickerOption?
    private var symbol: NSImage?
    private var area: NSTrackingArea?
    private var hovered = false
    private lazy var forgetAction = NSAccessibilityCustomAction(
      name: String(localized: "Forget Server")
    ) { [weak self] in
      guard let self, self.primary.isEnabled, let forget = self.forget else { return false }
      forget()
      return true
    }

    override var isFlipped: Bool { true }
    var height: CGFloat { option?.subtitle != nil || option?.badge != nil ? 48 : 36 }

    override init(frame: CGRect) {
      super.init(frame: frame)
      primary.title = ""
      primary.isBordered = false
      primary.setButtonType(.momentaryPushIn)
      primary.target = self
      primary.action = #selector(selectServer)
      primary.owner = self
      addSubview(primary)
      caption.maximumNumberOfLines = 2
      caption.usesSingleLineMode = false
      caption.setAccessibilityElement(false)
      caption.cell?.setAccessibilityElement(false)
      addSubview(caption)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ value: ServerPickerOption) {
      guard option != value else { return }
      option = value
      symbol = NSImage(systemSymbolName: value.systemImage, accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(paletteColors: [.secondaryLabelColor]))
      updateCaption(value)
      if value.isManaged, managed == nil {
        let label = NSTextField(labelWithString: String(localized: "Managed"))
        label.font = .systemFont(
          ofSize: NSFont.preferredFont(forTextStyle: .caption2).pointSize, weight: .semibold)
        label.alignment = .center
        label.setAccessibilityElement(false)
        label.cell?.setAccessibilityElement(false)
        addSubview(label)
        managed = label
      }
      primary.setAccessibilityIdentifier(value.identifier)
      primary.cell?.setAccessibilityIdentifier(value.identifier)
      primary.setAccessibilityLabel(value.accessibilityLabel)
      primary.cell?.setAccessibilityLabel(value.accessibilityLabel)
      if !value.isManaged {
        primary.setAccessibilityCustomActions([forgetAction])
        primary.cell?.setAccessibilityCustomActions([forgetAction])
      }
      primary.setAccessibilityHelp(String(localized: "Connects to this server"))
      remove?.setAccessibilityLabel("Forget \(value.title)")
      needsDisplay = true
      needsLayout = true
    }

    private func updateCaption(_ value: ServerPickerOption) {
      let paragraph = NSMutableParagraphStyle()
      paragraph.lineBreakMode = .byTruncatingTail
      paragraph.alignment = userInterfaceLayoutDirection == .rightToLeft ? .right : .left
      let text = NSMutableAttributedString(
        string: value.title,
        attributes: [
          .font: NSFont.systemFont(ofSize: NSFont.systemFontSize),
          .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph,
        ])
      if value.badge != nil || value.subtitle != nil {
        text.append(NSAttributedString(string: "\n"))
      }
      if let badge = value.badge {
        text.append(
          NSAttributedString(
            string: " \(badge) ",
            attributes: [
              .font: NSFont.systemFont(
                ofSize: NSFont.preferredFont(forTextStyle: .caption2).pointSize, weight: .medium),
              .foregroundColor: NSColor.labelColor, .backgroundColor: NSColor.quaternaryLabelColor,
              .paragraphStyle: paragraph,
            ]))
        text.append(NSAttributedString(string: "  "))
      }
      if let subtitle = value.subtitle {
        let detail = paragraph.mutableCopy() as? NSMutableParagraphStyle ?? paragraph
        detail.lineBreakMode = .byTruncatingMiddle
        text.append(
          NSAttributedString(
            string: subtitle,
            attributes: [
              .font: NSFont.preferredFont(forTextStyle: .caption1),
              .foregroundColor: value.subtitleIsError
                ? NSColor.systemRed : NSColor.secondaryLabelColor, .paragraphStyle: detail,
            ]))
      }
      caption.attributedStringValue = text
    }

    func apply(enabled: Bool, direction: NSUserInterfaceLayoutDirection) {
      primary.isEnabled = enabled
      remove?.isEnabled = enabled
      if direction != userInterfaceLayoutDirection {
        userInterfaceLayoutDirection = direction
        if let option { updateCaption(option) }
        needsLayout = true
      }
    }

    @objc private func selectServer() { choose?() }
    @objc private func forgetServer() { forget?() }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      guard area == nil else { return }
      let area = NSTrackingArea(
        rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .mouseEnteredAndExited],
        owner: self)
      self.area = area
      addTrackingArea(area)
    }

    override func mouseEntered(with event: NSEvent) {
      hovered = true
      if let option, !option.isManaged, remove == nil {
        let button = NSButton(
          image: NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: nil)
            ?? NSImage(), target: self, action: #selector(forgetServer))
        button.isBordered = false
        button.contentTintColor = .tertiaryLabelColor
        button.toolTip = String(localized: "Forget this server")
        button.setAccessibilityLabel("Forget \(option.title)")
        button.setAccessibilityIdentifier("auth.forget-server")
        button.cell?.setAccessibilityIdentifier("auth.forget-server")
        button.isEnabled = primary.isEnabled
        addSubview(button)
        remove = button
      }
      remove?.isHidden = false
      needsLayout = true
      needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
      hovered = false
      remove?.isHidden = true
      needsDisplay = true
    }

    override func draw(_ dirtyRect: CGRect) {
      if hovered {
        NSColor.labelColor.withAlphaComponent(0.05).setFill()
        bounds.fill()
      }
      let rtl = userInterfaceLayoutDirection == .rightToLeft
      let rect = CGRect(
        x: rtl ? bounds.width - 30 : 12, y: (bounds.height - 18) / 2, width: 18, height: 18)
      symbol?.draw(
        in: rect, from: .zero, operation: .sourceOver, fraction: primary.isEnabled ? 1 : 0.5,
        respectFlipped: true, hints: nil)
      if let managed {
        NSColor.quaternaryLabelColor.setFill()
        NSBezierPath(roundedRect: managed.frame, xRadius: 7, yRadius: 7).fill()
      }
    }

    override func hitTest(_ point: CGPoint) -> NSView? {
      guard super.hitTest(point) != nil else { return nil }
      let location = unsafe convert(point, from: superview)
      if let remove, !remove.isHidden, remove.frame.contains(location) { return remove }
      return primary
    }

    override func menu(for event: NSEvent) -> NSMenu? {
      guard option?.isManaged == false, primary.isEnabled else { return nil }
      let menu = NSMenu()
      let item = menu.addItem(
        withTitle: String(localized: "Forget Server"), action: #selector(forgetServer),
        keyEquivalent: "")
      item.target = self
      item.image = NSImage(systemSymbolName: "trash", accessibilityDescription: nil)
      return menu
    }

    override func layout() {
      super.layout()
      primary.frame = bounds
      let rtl = userInterfaceLayoutDirection == .rightToLeft
      let trailing = managed.map { $0.intrinsicContentSize.width + 12 } ?? 18
      let width = max(0, bounds.width - 12 - 30 - 8 - trailing - 12)
      let textHeight = ceil(
        caption.cell?.cellSize(forBounds: CGRect(x: 0, y: 0, width: max(1, width), height: height))
          .height ?? caption.intrinsicContentSize.height)
      caption.frame = CGRect(
        x: rtl ? 12 + trailing + 8 : 42, y: (height - textHeight) / 2, width: width,
        height: textHeight)
      if let managed {
        let badgeHeight = managed.intrinsicContentSize.height
        managed.frame = CGRect(
          x: rtl ? 12 : bounds.width - 12 - trailing, y: (height - badgeHeight) / 2,
          width: trailing,
          height: badgeHeight)
      }
      remove?.frame = CGRect(
        x: rtl ? 12 : bounds.width - 30, y: (height - 18) / 2, width: 18, height: 18)
    }

    private final class ChoiceButton: NSButton {
      weak var owner: MacServerPickerRow?
      override func menu(for event: NSEvent) -> NSMenu? { owner?.menu(for: event) }
    }
  }
#endif
