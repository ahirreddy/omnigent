#if os(macOS)
  import AppKit
  import OmnigentPlatform

  /// A settled transcript table keeps one selectable text field per cell in a single scroll view.
  struct MacMarkdownTable: NativeControlConfiguration {
    let table: MarkdownTable
    var measurement: Measurement?

    /// The row can reuse the cells that measured this grid.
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

    typealias Coordinator = Void
    typealias Control = Scroll
    func makeControl(context: Context) -> Scroll { Scroll(measurement: measurement) }

    static func releaseControl(_ scroll: Scroll, coordinator: ()) {
      scroll.releaseMeasuredCells()
    }

    func refresh(_ scroll: Scroll, context: Context) {
      scroll.cells.openURL = TranscriptTableTextCell.openURL(in: context.environment)
      scroll.measurement = measurement
      scroll.cells.show(
        table, style: MessageTextStyle(environment: context.environment, code: MessageCodeFont()))
    }

    func measure(_ proposal: ControlSizeLimit, control scroll: Scroll, context: Context)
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
      private var entries: [Entry] = []
      private var deferred: [Entry] = []
      private var rules: [NSRect] = []
      private var naturalWidths: [CGFloat] = []
      private var laidOutWidth: CGFloat?
      private(set) var headerHeight: CGFloat = 0
      private var headerFill = NSColor.clear
      private var border = NSColor.separatorColor

      /// During scrolling only links have controls. Keep a small grid until a reader edits it.
      var canRecycle: Bool {
        guard entries.count <= 200 else { return false }
        return subviews.isEmpty
          || (!deferred.isEmpty && entries.allSatisfy { $0.field?.currentEditor() == nil })
      }

      var naturalWidth: CGFloat {
        MessageTableColumns.totalWidth(for: naturalWidths) + 2 * MessageTextMetrics.large
      }

      override var isFlipped: Bool { true }

      /// The expanded grid scrolls the header sideways with the columns and pins it vertically.
      func installPinnedHeader(_ header: NSView) {
        mountFields()
        addSubview(header)
        for entry in entries.prefix(table?.header.count ?? 0) {
          if let field = entry.field { header.addSubview(field) }
        }
      }

      func show(_ table: MarkdownTable, style: MessageTextStyle, deferFields: Bool = false) {
        // Draw the link labels with the other cells instead of attaching a layer for each one.
        if self.table == nil, deferFields { canDrawSubviewsIntoLayer = true }
        if !deferFields { mountFields() }
        guard self.table != table || self.style != style else { return }
        let restyle = self.style != style
        self.table = table
        self.style = style
        let palette = MessageTextPalette(style)
        let builder = MessageTextBuilder(palette: palette)
        headerFill = style.tableColors.header
        border = style.tableColors.border
        let rows = [table.header] + table.rows
        var widths = Array(
          repeating: MessageTableColumns.minimum, count: rows.map(\.count).max() ?? 0)
        var index = 0
        deferred.removeAll(keepingCapacity: true)
        for (rowIndex, row) in rows.enumerated() {
          for (column, value) in row.enumerated() {
            if index == entries.count { entries.append(Entry()) }
            let entry = entries[index]
            let alignment = column < table.alignments.count ? table.alignments[column] : .leading
            let natural = entry.format(
              value, header: rowIndex == 0, alignment: alignment, builder: builder, restyle: restyle
            )
            if entry.field == nil {
              if deferFields && !value.runs.contains(where: { $0.link != nil }) {
                deferred.append(entry)
              } else {
                entry.mount(in: self)
              }
            }
            widths[column] = max(widths[column], natural)
            index += 1
          }
        }
        naturalWidths = widths
        laidOutWidth = nil
        fit(minimumWidth: enclosingScrollView?.contentView.bounds.width ?? 0)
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
          for column in row.indices {
            rowHeight = max(rowHeight, entries[next + column].height(for: widths[column]))
          }
          for column in row.indices {
            let entry = entries[next]
            let height = entry.measuredHeight
            let origin = rowTop + padding + ((rowHeight - height) / 2).rounded(.down)
            let frame = NSRect(x: columnLeft, y: origin, width: widths[column], height: height)
            entry.frame = frame
            columnLeft += widths[column] + MessageTableColumns.spacing
            next += 1
          }
          rowTop += rowHeight + 2 * padding
          if rowIndex == 0 { headerHeight = rowTop }
          if rowIndex < rows.count - 1 {
            rules.append(NSRect(x: 0, y: rowTop, width: width, height: 1))
            rowTop += 1
          }
        }
        while entries.count > next { entries.removeLast().field?.removeFromSuperview() }
        setFrameSize(NSSize(width: width, height: rowTop))
        needsDisplay = true
      }

      func mountFields() {
        if canDrawSubviewsIntoLayer { canDrawSubviewsIntoLayer = false }
        guard !deferred.isEmpty else { return }
        for entry in deferred { entry.mount(in: self) }
        deferred.removeAll(keepingCapacity: true)
        needsDisplay = true
      }

      override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let entry = deferred.first(where: { $0.frame.contains(point) }) else {
          super.mouseDown(with: event)
          return
        }
        mountFields()
        entry.field?.mouseDown(with: event)
      }

      override func draw(_ dirtyRect: NSRect) {
        headerFill.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: headerHeight).intersection(dirtyRect).fill()
        border.setFill()
        for rule in rules where dirtyRect.intersects(rule) {
          rule.fill()
        }
        for entry in deferred where dirtyRect.intersects(entry.frame) { entry.draw(in: self) }
      }
    }
  }
#endif
