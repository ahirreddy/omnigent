extension FileTreeModel {
  /// The containing folder, including an owner's route above the working folder.
  var parentFolder: String? {
    if root == "/" { return nil }
    if !root.isEmpty { return WorkspacePaths.directory(of: root) }
    guard source.canBrowseHost, let folder = source.workingFolder, folder.hasPrefix("/"),
      folder != "/"
    else { return nil }
    return WorkspacePaths.directory(of: folder)
  }

  func activate(_ entry: WorkspaceEntry, openFile: ((WorkspaceEntry) -> Void)?) async {
    if entry.kind.isDirectory, isSearching {
      filter = ""
      await reveal(entry.path)
      await expand(entry.path)
    } else if entry.kind.isDirectory {
      await toggle(entry.path)
    } else {
      var file = entry
      file.path = location(for: entry.path)
      (openFile ?? onOpen)?(file)
    }
  }

  func location(for path: String) -> String {
    // Drop redundant separators and "." while leaving traversal to the core's path validator.
    let path =
      (path.hasPrefix("/") ? "/" : "")
      + path.split(separator: "/").filter { $0 != "." }.joined(separator: "/")
    guard path.hasPrefix("/"), let workspace = source.workingFolder else { return path }
    if path == workspace { return "" }
    let prefix = workspace == "/" ? "/" : workspace + "/"
    return path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : path
  }

  /// Translate the active file into the tree's base before expanding its ancestors.
  func revealLocation(for path: String) async -> String? {
    var target = location(for: path)
    if target.hasPrefix("/") && !source.canBrowseHost { return nil }
    let prefix = root == "/" ? "/" : root + "/"
    if root.hasPrefix("/"), !target.hasPrefix("/"),
      let folder = source.workingFolder, folder.hasPrefix("/")
    {
      let absolute = (folder == "/" ? "" : folder) + "/" + target
      if absolute.hasPrefix(prefix) { target = absolute }
    }
    let within = root.isEmpty ? !target.hasPrefix("/") : target.hasPrefix(prefix)
    if !within {
      await showFolder(target.hasPrefix("/") ? WorkspacePaths.directory(of: target) : "")
    }
    return target
  }
}

extension WorkspaceDataSource {
  /// Sample and workspace-only sources remain at the working folder.
  public var canBrowseHost: Bool { false }
  /// The absolute location of the working folder when the source reports it.
  public var workingFolder: String? { absoluteLocation(of: "") }
  /// Sample and workspace-only sources already know their working folder.
  public func prepareFolderNavigation() {}
}
