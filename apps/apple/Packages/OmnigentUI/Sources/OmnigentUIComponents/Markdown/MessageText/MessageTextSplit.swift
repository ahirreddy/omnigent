#if canImport(AppKit)
  import AppKit
#else
  import UIKit
#endif

/// A message split into runs of blocks drawn as text and the blocks between them.
nonisolated struct MessageTextSplit {
  var pieces: [MessageTextPiece]
  let separatesControls: Bool
  /// The first top-level table after a run of text. A narrower column can scroll it separately.
  let inlineTable: (index: Int, width: CGFloat)?
  private(set) var separatesTable = false
  /// The workspace paths the message cites.
  var cited: [CitedPath]

  /// Splits `blocks` where a block can't be text: display math, a diagram, an image or a
  /// table too wide.
  init(_ blocks: [MarkdownBlock], ramp: TypeRamp, separatesControls: Bool = false) {
    var pieces: [MessageTextPiece] = []
    var run: [MarkdownBlock] = []
    var runGap: CGFloat = 0
    var inlineTable: (index: Int, width: CGFloat)?
    func flush() {
      guard !run.isEmpty else { return }
      pieces.append(
        MessageTextPiece(
          id: pieces.count, gapAbove: runGap, content: .text(run),
          inlineMath: MarkdownBlock.inlineMath(in: run)))
      run = []
    }
    for (index, block) in blocks.enumerated() {
      let gap = ramp.spacing(above: block, after: index > 0 ? blocks[index - 1] : nil)
      let inline = Self.drawsAsText(block, ramp: ramp, separatesControls: separatesControls) {
        if index > 0, inlineTable == nil { inlineTable = (index, $0) }
      }
      if inline {
        if run.isEmpty { runGap = gap }
        run.append(block)
      } else {
        flush()
        pieces.append(MessageTextPiece(id: pieces.count, gapAbove: gap, content: .block(block)))
      }
    }
    flush()
    self.pieces = pieces
    self.inlineTable = pieces.count == 1 ? inlineTable : nil
    self.separatesControls = separatesControls
    cited = MarkdownBlock.citedPaths(in: blocks)
  }

  #if os(iOS)
    /// Retain the drawing before a scrolling table. The native stack lays out the rest.
    func separatingTable(ramp: TypeRamp) -> Self? {
      guard let index = inlineTable?.index, let first = pieces.first,
        case .text(let blocks) = first.content, !separatesTable,
        blocks.indices.contains(index), case .table = blocks[index]
      else { return nil }
      let prefix = Array(blocks.prefix(index))
      let table = blocks[index]
      let gap = ramp.spacing(above: table, after: prefix.last)
      var result = self
      result.separatesTable = true
      result.pieces = [
        MessageTextPiece(
          id: first.id, gapAbove: first.gapAbove, content: .text(prefix),
          inlineMath: MarkdownBlock.inlineMath(in: prefix)),
        MessageTextPiece(id: first.id + 1, gapAbove: gap, content: .block(table)),
      ]
      let suffix = Array(blocks.dropFirst(index + 1))
      if let next = suffix.first {
        result.pieces.append(
          MessageTextPiece(
            id: first.id + 2, gapAbove: ramp.spacing(above: next, after: table),
            content: .text(suffix), inlineMath: MarkdownBlock.inlineMath(in: suffix)))
      }
      return result
    }
  #endif

  /// Whether `block` draws as text. A list or quote holding a block that can't stays whole,
  /// drawn as ``MarkdownView`` draws it.
  static func drawsAsText(
    _ block: MarkdownBlock, ramp: TypeRamp, separatesControls: Bool = false,
    tableWidth: (CGFloat) -> Void = { _ in }
  ) -> Bool {
    switch block {
    case .paragraph, .heading, .rule, .html: true
    case .quote(let blocks):
      blocks.allSatisfy { drawsAsText($0, ramp: ramp, separatesControls: separatesControls) }
    case .list(_, _, let items):
      items.allSatisfy {
        $0.blocks.allSatisfy { drawsAsText($0, ramp: ramp, separatesControls: separatesControls) }
      }
    case .code(let language, _):
      !separatesControls && CodeHighlighting.fenceName(language) != "mermaid"
    #if os(macOS)
      // The grid keeps the same selectable cells and scroll position when a table gains focus.
      case .table: false
    #else
      case .table(let table):
        !separatesControls && MessageTableColumns.fits(table, ramp: ramp, reportWidth: tableWidth)
    #endif
    case .image, .math, .videos: false
    }
  }
}

/// One piece of a split message.
nonisolated struct MessageTextPiece: Identifiable, Sendable {
  enum Content: Sendable {
    case text([MarkdownBlock])
    case block(MarkdownBlock)
  }

  let id: Int
  /// The gap above it, as ``TypeRamp/spacing(above:after:)`` gives it.
  let gapAbove: CGFloat
  let content: Content
  /// The TeX of the inline math its paragraphs typeset, in order, without repeats.
  var inlineMath: [String] = []
}

/// Split messages by text and ramp, so a row built again splits nothing.
final class MessageTextSplits {
  static let shared = MessageTextSplits(limit: 1024)

  private struct Key: Hashable {
    var text: String
    var ramp: TypeRamp
    var separatesControls: Bool
  }

  private var entries: BoundedCache<Key, MessageTextSplit>

  init(limit: Int) {
    entries = BoundedCache(limit: limit)
  }

  func split(_ text: String, ramp: TypeRamp, separatesControls: Bool = false) -> MessageTextSplit {
    entries.value(for: Key(text: text, ramp: ramp, separatesControls: separatesControls)) {
      MessageTextSplit(
        MarkdownCache.shared.blocks(for: text), ramp: ramp, separatesControls: separatesControls)
    }
  }
}

nonisolated extension MarkdownBlock {
  /// The TeX of the inline math in `blocks`' paragraphs, in lists and quotes too, in order and
  /// without repeats: what ``MarkdownParagraphText`` typesets.
  static func inlineMath(in blocks: [MarkdownBlock]) -> [String] {
    var found: [String] = []
    func visit(_ blocks: [MarkdownBlock]) {
      for block in blocks {
        switch block {
        case .paragraph(let text):
          for run in text.runs {
            if let tex = run[MathSpanAttribute.self], !found.contains(tex) { found.append(tex) }
          }
        case .quote(let inner): visit(inner)
        case .list(_, _, let items): for item in items { visit(item.blocks) }
        case .heading, .code, .table, .rule, .html, .image, .math, .videos: break
        }
      }
    }
    visit(blocks)
    return found
  }
}

extension MarkdownBlock {
  /// The block with the workspace paths it cites linked, once they are known to exist.
  func linking(with links: WorkspaceFileLinks) -> MarkdownBlock {
    switch self {
    case .paragraph(let text):
      return .paragraph(links.linking(text))
    case .heading(let level, let text):
      return .heading(level: level, text: links.linking(text))
    case .quote(let blocks):
      return .quote(blocks.map { $0.linking(with: links) })
    case .list(let ordered, let start, let items):
      let linked = items.map {
        MarkdownListItem(blocks: $0.blocks.map { $0.linking(with: links) }, task: $0.task)
      }
      return .list(ordered: ordered, start: start, items: linked)
    case .table(var table):
      table.header = table.header.map { links.linking($0) }
      table.rows = table.rows.map { $0.map { links.linking($0) } }
      return .table(table)
    case .code, .rule, .html, .image, .math, .videos:
      return self
    }
  }
}
