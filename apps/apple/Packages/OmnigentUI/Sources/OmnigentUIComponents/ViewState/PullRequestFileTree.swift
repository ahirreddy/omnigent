import Foundation

/// The changed files as a folder tree, as the web's Changes sidebar builds it: a chain of
/// single-folder children folds into one row ("omnigent/runner"), folders come before files, and
/// each group keeps the order its first file appeared in.
nonisolated public indirect enum PullRequestFileTree: Hashable, Sendable {
  /// A file leaf; `name` is its last path component.
  case file(name: String, file: PullRequestTreeFile)
  /// A folder: its name, possibly a folded chain, and the full path of its deepest folder.
  case folder(name: String, path: String, children: [Self])

  /// A stable id: the file's or folder's path.
  public var id: String {
    switch self {
    case .file(_, let file): "f:\(file.path)"
    case .folder(_, let path, _): "d:\(path)"
    }
  }

  /// The tree of `files`.
  /// - Parameter files: The files, in list order.
  /// - Returns: The top-level nodes.
  public static func build(_ files: [PullRequestTreeFile]) -> [Self] {
    let root = Folder(name: "", path: "")
    for file in files {
      let parts = file.path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
      var folder = root
      for (offset, component) in parts.dropLast().enumerated() {
        folder = folder.child(named: component, atRoot: offset == 0)
      }
      if let name = parts.last { folder.children.append(.file(name: name, file: file)) }
    }
    return root.children.map { $0.compacted() }.foldersFirst()
  }

  private final class Folder {
    let name: String
    let path: String
    var children: [Node] = []
    private var folders: [String: Folder] = [:]

    init(name: String, path: String) {
      self.name = name
      self.path = path
    }

    func child(named name: String, atRoot: Bool) -> Folder {
      if let existing = folders[name] { return existing }
      let child = Folder(name: name, path: atRoot ? name : "\(path)/\(name)")
      folders[name] = child
      children.append(.folder(child))
      return child
    }
  }

  private enum Node {
    case file(name: String, file: PullRequestTreeFile)
    case folder(Folder)

    /// Folds single-folder chains, children first so one merge per level suffices.
    func compacted() -> PullRequestFileTree {
      switch self {
      case .file(let name, let file): return .file(name: name, file: file)
      case .folder(let folder):
        let children = folder.children.map { $0.compacted() }
        if children.count == 1, case .folder(let name, let path, let grandchildren) = children[0] {
          return .folder(name: "\(folder.name)/\(name)", path: path, children: grandchildren)
        }
        return .folder(name: folder.name, path: folder.path, children: children.foldersFirst())
      }
    }
  }
}

extension [PullRequestFileTree] {
  /// Folders, then files, each in first-seen order.
  nonisolated fileprivate func foldersFirst() -> Self {
    filter { if case .folder = $0 { true } else { false } }
      + filter { if case .file = $0 { true } else { false } }
  }
}
