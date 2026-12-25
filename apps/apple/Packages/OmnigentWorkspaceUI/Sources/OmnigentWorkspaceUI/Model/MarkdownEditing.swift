public import Foundation
import Observation
import OmnigentCoreFFI
import cmark_gfm

// swiftlint:disable legacy_objc_type
/// Formatting action in the Markdown editor toolbar.
nonisolated public enum MarkdownFormat: String, CaseIterable, Identifiable, Sendable {
  /// Bold (`**text**`).
  case bold
  /// Italic (`*text*`).
  case italic
  /// Strikethrough (`~~text~~`).
  case strikethrough
  /// Inline code (`` `text` ``).
  case code
  /// Link (`[text](https://)`).
  case link
  /// Plain paragraph with block markers removed.
  case paragraph
  /// Level-1 heading (`# `).
  case heading1
  /// Level-2 heading (`## `).
  case heading2
  /// Level-3 heading (`### `).
  case heading3
  /// Block quote (`> `).
  case quote
  /// Unordered list item (`- `).
  case bulletList
  /// Ordered list item (`1. `).
  case numberedList
  /// Task list item (`- [ ] `).
  case taskList
  /// Raw identifier.
  public var id: String { rawValue }
  /// Toolbar button label.
  public var title: String { spec.0 }
  /// Toolbar SF Symbol name.
  public var systemImage: String { spec.1 }
  var wrapper: String? { spec.2 }
  var linePrefix: String? { spec.3 }
  // swiftlint:disable large_tuple
  private static let specs: [Self: (String, String, String?, String?)] = [
    .bold: ("Bold", "bold", "**", nil), .italic: ("Italic", "italic", "*", nil), .strikethrough: ("Strikethrough", "strikethrough", "~~", nil),
    .code: ("Inline code", "chevron.left.forwardslash.chevron.right", "`", nil), .link: ("Link", "link", nil, nil), .paragraph: ("Normal", "paragraphsign", nil, nil),
    .heading1: ("Heading 1", "1.square", nil, "# "), .heading2: ("Heading 2", "2.square", nil, "## "), .heading3: ("Heading 3", "3.square", nil, "### "),
    .quote: ("Quote", "text.quote", nil, "> "), .bulletList: ("Bullet list", "list.bullet", nil, "- "),
    .numberedList: ("Numbered list", "list.number", nil, "1. "), .taskList: ("Task list", "checklist", nil, "- [ ] ")]
  private var spec: (String, String, String?, String?) { Self.specs[self] ?? ("", "", nil, nil) }
  // swiftlint:enable large_tuple
}
/// Replacement range, new text, and resulting UTF-16 selection.
nonisolated public struct TextReplacement: Hashable, Sendable {
  /// Replaced UTF-16 range.
  public var range: NSRange
  /// Replacement text.
  public var text: String
  /// Selection after applying the replacement.
  public var selection: NSRange
}
/// Applies inline wrap/unwrap or per-line block Markdown formatting to source text.
nonisolated public enum MarkdownFormatting {
  // swiftlint:disable large_tuple
  private static var blockMarker: Regex<(Substring, Substring, Substring)> { /^(\s*)(#{1,6}\s+|>\s?|[-*+]\s+\[[ xX]\]\s+|[-*+]\s+|\d+[.)]\s+)/ }
  // swiftlint:enable large_tuple
  /// Computes the text replacement applying `format` to `selection` in `text`.
  public static func apply(_ format: MarkdownFormat, to text: String, selection: NSRange) -> TextReplacement {
    let source = text as NSString
    let location = min(max(selection.location, 0), source.length)
    let clamped = NSRange(location: location, length: min(max(selection.length, 0), source.length - location))
    if let marker = format.wrapper { return wrap(source, clamped, marker) }
    return format == .link ? link(source, clamped) : lines(source, clamped, format)
  }
  private static func wrap(_ text: NSString, _ selection: NSRange, _ marker: String) -> TextReplacement {
    let (width, selected) = ((marker as NSString).length, text.substring(with: selection))
    if selected.contains("\n") { return wrapLines(text, selection, marker) }
    let (before, after) = (NSRange(location: selection.location - width, length: width), NSRange(location: NSMaxRange(selection), length: width))
    if before.location >= 0, NSMaxRange(after) <= text.length, text.substring(with: before) == marker, text.substring(with: after) == marker {
      return TextReplacement(range: NSUnionRange(before, after), text: selected, selection: NSRange(location: before.location, length: selection.length))
    }
    if selection.length >= 2 * width, selected.hasPrefix(marker), selected.hasSuffix(marker) {
      let inner = (selected as NSString).substring(with: NSRange(location: width, length: selection.length - 2 * width))
      return TextReplacement(range: selection, text: inner, selection: NSRange(location: selection.location, length: selection.length - 2 * width))
    }
    return TextReplacement(range: selection, text: marker + selected + marker, selection: NSRange(location: selection.location + width, length: selection.length))
  }
  private static func wrapLines(_ text: NSString, _ selection: NSRange, _ marker: String) -> TextReplacement {
    var (edits, start) = ([NSRange](), text.lineRange(for: NSRange(location: selection.location, length: 0)).location)
    while start < NSMaxRange(selection) {
      let line = text.lineRange(for: NSRange(location: start, length: 0))
      let source = text.substring(with: line).trimmingCharacters(in: .newlines)
      var body = source[...]
      while let prefix = body.prefixMatch(of: blockMarker) { body = body[prefix.range.upperBound...] }
      let visible = body.trimmingCharacters(in: .whitespaces)
      if !visible.isEmpty {
        let prefix = source.utf16.count - body.utf16.count + body.prefix { $0.isWhitespace }.utf16.count
        let range = NSIntersectionRange(NSRange(location: start + prefix, length: visible.utf16.count), selection)
        if range.length > 0 { edits.append(range) }
      }
      start = NSMaxRange(line)
    }
    let result = NSMutableString(string: text.substring(with: selection))
    let remove = !edits.isEmpty && edits.allSatisfy {
      let content = text.substring(with: $0)
      return $0.length >= 2 * marker.utf16.count && content.hasPrefix(marker) && content.hasSuffix(marker)
    }
    for range in edits.reversed() {
      let content = text.substring(with: range)
      let replacement = remove ? String(content.dropFirst(marker.count).dropLast(marker.count)) : marker + content + marker
      result.replaceCharacters(in: NSRange(location: range.location - selection.location, length: range.length), with: replacement)
    }
    return TextReplacement(range: selection, text: result as String, selection: NSRange(location: selection.location, length: result.length))
  }
  private static func link(_ text: NSString, _ selection: NSRange) -> TextReplacement {
    let (label, url) = (text.substring(with: selection), "https://")
    let selected = label.isEmpty ? NSRange(location: selection.location + 1, length: 0)
      : NSRange(location: selection.location + (label as NSString).length + 3, length: (url as NSString).length)
    return TextReplacement(range: selection, text: "[\(label)](\(url))", selection: selected)
  }
  private static func trimNewline(_ range: NSRange, in text: NSString) -> NSRange {
    range.length > 0 && text.character(at: NSMaxRange(range) - 1) == 0x0A ? NSRange(location: range.location, length: range.length - 1) : range
  }
  private static func lines(_ text: NSString, _ selection: NSRange, _ format: MarkdownFormat) -> TextReplacement {
    let block = trimNewline(text.lineRange(for: trimNewline(selection, in: text)), in: text)
    let lines = text.substring(with: block).components(separatedBy: "\n")
    let (stripped, nonEmpty) = (lines.map(strip), lines.indices.filter { !lines[$0].trimmingCharacters(in: .whitespaces).isEmpty })
    let alreadyFormatted = !nonEmpty.isEmpty && nonEmpty.allSatisfy { has(format, lines[$0]) }
    var number = 0
    let replacement = lines.indices.map { index -> String in
      let (indent, body) = stripped[index]
      guard let prefix = format.linePrefix, !alreadyFormatted, nonEmpty.contains(index) || lines.count == 1 else { return indent + body }
      number += 1
      return indent + (format == .numberedList ? "\(number). " : prefix) + body
    }.joined(separator: "\n")
    let newLength = (replacement as NSString).length
    let selected = selection.length == 0 && lines.count == 1
      ? NSRange(location: max(block.location, min(selection.location + newLength - block.length, block.location + newLength)), length: 0)
      : NSRange(location: block.location, length: newLength)
    return TextReplacement(range: block, text: replacement, selection: selected)
  }
  private static func strip(_ line: String) -> (String, String) {
    if let match = line.prefixMatch(of: blockMarker) { return (String(match.output.1), String(line[match.range.upperBound...])) }
    let indent = line.prefix { $0 == " " || $0 == "\t" }
    return (String(indent), String(line.dropFirst(indent.count)))
  }
  private static func has(_ format: MarkdownFormat, _ line: String) -> Bool {
    let body = line.drop { $0 == " " || $0 == "\t" }
    switch format {
    case .numberedList: return body.prefixMatch(of: /\d+[.)]\s+/) != nil
    case .bulletList: return body.prefixMatch(of: /[-*+]\s+/) != nil && body.prefixMatch(of: /[-*+]\s+\[/) == nil
    case .taskList: return body.prefixMatch(of: /[-*+]\s+\[[ xX]\]\s+/) != nil
    default: return format.linePrefix.map { body.hasPrefix($0) && !body.dropFirst($0.count).hasPrefix("#") } ?? false
    }
  }
}
// swiftlint:enable legacy_objc_type
@Observable final class MarkdownEditingBlock: Identifiable {
  let id: Int
  var source: String { didSet { findProjection = nil } }
  @ObservationIgnored var findProjection: MarkdownFindProjection?
  let separator: String
  var fullSource: String { source + separator }
  let isDiagram: Bool
  let isCode: Bool
  let isTable: Bool
  let startsInSource: Bool
  init(id: Int, source: String, isDiagram: Bool, isCode: Bool = false, isTable: Bool = false, startsInSource: Bool = false) {
    let end = source.lastIndex { $0 != "\n" }.map { source.index(after: $0) } ?? source.startIndex
    (self.id, self.source, separator, self.isDiagram, self.isCode, self.isTable, self.startsInSource) =
      (id, String(source[..<end]), String(source[end...]), isDiagram, isCode, isTable, startsInSource)
  }
}
struct MarkdownBlockSelection: Equatable {
  var block: Int
  var range: NSRange
}
@Observable final class MarkdownEditingDocument {
  private(set) var blocks: [MarkdownEditingBlock]
  var source: String { blocks.map(\.fullSource).joined() }
  init(_ text: String = "") { blocks = text.isEmpty ? [] : Self.parse(text) }
  func replace(_ source: String) { blocks = Self.parse(source) }
  func rangeInDocument(_ range: NSRange, block: MarkdownEditingBlock) -> NSRange {
    NSRange(location: blocks.prefix { $0 !== block }.reduce(0) { $0 + $1.fullSource.utf16.count } + range.location, length: range.length)
  }
  func matches(_ query: String) -> MarkdownFindResults {
    let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
    var result = MarkdownFindResults(query: needle)
    guard !needle.isEmpty else { return result }
    for block in blocks {
      let literal = Set(MarkdownFindProjection.ranges(of: needle, in: block.source))
      if !block.isCode, block.findProjection == nil { block.findProjection = MarkdownFindProjection(block.source) }
      let visible = Set(block.findProjection?.ranges(matching: needle) ?? [])
      let (starts, ends) = (Set(visible.map(\.location)), Set(visible.map(NSMaxRange)))
      let sourceOnly = literal.filter { !starts.contains($0.location) && !ends.contains(NSMaxRange($0)) }
      let ranges = sourceOnly.union(visible).sorted { ($0.location, $0.length) < ($1.location, $1.length) }
      guard !ranges.isEmpty else { continue }
      result.ranges[block.id] = ranges
      result.ordered += ranges.map { MarkdownBlockSelection(block: block.id, range: $0) }
      if !sourceOnly.isEmpty { result.sourceBlocks.insert(block.id) }
    }
    return result
  }
  func selection(for comment: FileCommentLine) -> MarkdownBlockSelection? {
    guard let line = comment.line, line > 0 else { return nil }
    var first: UInt64 = 1
    for block in blocks {
      let text = block.fullSource
      let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
      let count = UInt64(lines.count - (text.hasSuffix("\n") ? 1 : 0))
      if line >= first && line - first < count {
        let index = Int(line - first)
        let (offset, target) = (lines.prefix(index).reduce(0) { $0 + $1.utf16.count + 1 }, String(lines[index]))
        let range = comment.anchor.flatMap { target.range(of: $0) }.map { NSRange($0, in: target) }
        return MarkdownBlockSelection(block: block.id, range: NSRange(location: offset + (range?.location ?? 0), length: range?.length ?? target.utf16.count))
      }
      first += count
    }
    return nil
  }
  func insertTable(rows: Int, columns: Int, editing: MarkdownEditingBlock?, selection: NSRange?, selectedSource: NSRange?) -> MarkdownEditingBlock? {
    let text = source
    var range = NSRange(location: text.utf16.count, length: 0)
    if let block = editing ?? selectedSource.flatMap({ block(containing: $0.location) }) {
      let end = NSRange(location: block.source.utf16.count, length: 0)
      range = rangeInDocument(editing != nil && !block.isCode && !block.isTable ? (selection ?? end) : end, block: block)
    }
    guard let change = MarkdownTableSource.insertion(rows: rows, columns: columns, into: text, at: range), let replacement = Range(range, in: text) else { return nil }
    replace(text.replacingCharacters(in: replacement, with: change.text))
    return block(containing: change.selection.location)
  }
  func rememberTableChange(from previous: String, editor: FileEditor, undo: UndoManager?) {
    let expected = source
    guard previous != expected, let undo else { return }
    undo.registerUndo(withTarget: self) { [weak undo, weak editor] document in
      guard let editor, editor.text == expected else { return }
      document.replace(previous)
      editor.text = previous
      document.rememberTableChange(from: expected, editor: editor, undo: undo)
    }
    undo.setActionName("Edit Table")
  }
  private func block(containing offset: Int) -> MarkdownEditingBlock? {
    var start = 0
    for block in blocks {
      let end = start + block.fullSource.utf16.count
      if (start..<end).contains(offset) { return block }
      start = end
    }
    return nil
  }
  private struct ParsedBlock {
    var line: Int
    var diagram, code, table, startsInSource: Bool
  }
  private static func parse(_ source: String) -> [MarkdownEditingBlock] {
    let rows = source.split(separator: "\n", omittingEmptySubsequences: false)
    let nodes: [ParsedBlock] = unsafe WorkspaceMarkdownParser.read(source) { _, root in
      var (result, current) = ([ParsedBlock](), unsafe cmark_node_first_child(root))
      while let node = unsafe current {
        let line = Int(unsafe cmark_node_get_start_line(node)) - 1
        if rows.indices.contains(line), result.last?.line != line {
          let code = unsafe cmark_node_get_type(node) == CMARK_NODE_CODE_BLOCK
          let diagram = unsafe cmark_node_get_fence_info(node).map { unsafe String(cString: $0) }?.lowercased().split(whereSeparator: \.isWhitespace).first == "mermaid"
          let empty = diagram && (unsafe cmark_node_get_literal(node).map { unsafe String(cString: $0).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? false)
          let table = unsafe cmark_node_get_type_string(node).map { unsafe String(cString: $0) == "table" } ?? false
          if code || table || result.last.map({ $0.code || $0.table }) ?? true {
            result.append(ParsedBlock(line: line, diagram: diagram, code: code, table: table, startsInSource: empty))
          }
        }
        unsafe current = cmark_node_next(node)
      }
      return result
    } ?? []
    guard !nodes.isEmpty else { return [MarkdownEditingBlock(id: 0, source: source, isDiagram: false)] }
    return nodes.enumerated().map { index, node in
      let (start, end) = (index == 0 ? 0 : node.line, index + 1 < nodes.count ? nodes[index + 1].line : rows.count)
      return MarkdownEditingBlock(id: index, source: rows[start..<end].joined(separator: "\n") + (end < rows.count ? "\n" : ""),
        isDiagram: node.diagram, isCode: node.code, isTable: node.table, startsInSource: node.startsInSource)
    }
  }
}
struct WorkspaceMarkdownFileRouting {
  static let richLimit = 256 * 1024, previewLimit = 1024 * 1024
  let isLarge, usesSourceEditor: Bool
  let modes: [FileViewMode]
  init(file: WorkspaceFile, editor: FileEditor?) {
    guard FilePreviewKind.of(path: file.path) == .markdown, case .text(let preview) = file.preview else {
      (isLarge, usesSourceEditor, modes) = (false, false, [])
      return
    }
    let (size, full) = (editor.map { UInt64($0.initialByteCount) } ?? file.byteCount, !preview.serverTruncated && !preview.clipped)
    (isLarge, usesSourceEditor) = (size > Self.richLimit, size > Self.richLimit && full && editor != nil)
    let canPreview = size <= Self.previewLimit && full
    modes = (canPreview ? [.preview] : []) + (isLarge ? [usesSourceEditor ? .edit : .source] : [.source] + (full && editor != nil ? [.edit] : []))
  }
  func mode(preference: FileViewMode, visit: FileViewMode?) -> FileViewMode { isLarge ? visit ?? (preference == .source ? (usesSourceEditor ? .edit : .source) : .preview) : preference }
}
struct MarkdownFindResults {
  var query = ""
  var ordered: [MarkdownBlockSelection] = []
  var active: MarkdownBlockSelection?
  var ranges: [Int: [NSRange]] = [:]
  var sourceBlocks: Set<Int> = []
}
struct MarkdownFindProjection {
  private var paragraphs: [(text: String, origins: [NSRange])] = []
  init(_ source: String) {
    guard let parsed = try? AttributedString(markdown: source, options: .init(appliesSourcePositionAttributes: true)) else { return }
    let units = Array(source.utf16)
    var (group, text, origins) = (nil as PresentationIntent?, "", [NSRange]())
    func flush() {
      if !text.isEmpty { paragraphs.append((text, origins)) }
      (text, origins) = ("", [])
    }
    for run in parsed.runs {
      if group != run.presentationIntent {
        flush()
        group = run.presentationIntent
      }
      if run.inlinePresentationIntent?.contains(.softBreak) == true, let previous = origins.last {
        text.append(" ")
        origins.append(NSRange(location: NSMaxRange(previous), length: 0))
        continue
      }
      let visible = String(parsed[run.range].characters)
      let mapped = run.markdownSourcePosition.flatMap { NSRange($0, in: source) }.map { Self.origins(for: visible, in: units, from: $0.location) } ?? []
      if !mapped.isEmpty {
        text.append(visible)
        origins += mapped
      } else { flush() }
    }
    flush()
  }
  func ranges(matching needle: String) -> [NSRange] {
    paragraphs.flatMap { paragraph in Self.ranges(of: needle, in: paragraph.text).map { NSUnionRange(paragraph.origins[$0.location], paragraph.origins[NSMaxRange($0) - 1]) } }
  }
  static func ranges(of needle: String, in text: String) -> [NSRange] {
    var (remaining, utf16Offset, results) = (text.startIndex..<text.endIndex, 0, [NSRange]())
    while let range = text.range(of: needle, options: .caseInsensitive, range: remaining), !range.isEmpty {
      let selection = NSRange(location: utf16Offset + text[remaining.lowerBound..<range.lowerBound].utf16.count, length: text[range].utf16.count)
      results.append(selection)
      (utf16Offset, remaining) = (NSMaxRange(selection), range.upperBound..<text.endIndex)
    }
    return results
  }
  private static func origins(for visible: String, in source: [UInt16], from start: Int) -> [NSRange] {
    let displayed = Array(visible.utf16)
    guard source.indices.contains(start) else { return [] }
    if !displayed.contains(38), !displayed.contains(92), source[start...].starts(with: displayed) {
      return (start..<(start + displayed.count)).map { NSRange(location: $0, length: 1) }
    }
    var (origins, cursor) = ([NSRange](), start)
    while origins.count < displayed.count, cursor < source.count {
      let wanted = displayed[origins.count...]
      if source[cursor] == 38, let entity = decodedEntity(in: source, at: cursor), wanted.starts(with: entity.units) {
        origins += repeatElement(entity.source, count: entity.units.count)
        cursor = NSMaxRange(entity.source)
      } else if source[cursor] == 92, cursor + 1 < source.count, let character = Unicode.Scalar(source[cursor + 1]),
        character.isASCII, CharacterSet.punctuationCharacters.union(.symbols).contains(character), source[cursor + 1] == wanted.first {
        origins.append(NSRange(location: cursor, length: 2))
        cursor += 2
      } else if source[cursor] == wanted.first {
        origins.append(NSRange(location: cursor, length: 1))
        cursor += 1
      } else { return [] }
    }
    return origins.count == displayed.count ? origins : []
  }
  private static func decodedEntity(in source: [UInt16], at start: Int) -> (source: NSRange, units: [UInt16])? {
    guard let end = source[start..<min(source.count, start + 34)].firstIndex(of: 59) else { return nil }
    let literal = String(decoding: source[start...end], as: UTF16.self)
    guard let parsed = try? AttributedString(markdown: literal, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) else { return nil }
    let decoded = String(parsed.characters)
    return decoded.isEmpty || decoded == literal ? nil : (NSRange(location: start, length: end - start + 1), Array(decoded.utf16))
  }
}
nonisolated struct MarkdownTableRow: Equatable {
  var prefix = "", suffix = ""
  var cells: [String]
  var source: String { prefix + cells.joined(separator: "|") + suffix }
  init(_ line: String) {
    var (cells, start, escaped) = ([String](), line.startIndex, false)
    for index in line.indices {
      let character = line[index]
      if !escaped, character == "|" {
        cells.append(String(line[start..<index]))
        start = line.index(after: index)
      }
      escaped = character == "\\" && !escaped
    }
    cells.append(String(line[start...]))
    if cells.count > 1, cells[0].allSatisfy(\.isWhitespace) { prefix = cells.removeFirst() + "|" }
    if cells.count > 1, cells.last?.allSatisfy(\.isWhitespace) == true { suffix = "|" + cells.removeLast() }
    self.cells = cells
  }
  func text(_ index: Int) -> String { cells.indices.contains(index) ? cells[index].trimmingCharacters(in: .whitespaces) : "" }
  mutating func pad(to width: Int) { if cells.count < width { cells += repeatElement("  ", count: width - cells.count) } }
  mutating func setCell(_ index: Int, to text: String) {
    pad(to: index + 1)
    let raw = cells[index]
    let leading = raw.prefix(while: \.isWhitespace)
    let trailing = raw.dropFirst(leading.count).reversed().prefix(while: \.isWhitespace).reversed()
    var (encoded, escaped) = ("", false)
    for character in text {
      if character == "|" && !escaped { encoded.append("\\") }
      encoded += character.isNewline ? "<br>" : String(character)
      escaped = character == "\\" && !escaped
    }
    cells[index] = String(leading) + encoded + String(trailing)
    encloseEmptyEdges()
  }
  mutating func encloseEmptyEdges() {
    if prefix.isEmpty && (cells.count == 1 || text(0).isEmpty) { prefix = "|" }
    if suffix.isEmpty && (cells.count == 1 || text(cells.count - 1).isEmpty) { suffix = "|" }
  }
}
struct MarkdownTableSource: Equatable {
  struct Cell: Hashable { let row, column: Int }
  enum Axis: String, CaseIterable { case row, column }
  enum ColumnAlignment: String, CaseIterable { case left, center, right }
  static let sizes = 1...6
  var rows: [MarkdownTableRow]
  var delimiter: MarkdownTableRow
  private let before, after: [String]
  var width: Int { delimiter.cells.count }
  var source: String { (before + (rows.isEmpty ? [] : [rows[0].source, delimiter.source] + rows.dropFirst().map(\.source)) + after).joined(separator: "\n") }
  static func insertion(rows: Int, columns: Int, into source: String, at selection: NSRange) -> TextReplacement? {
    guard sizes.contains(rows), sizes.contains(columns), let range = Range(selection, in: source) else { return nil }
    let (row, delimiter) = ("|" + String(repeating: "  |", count: columns), "|" + String(repeating: " --- |", count: columns))
    let table = ([row, delimiter] + Array(repeating: row, count: rows - 1)).joined(separator: "\n")
    let (before, after) = (source[..<range.lowerBound], source[range.upperBound...])
    let prefix = before.isEmpty || before.hasSuffix("\n\n") ? "" : (before.hasSuffix("\n") ? "\n" : "\n\n")
    let suffix = after.isEmpty || after.hasPrefix("\n\n") ? "" : (after.hasPrefix("\n") ? "\n" : "\n\n")
    return TextReplacement(range: selection, text: prefix + table + suffix, selection: NSRange(location: selection.location + prefix.utf16.count + 2, length: 0))
  }
  init?(_ source: String) {
    let lines = source.components(separatedBy: "\n")
    let span: Range<Int>? = unsafe WorkspaceMarkdownParser.read(source) { _, root in
      guard let node = unsafe cmark_node_first_child(root), let kind = unsafe cmark_node_get_type_string(node), unsafe String(cString: kind) == "table" else { return nil }
      let (start, end) = (Int(unsafe cmark_node_get_start_line(node)) - 1, Int(unsafe cmark_node_get_end_line(node)))
      return start >= 0 && end >= start + 2 && end <= lines.count ? start..<end : nil
    }
    guard let span else { return nil }
    (before, after) = (Array(lines[..<span.lowerBound]), Array(lines[span.upperBound...]))
    let table = lines[span].map(MarkdownTableRow.init)
    (rows, delimiter) = ([table[0]] + table.dropFirst(2), table[1])
  }
  func text(at cell: Cell) -> String { rows[cell.row].text(cell.column) }
  func range(of cell: Cell) -> NSRange {
    let row = rows[cell.row]
    let preceding = before + (cell.row == 0 ? [] : [rows[0].source, delimiter.source] + rows[1..<cell.row].map(\.source))
    let line = preceding.reduce(0) { $0 + $1.utf16.count + 1 }
    let left = row.cells.prefix(cell.column).reduce(row.prefix.utf16.count) { $0 + $1.utf16.count + 1 }
    let raw = row.cells.indices.contains(cell.column) ? row.cells[cell.column] : ""
    return NSRange(location: line + min(left + raw.prefix(while: \.isWhitespace).utf16.count, row.source.utf16.count), length: text(at: cell).utf16.count)
  }
  mutating func set(_ text: String, at cell: Cell) { rows[cell.row].setCell(cell.column, to: text) }
  func alignment(of column: Int) -> ColumnAlignment? {
    let rule = delimiter.text(column)
    return rule.hasSuffix(":") ? (rule.hasPrefix(":") ? .center : .right) : (rule.hasPrefix(":") ? .left : nil)
  }
  mutating func align(column: Int, to alignment: ColumnAlignment?) {
    let dashes = delimiter.text(column).trimmingCharacters(in: CharacterSet(charactersIn: ":"))
    let (leading, trailing) = (alignment == .left || alignment == .center, alignment == .right || alignment == .center)
    delimiter.setCell(column, to: (leading ? ":" : "") + dashes + (trailing ? ":" : ""))
  }
  private mutating func mutateColumns(_ count: Int, _ update: (inout [String]) -> Void) {
    for rowIndex in rows.indices {
      rows[rowIndex].pad(to: count)
      update(&rows[rowIndex].cells)
      rows[rowIndex].encloseEmptyEdges()
    }
  }
  mutating func insert(_ axis: Axis, at index: Int) {
    if axis == .row {
      var row = rows[min(index, rows.count - 1)]
      row.cells = Array(repeating: "  ", count: width)
      row.encloseEmptyEdges()
      rows.insert(row, at: index)
    } else {
      mutateColumns(width) { $0.insert("  ", at: index) }
      delimiter.cells.insert(" --- ", at: index)
    }
  }
  mutating func remove(_ axis: Axis, at index: Int) {
    if axis == .row { rows.remove(at: index) } else if width == 1 { rows.removeAll() } else {
      mutateColumns(width) { $0.remove(at: index) }
      delimiter.cells.remove(at: index)
      delimiter.encloseEmptyEdges()
    }
  }
  mutating func move(_ axis: Axis, from start: Int, to end: Int) {
    let count = axis == .row ? rows.count : width
    guard start != end, (0..<count).contains(start), (0..<count).contains(end) else { return }
    if axis == .row { rows.insert(rows.remove(at: start), at: end) } else {
      mutateColumns(count) { $0.insert($0.remove(at: start), at: end) }
      delimiter.cells.insert(delimiter.cells.remove(at: start), at: end)
    }
  }
}
