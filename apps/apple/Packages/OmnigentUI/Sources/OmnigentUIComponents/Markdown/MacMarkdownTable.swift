#if os(macOS)
  import AppKit
  import SwiftUI

  /// A settled transcript table keeps one selectable text field per cell in a single scroll view.
  struct MacMarkdownTable: NSViewRepresentable {
    let table: MarkdownTable
    var measurement: Measurement?

    /// The measuring host dismantles its grid before SwiftUI mounts the same block in the row.
    final class Measurement {
      fileprivate var cells: Cells?
    }

    /// Citations and math keep the Markdown grid's contextual actions and typesetting.
    static func supports(_ table: MarkdownTable) -> Bool {
      ([table.header] + table.rows).allSatisfy { row in
        row.allSatisfy { text in
          text.runs.allSatisfy {
            ($0.link == nil || MarkdownParser.safeURL($0.link?.absoluteString) != nil)
              && $0[WorkspacePathAttribute.self] == nil
              && $0[MathSpanAttribute.self] == nil
          }
        }
      }
    }

    func makeNSView(context: Context) -> Scroll { Scroll(measurement: measurement) }

    static func dismantleNSView(_ scroll: Scroll, coordinator: ()) {
      scroll.releaseMeasuredCells()
    }

    func updateNSView(_ scroll: Scroll, context: Context) {
      scroll.cells.openURL = TranscriptTableTextCell.openURL(in: context.environment)
      scroll.measurement = measurement
      scroll.cells.show(
        table, style: MessageTextStyle(environment: context.environment, code: MessageCodeFont()))
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView scroll: Scroll, context: Context)
      -> CGSize?
    {
      scroll.size(fitting: proposal.width)
    }

    final class Scroll: InnerScrollView {
      let cells: Cells
      fileprivate weak var measurement: Measurement?
      private var wasInWindow = false
      var scrollerStyleChanged: (() -> Void)?
      override var scrollerStyle: NSScroller.Style {
        didSet {
          if oldValue != scrollerStyle { scrollerStyleChanged?() }
        }
      }

      init(measurement: Measurement?) {
        self.measurement = measurement
        cells = measurement?.cells ?? Cells()
        measurement?.cells = nil
        super.init(frame: .zero)
        drawsBackground = false
        hasHorizontalScroller = true
        autohidesScrollers = true
        documentView = cells
      }

      @available(*, unavailable)
      required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if unsafe window != nil { wasInWindow = true }
      }

      fileprivate func releaseMeasuredCells() {
        guard !wasInWindow, let measurement, documentView === cells else { return }
        documentView = nil
        measurement.cells = cells
      }

      override func layout() {
        super.layout()
        cells.fit(minimumWidth: contentView.bounds.width)
      }

      func size(fitting proposedWidth: CGFloat?) -> CGSize {
        let width = proposedWidth.flatMap { $0.isFinite ? max(0, $0) : nil } ?? cells.naturalWidth
        cells.fit(minimumWidth: width)
        let ideal = cells.frame.size
        let showsScroller = scrollerStyle == .legacy && ideal.width > width + 0.5
        let bar =
          showsScroller ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
        return CGSize(width: width, height: ideal.height + bar)
      }
    }

    final class Cells: NSView, MacMarkdownLinkOwner {
      var openURL: ((URL) -> Void)?
      private var table: MarkdownTable?
      private var style: MessageTextStyle?
      private var fields: [NSTextField] = []
      private var rules: [NSRect] = []
      private var naturalWidths: [CGFloat] = []
      private var laidOutWidth: CGFloat?
      private(set) var headerHeight: CGFloat = 0
      private var headerFill = NSColor.clear
      private var border = NSColor.separatorColor

      var naturalWidth: CGFloat {
        MessageTableColumns.totalWidth(for: naturalWidths) + 2 * MessageTextMetrics.large
      }

      override var isFlipped: Bool { true }

      /// The expanded grid scrolls the header sideways with the columns and pins it vertically.
      func installPinnedHeader(_ header: NSView) {
        addSubview(header)
        for field in fields.prefix(table?.header.count ?? 0) { header.addSubview(field) }
      }

      func show(_ table: MarkdownTable, style: MessageTextStyle) {
        guard self.table != table || self.style != style else { return }
        self.table = table
        self.style = style
        let palette = MessageTextPalette(style)
        let builder = MessageTextBuilder(palette: palette)
        headerFill = NSColor(Color(style.tableColors.header))
        border = NSColor(Color(style.tableColors.border))
        let rows = [table.header] + table.rows
        var widths = Array(
          repeating: MessageTableColumns.minimum, count: rows.map(\.count).max() ?? 0)
        var index = 0
        for (rowIndex, row) in rows.enumerated() {
          for (column, value) in row.enumerated() {
            let field = field(at: index)
            field.usesSingleLineMode = rowIndex == 0
            field.lineBreakMode = rowIndex == 0 ? .byClipping : .byWordWrapping
            let text = builder.inline(
              value, size: style.ramp.body, weight: rowIndex == 0 ? .semibold : .regular,
              color: palette.text)
            let alignment = column < table.alignments.count ? table.alignments[column] : .leading
            field.alignment =
              alignment == .center ? .center : (alignment == .trailing ? .right : .left)
            let displayed = aligned(text, to: field.alignment)
            if field.attributedStringValue != displayed { field.attributedStringValue = displayed }
            // The field has no width constraints. Its cell includes the label insets and
            // supplies the same natural width without an Auto Layout pass per grid cell.
            let measured = field.cell?.cellSize.width ?? field.fittingSize.width
            let natural =
              rowIndex == 0
              ? measured.rounded(.up)
              : min(MessageTableColumns.maximum, measured.rounded(.up))
            widths[column] = max(widths[column], natural)
            index += 1
          }
        }
        naturalWidths = widths
        laidOutWidth = nil
        fit(minimumWidth: enclosingScrollView?.contentView.bounds.width ?? 0)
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

      func fit(minimumWidth: CGFloat) {
        let width = max(naturalWidth, minimumWidth)
        guard laidOutWidth != width, let table, let style else { return }
        laidOutWidth = width
        let widths = MessageTableColumns.fittedWidths(
          naturalWidths, filling: width - 2 * MessageTextMetrics.large)
        place(
          rows: [table.header] + table.rows, widths: widths, width: width,
          lineHeight: style.ramp.bodyLineHeight.rounded(.up))
      }

      private func place(
        rows: [[AttributedString]], widths: [CGFloat], width: CGFloat, lineHeight: CGFloat
      ) {
        let padding = MarkdownTableView.rowPadding
        var next = 0
        var rowTop: CGFloat = 0
        rules.removeAll(keepingCapacity: true)
        for (rowIndex, row) in rows.enumerated() {
          var columnLeft = MessageTextMetrics.large
          var rowHeight = lineHeight
          let start = next
          for column in row.indices {
            let field = fields[next]
            let cellWidth = widths[column]
            let height =
              field.cell?.cellSize(
                forBounds: NSRect(x: 0, y: 0, width: cellWidth, height: .greatestFiniteMagnitude)
              ).height.rounded(.up) ?? 0
            field.frame = NSRect(
              x: columnLeft, y: rowTop + padding, width: cellWidth, height: height)
            rowHeight = max(rowHeight, height)
            columnLeft += cellWidth + MessageTableColumns.spacing
            next += 1
          }
          for field in fields[start..<next] {
            field.frame.origin.y += ((rowHeight - field.frame.height) / 2).rounded(.down)
          }
          rowTop += rowHeight + 2 * padding
          if rowIndex == 0 { headerHeight = rowTop }
          if rowIndex < rows.count - 1 {
            rules.append(NSRect(x: 0, y: rowTop, width: width, height: 1))
            rowTop += 1
          }
        }
        while fields.count > next { fields.removeLast().removeFromSuperview() }
        setFrameSize(NSSize(width: width, height: rowTop))
        needsDisplay = true
      }

      private func field(at index: Int) -> NSTextField {
        if index < fields.count { return fields[index] }
        let field = MacMarkdownLinkField(wrappingLabelWithString: "")
        field.linkOwner = self
        field.isSelectable = true
        field.allowsEditingTextAttributes = true
        addSubview(field)
        fields.append(field)
        return field
      }

      override func draw(_ dirtyRect: NSRect) {
        headerFill.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: headerHeight).intersection(dirtyRect).fill()
        border.setFill()
        for rule in rules where dirtyRect.intersects(rule) {
          rule.fill()
        }
      }
    }
  }
#endif
