import Foundation
import OmnigentPlatform

/// A nested list starts four columns from its parent's marker.
enum CLIListView {
  nonisolated static let nestedColumns = 4
}

nonisolated enum CLIListMarker {
  static func glyph(ordered: Bool, task: MarkdownTask) -> String {
    switch task {
    case .checked: "\u{2611}"
    case .unchecked: "\u{2610}"
    case .none: ordered ? "" : "\u{2022}"
    }
  }

  /// What VoiceOver reads for the marker; empty for a plain bullet, which says nothing.
  static func label(_ number: Int?, task: MarkdownTask) -> String {
    let state: String? =
      switch task {
      case .checked: "Done"
      case .unchecked: "Not done"
      case .none: nil
      }
    return [number.map(String.init), state].compactMap(\.self).joined(separator: ", ")
  }
}

/// Stacks a list's items one line pitch apart, or a blank line apart once any item takes more
/// than one line, as the Codex CLI spaces a list.
nonisolated struct CLIListLayout {
  let lineHeight: CGFloat
  let compact: CGFloat
  let loose: CGFloat

  /// The gap between items of these heights.
  func gap(heights: [CGFloat]) -> CGFloat {
    heights.contains { $0 > lineHeight * 1.5 } ? loose : compact
  }

}

extension MarkdownBlock {
  /// The fewest characters a line is taken to hold when bounding a block's lines.
  nonisolated static let narrowestLine = 16

  /// An upper bound on the lines the block draws in a column at least ``narrowestLine`` wide.
  nonisolated var lineBound: Int {
    switch self {
    case .paragraph(let text), .heading(_, let text):
      Self.lineBound(String(text.characters)) + 1
    case .code(_, let code): Self.lineBound(code)
    case .html(let text), .math(let text): Self.lineBound(text)
    case .videos: Self.lineBound(mediaLabel(namingSource: true))
    case .image(let source, let alt):
      Self.lineBound(source + alt) + 1
    case .quote(let blocks): blocks.reduce(blocks.count) { $0 + $1.lineBound }
    case .list(_, _, let items):
      items.reduce(0) { total, item in
        total + item.blocks.reduce(item.blocks.count + 1) { $0 + $1.lineBound }
      }
    case .table(let table): 2 * (table.rows.count + 2)
    case .rule: 1
    }
  }

  private nonisolated static func lineBound(_ text: String) -> Int {
    text.split(separator: "\n", omittingEmptySubsequences: false)
      .reduce(0) { $0 + $1.count / narrowestLine + 1 }
  }
}
