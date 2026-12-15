#if os(macOS)
  import AppKit

  extension MacMarkdownTable {
    final class Field: MacMarkdownLinkField {
      // Match the cell's drawing while scrolling. Layer updates brighten translucent text.
      override var wantsUpdateLayer: Bool { false }
    }

    /// The same text cell measures, draws and edits a value, including while its row scrolls in.
    final class Entry {
      private static let prototype = {
        let field = Field(wrappingLabelWithString: "")
        field.isSelectable = true
        field.allowsEditingTextAttributes = true
        return field
      }()
      private let text: NSTextFieldCell
      private(set) var field: Field?
      var frame = NSRect.zero {
        didSet { if frame != oldValue { field?.frame = frame } }
      }
      private var source: AttributedString?
      private var naturalWidth: CGFloat = 0
      private var measuredWidth: CGFloat?
      private(set) var measuredHeight: CGFloat = 0

      init() {
        guard let cell = Self.prototype.cell?.copy() as? NSTextFieldCell else {
          preconditionFailure("A wrapping label needs a text cell")
        }
        text = cell
      }

      func mount(in owner: Cells) {
        guard field == nil else { return }
        let label = Field(frame: frame)
        label.cell = text
        label.linkOwner = owner
        field = label
        owner.addSubview(label)
      }

      func draw(in owner: Cells) {
        text.draw(withFrame: frame, in: owner)
      }

      func format(
        _ value: AttributedString, header: Bool, alignment column: MarkdownAlignment,
        builder: MessageTextBuilder, restyle: Bool
      ) -> CGFloat {
        let alignment: NSTextAlignment =
          column == .center ? .center : (column == .trailing ? .right : .left)
        guard
          restyle || source != value || text.usesSingleLineMode != header
            || text.alignment != alignment
        else { return naturalWidth }

        source = value
        text.usesSingleLineMode = header
        text.lineBreakMode = header ? .byClipping : .byWordWrapping
        text.alignment = alignment
        let styled = builder.inline(
          value, size: builder.ramp.body, weight: header ? .semibold : .regular,
          color: builder.palette.text)
        let displayed = aligned(styled, to: alignment)
        if text.attributedStringValue != displayed {
          text.attributedStringValue = displayed
          field?.needsDisplay = true
        }
        let measured = text.cellSize.width.rounded(.up)
        naturalWidth = header ? measured : min(MessageTableColumns.maximum, measured)
        measuredWidth = nil
        return naturalWidth
      }

      func height(for width: CGFloat) -> CGFloat {
        if measuredWidth != width {
          let proposal = NSRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude)
          measuredHeight = text.cellSize(forBounds: proposal).height.rounded(.up)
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
