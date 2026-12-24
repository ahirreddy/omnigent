public import Foundation
import Observation
import OmnigentCoreFFI
import cmark_gfm

// MARK: - Formatting

// Text views count in UTF-16 offsets, as `NSString` does.
// swiftlint:disable legacy_objc_type

/// A formatting action of the Markdown editor's toolbar, as the web's `MarkdownEditorToolbar`.
nonisolated public enum MarkdownFormat: String, CaseIterable, Identifiable, Sendable {
  /// `**bold**`.
  case bold
  /// `*italic*`.
  case italic
  /// `~~strikethrough~~`.
  case strikethrough
  /// `` `inline code` ``.
  case code
  /// `[text](https://)`.
  case link
  /// Plain text: drops heading, quote and list markers.
  case paragraph
  /// `# Heading 1`.
  case heading1
  /// `## Heading 2`.
  case heading2
  /// `### Heading 3`.
  case heading3
  /// `> Quote`.
  case quote
  /// `- Bullet`.
  case bulletList
  /// `1. Numbered`.
  case numberedList
  /// `- [ ] Task`.
  case taskList

  /// The raw value.
  public var id: String { rawValue }

  /// The toolbar's label, as the web's button titles.
  public var title: String {
    switch self {
    case .bold: "Bold"
    case .italic: "Italic"
    case .strikethrough: "Strikethrough"
    case .code: "Inline code"
    case .link: "Link"
    case .paragraph: "Normal"
    case .heading1: "Heading 1"
    case .heading2: "Heading 2"
    case .heading3: "Heading 3"
    case .quote: "Quote"
    case .bulletList: "Bullet list"
    case .numberedList: "Numbered list"
    case .taskList: "Task list"
    }
  }

  /// The toolbar's symbol.
  public var systemImage: String {
    switch self {
    case .bold: "bold"
    case .italic: "italic"
    case .strikethrough: "strikethrough"
    case .code: "chevron.left.forwardslash.chevron.right"
    case .link: "link"
    case .paragraph: "paragraphsign"
    case .heading1: "1.square"
    case .heading2: "2.square"
    case .heading3: "3.square"
    case .quote: "text.quote"
    case .bulletList: "list.bullet"
    case .numberedList: "list.number"
    case .taskList: "checklist"
    }
  }

  /// The marker that wraps a selection, for inline formats.
  var wrapper: String? {
    switch self {
    case .bold: "**"
    case .italic: "*"
    case .strikethrough: "~~"
    case .code: "`"
    default: nil
    }
  }

  /// The marker that starts each line, for block formats (`nil` for Normal and inline ones).
  var linePrefix: String? {
    switch self {
    case .heading1: "# "
    case .heading2: "## "
    case .heading3: "### "
    case .quote: "> "
    case .bulletList: "- "
    case .taskList: "- [ ] "
    case .numberedList: "1. "
    default: nil
    }
  }
}

/// One replacement in a text and the selection after it, in UTF-16 offsets as text views count.
nonisolated public struct TextReplacement: Hashable, Sendable {
  /// The replaced range.
  public var range: NSRange
  /// The new text.
  public var text: String
  /// The selection afterwards.
  public var selection: NSRange
}

/// Applies Markdown formats to the source text: inline formats wrap or unwrap the selection,
/// block formats toggle a marker on each selected line.
nonisolated public enum MarkdownFormatting {
  // swiftlint:disable large_tuple
  /// Matches a line's block marker after its indentation: a heading, quote, task, bullet or
  /// number.
  private static var blockMarker: Regex<(Substring, Substring, Substring)> {
    /^(\s*)(#{1,6}\s+|>\s?|[-*+]\s+\[[ xX]\]\s+|[-*+]\s+|\d+[.)]\s+)/
  }
  // swiftlint:enable large_tuple

  /// The replacement that applies `format` to `selection` of `text`.
  /// - Parameters:
  ///   - format: The format.
  ///   - text: The source.
  ///   - selection: The selected range (empty for the caret).
  /// - Returns: The replacement.
  public static func apply(_ format: MarkdownFormat, to text: String, selection: NSRange)
    -> TextReplacement
  {
    let source = text as NSString
    let location = min(max(selection.location, 0), source.length)
    let selection = NSRange(
      location: location, length: min(max(selection.length, 0), source.length - location))
    if let marker = format.wrapper { return wrap(source, selection, marker) }
    if format == .link { return link(source, selection) }
    return lines(source, selection, format)
  }

  private static func wrap(_ text: NSString, _ selection: NSRange, _ marker: String)
    -> TextReplacement
  {
    let width = (marker as NSString).length
    let selected = text.substring(with: selection)
    if selected.contains("\n") { return wrapLines(text, selection, marker) }
    let before = NSRange(location: selection.location - width, length: width)
    let after = NSRange(location: NSMaxRange(selection), length: width)
    if before.location >= 0, NSMaxRange(after) <= text.length,
      text.substring(with: before) == marker, text.substring(with: after) == marker
    {
      return TextReplacement(
        range: NSUnionRange(before, after), text: selected,
        selection: NSRange(location: before.location, length: selection.length))
    }
    if selection.length >= 2 * width, selected.hasPrefix(marker), selected.hasSuffix(marker) {
      let inner = (selected as NSString).substring(
        with: NSRange(location: width, length: selection.length - 2 * width))
      return TextReplacement(
        range: selection, text: inner,
        selection: NSRange(location: selection.location, length: selection.length - 2 * width))
    }
    return TextReplacement(
      range: selection, text: marker + selected + marker,
      selection: NSRange(location: selection.location + width, length: selection.length))
  }

  /// A paragraph's inline marks end at its boundary. Keep heading/list prefixes and blank lines.
  private static func wrapLines(_ text: NSString, _ selection: NSRange, _ marker: String)
    -> TextReplacement
  {
    var edits: [NSRange] = []
    var start = text.lineRange(for: NSRange(location: selection.location, length: 0)).location
    while start < NSMaxRange(selection) {
      let line = text.lineRange(for: NSRange(location: start, length: 0))
      let source = text.substring(with: line).trimmingCharacters(in: .newlines)
      var body = source[...]
      while let prefix = body.prefixMatch(of: blockMarker) {
        body = body[prefix.range.upperBound...]
      }
      let visible = body.trimmingCharacters(in: .whitespaces)
      if !visible.isEmpty {
        let prefix =
          source.utf16.count - body.utf16.count + body.prefix { $0.isWhitespace }.utf16.count
        let range = NSIntersectionRange(
          NSRange(location: start + prefix, length: visible.utf16.count), selection)
        if range.length > 0 { edits.append(range) }
      }
      start = NSMaxRange(line)
    }
    let result = NSMutableString(string: text.substring(with: selection))
    let remove =
      !edits.isEmpty
      && edits.allSatisfy {
        let content = text.substring(with: $0)
        return $0.length >= 2 * marker.utf16.count && content.hasPrefix(marker)
          && content.hasSuffix(marker)
      }
    for range in edits.reversed() {
      let content = text.substring(with: range)
      let replacement =
        remove
        ? String(content.dropFirst(marker.count).dropLast(marker.count)) : marker + content + marker
      result.replaceCharacters(
        in: NSRange(location: range.location - selection.location, length: range.length),
        with: replacement)
    }
    return .init(
      range: selection, text: result as String,
      selection: .init(location: selection.location, length: result.length))
  }

  private static func link(_ text: NSString, _ selection: NSRange) -> TextReplacement {
    let label = text.substring(with: selection)
    let url = "https://"
    let replacement = "[\(label)](\(url))"
    let selected =
      label.isEmpty
      ? NSRange(location: selection.location + 1, length: 0)
      : NSRange(
        location: selection.location + (label as NSString).length + 3,
        length: (url as NSString).length)
    return TextReplacement(range: selection, text: replacement, selection: selected)
  }

  private static func lines(_ text: NSString, _ selection: NSRange, _ format: MarkdownFormat)
    -> TextReplacement
  {
    // A selection that ends at the start of a line leaves that line alone.
    var covered = selection
    if covered.length > 0, text.character(at: NSMaxRange(covered) - 1) == 0x0A {
      covered.length -= 1
    }
    var block = text.lineRange(for: covered)
    if block.length > 0, text.character(at: NSMaxRange(block) - 1) == 0x0A { block.length -= 1 }
    let lines = text.substring(with: block).components(separatedBy: "\n")
    let stripped = lines.map(strip)
    let nonEmpty = lines.indices.filter { !lines[$0].trimmingCharacters(in: .whitespaces).isEmpty }
    let alreadyFormatted =
      !nonEmpty.isEmpty
      && nonEmpty.allSatisfy { has(format, lines[$0]) }
    var number = 0
    let rewritten = lines.indices.map { index -> String in
      let (indent, body) = stripped[index]
      guard let prefix = format.linePrefix, !alreadyFormatted,
        nonEmpty.contains(index) || lines.count == 1
      else { return indent + body }
      number += 1
      return indent + (format == .numberedList ? "\(number). " : prefix) + body
    }
    let replacement = rewritten.joined(separator: "\n")
    let newLength = (replacement as NSString).length
    if selection.length == 0, lines.count == 1 {
      // Keep the caret on the same character of the line's text.
      let shift = newLength - block.length
      let caret = max(block.location, min(selection.location + shift, block.location + newLength))
      return TextReplacement(
        range: block, text: replacement, selection: NSRange(location: caret, length: 0))
    }
    return TextReplacement(
      range: block, text: replacement,
      selection: NSRange(location: block.location, length: newLength))
  }

  /// A line's indentation and its text without a block marker.
  private static func strip(_ line: String) -> (String, String) {
    guard let match = line.prefixMatch(of: blockMarker) else {
      let indent = line.prefix { $0 == " " || $0 == "\t" }
      return (String(indent), String(line.dropFirst(indent.count)))
    }
    return (String(match.output.1), String(line[match.range.upperBound...]))
  }

  /// Whether `line` already carries `format`'s marker.
  private static func has(_ format: MarkdownFormat, _ line: String) -> Bool {
    let body = line.drop { $0 == " " || $0 == "\t" }
    switch format {
    case .numberedList:
      return body.prefixMatch(of: /\d+[.)]\s+/) != nil
    case .bulletList:
      return body.prefixMatch(of: /[-*+]\s+/) != nil && body.prefixMatch(of: /[-*+]\s+\[/) == nil
    case .taskList:
      return body.prefixMatch(of: /[-*+]\s+\[[ xX]\]\s+/) != nil
    default:
      guard let prefix = format.linePrefix else { return false }
      return body.hasPrefix(prefix) && !body.dropFirst(prefix.count).hasPrefix("#")
    }
  }
}
// swiftlint:enable legacy_objc_type

// MARK: - Rich Editing Document & File Routing

/// Editable source for a prose section, code block or table, including its original separator.
@Observable
final class MarkdownEditingBlock: Identifiable {
  let id: Int
  var source: String { didSet { findProjection = nil } }
  @ObservationIgnored var findProjection: MarkdownFindProjection?
  let separator: String
  var fullSource: String { source + separator }
  let isDiagram: Bool
  let isCode: Bool
  let isTable: Bool
  let startsInSource: Bool

  init(
    id: Int, source: String, isDiagram: Bool, isCode: Bool = false, isTable: Bool = false,
    startsInSource: Bool = false
  ) {
    self.id = id
    let end = source.lastIndex { $0 != "\n" }.map { source.index(after: $0) } ?? source.startIndex
    self.source = String(source[..<end])
    separator = String(source[end...])
    self.isDiagram = isDiagram
    self.isCode = isCode
    self.isTable = isTable
    self.startsInSource = startsInSource
  }
}

/// A selection in one native text view, identified independently of the current caret.
struct MarkdownBlockSelection: Equatable {
  var block: Int
  var range: NSRange
}

/// The document keeps the exact source as its blocks are edited. A fresh parse happens on
/// leaving a block, so typing a new heading or list never replaces the active text view.
@Observable
final class MarkdownEditingDocument {
  private(set) var blocks: [MarkdownEditingBlock]
  var source: String { blocks.map(\.fullSource).joined() }
  init(_ text: String = "") { blocks = text.isEmpty ? [] : Self.parse(text) }

  func replace(_ source: String) { blocks = Self.parse(source) }

  func rangeInDocument(_ range: NSRange, block: MarkdownEditingBlock) -> NSRange {
    let before = blocks.prefix { $0 !== block }.reduce(0) { $0 + $1.fullSource.utf16.count }
    return NSRange(location: before + range.location, length: range.length)
  }

  /// Literal and rendered matches share a selection when they point to the same source text.
  func matches(_ query: String) -> MarkdownFindResults {
    let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
    var result = MarkdownFindResults(query: needle)
    guard !needle.isEmpty else { return result }
    for block in blocks {
      let literal = Set(MarkdownFindProjection.ranges(of: needle, in: block.source))
      if !block.isCode, block.findProjection == nil {
        block.findProjection = MarkdownFindProjection(block.source)
      }
      let visible = Set(block.findProjection?.ranges(matching: needle) ?? [])
      let starts = Set(visible.map(\.location))
      let ends = Set(visible.map(NSMaxRange))
      // A decoded entity or escaped punctuation can cover more source than a literal hit.
      let sourceOnly = literal.filter {
        !starts.contains($0.location) && !ends.contains(NSMaxRange($0))
      }
      let ranges = sourceOnly.union(visible).sorted {
        ($0.location, $0.length) < ($1.location, $1.length)
      }
      if !ranges.isEmpty {
        result.ranges[block.id] = ranges
        result.ordered += ranges.map { MarkdownBlockSelection(block: block.id, range: $0) }
        if !sourceOnly.isEmpty { result.sourceBlocks.insert(block.id) }
      }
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
        let offset = lines.prefix(index).reduce(0) { $0 + $1.utf16.count + 1 }
        let target = String(lines[index])
        let range = comment.anchor.flatMap { target.range(of: $0) }.map { NSRange($0, in: target) }
        return MarkdownBlockSelection(
          block: block.id,
          range: NSRange(
            location: offset + (range?.location ?? 0), length: range?.length ?? target.utf16.count))
      }
      first += count
    }
    return nil
  }

  /// Insert at the active prose caret. A selected table or code block keeps its contents intact.
  func insertTable(
    rows: Int, columns: Int, editing: MarkdownEditingBlock?, selection: NSRange?,
    selectedSource: NSRange?
  ) -> MarkdownEditingBlock? {
    let text = source
    var range = NSRange(location: text.utf16.count, length: 0)
    if let block = editing ?? selectedSource.flatMap({ block(containing: $0.location) }) {
      let end = NSRange(location: block.source.utf16.count, length: 0)
      let local = editing != nil && !block.isCode && !block.isTable ? (selection ?? end) : end
      range = rangeInDocument(local, block: block)
    }
    guard
      let change = MarkdownTableSource.insertion(
        rows: rows, columns: columns, into: text, at: range),
      let replacement = Range(range, in: text)
    else { return nil }
    replace(text.replacingCharacters(in: replacement, with: change.text))
    return block(containing: change.selection.location)
  }

  /// Makes a finished cell or structural edit part of the window's undo history.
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
    var diagram: Bool
    var code: Bool
    var table: Bool
    var startsInSource: Bool
    var isProse: Bool { !code && !table }
  }

  private static func parse(_ source: String) -> [MarkdownEditingBlock] {
    let rows = source.split(separator: "\n", omittingEmptySubsequences: false)
    let nodes: [ParsedBlock] =
      unsafe WorkspaceMarkdownParser.read(source) { _, root in
        var result: [ParsedBlock] = []
        var current = unsafe cmark_node_first_child(root)
        while let node = unsafe current {
          let line = Int(unsafe cmark_node_get_start_line(node)) - 1
          let info = unsafe cmark_node_get_fence_info(node).map { unsafe String(cString: $0) }
          if rows.indices.contains(line), result.last?.line != line {
            let code = unsafe cmark_node_get_type(node) == CMARK_NODE_CODE_BLOCK
            let diagram =
              info?.lowercased().split(whereSeparator: \.isWhitespace).first == "mermaid"
            var empty = false
            if diagram, let literal = unsafe cmark_node_get_literal(node) {
              empty = unsafe String(cString: literal).trimmingCharacters(
                in: .whitespacesAndNewlines
              ).isEmpty
            }
            let table =
              unsafe cmark_node_get_type_string(node).map { unsafe String(cString: $0) == "table" }
              ?? false
            // TextKit can select across adjoining prose. Tables and code keep their own controls.
            if code || table || result.last?.isProse != true {
              result.append(
                .init(line: line, diagram: diagram, code: code, table: table, startsInSource: empty)
              )
            }
          }
          unsafe current = cmark_node_next(node)
        }
        return result
      } ?? []
    guard !nodes.isEmpty else {
      return [MarkdownEditingBlock(id: 0, source: source, isDiagram: false)]
    }
    return nodes.enumerated().map { index, node in
      let start = index == 0 ? 0 : node.line
      let end = index + 1 < nodes.count ? nodes[index + 1].line : rows.count
      let suffix = end < rows.count ? "\n" : ""
      return MarkdownEditingBlock(
        id: index, source: rows[start..<end].joined(separator: "\n") + suffix,
        isDiagram: node.diagram, isCode: node.code, isTable: node.table,
        startsInSource: node.startsInSource)
    }
  }
}

/// Markdown surface selection agrees with the browser's UTF-8 size limits.
struct WorkspaceMarkdownFileRouting {
  static let richLimit = 256 * 1024
  static let previewLimit = 1024 * 1024
  let isLarge: Bool
  let usesSourceEditor: Bool
  let modes: [FileViewMode]

  init(file: WorkspaceFile, editor: FileEditor?) {
    guard FilePreviewKind.of(path: file.path) == .markdown, case .text(let preview) = file.preview
    else {
      isLarge = false
      usesSourceEditor = false
      modes = []
      return
    }
    let size = editor.map { UInt64($0.initialByteCount) } ?? file.byteCount
    isLarge = size > Self.richLimit
    let full = !preview.serverTruncated && !preview.clipped
    usesSourceEditor = isLarge && full && editor != nil
    let canPreview = size <= Self.previewLimit && full
    if isLarge {
      modes = (canPreview ? [.preview] : []) + [usesSourceEditor ? .edit : .source]
    } else {
      modes = (canPreview ? [.preview] : []) + [.source] + (full && editor != nil ? [.edit] : [])
    }
  }

  func mode(preference: FileViewMode, visit: FileViewMode?) -> FileViewMode {
    guard isLarge else { return preference }
    return visit ?? (preference == .source ? (usesSourceEditor ? .edit : .source) : .preview)
  }
}

// MARK: - Find Projection

struct MarkdownFindResults {
  var query = ""
  var ordered: [MarkdownBlockSelection] = []
  var active: MarkdownBlockSelection?
  var ranges: [Int: [NSRange]] = [:]
  var sourceBlocks: Set<Int> = []
}

/// Maps each rendered UTF-16 unit back to its original source span, grouped by Markdown text block.
struct MarkdownFindProjection {
  private struct Paragraph {
    var text = ""
    var origins: [NSRange] = []
  }

  private var paragraphs: [Paragraph] = []

  init(_ source: String) {
    guard
      let parsed = try? AttributedString(
        markdown: source, options: .init(appliesSourcePositionAttributes: true))
    else { return }
    let units = Array(source.utf16)
    var group: PresentationIntent?
    var paragraph = Paragraph()
    for run in parsed.runs {
      if group != run.presentationIntent {
        if !paragraph.text.isEmpty { paragraphs.append(paragraph) }
        paragraph = Paragraph()
        group = run.presentationIntent
      }
      if run.inlinePresentationIntent?.contains(.softBreak) == true,
        let previous = paragraph.origins.last
      {
        paragraph.text.append(" ")
        paragraph.origins.append(NSRange(location: NSMaxRange(previous), length: 0))
        continue
      }
      let visible = String(parsed[run.range].characters)
      let origins =
        run.markdownSourcePosition.flatMap { NSRange($0, in: source) }.map {
          Self.origins(for: visible, in: units, from: $0.location)
        } ?? []
      if !origins.isEmpty {
        paragraph.text.append(visible)
        paragraph.origins.append(contentsOf: origins)
      } else {
        // An attachment or an unmappable run cannot bridge two unrelated pieces of text.
        if !paragraph.text.isEmpty { paragraphs.append(paragraph) }
        paragraph = Paragraph()
      }
    }
    if !paragraph.text.isEmpty { paragraphs.append(paragraph) }
  }

  func ranges(matching needle: String) -> [NSRange] {
    paragraphs.flatMap { paragraph in
      Self.ranges(of: needle, in: paragraph.text).map { range in
        NSUnionRange(paragraph.origins[range.location], paragraph.origins[NSMaxRange(range) - 1])
      }
    }
  }

  static func ranges(of needle: String, in text: String) -> [NSRange] {
    var remaining = text.startIndex..<text.endIndex
    var utf16Offset = 0
    var results: [NSRange] = []
    while let range = text.range(of: needle, options: .caseInsensitive, range: remaining),
      !range.isEmpty
    {
      let location = utf16Offset + text[remaining.lowerBound..<range.lowerBound].utf16.count
      let selection = NSRange(location: location, length: text[range].utf16.count)
      results.append(selection)
      utf16Offset = NSMaxRange(selection)
      remaining = range.upperBound..<text.endIndex
    }
    return results
  }

  private static func origins(for visible: String, in source: [UInt16], from start: Int)
    -> [NSRange]
  {
    let displayed = Array(visible.utf16)
    guard source.indices.contains(start) else { return [] }
    if !displayed.contains(38), !displayed.contains(92), source[start...].starts(with: displayed) {
      return (start..<(start + displayed.count)).map { NSRange(location: $0, length: 1) }
    }
    var origins: [NSRange] = []
    var cursor = start
    while origins.count < displayed.count, cursor < source.count {
      let wanted = displayed[origins.count...]
      if source[cursor] == 38, let entity = decodedEntity(in: source, at: cursor),
        wanted.starts(with: entity.units)
      {
        origins.append(contentsOf: repeatElement(entity.source, count: entity.units.count))
        cursor = NSMaxRange(entity.source)
      } else if source[cursor] == 92, cursor + 1 < source.count,
        let character = Unicode.Scalar(source[cursor + 1]), character.isASCII,
        CharacterSet.punctuationCharacters.union(.symbols).contains(character),
        source[cursor + 1] == wanted.first
      {
        origins.append(NSRange(location: cursor, length: 2))
        cursor += 2
      } else if source[cursor] == wanted.first {
        origins.append(NSRange(location: cursor, length: 1))
        cursor += 1
      } else {
        return []
      }
    }
    return origins.count == displayed.count ? origins : []
  }

  private static func decodedEntity(in source: [UInt16], at start: Int) -> (
    source: NSRange, units: [UInt16]
  )? {
    guard let end = source[start..<min(source.count, start + 34)].firstIndex(of: 59) else {
      return nil
    }
    let literal = String(decoding: source[start...end], as: UTF16.self)
    guard
      let parsed = try? AttributedString(
        markdown: literal, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
    else { return nil }
    let decoded = String(parsed.characters)
    guard !decoded.isEmpty, decoded != literal else { return nil }
    return (NSRange(location: start, length: end - start + 1), Array(decoded.utf16))
  }
}

// MARK: - Table Source

/// The row keeps the original outer pipes, padding and inline Markdown.
nonisolated struct MarkdownTableRow: Equatable {
  var prefix = ""
  var cells: [String]
  var suffix = ""
  var source: String { prefix + cells.joined(separator: "|") + suffix }

  init(_ line: String) {
    var cells = [String]()
    var start = line.startIndex
    var escaped = false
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
    if cells.count > 1, cells.last?.allSatisfy(\.isWhitespace) == true {
      suffix = "|" + cells.removeLast()
    }
    self.cells = cells
  }

  func text(_ index: Int) -> String {
    cells.indices.contains(index) ? cells[index].trimmingCharacters(in: .whitespaces) : ""
  }

  mutating func pad(to width: Int) {
    if cells.count < width {
      cells.append(contentsOf: repeatElement("  ", count: width - cells.count))
    }
  }

  mutating func setCell(_ index: Int, to text: String) {
    pad(to: index + 1)
    let raw = cells[index]
    let leading = raw.prefix(while: \.isWhitespace)
    let trailing = raw.dropFirst(leading.count).reversed().prefix(while: \.isWhitespace).reversed()
    var encoded = ""
    var escaped = false
    for character in text {
      if character == "|" && !escaped { encoded.append("\\") }
      encoded += character.isNewline ? "<br>" : String(character)
      escaped = character == "\\" && !escaped
    }
    cells[index] = String(leading) + encoded + String(trailing)
    encloseEmptyEdges()
  }

  /// An empty edge cell needs an outer pipe or the Markdown parser shifts the remaining cells.
  mutating func encloseEmptyEdges() {
    if prefix.isEmpty && (cells.count == 1 || text(0).isEmpty) { prefix = "|" }
    if suffix.isEmpty && (cells.count == 1 || text(cells.count - 1).isEmpty) { suffix = "|" }
  }
}

/// Editable GFM rows and their original delimiter line. cmark determines which lines belong to the table.
struct MarkdownTableSource: Equatable {
  struct Cell: Hashable {
    let row: Int
    let column: Int
  }

  enum Axis: String, CaseIterable { case row, column }
  enum ColumnAlignment: String, CaseIterable { case left, center, right }
  static let sizes = 1...6

  /// Insert a block at the caret, keeping blank lines between it and neighboring paragraphs.
  static func insertion(rows: Int, columns: Int, into source: String, at selection: NSRange)
    -> TextReplacement?
  {
    guard sizes.contains(rows), sizes.contains(columns), let range = Range(selection, in: source)
    else { return nil }
    let row = "|" + String(repeating: "  |", count: columns)
    let delimiter = "|" + String(repeating: " --- |", count: columns)
    let table = ([row, delimiter] + Array(repeating: row, count: rows - 1)).joined(separator: "\n")
    let before = source[..<range.lowerBound]
    let after = source[range.upperBound...]
    let prefix =
      before.isEmpty || before.hasSuffix("\n\n") ? "" : (before.hasSuffix("\n") ? "\n" : "\n\n")
    let suffix =
      after.isEmpty || after.hasPrefix("\n\n") ? "" : (after.hasPrefix("\n") ? "\n" : "\n\n")
    return TextReplacement(
      range: selection, text: prefix + table + suffix,
      selection: NSRange(location: selection.location + prefix.utf16.count + 2, length: 0))
  }
  var rows: [MarkdownTableRow]
  var delimiter: MarkdownTableRow
  private let before: [String]
  private let after: [String]
  var width: Int { delimiter.cells.count }
  var source: String {
    let lines =
      rows.isEmpty ? [] : [rows[0].source, delimiter.source] + rows.dropFirst().map(\.source)
    return (before + lines + after).joined(separator: "\n")
  }

  init?(_ source: String) {
    let lines = source.components(separatedBy: "\n")
    let span: Range<Int>? = unsafe WorkspaceMarkdownParser.read(source) { _, root in
      guard let node = unsafe cmark_node_first_child(root),
        let kind = unsafe cmark_node_get_type_string(node), unsafe String(cString: kind) == "table"
      else { return nil }
      let start = Int(unsafe cmark_node_get_start_line(node)) - 1
      let end = Int(unsafe cmark_node_get_end_line(node))
      return start >= 0 && end >= start + 2 && end <= lines.count ? start..<end : nil
    }
    guard let span else { return nil }
    before = Array(lines[..<span.lowerBound])
    after = Array(lines[span.upperBound...])
    let table = lines[span].map(MarkdownTableRow.init)
    rows = [table[0]] + table.dropFirst(2)
    delimiter = table[1]
  }

  func text(at cell: Cell) -> String { rows[cell.row].text(cell.column) }

  /// The exact source selection used by file comments and Copy Markdown.
  func range(of cell: Cell) -> NSRange {
    let row = rows[cell.row]
    let preceding =
      before
      + (cell.row == 0
        ? [] : [rows[0].source, delimiter.source] + rows[1..<cell.row].map(\.source))
    let line = preceding.reduce(0) { $0 + $1.utf16.count + 1 }
    let left = row.cells.prefix(cell.column).reduce(row.prefix.utf16.count) {
      $0 + $1.utf16.count + 1
    }
    let raw = row.cells.indices.contains(cell.column) ? row.cells[cell.column] : ""
    return NSRange(
      location: line
        + min(left + raw.prefix(while: \.isWhitespace).utf16.count, row.source.utf16.count),
      length: text(at: cell).utf16.count)
  }

  mutating func set(_ text: String, at cell: Cell) { rows[cell.row].setCell(cell.column, to: text) }

  func alignment(of column: Int) -> ColumnAlignment? {
    let rule = delimiter.text(column)
    if rule.hasSuffix(":") { return rule.hasPrefix(":") ? .center : .right }
    return rule.hasPrefix(":") ? .left : nil
  }

  mutating func align(column: Int, to alignment: ColumnAlignment?) {
    let dashes = delimiter.text(column).trimmingCharacters(in: CharacterSet(charactersIn: ":"))
    let leading = alignment == .left || alignment == .center
    let trailing = alignment == .right || alignment == .center
    let rule = (leading ? ":" : "") + dashes + (trailing ? ":" : "")
    delimiter.setCell(column, to: rule)
  }

  mutating func insert(_ axis: Axis, at index: Int) {
    if axis == .row {
      var row = rows[min(index, rows.count - 1)]
      row.cells = Array(repeating: "  ", count: width)
      row.encloseEmptyEdges()
      rows.insert(row, at: index)
    } else {
      let count = width
      for rowIndex in rows.indices {
        rows[rowIndex].pad(to: count)
        rows[rowIndex].cells.insert("  ", at: index)
        rows[rowIndex].encloseEmptyEdges()
      }
      delimiter.cells.insert(" --- ", at: index)
    }
  }

  mutating func remove(_ axis: Axis, at index: Int) {
    if axis == .row {
      rows.remove(at: index)
    } else if width == 1 {
      rows.removeAll()
    } else {
      for rowIndex in rows.indices {
        rows[rowIndex].pad(to: width)
        rows[rowIndex].cells.remove(at: index)
        rows[rowIndex].encloseEmptyEdges()
      }
      delimiter.cells.remove(at: index)
      delimiter.encloseEmptyEdges()
    }
  }

  mutating func move(_ axis: Axis, from start: Int, to end: Int) {
    let count = axis == .row ? rows.count : width
    guard start != end, (0..<count).contains(start), (0..<count).contains(end) else { return }
    if axis == .row {
      rows.insert(rows.remove(at: start), at: end)
    } else {
      for rowIndex in rows.indices {
        rows[rowIndex].pad(to: count)
        let cell = rows[rowIndex].cells.remove(at: start)
        rows[rowIndex].cells.insert(cell, at: end)
        rows[rowIndex].encloseEmptyEdges()
      }
      delimiter.cells.insert(delimiter.cells.remove(at: start), at: end)
    }
  }
}
