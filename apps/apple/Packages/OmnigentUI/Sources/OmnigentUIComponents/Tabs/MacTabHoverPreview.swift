#if os(macOS)
  import AppKit

  extension TabHoverCard {
    /// A pointer preview. Its tab exposes the same information to VoiceOver.
    final class Card: NSView {
      private let material = NSVisualEffectView()
      private let icon = NSImageView()
      private let labels = MacTabHoverLabels()
      private var symbol: String?

      override var isFlipped: Bool { true }
      override func hitTest(_ point: NSPoint) -> NSView? { nil }
      override var acceptsFirstResponder: Bool { false }

      init(details: TabHoverDetails) {
        super.init(frame: .zero)
        material.material = .popover
        material.blendingMode = .withinWindow
        material.wantsLayer = true
        material.layer?.cornerRadius = 8
        material.layer?.masksToBounds = true
        material.layer?.borderWidth = 1
        addSubview(material)
        addSubview(icon)
        addSubview(labels)
        setAccessibilityElement(false)
        setAccessibilityChildren([])
        show(details)
      }

      @available(*, unavailable)
      required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

      override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        effectiveAppearance.performAsCurrentDrawingAppearance {
          material.layer?.borderColor = NSColor.separatorColor.cgColor
        }
        labels.needsDisplay = true
      }

      func show(_ details: TabHoverDetails) {
        if symbol != details.symbol {
          symbol = details.symbol
          icon.image = NSImage(systemSymbolName: details.symbol, accessibilityDescription: nil)
        }
        labels.show([details.title, details.context] + details.details)
      }

      func fit(in availableWidth: CGFloat) {
        let inset: CGFloat = 14
        let width = max(0, min(284, availableWidth))
        let textWidth = max(0, width - 2 * inset)
        let symbolWidth = min(16, textWidth)
        let rtl = userInterfaceLayoutDirection == .rightToLeft
        let size = labels.measure(width: textWidth, symbolWidth: symbolWidth, rtl: rtl)
        let frame = CGRect(origin: CGPoint(x: inset, y: inset), size: size)
        if labels.frame != frame { labels.frame = frame }
        let symbolFrame = CGRect(
          x: rtl ? width - inset - symbolWidth : inset, y: inset, width: symbolWidth,
          height: symbolWidth)
        if icon.frame != symbolFrame { icon.frame = symbolFrame }
        let cardSize = CGSize(width: width, height: size.height + 2 * inset)
        if self.frame.size != cardSize { setFrameSize(cardSize) }
        let backdrop = bounds.insetBy(dx: 4, dy: 4)
        if material.frame != backdrop { material.frame = backdrop }
      }
    }

  }

  final class MacTabHoverLabels: NSView {
    private struct Line {
      var value: NSAttributedString
      var frame = CGRect.zero
      var measuredWidth: CGFloat?
      var height: CGFloat = 0
    }

    private var lines: [Line] = []
    private var paragraph = NSParagraphStyle.default
    private let styles: [NSFont.TextStyle] = [.headline, .subheadline, .caption1]

    override var isFlipped: Bool { true }
    @objc var drawnText: String { lines.map { $0.value.string }.joined(separator: "\n") }
    var titleFrame: CGRect { lines.first?.frame ?? .zero }

    func show(_ strings: [String]) {
      while lines.count > strings.count { setNeedsDisplay(lines.removeLast().frame) }
      for (index, string) in strings.enumerated() {
        if index < lines.count, lines[index].value.string == string { continue }
        let font = NSFont.preferredFont(forTextStyle: styles[min(index, styles.count - 1)])
        let color: NSColor = index < 2 ? .labelColor : .secondaryLabelColor
        let value = NSAttributedString(
          string: string,
          attributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph])
        if index == lines.count {
          lines.append(Line(value: value))
        } else {
          setNeedsDisplay(lines[index].frame)
          lines[index].value = value
          lines[index].measuredWidth = nil
        }
      }
    }

    func measure(width: CGFloat, symbolWidth: CGFloat, rtl: Bool) -> CGSize {
      let alignment: NSTextAlignment = rtl ? .right : .left
      if paragraph.alignment != alignment {
        let style = NSMutableParagraphStyle()
        style.alignment = alignment
        paragraph = style
        for index in lines.indices {
          let text = NSMutableAttributedString(attributedString: lines[index].value)
          text.addAttribute(
            .paragraphStyle, value: style, range: NSRange(location: 0, length: text.length))
          lines[index].value = text
          lines[index].measuredWidth = nil
        }
        needsDisplay = true
      }
      var top: CGFloat = 0
      for index in lines.indices {
        let leading = index == 0 ? min(width, symbolWidth + 6) : 0
        let available = width - leading
        if lines[index].measuredWidth != available {
          let measured = lines[index].value.boundingRect(
            with: CGSize(width: available, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading])
          lines[index].height = ceil(measured.height)
          lines[index].measuredWidth = available
        }
        let height = max(index == 0 ? symbolWidth : 0, lines[index].height)
        let rect = CGRect(x: rtl ? 0 : leading, y: top, width: available, height: height)
        if lines[index].frame != rect {
          setNeedsDisplay(lines[index].frame)
          lines[index].frame = rect
          setNeedsDisplay(rect)
        }
        top += height + 4
      }
      return CGSize(width: width, height: max(0, top - 4))
    }

    override func draw(_ dirtyRect: NSRect) {
      for line in lines where line.frame.intersects(dirtyRect) {
        line.value.draw(with: line.frame, options: [.usesLineFragmentOrigin, .usesFontLeading])
      }
    }
  }
#endif
