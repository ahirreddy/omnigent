#if os(macOS)
  import AppKit
  import CoreText
  import SwiftUI

  /// Read-only workspace references in a sent prompt. Each capsule has its own hover help.
  final class TranscriptTableMentionChips: NSView, TranscriptTableAccessorySurface {
    private let style: TranscriptTableTextStyle
    private var chips: [MentionChip] = []
    private var shownWidth: CGFloat?
    private var styleSerial = -1
    private(set) var accessory: TranscriptTableAccessory?
    private(set) var idealSize = CGSize.zero
    var onToggle: (@MainActor () -> Void)?
    var sizeChanged: (() -> Void)?
    override var isFlipped: Bool { true }

    init(style: TranscriptTableTextStyle) {
      self.style = style
      super.init(frame: .zero)
      setAccessibilityElement(true)
      setAccessibilityRole(.staticText)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    static func measure(_ mentions: [UserPrompt.Mention], width: CGFloat) -> CGSize {
      var cursor = FlowLayout.Cursor(width: width, spacing: Theme.Spacing.extraSmall)
      for mention in mentions {
        _ = cursor.place(MentionChip.layout(mention, width: width).size)
      }
      return cursor.size
    }

    func show(_ accessory: TranscriptTableAccessory, rowID: String, width: CGFloat) {
      guard case .mentions(let mentions) = accessory, let values = style.environment.values else {
        return
      }
      guard self.accessory != accessory || shownWidth != width || styleSerial != style.serial else {
        return
      }
      if self.accessory != accessory || styleSerial != style.serial {
        var label = UserPrompt.attachedPathLabel(mentions)
        label.locale = values.locale
        setAccessibilityLabel(String(localized: label))
      }
      self.accessory = accessory
      styleSerial = style.serial
      shownWidth = width
      while chips.count > mentions.count { chips.removeLast().removeFromSuperview() }
      let background = NSColor(Color(Color(nsColor: .quaternaryLabelColor).resolve(in: values)))
      let foreground = NSColor(Color(Color.primary.resolve(in: values)))
      var cursor = FlowLayout.Cursor(width: width, spacing: Theme.Spacing.extraSmall)
      for (index, mention) in mentions.enumerated() {
        if index == chips.count {
          let chip = MentionChip(frame: .zero)
          chips.append(chip)
          addSubview(chip)
        }
        let chip = chips[index]
        let layout = MentionChip.layout(mention, width: width)
        let frame = CGRect(origin: cursor.place(layout.size), size: layout.size)
        chip.show(mention, line: layout.line, foreground: foreground, background: background)
        if chip.frame != frame { chip.frame = frame }
      }
      idealSize = cursor.size
    }
  }

  private final class MentionChip: NSView {
    private static let font = NSFont.preferredFont(forTextStyle: .caption1)
    private static let textHeight = ceil(font.ascender - font.descender + font.leading)
    private static let baseline = ceil(font.ascender + font.leading / 2)
    private static let attributes: [NSAttributedString.Key: Any] = [
      .font: font, .init(kCTForegroundColorFromContextAttributeName as String): true,
    ]
    private static let ellipsis = CTLineCreateWithAttributedString(
      NSAttributedString(string: "…", attributes: attributes))
    private static var symbols: [String: NSImage] = [:]
    private static var lines = BoundedCache<String, CTLine>(limit: 256)
    private var mention: UserPrompt.Mention?
    private var background = NSColor.quaternaryLabelColor
    private var foreground = NSColor.labelColor
    private var line: CTLine?
    private var glyph: NSImage?
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
      super.init(frame: frame)
      clipsToBounds = true
      setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    static func layout(_ mention: UserPrompt.Mention, width: CGFloat) -> (
      size: CGSize, line: CTLine?
    ) {
      let symbol = symbol(for: mention)
      let insets = 2 * Theme.Spacing.small + Theme.Spacing.small + (symbol?.size.width ?? 0)
      let line = lines.value(for: mention.path) {
        CTLineCreateWithAttributedString(
          NSAttributedString(string: mention.path, attributes: attributes))
      }
      let available = max(0, width - insets)
      var used = CTLineGetTypographicBounds(line, nil, nil, nil)
      var visible: CTLine? = line
      if used > available {
        visible =
          available > 0 ? CTLineCreateTruncatedLine(line, available, .middle, ellipsis) : nil
        used = visible.map { CTLineGetTypographicBounds($0, nil, nil, nil) } ?? available
      }
      // Label aligns the symbol and caption at their first text baseline.
      let lineHeight = max(textHeight, baseline + (symbol?.alignmentRect.minY ?? 0))
      let size = CGSize(
        width: min(max(0, width), ceil(insets + used)),
        height: lineHeight + 2 * Theme.Spacing.tiny)
      return (size, visible)
    }

    private static func symbol(for mention: UserPrompt.Mention) -> NSImage? {
      if let symbol = symbols[mention.symbol] { return symbol }
      let symbol = NSImage(systemSymbolName: mention.symbol, accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: font.pointSize, weight: .regular))
      symbols[mention.symbol] = symbol
      return symbol
    }

    func show(_ next: UserPrompt.Mention, line: CTLine?, foreground: NSColor, background: NSColor) {
      self.background = background
      if mention != next || self.foreground != foreground {
        self.foreground = foreground
        mention = next
        toolTip = next.path
        glyph = Self.symbol(for: next)?.withSymbolConfiguration(.init(paletteColors: [foreground]))
      }
      self.line = line
      needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
      let radius = bounds.height / 2
      background.setFill()
      NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
      if let glyph {
        let rect = CGRect(
          x: Theme.Spacing.small,
          y: Theme.Spacing.tiny + Self.baseline - glyph.size.height + glyph.alignmentRect.minY,
          width: glyph.size.width, height: glyph.size.height)
        glyph.draw(
          in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true,
          hints: nil)
      }
      let leading = 2 * Theme.Spacing.small + (glyph?.size.width ?? 0)
      guard let line, let graphics = NSGraphicsContext.current?.cgContext else { return }
      graphics.saveGState()
      graphics.translateBy(x: leading, y: Theme.Spacing.tiny + Self.baseline)
      graphics.scaleBy(x: 1, y: -1)
      graphics.textMatrix = .identity
      graphics.textPosition = .zero
      graphics.setFillColor(foreground.cgColor)
      CTLineDraw(line, graphics)
      graphics.restoreGState()
    }
  }
#endif
