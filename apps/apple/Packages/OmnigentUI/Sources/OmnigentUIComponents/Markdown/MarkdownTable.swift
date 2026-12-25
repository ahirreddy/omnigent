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
    self == .center ? .center : (self == .trailing) != rightToLeft ? .right : .left
  }
}
extension MarkdownTable {
  var allRows: [[AStr]] { [header] + rows }
  func alignment(at col: Int) -> MDAlign { col < alignments.count ? alignments[col] : .leading }
  static func initialWidths(for rows: [[AStr]]) -> [CGFloat] {
    Array(repeating: MTCols.minimum, count: rows.map(\.count).max() ?? 0)
  }
}
extension NSAttributedString {
  func alignedParagraph(to align: NSTextAlignment) -> MutAttrStr {
    let (para, res) = (MutPara(), MutAttrStr(attributedString: self))
    (para.alignment, para.lineBreakMode) = (align, .byWordWrapping)
    res.addAttribute(.paragraphStyle, value: para, range: res.fullRange)
    return res
  }
}
extension MessageTableColumns {
  static func naturalGridWidth(for wid: [CGFloat]) -> CGFloat {
    totalWidth(for: wid) + 2 * MTMetrics.large
  }
  static func gridWidths(_ wid: [CGFloat], total: CGFloat) -> [CGFloat] {
    fittedWidths(wid, filling: total - 2 * MTMetrics.large)
  }
}
extension ControlSizeLimit {
  func resolvedWidth(fallback: CGFloat) -> CGFloat {
    width.flatMap { $0.isFinite ? max(0, $0) : nil } ?? fallback
  }
}
#if os(macOS)
  struct MacMarkdownTable: NativeControlConfiguration {
    let table: MDTable
    var measurement: Measurement?
    final class Measurement { fileprivate var cells: Cells? }
    static func supports(_ table: MDTable) -> Bool {
      table.allRows.joined().allSatisfy {
        $0.runs.allSatisfy {
          ($0.link == nil || MarkdownParser.safeURL($0.link?.absoluteString) != nil)
            && $0[WorkspacePathAttribute.self] == nil && $0[MathSpanAttribute.self] == nil
        }
      }
    }
    typealias Coordinator = Void
    typealias Control = Scroll
    func makeControl(context: Context) -> Scroll { Scroll(measurement: measurement) }
    static func releaseControl(_ scroll: Scroll, coordinator: ()) { scroll.releaseMeasuredCells() }
    func refresh(_ scroll: Scroll, context: Context) {
      let (env, cells) = (context.environment, scroll.cells)
      (cells.openURL, scroll.measurement) = (TranscriptTableTextCell.openURL(in: env), measurement)
      cells.show(table, style: MTStyle(environment: env, code: MessageCodeFont()))
    }
    func measure(_ limit: CtrlLimit, control scroll: Scroll, context: Context) -> CGSize? {
      scroll.size(fitting: limit.width)
    }
    final class Scroll: InnerScrollView {
      let cells: Cells
      fileprivate weak var measurement: Measurement?
      private var wasInWindow = false
      var scrollerStyleChanged: (() -> Void)?
      override var scrollerStyle: NSScroller.Style {
        didSet { if oldValue != scrollerStyle { scrollerStyleChanged?() } }
      }
      init(measurement: Measurement?) {
        (self.measurement, cells) = (measurement, measurement?.cells ?? Cells())
        measurement?.cells = nil
        super.init(frame: .zero)
        (drawsBackground, hasHorizontalScroller, autohidesScrollers) = (false, true, true)
        documentView = cells
      }
      @available(*, unavailable) required init?(coder: NSCoder) { nil }
      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if isAttachedToWindow { wasInWindow = true }
      }
      fileprivate func releaseMeasuredCells() {
        guard !wasInWindow, let measurement, documentView === cells else { return }
        (documentView, measurement.cells) = (nil, cells)
      }
      override func layout() {
        super.layout()
        cells.fit(minimumWidth: contentView.bounds.width)
      }
      func size(fitting proposedWidth: CGFloat?) -> CGSize {
        let wid = CtrlLimit(width: proposedWidth).resolvedWidth(fallback: cells.naturalWidth)
        cells.fit(minimumWidth: wid)
        let bar = legacyHorizontalBarHeight(overflows: cells.frame.width > wid + 0.5)
        return cgSize(wid, cells.frame.height + bar)
      }
    }
    final class Cells: NSView, MacMarkdownLinkOwner {
      var openURL: ((URL) -> Void)?
      private var (table, style, laidOutWidth) = (nil as MDTable?, nil as MTStyle?, nil as CGFloat?)
      private var (entries, deferred) = ([] as [Entry], [] as [Entry])
      private var (rules, naturalWidths) = ([] as [NSRect], [] as [CGFloat])
      private(set) var headerHeight: CGFloat = 0
      private var (headerFill, border) = (NSColor.clear, NSColor.separatorColor)
      var canRecycle: Bool {
        entries.count <= 200
          && (subviews.isEmpty
            || (!deferred.isEmpty && entries.allSatisfy { $0.field?.currentEditor() == nil }))
      }
      var naturalWidth: CGFloat { MTCols.naturalGridWidth(for: naturalWidths) }
      override var isFlipped: Bool { true }
      func installPinnedHeader(_ header: NSView) {
        mountFields()
        addSubview(header)
        header.addSubviews(entries.prefix(table?.header.count ?? 0).compactMap(\.field))
      }
      func show(_ table: MDTable, style: MTStyle, deferFields: Bool = false) {
        if self.table == nil, deferFields { canDrawSubviewsIntoLayer = true }
        if !deferFields { mountFields() }
        guard self.table != table || self.style != style else { return }
        let restyle = self.style != style
        (self.table, self.style) = (table, style)
        (headerFill, border) = (style.tableColors.header, style.tableColors.border)
        let (builder, rows) = (MessageTextBuilder(palette: MTPalette(style)), table.allRows)
        var (widths, idx) = (MDTable.initialWidths(for: rows), 0)
        deferred.removeAll(keepingCapacity: true)
        for (rowIdx, row) in rows.enumerated() {
          for (col, val) in row.enumerated() {
            if idx == entries.count { entries.append(Entry()) }
            let entry = entries[idx]
            let nat = entry.format(val, rowIdx == 0, table.alignment(at: col), builder, restyle)
            if entry.field == nil {
              if deferFields, !val.runs.contains(where: { $0.link != nil }) {
                deferred.append(entry)
              } else {
                entry.mount(in: self)
              }
            }
            (widths[col], idx) = (max(widths[col], nat), idx + 1)
          }
        }
        (naturalWidths, laidOutWidth) = (widths, nil)
        fit(minimumWidth: enclosingScrollView?.contentView.bounds.width ?? 0)
      }
      func fit(minimumWidth: CGFloat) {
        let wid = max(naturalWidth, minimumWidth)
        guard laidOutWidth != wid, let table, let style else { return }
        laidOutWidth = wid
        let (widths, rows) = (MTCols.gridWidths(naturalWidths, total: wid), table.allRows)
        let (pad, lineH) = (MTMetrics.tableRowPadding, style.ramp.bodyLineHeight.rounded(.up))
        var (idx, rowTop) = (0, CGFloat(0))
        rules.removeAll(keepingCapacity: true)
        for (rowIdx, row) in rows.enumerated() {
          var colLeft = MTMetrics.large
          let rowH = row.indices.reduce(lineH) {
            max($0, entries[idx + $1].height(for: widths[$1]))
          }
          for col in row.indices {
            let (entry, colW) = (entries[idx], widths[col])
            let posY = rowTop + pad + ((rowH - entry.measuredHeight) / 2).rounded(.down)
            entry.frame = cgRect(colLeft, posY, colW, entry.measuredHeight)
            (colLeft, idx) = (colLeft + colW + MTCols.spacing, idx + 1)
          }
          rowTop += rowH + 2 * pad
          if rowIdx == 0 { headerHeight = rowTop }
          if rowIdx + 1 < rows.count {
            rules.append(cgRect(0, rowTop, wid, 1))
            rowTop += 1
          }
        }
        while entries.count > idx { entries.removeLast().field?.removeFromSuperview() }
        setFrameSize(cgSize(wid, rowTop))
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
        let pos = convert(event.locationInWindow, from: nil)
        guard let entry = deferred.first(where: { $0.frame.contains(pos) }) else {
          super.mouseDown(with: event)
          return
        }
        mountFields()
        entry.field?.mouseDown(with: event)
      }
      override func draw(_ dirtyRect: NSRect) {
        headerFill.setFill()
        cgRect(0, 0, bounds.width, headerHeight).intersection(dirtyRect).fill()
        border.setFill()
        for rule in rules where dirtyRect.intersects(rule) { rule.fill() }
        for entry in deferred where dirtyRect.intersects(entry.frame) { entry.draw(in: self) }
      }
    }
    final class Field: MacMarkdownLinkField {
      // Match cell drawing while scrolling; layer updates brighten translucent text.
      override var wantsUpdateLayer: Bool { false }
    }
    final class Entry {
      private static let prototype = Field(wrappingLabelWithString: "").tabWith {
        ($0.isSelectable, $0.allowsEditingTextAttributes) = (true, true)
      }
      private let text: NSTextFieldCell
      private(set) var field: Field?
      var frame = NSRect.zero { didSet { if frame != oldValue { field?.frame = frame } } }
      private var (source, measuredWidth) = (nil as AStr?, nil as CGFloat?)
      private var naturalWidth: CGFloat = 0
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
        (label.cell, label.linkOwner, field) = (text, owner, label)
        owner.addSubview(label)
      }
      func draw(in owner: Cells) { text.draw(withFrame: frame, in: owner) }
      func format(
        _ val: AStr, _ header: Bool, _ col: MDAlign, _ builder: MessageTextBuilder, _ restyle: Bool
      ) -> CGFloat {
        let align = col.textAlignment()
        if !restyle, source == val, text.usesSingleLineMode == header, text.alignment == align {
          return naturalWidth
        }
        (source, text.usesSingleLineMode, text.alignment) = (val, header, align)
        text.lineBreakMode = header ? .byClipping : .byWordWrapping
        let styled = builder.inline(
          val, size: builder.ramp.body, weight: header ? .semibold : .regular,
          color: builder.palette.text)
        let shown: AttrStr = align == .left ? styled : styled.alignedParagraph(to: align)
        if text.attributedStringValue != shown {
          text.attributedStringValue = shown
          field?.needsDisplay = true
        }
        let measured = text.cellSize.width.rounded(.up)
        (naturalWidth, measuredWidth) = (header ? measured : min(MTCols.maximum, measured), nil)
        return naturalWidth
      }
      func height(for wid: CGFloat) -> CGFloat {
        if measuredWidth != wid {
          let hgt = text.cellSize(forBounds: cgRect(0, 0, wid, cgMax)).height.rounded(.up)
          (measuredHeight, measuredWidth) = (hgt, wid)
        }
        return measuredHeight
      }
    }
  }
  final class MacExpandedMarkdownTable: MarkdownSheetPanel {
    init(table: MDTable, values: TabCtx, owner: NSWindow) {
      super.init(owner: owner, maxW: 960, maxH: 640, minW: 320, minH: 240)
      let style = MTStyle(environment: values, code: MessageCodeFont())
      (title, titleVisibility, contentMinSize) = ("Expanded table", .hidden, cgSize(320, 240))
      (backgroundColor, appearance) = (style.tableColors.grid, .aqua(dark: style.isDark))
      let (ctrls, done) = (TableCtrls(environment: nil), MacPressButton())
      (ctrls.table, ctrls.showsExpand) = (table, false)
      done.configureIcon(
        "xmark", label: "Exit fullscreen", id: "markdown.table.done", tip: "Exit fullscreen",
        target: self, action: #selector(closeSheet))
      (done.keyEquivalent, done.keyEquivalentModifierMask) = ("\u{1b}", [])
      let (margin, target) = (MTMetrics.large, Theme.Control.target)
      let bar = NativeStack(.horizontal, spacing: MTMetrics.extraSmall, alignment: .fill).tabWith {
        $0.appendSpace()
        $0.append(ctrls, fixed: TableCtrls.barSize(showsExpand: false).width)
        $0.append(done, fixed: target)
      }
      contentView = NativeStack(spacing: margin, insets: ContentInsets(margin)).tabWith {
        $0.append(bar, fixed: target)
        $0.append(ExpandedScroll(table: table, style: style, values: values), share: 1)
      }
      initialFirstResponder = done
    }
    private final class ExpandedScroll: NSScrollView {
      let (cells, header) = (MacMarkdownTable.Cells(), Header())
      init(table: MDTable, style: MTStyle, values: TabCtx) {
        super.init(frame: .zero)
        (hasHorizontalScroller, hasVerticalScroller, autohidesScrollers) = (true, true, true)
        (backgroundColor, borderType) = (style.tableColors.grid, .lineBorder)
        header.colors = style.tableColors
        cells.openURL = TranscriptTableTextCell.openURL(in: values)
        cells.show(table.linking(in: values), style: style)
        cells.installPinnedHeader(header)
        documentView = cells
      }
      @available(*, unavailable) required init?(coder: NSCoder) { nil }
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
        let posY = max(0, contentView.bounds.minY)
        header.place(x: 0, y: posY, width: cells.frame.width, height: cells.headerHeight + 1)
      }
    }
    private final class Header: NSView {
      var colors: MTColors?
      override var isFlipped: Bool { true }
      override func draw(_ dirtyRect: NSRect) {
        guard let colors else { return }
        for color in [colors.grid, colors.header] {
          color.setFill()
          dirtyRect.fill()
        }
        colors.border.setFill()
        cgRect(0, bounds.maxY - 1, bounds.width, 1).intersection(dirtyRect).fill()
      }
    }
  }
#else
  struct MobileMarkdownTable: NativeControlConfiguration {
    private static let maxCells = 200
    let table: MDTable
    let columns: [CGFloat]
    let hasLinks: Bool
    init?(_ table: MDTable, environment env: TabCtx) {
      let (ramp, count, scale) = (env.typeRamp, table.header.count, max(1, env.displayScale))
      guard !env.isRightToLeft, count > 0, table.rows.count < Self.maxCells / count else {
        return nil
      }
      var (hasLinks, widths) = (false, Array(repeating: MTCols.minimum, count: count))
      for (idx, row) in table.allRows.enumerated() {
        guard row.count == count else { return nil }
        let font = UIFont.systemFont(
          ofSize: ramp.body, weight: ramp.weight(idx == 0 ? .semibold : .regular))
        for (col, val) in row.enumerated() {
          let text = String(val.characters)
          guard Self.supports(val), !text.contains(where: \.isNewline) else { return nil }
          let nat = ceil(text.size(withAttributes: [.font: font]).width * scale) / scale
          guard nat <= MTCols.maximum else { return nil }
          (hasLinks, widths[col]) = (hasLinks || val.link != nil, max(widths[col], nat))
        }
      }
      guard MTCols.totalWidth(for: widths) > MTCols.widest else { return nil }
      (self.table, columns, self.hasLinks) = (table, widths, hasLinks)
    }
    private static func supports(_ val: AStr) -> Bool {
      var ok = AttributeContainer()
      if let url = val.link {
        guard MarkdownParser.safeURL(url.absoluteString) != nil else { return false }
        ok.link = url
        if let under = val.underlineStyle {
          guard under == .single else { return false }
          ok.underlineStyle = under
        }
      }
      return val.runs.allSatisfy { $0.attributes == ok }
    }
    typealias Coordinator = Void
    typealias Control = Scroll
    func makeControl(context: Context) -> Scroll { Scroll() }
    func refresh(_ view: Scroll, context: Context) {
      view.openURL = context.environment.openURL
      view.show(self, style: MTStyle(environment: context.environment, code: MessageCodeFont()))
    }
    func measure(_ limit: CtrlLimit, control view: Scroll, context: Context) -> CGSize? {
      cgSize(limit.resolvedWidth(fallback: view.naturalWidth), view.gridHeight)
    }
    class SelectionScroll: UIScrollView, UIGestureRecognizerDelegate {
      private weak var activeCell: Cell?
      private var linkTap: UITapGestureRecognizer?
      final var openURL: (@MainActor (URL) -> Void)?
      override init(frame: CGRect) {
        super.init(frame: frame)
        let press = UILongPressGestureRecognizer(target: self, action: #selector(selectWord(_:)))
        press.delegate = self
        addGestureRecognizer(press)
        (contentInsetAdjustmentBehavior, showsVerticalScrollIndicator) = (.never, false)
        (isDirectionalLockEnabled, isAccessibilityElement) = (true, false)
      }
      @available(*, unavailable) required init?(coder: NSCoder) { nil }
      final func updateLinkGesture(enabled: Bool) {
        if enabled && linkTap == nil {
          let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
          (tap.delegate, linkTap) = (self, tap)
          addGestureRecognizer(tap)
        } else if !enabled, let linkTap {
          removeGestureRecognizer(linkTap)
          self.linkTap = nil
        }
      }
      private func linkCell(at pos: CGPoint) -> Cell? {
        (hitTest(pos, with: nil) as? Cell).flatMap {
          $0.containsLink(at: convert(pos, to: $0)) ? $0 : nil
        }
      }
      @discardableResult func openLink(at pos: CGPoint) -> Bool {
        linkCell(at: pos)?.openLink() ?? false
      }
      @objc private func tapped(_ tap: UITapGestureRecognizer) {
        openLink(at: tap.location(in: self))
      }
      override func gestureRecognizerShouldBegin(_ rec: UIGestureRecognizer) -> Bool {
        rec === linkTap
          ? linkCell(at: rec.location(in: self)) != nil
          : rec is UILongPressGestureRecognizer
            ? hitTest(rec.location(in: self), with: nil) is Cell
            : super.gestureRecognizerShouldBegin(rec)
      }
      func gestureRecognizer(
        _ rec: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer
      ) -> Bool {
        guard rec is UILongPressGestureRecognizer, !(other is UIPanGestureRecognizer),
          let anc = other.view, anc !== self, isDescendant(of: anc)
        else { return false }
        return anc.interactions.contains { $0 is UIContextMenuInteraction }
      }
      @objc private func selectWord(_ rec: UILongPressGestureRecognizer) {
        guard rec.state == .began, let cell = hitTest(rec.location(in: self), with: nil) as? Cell
        else { return }
        cell.selectWord(at: rec.location(in: cell))
      }
      func selecting(_ cell: Cell) {
        if activeCell !== cell { activeCell?.endSelection() }
        activeCell = cell
      }
    }
    final class Scroll: SelectionScroll {
      private let (header, rules) = (CALayer(), CAShapeLayer())
      private var (table, style, laidOutWidth) = (nil as MDTable?, nil as MTStyle?, nil as CGFloat?)
      private var (columns, stride, cells) = ([] as [CGFloat], CGFloat(0), [] as [Cell])
      fileprivate var naturalWidth: CGFloat { MTCols.naturalGridWidth(for: columns) }
      fileprivate var gridHeight: CGFloat {
        max(0, CGFloat((table?.rows.count ?? -1) + 1) * stride - 1)
      }
      init() {
        super.init(frame: .zero)
        layer.insertSublayer(header, at: 0)
        layer.insertSublayer(rules, above: header)
        (rules.fillColor, rules.lineWidth) = (nil, 1)
      }
      fileprivate func show(_ val: MobileMarkdownTable, style: MTStyle) {
        let (prev, styleChanged) = (table, self.style != style)
        guard prev != val.table || styleChanged else { return }
        updateLinkGesture(enabled: val.hasLinks)
        (self.style, table) = (style, val.table)
        let (rows, oldRows, count) = (val.table.allRows, prev?.allRows ?? [], val.columns.count)
        if prev?.header.count != count {
          for cell in cells { cell.removeFromSuperview() }
          cells.removeAll()
        }
        let needed = rows.count * count
        while cells.count > needed { cells.removeLast().removeFromSuperview() }
        while cells.count < needed {
          let cell = Cell().tabWith { $0.scroll = self }
          addSubview(cell)
          cells.append(cell)
        }
        let alignChanged = prev?.alignments != val.table.alignments
        for (row, contents) in rows.enumerated()
        where styleChanged || alignChanged || row >= oldRows.count || contents != oldRows[row] {
          for (col, text) in contents.enumerated() {
            cells[row * count + col].show(
              text, heading: row == 0, alignment: val.table.alignment(at: col), style: style)
          }
        }
        let scale = max(1, style.scale)
        let nextStride =
          ceil(style.ramp.bodyLineHeight * scale) / scale + 2 * MTMetrics.tableRowPadding + 1
        if columns != val.columns || rows.count != oldRows.count || stride != nextStride {
          (columns, stride, laidOutWidth) = (val.columns, nextStride, nil)
          setNeedsLayout()
        }
        if styleChanged {
          backgroundColor = style.tableColors.grid
          withoutLayerAnimations {
            header.backgroundColor = style.tableColors.header.cgColor
            rules.strokeColor = style.tableColors.border.cgColor
          }
        }
      }
      override func layoutSubviews() {
        super.layoutSubviews()
        let wid = max(naturalWidth, bounds.width)
        guard laidOutWidth != wid, !columns.isEmpty, let table else { return }
        laidOutWidth = wid
        let (hgt, off, lines, cols) = (gridHeight, contentOffset, CGMutablePath(), columns.count)
        let fitted = MTCols.gridWidths(columns, total: wid)
        contentSize = cgSize(wid, hgt)
        var rowY: CGFloat = 0
        for row in 0...table.rows.count {
          var colX: CGFloat = 0
          for (col, textW) in fitted.enumerated() {
            let total = textW + MTCols.spacing
            cells[row * cols + col].place(x: colX, y: rowY, width: total, height: stride - 1)
            colX += total
          }
          rowY += stride
          if row < table.rows.count {
            lines.move(to: cgPoint(0, rowY - 0.5))
            lines.addLine(to: cgPoint(wid, rowY - 0.5))
          }
        }
        withoutLayerAnimations {
          header.frame = cgRect(0, 0, wid, stride - 1)
          (rules.frame, rules.path) = (cgRect(0, 0, wid, hgt), lines)
        }
        let clamped = min(max(0, off.x), max(0, wid - bounds.width))
        if contentOffset.x != clamped { contentOffset.x = clamped }
      }
    }
    final class Cell: UILabel {
      private var (selection, link) = (nil as MTSelView?, nil as URL?)
      private var richText: AttrStr?
      weak var scroll: SelectionScroll?
      override var canBecomeFocused: Bool { true }
      override var canBecomeFirstResponder: Bool { true }
      override init(frame: CGRect) {
        super.init(frame: frame)
        (isUserInteractionEnabled, isAccessibilityElement) = (true, true)
        accessibilityRespondsToUserInteraction = true
        accessibilityCustomActions = [
          .init(name: "Select Text") { [weak self] _ in self?.selectForAccessibility() ?? false }
        ]
      }
      @available(*, unavailable) required init?(coder: NSCoder) { nil }
      private func applyA11y(label: String, heading: Bool) {
        let base: UIAccessibilityTraits = link == nil ? .staticText : .link
        (accessibilityLabel, accessibilityTraits) = (label, base.union(heading ? .header : []))
      }
      func show(_ val: AStr, heading: Bool, alignment: MDAlign, style: MTStyle) {
        let (wasLinked, title) = (link != nil, String(val.characters))
        (link, textAlignment) = (val.link, alignment.textAlignment())
        font = .systemFont(
          ofSize: style.ramp.body, weight: style.ramp.weight(heading ? .semibold : .regular))
        if link != nil {
          textColor = style.link
          let under = val.underlineStyle == nil ? 0 : singleUnderline
          attributedText = AttrStr(
            string: title,
            attributes: [
              .font: font as UIFont, .foregroundColor: textColor as UIColor, .underlineStyle: under,
            ])
        } else {
          if wasLinked { attributedText = nil }
          (text, textColor) = (title, .label)
        }
        applyA11y(label: title, heading: heading)
        if let selection { configure(selection, replacingLink: wasLinked) }
      }
      func showRichText(_ text: AttrStr, link: URL?, heading: Bool) {
        (self.link, numberOfLines) = (link, 0)
        if richText != text { (richText, attributedText) = (text, text) }
        applyA11y(label: text.string, heading: heading)
        if let selection { configure(selection) }
      }
      private var textFrame: CGRect {
        if richText != nil { return bounds }
        let hgt = ceil(font.lineHeight)
        return cgRect(
          MTMetrics.large, (bounds.height - hgt) / 2, max(0, bounds.width - MTCols.spacing), hgt)
      }
      func containsLink(at pos: CGPoint) -> Bool {
        link != nil && textRect(forBounds: textFrame, limitedToNumberOfLines: 1).contains(pos)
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
      func selectWord(at pos: CGPoint) {
        let field = selectable()
        field.layoutIfNeeded()
        let loc = convert(pos, to: field)
        guard field.becomeFirstResponder(), field.selectWord(at: loc) else { return }
        let menu =
          field.interactions.compactMap { $0 as? UIEditMenuInteraction }.first {
            $0.delegate == nil
          }
          ?? .init(delegate: nil)
        if menu.view == nil { field.addInteraction(menu) }
        menu.presentEditMenu(with: .init(identifier: nil, sourcePoint: loc))
      }
      override func accessibilityActivate() -> Bool { openLink() || selectForAccessibility() }
      private func selectForAccessibility() -> Bool {
        let ok = selectText()
        if ok { unsafe UIAccessibility.post(notification: .layoutChanged, argument: selection) }
        return ok
      }
      override var keyCommands: [UIKeyCommand] {
        guard selection?.isFirstResponder == true else {
          return [.init(input: "\r", modifierFlags: [], action: #selector(activateFromKeyboard))]
        }
        let all = UIKeyCommand(input: "a", modifierFlags: .command, action: #selector(selectText))
        all.wantsPriorityOverSystemBehavior = true
        return [all]
      }
      override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let hit = presses.contains {
          $0.type == .select || $0.key?.keyCode == .keyboardReturnOrEnter
        }
        if hit { activateFromKeyboard() } else { super.pressesEnded(presses, with: event) }
      }
      @objc private func activateFromKeyboard() { if !openLink() { selectText() } }
      @objc @discardableResult private func selectText() -> Bool {
        let field = selectable()
        guard field.becomeFirstResponder() else { return false }
        field.selectAll(nil)
        return true
      }
      private func selectable() -> MTSelView {
        if let selection { return selection }
        scroll?.selecting(self)
        let field = MTSelView(usingTextLayoutManager: false)
        field.configureReadOnly()
        (field.isAccessibilityElement, field.frame) = (true, textFrame)
        configure(field)
        addSubview(field)
        field.resigned = { [weak self] in self?.endSelection() }
        (selection, isAccessibilityElement, accessibilityElements) = (field, false, [field])
        setNeedsDisplay()
        return field
      }
      private func configure(_ field: UITextView, replacingLink: Bool = false) {
        if richText != nil || link != nil || replacingLink {
          let shown = richText ?? attributedText ?? AttrStr(string: text ?? "")
          if field.attributedText != shown {
            let rng = field.selectedRange
            field.attributedText = shown
            if NSMaxRange(rng) <= shown.length { field.selectedRange = rng }
          }
        } else if field.text != text {
          field.text = text
        }
        if richText == nil {
          if field.font != font { field.font = font }
          (field.textAlignment, field.textColor) = (textAlignment, textColor)
        }
        field.accessibilityLabel = text
        field.accessibilityTraits = accessibilityTraits.subtracting(.link).union(.staticText)
      }
      func endSelection() {
        guard let field = selection else { return }
        field.resigned = nil
        (selection, accessibilityElements, isAccessibilityElement) = (nil, nil, true)
        if field.isFirstResponder { field.resignFirstResponder() }
        field.removeFromSuperview()
        setNeedsDisplay()
      }
    }
  }
  private typealias RichScroll = MobileMarkdownTable.SelectionScroll
  final class MobileRichTable: RichScroll, NativeMeasuring, UITextViewDelegate {
    private typealias CellVal = (text: AttrStr, natural: CGSize, wholeLink: URL?, needsText: Bool)
    private var (rows, naturalWidths) = ([] as [[CellVal]], [] as [CGFloat])
    private var (context, colors): (TabCtx, MTColors)
    private var (table, style, measuredWidth) = (nil as MDTable?, nil as MTStyle?, nil as CGFloat?)
    private var measuredSize = CGSize.zero
    private let expanded: Bool
    private lazy var measuringField = Self.makeField()
    private var layoutRows: [(frame: CGRect, fields: [CGRect])] = []
    private var (visibleRows, recycled) = ([:] as [Int: UIView], [] as [UIView])
    init(table: MDTable, context: TabCtx, expanded: Bool) {
      (self.context, self.expanded, colors) = (context, expanded, MTColors(environment: context))
      super.init(frame: .zero)
      showsVerticalScrollIndicator = expanded
      update(table: table, context: context)
    }
    func update(table: MDTable, context: TabCtx) {
      let style = MTStyle(environment: context, code: MessageCodeFont())
      let enabledChanged = self.context.isEnabled != context.isEnabled
      (self.context, openURL) = (context, context.openURL)
      guard self.table != table || self.style != style || enabledChanged else { return }
      (self.table, self.style, colors) = (table, style, style.tableColors)
      let (builder, rtl, source) = (
        MessageTextBuilder(palette: MTPalette(style)), context.isRightToLeft, table.allRows
      )
      var (widths, hasWholeLinks) = (MDTable.initialWidths(for: source), false)
      rows = source.enumerated().map { idx, row in
        row.enumerated().map { col, val in
          let align = table.alignment(at: col).textAlignment(rightToLeft: rtl)
          let text = builder.inline(
            val, size: style.ramp.body, weight: idx == 0 ? .semibold : .regular,
            color: builder.palette.text
          ).alignedParagraph(to: align)
          let (size, links) = (text.size(), MsgDoc.links(in: text))
          let single =
            links.count == 1 && links[0].range.length == text.length && size.width <= MTCols.maximum
            && !text.string.contains(where: \.isNewline)
          if single { text.removeAttribute(.link, range: links[0].range) }
          widths[col] = max(widths[col], min(MTCols.maximum, ceil(size.width)))
          hasWholeLinks = hasWholeLinks || single
          return single ? (text, size, links[0].url, false) : (text, size, nil, !links.isEmpty)
        }
      }
      updateLinkGesture(enabled: hasWholeLinks)
      (naturalWidths, backgroundColor, measuredWidth) = (widths, colors.grid, nil)
      for (idx, row) in visibleRows {
        if rows.indices.contains(idx) { configure(row, at: idx) } else { recycle(idx, row) }
      }
      setNeedsLayout()
    }
    private func recycle(_ idx: Int, _ row: UIView) {
      visibleRows[idx] = nil
      for case let cell as MobileMarkdownTable.Cell in row.subviews { cell.endSelection() }
      row.removeFromSuperview()
      recycled.append(row)
    }
    private static func makeField() -> UITextView {
      UITextView().tabWith {
        $0.configureReadOnly()
        $0.linkTextAttributes = [:]
      }
    }
    func preferredSize(in limit: CtrlLimit) -> CGSize {
      let (margin, pad) = (MTMetrics.large, MTMetrics.tableRowPadding)
      let wid = max(MTCols.naturalGridWidth(for: naturalWidths), limit.width ?? 0)
      if measuredWidth != wid {
        measuredWidth = wid
        let (widths, rtl) = (MTCols.gridWidths(naturalWidths, total: wid), context.isRightToLeft)
        var top: CGFloat = 0
        layoutRows = rows.map { row in
          var (off, hgt) = (margin, ceil(context.typeRamp.bodyLineHeight))
          let fields = row.enumerated().map { col, val -> CGRect in
            let cellW = widths[col]
            let cellH: CGFloat
            if !val.needsText, val.natural.width <= cellW {
              cellH = ceil(val.natural.height)
            } else {
              measuringField.attributedText = val.text
              cellH = ceil(measuringField.sizeThatFits(cgSize(cellW, cgMax)).height)
            }
            hgt = max(hgt, cellH)
            defer { off += cellW + MTCols.spacing }
            return .rtl(leading: off, top: pad, width: cellW, height: cellH, in: wid, rtl: rtl)
          }
          let frame = cgRect(0, top, wid, hgt + 2 * pad)
          top = frame.maxY + 1
          return (frame, fields)
        }
        measuredSize = cgSize(wid, max(0, top - 1))
      }
      return cgSize(limit.width ?? wid, measuredSize.height)
    }
    override func layoutSubviews() {
      super.layoutSubviews()
      _ = preferredSize(in: .init(width: bounds.width))
      if contentSize != measuredSize { contentSize = measuredSize }
      let viewport = bounds.insetBy(dx: 0, dy: -44)
      for (idx, row) in visibleRows where idx > 0 && !layoutRows[idx].frame.intersects(viewport) {
        recycle(idx, row)
      }
      for (idx, layout) in layoutRows.enumerated()
      where idx == 0 || layout.frame.intersects(viewport) {
        let view: UIView
        if let cur = visibleRows[idx] {
          view = cur
        } else {
          let made = recycled.popLast() ?? UIView()
          configure(made, at: idx)
          visibleRows[idx] = made
          addSubview(made)
          view = made
        }
        var rect = layout.frame
        if idx == 0 && expanded { rect.origin.y = max(0, bounds.minY) }
        view.place(in: rect)
        for (child, field) in zip(view.subviews, layout.fields) { child.place(in: field) }
      }
      if let header = visibleRows[0] { bringSubviewToFront(header) }
    }
    private func configure(_ view: UIView, at idx: Int) {
      let (vals, prev) = (rows[idx], view.subviews)
      for child in prev.dropFirst(vals.count) { child.removeFromSuperview() }
      for (col, val) in vals.enumerated() {
        let old = prev.indices.contains(col) ? prev[col] : nil
        let child: UIView
        if val.needsText {
          let field = old as? UITextView ?? Self.makeField()
          field.delegate = self
          if field.attributedText != val.text { field.attributedText = val.text }
          field.accessibilityTraits = idx == 0 ? [.header, .staticText] : .staticText
          child = field
        } else {
          let cell = old as? MobileMarkdownTable.Cell ?? .init()
          cell.scroll = self
          cell.showRichText(val.text, link: val.wholeLink, heading: idx == 0)
          child = cell
        }
        child.isUserInteractionEnabled = context.isEnabled
        if child !== old {
          old?.removeFromSuperview()
          view.insertSubview(child, at: col)
        }
      }
      view.backgroundColor = idx == 0 ? colors.header : colors.grid
    }
    func textView(
      _ textView: UITextView, primaryActionFor textItem: UITextItem, defaultAction: UIAction
    ) -> UIAction? {
      guard case .link(let url) = textItem.content else { return defaultAction }
      return UIAction { [weak self] _ in self?.context.openURL(url) }
    }
  }
  final class ExpandedTableController: UIViewController {
    private let (table, context): (MDTable, TabCtx)
    private var grid: MobileRichTable?
    init(table: MDTable, context: TabCtx) {
      (self.table, self.context) = (table, context)
      super.init(nibName: nil, bundle: nil)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    override func loadView() {
      let grid = MobileRichTable(
        table: table.linking(in: context), context: context, expanded: true)
      let root = UIView()
      (self.grid, root.backgroundColor) = (grid, grid.backgroundColor)
      root.addSubview(grid)
      let bar = TableCtrls.make(for: table, in: context, showsExpand: false)
      bar.frame.size = TableCtrls.barSize(showsExpand: false)
      let done = UIBarButtonItem(
        systemItem: .done,
        primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) }
      )
      done.accessibilityIdentifier = "markdown.table.done"
      (navigationItem.title, navigationItem.leftBarButtonItem) = (
        "Expanded table", .init(customView: bar)
      )
      (navigationItem.rightBarButtonItem, view) = (done, root)
    }
    override func viewDidLayoutSubviews() {
      super.viewDidLayoutSubviews()
      grid?.frame = view.safeAreaLayoutGuide.layoutFrame
    }
  }
#endif
