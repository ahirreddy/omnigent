import OmnigentCoreFFI
import OmnigentPlatform
import QuartzCore

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

nonisolated struct MessageTableColors: Hashable, Sendable {
  let card: NativeColor
  let grid: NativeColor
  let header: NativeColor
  let border: NativeColor

  @MainActor init(environment: NativeViewContext) {
    let palette = environment.omnigentTheme.palette(for: environment.colorScheme)
    let canvas =
      palette.canvas
      ?? (environment.colorScheme == .dark ? NativeColor(white: 0.08, alpha: 1) : .white)
    grid = canvas.resolved(in: environment)
    card = (palette.sidebarTint ?? ThemeColor.surface.resolve(in: environment)).resolved(
      in: environment)
    header = ThemeColor.userBubble.opacity(0.8).resolve(in: environment)
    border = ThemeColor.border.resolve(in: environment)
  }
}

nonisolated struct MessageTableBackdrop: Equatable {
  var frame: CGRect
  let gridTop: CGFloat
  var headerBottom: CGFloat
  let colors: MessageTableColors

  var grid: CGRect {
    let padding = MessageTextMetrics.small
    return CGRect(
      x: frame.minX + padding, y: gridTop, width: max(0, frame.width - 2 * padding),
      height: max(0, frame.maxY - padding - gridTop))
  }

  func draw(in context: CGContext) {
    func panel(_ rect: CGRect, radius: CGFloat, fill: NativeColor, header: Bool) {
      guard rect.width > 1, rect.height > 1 else { return }
      let outline = unsafe CGPath(
        roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), cornerWidth: radius - 0.5,
        cornerHeight: radius - 0.5, transform: nil)
      context.saveGState()
      context.addPath(outline)
      context.clip()
      context.setFillColor(fill.cgColor)
      context.fill(rect)
      if header {
        context.setFillColor(colors.header.cgColor)
        context.fill(
          CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: headerBottom - rect.minY))
      }
      context.restoreGState()
      context.setStrokeColor(colors.border.cgColor)
      context.setLineWidth(1)
      context.addPath(outline)
      context.strokePath()
    }
    panel(frame, radius: MessageTextMetrics.tableCardRadius, fill: colors.card, header: false)
    panel(grid, radius: MessageTextMetrics.tableGridRadius, fill: colors.grid, header: true)
  }

  fileprivate func layer() -> CALayer {
    let layer = CALayer()
    layer.frame = frame
    layer.cornerRadius = MessageTextMetrics.tableCardRadius
    layer.backgroundColor = colors.card.cgColor
    layer.borderColor = colors.border.cgColor
    layer.borderWidth = 1
    let grid = CALayer()
    grid.frame = self.grid.offsetBy(dx: -frame.minX, dy: -frame.minY)
    grid.cornerRadius = MessageTextMetrics.tableGridRadius
    grid.masksToBounds = true
    grid.borderWidth = 1
    grid.borderColor = colors.border.cgColor
    grid.backgroundColor = colors.grid.cgColor
    let header = CALayer()
    header.frame = CGRect(x: 0, y: 0, width: grid.bounds.width, height: headerBottom - gridTop)
    header.backgroundColor = colors.header.cgColor
    grid.addSublayer(header)
    layer.addSublayer(grid)
    return layer
  }
}

nonisolated enum MessageTextMetrics {
  static let extraSmall: CGFloat = 4
  static let small: CGFloat = 8
  static let medium: CGFloat = 12
  static let large: CGFloat = 16
  static let extraLarge: CGFloat = 24
  static let tableRowPadding = small
  static let tableCardRadius: CGFloat = 8
  static let tableGridRadius: CGFloat = 6
  static let codeHeaderHeight = controlTarget + 2 * extraSmall
  static let codePadding = large
  static let tableControlsHeight = controlTarget
  static let tableButtonWidth = 3 * controlTarget + 2 * extraSmall
  static let quoteBarWidth: CGFloat = 3
}

nonisolated enum MessageTextShape: Equatable {
  case codeBlock(CGRect)
  case table(MessageTableBackdrop)
  case fill(CGRect, Fill)
  case image(CGImage, CGRect)

  enum Fill: Equatable, Sendable { case separator, border, hover, quoteBar }

  @MainActor func layer(palette: MessageTextPalette) -> CALayer {
    let layer = CALayer()
    switch self {
    case .codeBlock(let rect):
      layer.frame = rect
      layer.backgroundColor = palette.codeSurface.cgColor
      layer.cornerRadius = Theme.Radius.large
      layer.cornerCurve = .continuous
      layer.masksToBounds = true
      layer.borderWidth = 1
      layer.borderColor = palette.border.cgColor
      let header = CALayer()
      header.frame = CGRect(
        x: 0, y: 0, width: rect.width, height: MessageTextBuilder.codeHeaderHeight)
      header.backgroundColor = palette.hover.cgColor
      let rule = CALayer()
      rule.frame = CGRect(
        x: 0, y: MessageTextBuilder.codeHeaderHeight, width: rect.width, height: 1)
      rule.backgroundColor = palette.separator.cgColor
      layer.sublayers = [header, rule]
    case .table(let table): return table.layer()
    case .image(let image, let rect):
      layer.frame = rect
      layer.contents = image
    case .fill(let rect, let fill):
      layer.frame = rect
      switch fill {
      case .separator: layer.backgroundColor = palette.separator.cgColor
      case .border: layer.backgroundColor = palette.border.cgColor
      case .hover: layer.backgroundColor = palette.hover.cgColor
      case .quoteBar:
        layer.backgroundColor = palette.tertiary.cgColor
        layer.cornerRadius = 1.5
      }
    }
    return layer
  }
}

nonisolated struct MessageTextLayerCollector {
  private struct QuoteSpan {
    var leading: CGFloat
    var top: CGFloat
    var bottom: CGFloat
  }

  let width: CGFloat
  private var codeBlocks: [Int: CGRect] = [:]
  private var quoteBars: [Int: QuoteSpan] = [:]
  private var fills: [MessageTextShape] = []
  private var images: [MessageTextShape] = []
  private(set) var chromeFrames: [Int: CGRect] = [:]
  private var tables: [Int: CGRect] = [:]
  private var tableBackdrops: [Int: MessageTableBackdrop] = [:]
  private(set) var bottom: CGFloat = 0

  init(width: CGFloat) { self.width = width }

  var shapes: [MessageTextShape] {
    codeBlocks.keys.sorted().compactMap { codeBlocks[$0].map(MessageTextShape.codeBlock) }
      + quoteBars.keys.sorted().compactMap { id in
        quoteBars[id].map {
          .fill(
            CGRect(
              x: $0.leading, y: $0.top, width: MessageTextMetrics.quoteBarWidth,
              height: $0.bottom - $0.top),
            .quoteBar)
        }
      }
      + tableBackdrops.keys.sorted().compactMap { tableBackdrops[$0].map(MessageTextShape.table) }
      + fills + images
  }

  mutating func add(_ fragment: NSTextLayoutFragment) {
    guard let paragraph = fragment.textElement as? NSTextParagraph,
      let first = fragment.textLineFragments.first, let last = fragment.textLineFragments.last
    else { return }
    let string = paragraph.attributedString
    guard string.length > 0 else { return }
    let style =
      unsafe string.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
    let mark =
      unsafe string.attribute(.messageBlock, at: 0, effectiveRange: nil) as? MessageBlockMark
    let quotes =
      unsafe string.attribute(.messageQuotes, at: 0, effectiveRange: nil) as? MessageQuoteMarks
    let origin = fragment.layoutFragmentFrame.origin
    let top = origin.y + first.typographicBounds.minY
    let lineHeight = style.map { $0.minimumLineHeight + $0.lineSpacing } ?? 0
    var bottom = max(
      origin.y + last.typographicBounds.maxY + (style?.lineSpacing ?? 0),
      origin.y + last.typographicBounds.minY + lineHeight)
    self.bottom = max(self.bottom, bottom)
    addMath(in: fragment, string: string)
    guard mark != nil || quotes != nil else { return }
    if let mark { bottom = place(mark, top: top, bottom: bottom) }
    for bar in quotes?.bars ?? [] {
      quoteBars[bar.id] = QuoteSpan(
        leading: bar.leading, top: quoteBars[bar.id]?.top ?? top, bottom: bottom)
    }
    self.bottom = max(self.bottom, bottom)
  }

  func frame(of block: Int) -> CGRect? { codeBlocks[block] ?? tables[block] }

  private mutating func addMath(in fragment: NSTextLayoutFragment, string: NSAttributedString) {
    let origin = fragment.layoutFragmentFrame.origin
    let lines = fragment.textLineFragments
    var found: [MessageTextShape] = []
    unsafe string.enumerateAttribute(.messageMath, in: NSRange(location: 0, length: string.length))
    {
      value, range, _ in
      guard let math = value as? MessageMathMark,
        let line = lines.first(where: { NSLocationInRange(range.location, $0.characterRange) })
      else { return }
      let bounds = line.typographicBounds
      let baseline = origin.y + bounds.minY + line.glyphOrigin.y
      let leading = origin.x + bounds.minX + line.locationForCharacter(at: range.location).x
      found.append(
        .image(
          math.image,
          CGRect(
            x: leading, y: baseline - math.baseline, width: math.size.width,
            height: math.size.height)))
    }
    images += found
  }

  private mutating func place(_ mark: MessageBlockMark, top: CGFloat, bottom: CGFloat) -> CGFloat {
    let span = width - mark.indent
    switch mark.role {
    case .codeHeader:
      codeBlocks[mark.block] = CGRect(x: mark.indent, y: top, width: span, height: bottom - top)
      chromeFrames[mark.block] = CGRect(
        x: mark.indent, y: top, width: span, height: MessageTextMetrics.codeHeaderHeight)
      return bottom
    case .codeLine(let isLast):
      let end = bottom + (isLast ? MessageTextMetrics.codePadding : 0)
      if let block = codeBlocks[mark.block] {
        codeBlocks[mark.block] = CGRect(
          x: block.minX, y: block.minY, width: block.width, height: end - block.minY)
      }
      return end
    case .rule:
      fills.append(
        .fill(
          CGRect(x: mark.indent, y: ((top + bottom) / 2).rounded(.down), width: span, height: 1),
          .separator))
      return bottom
    case .tableToolbar(let colors, let rightToLeft):
      let padding = MessageTextMetrics.small
      let toolbarWidth = min(max(0, span - 2 * padding), MessageTextMetrics.tableButtonWidth)
      let toolbar = CGRect(
        x: rightToLeft ? mark.indent + padding : width - padding - toolbarWidth, y: top + padding,
        width: toolbarWidth, height: MessageTextMetrics.tableControlsHeight)
      chromeFrames[mark.block] = toolbar
      tableBackdrops[mark.block] = MessageTableBackdrop(
        frame: CGRect(x: mark.indent, y: top, width: span, height: 0),
        gridTop: toolbar.maxY + padding, headerBottom: bottom, colors: colors)
      return bottom
    case .tableRow(let isHeader, let isLast, _):
      let below = bottom + MessageTextMetrics.tableRowPadding
      let start = isHeader ? top : tables[mark.block]?.minY ?? top
      tables[mark.block] = CGRect(x: mark.indent, y: start, width: span, height: below - start)
      let padding = MessageTextMetrics.small
      if isHeader { tableBackdrops[mark.block]?.headerBottom = below }
      if isLast, let top = tableBackdrops[mark.block]?.frame.minY {
        let end = below + padding
        tableBackdrops[mark.block]?.frame.size.height = end - top
        return end
      }
      fills.append(
        .fill(
          CGRect(x: mark.indent + padding, y: below, width: max(0, span - 2 * padding), height: 1),
          .border))
      return below + 1
    }
  }
}

final class MessageTextLayersView: NativeView {
  private var style: MessageTextStyle?
  private(set) var shapes: [MessageTextShape] = []

  init() {
    super.init(frame: .zero)
    setupBackingLayer()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  func show(_ shapes: [MessageTextShape], palette: MessageTextPalette) {
    guard shapes != self.shapes || palette.style != style else { return }
    style = palette.style
    self.shapes = shapes
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    backingRootLayer?.sublayers = shapes.map { $0.layer(palette: palette) }
    CATransaction.commit()
  }
}

struct MessageTextFragmentFit {
  struct Geometry {
    var collector: MessageTextLayerCollector
    var height: CGFloat = 0
    var usedWidth: CGFloat = 0

    mutating func add(_ fragment: NSTextLayoutFragment) {
      let frame = fragment.layoutFragmentFrame
      height = max(height, frame.maxY)
      for line in fragment.textLineFragments {
        usedWidth = max(usedWidth, frame.minX + line.typographicBounds.maxX)
      }
      collector.add(fragment)
    }
  }

  private final class ClosedParagraphs {
    let end: Int
    let geometry: Geometry
    init(end: Int, geometry: Geometry) {
      self.end = end
      self.geometry = geometry
    }
  }

  private var closed: ClosedParagraphs?
  private(set) var measuredFrom = 0

  mutating func keep(through unchanged: Int) {
    if let closed, closed.end > unchanged { self.closed = nil }
  }

  mutating func measure(_ manager: NSTextLayoutManager, width: CGFloat, closedThrough end: Int)
    -> Geometry
  {
    let start = manager.documentRange.location
    var from = start
    var geometry = Geometry(collector: MessageTextLayerCollector(width: width))
    measuredFrom = 0
    if let closed, closed.geometry.collector.width == width, closed.end <= end,
      let location = manager.textContentManager?.location(start, offsetBy: closed.end)
    {
      from = location
      measuredFrom = closed.end
      geometry = closed.geometry
    } else {
      closed = nil
    }
    var boundary =
      end > measuredFrom ? manager.textContentManager?.location(start, offsetBy: end) : nil
    _ = manager.enumerateTextLayoutFragments(from: from, options: [.ensuresLayout]) { fragment in
      geometry.add(fragment)
      if let edge = boundary, fragment.rangeInElement.endLocation.compare(edge) == .orderedSame {
        closed = ClosedParagraphs(end: end, geometry: geometry)
        boundary = nil
      }
      return true
    }
    return geometry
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

  static func spans(in text: NSAttributedString) -> [Int: Self] {
    var spans: [Int: Self] = [:]
    unsafe text.enumerateAttribute(.messageBlock, in: NSRange(location: 0, length: text.length)) {
      value, range, _ in
      guard let mark = value as? MessageBlockMark else { return }
      let kind: Kind
      switch mark.role {
      case .codeHeader, .codeLine: kind = .code
      case .tableRow(_, _, let width): kind = .table(width: width)
      case .tableToolbar, .rule: return
      }
      if let span = spans[mark.block] {
        spans[mark.block]?.range = NSUnionRange(span.range, range)
      } else {
        spans[mark.block] = Self(range: range, indent: mark.indent, kind: kind)
      }
      if case .codeHeader = mark.role { spans[mark.block]?.header = range }
    }
    return spans
  }

  func overflows(width: CGFloat, wraps: Bool) -> Bool {
    switch kind {
    case .code: !wraps
    case .table(let tableWidth): tableWidth > width - indent + 0.5
    }
  }
}

nonisolated extension NSAttributedString {
  func overflowText(in range: NSRange, indent: CGFloat) -> NSAttributedString {
    var range = range
    let last = NSRange(location: NSMaxRange(range) - 1, length: 1)
    if range.length > 0, attributedSubstring(from: last).string == "\n" { range.length -= 1 }
    let piece = NSMutableAttributedString(attributedString: attributedSubstring(from: range))
    var styles: [(NSRange, NSParagraphStyle)] = []
    unsafe piece.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: piece.length))
    {
      value, run, _ in if let style = value as? NSParagraphStyle { styles.append((run, style)) }
    }
    for (run, style) in styles {
      piece.addAttribute(.paragraphStyle, value: style.unwrapped(shiftedBy: indent), range: run)
    }
    return piece
  }
}

nonisolated extension NSParagraphStyle {
  func unwrapped(shiftedBy shift: CGFloat = 0) -> NSParagraphStyle {
    guard let style = mutableCopy() as? NSMutableParagraphStyle else { return self }
    style.headIndent -= shift
    style.firstLineHeadIndent -= shift
    style.tailIndent = 0
    style.lineBreakMode = .byClipping
    style.tabStops = tabStops.map {
      NSTextTab(textAlignment: $0.alignment, location: $0.location - shift, options: $0.options)
    }
    return style
  }
}

#if os(macOS)
  nonisolated extension MessageTextMetrics { static let controlTarget: CGFloat = 28 }

  extension MessageTextLayersView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    fileprivate var backingRootLayer: CALayer? { layer }
    fileprivate func setupBackingLayer() {
      let root = CALayer()
      root.isGeometryFlipped = true
      layer = root
      wantsLayer = true
    }
  }

  final class MessageTextOverflowView: InnerScrollView {
    let textView: MessageTextKitView
    private(set) var contentWidth: CGFloat = 0
    private let trailingPadding: CGFloat
    var copyFileCitation: (@MainActor (String) -> Void)?

    init(
      text: NSAttributedString, palette: MessageTextPalette, trailingPadding: CGFloat,
      minimumWidth: CGFloat = 0
    ) {
      self.trailingPadding = trailingPadding
      textView = MessageTextKitView(usingTextLayoutManager: true)
      super.init(frame: .zero)
      drawsBackground = false
      contentView.drawsBackground = false
      hasVerticalScroller = false
      hasHorizontalScroller = true
      autohidesScrollers = true
      verticalScrollElasticity = .none
      horizontalScrollElasticity = .allowed
      textView.configureForMessage(palette: palette)
      textView.isHorizontallyResizable = false
      if let container = textView.textLayoutManager?.textContainer {
        container.lineFragmentPadding = 0
        container.widthTracksTextView = false
        container.heightTracksTextView = false
        container.size = CGSize(width: 100_000, height: MessageTextPreparedLayout.unlimitedHeight)
      }
      textView.textContentStorage?.textStorage?.setAttributedString(text)
      textView.linkAt = { [weak self] point in self?.link(at: point) }
      let citations = MessageTextDocument.citations(in: text)
      if !citations.isEmpty {
        textView.fileMenu = { [weak self] point in
          guard let layout = self?.textView.textLayoutManager, let copy = self?.copyFileCitation
          else { return nil }
          let areas = MessageTextRaster.areas(citations, in: layout, make: MessageTextFileArea.init)
          guard let path = areas.first(where: { $0.rect.contains(point) })?.path else { return nil }
          return FileCitationMenu.menu { copy(path) }
        }
      }
      documentView = textView
      contentWidth = max(minimumWidth, measuredWidth())
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func measuredWidth() -> CGFloat {
      guard let layout = textView.textLayoutManager else { return 0 }
      var width: CGFloat = 0
      _ = layout.enumerateTextLayoutFragments(
        from: layout.documentRange.location, options: [.ensuresLayout]
      ) {
        fragment in
        for line in fragment.textLineFragments {
          width = max(width, fragment.layoutFragmentFrame.minX + line.typographicBounds.maxX)
        }
        return true
      }
      return (width + trailingPadding).rounded(.up)
    }

    func fit() {
      let size = CGSize(width: max(bounds.width, contentWidth), height: bounds.height)
      if textView.frame.size != size { textView.frame = CGRect(origin: .zero, size: size) }
    }

    override func layout() {
      super.layout()
      fit()
    }

    private func link(at point: CGPoint) -> URL? {
      guard let layout = textView.textLayoutManager,
        let text = textView.textContentStorage?.attributedString
      else {
        return nil
      }
      return MessageTextLinkRect.rects(in: layout, links: MessageTextDocument.links(in: text))
        .first { $0.rect.contains(point) }?.url
    }
  }

  extension MessageTextContentView {
    func hideText(of blocks: Set<Int>) {
      guard blocks != hiddenBlocks, let storage = textView.textContentStorage?.textStorage else {
        return
      }
      storage.beginEditing()
      for block in hiddenBlocks.subtracting(blocks) {
        guard let span = spans[block] else { continue }
        unsafe document.text.enumerateAttributes(in: span.range) { attributes, run, _ in
          storage.setAttributes(attributes, range: run)
        }
      }
      for block in blocks.subtracting(hiddenBlocks) {
        guard let span = spans[block] else { continue }
        storage.addAttribute(.foregroundColor, value: NSColor.clear, range: span.range)
        storage.removeAttribute(.backgroundColor, range: span.range)
        storage.removeAttribute(.link, range: span.range)
        guard case .code = span.kind else { continue }
        var styles: [(NSRange, NSParagraphStyle)] = []
        unsafe storage.enumerateAttribute(.paragraphStyle, in: span.range) { value, run, _ in
          if let style = value as? NSParagraphStyle { styles.append((run, style)) }
        }
        for (run, style) in styles {
          storage.addAttribute(.paragraphStyle, value: style.unwrapped(), range: run)
        }
        if let header = span.header {
          unsafe document.text.enumerateAttributes(in: header) { attributes, run, _ in
            storage.setAttributes(attributes, range: run)
          }
        }
      }
      storage.endEditing()
      hiddenBlocks = blocks
    }

    func placeOverflows(_ blocks: Set<Int>, collector: MessageTextLayerCollector, width: CGFloat) {
      for (block, view) in overflows where !blocks.contains(block) {
        view.removeFromSuperview()
        overflows[block] = nil
      }
      for block in blocks.sorted() {
        guard let span = spans[block], let frame = collector.frame(of: block) else { continue }
        let view = overflows[block] ?? makeOverflow(span)
        overflows[block] = view
        view.frame = CGRect(
          x: span.indent, y: frame.minY + document.topInset, width: max(0, width - span.indent),
          height: frame.height)
        view.fit()
      }
    }

    private func makeOverflow(_ span: MessageTextBlockSpan) -> MessageTextOverflowView {
      let text = NSMutableAttributedString(
        attributedString: document.text.overflowText(in: span.range, indent: span.indent))
      if let header = span.header {
        text.addAttribute(
          .foregroundColor, value: NSColor.clear, range: NSRange(location: 0, length: header.length)
        )
      }
      let view: MessageTextOverflowView =
        switch span.kind {
        case .code:
          MessageTextOverflowView(
            text: text, palette: document.palette, trailingPadding: MessageTextBuilder.codePadding)
        case .table(let width):
          MessageTextOverflowView(
            text: text, palette: document.palette, trailingPadding: 0, minimumWidth: width)
        }
      view.copyFileCitation = copyFileCitation
      view.textView.delegate = self
      addSubview(view, positioned: .above, relativeTo: textView)
      return view
    }
  }
#else
  nonisolated extension MessageTextMetrics { static let controlTarget: CGFloat = 44 }

  extension MessageTextLayersView {
    fileprivate var backingRootLayer: CALayer? { layer }
    fileprivate func setupBackingLayer() {
      isUserInteractionEnabled = false
      accessibilityElementsHidden = true
    }
  }
#endif
