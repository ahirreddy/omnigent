import Foundation
import Markdown
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Column alignment of a markdown table.
nonisolated enum MarkdownAlignment: Hashable, Sendable {
  case leading
  case center
  case trailing
}

/// A GFM table, cells already rendered to inline text.
nonisolated struct MarkdownTable: Hashable, Sendable {
  var header: [AttributedString]
  var rows: [[AttributedString]]
  var alignments: [MarkdownAlignment]
}

/// A list item's task checkbox.
nonisolated enum MarkdownTask: Hashable, Sendable {
  case none
  case checked
  case unchecked
}

/// One list item: its blocks and an optional task checkbox.
nonisolated struct MarkdownListItem: Hashable, Sendable {
  var blocks: [MarkdownBlock]
  var task: MarkdownTask
}

/// A block of rendered markdown. Built once per text and cached (``MarkdownCache``).
nonisolated indirect enum MarkdownBlock: Hashable, Sendable {
  case paragraph(AttributedString)
  case heading(level: Int, text: AttributedString)
  case code(language: String?, code: String)
  case quote([Self])
  case list(ordered: Bool, start: Int, items: [MarkdownListItem])
  case table(MarkdownTable)
  case rule
  /// Unrecognized HTML, shown as written.
  case html(String)
  /// A workspace, embedded, or host-readable PR image.
  case image(source: String, alt: String)
  /// The message’s linked recordings in first-mention order.
  case videos([MarkdownVideoLink])
  /// Display math, as TeX.
  case math(String)
}

/// Parses markdown (CommonMark plus GFM tables, strikethrough and task lists) with Apple's
/// `swift-markdown` into ``MarkdownBlock``s.
///
/// Safety: links keep only `http`, `https` and `mailto` destinations; a link to a file path and
/// path-shaped inline code are tagged (``WorkspacePathAttribute``) for ``WorkspaceFileLinks`` to
/// link once the file is known to exist; anything else renders as plain text. Remote images are
/// never fetched; they render as their alt text, linked when the source is `http(s)`. An image
/// alone in its paragraph from the workspace or a `data:` URL becomes an ``MarkdownBlock/image``
/// block. Linked recordings get a separate preview row after the text. Raw HTML is shown verbatim.
nonisolated enum MarkdownParser {
  static let allowedLinkSchemes: Set<String> = ["http", "https", "mailto"]
  /// Quotes and lists deeper than this draw as text: each level costs layout and width.
  static let maxNesting = 16

  /// The blocks of `text`; a reply's text (``QuestionReplyMarkdown``) gives its replies' blocks.
  static func parse(_ text: String) -> [MarkdownBlock] {
    let replies = QuestionReplyMarkdown.replies(in: text)
    if !replies.isEmpty { return QuestionReplyMarkdown.blocks(replies) }
    let document = Document(parsing: MarkdownMath.delimited(text), options: [.disableSmartOpts])
    return MarkdownVideoLink.appendingRow(to: blocks(document.children), source: text)
  }

  static func safeURL(_ destination: String?) -> URL? {
    guard let destination, let url = URL(string: destination),
      let scheme = url.scheme?.lowercased(), allowedLinkSchemes.contains(scheme)
    else { return nil }
    if scheme != "mailto", url.host() == nil { return nil }
    return url
  }

  private static func blocks(_ children: MarkupChildren) -> [MarkdownBlock] {
    children.flatMap(expanded)
  }

  /// Top-level blocks as ``MarkdownStream`` parses them.
  static func blocks(_ markup: [any Markup], source _: Substring, base _: Int) -> [MarkdownBlock] {
    markup.flatMap(expanded)
  }

  static func block(_ markup: any Markup) -> MarkdownBlock? {
    switch markup {
    case let paragraph as Paragraph:
      return soleImage(paragraph) ?? .paragraph(inline(paragraph.children))
    case let heading as Heading:
      return .heading(level: heading.level, text: inline(heading.children))
    case let code as CodeBlock:
      let language = code.language?.trimmingCharacters(in: .whitespaces)
      var body = code.code
      if body.hasSuffix("\n") { body.removeLast() }
      if language?.lowercased() == "math" { return .math(body) }
      return .code(language: language?.isEmpty == true ? nil : language, code: body)
    case is BlockQuote, is OrderedList, is UnorderedList, is Markdown.Table:
      if nestingDepth(of: markup) >= maxNesting { return plainText(markup) }
      return container(markup)
    case is ThematicBreak:
      return .rule
    case let html as HTMLBlock:
      let raw = html.rawHTML.trimmingCharacters(in: .newlines)
      return PullRequestAttachmentTag.block(raw) ?? (raw.isEmpty ? nil : .html(raw))
    default:
      return plainText(markup)
    }
  }

  /// A block drawn as its source, for a doc directive or anything nested past ``maxNesting``.
  private static func plainText(_ markup: any Markup) -> MarkdownBlock? {
    let text = markup.format().trimmingCharacters(in: .whitespacesAndNewlines)
    return text.isEmpty ? nil : .paragraph(AttributedString(text))
  }

  /// How many quotes and lists hold this block.
  private static func nestingDepth(of markup: any Markup) -> Int {
    var depth = 0
    var ancestor = markup.parent
    while let current = ancestor {
      if current is BlockQuote || current is OrderedList || current is UnorderedList { depth += 1 }
      ancestor = current.parent
    }
    return depth
  }

  /// An image block when a paragraph contains a single supported image.
  private static func soleImage(_ paragraph: Paragraph) -> MarkdownBlock? {
    guard paragraph.childCount == 1, let child = paragraph.child(at: 0) else { return nil }
    if let attachment = protectedImage(child) { return attachment }
    guard let image = child as? Markdown.Image,
      let source = image.source, MarkdownImageSource(source) != nil
    else { return nil }
    return .image(source: source, alt: String(inline(image.children).characters))
  }

  private static func container(_ markup: any Markup) -> MarkdownBlock? {
    switch markup {
    case let quote as BlockQuote:
      .quote(blocks(quote.children))
    case let list as OrderedList:
      .list(ordered: true, start: Int(list.startIndex), items: items(list.listItems))
    case let list as UnorderedList:
      .list(ordered: false, start: 1, items: items(list.listItems))
    case let table as Markdown.Table:
      .table(self.table(table))
    default:
      nil
    }
  }

  private static func items(_ items: some Sequence<ListItem>) -> [MarkdownListItem] {
    items.map { item in
      let task: MarkdownTask =
        switch item.checkbox {
        case .checked: .checked
        case .unchecked: .unchecked
        case nil: .none
        }
      return MarkdownListItem(blocks: blocks(item.children), task: task)
    }
  }

  private static func table(_ table: Markdown.Table) -> MarkdownTable {
    let alignments = table.columnAlignments.map { alignment -> MarkdownAlignment in
      switch alignment {
      case .center: .center
      case .right: .trailing
      case .left, nil: .leading
      }
    }
    let header: [AttributedString] = table.head.cells.map { inline($0.children) }
    let rows: [[AttributedString]] = table.body.rows.map { row in
      row.cells.map { inline($0.children) }
    }
    let width = max(header.count, rows.map(\.count).max() ?? 0)
    func padded(_ cells: [AttributedString]) -> [AttributedString] {
      cells + Array(repeating: AttributedString(), count: max(0, width - cells.count))
    }
    return MarkdownTable(
      header: padded(header), rows: rows.map(padded),
      alignments: alignments + Array(repeating: .leading, count: max(0, width - alignments.count))
    )
  }

  static func inline(_ children: MarkupChildren) -> AttributedString {
    var result = AttributedString()
    for child in children {
      result.append(inline(child))
    }
    return result
  }

  static func inline(_ markup: any Markup) -> AttributedString {
    switch markup {
    case let text as Markdown.Text:
      return MarkdownAutolink.linking(text.string)
    case is SoftBreak:
      var space = AttributedString(" ")
      space[SoftBreakAttribute.self] = true
      return space
    case is LineBreak:
      return AttributedString("\n")
    case let code as InlineCode:
      if let tex = MarkdownMath.inlineSource(code.code) {
        var span = AttributedString(MathText.unicode(tex))
        span[MathSpanAttribute.self] = tex
        return span
      }
      var span = AttributedString(code.code)
      span.inlinePresentationIntent = .code
      span.backgroundColor = NativeColor.secondaryText.applyingOpacity(0.14)
      if WorkspacePaths.mayCite(code.code) { span[WorkspacePathAttribute.self] = code.code }
      return span
    case is Emphasis, is Strong, is Strikethrough:
      return styled(markup)
    case is Markdown.Link, is Markdown.Image:
      return linked(markup)
    case let html as InlineHTML:
      return AttributedString(html.rawHTML)
    default:
      return AttributedString(markup.format())
    }
  }

  private static func linked(_ markup: any Markup) -> AttributedString {
    switch markup {
    case let link as Markdown.Link:
      var span = inline(link.children)
      span[MarkdownVideoLink.self] = nil
      if link.destination == PromptCommand.destination {
        span[PromptCommandAttribute.self] = true
        return span
      }
      if span.characters.isEmpty { span = AttributedString(link.destination ?? "") }
      let video = link.destination.flatMap(MarkdownVideoSource.init)
      if case .remote(let url) = video {
        span = MarkdownAutolink.link(span, to: url)
      } else if let url = safeURL(link.destination) {
        span = MarkdownAutolink.link(span, to: url)
      } else if let path = WorkspacePaths.linkedPath(link.destination) {
        span[WorkspacePathAttribute.self] = path
        span[WorkspacePathIsExplicitAttribute.self] = true
      }
      if let video {
        span[MarkdownVideoLink.self] = MarkdownVideoLink(video, title: String(span.characters))
      }
      return span
    case let image as Markdown.Image:
      let alt = String(inline(image.children).characters)
      var span = AttributedString(alt.isEmpty ? "[Image]" : "[Image: \(alt)]")
      if let url = safeURL(image.source) { span = MarkdownAutolink.link(span, to: url) }
      return span
    default:
      return AttributedString(markup.format())
    }
  }

  private static func styled(_ markup: any Markup) -> AttributedString {
    switch markup {
    case let emphasis as Emphasis: adding(.emphasized, to: inline(emphasis.children))
    case let strong as Strong: adding(.stronglyEmphasized, to: inline(strong.children))
    case let strike as Strikethrough: adding(.strikethrough, to: inline(strike.children))
    default: AttributedString(markup.format())
    }
  }

  private static func adding(_ intent: InlinePresentationIntent, to text: AttributedString)
    -> AttributedString
  {
    var text = text
    for run in text.runs {
      let existing = run.inlinePresentationIntent ?? []
      text[run.range].inlinePresentationIntent = existing.union(intent)
    }
    return text
  }
}

/// Marks the space a source line break inside a paragraph became, so a terminal-style renderer
/// can keep the break.
nonisolated enum SoftBreakAttribute: AttributedStringKey {
  typealias Value = Bool
  static let name = "omnigent.softBreak"
}

extension AttributedString {
  /// The text with each soft break as the line break it was written as.
  nonisolated var keepingSoftBreaks: AttributedString {
    guard runs.contains(where: { $0[SoftBreakAttribute.self] == true }) else { return self }
    var result = AttributedString()
    for run in runs {
      let isBreak = run[SoftBreakAttribute.self] == true
      result.append(isBreak ? AttributedString("\n") : AttributedString(self[run.range]))
    }
    return result
  }
}

/// A dictionary that forgets its oldest entries past `limit`, in amortized constant time.
nonisolated struct BoundedCache<Key: Hashable, Value> {
  private let limit: Int
  private var entries: [Key: Value] = [:]
  private var order: [Key] = []
  private var head = 0

  init(limit: Int) {
    self.limit = max(limit, 1)
  }

  var count: Int { entries.count }

  /// How many entries it keeps.
  var capacity: Int { limit }

  func cached(_ key: Key) -> Value? { entries[key] }

  /// Move an imminent display request past speculative entries without growing the cache.
  mutating func renew(_ key: Key) -> Value? {
    guard let value = entries[key] else { return nil }
    if order.last != key, let index = order[head...].firstIndex(of: key) {
      order.append(order.remove(at: index))
    }
    return value
  }

  mutating func value(for key: Key, make: () -> Value) -> Value {
    if let cached = entries[key] { return cached }
    let value = make()
    store(value, for: key)
    return value
  }

  /// Forgets the entries `isRemoved` picks.
  mutating func removeAll(where isRemoved: (Key, Value) -> Bool) {
    entries = entries.filter { !isRemoved($0.key, $0.value) }
    order = order[head...].filter { entries[$0] != nil }
    head = 0
  }

  /// Keeps `value` for `key`, unless `key` has one already.
  mutating func store(_ value: Value, for key: Key) {
    guard entries[key] == nil else { return }
    entries[key] = value
    order.append(key)
    if order.count - head > limit {
      entries[order[head]] = nil
      head += 1
      if head >= limit {
        order.removeFirst(head)
        head = 0
      }
    }
  }
}

nonisolated extension BoundedCache: Sendable where Key: Sendable, Value: Sendable {}

/// One view's parse of its text: the same text returns the same blocks without hashing it, a
/// growing stream parses only its open block (``MarkdownStream``), and settled text comes from
/// ``MarkdownCache``.
@MainActor
final class MarkdownRenderMemo {
  private var text: String?
  private var blocks: [MarkdownBlock] = []
  private var stream = MarkdownStream(convert: MarkdownParser.blocks)
  private var citedText: String?
  private var cited: [CitedPath] = []

  func blocks(for text: String, isStreaming: Bool) -> [MarkdownBlock] {
    if text == self.text { return blocks }
    blocks =
      isStreaming
      ? MarkdownVideoLink.appendingRow(
        to: stream.elements(for: MarkdownMath.delimited(text)), source: text)
      : MarkdownCache.shared.blocks(for: text)
    self.text = text
    return blocks
  }

  /// The workspace paths the blocks of `text` cite, collected once per text.
  func citedPaths(for text: String) -> [CitedPath] {
    if citedText != text {
      cited = MarkdownBlock.citedPaths(in: blocks)
      citedText = text
    }
    return cited
  }
}

/// Parses markdown that grows at its end (a streamed reply) in proportion to what changed.
///
/// CommonMark parses blocks line by line and never reopens a block it closed on a complete line,
/// so every top-level block before the last one is final once the line that started the next
/// block is complete. (An unfinished line can still change: "3" becomes the list item "3.".)
/// Those blocks are converted once, and each update parses only from where the open blocks
/// start. The result equals a parse of the whole text, with one exception handled by parsing
/// whole: link reference definitions and footnotes resolve across the whole document.
nonisolated struct MarkdownStream<Element> {
  /// Converts top-level blocks parsed from `source`, which starts at UTF-8 offset `base` of the
  /// whole text.
  typealias Convert = (_ blocks: [any Markup], _ source: Substring, _ base: Int) -> [Element]

  private let convert: Convert
  private var closedSource = ""
  private var closed: [Element] = []
  /// The text `scanForDefinitions` last read.
  private var scannedSource = ""
  private var hasDefinitions = false

  /// Creates a stream.
  /// - Parameter convert: Converts parsed top-level blocks to the output.
  init(convert: @escaping Convert) {
    self.convert = convert
  }

  /// The UTF-8 offset where the open block starts.
  var closedLength: Int { closedSource.utf8.count }

  /// How many leading elements belong to closed blocks.
  var closedCount: Int { closed.count }

  /// The output for `text`, reusing the closed blocks of the previous text when `text` extends
  /// it.
  /// - Parameter text: The whole text so far.
  /// - Returns: What a parse of the whole text would give.
  mutating func elements(for text: String) -> [Element] {
    if !text.utf8.starts(with: closedSource.utf8) { reset() }
    // Math rewriting can shrink or change the open block's text; scan it again from the start.
    if !text.utf8.starts(with: scannedSource.utf8) {
      scannedSource = ""
      hasDefinitions = false
    }
    scanForDefinitions(text)
    if hasDefinitions {
      return convert(Self.topLevelBlocks(text), text[...], 0)
    }
    let utf8 = text.utf8
    let base = closedLength
    let tail = text[utf8.index(utf8.startIndex, offsetBy: base)...]
    let blocks = Self.topLevelBlocks(String(tail))
    guard let last = blocks.last else { return closed }
    var open = blocks
    // The last block's line may be unfinished; then the block before it stays open too.
    var split = blocks.count - 1
    var start = Self.lineStart(of: last, in: tail)
    if let lineStart = start, !Self.hasNewline(in: tail, after: lineStart) {
      split -= 1
      start = split > 0 ? Self.lineStart(of: blocks[split], in: tail) : nil
    }
    if split > 0, let start {
      let end = tail.utf8.index(tail.startIndex, offsetBy: start)
      closed += convert(Array(blocks[..<split]), tail[..<end], base)
      closedSource = String(text[..<end])
      open = Array(blocks[split...])
    }
    return closed + convert(open, tail, base)
  }

  private mutating func reset() {
    closedSource = ""
    closed = []
    scannedSource = ""
    hasDefinitions = false
  }

  /// Notes a `]:` (a link reference definition or footnote) in the text not scanned yet.
  private mutating func scanForDefinitions(_ text: String) {
    guard !hasDefinitions else { return }
    let utf8 = text.utf8
    var previous: UInt8 = 0
    // `text` extends `scannedSource`, so resuming one byte before its end stays in bounds.
    var index = utf8.index(utf8.startIndex, offsetBy: max(scannedSource.utf8.count - 1, 0))
    while index < utf8.endIndex {
      let byte = utf8[index]
      if previous == UInt8(ascii: "]"), byte == UInt8(ascii: ":") {
        hasDefinitions = true
        return
      }
      previous = byte
      utf8.formIndex(after: &index)
    }
    scannedSource = text
  }

  static func topLevelBlocks(_ text: String) -> [any Markup] {
    Array(Document(parsing: text, options: [.disableSmartOpts]).children)
  }

  private static func hasNewline(in source: Substring, after offset: Int) -> Bool {
    source.utf8.dropFirst(offset).contains(UInt8(ascii: "\n"))
  }

  /// The UTF-8 offset in `source` of the line where `block` starts.
  private static func lineStart(of block: any Markup, in source: Substring) -> Int? {
    guard let line = block.range?.lowerBound.line, line > 1 else { return nil }
    var remaining = line - 1
    var offset = 0
    for byte in source.utf8 {
      offset += 1
      if byte == UInt8(ascii: "\n") {
        remaining -= 1
        if remaining == 0 { return offset }
      }
    }
    return nil
  }
}

/// Inline media supported by the native block renderer.
nonisolated extension MarkdownParser {
  /// Keeps surrounding text on either side of embedded PR images.
  static func expanded(_ markup: any Markup) -> [MarkdownBlock] {
    guard let paragraph = markup as? Paragraph, paragraph.childCount > 1,
      paragraph.children.contains(where: { protectedImage($0) != nil })
    else { return block(markup).map { [$0] } ?? [] }
    var result: [MarkdownBlock] = []
    var text = AttributedString()
    func flush() {
      if !String(text.characters).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        result.append(.paragraph(text))
      }
      text = AttributedString()
    }
    for child in paragraph.children {
      if let block = protectedImage(child) {
        flush()
        result.append(block)
      } else {
        text.append(inline(child))
      }
    }
    flush()
    return result
  }

  static func protectedImage(_ markup: any Markup) -> MarkdownBlock? {
    if let tag = markup as? InlineHTML { return PullRequestAttachmentTag.block(tag.rawHTML) }
    guard let image = markup as? Markdown.Image, let source = image.source,
      PullRequestMarkdownAttachment(source) != nil
    else { return nil }
    return .image(source: source, alt: String(inline(image.children).characters))
  }

}

/// Marks an actual link in rendered prose, including one that spans several styled runs.
nonisolated struct MarkdownVideoLink: AttributedStringKey, Hashable, Sendable {
  typealias Value = Self
  static let name = "omnigent.markdownVideoLink"
  let source: MarkdownVideoSource
  let title: String

  init(_ source: MarkdownVideoSource, title: String) {
    self.source = source
    self.title = title
  }

  /// Adds one row after all the message's blocks, including already-closed streaming blocks.
  static func appendingRow(to blocks: [MarkdownBlock], source: String) -> [MarkdownBlock] {
    let bytes = source.utf8
    guard bytes.contains(UInt8(ascii: "]")) || bytes.contains(UInt8(ascii: ":"))
    else { return blocks }
    var videos: [Self] = []
    var seen: Set<MarkdownVideoSource> = []
    func collect(_ text: AttributedString) {
      for (link, _) in text.runs[Self.self] {
        if let link, seen.insert(link.source).inserted { videos.append(link) }
      }
    }
    MarkdownBlock.visitInlineText(in: blocks, collect)
    guard !videos.isEmpty, allowsPreviews(source) else { return blocks }
    return blocks + [.videos(videos)]
  }

  /// The web's Markdown length and unbroken-token limits, measured in UTF-16 code units.
  private static func allowsPreviews(_ source: String) -> Bool {
    var length = 0
    var unbroken = 0
    for unit in source.utf16 {
      length += 1
      unbroken = unit == 32 || (9...13).contains(unit) ? 0 : unbroken + 1
      if length > 50_000 || unbroken > 5_000 { return false }
    }
    return true
  }
}

nonisolated extension Array where Element == MarkdownBlock {
  /// The block a stream is writing. A preview row follows it even as that block grows.
  var lastSourceIndex: Int? {
    lastIndex { block in
      if case .videos = block { return false }
      return true
    }
  }
}
