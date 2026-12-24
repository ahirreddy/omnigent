import OmnigentCoreFFI
import OmnigentPlatform
import QuartzCore

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Theme roles used by the chat table's toolbar, grid, and shaded header.
nonisolated struct MessageTableColors: Hashable, Sendable {
  let card: NativeColor
  let grid: NativeColor
  let header: NativeColor
  let border: NativeColor

  @MainActor init(environment: NativeViewContext) {
    let palette = environment.omnigentTheme.palette(for: environment.colorScheme)
    let dark = environment.colorScheme == .dark
    let canvas = palette.canvas ?? (dark ? NativeColor(white: 0.08, alpha: 1) : .white)
    grid = canvas.resolved(in: environment)
    card = (palette.sidebarTint ?? ThemeColor.surface.resolve(in: environment))
      .resolved(in: environment)
    header = ThemeColor.userBubble.opacity(0.8).resolve(in: environment)
    border = ThemeColor.border.resolve(in: environment)
  }
}

/// Shared geometry for the live text layer and the cached transcript drawing.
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
}

// How a laid-out run is read for the layers drawn with it: shared by the Mac's text views and
// the drawn-ahead (raster) runs, on and off the main actor.

/// The design system's metrics the builder sets text with, as constants it can read off the
/// main actor; a test checks they match `Theme`'s.
nonisolated enum MessageTextMetrics {
  /// `Theme.Control.target`.
  #if os(macOS)
    static let controlTarget: CGFloat = 28
  #else
    static let controlTarget: CGFloat = 44
  #endif
  /// `Theme.Spacing`.
  static let extraSmall: CGFloat = 4
  static let small: CGFloat = 8
  static let medium: CGFloat = 12
  static let large: CGFloat = 16
  static let extraLarge: CGFloat = 24
  /// `MarkdownTableView.rowPadding`.
  static let tableRowPadding = small
  static let tableCardRadius: CGFloat = 8
  static let tableGridRadius: CGFloat = 6
  /// A code block's header band: a control's height and the padding around it, then a rule.
  static let codeHeaderHeight = controlTarget + 2 * extraSmall
  /// Inside a code block, around its code.
  static let codePadding = large
  /// Height of the native table toolbar.
  static let tableControlsHeight = controlTarget
  static let tableButtonWidth = 3 * controlTarget + 2 * extraSmall
  static let quoteBarWidth: CGFloat = 3
}

/// What the layers behind the text draw.
nonisolated enum MessageTextShape: Equatable {
  /// A code block: its rounded surface, header band and the rule under the header.
  case codeBlock(CGRect)
  case table(MessageTableBackdrop)
  /// A rule, a table's rule or a quote's bar.
  case fill(CGRect, Fill)
  /// Typeset inline math, over its clear attachment.
  case image(CGImage, CGRect)

  enum Fill: Equatable, Sendable {
    case separator
    case border
    case hover
    case quoteBar
  }
}

/// Reads where a laid-out document's marked paragraphs landed: the code blocks, rules, table
/// rules, quote bars and typeset math to draw, and where each control goes.
nonisolated struct MessageTextLayerCollector {
  let width: CGFloat
  private var codeBlocks: [Int: CGRect] = [:]
  /// Each quote's bar so far.
  private var quoteBars: [Int: QuoteSpan] = [:]

  /// A quote bar's leading edge and how far down it reaches.
  private struct QuoteSpan {
    var leading: CGFloat
    var top: CGFloat
    var bottom: CGFloat
  }
  private var fills: [MessageTextShape] = []
  private var images: [MessageTextShape] = []
  private(set) var chromeFrames: [Int: CGRect] = [:]
  /// Each table's rows, from the header's line to under the last row.
  private var tables: [Int: CGRect] = [:]
  private var tableBackdrops: [Int: MessageTableBackdrop] = [:]
  /// The lowest point any layer or control reaches.
  private(set) var bottom: CGFloat = 0

  init(width: CGFloat) {
    self.width = width
  }

  var shapes: [MessageTextShape] {
    codeBlocks.keys.sorted().compactMap { codeBlocks[$0].map(MessageTextShape.codeBlock) }
      + quoteBars.keys.sorted().compactMap { id in
        quoteBars[id].map { bar in
          .fill(
            CGRect(
              x: bar.leading, y: bar.top, width: MessageTextMetrics.quoteBarWidth,
              height: bar.bottom - bar.top), .quoteBar)
        }
      } + tableBackdrops.keys.sorted().compactMap { tableBackdrops[$0].map(MessageTextShape.table) }
      + fills + images
  }

  mutating func add(_ fragment: NSTextLayoutFragment) {
    guard let paragraph = fragment.textElement as? NSTextParagraph,
      let first = fragment.textLineFragments.first, let last = fragment.textLineFragments.last
    else { return }
    let string = paragraph.attributedString
    guard string.length > 0 else { return }
    // Nothing reads the effective ranges back.
    let style =
      unsafe string.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
    let mark =
      unsafe string.attribute(.messageBlock, at: 0, effectiveRange: nil) as? MessageBlockMark
    let quotes =
      unsafe string.attribute(.messageQuotes, at: 0, effectiveRange: nil) as? MessageQuoteMarks
    let origin = fragment.layoutFragmentFrame.origin
    let top = origin.y + first.typographicBounds.minY
    // Include the spacing TextKit omits after the final line.
    let lineHeight = style.map { $0.minimumLineHeight + $0.lineSpacing } ?? 0
    let lastTop = origin.y + last.typographicBounds.minY
    var bottom = max(
      origin.y + last.typographicBounds.maxY + (style?.lineSpacing ?? 0), lastTop + lineHeight)
    self.bottom = max(self.bottom, bottom)
    addMath(in: fragment, string: string)
    guard mark != nil || quotes != nil else { return }
    if let mark { bottom = place(mark, top: top, bottom: bottom) }
    for bar in quotes?.bars ?? [] {
      let start = quoteBars[bar.id]?.top ?? top
      quoteBars[bar.id] = QuoteSpan(leading: bar.leading, top: start, bottom: bottom)
    }
    self.bottom = max(self.bottom, bottom)
  }

  /// Where a code block or table landed: a code block from its header's top to its bottom, a
  /// table from its header row's line to under its last row.
  func frame(of block: Int) -> CGRect? {
    codeBlocks[block] ?? tables[block]
  }

  /// Each typeset math image, its baseline on its line's.
  private mutating func addMath(in fragment: NSTextLayoutFragment, string: NSAttributedString) {
    let origin = fragment.layoutFragmentFrame.origin
    let lines = fragment.textLineFragments
    var found: [MessageTextShape] = []
    // The block's third argument is AppKit's stop pointer, unused here.
    unsafe string.enumerateAttribute(
      .messageMath, in: NSRange(location: 0, length: string.length)
    ) { value, range, _ in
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

  /// Records a marked paragraph's layer and control; returns where its block ends below it.
  private mutating func place(_ mark: MessageBlockMark, top: CGFloat, bottom: CGFloat)
    -> CGFloat
  {
    let span = width - mark.indent
    switch mark.role {
    case .codeHeader:
      let header = CGRect(
        x: mark.indent, y: top, width: span, height: MessageTextMetrics.codeHeaderHeight)
      codeBlocks[mark.block] = CGRect(x: mark.indent, y: top, width: span, height: bottom - top)
      chromeFrames[mark.block] = header
      return bottom
    case .codeLine(let isLast):
      let end = bottom + (isLast ? MessageTextMetrics.codePadding : 0)
      if let block = codeBlocks[mark.block] {
        codeBlocks[mark.block] = CGRect(
          x: block.minX, y: block.minY, width: block.width, height: end - block.minY)
      }
      return end
    case .rule:
      let middle = ((top + bottom) / 2).rounded(.down)
      fills.append(.fill(CGRect(x: mark.indent, y: middle, width: span, height: 1), .separator))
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

// The shapes and how they are collected are in `MessageTextLayout.swift`, shared with drawn runs.

extension MessageTextShape {
  /// The shape as a Core Animation layer, in a flipped parent's coordinates.
  func layer(palette: MessageTextPalette) -> CALayer {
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
    case .table(let table):
      return table.layer()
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

extension MessageTableBackdrop {
  fileprivate func layer() -> CALayer {
    let layer = CALayer()
    layer.frame = self.frame
    layer.cornerRadius = MessageTextMetrics.tableCardRadius
    layer.backgroundColor = self.colors.card.cgColor
    layer.borderColor = self.colors.border.cgColor
    layer.borderWidth = 1
    let grid = CALayer()
    grid.frame = self.grid.offsetBy(dx: -self.frame.minX, dy: -self.frame.minY)
    grid.cornerRadius = MessageTextMetrics.tableGridRadius
    grid.masksToBounds = true
    grid.borderWidth = 1
    grid.borderColor = self.colors.border.cgColor
    grid.backgroundColor = self.colors.grid.cgColor
    let header = CALayer()
    header.frame = CGRect(
      x: 0, y: 0, width: grid.bounds.width, height: self.headerBottom - self.gridTop)
    header.backgroundColor = self.colors.header.cgColor
    grid.addSublayer(header)
    layer.addSublayer(grid)
    return layer
  }
}

/// The surfaces behind a message share the text container’s coordinates.
final class MessageTextLayersView: NativeView {
  #if os(macOS)
    private let root = CALayer()
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  #else
    private var root: CALayer { layer }
  #endif

  init() {
    super.init(frame: .zero)
    #if os(macOS)
      root.isGeometryFlipped = true
      layer = root
      wantsLayer = true
    #else
      isUserInteractionEnabled = false
      accessibilityElementsHidden = true
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) is not supported")
  }

  private var style: MessageTextStyle?
  /// The shapes drawn now, for tests.
  private(set) var shapes: [MessageTextShape] = []

  func show(_ shapes: [MessageTextShape], palette: MessageTextPalette) {
    guard shapes != self.shapes || palette.style != style else { return }
    style = palette.style
    self.shapes = shapes
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    root.sublayers = shapes.map { $0.layer(palette: palette) }
    CATransaction.commit()
  }
}

/// The measurements and drawing geometry through a closed paragraph of a streaming run.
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

  // Settled text views keep no collector. A stream owns one up to its last closed paragraph.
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

/// A code block's or table's paragraphs in a document's text: what drawing it in a copy that
/// scrolls sideways needs, when its code doesn't wrap or the table is wider than the column.
nonisolated struct MessageTextBlockSpan: Equatable {
  enum Kind: Equatable {
    case code
    /// A table, as wide as its columns and their gaps.
    case table(width: CGFloat)
  }

  var range: NSRange
  /// The block's leading edge.
  var indent: CGFloat
  var kind: Kind
  /// A code block's header line, whose label stays put while the code scrolls.
  var header: NSRange?

  /// Each code block's and table's span in `text`, by block.
  static func spans(in text: NSAttributedString) -> [Int: Self] {
    var spans: [Int: Self] = [:]
    // The block's third argument is AppKit's stop pointer, unused here.
    unsafe text.enumerateAttribute(
      .messageBlock, in: NSRange(location: 0, length: text.length)
    ) { value, range, _ in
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

  /// Whether the block is drawn by a copy that scrolls: code that doesn't wrap, or a table
  /// wider than the `width` it is laid out at.
  func overflows(width: CGFloat, wraps: Bool) -> Bool {
    switch kind {
    case .code: !wraps
    case .table(let tableWidth): tableWidth > width - indent + 0.5
    }
  }
}

nonisolated extension NSAttributedString {
  /// The paragraphs in `range` as a text of their own that never wraps, moved `indent` to the
  /// left: what a block that scrolls sideways shows.
  func overflowText(in range: NSRange, indent: CGFloat) -> NSAttributedString {
    var range = range
    // The last paragraph's break would add an empty line under it.
    let last = NSRange(location: NSMaxRange(range) - 1, length: 1)
    if range.length > 0, attributedSubstring(from: last).string == "\n" { range.length -= 1 }
    let piece = NSMutableAttributedString(attributedString: attributedSubstring(from: range))
    let whole = NSRange(location: 0, length: piece.length)
    var styles: [(NSRange, NSParagraphStyle)] = []
    // The block's third argument is AppKit's stop pointer, unused here.
    unsafe piece.enumerateAttribute(.paragraphStyle, in: whole) { value, run, _ in
      if let style = value as? NSParagraphStyle { styles.append((run, style)) }
    }
    for (run, style) in styles {
      piece.addAttribute(.paragraphStyle, value: style.unwrapped(shiftedBy: indent), range: run)
    }
    return piece
  }
}

nonisolated extension NSParagraphStyle {
  /// This style on lines that never wrap, its indents and tab stops moved `shift` to the left.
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
  /// Scrolls wide code or tables sideways and passes vertical scrolling to the transcript.
  final class MessageTextOverflowView: InnerScrollView {
    let textView: MessageTextKitView
    /// How wide the text is past its leading edge.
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
    required init?(coder: NSCoder) {
      fatalError("init(coder:) is not supported")
    }

    /// The text laid out, its widest line's trailing edge plus the block's padding.
    private func measuredWidth() -> CGFloat {
      guard let layout = textView.textLayoutManager else { return 0 }
      var width: CGFloat = 0
      _ = layout.enumerateTextLayoutFragments(
        from: layout.documentRange.location, options: [.ensuresLayout]
      ) { fragment in
        for line in fragment.textLineFragments {
          width = max(width, fragment.layoutFragmentFrame.minX + line.typographicBounds.maxX)
        }
        return true
      }
      return (width + trailingPadding).rounded(.up)
    }

    /// Sizes the text to the view's height and at least its width.
    func fit() {
      let size = CGSize(width: max(bounds.width, contentWidth), height: bounds.height)
      if textView.frame.size != size { textView.frame = CGRect(origin: .zero, size: size) }
    }

    override func layout() {
      super.layout()
      fit()
    }

    /// The link at `point`, in the text view's coordinates.
    private func link(at point: CGPoint) -> URL? {
      guard let layout = textView.textLayoutManager, let storage = textView.textContentStorage,
        let text = storage.attributedString
      else { return nil }
      return MessageTextLinkRect.rects(in: layout, links: MessageTextDocument.links(in: text))
        .first { $0.rect.contains(point) }?.url
    }
  }

  extension MessageTextContentView {
    /// Hides the text of `blocks`, which copies that scroll draw instead, and shows the rest's
    /// again. Hidden code doesn't wrap, so its lines keep the copy's height.
    func hideText(of blocks: Set<Int>) {
      guard blocks != hiddenBlocks, let storage = textView.textContentStorage?.textStorage else {
        return
      }
      storage.beginEditing()
      for block in hiddenBlocks.subtracting(blocks) {
        guard let span = spans[block] else { continue }
        // The block's third argument is AppKit's stop pointer, unused here.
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
        // The block's third argument is AppKit's stop pointer, unused here.
        unsafe storage.enumerateAttribute(.paragraphStyle, in: span.range) { value, run, _ in
          if let style = value as? NSParagraphStyle { styles.append((run, style)) }
        }
        for (run, style) in styles {
          storage.addAttribute(.paragraphStyle, value: style.unwrapped(), range: run)
        }
        // The header's label stays drawn here, over the code that scrolls.
        if let header = span.header {
          // The block's third argument is AppKit's stop pointer, unused here.
          unsafe document.text.enumerateAttributes(in: header) { attributes, run, _ in
            storage.setAttributes(attributes, range: run)
          }
        }
      }
      storage.endEditing()
      hiddenBlocks = blocks
    }

    /// Places a copy that scrolls over each of `blocks`, where its text landed.
    func placeOverflows(
      _ blocks: Set<Int>, collector: MessageTextLayerCollector, width: CGFloat
    ) {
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
      // The label stays put in the text below; the copy only keeps its line's room.
      if let header = span.header {
        text.addAttribute(
          .foregroundColor, value: NSColor.clear, range: NSRange(location: 0, length: header.length)
        )
      }
      let view: MessageTextOverflowView
      switch span.kind {
      case .code:
        view = MessageTextOverflowView(
          text: text, palette: document.palette, trailingPadding: MessageTextBuilder.codePadding)
      case .table(let width):
        view = MessageTextOverflowView(
          text: text, palette: document.palette, trailingPadding: 0, minimumWidth: width)
      }
      view.copyFileCitation = copyFileCitation
      view.textView.delegate = self
      addSubview(view, positioned: .above, relativeTo: textView)
      return view
    }
  }
#endif
