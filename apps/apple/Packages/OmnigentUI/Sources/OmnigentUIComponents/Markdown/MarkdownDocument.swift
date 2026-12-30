import Foundation
import Markdown
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif
nonisolated enum MarkdownAlignment: Hashable, Sendable {
  case leading, center, trailing
  func textAlignment(rightToLeft: Bool = false) -> NSTextAlignment {
    self == .center ? .center : (self == .trailing) != rightToLeft ? .right : .left
  }
}
nonisolated struct MarkdownTable: Hashable, Sendable {
  var header: [AStr]
  var rows: [[AStr]]
  var alignments: [MDAlign]
  var columnCount: Int { max(header.count, rows.map(\.count).max() ?? 0) }
}
nonisolated enum MarkdownTask: Hashable, Sendable { case none, checked, unchecked }
nonisolated struct MarkdownListItem: Hashable, Sendable {
  var blocks: [MDBlock]
  var task: MarkdownTask
}
nonisolated indirect enum MarkdownBlock: Hashable, Sendable {
  case paragraph(AStr), heading(level: Int, text: AStr), code(language: String?, code: String)
  case quote([Self]), list(ordered: Bool, start: Int, items: [MarkdownListItem]), table(MDTable)
  case rule, html(String), image(source: String, alt: String), videos([MarkdownVideoLink]), math(String)
}
nonisolated enum MarkdownParser {
  static let allowedLinkSchemes: Set<String> = ["http", "https", "mailto"]
  static let maxNesting = 16
  static func parse(_ text: String) -> [MDBlock] {
    let replies = QuestionReplyMarkdown.replies(in: text)
    if !replies.isEmpty { return QuestionReplyMarkdown.blocks(replies) }
    let doc = Document(parsing: MarkdownMath.delimited(text), options: [.disableSmartOpts])
    return MarkdownVideoLink.appendingRow(to: blocks(doc.children), source: text)
  }
  static func safeURL(_ destination: String?) -> URL? {
    guard let destination, let url = URL(string: destination), let scheme = url.scheme?.lowercased(),
      allowedLinkSchemes.contains(scheme), scheme == "mailto" || url.host() != nil
    else { return nil }
    return url
  }
  private static func blocks(_ nodes: MarkupChildren) -> [MDBlock] { nodes.flatMap(expanded) }
  static func blocks(_ markup: [any Markup], source _: Substring, base _: Int) -> [MDBlock] { markup.flatMap(expanded) }
  static func block(_ markup: any Markup) -> MDBlock? {
    switch markup {
    case let para as Paragraph: return soleImage(para) ?? .paragraph(inline(para.children))
    case let head as Heading: return .heading(level: head.level, text: inline(head.children))
    case let code as CodeBlock:
      let (lang, body) = (code.language?.trimmedSpaces, code.code.hasSuffix("\n") ? String(code.code.dropLast()) : code.code)
      return lang?.lowercased() == "math" ? .math(body) : .code(language: lang?.nilIfEmpty, code: body)
    case is BlockQuote, is OrderedList, is UnorderedList, is Markdown.Table:
      let depth = sequence(first: markup, next: { $0.parent }).dropFirst().count { $0 is BlockQuote || $0 is OrderedList || $0 is UnorderedList }
      if depth >= maxNesting { return plainText(markup) }
      return switch markup {
      case let quote as BlockQuote: .quote(blocks(quote.children))
      case let list as OrderedList: .list(ordered: true, start: Int(list.startIndex), items: items(list.listItems))
      case let list as UnorderedList: .list(ordered: false, start: 1, items: items(list.listItems))
      case let tbl as Markdown.Table: .table(table(tbl))
      default: nil
      }
    case is ThematicBreak: return .rule
    case let html as HTMLBlock:
      let raw = html.rawHTML.trimmingCharacters(in: .newlines)
      return PullRequestAttachmentTag.block(raw) ?? raw.nilIfEmpty.map(MDBlock.html)
    default: return plainText(markup)
    }
  }
  private static func plainText(_ markup: any Markup) -> MDBlock? { markup.format().trimmedNonEmpty.map { .paragraph(AStr($0)) } }
  private static func soleImage(_ para: Paragraph) -> MDBlock? {
    guard para.childCount == 1, let child = para.child(at: 0) else { return nil }
    if let att = protectedImage(child) { return att }
    guard let img = child as? Markdown.Image, let src = img.source, MarkdownImageSource(src) != nil else { return nil }
    return .image(source: src, alt: String(inline(img.children).characters))
  }
  private static func items(_ items: some Sequence<ListItem>) -> [MarkdownListItem] {
    items.map { .init(blocks: blocks($0.children), task: $0.checkbox == .checked ? .checked : $0.checkbox == .unchecked ? .unchecked : .none) }
  }
  private static func table(_ table: Markdown.Table) -> MDTable {
    let aligns: [MDAlign] = table.columnAlignments.map { $0 == .center ? .center : $0 == .right ? .trailing : .leading }
    let header = Array(table.head.cells.map { inline($0.children) })
    let rows = Array(table.body.rows.map { Array($0.cells.map { inline($0.children) }) })
    let wid = max(header.count, rows.map(\.count).max() ?? 0)
    func padded(_ cells: [AStr]) -> [AStr] { cells + Array(repeating: AStr(), count: max(0, wid - cells.count)) }
    return .init(header: padded(header), rows: rows.map(padded), alignments: aligns + Array(repeating: .leading, count: max(0, wid - aligns.count)))
  }
  static func inline(_ children: MarkupChildren) -> AStr { children.reduce(into: AStr()) { $0.append(inline($1)) } }
  static func inline(_ markup: any Markup) -> AStr {
    switch markup {
    case let text as Markdown.Text: return MarkdownAutolink.linking(text.string)
    case is SoftBreak:
      var space = AStr(" ")
      space[SoftBreakAttribute.self] = true
      return space
    case is LineBreak: return AStr("\n")
    case let code as InlineCode:
      if let tex = MarkdownMath.inlineSource(code.code) {
        var span = AStr(MathText.unicode(tex))
        span[MathSpanAttribute.self] = tex
        return span
      }
      var span = AStr(code.code)
      (span.inlinePresentationIntent, span.backgroundColor) = (.code, NativeColor.secondaryText.applyingOpacity(0.14))
      if WorkspacePaths.mayCite(code.code) { span[WorkspacePathAttribute.self] = code.code }
      return span
    case let emph as Emphasis: return adding(.emphasized, to: inline(emph.children))
    case let strong as Strong: return adding(.stronglyEmphasized, to: inline(strong.children))
    case let strike as Strikethrough: return adding(.strikethrough, to: inline(strike.children))
    case let link as Markdown.Link:
      var span = inline(link.children)
      span[MarkdownVideoLink.self] = nil
      if link.destination == PromptCommand.destination {
        span[PromptCommandAttribute.self] = true
        return span
      }
      if span.characters.isEmpty { span = AStr(link.destination ?? "") }
      let video = link.destination.flatMap(MarkdownVideoSource.init)
      if case .remote(let url) = video {
        span = MarkdownAutolink.link(span, to: url)
      } else if let url = safeURL(link.destination) {
        span = MarkdownAutolink.link(span, to: url)
      } else if let path = WorkspacePaths.linkedPath(link.destination) {
        (span[WorkspacePathAttribute.self], span[WorkspacePathIsExplicitAttribute.self]) = (path, true)
      }
      if let video { span[MarkdownVideoLink.self] = .init(video, title: String(span.characters)) }
      return span
    case let img as Markdown.Image:
      let alt = String(inline(img.children).characters)
      let span = AStr(alt.isEmpty ? "[Image]" : "[Image: \(alt)]")
      return safeURL(img.source).map { MarkdownAutolink.link(span, to: $0) } ?? span
    case let html as InlineHTML: return AStr(html.rawHTML)
    default: return AStr(markup.format())
    }
  }
  private static func adding(_ intent: InlinePresentationIntent, to text: AStr) -> AStr {
    var text = text
    for run in text.runs { text[run.range].inlinePresentationIntent = (run.inlinePresentationIntent ?? []).union(intent) }
    return text
  }
  static func expanded(_ markup: any Markup) -> [MDBlock] {
    guard let para = markup as? Paragraph, para.childCount > 1, para.children.contains(where: { protectedImage($0) != nil })
    else { return block(markup).map { [$0] } ?? [] }
    var (res, text) = ([] as [MDBlock], AStr())
    func flush() {
      if String(text.characters).trimmedNonEmpty != nil { res.append(.paragraph(text)) }
      text = AStr()
    }
    for child in para.children {
      if let blk = protectedImage(child) {
        flush()
        res.append(blk)
      } else {
        text.append(inline(child))
      }
    }
    flush()
    return res
  }
  static func protectedImage(_ markup: any Markup) -> MDBlock? {
    if let tag = markup as? InlineHTML { return PullRequestAttachmentTag.block(tag.rawHTML) }
    guard let img = markup as? Markdown.Image, let src = img.source, PullRequestMarkdownAttachment(src) != nil else { return nil }
    return .image(source: src, alt: String(inline(img.children).characters))
  }
}
nonisolated enum SoftBreakAttribute: AttributedStringKey {
  typealias Value = Bool
  static let name = "omnigent.softBreak"
}
extension AttributedString {
  nonisolated var keepingSoftBreaks: AStr {
    guard runs.contains(where: { $0[SoftBreakAttribute.self] == true }) else { return self }
    return runs.reduce(into: AStr()) { $0.append($1[SoftBreakAttribute.self] == true ? AStr("\n") : AStr(self[$1.range])) }
  }
}
nonisolated struct BoundedCache<Key: Hashable, Value> {
  private let limit: Int
  private var (entries, order, head) = ([:] as [Key: Value], [] as [Key], 0)
  init(limit: Int) { self.limit = max(limit, 1) }
  var count: Int { entries.count }
  var capacity: Int { limit }
  func cached(_ key: Key) -> Value? { entries[key] }
  mutating func take(_ key: Key) -> Value? {
    guard let val = entries.removeValue(forKey: key) else { return nil }
    if let idx = order[head...].firstIndex(of: key) { order.remove(at: idx) }
    return val
  }
  mutating func renew(_ key: Key) -> Value? {
    guard let val = entries[key] else { return nil }
    if order.last != key, let idx = order[head...].firstIndex(of: key) { order.append(order.remove(at: idx)) }
    return val
  }
  mutating func value(for key: Key, make: () -> Value) -> Value {
    if let hit = entries[key] { return hit }
    let val = make()
    store(val, for: key)
    return val
  }
  mutating func removeAll(where isRemoved: (Key, Value) -> Bool) {
    entries = entries.filter { !isRemoved($0.key, $0.value) }
    (order, head) = (order[head...].filter { entries[$0] != nil }, 0)
  }
  mutating func store(_ val: Value, for key: Key) {
    guard entries[key] == nil else { return }
    entries[key] = val
    order.append(key)
    if order.count - head > limit {
      (entries[order[head]], head) = (nil, head + 1)
      if head >= limit {
        order.removeFirst(head)
        head = 0
      }
    }
  }
}
nonisolated extension BoundedCache: Sendable where Key: Sendable, Value: Sendable {}
nonisolated struct ByteBudgetLRU<Key: Hashable, Value> {
  private let entryLimit, byteLimit: Int
  private let keepLastOnEvict: Bool
  private var entries: [Key: (value: Value, bytes: Int)] = [:]
  private var order: [Key] = []
  private(set) var totalBytes = 0
  init(entryLimit: Int = .max, byteLimit: Int, keepLastOnEvict: Bool = false) {
    (self.entryLimit, self.byteLimit, self.keepLastOnEvict) = (entryLimit, byteLimit, keepLastOnEvict)
  }
  func contains(_ key: Key) -> Bool { entries[key] != nil }
  mutating func touch(_ key: Key) -> Value? {
    guard let hit = entries[key] else { return nil }
    if order.last != key, let idx = order.firstIndex(of: key) { order.append(order.remove(at: idx)) }
    return hit.value
  }
  mutating func store(_ value: Value, bytes: Int, for key: Key) {
    guard keepLastOnEvict || (entryLimit > 0 && bytes <= byteLimit) else { return }
    if let old = entries.removeValue(forKey: key) {
      totalBytes -= old.bytes
      order.removeAll { $0 == key }
    }
    (entries[key], totalBytes) = ((value, bytes), totalBytes + bytes)
    order.append(key)
    let minCount = keepLastOnEvict ? 1 : 0
    while order.count > minCount, order.count > entryLimit || totalBytes > byteLimit {
      if let dropped = entries.removeValue(forKey: order.removeFirst()) { totalBytes -= dropped.bytes }
    }
  }
  mutating func clear() {
    entries.removeAll(keepingCapacity: false)
    order.removeAll(keepingCapacity: false)
    totalBytes = 0
  }
  mutating func remove(_ key: Key) {
    guard let old = entries.removeValue(forKey: key) else { return }
    totalBytes -= old.bytes
    order.removeAll { $0 == key }
  }
  mutating func removeAll(where shouldRemove: (Key, Value) -> Bool) {
    var removed: Set<Key> = []
    for (key, item) in entries where shouldRemove(key, item.value) {
      removed.insert(key)
      totalBytes -= item.bytes
    }
    guard !removed.isEmpty else { return }
    for key in removed { entries.removeValue(forKey: key) }
    order.removeAll { removed.contains($0) }
  }
}
nonisolated extension ByteBudgetLRU: Sendable where Key: Sendable, Value: Sendable {}
nonisolated struct KeyPair<First: Hashable, Second: Hashable>: Hashable {
  var first: First
  var second: Second
}
nonisolated extension KeyPair: Sendable where First: Sendable, Second: Sendable {}
nonisolated struct KeyTriple<First: Hashable, Second: Hashable, Third: Hashable>: Hashable {
  var first: First
  var second: Second
  var third: Third
}
nonisolated extension KeyTriple: Sendable where First: Sendable, Second: Sendable, Third: Sendable {}
@MainActor final class MarkdownRenderMemo {
  private var (text, blocks) = (nil as String?, [] as [MDBlock])
  private var stream = MarkdownStream(convert: MarkdownParser.blocks)
  func blocks(for text: String, isStreaming: Bool) -> [MDBlock] {
    if text == self.text { return blocks }
    blocks = isStreaming
      ? MarkdownVideoLink.appendingRow(to: stream.elements(for: MarkdownMath.delimited(text)), source: text)
      : MarkdownCache.shared.blocks(for: text)
    self.text = text
    return blocks
  }
}
nonisolated struct MarkdownStream<Element> {
  typealias Convert = (_ blocks: [any Markup], _ source: Substring, _ base: Int) -> [Element]
  private let convert: Convert
  private var (closedSource, closed, scannedSource, hasDefinitions) = ("", [] as [Element], "", false)
  init(convert: @escaping Convert) { self.convert = convert }
  var closedLength: Int { closedSource.utf8.count }
  mutating func elements(for text: String) -> [Element] {
    if !text.utf8.starts(with: closedSource.utf8) { (closedSource, closed, scannedSource, hasDefinitions) = ("", [], "", false) }
    if !text.utf8.starts(with: scannedSource.utf8) { (scannedSource, hasDefinitions) = ("", false) }
    if !hasDefinitions {
      let bytes = text.utf8.dropFirst(max(scannedSource.utf8.count - 1, 0))
      hasDefinitions = zip(bytes, bytes.dropFirst()).contains { $0 == 93 && $1 == 58 }
      if !hasDefinitions { scannedSource = text }
    }
    if hasDefinitions { return convert(Self.topLevelBlocks(text), text[...], 0) }
    let (utf8, base) = (text.utf8, closedLength)
    let tail = text[utf8.index(utf8.startIndex, offsetBy: base)...]
    let blocks = Self.topLevelBlocks(String(tail))
    guard let last = blocks.last else { return closed }
    var (open, split, start) = (blocks, blocks.count - 1, Self.lineStart(of: last, in: tail))
    if let lineStart = start, !tail.utf8.dropFirst(lineStart).contains(10) {
      split -= 1
      start = split > 0 ? Self.lineStart(of: blocks[split], in: tail) : nil
    }
    if split > 0, let start {
      let end = tail.utf8.index(tail.startIndex, offsetBy: start)
      closed += convert(Array(blocks[..<split]), tail[..<end], base)
      (closedSource, open) = (String(text[..<end]), Array(blocks[split...]))
    }
    return closed + convert(open, tail, base)
  }
  static func topLevelBlocks(_ text: String) -> [any Markup] { Array(Document(parsing: text, options: [.disableSmartOpts]).children) }
  private static func lineStart(of block: any Markup, in source: Substring) -> Int? {
    guard let line = block.range?.lowerBound.line, line > 1 else { return nil }
    var rem = line - 1
    for (off, byte) in source.utf8.enumerated() where byte == 10 {
      rem -= 1
      if rem == 0 { return off + 1 }
    }
    return nil
  }
}
nonisolated struct MarkdownVideoLink: AttributedStringKey, Hashable, Sendable {
  typealias Value = Self
  static let name = "omnigent.markdownVideoLink"
  let source: MarkdownVideoSource
  let title: String
  init(_ source: MarkdownVideoSource, title: String) { (self.source, self.title) = (source, title) }
  static func appendingRow(to blocks: [MDBlock], source: String) -> [MDBlock] {
    guard source.utf8.contains(93) || source.utf8.contains(58) else { return blocks }
    var (videos, seen) = ([] as [Self], Set<MarkdownVideoSource>())
    MDBlock.visitInlineText(in: blocks) { text in
      for (link, _) in text.runs[Self.self] { if let link, seen.insert(link.source).inserted { videos.append(link) } }
    }
    guard !videos.isEmpty else { return blocks }
    var (len, unbroken) = (0, 0)
    for unit in source.utf16 {
      len += 1
      unbroken = unit == 32 || (9...13).contains(unit) ? 0 : unbroken + 1
      if len > 50_000 || unbroken > 5_000 { return blocks }
    }
    return blocks + [.videos(videos)]
  }
}
