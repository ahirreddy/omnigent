import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif
extension MarkdownTable {
  var allRows: [[AStr]] { [header] + rows }
  func alignment(at col: Int) -> MDAlign { col < alignments.count ? alignments[col] : .leading }
  var initialWidths: [CGFloat] { Array(repeating: MTCols.minimum, count: columnCount) }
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
  static func naturalGridWidth(for wid: [CGFloat]) -> CGFloat { totalWidth(for: wid) + 2 * MTMetrics.large }
  static func gridWidths(_ wid: [CGFloat], total: CGFloat) -> [CGFloat] { fittedWidths(wid, filling: total - 2 * MTMetrics.large) }
}
extension ControlSizeLimit {
  func resolvedWidth(fallback: CGFloat) -> CGFloat { width.flatMap { $0.isFinite ? max(0, $0) : nil } ?? fallback }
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
    func measure(_ limit: CtrlLimit, control scroll: Scroll, context: Context) -> CGSize? { scroll.size(fitting: limit.width) }
    final class Scroll: InnerScrollView {
      let cells: Cells
      fileprivate weak var measurement: Measurement?
      private var wasInWindow = false
      var scrollerStyleChanged: (() -> Void)?
      override var scrollerStyle: NSScroller.Style { didSet { if oldValue != scrollerStyle { scrollerStyleChanged?() } } }
      init(measurement: Measurement?) {
        (self.measurement, cells) = (measurement, measurement?.cells ?? Cells())
        measurement?.cells = nil
        super.init(frame: .zero)
        (drawsBackground, hasHorizontalScroller, autohidesScrollers, documentView) = (false, true, true, cells)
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
        return cgSize(wid, cells.frame.height + legacyHorizontalBarHeight(overflows: cells.frame.width > wid + 0.5))
      }
    }
    final class Cells: NSView, MacMarkdownLinkOwner {
      var openURL: ((URL) -> Void)?
      private var (table, style, laidOutWidth) = (nil as MDTable?, nil as MTStyle?, nil as CGFloat?)
      private var (entries, deferred, rules, naturalWidths) = ([] as [Entry], [] as [Entry], [] as [NSRect], [] as [CGFloat])
      private(set) var headerHeight: CGFloat = 0
      private var (headerFill, border) = (NSColor.clear, NSColor.separatorColor)
      var canRecycle: Bool {
        entries.count <= 200 && (subviews.isEmpty || (!deferred.isEmpty && entries.allSatisfy { $0.field?.currentEditor() == nil }))
      }
      var naturalWidth: CGFloat { MTCols.naturalGridWidth(for: naturalWidths) }
      nonisolated override var isFlipped: Bool { true }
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
        (self.table, self.style, headerFill, border) = (table, style, style.tableColors.header, style.tableColors.border)
        let (builder, rows) = (MessageTextBuilder(palette: MTPalette(style)), table.allRows)
        var (widths, idx) = (table.initialWidths, 0)
        deferred.removeAll(keepingCapacity: true)
        for (rowIdx, row) in rows.enumerated() {
          for (col, val) in row.enumerated() {
            if idx == entries.count { entries.append(Entry()) }
            let entry = entries[idx]
            let nat = entry.format(val, rowIdx == 0, table.alignment(at: col), builder, restyle)
            if entry.field == nil {
              if deferFields, !val.runs.contains(where: { $0.link != nil }) { deferred.append(entry) } else { entry.mount(in: self) }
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
        let (widths, rows, pad, lineH) = (MTCols.gridWidths(naturalWidths, total: wid), table.allRows, MTMetrics.tableRowPadding, style.ramp.bodyLineHeight.rounded(.up))
        var (idx, rowTop) = (0, CGFloat(0))
        rules.removeAll(keepingCapacity: true)
        for (rowIdx, row) in rows.enumerated() {
          var colLeft = MTMetrics.large
          let rowH = row.indices.reduce(lineH) { max($0, entries[idx + $1].height(for: widths[$1])) }
          for col in row.indices {
            let (entry, colW) = (entries[idx], widths[col])
            entry.frame = cgRect(colLeft, rowTop + pad + ((rowH - entry.measuredHeight) / 2).rounded(.down), colW, entry.measuredHeight)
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
      nonisolated override var wantsUpdateLayer: Bool { false }
    }
    final class Entry {
      private static let prototype = Field(wrappingLabelWithString: "").tabWith { ($0.isSelectable, $0.allowsEditingTextAttributes) = (true, true) }
      private let text: NSTextFieldCell
      private(set) var field: Field?
      var frame = NSRect.zero { didSet { if frame != oldValue { field?.frame = frame } } }
      private var (source, measuredWidth, naturalWidth) = (nil as AStr?, nil as CGFloat?, CGFloat(0))
      private(set) var measuredHeight: CGFloat = 0
      init() {
        guard let cell = Self.prototype.cell?.copy() as? NSTextFieldCell else { preconditionFailure("A wrapping label needs a text cell") }
        text = cell
      }
      func mount(in owner: Cells) {
        guard field == nil else { return }
        let label = Field(frame: frame)
        (label.cell, label.linkOwner, field) = (text, owner, label)
        owner.addSubview(label)
      }
      func draw(in owner: Cells) { text.draw(withFrame: frame, in: owner) }
      func format(_ val: AStr, _ header: Bool, _ col: MDAlign, _ builder: MessageTextBuilder, _ restyle: Bool) -> CGFloat {
        let align = col.textAlignment()
        if !restyle, source == val, text.usesSingleLineMode == header, text.alignment == align { return naturalWidth }
        (source, text.usesSingleLineMode, text.alignment, text.lineBreakMode) = (val, header, align, header ? .byClipping : .byWordWrapping)
        let styled = builder.tableCell(val, header: header)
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
        if measuredWidth != wid { (measuredHeight, measuredWidth) = (text.cellSize(forBounds: cgRect(0, 0, wid, cgMax)).height.rounded(.up), wid) }
        return measuredHeight
      }
    }
  }
  final class MacExpandedMarkdownTable: MacSheetPanel {
    init(table: MDTable, values: TabCtx, owner: NSWindow) {
      super.init(owner: owner, maxW: 960, maxH: 640, minW: 320, minH: 240)
      let style = MTStyle(environment: values, code: MessageCodeFont())
      (title, titleVisibility, contentMinSize, backgroundColor, appearance) = ("Expanded table", .hidden, cgSize(320, 240), style.tableColors.grid, .aqua(dark: style.isDark))
      let (ctrls, done) = (TableCtrls(environment: nil), MacPressButton())
      (ctrls.table, ctrls.showsExpand) = (table, false)
      done.configureIcon("xmark", label: "Exit fullscreen", id: "markdown.table.done", tip: "Exit fullscreen", target: self, action: #selector(closeSheet))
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
        (hasHorizontalScroller, hasVerticalScroller, autohidesScrollers, backgroundColor, borderType) = (true, true, true, style.tableColors.grid, .lineBorder)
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
      private func pinHeader() { header.place(x: 0, y: max(0, contentView.bounds.minY), width: cells.frame.width, height: cells.headerHeight + 1) }
    }
    private final class Header: NSView {
      var colors: MTColors?
      nonisolated override var isFlipped: Bool { true }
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
  typealias MobileRichTable = MobileMarkdownTable.Scroll
  enum MobileMarkdownTable {
    final class Scroll: UIScrollView, UIGestureRecognizerDelegate, NativeMeasuring, UITextViewDelegate {
      private typealias CellVal = (text: AttrStr, natural: CGSize, wholeLink: URL?, needsText: Bool)
      private let (headerLayer, rulesLayer) = (CALayer(), CAShapeLayer())
      private let expanded: Bool
      private var pinnedHeader: (view: UIView, fill: CALayer, rule: CALayer)?
      private weak var activeCell: Cell?
      private var linkTap: UITapGestureRecognizer?
      var openURL: (@MainActor (URL) -> Void)?
      private var (context, colors): (TabCtx, MTColors)
      private var (table, style, measuredWidth, measuredSize) = (nil as MDTable?, nil as MTStyle?, nil as CGFloat?, CGSize.zero)
      private var (rows, naturalWidths, chromeDirty) = ([] as [[CellVal]], [] as [CGFloat], true)
      private var (layoutRows, visibleRows) = ([] as [(frame: CGRect, cells: [CGRect])], [:] as [Int: [UIView]])
      private var (recycledCells, recycledFields) = ([] as [Cell], [] as [UITextView])
      private lazy var measuringField = Self.makeField()
      init(table: MDTable, context: TabCtx, expanded: Bool) {
        (self.context, self.expanded, colors) = (context, expanded, MTColors(environment: context))
        super.init(frame: .zero)
        let press = UILongPressGestureRecognizer(target: self, action: #selector(selectWord(_:)))
        press.delegate = self
        addGestureRecognizer(press)
        configureHorizontalStrip()
        (showsVerticalScrollIndicator, isAccessibilityElement) = (expanded, false)
        layer.insertSublayer(headerLayer, at: 0)
        layer.insertSublayer(rulesLayer, above: headerLayer)
        (rulesLayer.fillColor, rulesLayer.lineWidth) = (nil, 1)
        update(table: table, context: context)
      }
      @available(*, unavailable) required init?(coder: NSCoder) { nil }
      func update(table: MDTable, context: TabCtx) {
        let style = MTStyle(environment: context, code: MessageCodeFont())
        let (styleChanged, enabledChanged) = (self.style != style, self.context.isEnabled != context.isEnabled)
        (self.context, openURL) = (context, context.openURL)
        guard self.table != table || styleChanged || enabledChanged else { return }
        (self.table, self.style, colors) = (table, style, style.tableColors)
        let (builder, rtl) = (MessageTextBuilder(palette: MTPalette(style)), context.isRightToLeft)
        var (widths, hasWholeLinks) = (table.initialWidths, false)
        rows = table.allRows.enumerated().map { idx, row in
          row.enumerated().map { col, val in
            let text = builder.tableCell(val, header: idx == 0).alignedParagraph(to: table.alignment(at: col).textAlignment(rightToLeft: rtl))
            let (size, links) = (text.size(), MsgDoc.links(in: text))
            let single = links.count == 1 && links[0].range.length == text.length && size.width <= MTCols.maximum && !text.string.contains(where: \.isNewline)
            if single {
              text.removeAttribute(.link, range: links[0].range)
              text.addAttribute(.foregroundColor, value: style.link, range: links[0].range)
              if val.underlineStyle != nil { text.addAttribute(.underlineStyle, value: singleUnderline, range: links[0].range) }
            }
            (widths[col], hasWholeLinks) = (max(widths[col], min(MTCols.maximum, ceil(size.width))), hasWholeLinks || single)
            return single ? (text, size, links[0].url, false) : (text, size, nil, !links.isEmpty)
          }
        }
        updateLinkGesture(enabled: hasWholeLinks)
        (naturalWidths, measuredWidth) = (widths, nil)
        if styleChanged || backgroundColor == nil { applyColors() }
        for idx in Array(visibleRows.keys) { if rows.indices.contains(idx) { configureRow(at: idx) } else { recycleRow(idx) } }
        setNeedsLayout()
      }
      private func applyColors() {
        backgroundColor = colors.grid
        withoutLayerAnimations {
          (headerLayer.backgroundColor, rulesLayer.strokeColor) = (colors.header.cgColor, colors.border.cgColor)
          if let pinnedHeader {
            pinnedHeader.view.backgroundColor = colors.grid
            (pinnedHeader.fill.backgroundColor, pinnedHeader.rule.backgroundColor) = (colors.header.cgColor, colors.border.cgColor)
          }
        }
      }
      private func ensurePinnedHeader() -> UIView {
        if let pinnedHeader { return pinnedHeader.view }
        let (view, fill, rule) = (UIView(), CALayer(), CALayer())
        (view.backgroundColor, fill.backgroundColor, rule.backgroundColor) = (colors.grid, colors.header.cgColor, colors.border.cgColor)
        view.layer.addSublayer(fill)
        view.layer.addSublayer(rule)
        addSubview(view)
        pinnedHeader = (view, fill, rule)
        return view
      }
      private func updateLinkGesture(enabled: Bool) {
        if enabled && linkTap == nil {
          let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
          (tap.delegate, linkTap) = (self, tap)
          addGestureRecognizer(tap)
        } else if !enabled, let linkTap {
          removeGestureRecognizer(linkTap)
          self.linkTap = nil
        }
      }
      private func linkCell(at pos: CGPoint) -> Cell? { (hitTest(pos, with: nil) as? Cell).flatMap { $0.containsLink(at: convert(pos, to: $0)) ? $0 : nil } }
      @discardableResult func openLink(at pos: CGPoint) -> Bool { linkCell(at: pos)?.openLink() ?? false }
      @objc private func tapped(_ tap: UITapGestureRecognizer) { openLink(at: tap.location(in: self)) }
      override func gestureRecognizerShouldBegin(_ rec: UIGestureRecognizer) -> Bool {
        rec === linkTap ? linkCell(at: rec.location(in: self)) != nil
          : rec is UILongPressGestureRecognizer ? hitTest(rec.location(in: self), with: nil) is Cell
          : super.gestureRecognizerShouldBegin(rec)
      }
      func gestureRecognizer(_ rec: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        guard rec is UILongPressGestureRecognizer, !(other is UIPanGestureRecognizer),
          let anc = other.view, anc !== self, isDescendant(of: anc)
        else { return false }
        return anc.interactions.contains { $0 is UIContextMenuInteraction }
      }
      @objc private func selectWord(_ rec: UILongPressGestureRecognizer) {
        guard rec.state == .began, let cell = hitTest(rec.location(in: self), with: nil) as? Cell else { return }
        cell.selectWord(at: rec.location(in: cell))
      }
      func selecting(_ cell: Cell) {
        if activeCell !== cell { activeCell?.endSelection() }
        activeCell = cell
      }
      private func recycleView(_ view: UIView) {
        view.removeFromSuperview()
        if let cell = view as? Cell {
          cell.endSelection()
          recycledCells.append(cell)
        } else if let field = view as? UITextView {
          recycledFields.append(field)
        }
      }
      private func recycleRow(_ idx: Int) {
        guard let views = visibleRows.removeValue(forKey: idx) else { return }
        for view in views { recycleView(view) }
      }
      private static func makeField() -> UITextView {
        UITextView().tabWith {
          $0.configureReadOnly()
          $0.linkTextAttributes = [:]
        }
      }
      func preferredSize(in limit: CtrlLimit) -> CGSize {
        let (margin, pad) = (MTMetrics.large, MTMetrics.tableRowPadding)
        let wid = max(MTCols.naturalGridWidth(for: naturalWidths), limit.resolvedWidth(fallback: 0))
        if measuredWidth != wid {
          measuredWidth = wid
          let (widths, rtl, minH) = (MTCols.gridWidths(naturalWidths, total: wid), context.isRightToLeft, ceil(context.typeRamp.bodyLineHeight))
          var top: CGFloat = 0
          layoutRows = rows.enumerated().map { idx, row in
            var (off, hgt) = (margin, minH)
            let originY = expanded && idx == 0 ? 0 : top
            let cells = row.enumerated().map { col, val -> CGRect in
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
              return .rtl(leading: off, top: originY + pad, width: cellW, height: cellH, in: wid, rtl: rtl)
            }
            let frame = cgRect(0, top, wid, hgt + 2 * pad)
            top = frame.maxY + 1
            return (frame, cells)
          }
          (measuredSize, chromeDirty) = (cgSize(wid, max(0, top - 1)), true)
        }
        return cgSize(limit.resolvedWidth(fallback: wid), measuredSize.height)
      }
      override func layoutSubviews() {
        super.layoutSubviews()
        _ = preferredSize(in: .init(width: bounds.width))
        let wid = measuredSize.width
        if contentSize != measuredSize { contentSize = measuredSize }
        if chromeDirty {
          chromeDirty = false
          let lines = CGMutablePath()
          for row in layoutRows.dropLast() {
            lines.move(to: cgPoint(0, row.frame.maxY + 0.5))
            lines.addLine(to: cgPoint(wid, row.frame.maxY + 0.5))
          }
          withoutLayerAnimations {
            headerLayer.isHidden = expanded || layoutRows.isEmpty
            if !expanded, let first = layoutRows.first { headerLayer.frame = first.frame }
            (rulesLayer.frame, rulesLayer.path) = (CGRect(origin: .zero, size: measuredSize), lines)
          }
          let clamped = min(max(0, contentOffset.x), max(0, wid - bounds.width))
          if contentOffset.x != clamped { contentOffset.x = clamped }
        }
        let viewport = bounds.insetBy(dx: 0, dy: -44)
        for idx in Array(visibleRows.keys) where idx > 0 && !layoutRows[idx].frame.intersects(viewport) { recycleRow(idx) }
        for (idx, row) in layoutRows.enumerated() where idx == 0 || row.frame.intersects(viewport) {
          for (child, rect) in zip(visibleRows[idx] ?? configureRow(at: idx), row.cells) { child.place(in: rect) }
        }
        if expanded, let pinnedHeader {
          pinnedHeader.view.isHidden = layoutRows.isEmpty
          if let first = layoutRows.first {
            let hasRule = layoutRows.count > 1
            pinnedHeader.view.place(x: 0, y: max(0, bounds.minY), width: wid, height: first.frame.height + (hasRule ? 1 : 0))
            withoutLayerAnimations {
              pinnedHeader.fill.frame = cgRect(0, 0, wid, first.frame.height)
              (pinnedHeader.rule.isHidden, pinnedHeader.rule.frame) = (!hasRule, cgRect(0, first.frame.height, wid, 1))
            }
            bringSubviewToFront(pinnedHeader.view)
          }
        }
      }
      @discardableResult private func configureRow(at idx: Int) -> [UIView] {
        let (vals, host) = (rows[idx], expanded && idx == 0 ? ensurePinnedHeader() : self)
        var current = visibleRows[idx] ?? []
        while current.count > vals.count { recycleView(current.removeLast()) }
        for (col, val) in vals.enumerated() {
          let old = col < current.count ? current[col] : nil
          let child: UIView
          if val.needsText {
            let field = (old as? UITextView) ?? recycledFields.popLast() ?? Self.makeField()
            field.delegate = self
            if field.attributedText != val.text { field.attributedText = val.text }
            field.accessibilityTraits = idx == 0 ? [.header, .staticText] : .staticText
            child = field
          } else {
            let cell = (old as? Cell) ?? recycledCells.popLast() ?? Cell()
            cell.scroll = self
            cell.showRichText(val.text, link: val.wholeLink, heading: idx == 0)
            child = cell
          }
          child.isUserInteractionEnabled = context.isEnabled
          if child !== old {
            if let old { recycleView(old) }
            host.addSubview(child)
            if col < current.count { current[col] = child } else { current.append(child) }
          } else if child.superview !== host {
            host.addSubview(child)
          }
        }
        visibleRows[idx] = current
        return current
      }
      func textView(_ textView: UITextView, primaryActionFor textItem: UITextItem, defaultAction: UIAction) -> UIAction? {
        textItem.linkAction(fallback: defaultAction) { [weak self] in self?.context.openURL($0) }
      }
    }
    final class Cell: UILabel {
      private var (selection, link, richText) = (nil as MTSelView?, nil as URL?, nil as AttrStr?)
      weak var scroll: Scroll?
      override var canBecomeFocused: Bool { true }
      override var canBecomeFirstResponder: Bool { true }
      override init(frame: CGRect) {
        super.init(frame: frame)
        (numberOfLines, isUserInteractionEnabled, isAccessibilityElement, accessibilityRespondsToUserInteraction) = (0, true, true, true)
        accessibilityCustomActions = [.init(name: "Select Text") { [weak self] _ in self?.selectForAccessibility() ?? false }]
      }
      @available(*, unavailable) required init?(coder: NSCoder) { nil }
      func showRichText(_ text: AttrStr, link target: URL?, heading: Bool) {
        link = target
        if richText != text { (richText, attributedText) = (text, text) }
        (accessibilityLabel, accessibilityTraits) = (text.string, (link == nil ? UIAccessibilityTraits.staticText : .link).union(heading ? .header : []))
        if let selection { configure(selection) }
      }
      func containsLink(at pos: CGPoint) -> Bool { link != nil && textRect(forBounds: bounds, limitedToNumberOfLines: 1).contains(pos) }
      func openLink() -> Bool {
        guard let link, let action = scroll?.openURL else { return false }
        action(link)
        return true
      }
      override func drawText(in rect: CGRect) { if selection == nil { super.drawText(in: rect) } }
      override func layoutSubviews() {
        super.layoutSubviews()
        selection?.frame = bounds
      }
      func selectWord(at pos: CGPoint) {
        let field = selectable()
        field.layoutIfNeeded()
        let loc = convert(pos, to: field)
        guard field.becomeFirstResponder(), field.selectWord(at: loc) else { return }
        let menu = field.interactions.compactMap { $0 as? UIEditMenuInteraction }.first { $0.delegate == nil } ?? .init(delegate: nil)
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
        guard selection?.isFirstResponder == true else { return [.init(input: "\r", modifierFlags: [], action: #selector(activateFromKeyboard))] }
        let all = UIKeyCommand(input: "a", modifierFlags: .command, action: #selector(selectText))
        all.wantsPriorityOverSystemBehavior = true
        return [all]
      }
      override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if presses.contains(where: { $0.type == .select || $0.key?.keyCode == .keyboardReturnOrEnter }) { activateFromKeyboard() } else { super.pressesEnded(presses, with: event) }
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
        (field.isAccessibilityElement, field.frame) = (true, bounds)
        configure(field)
        addSubview(field)
        field.resigned = { [weak self] in self?.endSelection() }
        (selection, isAccessibilityElement, accessibilityElements) = (field, false, [field])
        setNeedsDisplay()
        return field
      }
      private func configure(_ field: UITextView) {
        let shown = richText ?? attributedText ?? AttrStr(string: text ?? "")
        if field.attributedText != shown {
          let rng = field.selectedRange
          field.attributedText = shown
          if NSMaxRange(rng) <= shown.length { field.selectedRange = rng }
        }
        (field.accessibilityLabel, field.accessibilityTraits) = (text, accessibilityTraits.subtracting(.link).union(.staticText))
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
  final class ExpandedTableController: UIViewController {
    private let (table, context): (MDTable, TabCtx)
    private var grid: MobileRichTable?
    init(table: MDTable, context: TabCtx) {
      (self.table, self.context) = (table, context)
      super.init(nibName: nil, bundle: nil)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    override func loadView() {
      let grid = MobileRichTable(table: table.linking(in: context), context: context, expanded: true)
      let root = UIView()
      (self.grid, root.backgroundColor) = (grid, grid.backgroundColor)
      root.addSubview(grid)
      let bar = TableCtrls.make(for: table, in: context, showsExpand: false)
      bar.frame.size = TableCtrls.barSize(showsExpand: false)
      let done = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
      done.accessibilityIdentifier = "markdown.table.done"
      (navigationItem.title, navigationItem.leftBarButtonItem, navigationItem.rightBarButtonItem, view) = ("Expanded table", .init(customView: bar), done, root)
    }
    override func viewDidLayoutSubviews() {
      super.viewDidLayoutSubviews()
      grid?.frame = view.safeAreaLayoutGuide.layoutFrame
    }
  }
#endif
