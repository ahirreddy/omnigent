#if os(macOS)
  import AppKit

  extension MacMarkdownTable {
    /// A selectable table cell keeps its text and size as the surrounding rows stream in.
    final class Field: MacMarkdownLinkField {
      private var source: AttributedString?
      private var naturalWidth: CGFloat = 0
      private var measuredWidth: CGFloat?
      private(set) var measuredHeight: CGFloat = 0

      func format(
        _ value: AttributedString, header: Bool, alignment column: MarkdownAlignment,
        builder: MessageTextBuilder, restyle: Bool
      ) -> CGFloat {
        let alignment: NSTextAlignment =
          column == .center ? .center : (column == .trailing ? .right : .left)
        guard
          restyle || source != value || usesSingleLineMode != header || self.alignment != alignment
        else { return naturalWidth }

        source = value
        usesSingleLineMode = header
        lineBreakMode = header ? .byClipping : .byWordWrapping
        self.alignment = alignment
        let styled = builder.inline(
          value, size: builder.ramp.body, weight: header ? .semibold : .regular,
          color: builder.palette.text)
        let displayed = aligned(styled, to: alignment)
        if attributedStringValue != displayed { attributedStringValue = displayed }
        let measured = (cell?.cellSize.width ?? fittingSize.width).rounded(.up)
        naturalWidth = header ? measured : min(MessageTableColumns.maximum, measured)
        measuredWidth = nil
        return naturalWidth
      }

      func height(for width: CGFloat) -> CGFloat {
        if measuredWidth != width {
          let proposal = NSRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude)
          measuredHeight = cell?.cellSize(forBounds: proposal).height.rounded(.up) ?? 0
          measuredWidth = width
        }
        return measuredHeight
      }

      /// The label draws its attributed text, while the shared field editor reads the control's alignment.
      private func aligned(_ text: NSAttributedString, to alignment: NSTextAlignment)
        -> NSAttributedString
      {
        guard alignment != .left else { return text }
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = alignment
        paragraph.lineBreakMode = .byWordWrapping
        let displayed = NSMutableAttributedString(attributedString: text)
        displayed.addAttribute(
          .paragraphStyle, value: paragraph, range: NSRange(location: 0, length: text.length))
        return displayed
      }
    }
  }
#endif
