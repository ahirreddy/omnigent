import Foundation

#if os(macOS)
  import AppKit
  import OmnigentCoreFFI
#else
  import UIKit
#endif

nonisolated struct MessageTextBuilder {
  let palette: MessageTextPalette
  var output = NSMutableAttributedString()
  var pendingGap: CGFloat = 0
  var pendingMarker: Marker?
  var lastBlock = 0
  var chrome: [Int: MessageTextChrome] = [:]
  var hasWideBlocks = false
  var topInset: CGFloat = 0
  var previousExtra: CGFloat = 0
  var typesetMath: [String: RenderedRichBlock] = [:]
  var lastBlockIsOpen = false
  var codeIsPlain = false
  var tailStart = 0

  static let codeHeaderHeight = MessageTextMetrics.controlTarget + 2 * MessageTextMetrics.extraSmall
  static let codePadding = MessageTextMetrics.large
  static let codeHeaderControlsWidth =
    MessageTextMetrics.medium + 4.5 * MessageTextMetrics.controlTarget + 3
    * MessageTextMetrics.small
  static let quoteBarWidth: CGFloat = 3

  var ramp: TypeRamp { palette.style.ramp }
  init(palette: MessageTextPalette) { self.palette = palette }

  struct Context {
    var indent: CGFloat = 0
    var quotes: [MessageQuoteBar] = []
    var color: PlatformColor
  }

  struct Marker {
    var text: NSAttributedString
    var start: CGFloat
    var end: CGFloat
  }

  struct Paragraph {
    var content: NSAttributedString
    var lineHeight: CGFloat
    var font: PlatformFont
    var indent: CGFloat
    var tailIndent: CGFloat = 0
    var before: CGFloat = 0
    var after: CGFloat = 0
    var tabs: [NSTextTab] = []
    var mark: MessageBlockMark?
    var lineBreak: NSLineBreakMode = .byWordWrapping
    var keepsDefaultTabs = false
    var spacesUnderGlyphs = true
    var isPlaceholder = false
    var fitsMath = false
  }

  mutating func append(_ blocks: [MarkdownBlock], in context: Context) {
    for (index, block) in blocks.enumerated() {
      pendingGap += ramp.spacing(above: block, after: index > 0 ? blocks[index - 1] : nil)
      append(block, in: context)
    }
  }

  mutating func append(_ block: MarkdownBlock, in context: Context) {
    switch block {
    case .paragraph(let text): prose(text, level: nil, in: context)
    case .heading(let level, let text): prose(text, level: level, in: context)
    case .code(let language, let code): codeBlock(code, language: language, in: context)
    case .quote(let inner):
      var quoted = context
      lastBlock += 1
      quoted.quotes.append(MessageQuoteBar(id: lastBlock, leading: context.indent))
      quoted.indent += Self.quoteBarWidth + MessageTextMetrics.medium
      quoted.color = palette.secondary
      append(inner, in: quoted)
    case .list(let ordered, let start, let items):
      list(ordered: ordered, start: start, items: items, in: context)
    case .table(let table): self.table(table, in: context)
    case .rule: rule(in: context)
    case .html(let raw): lines(raw, font: palette.codeFont, color: palette.secondary, in: context)
    case .image, .videos:
      lines(
        block.mediaLabel(namingSource: false), font: palette.font(size: ramp.body),
        color: palette.secondary, in: context)
    case .math(let tex):
      lines(
        MathText.unicode(tex), font: palette.math(size: ramp.body), color: context.color,
        in: context)
    }
  }

  private mutating func prose(_ text: AttributedString, level: Int?, in context: Context) {
    if level == nil, text.isQuestionReplyQuote {
      let size = ramp.questionQuote
      emit(
        Paragraph(
          content: inline(text, size: size, color: palette.secondary),
          lineHeight: ramp.questionQuoteLineHeight, font: palette.font(size: size),
          indent: context.indent),
        in: context)
      return
    }
    guard let level else {
      let content = inline(text, size: ramp.body, color: context.color, setsMath: true)
      emit(
        Paragraph(
          content: content, lineHeight: ramp.bodyLineHeight, font: palette.font(size: ramp.body),
          indent: context.indent, fitsMath: Self.holdsMath(content)), in: context)
      return
    }
    let size = ramp.heading(level)
    let content = NSMutableAttributedString(
      attributedString: inline(text, size: size, weight: .semibold, color: context.color))
    content.addAttribute(
      .messageAccessibility, value: MessageAccessibilityMark(.heading(level: level)),
      range: NSRange(location: 0, length: content.length))
    MessageTextPlatform.markHeading(content, level: level)
    emit(
      Paragraph(
        content: content, lineHeight: ramp.headingLineHeight(level),
        font: palette.font(size: size, weight: .semibold), indent: context.indent), in: context)
  }

  private mutating func rule(in context: Context) {
    lastBlock += 1
    let font = palette.font(size: ramp.body)
    emit(
      Paragraph(
        content: space(font), lineHeight: 1 + 2 * MessageTextMetrics.extraSmall, font: font,
        indent: context.indent,
        mark: MessageBlockMark(block: lastBlock, role: .rule, indent: context.indent),
        spacesUnderGlyphs: false, isPlaceholder: true), in: context)
  }

  private mutating func lines(
    _ text: String, font: PlatformFont, color: PlatformColor, in context: Context
  ) {
    for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
      let content = NSAttributedString(
        string: String(line), attributes: [.font: font, .foregroundColor: color])
      emit(
        Paragraph(
          content: content, lineHeight: ramp.bodyLineHeight, font: font, indent: context.indent),
        in: context)
    }
  }

  func space(_ font: PlatformFont) -> NSAttributedString {
    NSAttributedString(string: " ", attributes: [.font: font])
  }

  mutating func emit(_ paragraph: Paragraph, in context: Context) {
    let style = NSMutableParagraphStyle()
    let glyphs =
      paragraph.spacesUnderGlyphs
      ? Self.glyphHeight(
        paragraph.font, lineHeight: paragraph.lineHeight, scale: palette.style.scale)
      : paragraph.lineHeight
    let extra = paragraph.lineHeight - glyphs
    style.minimumLineHeight = glyphs
    style.maximumLineHeight = paragraph.fitsMath ? 0 : glyphs
    style.lineSpacing = extra
    style.firstLineHeadIndent = paragraph.indent
    style.headIndent = paragraph.indent
    style.tailIndent = paragraph.tailIndent
    style.paragraphSpacingBefore = max(
      0, pendingGap + paragraph.before + (output.length == 0 ? 0 : previousExtra - extra))
    previousExtra = extra
    style.paragraphSpacing = paragraph.after
    style.lineBreakMode = paragraph.lineBreak
    if !paragraph.keepsDefaultTabs { style.tabStops = paragraph.tabs }
    pendingGap = 0
    if output.length == 0 {
      topInset = style.paragraphSpacingBefore
      style.paragraphSpacingBefore = 0
    }
    let content = NSMutableAttributedString()
    let markerLength = takeMarker(into: content, style: style, for: paragraph)
    content.append(paragraph.content)
    let start = output.length
    output.append(content)
    output.append(NSAttributedString(string: "\n", attributes: [.font: paragraph.font]))
    let range = NSRange(location: start, length: output.length - start)
    output.addAttribute(.paragraphStyle, value: style, range: range)
    if let mark = paragraph.mark { output.addAttribute(.messageBlock, value: mark, range: range) }
    let omitted =
      paragraph.isPlaceholder ? range : NSRange(location: range.location, length: markerLength)
    if omitted.length > 0 {
      output.addAttribute(.messageCopy, value: MessageCopyText.omitted, range: omitted)
    }
    if !context.quotes.isEmpty {
      output.addAttribute(.messageQuotes, value: MessageQuoteMarks(context.quotes), range: range)
    }
  }

  private mutating func takeMarker(
    into content: NSMutableAttributedString, style: NSMutableParagraphStyle,
    for paragraph: Paragraph
  ) -> Int {
    guard let marker = pendingMarker else { return 0 }
    pendingMarker = nil
    let tab = NSAttributedString(string: "\t", attributes: [.font: paragraph.font])
    content.append(tab)
    content.append(marker.text)
    content.append(tab)
    style.firstLineHeadIndent = marker.start
    style.tabStops =
      [
        NSTextTab(textAlignment: .right, location: marker.end),
        NSTextTab(textAlignment: .left, location: paragraph.indent),
      ] + paragraph.tabs
    return content.length
  }

  static func glyphHeight(_ font: PlatformFont, lineHeight: CGFloat, scale: CGFloat) -> CGFloat {
    let scale = max(scale, 1)
    let baseline = (font.pointSize * scale).rounded() / scale
    return min(lineHeight, baseline + (-font.descender).rounded())
  }

  static func holdsMath(_ content: NSAttributedString) -> Bool {
    var found = false
    unsafe content.enumerateAttribute(
      .messageMath, in: NSRange(location: 0, length: content.length)
    ) {
      value, _, _ in if value != nil { found = true }
    }
    return found
  }

  func inline(
    _ linked: AttributedString, size: CGFloat, weight: PlatformFont.Weight = .regular,
    color: PlatformColor, setsMath: Bool = false
  ) -> NSAttributedString {
    let result = NSMutableAttributedString()
    for run in linked.runs {
      let intent = run.inlinePresentationIntent ?? []
      let strong = intent.contains(.stronglyEmphasized)
      var attributes: [NSAttributedString.Key: Any] = [.foregroundColor: color]
      if let url = run.link { attributes[.link] = url }
      if let path = run[WorkspacePathAttribute.self] { attributes[.messageFileCitation] = path }
      if setsMath, let tex = run[MathSpanAttribute.self] {
        attributes[.font] = palette.math(size: size)
        let unicode = String(linked[run.range].characters)
        if let typeset = typesetMath[tex] {
          result.append(math(typeset, unicode: unicode, color: color, attributes: attributes))
          continue
        }
      } else if intent.contains(.code) {
        attributes[.font] = palette.inlineCode(size: size * TypeRamp.codeScale, strong: strong)
        attributes[.backgroundColor] = palette.inlineCodeBackground
      } else {
        attributes[.font] = palette.font(
          size: size, weight: strong ? .bold : weight, italic: intent.contains(.emphasized))
      }
      if intent.contains(.strikethrough) {
        attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
      }
      if run[PromptCommandAttribute.self] == true { attributes[.foregroundColor] = palette.accent }
      result.append(
        NSAttributedString(string: String(linked[run.range].characters), attributes: attributes))
    }
    return result
  }

  private func math(
    _ typeset: RenderedRichBlock, unicode: String, color: PlatformColor,
    attributes: [NSAttributedString.Key: Any]
  ) -> NSAttributedString {
    guard let image = MessageTextPlatform.tinted(typeset.image, color: color) else {
      return NSAttributedString(string: unicode, attributes: attributes)
    }
    let attachment = NSTextAttachment()
    attachment.image = MessageTextPlatform.clear(typeset.size)
    attachment.bounds = CGRect(origin: .zero, size: typeset.size)
    let piece = NSMutableAttributedString(attachment: attachment)
    var attributes = attributes
    attributes[.messageCopy] = MessageCopyText(unicode)
    attributes[.messageMath] = MessageMathMark(
      image: image, size: typeset.size, baseline: typeset.baseline)
    piece.addAttributes(attributes, range: NSRange(location: 0, length: piece.length))
    return piece
  }

  mutating func list(ordered: Bool, start: Int, items: [MarkdownListItem], in context: Context) {
    let font = palette.font(size: ramp.body)
    for (index, item) in items.enumerated() {
      if index > 0 { pendingGap += TypeRamp.listSpacing }
      let marker = marker(ordered: ordered, number: start + index, task: item.task, font: font)
      let width = max(ordered ? 22 : 12, marker.size().width.rounded(.up))
      var inner = context
      inner.indent = context.indent + width + MessageTextMetrics.small
      pendingMarker = Marker(text: marker, start: context.indent, end: context.indent + width)
      switch item.blocks.first {
      case .paragraph, .heading: break
      default:
        emit(
          Paragraph(
            content: NSAttributedString(), lineHeight: ramp.bodyLineHeight, font: font,
            indent: inner.indent, isPlaceholder: true), in: inner)
      }
      append(item.blocks, in: inner)
    }
  }

  private func marker(ordered: Bool, number: Int, task: MarkdownTask, font: PlatformFont)
    -> NSAttributedString
  {
    if task != .none, let checkbox = checkbox(checked: task == .checked, font: font) {
      let marked = NSMutableAttributedString(attributedString: checkbox)
      marked.addAttribute(
        .messageAccessibility,
        value: MessageAccessibilityMark(.task(label: task == .checked ? "Done" : "Not done")),
        range: NSRange(location: 0, length: marked.length))
      return marked
    }
    let text = ordered ? "\(number)." : "\u{2022}"
    return NSAttributedString(
      string: text,
      attributes: [
        .font: ordered
          ? PlatformFont.monospacedDigitSystemFont(ofSize: ramp.body, weight: ramp.weight(.regular))
          : font,
        .foregroundColor: palette.secondary,
        .messageAccessibility: MessageAccessibilityMark(ordered ? .number(text) : .bullet),
      ])
  }

  private func checkbox(checked: Bool, font: PlatformFont) -> NSAttributedString? {
    guard
      let image = MessageTextPlatform.symbol(
        checked ? "checkmark.square.fill" : "square", size: ramp.body,
        color: checked ? palette.text : palette.secondary,
        description: checked ? "Done" : "Not done")
    else { return nil }
    let attachment = NSTextAttachment()
    attachment.image = image
    attachment.bounds = CGRect(
      x: 0, y: ((font.capHeight - image.size.height) / 2).rounded(),
      width: image.size.width, height: image.size.height)
    return NSAttributedString(attachment: attachment)
  }

  mutating func codeBlock(_ code: String, language: String?, in context: Context) {
    lastBlock += 1
    let block = lastBlock
    hasWideBlocks = true
    chrome[block] = .code(code: code, language: language)
    let label = NSAttributedString(
      string: CodeLanguageName.label(for: language),
      attributes: [.font: palette.sectionFont, .foregroundColor: palette.secondary])
    let glyphs = palette.codeHeaderBaseline + (-palette.sectionFont.descender).rounded()
    emit(
      Paragraph(
        content: label, lineHeight: glyphs, font: palette.sectionFont,
        indent: context.indent + MessageTextMetrics.medium,
        tailIndent: -Self.codeHeaderControlsWidth, after: Self.codeHeaderHeight + 1 - glyphs,
        mark: MessageBlockMark(block: block, role: .codeHeader, indent: context.indent),
        lineBreak: .byTruncatingTail, spacesUnderGlyphs: false, isPlaceholder: true), in: context)
    let colored = palette.highlighted(code, language: language, plain: codeIsPlain)
    let lines = Self.lineRanges(in: colored.string)
    for (index, range) in lines.enumerated() {
      let isLast = index == lines.count - 1
      emit(
        Paragraph(
          content: colored.attributedSubstring(from: range), lineHeight: ramp.codeLineHeight,
          font: palette.codeFont, indent: context.indent + Self.codePadding,
          tailIndent: -Self.codePadding,
          before: index == 0 ? Self.codePadding : 0, after: isLast ? Self.codePadding : 0,
          mark: MessageBlockMark(
            block: block, role: .codeLine(isLast: isLast), indent: context.indent),
          keepsDefaultTabs: true), in: context)
    }
  }

  static func lineRanges(in text: String) -> [NSRange] {
    var ranges: [NSRange] = []
    var location = 0
    for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
      let length = line.utf16.count
      ranges.append(NSRange(location: location, length: length))
      location += length + 1
    }
    return ranges
  }

  mutating func table(_ table: MarkdownTable, in context: Context) {
    lastBlock += 1
    let block = lastBlock
    chrome[block] = .table(table)
    let padding = MessageTextMetrics.small
    let cellInset = MessageTableColumns.cellInset
    let bodyFont = palette.font(size: ramp.body)
    emit(
      Paragraph(
        content: space(bodyFont), lineHeight: MessageTextMetrics.tableControlsHeight + padding,
        font: bodyFont, indent: context.indent, after: padding,
        mark: MessageBlockMark(
          block: block,
          role: .tableToolbar(palette.style.tableColors, rightToLeft: palette.style.isRightToLeft),
          indent: context.indent),
        spacesUnderGlyphs: false, isPlaceholder: true), in: context)
    hasWideBlocks = true
    let header = table.header.map {
      inline($0, size: ramp.body, weight: .semibold, color: context.color)
    }
    let rows = table.rows.map { $0.map { inline($0, size: ramp.body, color: context.color) } }
    let all = [header] + rows
    let columns = MessageTableColumns(
      widths: MessageTableColumns.widths(of: all), alignments: table.alignments,
      indent: context.indent + cellInset)
    let tab = NSAttributedString(string: "\t", attributes: [.font: bodyFont])
    for (index, cells) in all.enumerated() {
      let isHeader = index == 0
      let isLast = index == all.count - 1
      let content = NSMutableAttributedString()
      for (column, cell) in cells.enumerated() {
        if column > 0 || columns.leadsWithTab { content.append(tab) }
        content.append(cell)
      }
      let role = MessageBlockMark.Role.tableRow(
        isHeader: isHeader, isLast: isLast, width: columns.width + 2 * cellInset)
      emit(
        Paragraph(
          content: content, lineHeight: ramp.bodyLineHeight,
          font: palette.font(size: ramp.body, weight: isHeader ? .semibold : .regular),
          indent: context.indent + cellInset, before: MessageTextMetrics.tableRowPadding,
          after: MessageTextMetrics.tableRowPadding + (isLast ? padding : 1), tabs: columns.tabs,
          mark: MessageBlockMark(
            block: block, role: role, indent: context.indent, tableColumns: columns),
          lineBreak: .byClipping), in: context)
    }
  }

  mutating func document(_ blocks: [MarkdownBlock]) -> MessageTextDocument {
    for (index, block) in blocks.enumerated() {
      appendTopLevel(
        block, after: index > 0 ? blocks[index - 1] : nil, isLast: index == blocks.count - 1)
    }
    return finish()
  }

  fileprivate mutating func appendTopLevel(
    _ block: MarkdownBlock, after previous: MarkdownBlock?, isLast: Bool
  ) {
    pendingGap += ramp.spacing(above: block, after: previous)
    if isLast {
      tailStart = output.length
      codeIsPlain = lastBlockIsOpen
    }
    append(block, in: Context(color: palette.text))
  }

  fileprivate func openDocument(
    _ tail: MarkdownBlock?, after previous: MarkdownBlock?, origin: MessageTextClosedPrefix.Origin
  ) -> MessageTextDocument {
    var draft = self
    draft.output = NSMutableAttributedString(attributedString: output)
    draft.lastBlockIsOpen = true
    if let tail { draft.appendTopLevel(tail, after: previous, isLast: true) }
    return draft.finish(origin: origin)
  }

  private func finish(origin: MessageTextClosedPrefix.Origin? = nil) -> MessageTextDocument {
    var preserved = tailStart
    if output.string.hasSuffix("\n") {
      let last = NSRange(location: output.length - 1, length: 1)
      preserved = min(preserved, last.location)
      if output.length == 1 || output.string.hasSuffix("\n\n") {
        output.replaceCharacters(in: last, with: " ")
      } else {
        output.deleteCharacters(in: last)
      }
    }
    return MessageTextDocument(
      text: NSAttributedString(attributedString: output), palette: palette, chrome: chrome,
      hasWideBlocks: hasWideBlocks, topInset: topInset, tailStart: preserved,
      endsOpen: lastBlockIsOpen, prefixOrigin: origin)
  }
}

nonisolated extension MessageTextPalette {
  var codeHeaderBaseline: CGFloat {
    let scale = max(style.scale, 1)
    let top = (MessageTextBuilder.codeHeaderHeight - style.ramp.bodyLineHeight) / 2
    return ((top + sectionFont.pointSize) * scale).rounded() / scale
  }

  func highlighted(_ code: String, language: String?, plain: Bool) -> NSMutableAttributedString {
    let colored = NSMutableAttributedString(
      string: code, attributes: [.font: codeFont, .foregroundColor: text])
    guard !plain, CodeHighlighting.supports(language) else { return colored }
    for span in CodeSpanCache.shared.spans(code, language: language) {
      let range = NSRange(location: span.range.lowerBound, length: span.range.count)
      guard range.location >= 0, NSMaxRange(range) <= colored.length else { continue }
      colored.addAttribute(.foregroundColor, value: color(span.token), range: range)
    }
    return colored
  }
}

nonisolated struct MessageTableColumns {
  static let minimum: CGFloat = 40
  static let maximum: CGFloat = 360
  static let cellInset = MessageTextMetrics.small + MessageTextMetrics.large
  static let spacing = 2 * MessageTextMetrics.large
  static let widest: CGFloat = 600

  let tabs: [NSTextTab]
  let leadsWithTab: Bool
  let width: CGFloat
  private let widths: [CGFloat]
  private let alignments: [MarkdownAlignment]
  private let indent: CGFloat

  init(widths: [CGFloat], alignments: [MarkdownAlignment], indent: CGFloat) {
    self.widths = widths
    self.alignments = alignments
    self.indent = indent
    var tabs: [NSTextTab] = []
    var start = indent
    for (column, width) in widths.enumerated() {
      switch column < alignments.count ? alignments[column] : .leading {
      case .leading: tabs.append(NSTextTab(textAlignment: .left, location: start))
      case .center: tabs.append(NSTextTab(textAlignment: .center, location: start + width / 2))
      case .trailing: tabs.append(NSTextTab(textAlignment: .right, location: start + width))
      }
      start += width + Self.spacing
    }
    leadsWithTab = alignments.first.map { $0 != .leading } ?? false
    if !leadsWithTab, !tabs.isEmpty { tabs.removeFirst() }
    self.tabs = tabs
    width = Self.totalWidth(for: widths)
  }

  func tabs(filling lineWidth: CGFloat) -> [NSTextTab] {
    let available = lineWidth - indent - Self.cellInset
    guard available > width else { return tabs }
    return Self(
      widths: Self.fittedWidths(widths, filling: available), alignments: alignments, indent: indent
    ).tabs
  }

  static func fittedWidths(_ widths: [CGFloat], filling available: CGFloat) -> [CGFloat] {
    guard !widths.isEmpty, available > totalWidth(for: widths) else { return widths }
    var remaining = available - CGFloat(widths.count - 1) * spacing
    var count = widths.count
    var share = remaining / CGFloat(count)
    for minimum in widths.sorted(by: >) where minimum > share {
      remaining -= minimum
      count -= 1
      share = remaining / CGFloat(count)
    }
    return widths.map { max($0, share) }
  }

  static func totalWidth(for widths: [CGFloat]) -> CGFloat {
    widths.reduce(0, +) + CGFloat(max(0, widths.count - 1)) * spacing
  }

  static func widths(of rows: [[NSAttributedString]]) -> [CGFloat] {
    naturalWidths(of: rows).map { min($0, maximum) }
  }

  private static func naturalWidths(of rows: [[NSAttributedString]]) -> [CGFloat] {
    var widths: [CGFloat] = []
    for row in rows {
      for (column, cell) in row.enumerated() {
        let width = max(minimum, cell.size().width.rounded(.up))
        if column < widths.count {
          widths[column] = max(widths[column], width)
        } else {
          widths.append(width)
        }
      }
    }
    return widths
  }

  static func fits(
    _ table: MarkdownTable, ramp: TypeRamp, reportWidth: (CGFloat) -> Void = { _ in }
  ) -> Bool {
    let regular = PlatformFont.systemFont(ofSize: ramp.body, weight: ramp.weight(.regular))
    let bold = PlatformFont.systemFont(ofSize: ramp.body, weight: ramp.weight(.semibold))
    func plain(_ cell: AttributedString, _ font: PlatformFont) -> NSAttributedString {
      NSAttributedString(string: String(cell.characters), attributes: [.font: font])
    }
    let rows =
      [table.header.map { plain($0, bold) }] + table.rows.map { $0.map { plain($0, regular) } }
    let widths = naturalWidths(of: rows)
    let width = totalWidth(for: widths)
    guard width <= widest, widths.allSatisfy({ $0 <= maximum }) else { return false }
    reportWidth(width + 2 * cellInset)
    return true
  }
}

nonisolated final class MessageTextStreamBuilder {
  private var prefix: MessageTextBuilder
  private var closed: [MarkdownBlock] = []
  private var origin = MessageTextClosedPrefix.Origin()

  init(palette: MessageTextPalette) { prefix = MessageTextBuilder(palette: palette) }

  func document(_ blocks: [MarkdownBlock]) -> MessageTextDocument {
    let completed = blocks.dropLast()
    if !completed.starts(with: closed) {
      prefix = MessageTextBuilder(palette: prefix.palette)
      closed.removeAll(keepingCapacity: true)
      origin = MessageTextClosedPrefix.Origin()
    }
    for block in completed.dropFirst(closed.count) {
      prefix.appendTopLevel(block, after: closed.last, isLast: false)
      closed.append(block)
    }
    return prefix.openDocument(blocks.last, after: closed.last, origin: origin)
  }
}

nonisolated struct MessageTextClosedPrefix {
  final class Origin: Sendable {}
  let length: Int
  let origin: Origin?

  func unchangedLength(
    from oldText: NSAttributedString, to nextText: NSAttributedString, with next: Self,
    upTo storageLength: Int
  ) -> Int {
    let limit = max(0, min(length, next.length, oldText.length, nextText.length, storageLength))
    guard limit > 0 else { return 0 }
    if let origin, origin === next.origin { return limit }
    var start = 0
    for (index, pair) in zip(oldText.string.utf16, nextText.string.utf16).prefix(limit).enumerated()
    {
      guard pair.0 == pair.1 else { return start }
      let end = index + 1
      if pair.0 == 0x0A || end == limit {
        let range = NSRange(location: start, length: end - start)
        guard
          oldText.attributedSubstring(from: range).isEqual(
            to: nextText.attributedSubstring(from: range))
        else { return start }
        start = end
      }
    }
    return start
  }
}

nonisolated extension MessageTextDocument {
  static func unchangedPrefix(
    of old: MessageTextDocument, and next: MessageTextDocument, upTo length: Int
  ) -> Int {
    old.closedPrefix.unchangedLength(
      from: old.text, to: next.text, with: next.closedPrefix, upTo: length)
  }
}
