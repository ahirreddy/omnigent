/// The table keeps only rows visible through the current folder expansion.
struct PullRequestOutlineRows {
  struct Row {
    let node: PullRequestFileTree
    let depth: Int
  }

  struct Toggle {
    let expanded: Bool
    let changedRows: Range<Int>
  }

  private var files: [PullRequestTreeFile] = []
  private var roots: [PullRequestFileTree] = []
  private(set) var collapsed: Set<String> = []
  private(set) var rows: [Row] = []

  /// Returns whether the table needs new row identities. File metadata can change in place.
  mutating func update(files: [PullRequestTreeFile], collapsed: Set<String>) -> Bool {
    let changedFiles = files != self.files
    guard changedFiles || collapsed != self.collapsed else { return false }
    if changedFiles {
      self.files = files
      roots = PullRequestFileTree.build(files)
    }
    self.collapsed = collapsed
    let previous = rows
    rows = visible(roots, at: 0)
    return !previous.elementsEqual(rows, by: { $0.node.id == $1.node.id })
  }

  mutating func toggle(row index: Int) -> Toggle? {
    guard rows.indices.contains(index), case .folder(_, let path, let children) = rows[index].node
    else { return nil }
    let depth = rows[index].depth
    let start = index + 1
    if collapsed.remove(path) != nil {
      let opened = visible(children, at: depth + 1)
      rows.insert(contentsOf: opened, at: start)
      return Toggle(expanded: true, changedRows: start..<(start + opened.count))
    }
    collapsed.insert(path)
    let end = rows[start...].firstIndex { $0.depth <= depth } ?? rows.endIndex
    rows.removeSubrange(start..<end)
    return Toggle(expanded: false, changedRows: start..<end)
  }

  private func visible(_ nodes: [PullRequestFileTree], at depth: Int) -> [Row] {
    var result: [Row] = []
    func append(_ children: [PullRequestFileTree], at level: Int) {
      for node in children {
        result.append(Row(node: node, depth: level))
        if case .folder(_, let path, let descendants) = node, !collapsed.contains(path) {
          append(descendants, at: level + 1)
        }
      }
    }
    append(nodes, at: depth)
    return result
  }
}
