import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

extension MarkdownAlignment {
  func textAlignment(rightToLeft: Bool = false) -> NSTextAlignment {
    switch self {
    case .center: .center
    case .trailing: rightToLeft ? .left : .right
    case .leading: rightToLeft ? .right : .left
    }
  }
}

extension NSAttributedString {
  func alignedParagraph(to alignment: NSTextAlignment) -> NSMutableAttributedString {
    let paragraph = NSMutableParagraphStyle()
    paragraph.alignment = alignment
    paragraph.lineBreakMode = .byWordWrapping
    let result = NSMutableAttributedString(attributedString: self)
    result.addAttribute(
      .paragraphStyle, value: paragraph, range: NSRange(location: 0, length: result.length))
    return result
  }
}

extension MessageTableColumns {
  static func naturalGridWidth(for widths: [CGFloat]) -> CGFloat {
    totalWidth(for: widths) + 2 * MessageTextMetrics.large
  }
}

extension ControlSizeLimit {
  func resolvedWidth(fallback: CGFloat) -> CGFloat {
    width.flatMap { $0.isFinite ? max(0, $0) : nil } ?? fallback
  }
}

#if os(macOS)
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
        if isAttachedToWindow { wasInWindow = true }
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
        let width = ControlSizeLimit(width: proposedWidth).resolvedWidth(
          fallback: cells.naturalWidth)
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

      var naturalWidth: CGFloat { MessageTableColumns.naturalGridWidth(for: naturalWidths) }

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
        let builder = MessageTextBuilder(palette: MessageTextPalette(style))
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
            entry.frame = NSRect(x: columnLeft, y: origin, width: widths[column], height: height)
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
        for rule in rules where dirtyRect.intersects(rule) { rule.fill() }
        for entry in deferred where dirtyRect.intersects(entry.frame) { entry.draw(in: self) }
      }
    }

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

      func draw(in owner: Cells) { text.draw(withFrame: frame, in: owner) }

      func format(
        _ value: AttributedString, header: Bool, alignment column: MarkdownAlignment,
        builder: MessageTextBuilder, restyle: Bool
      ) -> CGFloat {
        let alignment = column.textAlignment()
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
        let displayed: NSAttributedString =
          alignment == .left ? styled : styled.alignedParagraph(to: alignment)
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
    }
  }

  /// The expanded table shares the inline grid's cells, link routing and export actions.
  final class MacExpandedMarkdownTable: NSPanel {
    init(table: MarkdownTable, values: NativeViewContext, owner: NSWindow) {
      let size = owner.contentLayoutRect.size
      super.init(
        contentRect: CGRect(
          x: 0, y: 0, width: min(960, max(320, size.width)),
          height: min(640, max(240, size.height))),
        styleMask: [.titled, .resizable], backing: .buffered, defer: false)
      title = "Expanded table"
      titleVisibility = .hidden
      isReleasedWhenClosed = false
      isRestorable = false
      contentMinSize = CGSize(width: 320, height: 240)
      let style = MessageTextStyle(environment: values, code: MessageCodeFont())
      appearance = NSAppearance(named: style.isDark ? .darkAqua : .aqua)
      backgroundColor = style.tableColors.grid
      let grid = ExpandedScroll(table: table, style: style, values: values)
      let controls = MessageTableControlsView(environment: nil)
      controls.table = table
      controls.showsExpand = false
      let done = closeButton()
      let root = NSView()
      contentView = root
      for item in [grid, controls, done] as [NSView] {
        item.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(item)
      }
      let margin = MessageTextMetrics.large
      let buttonSize = Theme.Control.target
      NSLayoutConstraint.activate([
        done.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -margin),
        done.topAnchor.constraint(equalTo: root.topAnchor, constant: margin),
        done.widthAnchor.constraint(equalToConstant: buttonSize),
        done.heightAnchor.constraint(equalToConstant: buttonSize),
        controls.trailingAnchor.constraint(
          equalTo: done.leadingAnchor, constant: -MessageTextMetrics.extraSmall),
        controls.topAnchor.constraint(equalTo: done.topAnchor),
        controls.widthAnchor.constraint(
          equalToConstant: MarkdownTableControl.download.frame(in: .zero, rightToLeft: false).maxX),
        controls.heightAnchor.constraint(equalTo: done.heightAnchor),
        grid.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: margin),
        grid.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -margin),
        grid.topAnchor.constraint(equalTo: done.bottomAnchor, constant: margin),
        grid.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -margin),
      ])
      initialFirstResponder = done
    }

    private func closeButton() -> NSButton {
      let done = MacPressButton(title: "", target: self, action: #selector(closeTable))
      done.isBordered = false
      done.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: nil)
      done.imagePosition = .imageOnly
      done.contentTintColor = .secondaryLabelColor
      done.setToolTip("Exit fullscreen")
      done.configureAccessibility(id: "markdown.table.done", label: "Exit fullscreen")
      done.keyEquivalent = "\u{1b}"
      done.keyEquivalentModifierMask = []
      return done
    }

    @objc private func closeTable() { sheetParent?.endSheet(self) }
    override func cancelOperation(_ sender: Any?) { closeTable() }

    private final class ExpandedScroll: NSScrollView {
      let cells = MacMarkdownTable.Cells()
      let header = Header()

      init(table: MarkdownTable, style: MessageTextStyle, values: NativeViewContext) {
        super.init(frame: .zero)
        hasHorizontalScroller = true
        hasVerticalScroller = true
        autohidesScrollers = true
        backgroundColor = style.tableColors.grid
        borderType = .lineBorder
        cells.openURL = TranscriptTableTextCell.openURL(in: values)
        cells.show(table.linking(in: values), style: style)
        header.colors = style.tableColors
        cells.installPinnedHeader(header)
        documentView = cells
      }

      @available(*, unavailable)
      required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

      override func layout() {
        super.layout()
        cells.fit(minimumWidth: contentView.bounds.width)
        pinHeader()
      }

      override func reflectScrolledClipView(_ clip: NSClipView) {
        super.reflectScrolledClipView(clip)
        if clip === contentView { pinHeader() }
      }

      private func pinHeader() {
        let rect = NSRect(
          x: 0, y: max(0, contentView.bounds.minY), width: cells.frame.width,
          height: cells.headerHeight + 1)
        if header.frame != rect { header.frame = rect }
      }
    }

    private final class Header: NSView {
      var colors: MessageTableColors?
      override var isFlipped: Bool { true }

      override func draw(_ dirtyRect: NSRect) {
        guard let colors else { return }
        colors.grid.setFill()
        dirtyRect.fill()
        colors.header.setFill()
        dirtyRect.fill()
        colors.border.setFill()
        let border = NSRect(x: 0, y: bounds.maxY - 1, width: bounds.width, height: 1)
        border.intersection(dirtyRect).fill()
      }
    }
  }
#else
  private func configureSelectableTableTextView(_ field: UITextView) {
    field.isScrollEnabled = false
    field.isEditable = false
    field.isSelectable = true
    field.backgroundColor = .clear
    field.textContainerInset = .zero
    field.textContainer.lineFragmentPadding = 0
  }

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
      CGSize(width: proposal.resolvedWidth(fallback: view.naturalWidth), height: view.gridHeight)
    }

    /// Both grids use a single gesture recognizer and only focus one selection editor at a time.
    class SelectionScroll: UIScrollView, UIGestureRecognizerDelegate {
      private weak var activeCell: Cell?
      private var linkTap: UITapGestureRecognizer?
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

      final func updateLinkGesture(enabled: Bool) {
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
      private var table: MarkdownTable?
      private var style: MessageTextStyle?
      private var columns: [CGFloat] = []
      private var stride: CGFloat = 0
      private var laidOutWidth: CGFloat?
      private var cells: [Cell] = []
      fileprivate var naturalWidth: CGFloat { MessageTableColumns.naturalGridWidth(for: columns) }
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
        while cells.count > needed { cells.removeLast().removeFromSuperview() }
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
              text, heading: row == 0, alignment: alignment, style: style)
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
    }

    final class Cell: UILabel {
      private var selection: MessageTextSelectionView?
      private var link: URL?
      private var richText: NSAttributedString?
      weak var scroll: SelectionScroll?

      override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = true
        isAccessibilityElement = true
        accessibilityRespondsToUserInteraction = true
        accessibilityCustomActions = [
          UIAccessibilityCustomAction(name: "Select Text") { [weak self] _ in
            self?.selectForAccessibility() ?? false
          }
        ]
      }

      @available(*, unavailable)
      required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

      override var canBecomeFocused: Bool { true }
      override var canBecomeFirstResponder: Bool { true }

      func show(
        _ value: AttributedString, heading: Bool, alignment: MarkdownAlignment,
        style: MessageTextStyle
      ) {
        let wasLinked = link != nil
        link = value.link
        let title = String(value.characters)
        font = .systemFont(
          ofSize: style.ramp.body, weight: style.ramp.weight(heading ? .semibold : .regular))
        textAlignment = alignment.textAlignment()
        if link != nil {
          textColor = style.link
          attributedText = NSAttributedString(
            string: title,
            attributes: [
              .font: font as UIFont, .foregroundColor: textColor as UIColor,
              .underlineStyle: (value.underlineStyle == nil ? 0 : NSUnderlineStyle.single.rawValue),
            ])
        } else {
          if wasLinked { attributedText = nil }
          text = title
          textColor = .label
        }
        accessibilityLabel = title
        accessibilityTraits = link == nil ? .staticText : .link
        if heading { accessibilityTraits.insert(.header) }
        if let selection { configure(selection, replacingLink: wasLinked) }
      }

      func showRichText(_ text: NSAttributedString, link: URL?, heading: Bool) {
        self.link = link
        numberOfLines = 0
        if richText != text {
          richText = text
          attributedText = text
        }
        accessibilityLabel = text.string
        accessibilityTraits = link == nil ? .staticText : .link
        if heading { accessibilityTraits.insert(.header) }
        if let selection { configure(selection) }
      }

      private var textFrame: CGRect {
        if richText != nil { return bounds }
        let height = ceil(font.lineHeight)
        return CGRect(
          x: MessageTextMetrics.large, y: (bounds.height - height) / 2,
          width: max(0, bounds.width - MessageTableColumns.spacing), height: height)
      }

      func containsLink(at point: CGPoint) -> Bool {
        link != nil && textRect(forBounds: textFrame, limitedToNumberOfLines: 1).contains(point)
      }

      func openLink() -> Bool {
        guard let link, let action = scroll?.openURL else { return false }
        action(link)
        return true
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

      override func accessibilityActivate() -> Bool { openLink() || selectForAccessibility() }

      private func selectForAccessibility() -> Bool {
        let selected = selectText()
        if selected {
          unsafe UIAccessibility.post(notification: .layoutChanged, argument: selection)
        }
        return selected
      }

      override var keyCommands: [UIKeyCommand] {
        if selection?.isFirstResponder == true {
          let all = UIKeyCommand(
            input: "a", modifierFlags: .command, action: #selector(selectFromKeyboard))
          all.wantsPriorityOverSystemBehavior = true
          return [all]
        }
        return [
          UIKeyCommand(input: "\r", modifierFlags: [], action: #selector(activateFromKeyboard))
        ]
      }

      override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if presses.contains(where: {
          $0.type == .select || $0.key?.keyCode == .keyboardReturnOrEnter
        }) {
          activateFromKeyboard()
        } else {
          super.pressesEnded(presses, with: event)
        }
      }

      @objc private func activateFromKeyboard() { if !openLink() { _ = selectText() } }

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
        configureSelectableTableTextView(field)
        field.isAccessibilityElement = true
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

      private func configure(_ field: UITextView, replacingLink: Bool = false) {
        if richText != nil || link != nil || replacingLink {
          let displayed = richText ?? attributedText ?? NSAttributedString(string: text ?? "")
          if field.attributedText != displayed {
            let range = field.selectedRange
            field.attributedText = displayed
            if NSMaxRange(range) <= displayed.length { field.selectedRange = range }
          }
        } else if field.text != text {
          field.text = text
        }
        if richText == nil {
          if field.font != font { field.font = font }
          field.textAlignment = textAlignment
          field.textColor = textColor
        }
        field.accessibilityLabel = text
        field.accessibilityTraits = accessibilityTraits.subtracting(.link).union(.staticText)
      }

      func endSelection() {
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
          let cell = Value(text.alignedParagraph(to: alignment.textAlignment(rightToLeft: rtl)))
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
      configureSelectableTableTextView(field)
      field.linkTextAttributes = [:]
      return field
    }

    func preferredSize(in limit: ControlSizeLimit) -> CGSize {
      let margin = MessageTextMetrics.large
      let natural = MessageTableColumns.naturalGridWidth(for: naturalWidths)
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
