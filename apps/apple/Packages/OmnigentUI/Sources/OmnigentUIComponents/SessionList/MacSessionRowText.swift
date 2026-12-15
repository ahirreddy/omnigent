#if os(macOS)
  import AppKit
  import OmnigentPlatform

  /// Draws up to three single-line labels, reusing their measurements while the sidebar resizes.
  final class MacSessionRowTextView: NSView {
    private static let titleFont = NSFont.preferredFont(forTextStyle: .callout)
    private static let unreadFont = NSFont.systemFont(
      ofSize: titleFont.pointSize, weight: .semibold)
    private static let captionFont = NSFont.preferredFont(forTextStyle: .caption1)
    private static let rightAligned: NSParagraphStyle = {
      let paragraph = NSMutableParagraphStyle()
      paragraph.lineBreakMode = .byTruncatingTail
      paragraph.alignment = .right
      return paragraph
    }()
    private static let truncating: NSParagraphStyle = {
      let paragraph = NSMutableParagraphStyle()
      paragraph.lineBreakMode = .byTruncatingTail
      paragraph.alignment = .natural
      return paragraph
    }()

    static let titleHeight = lineHeight(titleFont)
    var isEditingTitle = false {
      didSet { if isEditingTitle != oldValue { needsDisplay = true } }
    }
    private var content: SessionRowLabels?
    private var style: Style?
    private(set) var currentTitleFont = MacSessionRowTextView.titleFont
    var firstLineHeight: CGFloat { lines.first?.height ?? Self.titleHeight }
    private struct Style: Equatable {
      var size: InterfaceTextSize
      var bold: Bool
      var rtl: Bool
    }
    private var lines: [Line] = []
    private(set) var idealHeight: CGFloat = 0
    // The table assigns the width. Only measure glyphs for callers asking for a natural width.
    var idealSize: CGSize {
      let width = lines.reduce(CGFloat.zero) { max($0, ceil($1.inset + $1.text.size().width)) }
      return CGSize(width: width, height: idealHeight)
    }
    @objc var drawnText: String { lines.map(\.text.string).joined(separator: "\n") }

    private struct Line {
      var text: NSAttributedString
      var symbol: NSImage?
      var height: CGFloat
      var inset: CGFloat { symbol.map { $0.size.width + Theme.Spacing.tiny } ?? 0 }
    }

    private struct Symbol: Hashable {
      let name: String
      let size: CGFloat
      let color: NSColor
    }
    private static var symbols = BoundedCache<Symbol, NSImage?>(limit: 32)

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(
      _ next: SessionRowLabels, environment: NativeViewContext = NativeViewContext()
    ) {
      let nextStyle = Style(
        size: environment.dynamicTypeSize, bold: environment.legibilityWeight == .bold,
        rtl: environment.layoutDirection == .rightToLeft)
      guard next != content || nextStyle != style else { return }
      content = next
      style = nextStyle
      userInterfaceLayoutDirection = nextStyle.rtl ? .rightToLeft : .leftToRight
      let captionFont: NSFont
      if nextStyle.size == .large && !nextStyle.bold {
        currentTitleFont = next.unread ? Self.unreadFont : Self.titleFont
        captionFont = Self.captionFont
      } else {
        let font = environment.font(
          .callout, weight: next.unread || nextStyle.bold ? .semibold : .regular)
        currentTitleFont = font
        captionFont =
          environment.font(.caption1, weight: nextStyle.bold ? .semibold : .regular)
      }
      let title = line(
        .init(text: next.title), font: currentTitleFont,
        color: next.muted ? .secondaryLabelColor : .labelColor)
      lines = [title]
      for caption in [next.goal, next.metadata].compactMap({ $0 }) {
        lines.append(line(caption, font: captionFont, color: .secondaryLabelColor))
      }
      idealHeight = lines.reduce(CGFloat(lines.count - 1)) { $0 + $1.height }
      needsDisplay = true
    }

    private static func lineHeight(_ font: NSFont) -> CGFloat {
      ceil(font.ascender - font.descender + font.leading)
    }

    private func line(_ caption: SessionRowLabels.Caption, font: NSFont, color: NSColor) -> Line {
      let paragraph = style?.rtl == true ? Self.rightAligned : Self.truncating
      let text = NSAttributedString(
        string: caption.text,
        attributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph])
      let image = caption.symbol.flatMap { name in
        Self.symbols.value(for: Symbol(name: name, size: font.pointSize, color: color)) {
          NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(
              NSImage.SymbolConfiguration(pointSize: font.pointSize, weight: .regular)
                .applying(.init(paletteColors: [color])))
        }
      }
      return Line(text: text, symbol: image, height: Self.lineHeight(font))
    }

    override func draw(_ dirtyRect: NSRect) {
      var top: CGFloat = 0
      let rightToLeft = userInterfaceLayoutDirection == .rightToLeft
      for (index, line) in lines.enumerated() {
        if index == 0 && isEditingTitle {
          top += line.height + 1
          continue
        }
        var frame = CGRect(x: 0, y: top, width: bounds.width, height: line.height)
        if let image = line.symbol {
          let size = image.size
          let leading = rightToLeft ? bounds.maxX - size.width : bounds.minX
          let icon = CGRect(
            x: leading, y: frame.midY - size.height / 2, width: size.width, height: size.height)
          image.draw(
            in: icon, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true,
            hints: nil)
          let inset = line.inset
          if !rightToLeft { frame.origin.x += inset }
          frame.size.width = max(0, frame.width - inset)
        }
        line.text.draw(with: frame, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        top += line.height + 1
      }
    }

    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      needsDisplay = true
    }
  }
#endif
