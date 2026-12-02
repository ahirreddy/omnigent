#if os(macOS)
  import AppKit

  struct MacInspectorResourceGeometry: Equatable {
    static let font = NSFont.preferredFont(forTextStyle: .body)
    let title: CGRect
    let summary: CGRect
    let disclosure: CGRect
    let height: CGFloat

    init(_ header: MacInspectorResourceHeader, width: CGFloat, rtl: Bool) {
      let inset = Theme.Spacing.small
      let glyph: CGFloat = header.canExpand ? 13 : 0
      let start = inset + (glyph == 0 ? 0 : glyph + Theme.Spacing.extraSmall)
      let available = max(1, width - start - inset)
      let gap = Theme.Spacing.small
      let titleWidth = min(
        ceil(header.title.size(withAttributes: [.font: Self.font]).width) + 4,
        max(1, floor(available * 0.55)))
      let summaryWidth = max(1, available - titleWidth - gap)
      func measured(_ string: String, width: CGFloat) -> CGFloat {
        let rect = string.boundingRect(
          with: NSSize(width: max(1, width - 4), height: .greatestFiniteMagnitude),
          options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: Self.font])
        return ceil(max(rect.height, Self.font.ascender - Self.font.descender)) + 1
      }
      let titleHeight = measured(header.title, width: titleWidth)
      let summaryHeight = measured(header.summary, width: summaryWidth)
      let content = max(titleHeight, summaryHeight)
      height = content + 2 * inset
      func frame(_ left: CGFloat, _ column: CGFloat, _ textHeight: CGFloat) -> CGRect {
        CGRect(
          x: rtl ? width - left - column : left, y: inset + floor((content - textHeight) / 2),
          width: column, height: textHeight)
      }
      title = frame(start, titleWidth, titleHeight)
      summary = frame(start + titleWidth + gap, summaryWidth, summaryHeight)
      disclosure = frame(inset, glyph, content)
    }
  }

  final class MacInspectorResourceCell: NSView {
    private let titleField = NSTextFieldCell(textCell: "")
    private let summaryField = NSTextFieldCell(textCell: "")
    private let chevron = NSImageCell(imageCell: nil)
    private var header: MacInspectorResourceHeader?
    private var rtl = false
    private var toggle: ((String) -> Void)?
    private static var symbols: [String: NSImage] = [:]
    let button = MacInspectorResourceButton()
    var showsSeparator = false {
      didSet { if showsSeparator != oldValue { needsDisplay = true } }
    }
    var geometry: MacInspectorResourceGeometry? {
      didSet { if geometry != oldValue { needsDisplay = true } }
    }
    override var isFlipped: Bool { true }

    init() {
      super.init(frame: .zero)
      for field in [titleField, summaryField] {
        field.font = MacInspectorResourceGeometry.font
        field.wraps = true
        field.lineBreakMode = .byWordWrapping
      }
      titleField.textColor = .labelColor
      summaryField.textColor = .secondaryLabelColor
      chevron.imageScaling = .scaleProportionallyDown
      button.title = ""
      button.isBordered = false
      button.setAccessibilityElement(true)
      button.setAccessibilityRole(.button)
      button.target = self
      button.action = #selector(pressed)
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ next: MacInspectorResourceHeader, rtl: Bool, toggle: @escaping (String) -> Void) {
      self.toggle = toggle
      guard header != next || self.rtl != rtl else { return }
      button.cancelPress()
      header = next
      self.rtl = rtl
      titleField.stringValue = next.title
      summaryField.stringValue = next.summary
      titleField.alignment = rtl ? .right : .left
      summaryField.alignment = rtl ? .left : .right
      let label = [next.title, next.summary].filter { !$0.isEmpty }.joined(separator: ", ")
      if next.canExpand {
        let name = next.isExpanded ? "chevron.down" : rtl ? "chevron.left" : "chevron.right"
        if Self.symbols[name] == nil {
          let config = NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold)
            .applying(.init(paletteColors: [.secondaryLabelColor]))
          Self.symbols[name] = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(config)
        }
        chevron.image = Self.symbols[name]
        button.open = next.isExpanded
        button.rtl = rtl
        button.setAccessibilityLabel(label)
        button.setAccessibilityValue(next.isExpanded ? "Expanded" : "Collapsed")
        let identifier = "inspector-section-\(next.id)"
        button.setAccessibilityIdentifier(identifier)
        button.cell?.setAccessibilityIdentifier(identifier)
        button.cell?.setAccessibilityLabel(label)
        button.cell?.setAccessibilityValue(next.isExpanded ? "Expanded" : "Collapsed")
        if !subviews.contains(button) { addSubview(button) }
      } else {
        button.removeFromSuperview()
        chevron.image = nil
      }
      button.isEnabled = next.canExpand
      setAccessibilityElement(!next.canExpand)
      setAccessibilityRole(next.canExpand ? .group : .staticText)
      setAccessibilityLabel(next.canExpand ? nil : label)
      needsDisplay = true
    }

    @objc private func pressed() {
      guard let header, header.canExpand else { return }
      toggle?(header.id)
    }

    override func layout() {
      super.layout()
      button.frame = bounds
    }

    override func draw(_ dirtyRect: NSRect) {
      super.draw(dirtyRect)
      guard let geometry else { return }
      titleField.draw(withFrame: geometry.title, in: self)
      summaryField.draw(withFrame: geometry.summary, in: self)
      if chevron.image != nil { chevron.draw(withFrame: geometry.disclosure, in: self) }
      if showsSeparator {
        let line = convertFromBacking(NSSize(width: 1, height: 1)).height
        NSColor.separatorColor.setFill()
        NSBezierPath.fill(CGRect(x: 0, y: bounds.maxY - line, width: bounds.width, height: line))
      }
    }
  }

  final class MacInspectorResourceButton: MacPressButton {
    var open = false
    var rtl = false

    override func keyDown(with event: NSEvent) {
      guard event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]),
        event.keyCode == 123 || event.keyCode == 124
      else {
        super.keyDown(with: event)
        return
      }
      if open != (event.keyCode == (rtl ? 123 : 124)) { performClick(nil) }
    }
  }
#endif
