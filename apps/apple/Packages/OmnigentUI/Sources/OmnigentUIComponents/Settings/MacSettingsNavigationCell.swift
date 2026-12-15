#if os(macOS)
  import AppKit
  import OmnigentPlatform

  struct MacSettingsNavigationStyle: Equatable {
    let selection: MacSidebarRowHighlight
    let hover: MacSidebarRowHighlight
    let selectedHover: MacSidebarRowHighlight
    let rightToLeft: Bool
    let enabled: Bool

    init(_ environment: NativeViewContext) {
      selection = MacSidebarRowHighlight(selected: true, hovered: false, in: environment)
      hover = MacSidebarRowHighlight(selected: false, hovered: true, in: environment)
      selectedHover = MacSidebarRowHighlight(selected: true, hovered: true, in: environment)
      rightToLeft = environment.layoutDirection == .rightToLeft
      enabled = environment.isEnabled
    }
  }

  final class MacSettingsNavigationCell: NSTableCellView {
    var activate: (() -> Bool)?
    private let title = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    private let keys = NSTextField(labelWithString: "")
    private let symbol = NSImageView()
    private var content: MacSettingsNavigation.Row?
    private var style: MacSettingsNavigationStyle?
    private var selected = false
    private var hovered = false
    private var tracking: NSTrackingArea?

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
      super.init(frame: frame)
      setAccessibilityElement(true)
      setAccessibilityRole(.button)
      title.font = .preferredFont(forTextStyle: .callout, options: [:])
      detail.font = .preferredFont(forTextStyle: .caption1, options: [:])
      keys.font = .monospacedSystemFont(
        ofSize: detail.font?.pointSize ?? NSFont.smallSystemFontSize, weight: .regular)
      detail.textColor = .secondaryLabelColor
      keys.textColor = .secondaryLabelColor
      for label in [title, detail, keys] {
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        label.setAccessibilityElement(false)
        label.cell?.setAccessibilityElement(false)
        addSubview(label)
      }
      symbol.setAccessibilityElement(false)
      addSubview(symbol)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ row: MacSettingsNavigation.Row, selected: Bool, style: MacSettingsNavigationStyle) {
      let changed = self.style != style
      self.style = style
      if self.selected != selected || changed {
        self.selected = selected
        setAccessibilitySelected(selected)
        setAccessibilityEnabled(style.enabled)
        needsDisplay = true
      }
      if changed {
        let alignment: NSTextAlignment = style.rightToLeft ? .right : .left
        title.alignment = alignment
        detail.alignment = alignment
        keys.alignment = style.rightToLeft ? .left : .right
        needsLayout = true
      }
      guard content != row else { return }
      content = row
      title.stringValue = row.title
      switch row {
      case .category(let name, let image):
        symbol.image = NSImage(systemSymbolName: image, accessibilityDescription: nil)
        symbol.isHidden = false
        detail.isHidden = true
        keys.isHidden = true
        setAccessibilityLabel(name)
      case .result(let entry):
        symbol.isHidden = true
        detail.isHidden = false
        detail.stringValue = entry.location
        keys.stringValue = entry.keys ?? ""
        keys.isHidden = entry.keys == nil
        setAccessibilityLabel(
          [entry.title, entry.location, entry.keys].compactMap { $0 }.joined(separator: ", "))
      }
      setAccessibilityIdentifier(row.identifier)
      needsLayout = true
    }

    override func accessibilityPerformPress() -> Bool { activate?() == true }

    override func layout() {
      super.layout()
      let inset = Theme.Spacing.large
      let available = max(0, bounds.width - 2 * inset)
      let titleHeight = ceil(title.intrinsicContentSize.height)
      func place(
        _ view: NSView, _ start: CGFloat, _ top: CGFloat, _ width: CGFloat, _ height: CGFloat
      ) {
        view.frame = NSRect(
          x: style?.rightToLeft == true ? bounds.width - start - width : start,
          y: top, width: width, height: height)
      }
      if !symbol.isHidden {
        let icon: CGFloat = 16
        place(symbol, inset, (bounds.height - icon) / 2, icon, icon)
        let offset = icon + Theme.Spacing.small
        place(
          title, inset + offset, (bounds.height - titleHeight) / 2, max(0, available - offset),
          titleHeight)
      } else {
        let captionHeight = ceil(detail.intrinsicContentSize.height)
        let top = floor((bounds.height - titleHeight - 1 - captionHeight) / 2)
        let keyWidth =
          keys.isHidden ? 0 : min(ceil(keys.cell?.cellSize.width ?? 0), available * 0.5)
        let textWidth = max(0, available - keyWidth - (keyWidth > 0 ? Theme.Spacing.small : 0))
        place(title, inset, top, textWidth, titleHeight)
        place(keys, inset + available - keyWidth, top, keyWidth, titleHeight)
        place(detail, inset, top + titleHeight + 1, available, captionHeight)
      }
    }

    override func draw(_ dirtyRect: NSRect) {
      super.draw(dirtyRect)
      guard let style, selected || hovered else { return }
      let highlight = selected ? (hovered ? style.selectedHover : style.selection) : style.hover
      highlight.draw(in: bounds.insetBy(dx: -Theme.Spacing.medium, dy: 0), box: nil, indent: 0)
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

    override func mouseEntered(with event: NSEvent) {
      hovered = true
      needsDisplay = true
    }
    override func mouseExited(with event: NSEvent) {
      hovered = false
      needsDisplay = true
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  }
#endif
