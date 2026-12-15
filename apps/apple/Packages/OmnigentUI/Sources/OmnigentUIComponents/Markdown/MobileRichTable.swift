#if os(iOS)
  import OmnigentPlatform
  import UIKit

  /// Mixed formatting, multiple links, and long cells need their own wrapping text containers.
  final class MobileRichTable: UIScrollView, NativeMeasuring, UITextViewDelegate {
    private var rows: [[NSAttributedString]] = []
    private var naturalWidths: [CGFloat] = []
    private var context: NativeViewContext
    private var table: MarkdownTable?
    private var style: MessageTextStyle?
    private var colors: MessageTableColors
    private let expanded: Bool
    private let measuringField = MobileRichTable.makeField()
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
      contentInsetAdjustmentBehavior = .never
      showsVerticalScrollIndicator = expanded
      isDirectionalLockEnabled = true
      update(table: table, context: context)
    }

    func update(table: MarkdownTable, context: NativeViewContext) {
      let style = MessageTextStyle(environment: context, code: MessageCodeFont())
      let enabledChanged = self.context.isEnabled != context.isEnabled
      self.context = context
      guard self.table != table || self.style != style || enabledChanged else { return }
      self.table = table
      self.style = style
      colors = style.tableColors
      let builder = MessageTextBuilder(palette: MessageTextPalette(style))
      let rtl = context.isRightToLeft
      let source = [table.header] + table.rows
      var widths = Array(
        repeating: MessageTableColumns.minimum, count: source.map(\.count).max() ?? 0)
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
          widths[column] = max(
            widths[column], min(MessageTableColumns.maximum, ceil(result.size().width)))
          return result
        }
      }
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
          let fields = row.enumerated().map { column, text -> CGRect in
            let cellWidth = widths[column]
            measuringField.attributedText = text
            let cellHeight = ceil(
              measuringField.sizeThatFits(
                CGSize(width: cellWidth, height: .greatestFiniteMagnitude)
              ).height)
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

    override func layoutSubviews() {
      super.layoutSubviews()
      _ = preferredSize(in: .init(width: bounds.width))
      if contentSize != measuredSize { contentSize = measuredSize }
      let viewport = bounds.insetBy(dx: 0, dy: -44)
      for (index, row) in visibleRows
      where index > 0 && !layoutRows[index].frame.intersects(viewport) {
        visibleRows[index] = nil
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
      let texts = rows[index]
      while view.subviews.count > texts.count { view.subviews.last?.removeFromSuperview() }
      while view.subviews.count < texts.count {
        let field = Self.makeField()
        field.delegate = self
        view.addSubview(field)
      }
      for (child, text) in zip(view.subviews, texts) {
        guard let field = child as? UITextView else { continue }
        if field.attributedText != text { field.attributedText = text }
        field.accessibilityTraits = index == 0 ? [.header, .staticText] : .staticText
        field.isUserInteractionEnabled = context.isEnabled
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
