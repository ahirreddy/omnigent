#if os(iOS)
  import SwiftUI
  import UIKit

  /// A bounded, single-line grid with a native text selection view for its active cell.
  struct MobileMarkdownTable: UIViewRepresentable {
    private static let maximumCells = 200
    let table: MarkdownTable
    let columns: [CGFloat]

    init?(_ table: MarkdownTable, environment: EnvironmentValues) {
      let ramp = environment.typeRamp
      guard environment.layoutDirection == .leftToRight,
        environment.lineHeight == .exact(points: ramp.bodyLineHeight)
      else { return nil }
      let count = table.header.count
      guard count > 0, table.rows.count < Self.maximumCells / count else { return nil }
      let rows = [table.header] + table.rows
      var widths = Array(repeating: MessageTableColumns.minimum, count: count)
      for (index, row) in rows.enumerated() {
        guard row.count == count else { return nil }
        let font = UIFont.systemFont(
          ofSize: ramp.body, weight: ramp.weight(index == 0 ? .semibold : .regular))
        for (column, value) in row.enumerated() {
          guard value.runs.allSatisfy({ $0.attributes == AttributeContainer() }) else { return nil }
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
    }

    func makeUIView(context: Context) -> Scroll { Scroll() }

    func updateUIView(_ view: Scroll, context: Context) {
      view.show(
        self, style: MessageTextStyle(environment: context.environment, code: MessageCodeFont()))
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView view: Scroll, context: Context)
      -> CGSize?
    {
      let width =
        proposal.width.flatMap { $0.isFinite ? max(0, $0) : nil } ?? view.naturalWidth
      return CGSize(width: width, height: view.gridHeight)
    }

    final class Scroll: UIScrollView, UIGestureRecognizerDelegate {
      private let header = CALayer()
      private let rules = CAShapeLayer()
      private weak var activeCell: Cell?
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
        let press = UILongPressGestureRecognizer(target: self, action: #selector(selectWord(_:)))
        press.delegate = self
        addGestureRecognizer(press)
        contentInsetAdjustmentBehavior = .never
        showsVerticalScrollIndicator = false
        isDirectionalLockEnabled = true
        isAccessibilityElement = false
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
              String(text.characters), heading: row == 0,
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
        backgroundColor = UIColor(Color(style.tableColors.grid))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        header.backgroundColor = UIColor(Color(style.tableColors.header)).cgColor
        rules.strokeColor = UIColor(Color(style.tableColors.border)).cgColor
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

      fileprivate func selecting(_ cell: Cell) {
        if activeCell !== cell { activeCell?.endSelection() }
        activeCell = cell
      }
    }
  }

  extension MobileMarkdownTable {
    fileprivate final class Cell: UILabel {
      private var selection: MessageTextSelectionView?
      fileprivate weak var scroll: Scroll?

      override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = true
        isAccessibilityElement = true
        accessibilityRespondsToUserInteraction = true
        accessibilityCustomActions = [
          UIAccessibilityCustomAction(name: "Select Text") { [weak self] _ in
            self?.accessibilityActivate() ?? false
          }
        ]
      }

      @available(*, unavailable)
      required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

      override var canBecomeFocused: Bool { true }
      override var canBecomeFirstResponder: Bool { true }

      func show(
        _ value: String, heading: Bool, alignment: MarkdownAlignment, style: MessageTextStyle
      ) {
        text = value
        font = .systemFont(
          ofSize: style.ramp.body, weight: style.ramp.weight(heading ? .semibold : .regular))
        textAlignment = alignment == .center ? .center : alignment == .trailing ? .right : .left
        textColor = .label
        accessibilityLabel = value
        accessibilityTraits = heading ? [.header, .staticText] : .staticText
        if let selection { configure(selection) }
      }

      private var textFrame: CGRect {
        let height = ceil(font.lineHeight)
        return CGRect(
          x: MessageTextMetrics.large, y: (bounds.height - height) / 2,
          width: max(0, bounds.width - MessageTableColumns.spacing), height: height)
      }

      override func drawText(in rect: CGRect) {
        if selection == nil { super.drawText(in: textFrame) }
      }

      override func layoutSubviews() {
        super.layoutSubviews()
        selection?.frame = textFrame
      }

      func selectWord(at point: CGPoint) {
        let field = selectable()
        field.layoutIfNeeded()
        let location = convert(point, to: field)
        guard field.becomeFirstResponder(), field.selectWord(at: location) else { return }
        let menu =
          field.interactions.compactMap { $0 as? UIEditMenuInteraction }
          .first { $0.delegate == nil } ?? UIEditMenuInteraction(delegate: nil)
        if menu.view == nil { field.addInteraction(menu) }
        menu.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: location))
      }

      override func accessibilityActivate() -> Bool {
        let selected = selectText()
        if selected { UIAccessibility.post(notification: .layoutChanged, argument: selection) }
        return selected
      }

      override var keyCommands: [UIKeyCommand] {
        if selection?.isFirstResponder == true {
          let all = UIKeyCommand(
            input: "a", modifierFlags: .command, action: #selector(selectFromKeyboard))
          all.wantsPriorityOverSystemBehavior = true
          return [all]
        }
        return [UIKeyCommand(input: "\r", modifierFlags: [], action: #selector(selectFromKeyboard))]
      }

      override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if presses.contains(where: {
          $0.type == .select || $0.key?.keyCode == .keyboardReturnOrEnter
        }) {
          _ = selectText()
        } else {
          super.pressesEnded(presses, with: event)
        }
      }

      @objc private func selectFromKeyboard() { _ = selectText() }

      private func selectText() -> Bool {
        let field = selectable()
        guard field.becomeFirstResponder() else { return false }
        field.selectAll(nil)
        return true
      }

      private func selectable() -> MessageTextSelectionView {
        if let selection { return selection }
        scroll?.selecting(self)
        let field = MessageTextSelectionView(usingTextLayoutManager: false)
        field.isScrollEnabled = false
        field.isEditable = false
        field.isSelectable = true
        field.isAccessibilityElement = true
        field.backgroundColor = .clear
        field.textContainerInset = .zero
        field.textContainer.lineFragmentPadding = 0
        configure(field)
        field.frame = textFrame
        addSubview(field)
        field.resigned = { [weak self] in self?.endSelection() }
        selection = field
        setNeedsDisplay()
        isAccessibilityElement = false
        accessibilityElements = [field]
        return field
      }

      private func configure(_ field: UITextView) {
        if field.text != text { field.text = text }
        if field.font != font { field.font = font }
        field.textAlignment = textAlignment
        field.textColor = textColor
        field.accessibilityLabel = text
        field.accessibilityTraits = accessibilityTraits
      }

      fileprivate func endSelection() {
        guard let field = selection else { return }
        selection = nil
        field.resigned = nil
        if field.isFirstResponder { field.resignFirstResponder() }
        field.removeFromSuperview()
        setNeedsDisplay()
        accessibilityElements = nil
        isAccessibilityElement = true
      }
    }
  }
#endif
