#if os(macOS)
  import AppKit

  /// A thinking paragraph has the same selectable field, line height and link handling as the chat.
  final class MacWorkedProse: NSView, MacMarkdownLinkOwner {
    let source: String
    let style: MessageTextStyle
    let openURL: ((URL) -> Void)?
    private var paragraphs: [(field: MacMarkdownLinkField, gap: CGFloat)] = []
    private var lastWidth: CGFloat?
    private var height: CGFloat = 0
    override var isFlipped: Bool { true }

    init?(_ source: String, palette: MessageTextPalette, environment: TranscriptTableEnvironment) {
      let ramp = palette.style.ramp
      let split = MessageTextSplits.shared.split(source, ramp: ramp)
      guard split.cited.isEmpty, split.pieces.count == 1, let piece = split.pieces.first,
        piece.inlineMath.isEmpty, case .text(let blocks) = piece.content
      else { return nil }
      let texts = blocks.compactMap { block -> AttributedString? in
        guard case .paragraph(let text) = block, !text.isQuestionReplyQuote else { return nil }
        return text
      }
      guard texts.count == blocks.count else { return nil }
      self.source = source
      style = palette.style
      openURL = { [weak environment] url in
        guard let values = environment?.values else { return }
        TranscriptTableTextCell.openURL(in: values)(url)
      }
      super.init(frame: .zero)
      let builder = MessageTextBuilder(palette: palette)
      let paragraph = NSMutableParagraphStyle()
      paragraph.lineBreakMode = .byWordWrapping
      paragraph.minimumLineHeight = ramp.bodyLineHeight
      paragraph.maximumLineHeight = ramp.bodyLineHeight
      for (index, text) in texts.enumerated() {
        let content = NSMutableAttributedString(
          attributedString: builder.inline(
            text, size: ramp.body, color: palette.secondary))
        content.addAttribute(
          .paragraphStyle, value: paragraph, range: NSRange(location: 0, length: content.length))
        for link in MessageTextDocument.links(in: content) {
          content.addAttributes(
            [.foregroundColor: palette.link, .underlineStyle: NSUnderlineStyle.single.rawValue],
            range: link.range)
        }
        let field = MacMarkdownLinkField(wrappingLabelWithString: "")
        field.linkOwner = self
        field.isSelectable = true
        field.allowsEditingTextAttributes = true
        field.lineBreakMode = .byWordWrapping
        field.maximumNumberOfLines = 0
        field.attributedStringValue = content
        addSubview(field)
        let gap = ramp.spacing(above: blocks[index], after: index > 0 ? blocks[index - 1] : nil)
        paragraphs.append((field, gap))
      }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func place(width: CGFloat, top: CGFloat) -> CGFloat {
      if lastWidth != width {
        lastWidth = width
        height = 0
        for (field, gap) in paragraphs {
          height += gap
          let insets = field.alignmentRectInsets
          let fieldWidth = width + insets.left + insets.right
          let bounds = NSRect(x: 0, y: 0, width: fieldWidth, height: .greatestFiniteMagnitude)
          let row = field.cell?.cellSize(forBounds: bounds).height ?? 0
          field.frame = NSRect(x: -insets.left, y: height, width: fieldWidth, height: row)
          height += row
        }
        // Match the streaming text view by rounding once across all paragraphs.
        height = ceil(height)
      }
      frame = CGRect(x: Theme.Spacing.section, y: top, width: width, height: height)
      return height
    }
  }
#endif
