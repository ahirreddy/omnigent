#if os(macOS)
  import AppKit

  /// A system symbol in a Label, centered on the text's capital letters.
  struct TranscriptTableCaptionLabel {
    static let font = NSFont.preferredFont(forTextStyle: .caption1)
    static let textHeight = ceil(font.ascender - font.descender + font.leading)
    static let baseline = NSLayoutManager().defaultBaselineOffset(for: font)
    let image: NSImage?
    let imageFrame: CGRect
    let textTop: CGFloat
    let height: CGFloat

    init(symbol: String, font: NSFont = Self.font, weight: NSFont.Weight = .regular) {
      let baseline =
        font == Self.font ? Self.baseline : NSLayoutManager().defaultBaselineOffset(for: font)
      let textHeight = ceil(font.ascender - font.descender + font.leading)
      let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: font.pointSize, weight: weight))
      self.image = image
      let size = image?.size ?? .zero
      let top =
        image.map {
          baseline - font.capHeight / 2 - (size.height - $0.alignmentRect.midY)
        } ?? 0
      textTop = -min(0, top)
      imageFrame = CGRect(origin: CGPoint(x: 0, y: textTop + top), size: size)
      height = max(textHeight, top + size.height) + textTop
    }
  }
#endif
