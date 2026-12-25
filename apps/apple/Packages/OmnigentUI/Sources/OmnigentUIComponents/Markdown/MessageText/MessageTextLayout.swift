import OmnigentCoreFFI
import OmnigentPlatform
import QuartzCore

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif
@MainActor private func makeBoxLayer(
  _ frame: CGRect, fill: CGColor? = nil, border: CGColor? = nil, radius: CGFloat = 0,
  clips: Bool = false, continuous: Bool = false
) -> CALayer {
  let layer = CALayer()
  (layer.frame, layer.backgroundColor, layer.borderColor) = (frame, fill, border)
  (layer.borderWidth, layer.cornerRadius) = (border == nil ? 0 : 1, radius)
  (layer.cornerCurve, layer.masksToBounds) = (continuous ? .continuous : .circular, clips)
  return layer
}
nonisolated extension CGContext {
  func fillRoundedPanel(
    _ rect: CGRect, radius: CGFloat, fill fillColor: CGColor, headerHeight: CGFloat = 0,
    headerFill: CGColor? = nil, separator: CGColor? = nil, border: CGColor, insetClip: Bool = false
  ) {
    guard rect.width > 1, rect.height > 1 else { return }
    let outline = unsafe CGPath(
      roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), cornerWidth: radius - 0.5,
      cornerHeight: radius - 0.5, transform: nil)
    let clipPath =
      insetClip
      ? outline
      : unsafe CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
    saveGState()
    addPath(clipPath)
    clip()
    setFillColor(fillColor)
    fill(rect)
    if let headerFill, headerHeight > 0 {
      setFillColor(headerFill)
      fill(cgRect(rect.minX, rect.minY, rect.width, headerHeight))
    }
    if let separator, headerHeight > 0 {
      setFillColor(separator)
      fill(cgRect(rect.minX, rect.minY + headerHeight, rect.width, 1))
    }
    restoreGState()
    addPath(outline)
    setStrokeColor(border)
    setLineWidth(1)
    strokePath()
  }
}
nonisolated struct MessageTableColors: Hashable, Sendable {
  let card, grid, header, border: NativeColor
  @MainActor init(environment env: TabCtx) {
    let palette = env.omnigentTheme.palette(for: env.colorScheme)
    let canvas = palette.canvas ?? (env.isDark ? NativeColor(white: 0.08, alpha: 1) : .white)
    grid = canvas.resolved(in: env)
    card = (palette.sidebarTint ?? env.tint(.surface)).resolved(in: env)
    header = ThemeColor.userBubble.opacity(0.8).resolve(in: env)
    border = env.tint(.border)
  }
}
nonisolated struct MessageTableBackdrop: Equatable {
  var frame: CGRect
  let gridTop: CGFloat
  var headerBottom: CGFloat
  let colors: MTColors
  var grid: CGRect {
    let pad = MTMetrics.small
    return cgRect(
      frame.minX + pad, gridTop, max(0, frame.width - 2 * pad), max(0, frame.maxY - pad - gridTop))
  }
  func draw(in ctx: CGContext) {
    ctx.fillRoundedPanel(
      frame, radius: MTMetrics.tableCardRadius, fill: colors.card.cgColor,
      border: colors.border.cgColor, insetClip: true)
    ctx.fillRoundedPanel(
      grid, radius: MTMetrics.tableGridRadius, fill: colors.grid.cgColor,
      headerHeight: headerBottom - grid.minY, headerFill: colors.header.cgColor,
      border: colors.border.cgColor, insetClip: true)
  }
  @MainActor fileprivate func layer() -> CALayer {
    let layer = makeBoxLayer(
      frame, fill: colors.card.cgColor, border: colors.border.cgColor,
      radius: MTMetrics.tableCardRadius)
    let grid = makeBoxLayer(
      self.grid.offsetBy(dx: -frame.minX, dy: -frame.minY), fill: colors.grid.cgColor,
      border: colors.border.cgColor, radius: MTMetrics.tableGridRadius, clips: true)
    grid.addSublayer(
      makeBoxLayer(
        cgRect(0, 0, grid.bounds.width, headerBottom - gridTop), fill: colors.header.cgColor))
    layer.addSublayer(grid)
    return layer
  }
}
nonisolated enum MessageTextMetrics {
  static let (extraSmall, small, medium, large, extraLarge) = (
    CGFloat(4), CGFloat(8), CGFloat(12), CGFloat(16), CGFloat(24)
  )
  static let (tableRowPadding, tableCardRadius, tableGridRadius, codePadding, quoteBarWidth) = (
    small, CGFloat(8), CGFloat(6), large, CGFloat(3)
  )
  static let controlTarget: CGFloat = platformValue(mac: 28, ios: 44)
  static let (codeHeaderHeight, tableControlsHeight) = (
    controlTarget + 2 * extraSmall, controlTarget
  )
  static let tableButtonWidth = 3 * controlTarget + 2 * extraSmall
}
nonisolated enum MessageTextShape: Equatable {
  case codeBlock(CGRect)
  case table(MessageTableBackdrop)
  case fill(CGRect, Fill)
  case image(CGImage, CGRect)
  enum Fill: Equatable, Sendable, CaseIterable { case separator, border, hover, quoteBar }
  @MainActor func layer(palette: MTPalette) -> CALayer {
    switch self {
    case .codeBlock(let rect):
      let hdr = MTMetrics.codeHeaderHeight
      let layer = makeBoxLayer(
        rect, fill: palette.codeSurface.cgColor, border: palette.border.cgColor,
        radius: Theme.Radius.large, clips: true, continuous: true)
      layer.sublayers = [
        makeBoxLayer(cgRect(0, 0, rect.width, hdr), fill: palette.hover.cgColor),
        makeBoxLayer(cgRect(0, hdr, rect.width, 1), fill: palette.separator.cgColor),
      ]
      return layer
    case .table(let tbl): return tbl.layer()
    case .image(let img, let rect):
      let layer = CALayer()
      (layer.frame, layer.contents) = (rect, img)
      return layer
    case .fill(let rect, let fill):
      let color = fill.pick(palette.separator, palette.border, palette.hover, palette.tertiary)
      return makeBoxLayer(rect, fill: color.cgColor, radius: fill == .quoteBar ? 1.5 : 0)
    }
  }
}
nonisolated struct MessageTextLayerCollector {
  let width: CGFloat
  private var (codeBlocks, tables) = ([:] as [Int: CGRect], [:] as [Int: CGRect])
  private var chromeFrames: [Int: CGRect] = [:]
  private var quoteBars: [Int: (leading: CGFloat, top: CGFloat, bottom: CGFloat)] = [:]
  private var tableBackdrops: [Int: MessageTableBackdrop] = [:]
  private var (fills, images) = ([] as [MTShape], [] as [MTShape])
  private(set) var bottom: CGFloat = 0
  var chrome: [Int: CGRect] { chromeFrames }
  init(width: CGFloat) { self.width = width }
  var shapes: [MTShape] {
    codeBlocks.keys.sorted().compactMap { codeBlocks[$0].map(MTShape.codeBlock) }
      + quoteBars.keys.sorted().compactMap { id in
        quoteBars[id].map {
          .fill(cgRect($0.leading, $0.top, MTMetrics.quoteBarWidth, $0.bottom - $0.top), .quoteBar)
        }
      }
      + tableBackdrops.keys.sorted().compactMap { tableBackdrops[$0].map(MTShape.table) }
      + fills + images
  }
  mutating func add(_ frag: LayoutFrag) {
    guard let para = frag.textElement as? NSTextParagraph,
      let first = frag.textLineFragments.first, let last = frag.textLineFragments.last,
      para.attributedString.length > 0
    else { return }
    let str = para.attributedString
    let style =
      unsafe str.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
    let mark = unsafe str.attribute(.messageBlock, at: 0, effectiveRange: nil) as? MTMark
    let quotes =
      unsafe str.attribute(.messageQuotes, at: 0, effectiveRange: nil) as? MessageQuoteMarks
    let origin = frag.layoutFragmentFrame.origin
    let (top, lineH) = (
      origin.y + first.typographicBounds.minY,
      style.map { $0.minimumLineHeight + $0.lineSpacing } ?? 0
    )
    var end = max(
      origin.y + last.typographicBounds.maxY + (style?.lineSpacing ?? 0),
      origin.y + last.typographicBounds.minY + lineH)
    bottom = max(bottom, end)
    for (rng, math) in str.collect(.messageMath, { $0 as? MessageMathMark }) {
      guard
        let line = frag.textLineFragments.first(where: {
          NSLocationInRange(rng.location, $0.characterRange)
        })
      else { continue }
      let (box, posX) = (line.typographicBounds, line.locationForCharacter(at: rng.location).x)
      let posY = origin.y + box.minY + line.glyphOrigin.y - math.baseline
      images.append(
        .image(
          math.image, cgRect(origin.x + box.minX + posX, posY, math.size.width, math.size.height)))
    }
    guard mark != nil || quotes != nil else { return }
    if let mark { end = place(mark, top: top, bottom: end) }
    for bar in quotes?.bars ?? [] {
      quoteBars[bar.id] = (bar.leading, quoteBars[bar.id]?.top ?? top, end)
    }
    bottom = max(bottom, end)
  }
  func frame(of block: Int) -> CGRect? { codeBlocks[block] ?? tables[block] }
  private mutating func place(_ mark: MTMark, top: CGFloat, bottom: CGFloat) -> CGFloat {
    let span = width - mark.indent
    switch mark.role {
    case .codeHeader:
      codeBlocks[mark.block] = cgRect(mark.indent, top, span, bottom - top)
      chromeFrames[mark.block] = cgRect(mark.indent, top, span, MTMetrics.codeHeaderHeight)
      return bottom
    case .codeLine(let isLast):
      let end = bottom + (isLast ? MTMetrics.codePadding : 0)
      if let blk = codeBlocks[mark.block] {
        codeBlocks[mark.block] = cgRect(blk.minX, blk.minY, blk.width, end - blk.minY)
      }
      return end
    case .rule:
      fills.append(
        .fill(cgRect(mark.indent, ((top + bottom) / 2).rounded(.down), span, 1), .separator))
      return bottom
    case .tableToolbar(let colors, let rtl):
      let pad = MTMetrics.small
      let barW = min(max(0, span - 2 * pad), MTMetrics.tableButtonWidth)
      let bar = cgRect(
        rtl ? mark.indent + pad : width - pad - barW, top + pad, barW, MTMetrics.tableControlsHeight
      )
      chromeFrames[mark.block] = bar
      tableBackdrops[mark.block] = .init(
        frame: cgRect(mark.indent, top, span, 0), gridTop: bar.maxY + pad, headerBottom: bottom,
        colors: colors)
      return bottom
    case .tableRow(let isHeader, let isLast, _):
      let (below, pad) = (bottom + MTMetrics.tableRowPadding, MTMetrics.small)
      let start = isHeader ? top : tables[mark.block]?.minY ?? top
      tables[mark.block] = cgRect(mark.indent, start, span, below - start)
      if isHeader { tableBackdrops[mark.block]?.headerBottom = below }
      if isLast, let top = tableBackdrops[mark.block]?.frame.minY {
        let end = below + pad
        tableBackdrops[mark.block]?.frame.size.height = end - top
        return end
      }
      fills.append(.fill(cgRect(mark.indent + pad, below, max(0, span - 2 * pad), 1), .border))
      return below + 1
    }
  }
}
final class MessageTextLayersView: NativeLayoutView {
  private var style: MTStyle?
  private(set) var shapes: [MTShape] = []
  init() {
    super.init(frame: .zero)
    hitTestBehavior = .ignoreAll
    #if os(macOS)
      let root = CALayer()
      root.isGeometryFlipped = true
      (layer, wantsLayer) = (root, true)
    #else
      accessibilityElementsHidden = true
    #endif
  }
  func show(_ shapes: [MTShape], palette: MTPalette) {
    guard shapes != self.shapes || palette.style != style else { return }
    (style, self.shapes) = (palette.style, shapes)
    withoutLayerAnimations { backingLayer?.sublayers = shapes.map { $0.layer(palette: palette) } }
  }
}
nonisolated struct MessageTextFragmentFit {
  struct Geometry {
    var collector: MTCollector
    var height: CGFloat = 0
    var usedWidth: CGFloat = 0
    mutating func add(_ frag: LayoutFrag) {
      let frame = frag.layoutFragmentFrame
      height = max(height, frame.maxY)
      for line in frag.textLineFragments {
        usedWidth = max(usedWidth, frame.minX + line.typographicBounds.maxX)
      }
      collector.add(frag)
    }
  }
  private var closed: (end: Int, geometry: Geometry)?
  private(set) var measuredFrom = 0
  mutating func keep(through unchanged: Int) {
    if let closed, closed.end > unchanged { self.closed = nil }
  }
  mutating func measure(_ manager: LayoutMgr, width: CGFloat, closedThrough end: Int) -> Geometry {
    let start = manager.documentRange.location
    var (from, geo) = (start, Geometry(collector: .init(width: width)))
    measuredFrom = 0
    if let closed, closed.geometry.collector.width == width, closed.end <= end,
      let loc = manager.textContentManager?.location(start, offsetBy: closed.end)
    {
      (from, measuredFrom, geo) = (loc, closed.end, closed.geometry)
    } else {
      closed = nil
    }
    var edge = end > measuredFrom ? manager.textContentManager?.location(start, offsetBy: end) : nil
    _ = manager.enumerateTextLayoutFragments(from: from, options: [.ensuresLayout]) { frag in
      geo.add(frag)
      if let lim = edge, frag.rangeInElement.endLocation.compare(lim) == .orderedSame {
        (closed, edge) = ((end, geo), nil)
      }
      return true
    }
    return geo
  }
}
nonisolated struct MessageTextBlockSpan: Equatable {
  enum Kind: Equatable {
    case code
    case table(width: CGFloat)
  }
  var range: NSRange
  var indent: CGFloat
  var kind: Kind
  var header: NSRange?
  static func spans(in text: AttrStr) -> [Int: Self] {
    var spans: [Int: Self] = [:]
    for (rng, mark) in text.collect(.messageBlock, { $0 as? MTMark }) {
      let kind: Kind
      switch mark.role {
      case .codeHeader, .codeLine: kind = .code
      case .tableRow(_, _, let wid): kind = .table(width: wid)
      case .tableToolbar, .rule: continue
      }
      if let span = spans[mark.block] {
        spans[mark.block]?.range = NSUnionRange(span.range, rng)
      } else {
        spans[mark.block] = Self(range: rng, indent: mark.indent, kind: kind)
      }
      if case .codeHeader = mark.role { spans[mark.block]?.header = rng }
    }
    return spans
  }
  func overflows(width: CGFloat, wraps: Bool) -> Bool {
    if case .table(let tblW) = kind { tblW > width - indent + 0.5 } else { !wraps }
  }
}
nonisolated extension NSMutableAttributedString {
  func unwrapParagraphStyles(in range: NSRange, shiftedBy shift: CGFloat = 0) {
    var styles: [(NSRange, NSParagraphStyle)] = []
    unsafe enumerateAttribute(.paragraphStyle, in: range) { val, run, _ in
      if let style = val as? NSParagraphStyle { styles.append((run, style)) }
    }
    for (run, style) in styles {
      addAttribute(.paragraphStyle, value: style.unwrapped(shiftedBy: shift), range: run)
    }
  }
}
nonisolated extension NSAttributedString {
  func overflowText(in range: NSRange, indent: CGFloat) -> AttrStr {
    var rng = range
    if rng.length > 0, attributedSubstring(from: nsRange(NSMaxRange(rng) - 1, 1)).string == "\n" {
      rng.length -= 1
    }
    let piece = MutAttrStr(attributedString: attributedSubstring(from: rng))
    piece.unwrapParagraphStyles(in: piece.fullRange, shiftedBy: indent)
    return piece
  }
}
nonisolated extension NSParagraphStyle {
  func unwrapped(shiftedBy shift: CGFloat = 0) -> NSParagraphStyle {
    guard let style = mutableCopy() as? MutPara else { return self }
    (style.headIndent, style.firstLineHeadIndent) = (
      style.headIndent - shift, style.firstLineHeadIndent - shift
    )
    (style.tailIndent, style.lineBreakMode) = (0, .byClipping)
    style.tabStops = tabStops.map {
      .init(textAlignment: $0.alignment, location: $0.location - shift, options: $0.options)
    }
    return style
  }
}
#if os(macOS)
  final class MessageTextOverflowView: InnerScrollView {
    let textView = MessageTextKitView(usingTextLayoutManager: true)
    private(set) var contentWidth: CGFloat = 0
    private let trailingPadding: CGFloat
    var copyFileCitation: (@MainActor (String) -> Void)?
    init(text: AttrStr, palette: MTPalette, trailingPadding: CGFloat, minimumWidth: CGFloat = 0) {
      self.trailingPadding = trailingPadding
      super.init(frame: .zero)
      (drawsBackground, contentView.drawsBackground, autohidesScrollers) = (false, false, true)
      (hasVerticalScroller, hasHorizontalScroller) = (false, true)
      (verticalScrollElasticity, horizontalScrollElasticity) = (.none, .allowed)
      textView.configureForMessage(palette: palette)
      textView.textLayoutManager?.textContainer?.configureForMessageText(width: 100_000)
      textView.textContentStorage?.textStorage?.setAttributedString(text)
      textView.linkAt = { [weak self] pos in self?.link(at: pos) }
      let cits = MsgDoc.citations(in: text)
      if !cits.isEmpty {
        textView.fileMenu = { [weak self] pos in
          guard let layout = self?.textView.textLayoutManager, let copy = self?.copyFileCitation
          else { return nil }
          return MTRaster.fileMenu(in: cits, at: pos, layout: layout, copy: copy)
        }
      }
      documentView = textView
      var wid: CGFloat = 0
      if let layout = textView.textLayoutManager {
        _ = layout.enumerateTextLayoutFragments(
          from: layout.documentRange.location, options: [.ensuresLayout]
        ) { frag in
          for line in frag.textLineFragments {
            wid = max(wid, frag.layoutFragmentFrame.minX + line.typographicBounds.maxX)
          }
          return true
        }
      }
      contentWidth = max(minimumWidth, (wid + trailingPadding).rounded(.up))
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    func fit() {
      let size = cgSize(max(bounds.width, contentWidth), bounds.height)
      if textView.frame.size != size { textView.frame = CGRect(origin: .zero, size: size) }
    }
    override func layout() {
      super.layout()
      fit()
    }
    private func link(at pos: CGPoint) -> URL? {
      guard let layout = textView.textLayoutManager,
        let text = textView.textContentStorage?.attributedString
      else { return nil }
      return MTRaster.areas(
        MsgDoc.links(in: text), in: layout, deduplicated: true, make: MessageTextLinkArea.init
      ).first { $0.rect.contains(pos) }?.url
    }
  }
  extension MessageTextContentView {
    func hideText(of blocks: Set<Int>) {
      guard blocks != hiddenBlocks, let store = textView.textContentStorage?.textStorage else {
        return
      }
      func restore(_ rng: NSRange) {
        unsafe document.text.enumerateAttributes(in: rng) { attrs, run, _ in
          store.setAttributes(attrs, range: run)
        }
      }
      store.beginEditing()
      for blk in hiddenBlocks.subtracting(blocks) {
        if let span = spans[blk] { restore(span.range) }
      }
      for blk in blocks.subtracting(hiddenBlocks) {
        guard let span = spans[blk] else { continue }
        store.addAttribute(.foregroundColor, value: NSColor.clear, range: span.range)
        store.removeAttribute(.backgroundColor, range: span.range)
        store.removeAttribute(.link, range: span.range)
        guard case .code = span.kind else { continue }
        store.unwrapParagraphStyles(in: span.range)
        if let hdr = span.header { restore(hdr) }
      }
      store.endEditing()
      hiddenBlocks = blocks
    }
    func placeOverflows(_ blocks: Set<Int>, collector: MTCollector, width: CGFloat) {
      for blk in overflows.keys where !blocks.contains(blk) {
        overflows.removeValue(forKey: blk)?.removeFromSuperview()
      }
      for blk in blocks.sorted() {
        guard let span = spans[blk], let frame = collector.frame(of: blk) else { continue }
        let view =
          overflows[blk]
          ?? {
            let text = MutAttrStr(
              attributedString: document.text.overflowText(in: span.range, indent: span.indent))
            if let hdr = span.header {
              text.addAttribute(
                .foregroundColor, value: NSColor.clear, range: nsRange(0, hdr.length))
            }
            let (pad, minW): (CGFloat, CGFloat) =
              if case .table(let tblW) = span.kind { (0, tblW) } else { (MTMetrics.codePadding, 0) }
            let made = MessageTextOverflowView(
              text: text, palette: document.palette, trailingPadding: pad, minimumWidth: minW)
            (made.copyFileCitation, made.textView.delegate) = (copyFileCitation, self)
            addSubview(made, positioned: .above, relativeTo: textView)
            return made
          }()
        overflows[blk] = view
        view.place(
          x: span.indent, y: frame.minY + document.topInset, width: max(0, width - span.indent),
          height: frame.height)
        view.fit()
      }
    }
  }
#endif
