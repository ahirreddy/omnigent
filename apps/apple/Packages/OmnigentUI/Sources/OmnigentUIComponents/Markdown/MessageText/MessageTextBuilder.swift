import Foundation

#if os(macOS)
  import AppKit
  import OmnigentCoreFFI
#else
  import UIKit
#endif
private typealias A11yMark = MessageAccessibilityMark
private typealias Platform = MessageTextPlatform
private typealias Met = MTMetrics

nonisolated struct MessageTextBuilder {
  let palette: MTPalette
  var output = MutAttrStr()
  var (pendingGap, topInset, previousExtra) = (CGFloat(0), CGFloat(0), CGFloat(0))
  var pendingMarker: (text: AttrStr, start: CGFloat, end: CGFloat)?
  var (lastBlock, tailStart) = (0, 0)
  var chrome: [Int: MTChrome] = [:]
  var (hasWideBlocks, lastBlockIsOpen, codeIsPlain) = (false, false, false)
  var typesetMath: [String: RichImg] = [:]
  static let codeHeaderControlsWidth = Met.medium + 4.5 * Met.controlTarget + 3 * Met.small
  var ramp: TypeRamp { palette.style.ramp }
  init(palette: MTPalette) { self.palette = palette }
  struct Context {
    var indent: CGFloat = 0
    var quotes: [MessageQuoteBar] = []
    var color: PlatformColor
  }
  mutating func append(_ blocks: [MDBlock], in ctx: Context) {
    for (idx, blk) in blocks.enumerated() {
      pendingGap += ramp.spacing(above: blk, after: idx > 0 ? blocks[idx - 1] : nil)
      append(blk, in: ctx)
    }
  }
  mutating func append(_ block: MDBlock, in ctx: Context) {
    switch block {
    case .paragraph(let text): prose(text, level: nil, in: ctx)
    case .heading(let level, let text): prose(text, level: level, in: ctx)
    case .code(let lang, let code): codeBlock(code, language: lang, in: ctx)
    case .quote(let inner):
      var quoted = ctx
      lastBlock += 1
      quoted.quotes.append(.init(id: lastBlock, leading: ctx.indent))
      (quoted.indent, quoted.color) = (
        ctx.indent + Met.quoteBarWidth + Met.medium, palette.secondary
      )
      append(inner, in: quoted)
    case .list(let ordered, let start, let items):
      list(ordered: ordered, start: start, items: items, in: ctx)
    case .table(let tbl): self.table(tbl, in: ctx)
    case .rule:
      lastBlock += 1
      let font = palette.font(size: ramp.body)
      emit(
        .styled(" ", font: font), lineH: 1 + 2 * Met.extraSmall, font: font, in: ctx,
        mark: .init(block: lastBlock, role: .rule, indent: ctx.indent), glyphSpace: false,
        placeholder: true)
    case .html(let raw): lines(raw, font: palette.codeFont, color: palette.secondary, in: ctx)
    case .image, .videos:
      lines(
        block.mediaLabel(namingSource: false), font: palette.font(size: ramp.body),
        color: palette.secondary, in: ctx)
    case .math(let tex):
      lines(MathText.unicode(tex), font: palette.math(size: ramp.body), color: ctx.color, in: ctx)
    }
  }
  private mutating func prose(_ text: AStr, level: Int?, in ctx: Context) {
    if level == nil, text.isQuestionReplyQuote {
      let size = ramp.questionQuote
      let content = inline(text, size: size, color: palette.secondary)
      emit(content, lineH: ramp.questionQuoteLineHeight, font: palette.font(size: size), in: ctx)
      return
    }
    guard let level else {
      let content = inline(text, size: ramp.body, color: ctx.color, setsMath: true)
      let fitMath = !content.collect(.messageMath) { $0 }.isEmpty
      emit(
        content, lineH: ramp.bodyLineHeight, font: palette.font(size: ramp.body), in: ctx,
        fitMath: fitMath)
      return
    }
    let size = ramp.heading(level)
    let raw = inline(text, size: size, weight: .semibold, color: ctx.color)
    let content = MutAttrStr(attributedString: raw)
    content.addAttribute(
      .messageAccessibility, value: A11yMark(.heading(level: level)), range: content.fullRange)
    #if os(iOS)
      content.addAttribute(.accessibilityTextHeadingLevel, value: level, range: content.fullRange)
    #endif
    let font = palette.font(size: size, weight: .semibold)
    emit(content, lineH: ramp.headingLineHeight(level), font: font, in: ctx)
  }
  private mutating func lines(
    _ text: String, font: PlatformFont, color: PlatformColor, in ctx: Context
  ) {
    for line in text.rawLines {
      emit(
        .styled(String(line), font: font, color: color), lineH: ramp.bodyLineHeight, font: font,
        in: ctx)
    }
  }
  private mutating func emit(
    _ content: AttrStr, lineH: CGFloat, font: PlatformFont, in ctx: Context,
    indent: CGFloat? = nil, tail: CGFloat = 0, before: CGFloat = 0, after: CGFloat = 0,
    tabs: [NSTextTab] = [], mark: MTMark? = nil, breakMode: NSLineBreakMode = .byWordWrapping,
    keepTabs: Bool = false, glyphSpace: Bool = true, placeholder: Bool = false,
    fitMath: Bool = false
  ) {
    let (style, lead) = (MutPara(), indent ?? ctx.indent)
    let glyphs =
      glyphSpace ? Self.glyphHeight(font, lineHeight: lineH, scale: palette.style.scale) : lineH
    let extra = lineH - glyphs
    (style.minimumLineHeight, style.maximumLineHeight) = (glyphs, fitMath ? 0 : glyphs)
    (style.lineSpacing, style.firstLineHeadIndent, style.headIndent) = (extra, lead, lead)
    let gap = max(0, pendingGap + before + (output.length == 0 ? 0 : previousExtra - extra))
    (style.tailIndent, style.paragraphSpacingBefore, previousExtra) = (tail, gap, extra)
    (style.paragraphSpacing, style.lineBreakMode, pendingGap) = (after, breakMode, 0)
    if !keepTabs { style.tabStops = tabs }
    if output.length == 0 { (topInset, style.paragraphSpacingBefore) = (gap, 0) }
    let built = MutAttrStr()
    var markerLen = 0
    if let marker = pendingMarker {
      pendingMarker = nil
      let tab = AttrStr.styled("\t", font: font)
      for piece in [tab, marker.text, tab] { built.append(piece) }
      style.firstLineHeadIndent = marker.start
      let stops: [NSTextTab] = [
        .init(textAlignment: .right, location: marker.end),
        .init(textAlignment: .left, location: lead),
      ]
      (style.tabStops, markerLen) = (stops + tabs, built.length)
    }
    built.append(content)
    let start = output.length
    output.append(built)
    output.add("\n", font: font)
    let rng = nsRange(start, output.length - start)
    output.addAttribute(.paragraphStyle, value: style, range: rng)
    if let mark { output.addAttribute(.messageBlock, value: mark, range: rng) }
    let omitted = placeholder ? rng : nsRange(rng.location, markerLen)
    if omitted.length > 0 {
      output.addAttribute(.messageCopy, value: MessageCopyText.omitted, range: omitted)
    }
    if !ctx.quotes.isEmpty {
      output.addAttribute(.messageQuotes, value: MessageQuoteMarks(ctx.quotes), range: rng)
    }
  }
  static func glyphHeight(_ font: PlatformFont, lineHeight: CGFloat, scale: CGFloat) -> CGFloat {
    let scale = max(scale, 1)
    return min(lineHeight, (font.pointSize * scale).rounded() / scale + (-font.descender).rounded())
  }
  func inline(
    _ linked: AStr, size: CGFloat, weight: PlatformFont.Weight = .regular, color: PlatformColor,
    setsMath: Bool = false
  ) -> AttrStr {
    let res = MutAttrStr()
    for run in linked.runs {
      let intent = run.inlinePresentationIntent ?? []
      let strong = intent.contains(.stronglyEmphasized)
      var attrs: AttrMap = [.foregroundColor: color]
      if let url = run.link { attrs[.link] = url }
      if let path = run[WorkspacePathAttribute.self] { attrs[.messageFileCitation] = path }
      if setsMath, let tex = run[MathSpanAttribute.self] {
        attrs[.font] = palette.math(size: size)
        if let typeset = typesetMath[tex] {
          let uni = String(linked[run.range].characters)
          res.append(math(typeset, unicode: uni, color: color, attrs: attrs))
          continue
        }
      } else if intent.contains(.code) {
        attrs[.font] = palette.inlineCode(size: size * TypeRamp.codeScale, strong: strong)
        attrs[.backgroundColor] = palette.inlineCodeBackground
      } else {
        attrs[.font] = palette.font(
          size: size, weight: strong ? .bold : weight, italic: intent.contains(.emphasized))
      }
      if intent.contains(.strikethrough) { attrs[.strikethroughStyle] = singleUnderline }
      if run[PromptCommandAttribute.self] == true { attrs[.foregroundColor] = palette.accent }
      res.append(AttrStr(string: String(linked[run.range].characters), attributes: attrs))
    }
    return res
  }
  private func math(
    _ typeset: RichImg, unicode: String, color: PlatformColor, attrs: AttrMap
  ) -> AttrStr {
    guard let image = Platform.tinted(typeset.image, color: color) else {
      return AttrStr(string: unicode, attributes: attrs)
    }
    let att = NSTextAttachment()
    (att.image, att.bounds) = (
      Platform.clear(typeset.size), CGRect(origin: .zero, size: typeset.size)
    )
    let piece = MutAttrStr(attachment: att)
    var attrs = attrs
    attrs[.messageCopy] = MessageCopyText(unicode)
    attrs[.messageMath] = MessageMathMark(
      image: image, size: typeset.size, baseline: typeset.baseline)
    piece.addAttributes(attrs, range: piece.fullRange)
    return piece
  }
  private mutating func list(ordered: Bool, start: Int, items: [MarkdownListItem], in ctx: Context)
  {
    let font = palette.font(size: ramp.body)
    for (idx, item) in items.enumerated() {
      if idx > 0 { pendingGap += TypeRamp.listSpacing }
      let mark = marker(ordered: ordered, number: start + idx, task: item.task, font: font)
      let wid = max(ordered ? 22 : 12, mark.size().width.rounded(.up))
      var inner = ctx
      inner.indent = ctx.indent + wid + Met.small
      pendingMarker = (mark, ctx.indent, ctx.indent + wid)
      switch item.blocks.first {
      case .paragraph, .heading: break
      default: emit(AttrStr(), lineH: ramp.bodyLineHeight, font: font, in: inner, placeholder: true)
      }
      append(item.blocks, in: inner)
    }
  }
  private func marker(ordered: Bool, number: Int, task: MarkdownTask, font: PlatformFont) -> AttrStr
  {
    if task != .none {
      let chk = task == .checked
      let (sym, color, label) = (
        chk ? "checkmark.square.fill" : "square", chk ? palette.text : palette.secondary,
        chk ? "Done" : "Not done"
      )
      if let img = Platform.symbol(sym, size: ramp.body, color: color, description: label) {
        let att = NSTextAttachment()
        let top = ((font.capHeight - img.size.height) / 2).rounded()
        (att.image, att.bounds) = (img, cgRect(0, top, img.size.width, img.size.height))
        let marked = MutAttrStr(attachment: att)
        marked.addAttribute(
          .messageAccessibility, value: A11yMark(.task(label: label)), range: marked.fullRange)
        return marked
      }
    }
    let text = ordered ? "\(number)." : "\u{2022}"
    let markFont =
      ordered
      ? PlatformFont.monospacedDigitSystemFont(ofSize: ramp.body, weight: ramp.weight(.regular))
      : font
    return AttrStr(
      string: text,
      attributes: [
        .font: markFont, .foregroundColor: palette.secondary,
        .messageAccessibility: A11yMark(ordered ? .number(text) : .bullet),
      ])
  }
  private mutating func codeBlock(_ code: String, language: String?, in ctx: Context) {
    lastBlock += 1
    let blk = lastBlock
    (hasWideBlocks, chrome[blk]) = (true, .code(code: code, language: language))
    let glyphs = palette.codeHeaderBaseline + (-palette.sectionFont.descender).rounded()
    let title = AttrStr.styled(
      CodeLanguageName.label(for: language), font: palette.sectionFont, color: palette.secondary)
    emit(
      title, lineH: glyphs, font: palette.sectionFont, in: ctx, indent: ctx.indent + Met.medium,
      tail: -Self.codeHeaderControlsWidth, after: Met.codeHeaderHeight + 1 - glyphs,
      mark: .init(block: blk, role: .codeHeader, indent: ctx.indent), breakMode: .byTruncatingTail,
      glyphSpace: false, placeholder: true)
    let colored = palette.highlighted(code, language: language, plain: codeIsPlain)
    let (lines, pad) = (Self.lineRanges(in: colored.string), Met.codePadding)
    for (idx, rng) in lines.enumerated() {
      let isLast = idx == lines.count - 1
      let mark = MTMark(block: blk, role: .codeLine(isLast: isLast), indent: ctx.indent)
      emit(
        colored.attributedSubstring(from: rng), lineH: ramp.codeLineHeight, font: palette.codeFont,
        in: ctx, indent: ctx.indent + pad, tail: -pad, before: idx == 0 ? pad : 0,
        after: isLast ? pad : 0, mark: mark, keepTabs: true)
    }
  }
  static func lineRanges(in text: String) -> [NSRange] {
    var (ranges, loc) = ([] as [NSRange], 0)
    for line in text.rawLines {
      let len = line.utf16.count
      ranges.append(nsRange(loc, len))
      loc += len + 1
    }
    return ranges
  }
  private mutating func table(_ table: MDTable, in ctx: Context) {
    lastBlock += 1
    let (blk, pad, inset) = (lastBlock, Met.small, MTCols.cellInset)
    (chrome[blk], hasWideBlocks) = (.table(table), true)
    let bodyFont = palette.font(size: ramp.body)
    let barRole = MTMark.Role.tableToolbar(
      palette.style.tableColors, rightToLeft: palette.style.isRightToLeft)
    emit(
      .styled(" ", font: bodyFont), lineH: Met.tableControlsHeight + pad, font: bodyFont, in: ctx,
      after: pad, mark: .init(block: blk, role: barRole, indent: ctx.indent), glyphSpace: false,
      placeholder: true)
    let all =
      [table.header.map { inline($0, size: ramp.body, weight: .semibold, color: ctx.color) }]
      + table.rows.map { $0.map { inline($0, size: ramp.body, color: ctx.color) } }
    let cols = MTCols(
      widths: MTCols.widths(of: all), alignments: table.alignments, indent: ctx.indent + inset)
    let (tab, rowPad) = (AttrStr.styled("\t", font: bodyFont), Met.tableRowPadding)
    for (idx, cells) in all.enumerated() {
      let (isHeader, isLast, content) = (idx == 0, idx == all.count - 1, MutAttrStr())
      for (col, cell) in cells.enumerated() {
        if col > 0 || cols.leadsWithTab { content.append(tab) }
        content.append(cell)
      }
      let role = MTMark.Role.tableRow(
        isHeader: isHeader, isLast: isLast, width: cols.width + 2 * inset)
      let font = palette.font(size: ramp.body, weight: isHeader ? .semibold : .regular)
      emit(
        content, lineH: ramp.bodyLineHeight, font: font, in: ctx, indent: ctx.indent + inset,
        before: rowPad, after: rowPad + (isLast ? pad : 1), tabs: cols.tabs,
        mark: .init(block: blk, role: role, indent: ctx.indent, tableColumns: cols),
        breakMode: .byClipping)
    }
  }
  mutating func document(_ blocks: [MDBlock]) -> MsgDoc {
    for (idx, blk) in blocks.enumerated() {
      appendTopLevel(blk, after: idx > 0 ? blocks[idx - 1] : nil, isLast: idx == blocks.count - 1)
    }
    return finish()
  }
  fileprivate mutating func appendTopLevel(_ block: MDBlock, after prev: MDBlock?, isLast: Bool) {
    pendingGap += ramp.spacing(above: block, after: prev)
    if isLast { (tailStart, codeIsPlain) = (output.length, lastBlockIsOpen) }
    append(block, in: .init(color: palette.text))
  }
  fileprivate func finish(origin: MessageTextClosedPrefix.Origin? = nil) -> MsgDoc {
    var preserved = tailStart
    if output.string.hasSuffix("\n") {
      let last = nsRange(output.length - 1, 1)
      preserved = min(preserved, last.location)
      let keepSpace = output.length == 1 || output.string.hasSuffix("\n\n")
      if keepSpace {
        output.replaceCharacters(in: last, with: " ")
      } else {
        output.deleteCharacters(in: last)
      }
    }
    return MsgDoc(
      text: AttrStr(attributedString: output), palette: palette, chrome: chrome,
      hasWideBlocks: hasWideBlocks, topInset: topInset, tailStart: preserved,
      endsOpen: lastBlockIsOpen, prefixOrigin: origin)
  }
}
nonisolated extension MessageTextPalette {
  var codeHeaderBaseline: CGFloat {
    let scale = max(style.scale, 1)
    let raw = (Met.codeHeaderHeight - style.ramp.bodyLineHeight) / 2 + sectionFont.pointSize
    return (raw * scale).rounded() / scale
  }
  func highlighted(_ code: String, language: String?, plain: Bool) -> MutAttrStr {
    let colored = MutAttrStr(string: code, attributes: [.font: codeFont, .foregroundColor: text])
    guard !plain, CodeHighlighting.supports(language) else { return colored }
    for span in CodeSpanCache.shared.spans(code, language: language) {
      let rng = nsRange(span.range.lowerBound, span.range.count)
      if rng.location >= 0, NSMaxRange(rng) <= colored.length {
        colored.addAttribute(.foregroundColor, value: color(span.token), range: rng)
      }
    }
    return colored
  }
}
nonisolated struct MessageTableColumns {
  static let (minimum, maximum, widest) = (CGFloat(40), CGFloat(360), CGFloat(600))
  static let (cellInset, spacing) = (Met.small + Met.large, 2 * Met.large)
  let tabs: [NSTextTab]
  let leadsWithTab: Bool
  let width: CGFloat
  private let widths: [CGFloat]
  private let alignments: [MDAlign]
  private let indent: CGFloat
  init(widths: [CGFloat], alignments: [MDAlign], indent: CGFloat) {
    (self.widths, self.alignments, self.indent) = (widths, alignments, indent)
    var (tabs, start) = ([] as [NSTextTab], indent)
    for (col, wid) in widths.enumerated() {
      let align = col < alignments.count ? alignments[col] : .leading
      let tabAlign: NSTextAlignment =
        align == .center ? .center : align == .trailing ? .right : .left
      let loc = align == .center ? start + wid / 2 : align == .trailing ? start + wid : start
      tabs.append(.init(textAlignment: tabAlign, location: loc))
      start += wid + Self.spacing
    }
    leadsWithTab = alignments.first.map { $0 != .leading } ?? false
    if !leadsWithTab, !tabs.isEmpty { tabs.removeFirst() }
    (self.tabs, width) = (tabs, Self.totalWidth(for: widths))
  }
  func tabs(filling lineWidth: CGFloat) -> [NSTextTab] {
    let avail = lineWidth - indent - Self.cellInset
    guard avail > width else { return tabs }
    return Self(
      widths: Self.fittedWidths(widths, filling: avail), alignments: alignments, indent: indent
    )
    .tabs
  }
  static func fittedWidths(_ widths: [CGFloat], filling available: CGFloat) -> [CGFloat] {
    guard !widths.isEmpty, available > totalWidth(for: widths) else { return widths }
    var (rem, cnt) = (available - CGFloat(widths.count - 1) * spacing, widths.count)
    var share = rem / CGFloat(cnt)
    for minimum in widths.sorted(by: >) where minimum > share {
      (rem, cnt) = (rem - minimum, cnt - 1)
      share = rem / CGFloat(cnt)
    }
    return widths.map { max($0, share) }
  }
  static func totalWidth(for widths: [CGFloat]) -> CGFloat {
    widths.reduce(0, +) + CGFloat(max(0, widths.count - 1)) * spacing
  }
  static func widths(of rows: [[AttrStr]]) -> [CGFloat] {
    naturalWidths(of: rows).map { min($0, maximum) }
  }
  private static func naturalWidths(of rows: [[AttrStr]]) -> [CGFloat] {
    var widths: [CGFloat] = []
    for row in rows {
      for (col, cell) in row.enumerated() {
        let wid = max(minimum, cell.size().width.rounded(.up))
        if col < widths.count { widths[col] = max(widths[col], wid) } else { widths.append(wid) }
      }
    }
    return widths
  }
  static func fits(_ table: MDTable, ramp: TypeRamp, reportWidth: (CGFloat) -> Void = { _ in })
    -> Bool
  {
    let reg = PlatformFont.systemFont(ofSize: ramp.body, weight: ramp.weight(.regular))
    let bold = PlatformFont.systemFont(ofSize: ramp.body, weight: ramp.weight(.semibold))
    let rows =
      [table.header.map { AttrStr.styled(String($0.characters), font: bold) }]
      + table.rows.map { $0.map { AttrStr.styled(String($0.characters), font: reg) } }
    let widths = naturalWidths(of: rows)
    let wid = totalWidth(for: widths)
    guard wid <= widest, widths.allSatisfy({ $0 <= maximum }) else { return false }
    reportWidth(wid + 2 * cellInset)
    return true
  }
}
nonisolated final class MessageTextStreamBuilder {
  private var prefix: MessageTextBuilder
  private var closed: [MDBlock] = []
  private var origin = MessageTextClosedPrefix.Origin()
  init(palette: MTPalette) { prefix = .init(palette: palette) }
  func document(_ blocks: [MDBlock]) -> MsgDoc {
    let completed = blocks.dropLast()
    if !completed.starts(with: closed) {
      (prefix, origin) = (.init(palette: prefix.palette), .init())
      closed.removeAll(keepingCapacity: true)
    }
    for block in completed.dropFirst(closed.count) {
      prefix.appendTopLevel(block, after: closed.last, isLast: false)
      closed.append(block)
    }
    var draft = prefix
    (draft.output, draft.lastBlockIsOpen) = (MutAttrStr(attributedString: prefix.output), true)
    if let tail = blocks.last { draft.appendTopLevel(tail, after: closed.last, isLast: true) }
    return draft.finish(origin: origin)
  }
}
nonisolated struct MessageTextClosedPrefix {
  final class Origin: Sendable {}
  let length: Int
  let origin: Origin?
  func unchangedLength(
    from oldText: AttrStr, to nextText: AttrStr, with next: Self, upTo maxLen: Int
  ) -> Int {
    let limit = max(0, min(length, next.length, oldText.length, nextText.length, maxLen))
    guard limit > 0 else { return 0 }
    if let origin, origin === next.origin { return limit }
    var start = 0
    for (idx, pair) in zip(oldText.string.utf16, nextText.string.utf16).prefix(limit).enumerated() {
      guard pair.0 == pair.1 else { return start }
      let end = idx + 1
      if pair.0 == 0x0A || end == limit {
        let rng = nsRange(start, end - start)
        guard
          oldText.attributedSubstring(from: rng).isEqual(
            to: nextText.attributedSubstring(from: rng))
        else { return start }
        start = end
      }
    }
    return start
  }
}
nonisolated extension MessageTextDocument {
  static func unchangedPrefix(of old: MsgDoc, and next: MsgDoc, upTo length: Int) -> Int {
    old.closedPrefix.unchangedLength(
      from: old.text, to: next.text, with: next.closedPrefix, upTo: length)
  }
}
