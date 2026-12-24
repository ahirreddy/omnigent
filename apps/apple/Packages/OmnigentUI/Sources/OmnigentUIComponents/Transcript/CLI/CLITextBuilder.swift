import CoreText
import Foundation
import OmnigentCoreFFI

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// What a CLI text cell draws: agent output in Plain or Styled rendering, a user's prompt, the
/// dim line under a settled turn, or a turn's tool work.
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

  /// The spec as one string, for the prewarm's queue; tool work goes by its hash, which the
  /// prewarm looks up (``CLITextPrewarm``).
  var key: String {
    switch self {
    case .styled(let text): "s\u{1}" + text
    case .plain(let text): "p\u{1}" + text
    case .prompt(let text): "u\u{1}" + text
    case .footer(let text): "f\u{1}" + text
    case .blocks, .source, .linkedPlain, .detail: "r\u{1}\(hashValue)"
    case .work(let work): "w\u{1}\(work.hashValue)"
    }
  }

  init?(key: String) {
    guard let separator = key.firstIndex(of: "\u{1}") else { return nil }
    let text = String(key[key.index(after: separator)...])
    switch key[..<separator] {
    case "s": self = .styled(text)
    case "p": self = .plain(text)
    case "u": self = .prompt(text)
    case "f": self = .footer(text)
    default: return nil
    }
  }
}

/// One CLI text's character range and the space kept above and below it, such as table padding.
nonisolated struct CLITextUnit: Sendable {
  var range: NSRange
  var padTop: CGFloat = 0
  var padBottom: CGFloat = 0
}

/// How a CLI block stacks its texts once TextKit has counted the lines.
nonisolated indirect enum CLITextNode: Sendable {
  /// One text, by its unit's index.
  case text(Int)
  /// Native stacks round each child's height to whole points before adding the gaps.
  case stack([CLITextStackItem], roundsChildren: Bool = false)
  /// A list's items: a line spacing apart, or a blank line once one is taller than `threshold`.
  case list(items: [Self], compact: CGFloat, loose: CGFloat, threshold: CGFloat)
  /// A quote, with its column of `>` markers at `markerX`.
  case quote(Self, markerX: CGFloat, color: SRGB)
  /// A table's rows, the rule under each, and its columns.
  case table(rows: [Int], rules: [CGFloat], columns: [CLITextColumn], color: SRGB)
  /// A prompt's quoted run, with the bar at `leading` beside it.
  case bar(Self, leading: CGFloat, color: SRGB)
  /// A text whose first line has `glyph` hanging in the gutter before it.
  case marked(Self, glyph: String, color: SRGB)
  /// A node the reader acts on, by `id`: its frame across the text's width.
  case region(Self, id: String)
  /// A node on a band of `color` from `leading` across the text's width.
  case background(Self, leading: CGFloat, color: SRGB, opacity: Double)
}

extension CLITextNode {
  /// Plain stacks need only their text's width. Other nodes also place controls, bands or rules.
  nonisolated var followsTextWidth: Bool {
    switch self {
    case .text: true
    case .stack(let items, _): items.allSatisfy { $0.node.followsTextWidth }
    default: false
    }
  }
}

/// A node in a stack and the gap above it.
nonisolated struct CLITextStackItem: Sendable {
  var gap: CGFloat
  var node: CLITextNode
}

/// A table column's leading edge and width, its padding included.
nonisolated struct CLITextColumn: Sendable {
  var leading: CGFloat
  var width: CGFloat
}

/// A CLI block built as one attributed string, its texts and how they stack.
nonisolated struct CLITextBuild: @unchecked Sendable {
  var text: NSAttributedString
  var units: [CLITextUnit]
  var root: CLITextNode
  /// What each region reads as, by its id: a tool work line's text, or "… +N lines".
  var labels: [String: String] = [:]
}

nonisolated extension NSAttributedString {
  /// The range of the paragraph starting at `location`, its line break included: the text's
  /// paragraphs end at line breaks only.
  func paragraph(startingAt location: Int) -> NSRange {
    let utf16 = string.utf16
    guard location < utf16.count else { return NSRange(location: location, length: 0) }
    let start = utf16.index(utf16.startIndex, offsetBy: location)
    let end = utf16[start...].firstIndex(of: 0x0A).map { utf16.index(after: $0) } ?? utf16.endIndex
    return NSRange(location: location, length: utf16.distance(from: start, to: end))
  }
}

// MARK: - CLITextBuilder

/// Builds a CLI block as paragraph units and markers, including off the main actor.
/// CLITextLayout positions the units using the same spacing as the separate controls.
nonisolated struct CLITextBuilder {
  let style: CLITextStyle
  let metrics: CLITextMetrics
  let output = NSMutableAttributedString()
  var units: [CLITextUnit] = []
  /// A list item's marker, which the next text's first line starts with.
  var pendingMarker: Marker?
  /// What each region reads as, by its id.
  var labels: [String: String] = [:]

  /// A list item's marker and where its column starts.
  struct Marker {
    var text: NSAttributedString
    var start: CGFloat
  }

  /// Where a block sits: its leading edge, its text color, and what its views read from the
  /// environment (``EnvironmentValues/cliQuoteLineGrid``,
  /// ``EnvironmentValues/cliNestedListIndent``).
  struct Context {
    var indent: CGFloat = 0
    var color: SRGB
    var onLineGrid = false
    var nestedListIndent = 0
  }

  /// The look of a run of inline text before its own emphasis.
  struct InlineBase {
    var color: SRGB
    var weight: PlatformFont.Weight = .regular
    var italic = false
    var underline = false
  }

  init(style: CLITextStyle) {
    self.style = style
    metrics = style.metrics
  }

  var palette: CLIPalette { style.palette }

  /// Builds `spec`.
  static func build(_ spec: CLITextSpec, style: CLITextStyle) -> CLITextBuild {
    var builder = Self(style: style)
    let root: CLITextNode
    switch spec {
    case .styled(let markdown):
      root = builder.blocks(
        MarkdownCache.shared.blocks(for: markdown), in: Context(color: style.palette.body))
    case .blocks(let blocks):
      root = builder.blocks(blocks, in: Context(color: style.palette.body))
    case .source(let text, let spans, let tint, let command):
      root = builder.source(
        text, color: tint, tintsMarkdown: false, indent: 0,
        command: command, referenceSpans: spans)
    case .linkedPlain(let text, let links):
      root = builder.source(
        text, color: style.palette.body, tintsMarkdown: true, indent: 0, referenceSpans: links)
    case .plain(let text):
      root = builder.source(text, color: style.palette.body, tintsMarkdown: true, indent: 0)
    case .prompt(let text):
      root = builder.prompt(text)
    case .footer(let text):
      root = builder.unit(builder.plain(text, color: style.palette.dim), indent: 0)
    case .detail(let detail):
      root = builder.detail(detail)
    case .work(let work):
      root = builder.work(work)
    }
    return builder.finish(root)
  }

  /// `lines` lines of `glyph` on the text's pitch: a quote's column of markers, a block's bullet.
  static func glyphs(_ glyph: String, lines: Int, color: SRGB, style: CLITextStyle)
    -> NSAttributedString
  {
    var builder = Self(style: style)
    let column = Array(repeating: glyph, count: max(1, lines)).joined(separator: "\n")
    return builder.finish(builder.unit(builder.plain(column, color: color), indent: 0)).text
  }

  /// The text built so far, without its last line break.
  private func finish(_ root: CLITextNode) -> CLITextBuild {
    if output.string.hasSuffix("\n") {
      let last = NSRange(location: output.length - 1, length: 1)
      // An empty last paragraph keeps a space, so it keeps its line.
      if output.length == 1 || output.string.hasSuffix("\n\n") {
        output.replaceCharacters(in: last, with: " ")
      } else {
        output.deleteCharacters(in: last)
      }
    }
    var units = units
    if var last = units.last {
      last.range.length = min(last.range.length, output.length - last.range.location)
      units[units.count - 1] = last
    }
    return CLITextBuild(
      text: NSAttributedString(attributedString: output), units: units, root: root,
      labels: labels)
  }

  // MARK: Texts

  /// Appends one text: `content`, which may hold several paragraphs, at `indent`, its cells on
  /// `tabs` when it has any.
  @discardableResult
  mutating func unit(
    _ content: NSAttributedString, indent: CGFloat, tabs: [NSTextTab] = [],
    lineBreak: NSLineBreakMode = .byWordWrapping, padTop: CGFloat = 0, padBottom: CGFloat = 0
  ) -> CLITextNode {
    let start = output.length
    let paragraph = NSMutableAttributedString()
    let marker = pendingMarker
    pendingMarker = nil
    if let marker {
      paragraph.append(marker.text)
      paragraph.append(NSAttributedString(string: "\t", attributes: [.font: metrics.font()]))
    }
    let markerLength = paragraph.length
    paragraph.append(content)
    paragraph.append(NSAttributedString(string: "\n", attributes: [.font: metrics.font()]))
    output.append(paragraph)
    let range = NSRange(location: start, length: paragraph.length)
    output.addAttribute(
      .paragraphStyle, value: paragraphStyle(indent: indent, tabs: tabs, lineBreak: lineBreak),
      range: range)
    if let marker {
      // The marker hangs in its column on the first line only; a copy leaves it out, as the
      // CLI's marker is a view of its own.
      let stops = ([NSTextTab(textAlignment: .left, location: indent)] + tabs)
        .sorted { $0.location < $1.location }
      let hung = paragraphStyle(indent: indent, tabs: stops, lineBreak: lineBreak)
      hung.firstLineHeadIndent = marker.start
      output.addAttribute(.paragraphStyle, value: hung, range: output.paragraph(startingAt: start))
      output.addAttribute(
        .messageCopy, value: MessageCopyText.omitted,
        range: NSRange(location: start, length: markerLength))
    }
    units.append(CLITextUnit(range: range, padTop: padTop, padBottom: padBottom))
    return .text(units.count - 1)
  }

  /// Adjusts TextKit's paragraph spacing to match the CLI line pitch.
  private func paragraphStyle(indent: CGFloat, tabs: [NSTextTab], lineBreak: NSLineBreakMode)
    -> NSMutableParagraphStyle
  {
    let style = NSMutableParagraphStyle()
    style.minimumLineHeight = metrics.textKitLineHeight
    style.maximumLineHeight = metrics.textKitLineHeight
    style.lineSpacing = metrics.textKitSpacing
    style.firstLineHeadIndent = indent
    style.headIndent = indent
    if !tabs.isEmpty { style.tabStops = tabs }
    style.lineBreakMode = lineBreak
    return style
  }

  /// `text` in the CLI font and `color`.
  func plain(_ text: String, color: SRGB, weight: PlatformFont.Weight = .regular)
    -> NSAttributedString
  {
    NSAttributedString(
      string: text,
      attributes: [.font: metrics.font(weight: weight), .foregroundColor: color.platformColor])
  }

  // MARK: Inline text

  /// The attributes of inline text with no emphasis of its own.
  func attributes(_ base: InlineBase) -> [NSAttributedString.Key: Any] {
    var attributes: [NSAttributedString.Key: Any] = [
      .font: metrics.font(weight: base.weight, italic: base.italic),
      .foregroundColor: base.color.platformColor,
    ]
    if base.underline { attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue }
    return attributes
  }

  /// Inline markdown restyled with CLI colors, as ``CLIInline`` styles it: code green, bold and
  /// italic in the emphasis colors, links blue and underlined with their URL after them.
  func inline(_ text: AttributedString, base: InlineBase) -> NSAttributedString {
    let result = NSMutableAttributedString()
    let runs = Array(text.runs)
    for (index, run) in runs.enumerated() {
      let intent = run.inlinePresentationIntent ?? []
      let strong = intent.contains(.stronglyEmphasized)
      var styled = attributes(base)
      styled[.font] = metrics.font(
        weight: strong ? .bold : base.weight,
        italic: base.italic || intent.contains(.emphasized))
      if intent.contains(.strikethrough) {
        styled[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
      }
      if intent.contains(.code) {
        styled[.foregroundColor] = palette.code.platformColor
      } else if strong {
        styled[.foregroundColor] = palette.bold.platformColor
      } else if intent.contains(.emphasized) {
        styled[.foregroundColor] = palette.italic.platformColor
      }
      let label = String(text[run.range].characters)
      guard let link = run.link else {
        result.append(NSAttributedString(string: label, attributes: styled))
        continue
      }
      styled[.foregroundColor] = palette.link.platformColor
      styled[.underlineStyle] = NSUnderlineStyle.single.rawValue
      styled[.link] = link
      result.append(NSAttributedString(string: label, attributes: styled))
      let next = index + 1 < runs.count ? runs[index + 1].link : nil
      // The URL follows the link text, as a terminal shows it, unless the text is the URL.
      guard next != link, label != link.absoluteString else { continue }
      let around = attributes(base)
      var url = around
      url[.foregroundColor] = palette.link.platformColor
      url[.underlineStyle] = NSUnderlineStyle.single.rawValue
      url[.link] = link
      result.append(NSAttributedString(string: " (", attributes: around))
      result.append(NSAttributedString(string: link.absoluteString, attributes: url))
      result.append(NSAttributedString(string: ")", attributes: around))
    }
    return result
  }

  // MARK: Plain

  /// Source text exactly as written (``CLISourceText``): markdown syntax tinted when
  /// `tintsMarkdown`, web addresses and markdown links linked and underlined.
  mutating func source(
    _ text: String, color: SRGB, tintsMarkdown: Bool, indent: CGFloat,
    command: Range<Int>? = nil, referenceSpans: [SourceTinting.Span] = []
  ) -> CLITextNode {
    let spans = tintsMarkdown ? SourceTinting.spans(in: text) : []
    let colored = tinted(text, spans: spans + referenceSpans, color: color)
    guard let command, let commandTint = style.commandTint, command.upperBound <= text.count
    else { return unit(colored, indent: indent) }
    // A sent prompt's leading command, in the command color (``PromptCommand``).
    let marked = NSMutableAttributedString(attributedString: colored)
    let start = text.index(text.startIndex, offsetBy: command.lowerBound)
    let end = text.index(start, offsetBy: command.count)
    marked.addAttribute(
      .foregroundColor, value: commandTint.platformColor, range: NSRange(start..<end, in: text))
    return unit(marked, indent: indent)
  }

  /// `text` colored by `spans`, as ``SourceTinting/attributed(_:spans:palette:cursor:)`` colors
  /// it: later (inner) spans win over the ones around them.
  private func tinted(_ text: String, spans: [SourceTinting.Span], color: SRGB)
    -> NSAttributedString
  {
    let utf8 = text.utf8
    var tints = [SourceTint](repeating: .none, count: utf8.count)
    var links = SourceLinks(text)
    for span in spans {
      for index in span.range where index < tints.count { tints[index] = span.tint }
      if let link = span.link { links.claim(span.range, for: link) }
    }
    let result = NSMutableAttributedString()
    let font = metrics.font()
    var start = 0
    var startIndex = utf8.startIndex
    while start < tints.count {
      var end = start + 1
      while end < tints.count, tints[end] == tints[start], links.isSame(end, start) { end += 1 }
      // Span edges come from the parser, so they fall on character boundaries.
      let endIndex = utf8.index(startIndex, offsetBy: end - start)
      var attributes: [NSAttributedString.Key: Any] = [
        .font: font, .foregroundColor: (tint(tints[start]) ?? color).platformColor,
      ]
      if let link = links.url(at: start) {
        attributes[.link] = link
        if tints[start] == .none { attributes[.foregroundColor] = palette.link.platformColor }
        attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
      } else if tints[start] == .link {
        attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
      }
      result.append(
        NSAttributedString(string: String(text[startIndex..<endIndex]), attributes: attributes))
      start = end
      startIndex = endIndex
    }
    return result
  }

  private func tint(_ tint: SourceTint) -> SRGB? {
    switch tint {
    case .none: nil
    case .heading: palette.heading
    case .bold: palette.bold
    case .italic: palette.italic
    case .code, .fence: palette.code
    case .link: palette.link
    }
  }

}

// MARK: Prompts

nonisolated extension CLITextBuilder {
  /// A user's prompt as ``CLIUserText`` draws it: the text as typed, quoted runs in the quote
  /// color beside a bar, an answered question's quoted line and a design subject dim, a small
  /// gap apart.
  private mutating func prompt(_ text: String) -> CLITextNode {
    let runs = UserPrompt.runs(text)
    if runs.count == 1, let only = runs.first, !only.isQuote, !only.isNote {
      return source(
        only.text, color: palette.userText, tintsMarkdown: false, indent: 0,
        command: PromptCommand.range(in: only.text, commands: style.promptCommands))
    }
    let gap = MessageTextMetrics.small
    var items: [CLITextStackItem] = []
    for (index, run) in runs.enumerated() {
      let node: CLITextNode
      if run.isQuestion || run.isNote {
        node = source(run.text, color: palette.dim, tintsMarkdown: false, indent: 0)
      } else if run.isQuote {
        node = .bar(
          source(run.text, color: palette.quote, tintsMarkdown: false, indent: gap), leading: 0,
          color: palette.quote)
      } else {
        node = source(run.text, color: palette.userText, tintsMarkdown: false, indent: 0)
      }
      items.append(CLITextStackItem(gap: index == 0 ? 0 : gap, node: node))
    }
    return .stack(items)
  }
}

// MARK: - Blocks

// MARK: Styled

nonisolated extension CLITextBuilder {
  /// A stack of blocks, as ``CLIBlocks`` spaces them.
  mutating func blocks(
    _ blocks: [MarkdownBlock], in context: Context, isListItem: Bool = false
  ) -> CLITextNode {
    var items: [CLITextStackItem] = []
    for (index, block) in blocks.enumerated() {
      var gap: CGFloat = 0
      if index > 0 {
        if isListItem, case .list = block {
          gap = metrics.lineSpacing
        } else {
          gap = context.onLineGrid ? metrics.blankLine : metrics.line
        }
      }
      items.append(CLITextStackItem(gap: gap, node: self.block(block, in: context)))
    }
    // An empty item still shows its marker, on a line of its own.
    if items.isEmpty, isListItem {
      return unit(NSAttributedString(), indent: context.indent)
    }
    return items.count == 1 ? items[0].node : .stack(items)
  }

  private mutating func block(_ block: MarkdownBlock, in context: Context) -> CLITextNode {
    let character = metrics.character
    switch block {
    case .paragraph(let text):
      return unit(
        inline(text.keepingSoftBreaks, base: InlineBase(color: context.color)),
        indent: context.indent)
    case .heading(let level, let text):
      return heading(level: level, text: text, in: context)
    case .code(let language, let code):
      return unit(
        highlighted(code, language: language, color: context.color), indent: context.indent)
    case .quote(let inner):
      var quoted = context
      quoted.indent += character * 2
      quoted.color = palette.quote
      quoted.onLineGrid = true
      quoted.nestedListIndent = 0
      return .quote(blocks(inner, in: quoted), markerX: context.indent, color: palette.quote)
    case .list(let ordered, let start, let items):
      return list(ordered: ordered, start: start, items: items, in: context)
    case .table(let table):
      return self.table(table, in: context)
    case .rule:
      return unit(plain("\u{2014}\u{2014}\u{2014}", color: context.color), indent: context.indent)
    case .html(let raw):
      return unit(plain(raw, color: context.color), indent: context.indent)
    case .image, .videos:
      return unit(
        plain(block.mediaLabel(namingSource: true), color: palette.dim), indent: context.indent)
    case .math(let tex):
      return unit(
        plain(MathText.unicode(tex), color: palette.code), indent: context.indent + character * 2)
    }
  }

  /// `#` markers kept: bold and underlined, bold, bold italic, then italic alone from the fourth
  /// level down.
  private mutating func heading(level: Int, text: AttributedString, in context: Context)
    -> CLITextNode
  {
    let minor = level >= 3
    let base = InlineBase(
      color: minor ? palette.strong : palette.heading,
      weight: level <= 3 ? .semibold : .regular, italic: minor, underline: level == 1)
    let content = NSMutableAttributedString(
      string: String(repeating: "#", count: max(1, level)) + " ", attributes: attributes(base))
    content.append(inline(text, base: base))
    content.addAttribute(
      .messageAccessibility, value: MessageAccessibilityMark(.heading(level: level)),
      range: NSRange(location: 0, length: content.length))
    return unit(content, indent: context.indent)
  }

  /// A list as ``CLIListView`` draws it: markers in a column, the items' blocks beside it.
  private mutating func list(
    ordered: Bool, start: Int, items: [MarkdownListItem], in context: Context
  ) -> CLITextNode {
    let hasTask = items.contains { $0.task != .none }
    let columns = ordered ? "\(start + items.count).".count + 1 + (hasTask ? 2 : 0) : 2
    let listX = context.indent + metrics.character * CGFloat(context.nestedListIndent)
    var inner = context
    inner.indent = listX + metrics.character * CGFloat(columns)
    inner.nestedListIndent = max(0, CLIListView.nestedColumns - columns)
    var nodes: [CLITextNode] = []
    for (index, item) in items.enumerated() {
      pendingMarker = Marker(
        text: marker(number: ordered ? start + index : nil, task: item.task), start: listX)
      nodes.append(blocks(item.blocks, in: inner, isListItem: true))
      pendingMarker = nil
    }
    return .list(
      items: nodes, compact: metrics.lineSpacing, loose: metrics.blankLine,
      threshold: metrics.estimatedLineHeight * 1.5)
  }

  /// Numbers in the path blue, bullets and checkboxes in the marker color.
  private func marker(number: Int?, task: MarkdownTask) -> NSAttributedString {
    let marker = NSMutableAttributedString(
      string: number.map { "\($0). " } ?? "",
      attributes: [.font: metrics.font(), .foregroundColor: palette.path.platformColor])
    marker.append(
      NSAttributedString(
        string: CLIListMarker.glyph(ordered: number != nil, task: task),
        attributes: [.font: metrics.font(), .foregroundColor: palette.marker.platformColor]))
    let mark: MessageAccessibilityMark.Kind =
      switch (number, task) {
      case (_, .checked), (_, .unchecked): .task(label: CLIListMarker.label(number, task: task))
      case (let number?, .none): .number("\(number)")
      case (nil, .none): .bullet
      }
    marker.addAttribute(
      .messageAccessibility, value: MessageAccessibilityMark(mark),
      range: NSRange(location: 0, length: marker.length))
    return marker
  }

  // MARK: Tables

  /// A table as ``CLITableView`` draws it: each row a line, its cells on tab stops in columns as
  /// wide as their widest cell, the rules under the rows drawn beside the text.
  private mutating func table(_ table: MarkdownTable, in context: Context) -> CLITextNode {
    let header = table.header.map {
      inline($0, base: InlineBase(color: palette.strong, weight: .semibold))
    }
    let body = table.rows.map { row in
      row.map { inline($0, base: InlineBase(color: context.color)) }
    }
    let rows = [header] + body
    let columns = columns(of: rows, at: context.indent)
    var units: [Int] = []
    var rules: [CGFloat] = []
    let pad = metrics.points * 0.5
    for (index, row) in rows.enumerated() {
      var tabs: [NSTextTab] = []
      let line = NSMutableAttributedString()
      for (column, cell) in row.enumerated() {
        let alignment = column < table.alignments.count ? table.alignments[column] : .leading
        tabs.append(tab(in: columns[column], alignment: alignment))
        line.append(NSAttributedString(string: "\t", attributes: [.font: metrics.font()]))
        line.append(cell)
      }
      let node = unit(
        line, indent: context.indent, tabs: tabs, lineBreak: .byClipping, padTop: pad,
        padBottom: pad)
      if case .text(let unit) = node { units.append(unit) }
      rules.append(index == 0 ? 2 : (index == rows.count - 1 ? 0 : 1))
    }
    return .table(rows: units, rules: rules, columns: columns, color: palette.rule)
  }

  /// Columns as wide as their widest cell and its padding, two characters apart, from `leading`.
  private func columns(of rows: [[NSAttributedString]], at leading: CGFloat) -> [CLITextColumn] {
    let character = metrics.character
    var widths = [CGFloat](repeating: 0, count: rows.map(\.count).max() ?? 0)
    for row in rows {
      for (column, cell) in row.enumerated() {
        widths[column] = max(
          widths[column], metrics.ceiled(Self.width(of: cell)) + 2 * character)
      }
    }
    var columns: [CLITextColumn] = []
    var edge = leading
    for width in widths {
      columns.append(CLITextColumn(leading: edge, width: width))
      edge += width + 2 * character
    }
    return columns
  }

  /// Where a cell's text goes in its column: after its padding, before it, or centered.
  private func tab(in column: CLITextColumn, alignment: MarkdownAlignment) -> NSTextTab {
    let character = metrics.character
    return switch alignment {
    case .leading: NSTextTab(textAlignment: .left, location: column.leading + character)
    case .trailing:
      NSTextTab(textAlignment: .right, location: column.leading + column.width - character)
    case .center: NSTextTab(textAlignment: .center, location: column.leading + column.width / 2)
    }
  }

  /// A line's typographic width.
  static func width(of text: NSAttributedString) -> CGFloat {
    CGFloat(CTLineGetTypographicBounds(CTLineCreateWithAttributedString(text), nil, nil, nil))
  }

  // MARK: Code

  /// Fenced code in the terminal's colors (``CLICodeHighlightCache``), or plain in the block's
  /// color for a language the highlighter doesn't know.
  func highlighted(_ code: String, language: String?, color: SRGB) -> NSAttributedString {
    guard CodeHighlighting.supports(language) else { return plain(code, color: color) }
    let result = NSMutableAttributedString(attributedString: plain(code, color: palette.body))
    let utf16 = code.utf16
    var position = utf16.startIndex
    var offset = 0
    for span in CodeSpanCache.shared.spans(code, language: language)
    where span.range.lowerBound >= offset {
      // A span that runs past the end or splits a character is left out, as
      // CodeHighlighting leaves it.
      guard
        let lower = utf16.index(
          position, offsetBy: span.range.lowerBound - offset, limitedBy: utf16.endIndex),
        let upper = utf16.index(lower, offsetBy: span.range.count, limitedBy: utf16.endIndex),
        String.Index(lower, within: code) != nil, String.Index(upper, within: code) != nil
      else { continue }
      result.addAttribute(
        .foregroundColor, value: CLICodeHighlightCache.color(span.token, palette).platformColor,
        range: NSRange(location: span.range.lowerBound, length: span.range.count))
      position = upper
      offset = span.range.upperBound
    }
    return result
  }
}

// MARK: - Work

// MARK: Tool work

nonisolated extension CLITextBuilder {
  /// A turn's tool work: its cells a block gap apart, each in a region the reader acts on.
  mutating func work(_ spec: CLIWorkSpec) -> CLITextNode {
    var items: [CLITextStackItem] = []
    for cell in spec.cells {
      items.append(
        CLITextStackItem(gap: items.isEmpty ? 0 : CLIMetrics.blockGap, node: self.cell(cell)))
    }
    return .stack(items, roundsChildren: true)
  }

  /// A cell: its `•` line, the marker hanging in the gutter, then its details.
  private mutating func cell(_ cell: CLIWorkCell) -> CLITextNode {
    let lineText = text(cell.line)
    labels[cell.id] = lineText.string
    let line = unit(lineText, indent: 0)
    var items = [
      CLITextStackItem(
        gap: 0, node: .marked(line, glyph: cell.glyph, color: cell.marker ?? palette.bullet))
    ]
    let gap =
      switch cell.gap {
      case .lineSpacing: metrics.lineSpacing
      case .small: MessageTextMetrics.extraSmall
      }
    for detail in cell.details {
      items.append(CLITextStackItem(gap: gap, node: self.detail(detail)))
    }
    return .region(.stack(items, roundsChildren: true), id: cell.id)
  }

  mutating func detail(_ detail: CLIWorkDetail) -> CLITextNode {
    switch detail {
    case .tree(let tree):
      return self.tree(tree)
    case .commandLines(let lines, let limit, let showsAll, let action):
      return commandLines(lines, limit: limit, showsAll: showsAll, action: action)
    case .diff(let files, let limit, let action):
      return diff(files, limit: limit, action: action)
    case .plan(let note, let steps):
      return plan(note: note, steps: steps)
    case .branch(let text, let isFirst, let id, let trees):
      let lineText = self.text(text)
      labels[id] = lineText.string
      var items = [CLITextStackItem(gap: 0, node: branch(isFirst ? "\u{2514} " : "  ", lineText))]
      for tree in trees {
        items.append(CLITextStackItem(gap: metrics.lineSpacing, node: self.tree(tree)))
      }
      return .region(.stack(items), id: id)
    }
  }

  /// A terminal line from its parts: bold where it says, its shell command highlighted.
  func text(_ line: CLILineText) -> NSAttributedString {
    let result = NSMutableAttributedString()
    for part in line.parts {
      if part.isShell {
        result.append(highlighted(part.text, language: "bash", color: palette.body))
      } else {
        result.append(
          plain(part.text, color: part.color ?? palette.body, weight: part.bold ? .bold : .regular))
      }
    }
    return result
  }

  /// The width of a branch's `└ ` and the text after it, as a line beside it starts there.
  private var branchWidth: CGFloat {
    metrics.ceiled(Self.width(of: plain("\u{2514} ", color: palette.dim)))
  }

  /// `prefix` in the gutter of a line, `content` beside it.
  private mutating func branch(
    _ prefix: String, _ content: NSAttributedString, indent: CGFloat = 0
  ) -> CLITextNode {
    pendingMarker = Marker(text: plain(prefix, color: palette.dim), start: indent)
    return unit(content, indent: indent + branchWidth)
  }

  /// "… +N lines", which opens `action`.
  private mutating func more(_ hidden: Int, indent: CGFloat, action: String) -> CLITextNode {
    let id = CLITextDecoration.morePrefix + action
    labels[id] = CLIOutputTree.more(hidden)
    return .region(
      unit(plain(CLIOutputTree.more(hidden), color: palette.dim), indent: indent), id: id)
  }

  /// Text on the `└` branch, as ``CLIOutputTree`` shows it.
  private mutating func tree(_ tree: CLIWorkTree) -> CLITextNode {
    let lines = tree.text.split(separator: "\n", omittingEmptySubsequences: false)
    let isCut = !tree.showsAll && lines.count > tree.limit
    let shown = isCut ? lines.prefix(tree.limit).joined(separator: "\n") : tree.text
    let indent = metrics.character * CGFloat(tree.indent)
    pendingMarker = Marker(text: plain("\u{2514} ", color: palette.dim), start: indent)
    let content = source(
      shown, color: tree.color, tintsMarkdown: false, indent: indent + branchWidth)
    guard isCut else { return content }
    return .stack([
      CLITextStackItem(gap: 0, node: content),
      CLITextStackItem(
        gap: metrics.lineSpacing,
        node: more(
          lines.count - tree.limit, indent: indent + metrics.character * 2,
          action: tree.action)),
    ])
  }

  /// A command's lines after its first, as ``CLICommandLines`` draws them.
  private mutating func commandLines(
    _ lines: [String], limit: Int, showsAll: Bool, action: String
  ) -> CLITextNode {
    let isCut = !showsAll && lines.count > limit
    let shown = isCut ? Array(lines.prefix(limit)) : lines
    var items: [CLITextStackItem] = []
    for line in shown {
      let node = branch(
        "\u{2502} ", highlighted(line, language: "bash", color: palette.body))
      items.append(CLITextStackItem(gap: items.isEmpty ? 0 : metrics.lineSpacing, node: node))
    }
    if isCut {
      pendingMarker = Marker(text: plain("\u{2502} ", color: palette.dim), start: 0)
      items.append(
        CLITextStackItem(
          gap: items.isEmpty ? 0 : metrics.lineSpacing,
          node: more(lines.count - shown.count, indent: branchWidth, action: action)))
    }
    return .stack(items)
  }

  /// A plan update's steps, as ``CLIPlanSteps`` draws them.
  private mutating func plan(note: String?, steps: [CLIPlanStep]) -> CLITextNode {
    var rows: [NSAttributedString] = []
    if let note {
      rows.append(
        NSAttributedString(
          string: note,
          attributes: [
            .font: metrics.font(italic: true), .foregroundColor: palette.dim.platformColor,
          ]))
    }
    for step in steps {
      var attributes: [NSAttributedString.Key: Any] = [
        .font: metrics.font(), .foregroundColor: palette.dim.platformColor,
      ]
      switch step.status {
      case .completed: attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
      case .inProgress:
        attributes[.foregroundColor] = palette.marker.platformColor
        attributes[.font] = metrics.font(weight: .bold)
      case .pending: break
      }
      let box = step.status == .completed ? "\u{2714} " : "\u{25A1} "
      rows.append(NSAttributedString(string: box + step.text, attributes: attributes))
    }
    var items: [CLITextStackItem] = []
    for (index, row) in rows.enumerated() {
      items.append(
        CLITextStackItem(
          gap: index == 0 ? 0 : metrics.lineSpacing,
          node: branch(index == 0 ? "\u{2514} " : "  ", row)))
    }
    return .stack(items)
  }

  // MARK: Diffs

  /// An edit's files, as ``CLIDiffFiles`` draws them: each file's line when there are several,
  /// its changed lines two characters in, the first `limit` across them all.
  private mutating func diff(_ files: [CLIDiffFile], limit: Int, action: String) -> CLITextNode {
    let shown = CLIDiffFiles.rows(of: files, limit: limit)
    let hidden = files.reduce(0) { $0 + $1.rows.count } - shown.reduce(0) { $0 + $1.count }
    var items: [CLITextStackItem] = []
    let spacing = metrics.lineSpacing
    for (index, pair) in zip(files, shown).enumerated() {
      if files.count > 1 {
        items.append(
          CLITextStackItem(
            gap: items.isEmpty ? 0 : spacing + (index == 0 ? 0 : metrics.line),
            node: unit(fileLine(pair.0), indent: 0)))
      }
      items.append(
        CLITextStackItem(gap: items.isEmpty ? 0 : spacing, node: diffRows(pair.1)))
    }
    if hidden > 0 {
      items.append(
        CLITextStackItem(
          gap: items.isEmpty ? 0 : spacing,
          node: more(hidden, indent: metrics.character * 2, action: action)))
    }
    return .stack(items)
  }

  /// "└ path (+1 -1)".
  private func fileLine(_ file: CLIDiffFile) -> NSAttributedString {
    var line = CLILineText()
    line.append("\u{2514} ", palette.dim)
    line.append(file.path)
    CLIDiffCounts.append(to: &line, added: file.added, removed: file.removed, palette)
    return text(line)
  }

  /// A file's changed lines, as ``CLIDiffRows`` draws them: numbers dim, added and removed
  /// lines in their colors on a faint band.
  private mutating func diffRows(_ rows: [CLIDiffFile.Row]) -> CLITextNode {
    let character = metrics.character
    let leading = character * 2
    let digits = rows.compactMap(\.number).max().map { "\($0)".count } ?? 0
    let signX = leading + (digits > 0 ? character * CGFloat(digits + 1) : 0)
    var items: [CLITextStackItem] = []
    for row in rows {
      let color = rowColor(row.kind)
      let marker = NSMutableAttributedString()
      var tabs = [NSTextTab(textAlignment: .left, location: signX)]
      if digits > 0 {
        tabs.insert(
          NSTextTab(textAlignment: .right, location: leading + character * CGFloat(digits)),
          at: 0)
        marker.append(plain("\t" + (row.number.map(String.init) ?? ""), color: palette.dim))
        marker.append(plain("\t", color: color))
      }
      marker.append(plain(CLIDiffRows.sign(row.kind), color: color))
      pendingMarker = Marker(text: marker, start: leading)
      let node = unit(
        plain(row.text.isEmpty ? " " : row.text, color: color), indent: signX + character,
        tabs: tabs, padTop: metrics.lineSpacing / 2, padBottom: metrics.lineSpacing / 2)
      let band: SRGB? =
        switch row.kind {
        case .added: palette.added
        case .removed: palette.failure
        default: nil
        }
      items.append(
        CLITextStackItem(
          gap: 0,
          node: band.map { .background(node, leading: leading, color: $0, opacity: 0.12) }
            ?? node))
    }
    return .stack(items)
  }

  private func rowColor(_ kind: DiffLineKind?) -> SRGB {
    switch kind {
    case .added: palette.added
    case .removed: palette.failure
    case .context: palette.body
    default: palette.dim
    }
  }
}
