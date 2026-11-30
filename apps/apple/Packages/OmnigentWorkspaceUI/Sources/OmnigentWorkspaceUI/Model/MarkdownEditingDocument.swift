import Foundation
import Observation
import cmark_gfm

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

extension MarkdownEditingDocument {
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

  private func block(containing offset: Int) -> MarkdownEditingBlock? {
    var start = 0
    for block in blocks {
      let end = start + block.fullSource.utf16.count
      if (start..<end).contains(offset) { return block }
      start = end
    }
    return nil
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
}
