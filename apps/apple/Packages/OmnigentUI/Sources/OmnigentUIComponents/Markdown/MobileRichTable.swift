#if os(iOS)
  import OmnigentPlatform
  import UIKit

  /// Rich cells share the grid's selection handling. Embedded links retain native text actions.
  final class MobileRichTable: MobileMarkdownTable.SelectionScroll, NativeMeasuring,
    UITextViewDelegate
  {
    private struct Value {
      let text: NSAttributedString
      let naturalSize: CGSize
      let wholeLink: URL?
      let needsTextView: Bool

      init(_ text: NSMutableAttributedString) {
        self.text = text
        naturalSize = text.size()
        let links = MessageTextDocument.links(in: text)
        if links.count == 1, links[0].range.length == text.length,
          naturalSize.width <= MessageTableColumns.maximum,
          !text.string.contains(where: \.isNewline)
        {
          // The cell routes the tap. Keep the selection editor free of system link actions.
          text.removeAttribute(.link, range: links[0].range)
          wholeLink = links[0].url
          needsTextView = false
        } else {
          wholeLink = nil
          needsTextView = !links.isEmpty
        }
      }
    }

    private var rows: [[Value]] = []
    private var naturalWidths: [CGFloat] = []
    private var context: NativeViewContext
    private var table: MarkdownTable?
    private var style: MessageTextStyle?
    private var colors: MessageTableColors
    private let expanded: Bool
    private lazy var measuringField = MobileRichTable.makeField()
    private var measuredWidth: CGFloat?
    private var layoutRows: [Row] = []
    private var measuredSize = CGSize.zero
    private var visibleRows: [Int: UIView] = [:]
    private var recycled: [UIView] = []

    private struct Row {
      var frame: CGRect
      var fields: [CGRect]
    }

    init(table: MarkdownTable, context: NativeViewContext, expanded: Bool) {
      self.context = context
      self.expanded = expanded
      colors = MessageTableColors(environment: context)
      super.init(frame: .zero)
      showsVerticalScrollIndicator = expanded
      update(table: table, context: context)
    }

    func update(table: MarkdownTable, context: NativeViewContext) {
      let style = MessageTextStyle(environment: context, code: MessageCodeFont())
      let enabledChanged = self.context.isEnabled != context.isEnabled
      self.context = context
      openURL = context.openURL
      guard self.table != table || self.style != style || enabledChanged else { return }
      self.table = table
      self.style = style
      colors = style.tableColors
      let builder = MessageTextBuilder(palette: MessageTextPalette(style))
      let rtl = context.isRightToLeft
      let source = [table.header] + table.rows
      var widths = Array(
        repeating: MessageTableColumns.minimum, count: source.map(\.count).max() ?? 0)
      var hasWholeLinks = false
      rows = source.enumerated().map { index, row in
        row.enumerated().map { column, value in
          let text = builder.inline(
            value, size: style.ramp.body, weight: index == 0 ? .semibold : .regular,
            color: builder.palette.text)
          let alignment = column < table.alignments.count ? table.alignments[column] : .leading
          let paragraph = NSMutableParagraphStyle()
          paragraph.alignment =
            alignment == .center ? .center : (alignment == .trailing) != rtl ? .right : .left
          paragraph.lineBreakMode = .byWordWrapping
          let result = NSMutableAttributedString(attributedString: text)
          result.addAttribute(
            .paragraphStyle, value: paragraph, range: NSRange(location: 0, length: result.length))
          let cell = Value(result)
          widths[column] = max(
            widths[column], min(MessageTableColumns.maximum, ceil(cell.naturalSize.width)))
          if cell.wholeLink != nil { hasWholeLinks = true }
          return cell
        }
      }
      updateLinkGesture(enabled: hasWholeLinks)
      naturalWidths = widths
      backgroundColor = colors.grid
      measuredWidth = nil
      for (index, row) in visibleRows {
        if rows.indices.contains(index) {
          configure(row, at: index)
        } else {
          row.removeFromSuperview()
          visibleRows[index] = nil
          recycled.append(row)
        }
      }
      setNeedsLayout()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    private static func makeField() -> UITextView {
      let field = UITextView()
      field.textContainerInset = .zero
      field.textContainer.lineFragmentPadding = 0
      field.isScrollEnabled = false
      field.isEditable = false
      field.isSelectable = true
      field.backgroundColor = .clear
      field.linkTextAttributes = [:]
      return field
    }

    func preferredSize(in limit: ControlSizeLimit) -> CGSize {
      let margin = MessageTextMetrics.large
      let natural = MessageTableColumns.totalWidth(for: naturalWidths) + 2 * margin
      let width = max(natural, limit.width ?? 0)
      if measuredWidth != width {
        measuredWidth = width
        let widths = MessageTableColumns.fittedWidths(naturalWidths, filling: width - 2 * margin)
        var top: CGFloat = 0
        let padding = MarkdownTableView.rowPadding
        layoutRows = rows.map { row in
          var offset = margin
          var height = ceil(context.typeRamp.bodyLineHeight)
          let fields = row.enumerated().map { column, value -> CGRect in
            let cellWidth = widths[column]
            let cellHeight = fieldHeight(value, width: cellWidth)
            height = max(height, cellHeight)
            defer { offset += cellWidth + MessageTableColumns.spacing }
            return CGRect(
              x: context.isRightToLeft ? width - offset - cellWidth : offset, y: padding,
              width: cellWidth, height: cellHeight)
          }
          let frame = CGRect(x: 0, y: top, width: width, height: height + 2 * padding)
          top = frame.maxY + 1
          return Row(frame: frame, fields: fields)
        }
        measuredSize = CGSize(width: width, height: max(0, top - 1))
      }
      return CGSize(width: limit.width ?? width, height: measuredSize.height)
    }

    private func fieldHeight(_ value: Value, width: CGFloat) -> CGFloat {
      if !value.needsTextView, value.naturalSize.width <= width {
        return ceil(value.naturalSize.height)
      }
      measuringField.attributedText = value.text
      return ceil(
        measuringField.sizeThatFits(
          CGSize(width: width, height: .greatestFiniteMagnitude)
        ).height)
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      _ = preferredSize(in: .init(width: bounds.width))
      if contentSize != measuredSize { contentSize = measuredSize }
      let viewport = bounds.insetBy(dx: 0, dy: -44)
      for (index, row) in visibleRows
      where index > 0 && !layoutRows[index].frame.intersects(viewport) {
        visibleRows[index] = nil
        for case let cell as MobileMarkdownTable.Cell in row.subviews { cell.endSelection() }
        row.removeFromSuperview()
        recycled.append(row)
      }
      for (index, layout) in layoutRows.enumerated() {
        if index > 0 && !layout.frame.intersects(viewport) { continue }
        let view = visibleRows[index] ?? mount(index)
        var rect = layout.frame
        if index == 0 && expanded { rect.origin.y = max(0, bounds.minY) }
        view.place(in: rect)
        for (child, field) in zip(view.subviews, layout.fields) { child.place(in: field) }
      }
      if let header = visibleRows[0] { bringSubviewToFront(header) }
    }

    private func mount(_ index: Int) -> UIView {
      let view = recycled.popLast() ?? UIView()
      configure(view, at: index)
      visibleRows[index] = view
      addSubview(view)
      return view
    }

    private func configure(_ view: UIView, at index: Int) {
      let values = rows[index]
      let previous = view.subviews
      for child in previous.dropFirst(values.count) { child.removeFromSuperview() }
      for (column, value) in values.enumerated() {
        let old = previous.indices.contains(column) ? previous[column] : nil
        let child: UIView
        if value.needsTextView {
          let field = old as? UITextView ?? Self.makeField()
          field.delegate = self
          if field.attributedText != value.text { field.attributedText = value.text }
          field.accessibilityTraits = index == 0 ? [.header, .staticText] : .staticText
          child = field
        } else {
          let cell = old as? MobileMarkdownTable.Cell ?? MobileMarkdownTable.Cell()
          cell.scroll = self
          cell.showRichText(value.text, link: value.wholeLink, heading: index == 0)
          child = cell
        }
        child.isUserInteractionEnabled = context.isEnabled
        if child !== old {
          old?.removeFromSuperview()
          view.insertSubview(child, at: column)
        }
      }
      view.backgroundColor = index == 0 ? colors.header : colors.grid
    }

    func textView(
      _ textView: UITextView, primaryActionFor textItem: UITextItem, defaultAction: UIAction
    ) -> UIAction? {
      guard case .link(let url) = textItem.content else { return defaultAction }
      return UIAction { [weak self] _ in self?.context.openURL(url) }
    }
  }

  final class ExpandedTableController: UIViewController {
    private let table: MarkdownTable
    private let context: NativeViewContext

    init(table: MarkdownTable, context: NativeViewContext) {
      self.table = table
      self.context = context
      super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func loadView() {
      let root = UIView()
      let grid = MobileRichTable(
        table: table.linking(in: context), context: context, expanded: true)
      root.backgroundColor = grid.backgroundColor
      root.addSubview(grid)
      grid.translatesAutoresizingMaskIntoConstraints = false
      let safe = root.safeAreaLayoutGuide
      NSLayoutConstraint.activate([
        grid.topAnchor.constraint(equalTo: safe.topAnchor),
        grid.bottomAnchor.constraint(equalTo: safe.bottomAnchor),
        grid.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
        grid.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
      ])
      let actions = MarkdownTableControls(table: table, isExpanded: .constant(true))
      let toolbar = actions.makeView(in: context)
      toolbar.frame.size = actions.size
      navigationItem.title = "Expanded table"
      navigationItem.leftBarButtonItem = UIBarButtonItem(customView: toolbar)
      let done = UIBarButtonItem(
        systemItem: .done,
        primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
      done.accessibilityIdentifier = "markdown.table.done"
      navigationItem.rightBarButtonItem = done
      view = root
    }
  }
#endif
