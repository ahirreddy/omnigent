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
      return CGSize(width: cursor.size.width, height: ceil(cursor.size.height))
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
      idealSize = CGSize(width: cursor.size.width, height: ceil(cursor.size.height))
    }
  }

  private final class MentionChip: NSView {
    private static let attributes: [NSAttributedString.Key: Any] = [
      .font: TranscriptTableCaptionLabel.font,
      .init(kCTForegroundColorFromContextAttributeName as String): true,
    ]
    private static let ellipsis = CTLineCreateWithAttributedString(
      NSAttributedString(string: "…", attributes: attributes))
    private static var symbols: [String: TranscriptTableCaptionLabel] = [:]
    private static var lines = BoundedCache<String, CTLine>(limit: 256)
    private var mention: UserPrompt.Mention?
    private var background = NSColor.quaternaryLabelColor
    private var foreground = NSColor.labelColor
    private var line: CTLine?
    private var caption: TranscriptTableCaptionLabel?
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
      let insets = 2 * Theme.Spacing.small + Theme.Spacing.small + symbol.imageFrame.width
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
      let size = CGSize(
        width: min(max(0, width), ceil(insets + used)),
        height: symbol.height + 2 * Theme.Spacing.tiny)
      return (size, visible)
    }

    private static func symbol(for mention: UserPrompt.Mention) -> TranscriptTableCaptionLabel {
      if let symbol = symbols[mention.symbol] { return symbol }
      let symbol = TranscriptTableCaptionLabel(symbol: mention.symbol)
      symbols[mention.symbol] = symbol
      return symbol
    }

    func show(_ next: UserPrompt.Mention, line: CTLine?, foreground: NSColor, background: NSColor) {
      self.background = background
      if mention != next || self.foreground != foreground {
        self.foreground = foreground
        mention = next
        toolTip = next.path
        let caption = Self.symbol(for: next)
        self.caption = caption
        glyph = caption.image?.withSymbolConfiguration(.init(paletteColors: [foreground]))
      }
      self.line = line
      needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
      let radius = bounds.height / 2
      background.setFill()
      NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
      guard let caption else { return }
      if let glyph {
        let rect = caption.imageFrame.offsetBy(dx: Theme.Spacing.small, dy: Theme.Spacing.tiny)
        glyph.draw(
          in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true,
          hints: nil)
      }
      let leading = 2 * Theme.Spacing.small + caption.imageFrame.width
      guard let line, let graphics = NSGraphicsContext.current?.cgContext else { return }
      graphics.saveGState()
      graphics.translateBy(
        x: leading, y: Theme.Spacing.tiny + caption.textTop + TranscriptTableCaptionLabel.baseline)
      graphics.scaleBy(x: 1, y: -1)
      graphics.textMatrix = .identity
      graphics.textPosition = .zero
      graphics.setFillColor(foreground.cgColor)
      CTLineDraw(line, graphics)
      graphics.restoreGState()
    }
  }
#endif
