import Foundation

enum PaneArrangement: String, CaseIterable {
  case columns = "Columns"
  case rows = "Rows"
  case grid = "Grid"

  var symbol: String {
    switch self {
    case .columns: "rectangle.split.2x1"
    case .rows: "rectangle.split.1x2"
    case .grid: "square.grid.2x2"
    }
  }
}

extension PaneLayout {
  /// Keeps the reading order and gives each row or column an equal share.
  func arranged(_ arrangement: PaneArrangement) -> Self {
    let leaves = keys.map(Self.pane)
    switch arrangement {
    case .columns, .rows:
      return Self.balanced(leaves[...], axis: arrangement == .columns ? .columns : .rows)
    case .grid:
      let count = Int(Double(leaves.count).squareRoot().rounded())
      var remaining = leaves[...]
      var rows: [Self] = []
      for index in 0..<count {
        let width = (remaining.count + count - index - 1) / (count - index)
        rows.append(Self.balanced(remaining.prefix(width), axis: .columns))
        remaining = remaining.dropFirst(width)
      }
      return Self.balanced(rows[...], axis: .rows)
    }
  }

  private static func balanced(_ nodes: ArraySlice<Self>, axis: TerminalSplitAxis) -> Self {
    if nodes.count == 1 { return nodes[nodes.startIndex] }
    let half = (nodes.count + 1) / 2
    return .split(
      axis: axis, ratio: Double(half) / Double(nodes.count),
      first: balanced(nodes.prefix(half), axis: axis),
      second: balanced(nodes.dropFirst(half), axis: axis))
  }

  /// Moves a visible pane to an edge of another, or swaps their contents at the center.
  public func moving(_ source: Key, to target: Key, edge: TabPaneEdge?) -> Self {
    guard source != target, keys.contains(source), keys.contains(target) else { return self }
    guard let edge, let rest = removing(source) else { return swapping(source, target) }
    return rest.splitting(target, with: source, axis: edge.axis, before: edge.isBefore)
  }
}
