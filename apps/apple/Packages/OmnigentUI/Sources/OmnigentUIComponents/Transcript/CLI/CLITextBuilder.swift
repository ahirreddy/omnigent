import CoreText
import Foundation
import OmnigentCoreFFI

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif
nonisolated enum CLITextSpec: Hashable, Sendable {
  case styled(String)
  case blocks([MarkdownBlock])
  case source(String, [SourceTinting.Span], SRGB, Range<Int>?)
  case plain(String)
  case linkedPlain(String, [SourceTinting.Span])
  case prompt(String)
  case footer(String)
  case work(CLIWorkSpec)
  case detail(CLIWorkDetail)
  var key: String {
    switch self {
    case .styled(let txt): "s\u{1}" + txt
    case .plain(let txt): "p\u{1}" + txt
    case .prompt(let txt): "u\u{1}" + txt
    case .footer(let txt): "f\u{1}" + txt
    case .blocks, .source, .linkedPlain, .detail: "r\u{1}\(hashValue)"
    case .work(let val): "w\u{1}\(val.hashValue)"
    }
  }
  init?(key: String) {
    guard let sep = key.firstIndex(of: "\u{1}") else { return nil }
    let txt = String(key[key.index(after: sep)...])
    switch key[..<sep] {
    case "s": self = .styled(txt)
    case "p": self = .plain(txt)
    case "u": self = .prompt(txt)
    case "f": self = .footer(txt)
    default: return nil
    }
  }
}
nonisolated struct CLITextUnit: Sendable {
  var range: NSRange
  var padTop, padBottom: CGFloat
}
nonisolated indirect enum CLITextNode: Sendable {
  case text(Int)
  case stack([(gap: CGFloat, node: Self)], roundsChildren: Bool = false)
  case list(items: [Self], compact: CGFloat, loose: CGFloat, threshold: CGFloat)
  case quote(Self, markerX: CGFloat, color: SRGB)
  case table(rows: [Int], rules: [CGFloat], columns: [CLITextColumn], color: SRGB)
  case bar(Self, leading: CGFloat, color: SRGB)
  case marked(Self, glyph: String, color: SRGB)
  case region(Self, id: String)
  case background(Self, leading: CGFloat, color: SRGB, opacity: Double)
  var followsTextWidth: Bool {
    switch self {
    case .text: true
    case .stack(let items, _): items.allSatisfy { $0.node.followsTextWidth }
    default: false
    }
  }
}
nonisolated struct CLITextColumn: Sendable { var leading, width: CGFloat }
nonisolated struct CLITextBuild: @unchecked Sendable {
  var text: AttrStr
  var units: [CLITextUnit]
  var root: CLITextNode
  var labels: [String: String] = [:]
}
nonisolated extension NSAttributedString {
  func paragraph(startingAt loc: Int) -> NSRange {
    let utf16 = string.utf16
    guard loc < utf16.count else { return nsRange(loc, 0) }
    let start = utf16.index(utf16.startIndex, offsetBy: loc)
    let end = utf16[start...].firstIndex(of: 0x0A).map { utf16.index(after: $0) } ?? utf16.endIndex
    return nsRange(loc, utf16.distance(from: start, to: end))
  }
}
nonisolated struct CLITextBuilder {
  let style: CLITextStyle
  let met: CLITextMetrics
  let out = MutAttrStr()
  var units: [CLITextUnit] = []
  var pendingMarker: (text: AttrStr, start: CGFloat)?
  var labels: [String: String] = [:]
  struct Context {
    var indent: CGFloat = 0
    var color: SRGB
    var onLineGrid = false
    var nestedListIndent = 0
  }
  struct InlineBase {
    var color: SRGB
    var weight: PlatformFont.Weight = .regular
    var italic = false
    var underline = false
  }
  init(style: CLITextStyle) { (self.style, met) = (style, style.metrics) }
  private var pal: CLIPalette { style.palette }
  private func run(_ txt: String, _ map: AttrMap) -> AttrStr { .init(string: txt, attributes: map) }
  private func fontStr(_ txt: String) -> AttrStr { .styled(txt, font: met.font()) }
  private func tab(_ align: NSTextAlignment, _ loc: CGFloat) -> NSTextTab {
    .init(textAlignment: align, location: loc)
  }
  static func build(_ spec: CLITextSpec, style: CLITextStyle) -> CLITextBuild {
    var bld = Self(style: style)
    let pal = style.palette
    let root: CLITextNode
    switch spec {
    case .styled(let raw):
      root = bld.blocks(MarkdownCache.shared.blocks(for: raw), in: .init(color: pal.body))
    case .blocks(let list): root = bld.blocks(list, in: .init(color: pal.body))
    case .source(let txt, let spans, let tint, let cmd):
      root = bld.source(txt, color: tint, tintsMD: false, indent: 0, cmd: cmd, refs: spans)
    case .linkedPlain(let txt, let links):
      root = bld.source(txt, color: pal.body, tintsMD: true, indent: 0, refs: links)
    case .plain(let txt): root = bld.source(txt, color: pal.body, tintsMD: true, indent: 0)
    case .prompt(let txt):
      let runs = UserPrompt.runs(txt)
      if runs.count == 1, let only = runs.first, !only.isQuote, !only.isNote {
        let cmd = PromptCommand.range(in: only.text, commands: style.promptCommands)
        root = bld.source(only.text, color: pal.userText, tintsMD: false, indent: 0, cmd: cmd)
      } else {
        let gap = MessageTextMetrics.small
        root = .stack(
          runs.enumerated().map { idx, part in
            let quo = part.isQuote
            let col = part.isQuestion || part.isNote ? pal.dim : (quo ? pal.quote : pal.userText)
            let body = bld.source(part.text, color: col, tintsMD: false, indent: quo ? gap : 0)
            return (idx == 0 ? 0 : gap, quo ? .bar(body, leading: 0, color: pal.quote) : body)
          })
      }
    case .footer(let txt): root = bld.unit(bld.plain(txt, color: pal.dim), indent: 0)
    case .detail(let val): root = bld.detail(val)
    case .work(let val):
      root = .stack(
        val.cells.enumerated().map { ($0 == 0 ? 0 : CLIMetrics.blockGap, bld.cell($1)) },
        roundsChildren: true)
    }
    return bld.finish(root)
  }
  static func glyphs(_ glyph: String, lines: Int, color: SRGB, style: CLITextStyle) -> AttrStr {
    var bld = Self(style: style)
    let col = Array(repeating: glyph, count: max(1, lines)).nlJoined
    return bld.finish(bld.unit(bld.plain(col, color: color), indent: 0)).text
  }
  private func finish(_ root: CLITextNode) -> CLITextBuild {
    if out.string.hasSuffix("\n") {
      let rep = out.length == 1 || out.string.hasSuffix("\n\n") ? " " : ""
      out.replaceCharacters(in: nsRange(out.length - 1, 1), with: rep)
    }
    var kept = units
    if var last = kept.last {
      last.range.length = min(last.range.length, out.length - last.range.location)
      kept[kept.count - 1] = last
    }
    return CLITextBuild(text: .init(attributedString: out), units: kept, root: root, labels: labels)
  }
  @discardableResult private mutating func unit(
    _ content: AttrStr, indent: CGFloat, tabs: [NSTextTab] = [],
    lineBreak: NSLineBreakMode = .byWordWrapping, padTop: CGFloat = 0, padBottom: CGFloat = 0
  ) -> CLITextNode {
    func pStyle(_ ind: CGFloat, _ stops: [NSTextTab], first: CGFloat? = nil)
      -> NSMutableParagraphStyle
    {
      let para = NSMutableParagraphStyle()
      let hgt = met.textKitLineHeight
      (para.minimumLineHeight, para.maximumLineHeight) = (hgt, hgt)
      (para.lineSpacing, para.lineBreakMode) = (met.textKitSpacing, lineBreak)
      (para.firstLineHeadIndent, para.headIndent) = (first ?? ind, ind)
      if !stops.isEmpty { para.tabStops = stops }
      return para
    }
    let (start, para, marker) = (out.length, MutAttrStr(), pendingMarker)
    pendingMarker = nil
    if let marker {
      para.append(marker.text)
      para.append(fontStr("\t"))
    }
    let markLen = para.length
    para.append(content)
    para.append(fontStr("\n"))
    out.append(para)
    let range = nsRange(start, para.length)
    out.addAttribute(.paragraphStyle, value: pStyle(indent, tabs), range: range)
    if let marker {
      let stops = ([tab(.left, indent)] + tabs).sorted { $0.location < $1.location }
      let hung = pStyle(indent, stops, first: marker.start)
      out.addAttribute(.paragraphStyle, value: hung, range: out.paragraph(startingAt: start))
      out.addAttribute(.messageCopy, value: MessageCopyText.omitted, range: nsRange(start, markLen))
    }
    units.append(CLITextUnit(range: range, padTop: padTop, padBottom: padBottom))
    return .text(units.count - 1)
  }
  private func plain(_ txt: String, color: SRGB, wgt: PlatformFont.Weight = .regular) -> AttrStr {
    .styled(txt, font: met.font(weight: wgt), color: color.platformColor)
  }
  private func attrs(_ base: InlineBase) -> AttrMap {
    var map: AttrMap = [.font: met.font(weight: base.weight, italic: base.italic)]
    map[.foregroundColor] = base.color.platformColor
    if base.underline { map[.underlineStyle] = singleUnderline }
    return map
  }
  private func inline(_ text: AttributedString, base: InlineBase) -> AttrStr {
    let (res, runs) = (MutAttrStr(), Array(text.runs))
    for (idx, item) in runs.enumerated() {
      let intent = item.inlinePresentationIntent ?? []
      let (strong, emph) = (intent.contains(.stronglyEmphasized), intent.contains(.emphasized))
      var map = attrs(base)
      map[.font] = met.font(weight: strong ? .bold : base.weight, italic: base.italic || emph)
      if intent.contains(.strikethrough) { map[.strikethroughStyle] = singleUnderline }
      let tint = intent.contains(.code) ? pal.code : (strong ? pal.bold : (emph ? pal.italic : nil))
      if let tint { map[.foregroundColor] = tint.platformColor }
      let label = String(text[item.range].characters)
      guard let link = item.link else {
        res.append(run(label, map))
        continue
      }
      let linkInk = pal.link.platformColor
      (map[.foregroundColor], map[.underlineStyle], map[.link]) = (linkInk, singleUnderline, link)
      res.append(run(label, map))
      let next = idx + 1 < runs.count ? runs[idx + 1].link : nil
      guard next != link, label != link.absoluteString else { continue }
      let around = attrs(base)
      var url = around
      (url[.foregroundColor], url[.underlineStyle], url[.link]) = (linkInk, singleUnderline, link)
      for (part, cur) in [(" (", around), (link.absoluteString, url), (")", around)] {
        res.append(run(part, cur))
      }
    }
    return res
  }
  private mutating func source(
    _ txt: String, color: SRGB, tintsMD: Bool, indent: CGFloat, cmd: Range<Int>? = nil,
    refs: [SourceTinting.Span] = []
  ) -> CLITextNode {
    let (res, font) = (MutAttrStr(), met.font())
    let spans = (tintsMD ? SourceTinting.spans(in: txt) : []) + refs
    SourceTinting.forEachRun(txt, spans: spans) { slice, tint, link in
      let ink = link != nil && tint == .none ? pal.link : (tint.color(in: pal) ?? color)
      var map: AttrMap = [.font: font, .foregroundColor: ink.platformColor]
      if let link { map[.link] = link }
      if link != nil || tint == .link { map[.underlineStyle] = singleUnderline }
      res.append(run(String(slice), map))
    }
    if let cmd, let tint = style.commandTint, cmd.upperBound <= txt.count {
      let start = txt.index(txt.startIndex, offsetBy: cmd.lowerBound)
      let end = txt.index(start, offsetBy: cmd.count)
      res.addAttribute(
        .foregroundColor, value: tint.platformColor, range: NSRange(start..<end, in: txt))
    }
    return unit(res, indent: indent)
  }
  private mutating func blocks(_ list: [MarkdownBlock], in ctx: Context, isListItem: Bool = false)
    -> CLITextNode
  {
    let (char, ind) = (met.character, ctx.indent)
    let items = list.enumerated().map { idx, blk -> (CGFloat, CLITextNode) in
      let gap: CGFloat =
        if idx == 0 { 0 } else if isListItem, case .list = blk { met.lineSpacing } else {
          ctx.onLineGrid ? met.blankLine : met.line
        }
      let node: CLITextNode
      switch blk {
      case .paragraph(let txt):
        node = unit(inline(txt.keepingSoftBreaks, base: .init(color: ctx.color)), indent: ind)
      case .heading(let lvl, let txt):
        let minor = lvl >= 3
        let base = InlineBase(
          color: minor ? pal.strong : pal.heading, weight: lvl <= 3 ? .semibold : .regular,
          italic: minor, underline: lvl == 1)
        let hashes = String(repeating: "#", count: max(1, lvl)) + " "
        let body = MutAttrStr(attributedString: run(hashes, attrs(base)))
        body.append(inline(txt, base: base))
        let mark = MessageAccessibilityMark(.heading(level: lvl))
        body.addAttribute(.messageAccessibility, value: mark, range: nsRange(0, body.length))
        node = unit(body, indent: ind)
      case .code(let lang, let code):
        node = unit(highlighted(code, language: lang, color: ctx.color), indent: ind)
      case .quote(let inner):
        var quoted = ctx
        (quoted.indent, quoted.color) = (ind + char * 2, pal.quote)
        (quoted.onLineGrid, quoted.nestedListIndent) = (true, 0)
        node = .quote(blocks(inner, in: quoted), markerX: ind, color: pal.quote)
      case .list(let ordered, let start, let items):
        node = self.list(ordered: ordered, start: start, items: items, in: ctx)
      case .table(let tbl): node = table(tbl, in: ctx)
      case .rule: node = unit(plain("———", color: ctx.color), indent: ind)
      case .html(let raw): node = unit(plain(raw, color: ctx.color), indent: ind)
      case .image, .videos:
        node = unit(plain(blk.mediaLabel(namingSource: true), color: pal.dim), indent: ind)
      case .math(let tex):
        node = unit(plain(MathText.unicode(tex), color: pal.code), indent: ind + char * 2)
      }
      return (gap, node)
    }
    if items.isEmpty, isListItem { return unit(AttrStr(), indent: ind) }
    return items.count == 1 ? items[0].1 : .stack(items)
  }
  private mutating func list(ordered: Bool, start: Int, items: [MarkdownListItem], in ctx: Context)
    -> CLITextNode
  {
    let (char, hasTask) = (met.character, items.contains { $0.task != .none })
    let cols = ordered ? "\(start + items.count).".count + 1 + (hasTask ? 2 : 0) : 2
    let listX = ctx.indent + char * CGFloat(ctx.nestedListIndent)
    var inner = ctx
    (inner.indent, inner.nestedListIndent) = (listX + char * CGFloat(cols), max(0, 4 - cols))
    let nodes = items.enumerated().map { idx, entry -> CLITextNode in
      let (num, task): (Int?, MarkdownTask) = (ordered ? start + idx : nil, entry.task)
      let glyph = task == .checked ? "☑" : (task == .unchecked ? "☐" : (num != nil ? "" : "•"))
      let mark = MutAttrStr(attributedString: plain(num.map { "\($0). " } ?? "", color: pal.path))
      mark.append(plain(glyph, color: pal.marker))
      let state = task == .checked ? "Done" : (task == .unchecked ? "Not done" : nil)
      let lbl = [num.map(String.init), state].compactMap(\.self).csvJoined
      let kind: MessageAccessibilityMark.Kind =
        task != .none ? .task(label: lbl) : (num.map { .number("\($0)") } ?? .bullet)
      let a11y = MessageAccessibilityMark(kind)
      mark.addAttribute(.messageAccessibility, value: a11y, range: nsRange(0, mark.length))
      pendingMarker = (mark, listX)
      let node = blocks(entry.blocks, in: inner, isListItem: true)
      pendingMarker = nil
      return node
    }
    return .list(
      items: nodes, compact: met.lineSpacing, loose: met.blankLine,
      threshold: met.estimatedLineHeight * 1.5)
  }
  private mutating func table(_ table: MarkdownTable, in ctx: Context) -> CLITextNode {
    let header = table.header.map { inline($0, base: .init(color: pal.strong, weight: .semibold)) }
    let rows = [header] + table.rows.map { $0.map { inline($0, base: .init(color: ctx.color)) } }
    let char = met.character
    var widths = [CGFloat](repeating: 0, count: rows.map(\.count).max() ?? 0)
    for row in rows {
      for (col, cell) in row.enumerated() {
        widths[col] = max(widths[col], met.ceiled(Self.width(of: cell)) + 2 * char)
      }
    }
    var (cols, edge) = ([] as [CLITextColumn], ctx.indent)
    for width in widths {
      cols.append(CLITextColumn(leading: edge, width: width))
      edge += width + 2 * char
    }
    var (rowUnits, rules) = ([] as [Int], [] as [CGFloat])
    let pad = met.points * 0.5
    for (idx, row) in rows.enumerated() {
      var (tabs, line) = ([] as [NSTextTab], MutAttrStr())
      for (col, cell) in row.enumerated() {
        let box = cols[col]
        let align = col < table.alignments.count ? table.alignments[col] : .leading
        let (tAlign, loc): (NSTextAlignment, CGFloat) =
          align == .trailing
          ? (.right, box.leading + box.width - char)
          : align == .center ? (.center, box.leading + box.width / 2) : (.left, box.leading + char)
        tabs.append(tab(tAlign, loc))
        line.append(fontStr("\t"))
        line.append(cell)
      }
      let node = unit(
        line, indent: ctx.indent, tabs: tabs, lineBreak: .byClipping, padTop: pad, padBottom: pad)
      if case .text(let num) = node { rowUnits.append(num) }
      rules.append(idx == 0 ? 2 : (idx == rows.count - 1 ? 0 : 1))
    }
    return .table(rows: rowUnits, rules: rules, columns: cols, color: pal.rule)
  }
  static func width(of text: AttrStr) -> CGFloat {
    CGFloat(CTLineGetTypographicBounds(CTLineCreateWithAttributedString(text), nil, nil, nil))
  }
  private func highlighted(_ code: String, language: String?, color: SRGB) -> AttrStr {
    guard CodeHighlighting.supports(language) else { return plain(code, color: color) }
    let res = MutAttrStr(attributedString: plain(code, color: pal.body))
    let utf16 = code.utf16
    var (pos, offset) = (utf16.startIndex, 0)
    for span in CodeSpanCache.shared.spans(code, language: language)
    where span.range.lowerBound >= offset {
      let (loc, len) = (span.range.lowerBound, span.range.count)
      guard let low = utf16.index(pos, offsetBy: loc - offset, limitedBy: utf16.endIndex),
        let high = utf16.index(low, offsetBy: len, limitedBy: utf16.endIndex),
        String.Index(low, within: code) != nil, String.Index(high, within: code) != nil
      else { continue }
      let ink = CLICodeHighlightCache.color(span.token, pal).platformColor
      res.addAttribute(.foregroundColor, value: ink, range: nsRange(loc, len))
      (pos, offset) = (high, span.range.upperBound)
    }
    return res
  }
  private mutating func cell(_ cell: CLIWorkCell) -> CLITextNode {
    let lineText = text(cell.line)
    labels[cell.id] = lineText.string
    let mark: CLITextNode = .marked(
      unit(lineText, indent: 0), glyph: cell.glyph, color: cell.marker ?? pal.bullet)
    let gap = cell.gap == .lineSpacing ? met.lineSpacing : MessageTextMetrics.extraSmall
    let list: [(gap: CGFloat, node: CLITextNode)] =
      [(0, mark)] + cell.details.map { (gap, detail($0)) }
    return .region(.stack(list, roundsChildren: true), id: cell.id)
  }
  private mutating func detail(_ detail: CLIWorkDetail) -> CLITextNode {
    switch detail {
    case .tree(let val): return tree(val)
    case .commandLines(let lines, let limit, let showsAll, let action):
      let isCut = !showsAll && lines.count > limit
      let shown = isCut ? Array(lines.prefix(limit)) : lines
      var items = shown.enumerated().map { idx, line -> (CGFloat, CLITextNode) in
        let row = branch("│ ", highlighted(line, language: "bash", color: pal.body))
        return (idx == 0 ? 0 : met.lineSpacing, row)
      }
      if isCut {
        pendingMarker = (plain("│ ", color: pal.dim), 0)
        let tail = more(lines.count - shown.count, indent: branchWidth, action: action)
        items.append((items.isEmpty ? 0 : met.lineSpacing, tail))
      }
      return .stack(items)
    case .diff(let files, let limit, let action): return diff(files, limit: limit, action: action)
    case .plan(let note, let steps):
      var rows: [AttrStr] =
        note.map { [.styled($0, font: met.font(italic: true), color: pal.dim.platformColor)] } ?? []
      for step in steps {
        let active = step.status == .inProgress
        var map: AttrMap = [.font: met.font(weight: active ? .bold : .regular)]
        map[.foregroundColor] = (active ? pal.marker : pal.dim).platformColor
        if step.status == .completed { map[.strikethroughStyle] = singleUnderline }
        rows.append(run((step.status == .completed ? "✔ " : "□ ") + step.text, map))
      }
      return .stack(
        rows.enumerated().map {
          ($0 == 0 ? 0 : met.lineSpacing, branch($0 == 0 ? "└ " : "  ", $1))
        })
    case .branch(let txt, let isFirst, let id, let trees):
      let lineText = text(txt)
      labels[id] = lineText.string
      let head = (CGFloat(0), branch(isFirst ? "└ " : "  ", lineText))
      return .region(.stack([head] + trees.map { (met.lineSpacing, tree($0)) }), id: id)
    }
  }
  func text(_ line: CLILineText) -> AttrStr {
    let res = MutAttrStr()
    for part in line.parts {
      res.append(
        part.isShell
          ? highlighted(part.text, language: "bash", color: pal.body)
          : plain(part.text, color: part.color ?? pal.body, wgt: part.bold ? .bold : .regular))
    }
    return res
  }
  private var branchWidth: CGFloat { met.ceiled(Self.width(of: plain("└ ", color: pal.dim))) }
  private mutating func branch(_ prefix: String, _ body: AttrStr, indent: CGFloat = 0)
    -> CLITextNode
  {
    pendingMarker = (plain(prefix, color: pal.dim), indent)
    return unit(body, indent: indent + branchWidth)
  }
  private mutating func more(_ hidden: Int, indent: CGFloat, action: String) -> CLITextNode {
    let (id, txt) = (CLITextDecoration.morePrefix + action, cliMoreLabel(hidden))
    labels[id] = txt
    return .region(unit(plain(txt, color: pal.dim), indent: indent), id: id)
  }
  private mutating func tree(_ tree: CLIWorkTree) -> CLITextNode {
    let lines = tree.text.rawLines
    let isCut = !tree.showsAll && lines.count > tree.limit
    let shown = isCut ? lines.prefix(tree.limit).nlJoined : tree.text
    let ind = met.character * CGFloat(tree.indent)
    pendingMarker = (plain("└ ", color: pal.dim), ind)
    let node = source(shown, color: tree.color, tintsMD: false, indent: ind + branchWidth)
    guard isCut else { return node }
    let tail = more(lines.count - tree.limit, indent: ind + met.character * 2, action: tree.action)
    return .stack([(0, node), (met.lineSpacing, tail)])
  }
  private mutating func diff(_ files: [CLIDiffFile], limit: Int, action: String) -> CLITextNode {
    let shown = CLIDiffFiles.rows(of: files, limit: limit)
    let hidden = files.reduce(0) { $0 + $1.rows.count } - shown.reduce(0) { $0 + $1.count }
    var items: [(CGFloat, CLITextNode)] = []
    let (gap, char, lead) = (met.lineSpacing, met.character, met.character * 2)
    for (idx, pair) in zip(files, shown).enumerated() {
      if files.count > 1 {
        let top = items.isEmpty ? 0 : gap + (idx == 0 ? 0 : met.line)
        var line = CLILineText()
        line.append("└ ", pal.dim)
        line.append(pair.0.path)
        line.appendCounts(pair.0.added, pair.0.removed, pal)
        items.append((top, unit(text(line), indent: 0)))
      }
      let digits = pair.1.compactMap(\.number).max().map { "\($0)".count } ?? 0
      let signX = lead + (digits > 0 ? char * CGFloat(digits + 1) : 0)
      let block: CLITextNode = .stack(
        pair.1.map { row in
          let col =
            row.kind == .added
            ? pal.added
            : row.kind == .removed ? pal.failure : row.kind == .context ? pal.body : pal.dim
          let mark = MutAttrStr()
          var tabs = [tab(.left, signX)]
          if digits > 0 {
            tabs.insert(tab(.right, lead + char * CGFloat(digits)), at: 0)
            mark.append(plain("\t" + (row.number.map(String.init) ?? ""), color: pal.dim))
            mark.append(plain("\t", color: col))
          }
          mark.append(plain(CLIDiffRows.sign(row.kind), color: col))
          pendingMarker = (mark, lead)
          let (pad, body) = (gap / 2, plain(row.text.isEmpty ? " " : row.text, color: col))
          let node = unit(body, indent: signX + char, tabs: tabs, padTop: pad, padBottom: pad)
          let band = row.kind == .added ? pal.added : (row.kind == .removed ? pal.failure : nil)
          return (
            0, band.map { .background(node, leading: lead, color: $0, opacity: 0.12) } ?? node
          )
        })
      items.append((items.isEmpty ? 0 : gap, block))
    }
    if hidden > 0 {
      items.append((items.isEmpty ? 0 : gap, more(hidden, indent: lead, action: action)))
    }
    return .stack(items)
  }
}
