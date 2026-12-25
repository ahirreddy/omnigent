import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import Synchronization

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif
nonisolated enum CLITextDecoration: Equatable, Sendable {
  case fill(CGRect, SRGB, opacity: Double)
  case markers(String, CGRect, SRGB)
  case region(CGRect, String)
  static let morePrefix = "more:"
}
nonisolated struct CLITextOverflow: @unchecked Sendable {
  var frame: CGRect
  var text: AttrStr
  var contentWidth: CGFloat
  var rules: [CLITextDecoration]
}
nonisolated final class CLITextDocument: @unchecked Sendable {
  let text: MessageTextDocument
  let width, height: CGFloat
  let unwrappedWidth: CGFloat?
  let decorations: [CLITextDecoration]
  let overflows: [CLITextOverflow]
  let regionLabels: [String: String]
  init(
    text: MessageTextDocument, width: CGFloat, height: CGFloat, unwrappedWidth: CGFloat?,
    decorations: [CLITextDecoration], overflows: [CLITextOverflow] = [],
    regionLabels: [String: String] = [:]
  ) {
    (self.text, self.width, self.height) = (text, width, height)
    (self.unwrappedWidth, self.decorations) = (unwrappedWidth, decorations)
    (self.overflows, self.regionLabels) = (overflows, regionLabels)
  }
  static func make(
    _ spec: CLITextSpec, style: CLITextStyle, width: CGFloat, palette: MessageTextPalette
  ) -> CLITextDocument {
    let build = CLITextBuilder.build(spec, style: style)
    let laid = CLITextLayout.layOut(build, width: width, metrics: style.metrics)
    let doc = MessageTextDocument(
      text: laid.text, palette: palette, chrome: [:], hasWideBlocks: false, topInset: laid.topInset)
    return CLITextDocument(
      text: doc, width: width, height: laid.height, unwrappedWidth: laid.unwrappedWidth,
      decorations: laid.decorations, overflows: laid.overflows, regionLabels: build.labels)
  }
}
nonisolated struct CLITextKey: Hashable, Sendable {
  var spec: CLITextSpec
  var style: CLITextStyle
  var width: CGFloat
}
nonisolated final class CLITextDocuments: Sendable {
  static let shared = CLITextDocuments(limit: 1_024)
  private let state:
    Mutex<(entries: BoundedCache<CLITextKey, CLITextDocument>, style: CLITextStyle?)>
  init(limit: Int) { state = Mutex((BoundedCache(limit: limit), nil)) }
  func cached(_ key: CLITextKey) -> CLITextDocument? { state.withLock { $0.entries.cached(key) } }
  func document(for key: CLITextKey, palette: MessageTextPalette) -> CLITextDocument {
    if let hit = cached(key) { return hit }
    let built = CLITextDocument.make(key.spec, style: key.style, width: key.width, palette: palette)
    store(built, for: key)
    return cached(key) ?? built
  }
  func store(_ doc: CLITextDocument, for key: CLITextKey) {
    state.withLock { box in
      if box.style != nil, box.style != key.style {
        box.entries.removeAll { entryKey, _ in entryKey.style != key.style }
      }
      box.style = key.style
      box.entries.store(doc, for: key)
    }
  }
  var count: Int { state.withLock { $0.entries.count } }
}
nonisolated enum CLITextLayout {
  struct LaidOut {
    var text: AttrStr
    var topInset, height: CGFloat
    var decorations: [CLITextDecoration]
    var overflows: [CLITextOverflow] = []
    var tops: [CGFloat]
    var lines: [Int]
    var unwrappedWidth: CGFloat?
  }
  static func layOut(_ build: CLITextBuild, width: CGFloat, metrics: CLITextMetrics) -> LaidOut {
    let units = build.units
    var lines = [Int](repeating: 0, count: units.count)
    var naturalW: CGFloat?
    if !units.isEmpty {
      naturalW = platformValue(mac: build.root.followsTextWidth ? 0 : nil, ios: nil)
      let (storage, manager, _) = MessageTextKit2.makeStack(text: build.text, width: width)
      let start = manager.documentRange.location
      var unit = 0
      _ = manager.enumerateTextLayoutFragments(from: start, options: [.ensuresLayout]) { frag in
        let offset = storage.offset(from: start, to: frag.rangeInElement.location)
        while unit + 1 < units.count, units[unit + 1].range.location <= offset { unit += 1 }
        let frags = frag.textLineFragments
        lines[unit] += max(1, frags.count)
        if let prev = naturalW {
          naturalW =
            frags.count == 1
            ? frags.first.map {
              max(prev, frag.layoutFragmentFrame.minX + $0.typographicBounds.maxX)
            }
            : nil
        }
        return true
      }
      let raw = build.text.string
      let ok =
        raw.utf8.allSatisfy { $0 == 10 || (32..<127).contains($0) }
        && !raw.rawLines.contains { $0.last == " " }
      naturalW = naturalW.flatMap { $0 < width && ok ? ceil($0) + 1 : nil }
    }
    var geom = Geometry(units: units, lines: lines, met: metrics, width: width)
    let (height, text) = (geom.place(build.root, at: 0), MutAttrStr(attributedString: build.text))
    for idx in units.indices.dropFirst() {
      let loc = units[idx].range.location
      let prev = geom.tops[idx - 1] + CGFloat(lines[idx - 1]) * metrics.pitch
      guard
        let style = unsafe text.attribute(.paragraphStyle, at: loc, effectiveRange: nil)
          as? NSParagraphStyle,
        let spaced = style.mutableCopy() as? NSMutableParagraphStyle
      else { continue }
      spaced.paragraphSpacingBefore = max(0, geom.tops[idx] - prev)
      text.addAttribute(.paragraphStyle, value: spaced, range: text.paragraph(startingAt: loc))
    }
    let overflows = geom.wideTables.map { tbl -> CLITextOverflow in
      let start = units[tbl.rows.lowerBound].range.location
      let range = nsRange(
        start, max(0, min(NSMaxRange(units[tbl.rows.upperBound - 1].range), text.length) - start))
      let copy = text.overflowText(in: range, indent: tbl.frame.minX)
      text.addAttribute(.foregroundColor, value: PlatformColor.clear, range: range)
      for key: NSAttributedString.Key in [
        .link, .backgroundColor, .underlineStyle, .strikethroughStyle,
      ] {
        text.removeAttribute(key, range: range)
      }
      return CLITextOverflow(
        frame: tbl.frame, text: copy, contentWidth: tbl.contentWidth, rules: tbl.rules)
    }
    return LaidOut(
      text: text, topInset: geom.tops.first ?? 0, height: height, decorations: geom.decorations,
      overflows: overflows, tops: geom.tops, lines: lines, unwrappedWidth: naturalW)
  }
  private struct WideTable {
    var rows: Range<Int>
    var frame: CGRect
    var contentWidth: CGFloat
    var rules: [CLITextDecoration]
  }
  private struct Geometry {
    let units: [CLITextUnit]
    let lines: [Int]
    let met: CLITextMetrics
    let width: CGFloat
    var tops: [CGFloat]
    var decorations: [CLITextDecoration] = []
    var wideTables: [WideTable] = []
    init(units: [CLITextUnit], lines: [Int], met: CLITextMetrics, width: CGFloat) {
      (self.units, self.lines, self.met, self.width) = (units, lines, met, width)
      tops = [CGFloat](repeating: 0, count: units.count)
    }
    private func listGap(_ list: [CLITextNode], _ tight: CGFloat, _ loose: CGFloat, _ lim: CGFloat)
      -> CGFloat
    { list.contains { height(of: $0) > lim } ? loose : tight }
    func height(of node: CLITextNode) -> CGFloat {
      switch node {
      case .text(let idx):
        units[idx].padTop + met.textHeight(lines: lines[idx]) + units[idx].padBottom
      case .stack(let items, let rounds):
        items.reduce(0) { $0 + $1.gap + (rounds ? ceil(height(of: $1.node)) : height(of: $1.node)) }
      case .list(let items, let compact, let loose, let lim):
        items.reduce(0) { $0 + height(of: $1) }
          + listGap(items, compact, loose, lim) * CGFloat(max(0, items.count - 1))
      case .quote(let body, _, _), .bar(let body, _, _), .marked(let body, _, _),
        .region(let body, _), .background(let body, _, _, _):
        height(of: body)
      case .table(let rows, _, _, _): rows.reduce(0) { $0 + height(of: .text($1)) }
      }
    }
    mutating func place(_ node: CLITextNode, at top: CGFloat) -> CGFloat {
      switch node {
      case .text(let idx):
        tops[idx] = top + units[idx].padTop
        return height(of: node)
      case .stack(let items, let rounds):
        var offset: CGFloat = 0
        for item in items {
          let child = place(item.node, at: top + offset + item.gap)
          offset += item.gap + (rounds ? ceil(child) : child)
        }
        return offset
      case .list(let items, let compact, let loose, let lim):
        let gap = listGap(items, compact, loose, lim)
        var bottom = top
        for (idx, item) in items.enumerated() {
          bottom += (idx > 0 ? gap : 0) + place(item, at: bottom + (idx > 0 ? gap : 0))
        }
        return bottom - top
      case .quote(let body, let markerX, let color):
        let span = place(body, at: top)
        decorations.append(.markers(">", cgRect(markerX, top, met.character * 2, span), color))
        return span
      case .bar(let body, let lead, let color):
        let span = place(body, at: top)
        decorations.append(.fill(cgRect(lead, top, 2, span), color, opacity: 0.6))
        return span
      case .table(let rows, let rules, let cols, let color):
        let (lead, trail) = (cols.first?.leading ?? 0, cols.last.map { $0.leading + $0.width } ?? 0)
        let wide = trail > width + 0.5
        var (bottom, fills) = (wide ? met.rounded(top) : top, [] as [CLITextDecoration])
        for (idx, row) in rows.enumerated() {
          bottom += place(.text(row), at: bottom)
          let rule = idx < rules.count ? rules[idx] : 0
          if rule > 0 {
            fills += cols.map {
              .fill(cgRect($0.leading, bottom - rule, $0.width, rule), color, opacity: 1)
            }
          }
        }
        if wide, let first = rows.first, let last = rows.last, last - first + 1 == rows.count {
          let textTop = tops[first]
          let shifted = fills.map { fill -> CLITextDecoration in
            guard case .fill(let rect, let col, let opa) = fill else { return fill }
            return .fill(rect.offsetBy(dx: -lead, dy: -textTop), col, opacity: opa)
          }
          let frame = cgRect(lead, textTop, max(0, width - lead), bottom - textTop)
          wideTables.append(
            WideTable(
              rows: first..<(last + 1), frame: frame, contentWidth: trail - lead, rules: shifted))
        } else {
          decorations += fills
        }
        return height(of: node)
      case .marked(let body, let glyph, let color):
        let markW = met.character * 2
        decorations.append(.markers(glyph, cgRect(-markW, top, markW, met.lineHeight), color))
        return place(body, at: top)
      case .region(let body, let id):
        let span = place(body, at: top)
        decorations.append(.region(cgRect(0, top, width, span), id))
        return span
      case .background(let body, let lead, let color, let opacity):
        decorations.append(
          .fill(cgRect(lead, top, max(0, width - lead), height(of: body)), color, opacity: opacity))
        return place(body, at: top)
      }
    }
  }
}
nonisolated final class CLITextPrewarm: Sendable {
  static let shared = CLITextPrewarm(limit: 256)
  struct Context: Sendable {
    var style: CLITextStyle
    var width: CGFloat
    var palette: MessageTextPalette
    var scale: CGFloat = 0
    var raster: MessageTextRasterStyle?
  }
  static let workers = min(3, max(1, ProcessInfo.processInfo.activeProcessorCount / 3))
  private let queue: MessageTextPrewarmQueue<Context>
  private let specs: SpecTable
  private final class SpecTable: Sendable { let entries = Mutex<[String: CLITextSpec]>([:]) }
  init(
    limit: Int, documents: CLITextDocuments = .shared, rasters: MessageTextRasters = .shared,
    workers: Int = CLITextPrewarm.workers
  ) {
    let table = SpecTable()
    specs = table
    queue = MessageTextPrewarmQueue(limit: limit, workers: workers) { key, draws, ctx in
      guard
        let spec = CLITextSpec(key: key) ?? table.entries.withLock({ $0.removeValue(forKey: key) })
      else { return }
      let doc = documents.document(
        for: CLITextKey(spec: spec, style: ctx.style, width: ctx.width), palette: ctx.palette)
      guard draws, let rStyle = ctx.raster, ctx.scale > 0 else { return }
      let rKey = MessageTextRasterKey(document: doc.text.serial, width: ctx.width, scale: ctx.scale)
      guard !rasters.contains(rKey) else { return }
      let run = MessageTextRaster.make(
        doc.text.run, width: ctx.width, scale: ctx.scale, style: rStyle)
      rasters.store(run, for: rKey)
    }
  }
  func note(_ ctx: Context) {
    queue.setContext(ctx) {
      $0.style == ctx.style && $0.width == ctx.width && $0.scale == ctx.scale
        && ($0.raster != nil) == (ctx.raster != nil) && $0.palette.style == ctx.palette.style
    }
  }
  func prioritize(_ specs: [CLITextSpec], at positions: [Double]) {
    queue.prioritize(register(specs), at: positions)
  }
  func offer(_ specs: [CLITextSpec]) { for key in register(specs) { queue.offer(key) } }
  private func register(_ specs: [CLITextSpec]) -> [String] {
    let keys = specs.map(\.key)
    self.specs.entries.withLock { kept in
      if kept.count > 1_024 { kept.removeAll() }
      for (key, spec) in zip(keys, specs) where CLITextSpec(key: key) == nil { kept[key] = spec }
    }
    return keys
  }
  func focus(at pos: Double, direction: Int) { queue.focus(at: pos, direction: direction) }
  var context: Context? { queue.context }
}
final class NativeCLIText: NativeLayoutView {
  let markdown = MarkdownRenderMemo()
  private let run = NativeMessageRun(frame: .zero)
  private var stream = MarkdownStream(convert: SourceTinting.spans)
  private var (context, spec) = (TabCtx(), CLITextSpec.plain(""))
  private var (style, palette) = (nil as CLITextStyle?, nil as MessageTextPalette?)
  private var (visible, overlays) = (nil as CLITextDocument?, [] as [NativeView])
  var onMore: (@MainActor (String) -> Void)?
  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(run)
  }
  convenience init(_ spec: CLITextSpec, in ctx: TabCtx) {
    self.init(frame: .zero)
    show(spec, in: ctx)
  }
  func showSource(
    _ text: String, streaming: Bool = false, refs: [SourceTinting.Span] = [], tintsMD: Bool = true,
    color: KeyPath<CLIPalette, SRGB> = \.body, cmd: Range<Int>? = nil, in ctx: TabCtx
  ) {
    let raw = !tintsMD ? [] : (streaming ? stream.elements(for: text) : SourceTinting.cached(text))
    let body = streaming ? text + CLICursor.glyph : text
    show(.source(body, raw + refs, ctx.cliPalette[keyPath: color], cmd), in: ctx)
  }
  func show(_ spec: CLITextSpec, in ctx: TabCtx) {
    let pal = MessageTextPalette(MessageTextStyle(environment: ctx, code: MessageCodeFont()))
    (self.spec, context, style, palette) = (spec, ctx, ctx.cliTextStyle, pal)
    invalidateMeasurement()
  }
  private func document(width: CGFloat) -> CLITextDocument? {
    guard let style, let palette, width > 0 else { return nil }
    return CLITextDocuments.shared.document(
      for: CLITextKey(spec: spec, style: style, width: width), palette: palette)
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? Theme.transcriptWidth
    return cgSize(width, document(width: width)?.height ?? 0)
  }
  override func arrange(in rect: CGRect) {
    guard let doc = document(width: rect.width), let style else { return }
    run.place(in: rect)
    run.show(
      doc.text, fillsWidth: true, copyFileCitation: context.copyFileCitation,
      openURL: context.openURL)
    guard visible !== doc else { return }
    visible = doc
    for view in overlays { view.removeFromSuperview() }
    overlays.removeAll(keepingCapacity: true)
    func attach(_ view: NativeView, belowRun: Bool = false) {
      if belowRun { insert(view, below: run) } else { addSubview(view) }
      overlays.append(view)
    }
    for decoration in doc.decorations {
      switch decoration {
      case .fill(let frame, let color, let opacity):
        let view = NativeView(frame: frame)
        view.setInteractionEnabled(false)
        view.setSurface(background: color.platformColor.withAlphaComponent(opacity))
        attach(view, belowRun: true)
      case .markers(let glyph, let frame, let color):
        let met = style.metrics
        let marker = NativeLabel("", font: met.font())
        marker.attributedText = CLITextBuilder.glyphs(
          glyph, lines: max(1, Int(ceil(frame.height / met.pitch))), color: color, style: style)
        marker.configureAccessibility(isElement: false)
        marker.place(in: frame)
        attach(marker)
      case .region(let frame, let id):
        guard id.hasPrefix(CLITextDecoration.morePrefix), let title = doc.regionLabels[id],
          onMore != nil
        else { continue }
        let key = String(id.dropFirst(CLITextDecoration.morePrefix.count))
        let btn = context.pressable(NativeView(frame: .zero), label: title, id: "cli-more-\(key)") {
          [weak self] in self?.onMore?(key)
        }
        btn.place(in: frame)
        attach(btn)
      }
    }
    for ovf in doc.overflows { attach(makeOverflowView(ovf, palette: doc.text.palette)) }
  }
  fileprivate func addOverflowRules(_ rules: [CLITextDecoration], to layer: CALayer?) {
    for case .fill(let frame, let color, let opacity) in rules {
      let rule = CALayer()
      rule.frame = frame
      rule.backgroundColor = color.platformColor.withAlphaComponent(opacity).cgColor
      layer?.addSublayer(rule)
    }
  }
}
#if os(macOS)
  extension NativeCLIText: NSTextViewDelegate {
    fileprivate func makeOverflowView(_ ovf: CLITextOverflow, palette: MessageTextPalette)
      -> NativeView
    {
      let view = MessageTextOverflowView(
        text: ovf.text, palette: palette, trailingPadding: 0, minimumWidth: ovf.contentWidth)
      view.copyFileCitation = context.copyFileCitation
      (view.textView.delegate, view.textView.wantsLayer) = (self, true)
      view.place(in: ovf.frame)
      view.fit()
      addOverflowRules(ovf.rules, to: view.textView.layer)
      return view
    }
    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
      guard let url = link as? URL ?? (link as? String).flatMap(URL.init(string:)) else {
        return false
      }
      context.openURL(url)
      return true
    }
  }
#else
  extension NativeCLIText {
    fileprivate func makeOverflowView(_ ovf: CLITextOverflow, palette: MessageTextPalette)
      -> NativeView
    {
      let view = UIScrollView(frame: ovf.frame)
      let size = cgSize(ovf.contentWidth, ovf.frame.height)
      let surface = MessageTextSelectionView(usingTextLayoutManager: true)
      surface.configureForTranscript(delegate: run)
      (surface.frame, surface.textContainerInset) = (CGRect(origin: .zero, size: size), .zero)
      (surface.attributedText, view.contentSize) = (ovf.text, size)
      view.addSubview(surface)
      addOverflowRules(ovf.rules, to: surface.layer)
      return view
    }
  }
#endif
nonisolated struct CLIWorkSpec: Hashable, Sendable { var cells: [CLIWorkCell] }
nonisolated struct CLIWorkCell: Hashable, Sendable {
  enum Gap: Hashable, Sendable { case lineSpacing, small }
  var id: String
  var line: CLILineText
  var marker: SRGB?
  var glyph = CLIBullet.glyph
  var details: [CLIWorkDetail] = []
  var gap = Gap.lineSpacing
}
nonisolated enum CLIWorkDetail: Hashable, Sendable {
  case tree(CLIWorkTree)
  case commandLines([String], limit: Int, showsAll: Bool, action: String)
  case diff([CLIDiffFile], limit: Int, action: String)
  case plan(note: String?, steps: [CLIPlanStep])
  case branch(CLILineText, isFirst: Bool, id: String, trees: [CLIWorkTree])
}
nonisolated struct CLIWorkTree: Hashable, Sendable {
  var text: String
  var color: SRGB
  var limit: Int
  var showsAll: Bool
  var action: String
  var indent = 0
}
@MainActor final class CLIWorkExpansions {
  private(set) var (opened, collapsed) = (Set<String>(), Set<String>())
  private(set) var serial = 0
  func isOpen(_ id: String) -> Bool { opened.contains(id) }
  func isCollapsed(_ id: String) -> Bool { collapsed.contains(id) }
  func toggle(_ id: String) {
    opened.toggle(id)
    serial += 1
  }
  func toggleCollapsed(_ id: String) {
    collapsed.toggle(id)
    serial += 1
  }
}
