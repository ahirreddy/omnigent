#if os(iOS)
  import OmnigentPlatform
  import UIKit

  /// A bounded, single-line grid with a native text selection view for its active cell.
  struct MobileMarkdownTable: NativeControlConfiguration {
    private static let maximumCells = 200
    let table: MarkdownTable
    let columns: [CGFloat]
    let hasLinks: Bool

    init?(_ table: MarkdownTable, environment: NativeViewContext) {
      let ramp = environment.typeRamp
      guard environment.layoutDirection == .leftToRight else { return nil }
      let count = table.header.count
      guard count > 0, table.rows.count < Self.maximumCells / count else { return nil }
      let rows = [table.header] + table.rows
      var containsLinks = false
      var widths = Array(repeating: MessageTableColumns.minimum, count: count)
      for (index, row) in rows.enumerated() {
        guard row.count == count else { return nil }
        let font = UIFont.systemFont(
          ofSize: ramp.body, weight: ramp.weight(index == 0 ? .semibold : .regular))
        for (column, value) in row.enumerated() {
          guard Self.supports(value) else { return nil }
          containsLinks = containsLinks || value.link != nil
          let text = String(value.characters)
          guard !text.contains(where: \.isNewline) else { return nil }
          let scale = max(1, environment.displayScale)
          let natural = ceil(text.size(withAttributes: [.font: font]).width * scale) / scale
          guard natural <= MessageTableColumns.maximum else { return nil }
          widths[column] = max(widths[column], natural)
        }
      }
      guard MessageTableColumns.totalWidth(for: widths) > MessageTableColumns.widest else {
        return nil
      }
      self.table = table
      columns = widths
      hasLinks = containsLinks
    }

    /// Mixed links and other rich spans keep their independent actions in the Markdown grid.
    private static func supports(_ value: AttributedString) -> Bool {
      var supported = AttributeContainer()
      if let url = value.link {
        guard MarkdownParser.safeURL(url.absoluteString) != nil else { return false }
        supported.link = url
        if let underline = value.underlineStyle {
          guard underline == .single else { return false }
          supported.underlineStyle = underline
        }
      }
      return value.runs.allSatisfy { $0.attributes == supported }
    }

    typealias Coordinator = Void
    typealias Control = Scroll
    func makeControl(context: Context) -> Scroll { Scroll() }

    func refresh(_ view: Scroll, context: Context) {
      view.openURL = context.environment.openURL
      view.show(
        self, style: MessageTextStyle(environment: context.environment, code: MessageCodeFont()))
    }

    func measure(_ proposal: ControlSizeLimit, control view: Scroll, context: Context)
      -> CGSize?
    {
      let width =
        proposal.width.flatMap { $0.isFinite ? max(0, $0) : nil } ?? view.naturalWidth
      return CGSize(width: width, height: view.gridHeight)
    }

    /// Both grids use a single gesture recognizer and only focus one selection editor at a time.
    class SelectionScroll: UIScrollView, UIGestureRecognizerDelegate {
      private weak var activeCell: Cell?
      final var openURL: (@MainActor (URL) -> Void)?

      override init(frame: CGRect) {
        super.init(frame: frame)
        let press = UILongPressGestureRecognizer(target: self, action: #selector(selectWord(_:)))
        press.delegate = self
        addGestureRecognizer(press)
        contentInsetAdjustmentBehavior = .never
        showsVerticalScrollIndicator = false
        isDirectionalLockEnabled = true
        isAccessibilityElement = false
      }

      @available(*, unavailable)
      required init?(coder: NSCoder) { nil }

      override func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        guard gesture is UILongPressGestureRecognizer else {
          return super.gestureRecognizerShouldBegin(gesture)
        }
        return hitTest(gesture.location(in: self), with: nil) is Cell
      }

      func gestureRecognizer(
        _ gesture: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer
      ) -> Bool {
        guard gesture is UILongPressGestureRecognizer, !(other is UIPanGestureRecognizer),
          let ancestor = other.view, ancestor !== self, isDescendant(of: ancestor)
        else { return false }
        return ancestor.interactions.contains { $0 is UIContextMenuInteraction }
      }

      @objc private func selectWord(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began,
          let cell = hitTest(gesture.location(in: self), with: nil) as? Cell
        else { return }
        cell.selectWord(at: gesture.location(in: cell))
      }

      func selecting(_ cell: Cell) {
        if activeCell !== cell { activeCell?.endSelection() }
        activeCell = cell
      }
    }

    final class Scroll: SelectionScroll {
      private let header = CALayer()
      private let rules = CAShapeLayer()
      private var linkTap: UITapGestureRecognizer?
      private var table: MarkdownTable?
      private var style: MessageTextStyle?
      private var columns: [CGFloat] = []
      private var stride: CGFloat = 0
      private var laidOutWidth: CGFloat?
      private var cells: [Cell] = []
      fileprivate var naturalWidth: CGFloat {
        MessageTableColumns.totalWidth(for: columns) + 2 * MessageTextMetrics.large
      }
      fileprivate var gridHeight: CGFloat {
        max(0, CGFloat((table?.rows.count ?? -1) + 1) * stride - 1)
      }

      init() {
        super.init(frame: .zero)
        layer.insertSublayer(header, at: 0)
        layer.insertSublayer(rules, above: header)
        rules.fillColor = nil
        rules.lineWidth = 1
      }

      @available(*, unavailable)
      required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

      fileprivate func show(_ value: MobileMarkdownTable, style: MessageTextStyle) {
        let previous = table
        let styleChanged = self.style != style
        guard previous != value.table || styleChanged else { return }
        updateLinkGesture(enabled: value.hasLinks)
        self.style = style
        table = value.table
        let rows = [value.table.header] + value.table.rows
        let oldRows = previous.map { [$0.header] + $0.rows } ?? []
        let count = value.columns.count
        let needed = rows.count * count
        if previous?.header.count != count {
          for cell in cells { cell.removeFromSuperview() }
          cells.removeAll()
        }
        while cells.count > needed {
          cells.removeLast().removeFromSuperview()
        }
        while cells.count < needed {
          let cell = Cell()
          cell.scroll = self
          addSubview(cell)
          cells.append(cell)
        }
        let alignmentsChanged = previous?.alignments != value.table.alignments
        for (row, contents) in rows.enumerated() {
          if !styleChanged, !alignmentsChanged, row < oldRows.count, contents == oldRows[row] {
            continue
          }
          for (column, text) in contents.enumerated() {
            let alignment =
              column < value.table.alignments.count ? value.table.alignments[column] : .leading
            cells[row * count + column].show(
              text, heading: row == 0,
              alignment: alignment, style: style)
          }
        }
        let line = ceil(style.ramp.bodyLineHeight * max(1, style.scale)) / max(1, style.scale)
        let nextStride = line + 2 * MarkdownTableView.rowPadding + 1
        if columns != value.columns || rows.count != oldRows.count || stride != nextStride {
          columns = value.columns
          stride = nextStride
          laidOutWidth = nil
          setNeedsLayout()
        }
        if styleChanged { applyColors(style) }
      }

      private func applyColors(_ style: MessageTextStyle) {
        backgroundColor = style.tableColors.grid
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        header.backgroundColor = style.tableColors.header.cgColor
        rules.strokeColor = style.tableColors.border.cgColor
        CATransaction.commit()
      }

      override func layoutSubviews() {
        super.layoutSubviews()
        let width = max(naturalWidth, bounds.width)
        guard laidOutWidth != width, !columns.isEmpty, let table else { return }
        laidOutWidth = width
        let height = gridHeight
        let fitted = MessageTableColumns.fittedWidths(
          columns, filling: width - 2 * MessageTextMetrics.large)
        let lines = CGMutablePath()
        let offset = contentOffset
        contentSize = CGSize(width: width, height: height)
        var rowOrigin: CGFloat = 0
        for row in 0...table.rows.count {
          let last = row == table.rows.count
          var columnOrigin: CGFloat = 0
          for (column, textWidth) in fitted.enumerated() {
            let total = textWidth + MessageTableColumns.spacing
            cells[row * columns.count + column].frame = CGRect(
              x: columnOrigin, y: rowOrigin, width: total, height: stride - 1)
            columnOrigin += total
          }
          rowOrigin += stride
          if !last {
            lines.move(to: CGPoint(x: 0, y: rowOrigin - 0.5))
            lines.addLine(to: CGPoint(x: width, y: rowOrigin - 0.5))
          }
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        header.frame = CGRect(x: 0, y: 0, width: width, height: stride - 1)
        rules.frame = CGRect(x: 0, y: 0, width: width, height: height)
        rules.path = lines
        CATransaction.commit()
        let clamped = min(max(0, offset.x), max(0, width - bounds.width))
        if contentOffset.x != clamped { contentOffset.x = clamped }
      }

      private func updateLinkGesture(enabled: Bool) {
        if enabled && linkTap == nil {
          let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
          tap.delegate = self
          addGestureRecognizer(tap)
          linkTap = tap
        } else if !enabled, let linkTap {
          removeGestureRecognizer(linkTap)
          self.linkTap = nil
        }
      }

      private func linkCell(at point: CGPoint) -> Cell? {
        guard let cell = hitTest(point, with: nil) as? Cell,
          cell.containsLink(at: convert(point, to: cell))
        else { return nil }
        return cell
      }

      @discardableResult
      func openLink(at point: CGPoint) -> Bool { linkCell(at: point)?.openLink() ?? false }

      @objc private func tapped(_ gesture: UITapGestureRecognizer) {
        openLink(at: gesture.location(in: self))
      }

      override func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        if gesture === linkTap { return linkCell(at: gesture.location(in: self)) != nil }
        return super.gestureRecognizerShouldBegin(gesture)
      }
    }
  }

#endif
