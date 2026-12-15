#if os(macOS)
  import AppKit

  struct MacInspectorResourceGeometry: Equatable {
    static let font = NSFont.preferredFont(forTextStyle: .body)
    let title: CGRect
    let summary: CGRect
    let disclosure: CGRect
    let symbol: CGRect
    let height: CGFloat

    init(_ header: MacInspectorResourceHeader, width: CGFloat, rtl: Bool) {
      let inset = Theme.Spacing.small
      let glyph: CGFloat = header.action.hasButton ? 13 : 0
      let symbolStart = inset + (glyph == 0 ? 0 : glyph + Theme.Spacing.extraSmall)
      let symbolWidth: CGFloat = header.activitySymbol == nil ? 0 : ceil(header.font.pointSize) + 2
      let start = symbolStart + (symbolWidth == 0 ? 0 : symbolWidth + Theme.Spacing.extraSmall)
      let available = max(1, width - start - inset)
      let gap = Theme.Spacing.small
      let titleWidth = min(
        ceil(header.title.size(withAttributes: [.font: header.font]).width) + 4,
        header.summary.isEmpty ? available : max(1, floor(available * 0.55)))
      let summaryWidth = max(1, available - titleWidth - gap)
      func measured(_ string: String, width: CGFloat) -> CGFloat {
        let rect = string.boundingRect(
          with: NSSize(width: max(1, width - 4), height: .greatestFiniteMagnitude),
          options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: header.font])
        return ceil(max(rect.height, header.font.ascender - header.font.descender)) + 1
      }
      let titleHeight = measured(header.title, width: titleWidth)
      let summaryHeight = measured(header.summary, width: summaryWidth)
      let content = max(titleHeight, summaryHeight)
      let rowHeight: CGFloat
      if case .session = header.action {
        rowHeight = max(37, content + 2 * inset)
      } else {
        rowHeight = content + 2 * inset
      }
      height = rowHeight
      func frame(_ left: CGFloat, _ column: CGFloat, _ textHeight: CGFloat) -> CGRect {
        CGRect(
          x: rtl ? width - left - column : left, y: floor((rowHeight - textHeight) / 2),
          width: column, height: textHeight)
      }
      title = frame(start, titleWidth, titleHeight)
      summary = frame(start + titleWidth + gap, summaryWidth, summaryHeight)
      disclosure = frame(inset, glyph, content)
      symbol = frame(symbolStart, symbolWidth, content)
    }
  }

  final class MacInspectorResourceCell: NSView {
    private let titleField = NSTextFieldCell(textCell: "")
    private let summaryField = NSTextFieldCell(textCell: "")
    private let activityIcon = NSImageCell(imageCell: nil)
    private let chevron = NSImageCell(imageCell: nil)
    private var header: MacInspectorResourceHeader?
    private var rtl = false
    private var activate: ((String) -> Void)?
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
        field.wraps = true
        field.lineBreakMode = .byWordWrapping
      }
      titleField.textColor = .labelColor
      summaryField.textColor = .secondaryLabelColor
      activityIcon.imageScaling = .scaleProportionallyDown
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

    func show(_ next: MacInspectorResourceHeader, rtl: Bool, activate: @escaping (String) -> Void) {
      self.activate = activate
      guard header != next || self.rtl != rtl else { return }
      button.cancelPress()
      header = next
      self.rtl = rtl
      titleField.font = next.font
      summaryField.font = next.font
      titleField.stringValue = next.title
      summaryField.stringValue = next.summary
      titleField.alignment = rtl ? .right : .left
      summaryField.alignment = rtl ? .left : .right
      let label = [next.title, next.summary].filter { !$0.isEmpty }.joined(separator: ", ")
      let disabledLink = next.action.hasButton && !next.action.isEnabled
      titleField.textColor = disabledLink ? .disabledControlTextColor : .labelColor
      summaryField.textColor = disabledLink ? .disabledControlTextColor : .secondaryLabelColor
      activityIcon.image = next.activitySymbol.flatMap { Self.image(named: $0) }
      setAccessibilityIdentifier(next.activitySymbol == nil ? "" : "activity-\(next.id)")
      configureButton(next, label: label, rtl: rtl)
      needsDisplay = true
    }

    private func configureButton(_ next: MacInspectorResourceHeader, label: String, rtl: Bool) {
      var symbol: String?
      var disclosureValue: String?
      var hint: String?
      switch next.action {
      case .none: break
      case .disclosure(let expanded):
        disclosureValue = expanded ? "Expanded" : "Collapsed"
        symbol = expanded ? "chevron.down" : rtl ? "chevron.left" : "chevron.right"
      case .session:
        symbol = "arrow.triangle.branch"
        hint = "Opens the subagent session"
      }
      chevron.image = symbol.flatMap { Self.image(named: $0) }
      let enabled = next.action.isEnabled
      if next.action.hasButton {
        button.rowAction = next.action
        button.rtl = rtl
        button.setAccessibilityLabel(label)
        button.setAccessibilityValue(disclosureValue)
        button.setAccessibilityHelp(hint)
        let identifier =
          next.activitySymbol == nil ? "inspector-section-\(next.id)" : "activity-toggle-\(next.id)"
        button.setAccessibilityIdentifier(identifier)
        button.cell?.setAccessibilityIdentifier(identifier)
        button.cell?.setAccessibilityLabel(label)
        button.cell?.setAccessibilityValue(disclosureValue)
        if !subviews.contains(button) { addSubview(button) }
      } else {
        button.removeFromSuperview()
      }
      button.isEnabled = enabled
      setAccessibilityElement(!next.action.hasButton)
      setAccessibilityRole(next.action.hasButton ? .group : .staticText)
      setAccessibilityLabel(next.action.hasButton ? nil : label)
    }

    private static func image(named name: String) -> NSImage? {
      if let cached = symbols[name] { return cached }
      let isChevron = name.hasPrefix("chevron.")
      let config = NSImage.SymbolConfiguration(
        pointSize: isChevron ? 9 : MacInspectorResourceGeometry.font.pointSize,
        weight: isChevron ? .semibold : .regular
      ).applying(.init(paletteColors: [.secondaryLabelColor]))
      let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
        .withSymbolConfiguration(config)
      symbols[name] = image
      return image
    }

    @objc private func pressed() {
      guard let header, header.action.isEnabled else { return }
      switch header.action {
      case .disclosure: activate?(header.id)
      case .session(let destination, _):
        if let destination { activate?(destination) }
      case .none: break
      }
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
      if activityIcon.image != nil { activityIcon.draw(withFrame: geometry.symbol, in: self) }
      if chevron.image != nil { chevron.draw(withFrame: geometry.disclosure, in: self) }
      if showsSeparator {
        let line = convertFromBacking(NSSize(width: 1, height: 1)).height
        NSColor.separatorColor.setFill()
        NSBezierPath.fill(CGRect(x: 0, y: bounds.maxY - line, width: bounds.width, height: line))
      }
    }
  }

  final class MacInspectorResourceButton: MacPressButton {
    var rowAction = MacInspectorResourceHeader.Action.none
    var rtl = false

    override func keyDown(with event: NSEvent) {
      guard case .disclosure(let open) = rowAction,
        event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]),
        event.keyCode == 123 || event.keyCode == 124
      else {
        super.keyDown(with: event)
        return
      }
      if open != (event.keyCode == (rtl ? 123 : 124)) { performClick(nil) }
    }
  }
#endif
