import Foundation
public import Observation
public import OmnigentCoreFFI

/// File tree sort order placing folders first and breaking ties by path.
nonisolated public enum FileTreeSort: String, CaseIterable, Identifiable, Sendable {
  /// Sort alphabetically by filename.
  case name
  /// Sort by most recently modified first.
  case lastEdited
  /// Sort by largest byte size first.
  case size
  /// Sort by file extension.
  case type

  /// Raw identifier.
  public var id: String { rawValue }
  /// Menu display title.
  public var title: String { metadata.title }
  /// Menu SF Symbol name.
  public var symbol: String { metadata.symbol }

  private var metadata: (title: String, symbol: String) {
    switch self {
    case .name: ("Filename", "textformat")
    case .lastEdited: ("Last edited", "clock")
    case .size: ("Size", "arrow.up.arrow.down")
    case .type: ("Type", "doc")
    }
  }

  /// Returns `entries` sorted in this order.
  public func sorted(_ entries: [WorkspaceEntry]) -> [WorkspaceEntry] {
    entries.sorted { left, right in
      if left.kind.isDirectory != right.kind.isDirectory { return left.kind.isDirectory }
      return ascends(left, right)
    }
  }

  private func ascends(_ left: WorkspaceEntry, _ right: WorkspaceEntry) -> Bool {
    let byPath = left.path.localizedStandardCompare(right.path) == .orderedAscending
    switch self {
    case .name: return byPath
    case .lastEdited: return Self.descending(left.modifiedAt, right.modifiedAt, otherwise: byPath)
    case .size: return Self.descending(left.size, right.size, otherwise: byPath)
    case .type:
      let (leftType, rightType) = (Self.fileExtension(left.name), Self.fileExtension(right.name))
      return leftType == rightType ? byPath : leftType < rightType
    }
  }

  private static func descending<Value: Comparable>(
    _ left: Value?, _ right: Value?, otherwise tie: Bool
  ) -> Bool {
    switch (left, right) {
    case (nil, nil): tie
    case (nil, _): false
    case (_, nil): true
    case (let left?, let right?): left == right ? tie : left > right
    }
  }

  private static func fileExtension(_ name: String) -> String {
    guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return "" }
    return name[name.index(after: dot)...].lowercased()
  }
}

/// Lazily loaded workspace file tree with pagination, sorting, and filename search.
@Observable
public final class FileTreeModel {
  /// Visible row content variant.
  nonisolated public enum RowContent: Hashable, Sendable {
    /// File or directory entry.
    case entry(WorkspaceEntry, isExpanded: Bool)
    /// Initial directory page loading indicator.
    case loading
    /// Load-more pagination trigger.
    case loadMore
    /// Empty directory placeholder.
    case empty
    /// Directory read failure with retry action.
    case failure(WorkspaceFailure)
    /// Filename search match entry.
    case match(WorkspaceEntry)
    /// Informational search note.
    case note(String)
  }

  /// Visible row in the flattened file tree.
  nonisolated public struct Row: Hashable, Sendable, Identifiable {
    /// Stable row identifier.
    public var id: String
    /// Parent directory path.
    public var directory: String
    /// Nesting depth starting at 0.
    public var depth: Int
    /// Row content payload.
    public var content: RowContent

    /// Underlying entry for entry and search-match rows.
    public var entry: WorkspaceEntry? {
      switch content {
      case .entry(let entry, _), .match(let entry): entry
      default: nil
      }
    }
  }

  private enum Listing {
    case loading
    case loaded
    case failed(WorkspaceFailure)
  }

  let source: any WorkspaceDataSource
  private var children: [String: [WorkspaceEntry]] = [:]
  private var cursors: [String: String] = [:]
  private var listingRequests: [String: UUID] = [:]
  private var listings: [String: Listing] = [:]
  private var loadingMore: Set<String> = []
  private var searchGeneration = 0
  private var pendingSearch: Task<Void, Never>?

  /// Current root folder path relative to the workspace.
  public private(set) var root = ""
  /// Path of the active open document.
  public internal(set) var activePath: String?
  /// Currently expanded directory paths.
  public private(set) var expanded: Set<String> = []
  /// Visible flattened tree rows.
  public private(set) var rows: [Row] = []
  /// Selected row identifier.
  public var selection: String?
  /// Callback invoked when a file entry is opened.
  public var onOpen: ((WorkspaceEntry) -> Void)?
  /// Shows dot-prefixed entries when true.
  public var showsHidden = false { didSet { if showsHidden != oldValue { rebuild() } } }
  /// Filename filter query.
  public var filter = "" { didSet { if filter != oldValue { searchChanged() } } }
  /// Comma-separated include glob patterns.
  public var include = "" { didSet { if include != oldValue { searchChanged() } } }
  /// Comma-separated exclude glob patterns.
  public var exclude = "" { didSet { if exclude != oldValue { searchChanged() } } }
  /// Shows include and exclude filter fields when true.
  public var showsSearchFilters = false
  /// Active sort order.
  public var sort = FileTreeSort.name { didSet { if sort != oldValue { rebuild() } } }
  /// Filename search load state.
  public internal(set) var search: LoadState<PathSearchResult> = .idle
  /// Debounce delay before running filename search.
  public var searchDelay: Duration = .milliseconds(250)

  /// Creates a file tree model over `source` rooted at `root`.
  public init(source: any WorkspaceDataSource, root: String = "") {
    self.root = root
    self.source = source
    rebuild()
  }

  /// Whether the root directory has completed at least one successful load.
  public var hasLoadedRoot: Bool { children[root] != nil }

  /// Failure from loading the root directory, if any.
  public var rootFailure: WorkspaceFailure? {
    if case .failed(let failure) = listings[root] { failure } else { nil }
  }

  /// Entry corresponding to `selection`, if any.
  public var selectedEntry: WorkspaceEntry? {
    selection.flatMap { selected in rows.first { $0.id == selected }?.entry }
  }

  /// Whether a non-empty filename search query is active.
  public var isSearching: Bool { !query.isEmpty }
  private var query: String { filter.trimmingCharacters(in: .whitespaces) }

  /// Loads the root directory's first page once.
  public func loadRoot() async {
    if listings[root] == nil { await load(root, after: nil) }
  }

  /// Toggles expansion of `path`.
  public func toggle(_ path: String) async {
    if expanded.contains(path) { collapse(path) } else { await expand(path) }
  }

  /// Expands `path`, loading its first page if needed.
  public func expand(_ path: String) async {
    expanded.insert(path)
    rebuild()
    if listings[path] == nil { await load(path, after: nil) }
  }

  /// Collapses `path`.
  public func collapse(_ path: String) {
    expanded.remove(path)
    if let selection, selection.hasPrefix(path + "/") { self.selection = path }
    rebuild()
  }

  /// Loads the next page of `directory`.
  public func loadMore(_ directory: String) async {
    guard let cursor = cursors[directory], !loadingMore.contains(directory) else { return }
    loadingMore.insert(directory)
    defer { loadingMore.remove(directory) }
    await load(directory, after: cursor)
  }

  /// Retries loading a failed `directory`.
  public func retry(_ directory: String) async {
    listings[directory] = nil
    await load(directory, after: nil)
  }

  /// Reloads the root, expanded directories, and active search.
  public func refresh() async {
    let directories =
      [root] + expanded.filter { $0 != root && (root.isEmpty || $0.hasPrefix(root + "/")) }.sorted()
    for directory in children.keys where !directories.contains(directory) {
      children[directory] = nil
      cursors[directory] = nil
      listings[directory] = nil
    }
    for directory in directories { await load(directory, after: nil) }
    if isSearching { await searchNow() }
  }

  /// Moves selection by `offset` entry rows, clamped to the ends.
  public func moveSelection(by offset: Int) {
    let entries = rows.compactMap(\.entry)
    guard !entries.isEmpty else { return }
    guard let selection, let index = entries.firstIndex(where: { $0.path == selection }) else {
      self.selection = (offset >= 0 ? entries.first : entries.last)?.path
      return
    }
    self.selection = entries[min(max(index + offset, 0), entries.count - 1)].path
  }

  /// Expands a collapsed selected directory or moves selection to its first child.
  public func stepIn() async {
    guard let entry = selectedEntry, entry.kind.isDirectory else { return }
    if expanded.contains(entry.path) {
      if let first = rows.first(where: { $0.directory == entry.path && $0.entry != nil }) {
        selection = first.id
      }
    } else {
      await expand(entry.path)
    }
  }

  /// Collapses an expanded selected directory or selects its parent directory.
  public func stepOut() {
    guard let selection else { return }
    if expanded.contains(selection) {
      collapse(selection)
      return
    }
    let parent = WorkspacePaths.directory(of: selection)
    if parent != root && !parent.isEmpty { self.selection = parent }
  }

  /// Activates the selected row (opening files or toggling/revealing directories).
  public func activateSelection(openFile: ((WorkspaceEntry) -> Void)? = nil) async {
    if let entry = selectedEntry { await activate(entry, openFile: openFile) }
  }

  /// Changes the tree root to `path`.
  public func showFolder(_ path: String) async {
    let path = location(for: path)
    guard root != path, !path.hasPrefix("/") || source.canBrowseHost else { return }
    root = path
    selection = nil
    pendingSearch?.cancel()
    searchGeneration += 1
    search = .idle
    rebuild()
    await loadRoot()
    if root == path && isSearching { await searchNow() }
  }

  /// Expands every ancestor of `path` and selects it.
  public func reveal(_ path: String, expandingFolder: Bool = false) async {
    if isSearching {
      filter = ""
      await searchNow()
    }
    guard let path = await revealLocation(for: path) else { return }
    let start = root
    let tail = start.isEmpty ? path[...] : path.dropFirst(start == "/" ? 1 : start.count + 1)
    var folder = start
    await loadRoot()
    for component in tail.split(separator: "/") {
      let next =
        folder.isEmpty ? String(component) : (folder == "/" ? "/" : folder + "/") + component
      while children[folder]?.contains(where: { $0.path == next }) != true,
        let cursor = cursors[folder], !loadingMore.contains(folder)
      {
        await loadMore(folder)
        if cursors[folder] == cursor { break }
      }
      guard root == start, let entry = children[folder]?.first(where: { $0.path == next }) else {
        return
      }
      if component.hasPrefix(".") { showsHidden = true }
      if next != path || expandingFolder {
        guard entry.kind.isDirectory else { return }
        await expand(next)
      }
      folder = next
    }
    if root == start { selection = path }
  }

  /// Runs filename search immediately without waiting for debounce.
  public func searchNow() async {
    pendingSearch?.cancel()
    pendingSearch = nil
    searchGeneration += 1
    let current = searchGeneration
    let (query, include, exclude) = (query, include, exclude)
    guard !query.isEmpty else {
      search = .idle
      rebuild()
      return
    }
    if search.value == nil { search = .loading }
    rebuild()
    let result: LoadState<PathSearchResult>
    do {
      result = .loaded(
        try await source.searchPaths(query, under: root, include: include, exclude: exclude))
    } catch {
      result = .failed(error)
    }
    guard current == searchGeneration else { return }
    search = result
    rebuild()
  }

  var parentFolder: String? {
    if root == "/" { return nil }
    if !root.isEmpty { return WorkspacePaths.directory(of: root) }
    guard source.canBrowseHost, let folder = source.workingFolder, folder.hasPrefix("/"),
      folder != "/"
    else { return nil }
    return WorkspacePaths.directory(of: folder)
  }

  func dismissHostFolders() async {
    children = children.filter { !$0.key.hasPrefix("/") }
    cursors = cursors.filter { !$0.key.hasPrefix("/") }
    listings = listings.filter { !$0.key.hasPrefix("/") }
    expanded = expanded.filter { !$0.hasPrefix("/") }
    if root.hasPrefix("/") { await showFolder("") } else { rebuild() }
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
    let normalized =
      (path.hasPrefix("/") ? "/" : "")
      + path.split(separator: "/").filter { $0 != "." }.joined(separator: "/")
    guard normalized.hasPrefix("/"), let workspace = source.workingFolder else { return normalized }
    if normalized == workspace { return "" }
    let prefix = workspace == "/" ? "/" : workspace + "/"
    return normalized.hasPrefix(prefix) ? String(normalized.dropFirst(prefix.count)) : normalized
  }

  private func revealLocation(for path: String) async -> String? {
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

  private func load(_ directory: String, after cursor: String?) async {
    let request = UUID()
    listingRequests[directory] = request
    defer { if listingRequests[directory] == request { listingRequests[directory] = nil } }
    if cursor == nil {
      listings[directory] = .loading
      rebuild()
    }
    do {
      let page = try await source.listDirectory(directory, after: cursor)
      guard listingRequests[directory] == request, !directory.hasPrefix("/") || source.canBrowseHost
      else { return }
      if cursor == nil {
        children[directory] = page.entries
      } else {
        children[directory, default: []].append(contentsOf: page.entries)
      }
      cursors[directory] = page.nextCursor
      listings[directory] = .loaded
    } catch {
      guard listingRequests[directory] == request else { return }
      if cursor == nil {
        children[directory] = nil
        cursors[directory] = nil
      }
      listings[directory] = .failed(error)
    }
    rebuild()
  }

  private func isShown(_ entry: WorkspaceEntry) -> Bool {
    showsHidden || !entry.name.hasPrefix(".")
  }

  private func rebuild() {
    var result: [Row] = []
    if isSearching {
      appendMatches(into: &result)
    } else {
      append(directory: root, depth: 0, into: &result)
    }
    rows = result
  }

  private func append(directory: String, depth: Int, into result: inout [Row]) {
    switch listings[directory] {
    case nil, .loading:
      if children[directory] == nil {
        result.append(
          Row(id: directory + "#loading", directory: directory, depth: depth, content: .loading))
        return
      }
    case .failed(let failure):
      result.append(
        Row(
          id: directory + "#failure", directory: directory, depth: depth,
          content: .failure(failure)))
      return
    case .loaded: break
    }
    let entries = sort.sorted((children[directory] ?? []).filter(isShown))
    if entries.isEmpty, !directory.isEmpty {
      result.append(
        Row(id: directory + "#empty", directory: directory, depth: depth, content: .empty))
    }
    for entry in entries {
      let isExpanded = entry.kind.isDirectory && expanded.contains(entry.path)
      result.append(
        Row(
          id: entry.path, directory: directory, depth: depth,
          content: .entry(entry, isExpanded: isExpanded)))
      if isExpanded { append(directory: entry.path, depth: depth + 1, into: &result) }
    }
    if cursors[directory] != nil {
      result.append(
        Row(id: directory + "#more", directory: directory, depth: depth, content: .loadMore))
    }
  }

  private func searchChanged() {
    pendingSearch?.cancel()
    searchGeneration += 1
    let delay = searchDelay
    pendingSearch = Task { [weak self] in
      do { try await Task.sleep(for: delay) } catch { return }
      self?.pendingSearch = nil
      await self?.searchNow()
    }
  }

  private func appendMatches(into result: inout [Row]) {
    switch search {
    case .idle, .loading:
      result.append(Row(id: "#search-loading", directory: "", depth: 0, content: .loading))
      if search.value == nil { return }
    case .failed(let failure):
      result.append(Row(id: "#search-failure", directory: "", depth: 0, content: .failure(failure)))
      return
    case .loaded: break
    }
    let matches = sort.sorted((search.value?.entries ?? []).filter(isShown))
    for entry in matches {
      result.append(
        Row(
          id: entry.path, directory: WorkspacePaths.directory(of: entry.path), depth: 0,
          content: .match(entry)))
    }
    if matches.isEmpty {
      result.append(
        Row(id: "#search-none", directory: "", depth: 0, content: .note("No matching files")))
    } else if search.value?.truncated == true {
      result.append(
        Row(
          id: "#search-more", directory: "", depth: 0,
          content: .note("More files match. Refine the search to see them.")))
    }
  }
}
