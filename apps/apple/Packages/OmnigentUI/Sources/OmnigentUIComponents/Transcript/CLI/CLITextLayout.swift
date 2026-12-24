import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import Synchronization

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// What a CLI text draws beside its text, in its own coordinates: table rules and a prompt
/// quote's bar, and columns of markers (a quote's `>`s).
nonisolated enum CLITextDecoration: Equatable, Sendable {
  /// A rectangle filled with a color.
  case fill(CGRect, SRGB, opacity: Double)
  /// `glyph` on each line from the rectangle's top, on the text's pitch, cut off at its bottom.
  case markers(String, CGRect, SRGB)
  /// Where the reader acts on something, by id: a tool call, or "… +N lines" (``morePrefix``).
  case region(CGRect, String)

  /// The start of a region's id that opens what it names.
  static let morePrefix = "more:"
}

/// A table wider than the CLI column draws its rows and rules in a horizontal scroll view.
nonisolated struct CLITextOverflow: @unchecked Sendable {
  /// From the table's first line, at its leading edge, across the rest of the text's width.
  var frame: CGRect
  /// The rows, never wrapping, their leading edge at the frame's.
  var text: NSAttributedString
  /// The table's width past its leading edge.
  var contentWidth: CGFloat
  /// The rules under the rows, in the frame's coordinates.
  var rules: [CLITextDecoration]
}

/// Text, dimensions and decorations shared by raster and live views of one CLI block.
nonisolated final class CLITextDocument: @unchecked Sendable {
  let text: MessageTextDocument
  let width: CGFloat
  let height: CGFloat
  /// The width at which all lines fit naturally and the document can follow a changing column.
  let unwrappedWidth: CGFloat?
  let decorations: [CLITextDecoration]
  /// Tables wider than the text, which scroll sideways.
  let overflows: [CLITextOverflow]
  /// What each region reads as, by its id (``CLITextBuild/labels``).
  let regionLabels: [String: String]

  init(
    text: MessageTextDocument, width: CGFloat, height: CGFloat,
    unwrappedWidth: CGFloat?, decorations: [CLITextDecoration], overflows: [CLITextOverflow] = [],
    regionLabels: [String: String] = [:]
  ) {
    self.text = text
    self.width = width
    self.height = height
    self.unwrappedWidth = unwrappedWidth
    self.decorations = decorations
    self.overflows = overflows
    self.regionLabels = regionLabels
  }

  /// Builds `spec` in `style` and lays it out `width` wide.
  static func make(
    _ spec: CLITextSpec, style: CLITextStyle, width: CGFloat, palette: MessageTextPalette
  ) -> CLITextDocument {
    let build = CLITextBuilder.build(spec, style: style)
    let laidOut = CLITextLayout.layOut(build, width: width, metrics: style.metrics)
    let document = MessageTextDocument(
      text: laidOut.text, palette: palette, chrome: [:], hasWideBlocks: false,
      topInset: laidOut.topInset)
    return CLITextDocument(
      text: document, width: width, height: laidOut.height, unwrappedWidth: laidOut.unwrappedWidth,
      decorations: laidOut.decorations,
      overflows: laidOut.overflows, regionLabels: build.labels)
  }
}

/// Which CLI text a document lays out, in which style, at which width.
nonisolated struct CLITextKey: Hashable, Sendable {
  var spec: CLITextSpec
  var style: CLITextStyle
  var width: CGFloat
}

/// Built CLI documents, shared by the cells and the prewarm that builds them off the main actor.
nonisolated final class CLITextDocuments: Sendable {
  static let shared = CLITextDocuments(limit: 1024)

  private struct State {
    var entries: BoundedCache<CLITextKey, CLITextDocument>
    /// The style the last document was asked for in.
    var style: CLITextStyle?
  }

  private let state: Mutex<State>

  init(limit: Int) {
    state = Mutex(State(entries: BoundedCache(limit: limit)))
  }

  /// The document built for `key`, if one was.
  func cached(_ key: CLITextKey) -> CLITextDocument? {
    state.withLock { $0.entries.cached(key) }
  }

  /// The document for `key`, built now on a miss. A new style lets the old one's go.
  func document(for key: CLITextKey, palette: MessageTextPalette) -> CLITextDocument {
    if let cached = cached(key) { return cached }
    let built = CLITextDocument.make(key.spec, style: key.style, width: key.width, palette: palette)
    store(built, for: key)
    return cached(key) ?? built
  }

  func store(_ document: CLITextDocument, for key: CLITextKey) {
    state.withLock { state in
      if let style = state.style, style != key.style {
        state.entries.removeAll { kept, _ in kept.style != key.style }
      }
      state.style = key.style
      state.entries.store(document, for: key)
    }
  }

  /// Documents kept, for tests.
  var count: Int { state.withLock { $0.entries.count } }
}

/// TextKit counts the lines once. The layout places each text and its decorations at the
/// same offsets as the separate controls that render live work.
nonisolated enum CLITextLayout {
  struct LaidOut {
    /// The text with each text's spacing set.
    var text: NSAttributedString
    /// The space above the first text.
    var topInset: CGFloat
    var height: CGFloat
    var decorations: [CLITextDecoration]
    var overflows: [CLITextOverflow] = []
    /// Each text's top and its lines, for tests.
    var tops: [CGFloat]
    var lines: [Int]
    var unwrappedWidth: CGFloat?
  }

  static func layOut(_ build: CLITextBuild, width: CGFloat, metrics: CLITextMetrics) -> LaidOut {
    let (lines, naturalWidth) = measureLines(build, width: width)
    var geometry = Geometry(units: build.units, lines: lines, metrics: metrics, width: width)
    let height = geometry.place(build.root, at: 0)
    let text = NSMutableAttributedString(attributedString: build.text)
    for index in build.units.indices.dropFirst() {
      let unit = build.units[index]
      let previous = geometry.tops[index - 1] + CGFloat(lines[index - 1]) * metrics.pitch
      let spacing = max(0, geometry.tops[index] - previous)
      let paragraph = text.paragraph(startingAt: unit.range.location)
      // Nothing reads the effective range back.
      guard
        let style = unsafe text.attribute(
          .paragraphStyle, at: unit.range.location, effectiveRange: nil) as? NSParagraphStyle,
        let spaced = style.mutableCopy() as? NSMutableParagraphStyle
      else { continue }
      spaced.paragraphSpacingBefore = spacing
      text.addAttribute(.paragraphStyle, value: spaced, range: paragraph)
    }
    let overflows = geometry.wideTables.map { hide($0, units: build.units, in: text) }
    return LaidOut(
      text: text, topInset: geometry.tops.first ?? 0, height: height,
      decorations: geometry.decorations, overflows: overflows, tops: geometry.tops,
      lines: lines, unwrappedWidth: naturalWidth)
  }

  /// A wide table's rows, copied for the view that scrolls them and left unseen in `text`, where
  /// they keep their lines.
  private static func hide(
    _ table: WideTable, units: [CLITextUnit], in text: NSMutableAttributedString
  ) -> CLITextOverflow {
    let start = units[table.rows.lowerBound].range.location
    let end = min(NSMaxRange(units[table.rows.upperBound - 1].range), text.length)
    let range = NSRange(location: start, length: max(0, end - start))
    let copy = text.overflowText(in: range, indent: table.frame.minX)
    text.addAttribute(.foregroundColor, value: PlatformColor.clear, range: range)
    for key: NSAttributedString.Key in [
      .link, .backgroundColor, .underlineStyle, .strikethroughStyle,
    ] {
      text.removeAttribute(key, range: range)
    }
    return CLITextOverflow(
      frame: table.frame, text: copy, contentWidth: table.contentWidth, rules: table.rules)
  }

  /// Counts lines and measures the natural width when this simple stack has no soft wraps.
  private static func measureLines(_ build: CLITextBuild, width: CGFloat) -> ([Int], CGFloat?) {
    var lines = [Int](repeating: 0, count: build.units.count)
    guard !build.units.isEmpty else { return (lines, nil) }
    var naturalWidth: CGFloat?
    #if os(macOS)
      naturalWidth = build.root.followsTextWidth ? 0 : nil
    #endif
    let storage = NSTextContentStorage()
    let manager = NSTextLayoutManager()
    storage.addTextLayoutManager(manager)
    let container = NSTextContainer(size: CGSize(width: width, height: 10_000_000))
    container.lineFragmentPadding = 0
    manager.textContainer = container
    storage.textStorage?.setAttributedString(build.text)
    let start = manager.documentRange.location
    var unit = 0
    _ = manager.enumerateTextLayoutFragments(from: start, options: [.ensuresLayout]) { fragment in
      let offset = storage.offset(from: start, to: fragment.rangeInElement.location)
      while unit + 1 < build.units.count, build.units[unit + 1].range.location <= offset {
        unit += 1
      }
      let fragments = fragment.textLineFragments
      lines[unit] += max(1, fragments.count)
      if let previous = naturalWidth {
        if fragments.count == 1, let line = fragments.first {
          naturalWidth = max(
            previous, fragment.layoutFragmentFrame.minX + line.typographicBounds.maxX)
        } else {
          naturalWidth = nil
        }
      }
      return true
    }
    // Tabs, bidi text and trailing whitespace can position glyphs using the offered width.
    guard let naturalWidth, naturalWidth < width,
      build.text.string.utf8.allSatisfy({ $0 == 10 || (32..<127).contains($0) }),
      !build.text.string.split(separator: "\n", omittingEmptySubsequences: false).contains(where: {
        $0.last == " "
      })
    else { return (lines, nil) }
    return (lines, ceil(naturalWidth) + 1)
  }

  /// A table wider than the text: its rows' units, where it is, how wide, and its rules.
  private struct WideTable {
    var rows: Range<Int>
    var frame: CGRect
    var contentWidth: CGFloat
    var rules: [CLITextDecoration]
  }

  private struct Geometry {
    let units: [CLITextUnit]
    let lines: [Int]
    let metrics: CLITextMetrics
    /// The width the text lays out at, which regions and bands span.
    let width: CGFloat
    var tops: [CGFloat]
    var decorations: [CLITextDecoration] = []
    /// Tables wider than the text, which scroll sideways.
    var wideTables: [WideTable] = []

    init(units: [CLITextUnit], lines: [Int], metrics: CLITextMetrics, width: CGFloat) {
      self.units = units
      self.lines = lines
      self.metrics = metrics
      self.width = width
      tops = [CGFloat](repeating: 0, count: units.count)
    }

    /// A node's height, including its internal spacing.
    func height(of node: CLITextNode) -> CGFloat {
      switch node {
      case .text(let index):
        let unit = units[index]
        return unit.padTop + metrics.textHeight(lines: lines[index]) + unit.padBottom
      case .stack(let items, let roundsChildren):
        return items.reduce(0) { total, item in
          let child = height(of: item.node)
          return total + item.gap + (roundsChildren ? ceil(child) : child)
        }
      case .list(let items, let compact, let loose, let threshold):
        let heights = items.map(height(of:))
        let gap = heights.contains { $0 > threshold } ? loose : compact
        return heights.reduce(0, +) + gap * CGFloat(max(0, heights.count - 1))
      case .quote(let content, _, _), .bar(let content, _, _), .marked(let content, _, _),
        .region(let content, _), .background(let content, _, _, _):
        return height(of: content)
      case .table(let rows, _, _, _):
        return rows.reduce(0) { $0 + height(of: .text($1)) }
      }
    }

    /// Places `node` at `top`, recording its texts' tops and its decorations.
    /// - Returns: Its height.
    mutating func place(_ node: CLITextNode, at top: CGFloat) -> CGFloat {
      switch node {
      case .text(let index):
        tops[index] = top + units[index].padTop
        return height(of: node)
      case .stack(let items, let roundsChildren):
        var offset: CGFloat = 0
        for item in items {
          offset += item.gap
          let child = place(item.node, at: top + offset)
          offset += roundsChildren ? ceil(child) : child
        }
        return offset
      case .list(let items, let compact, let loose, let threshold):
        let heights = items.map(height(of:))
        let gap = heights.contains { $0 > threshold } ? loose : compact
        var bottom = top
        for (index, item) in items.enumerated() {
          if index > 0 { bottom += gap }
          bottom += place(item, at: bottom)
        }
        return bottom - top
      case .quote(let content, let markerX, let color):
        let height = place(content, at: top)
        decorations.append(
          .markers(
            ">", CGRect(x: markerX, y: top, width: metrics.character * 2, height: height), color))
        return height
      case .bar(let content, let leading, let color):
        let height = place(content, at: top)
        decorations.append(
          .fill(CGRect(x: leading, y: top, width: 2, height: height), color, opacity: 0.6))
        return height
      case .table(let rows, let rules, let columns, let color):
        placeTable(rows: rows, rules: rules, columns: columns, color: color, at: top)
        return height(of: node)
      case .marked, .region, .background:
        return placeMarked(node, at: top)
      }
    }

    /// Places a node with something beside it: a marker in the gutter, a region, a band.
    private mutating func placeMarked(_ node: CLITextNode, at top: CGFloat) -> CGFloat {
      switch node {
      case .marked(let content, let glyph, let color):
        let markers = metrics.character * 2
        decorations.append(
          .markers(
            glyph, CGRect(x: -markers, y: top, width: markers, height: metrics.lineHeight),
            color))
        return place(content, at: top)
      case .region(let content, let id):
        let height = place(content, at: top)
        decorations.append(.region(CGRect(x: 0, y: top, width: width, height: height), id))
        return height
      case .background(let content, let leading, let color, let opacity):
        let height = height(of: content)
        decorations.append(
          .fill(
            CGRect(x: leading, y: top, width: max(0, width - leading), height: height), color,
            opacity: opacity))
        return place(content, at: top)
      default:
        return place(node, at: top)
      }
    }

    /// Places a table's rows and the rules under them. A table wider than the text sits on the
    /// pixel, as its scroll view does, and keeps its rules for the copy that scrolls it
    /// sideways; what follows it doesn't move.
    private mutating func placeTable(
      rows: [Int], rules: [CGFloat], columns: [CLITextColumn], color: SRGB, at top: CGFloat
    ) {
      let leading = columns.first?.leading ?? 0
      let trailing = columns.last.map { $0.leading + $0.width } ?? 0
      var bottom = trailing > width + 0.5 ? metrics.rounded(top) : top
      var fills: [CLITextDecoration] = []
      for (index, row) in rows.enumerated() {
        bottom += place(.text(row), at: bottom)
        let rule = index < rules.count ? rules[index] : 0
        guard rule > 0 else { continue }
        for column in columns {
          fills.append(
            .fill(
              CGRect(x: column.leading, y: bottom - rule, width: column.width, height: rule),
              color, opacity: 1))
        }
      }
      // Rows are consecutive units: a table's rows are its own texts, in order.
      guard trailing > width + 0.5, let first = rows.first, let last = rows.last,
        last - first + 1 == rows.count
      else {
        decorations += fills
        return
      }
      let textTop = tops[first]
      wideTables.append(
        WideTable(
          rows: first..<(last + 1),
          frame: CGRect(
            x: leading, y: textTop, width: max(0, width - leading), height: bottom - textTop),
          contentWidth: trailing - leading,
          rules: fills.map { fill in
            guard case .fill(let rect, let color, let opacity) = fill else { return fill }
            return .fill(rect.offsetBy(dx: -leading, dy: -textTop), color, opacity: opacity)
          }))
    }
  }
}

// MARK: - CLITextPrewarm

/// Builds and lays out CLI texts off the main actor, once a CLI text cell has shown the style
/// and width they draw at, and draws those asked for ahead (``MessageTextRaster``): a row
/// about to scroll in then only takes its drawing, and a row far from view is measured from
/// its built document. The table transcript asks for the rows near the reader, nearest first.
nonisolated final class CLITextPrewarm: Sendable {
  static let shared = CLITextPrewarm(limit: 256)

  /// The style and width CLI texts lay out at, and, to draw them ahead, the scale and colors.
  struct Context: Sendable {
    var style: CLITextStyle
    var width: CGFloat
    var palette: MessageTextPalette
    var scale: CGFloat = 0
    var raster: MessageTextRasterStyle?
  }

  /// How many texts lay out at once: one per three cores, up to three.
  static let workers = min(3, max(1, ProcessInfo.processInfo.activeProcessorCount / 3))

  private let queue: MessageTextPrewarmQueue<Context>
  /// Specs whose key doesn't spell them out (tool work), by key, until they lay out.
  private let specs: SpecTable

  /// Specs by key, shared with the queue's workers.
  private final class SpecTable: Sendable {
    let entries = Mutex<[String: CLITextSpec]>([:])
  }

  init(
    limit: Int, documents: CLITextDocuments = .shared, rasters: MessageTextRasters = .shared,
    workers: Int = CLITextPrewarm.workers
  ) {
    let table = SpecTable()
    specs = table
    queue = MessageTextPrewarmQueue(limit: limit, workers: workers) { key, draws, context in
      let spec = CLITextSpec(key: key) ?? table.entries.withLock { $0.removeValue(forKey: key) }
      guard let spec else { return }
      Self.prepare(spec, draws: draws, context: context, documents: documents, rasters: rasters)
    }
  }

  /// Notes the style, width and drawing a cell showed its text at; a change lays out the texts
  /// asked for so far again.
  func note(_ context: Context) {
    queue.setContext(context) { current in
      current.style == context.style && current.width == context.width
        && current.scale == context.scale && (current.raster != nil) == (context.raster != nil)
        && current.palette.style == context.palette.style
    }
  }

  /// Asks for texts about to show, at their places in the transcript, the nearest first.
  func prioritize(_ specs: [CLITextSpec], at positions: [Double]) {
    queue.prioritize(register(specs), at: positions)
  }

  /// Queues texts to lay out, not draw, behind those asked for ahead, in order.
  func offer(_ specs: [CLITextSpec]) {
    for key in register(specs) { queue.offer(key) }
  }

  /// Keeps the specs whose keys don't spell them out, for the workers.
  /// - Returns: Their keys.
  private func register(_ specs: [CLITextSpec]) -> [String] {
    let keys = specs.map(\.key)
    self.specs.entries.withLock { kept in
      // A bounded table: the oldest asks are the queue's to drop too.
      if kept.count > 1_024 { kept.removeAll() }
      for (key, spec) in zip(keys, specs) where CLITextSpec(key: key) == nil {
        kept[key] = spec
      }
    }
    return keys
  }

  /// Where the reader is and which way they scroll (+1 down, -1 up, 0 still).
  func focus(at position: Double, direction: Int) {
    queue.focus(at: position, direction: direction)
  }

  /// The context texts lay out in, once a cell has shown one.
  var context: Context? { queue.context }

  /// The texts waiting, in the order they would go now, for tests.
  var pendingSpecs: [CLITextSpec] {
    let keys = queue.pendingTexts
    return specs.entries.withLock { kept in
      keys.compactMap { CLITextSpec(key: $0) ?? kept[$0] }
    }
  }

  private static func prepare(
    _ spec: CLITextSpec, draws: Bool, context: Context, documents: CLITextDocuments,
    rasters: MessageTextRasters
  ) {
    let document = documents.document(
      for: CLITextKey(spec: spec, style: context.style, width: context.width),
      palette: context.palette)
    guard draws, let style = context.raster, context.scale > 0 else { return }
    let rasterKey = MessageTextRasterKey(
      document: document.text.serial, width: context.width, scale: context.scale)
    guard !rasters.contains(rasterKey) else { return }
    rasters.store(
      MessageTextRaster.make(
        document.text.run, width: context.width, scale: context.scale, style: style),
      for: rasterKey)
  }
}

// MARK: - NativeCLIText

/// Standalone CLI blocks share the transcript cells’ width-keyed TextKit documents.
final class NativeCLIText: NativeLayoutView {
  let markdown = MarkdownRenderMemo()
  private var stream = MarkdownStream(convert: SourceTinting.spans)
  private let run = NativeMessageRun(frame: .zero)
  private var context = NativeViewContext()
  private var spec = CLITextSpec.plain("")
  private var style: CLITextStyle?
  private var palette: MessageTextPalette?
  private var visible: CLITextDocument?
  var onMore: (@MainActor (String) -> Void)?
  private var overlays: [NativeView] = []

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(run)
  }

  convenience init(_ spec: CLITextSpec, in context: NativeViewContext) {
    self.init(frame: .zero)
    show(spec, in: context)
  }

  func show(_ source: CLISourceText, in context: NativeViewContext) {
    let spans: [SourceTinting.Span]
    if !source.tintsMarkdown {
      spans = []
    } else if source.isStreaming {
      spans = stream.elements(for: source.text)
    } else {
      spans = SourceTintCache.shared.spans(for: source.text)
    }
    let raw = source.isStreaming ? source.text + CLICursor.glyph : source.text
    show(
      .source(
        raw, spans + source.referenceSpans, context.cliPalette[keyPath: source.color],
        source.command), in: context)
  }

  func show(_ spec: CLITextSpec, in context: NativeViewContext) {
    self.spec = spec
    self.context = context
    #if os(macOS)
      let scale: CGFloat = 1
    #else
      let scale = context.bodyScale
    #endif
    style = CLITextStyle(
      points: CGFloat(context.transcriptAppearance.fontSize) * scale,
      scale: max(1, context.displayScale), palette: context.cliPalette,
      promptCommands: context.promptCommands, commandTint: SRGB(context.controlAccent))
    palette = MessageTextPalette(MessageTextStyle(environment: context, code: MessageCodeFont()))
    invalidateMeasurement()
  }

  private func document(width: CGFloat) -> CLITextDocument? {
    guard let style, let palette, width > 0 else { return nil }
    return CLITextDocuments.shared.document(
      for: CLITextKey(spec: spec, style: style, width: width), palette: palette)
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? Theme.transcriptWidth
    return CGSize(width: width, height: document(width: width)?.height ?? 0)
  }

  private func addMore(_ identifier: String, frame: CGRect, document: CLITextDocument) {
    guard identifier.hasPrefix(CLITextDecoration.morePrefix),
      let title = document.regionLabels[identifier], onMore != nil
    else { return }
    let key = String(identifier.dropFirst(CLITextDecoration.morePrefix.count))
    let hitArea = NativeView(frame: .zero)
    let target = PressableContent(hitArea, label: title, in: context) { [weak self] in
      self?.onMore?(key)
    }
    target.button.identify("cli-more-\(key)")
    target.place(in: frame)
    addSubview(target)
    overlays.append(target)
  }

  override func arrange(in rect: CGRect) {
    guard let document = document(width: rect.width), let style else { return }
    run.place(in: rect)
    run.show(
      document.text, fillsWidth: true, copyFileCitation: context.copyFileCitation,
      openURL: context.openURL)
    guard visible !== document else { return }
    visible = document
    for view in overlays { view.removeFromSuperview() }
    overlays.removeAll(keepingCapacity: true)
    for decoration in document.decorations {
      switch decoration {
      case .fill(let frame, let color, let opacity):
        let view = NativeView(frame: frame)
        #if os(macOS)
          view.wantsLayer = true
          view.layer?.backgroundColor = color.platformColor.withAlphaComponent(opacity).cgColor
          addSubview(view, positioned: .below, relativeTo: run)
        #else
          view.isUserInteractionEnabled = false
          view.backgroundColor = color.platformColor.withAlphaComponent(opacity)
          insertSubview(view, belowSubview: run)
        #endif
        overlays.append(view)
      case .markers(let glyph, let frame, let color):
        let metrics = style.metrics
        let lines = max(1, Int(ceil(frame.height / metrics.pitch)))
        let marker = contentLabel("", font: metrics.font())
        let text = CLITextBuilder.glyphs(glyph, lines: lines, color: color, style: style)
        #if os(macOS)
          marker.attributedStringValue = text
        #else
          marker.attributedText = text
          marker.isAccessibilityElement = false
        #endif
        marker.place(in: frame)
        addSubview(marker)
        overlays.append(marker)
      case .region(let frame, let identifier):
        addMore(identifier, frame: frame, document: document)
      }
    }
    for overflow in document.overflows {
      addOverflow(overflow, palette: document.text.palette)
    }
  }

  private func addOverflow(_ overflow: CLITextOverflow, palette: MessageTextPalette) {
    #if os(macOS)
      let view = MessageTextOverflowView(
        text: overflow.text, palette: palette, trailingPadding: 0,
        minimumWidth: overflow.contentWidth)
      view.copyFileCitation = context.copyFileCitation
      view.textView.delegate = self
      view.place(in: overflow.frame)
      view.fit()
      let surface = view.textView
    #else
      let view = UIScrollView(frame: overflow.frame)
      let size = CGSize(width: overflow.contentWidth, height: overflow.frame.height)
      let surface = MessageTextSelectionView(usingTextLayoutManager: true)
      surface.frame = CGRect(origin: .zero, size: size)
      surface.isEditable = false
      surface.backgroundColor = .clear
      surface.isScrollEnabled = false
      surface.textContainer.lineFragmentPadding = 0
      surface.textContainerInset = .zero
      surface.attributedText = overflow.text
      surface.delegate = run
      view.contentSize = size
      view.addSubview(surface)
    #endif
    for case .fill(let frame, let color, let opacity) in overflow.rules {
      let rule = CALayer()
      rule.frame = frame
      rule.backgroundColor = color.platformColor.withAlphaComponent(opacity).cgColor
      #if os(macOS)
        surface.wantsLayer = true
        surface.layer?.addSublayer(rule)
      #else
        surface.layer.addSublayer(rule)
      #endif
    }
    addSubview(view)
    overlays.append(view)
  }
}

#if os(macOS)
  extension NativeCLIText: NSTextViewDelegate {
    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
      guard let url = link as? URL ?? (link as? String).flatMap(URL.init(string:)) else {
        return false
      }
      context.openURL(url)
      return true
    }
  }
#endif

// MARK: - CLIWorkText

/// A settled turn's tool work as CLI text, as ``CLIWorkGroup`` and ``CLIToolLines`` draw it:
/// its cells a block gap apart, each a `•` line with what it left on the `└` branch.
nonisolated struct CLIWorkSpec: Hashable, Sendable {
  var cells: [CLIWorkCell]
}

/// One cell of tool work: a tool call's line, an "Explored" line, a reasoning line or a
/// collapsed group's summary, and its details.
nonisolated struct CLIWorkCell: Hashable, Sendable {
  /// What the reader acts on in the cell: a tool call, an activity or the group, by id.
  var id: String
  var line: CLILineText
  /// The marker's color; `nil` for the bullet's.
  var marker: SRGB?
  var glyph = CLIBullet.glyph
  var details: [CLIWorkDetail] = []
  /// The space between the line and each of its details.
  var gap = Gap.lineSpacing

  /// A tool call's details sit a line spacing apart; an activity's a small gap.
  enum Gap: Hashable, Sendable {
    case lineSpacing
    case small
  }
}

/// What a cell shows under its line.
nonisolated enum CLIWorkDetail: Hashable, Sendable {
  /// `└ ` then text, its first `limit` lines unless `showsAll`, then "… +N lines", which
  /// `action` opens; `indent` characters in.
  case tree(CLIWorkTree)
  /// A command's lines after its first, each behind `│ `, past `limit` how many more.
  case commandLines([String], limit: Int, showsAll: Bool, action: String)
  /// An edit's files and their first `limit` changed lines, then how many more.
  case diff([CLIDiffFile], limit: Int, action: String)
  /// A plan update's note and steps.
  case plan(note: String?, steps: [CLIPlanStep])
  /// One line under "Explored", `id` its own, and its calls' output once opened.
  case branch(CLILineText, isFirst: Bool, id: String, trees: [CLIWorkTree])
}

/// Text on the `└` branch (``CLIOutputTree``).
nonisolated struct CLIWorkTree: Hashable, Sendable {
  var text: String
  var color: SRGB
  var limit: Int
  var showsAll: Bool
  /// What "… +N lines" opens.
  var action: String
  /// Characters in from the cell's column.
  var indent = 0
}

/// The work the reader opened or closed, by id: a tool call's output, an explored line's, an
/// activity's details, a group collapsed. A cell showing other rows once it scrolls away, the
/// choice lives with the table. ``serial`` rises with each change.
@MainActor
final class CLIWorkExpansions {
  private(set) var opened: Set<String> = []
  private(set) var collapsed: Set<String> = []
  private(set) var serial = 0

  func isOpen(_ id: String) -> Bool { opened.contains(id) }

  func isCollapsed(_ id: String) -> Bool { collapsed.contains(id) }

  func toggle(_ id: String) {
    if opened.remove(id) == nil { opened.insert(id) }
    serial += 1
  }

  func toggleCollapsed(_ id: String) {
    if collapsed.remove(id) == nil { collapsed.insert(id) }
    serial += 1
  }
}
