import Foundation
import cmark_gfm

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
