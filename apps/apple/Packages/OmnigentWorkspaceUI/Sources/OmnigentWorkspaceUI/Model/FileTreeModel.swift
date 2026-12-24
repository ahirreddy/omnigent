import Foundation
public import Observation
public import OmnigentCoreFFI

/// How the Files tab orders entries, as the web's sort menu: folders first, then by the chosen
/// key, with the path breaking ties.
nonisolated public enum FileTreeSort: String, CaseIterable, Identifiable, Sendable {
  /// By name.
  case name
  /// Most recently edited first; entries without a time last.
  case lastEdited
  /// Largest first; folders and entries without a size by name.
  case size
  /// By extension.
  case type

  /// The raw value.
  public var id: String { rawValue }

  /// The menu title.
  public var title: String {
    switch self {
    case .name: "Filename"
    case .lastEdited: "Last edited"
    case .size: "Size"
    case .type: "Type"
    }
  }

  /// The menu symbol.
  public var symbol: String {
    switch self {
    case .name: "textformat"
    case .lastEdited: "clock"
    case .size: "arrow.up.arrow.down"
    case .type: "doc"
    }
  }

  /// `entries` in this order.
  /// - Parameter entries: Siblings, or search matches.
  /// - Returns: The ordered entries.
  public func sorted(_ entries: [WorkspaceEntry]) -> [WorkspaceEntry] {
    entries.sorted { left, right in
      let leftIsFolder = left.kind.isDirectory
      if leftIsFolder != right.kind.isDirectory { return leftIsFolder }
      return ascends(left, right)
    }
  }

  private func ascends(_ left: WorkspaceEntry, _ right: WorkspaceEntry) -> Bool {
    let byPath = left.path.localizedStandardCompare(right.path) == .orderedAscending
    switch self {
    case .name:
      return byPath
    case .lastEdited:
      return Self.descending(left.modifiedAt, right.modifiedAt, otherwise: byPath)
    case .size:
      return Self.descending(left.size, right.size, otherwise: byPath)
    case .type:
      let leftType = Self.fileExtension(left.name)
      let rightType = Self.fileExtension(right.name)
      return leftType == rightType ? byPath : leftType < rightType
    }
  }

  /// Larger first and missing values last; `tie` when the values do not decide.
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

/// The file tree: directories load lazily, one page at a time, when first expanded. A name
/// filter searches the whole workspace on the server (with optional include and exclude globs)
/// and lists the matches flat, as the web's Files panel does.
///
/// `rows` is the flattened visible tree (entries plus loading, "load more", empty and error
/// placeholders), recomputed after every change so a long tree scrolls without re-walking it.
/// Keyboard navigation works on `rows`: up and down move the selection, right expands or steps
/// into a directory, left collapses or steps out to the parent, return opens.
@Observable
public final class FileTreeModel {
  /// What a visible row shows.
  nonisolated public enum RowContent: Hashable, Sendable {
    /// A file or directory.
    case entry(WorkspaceEntry, isExpanded: Bool)
    /// The directory's first page is loading.
    case loading
    /// More entries can be loaded.
    case loadMore
    /// The directory is empty.
    case empty
    /// The directory could not be read.
    case failure(WorkspaceFailure)
    /// A search match, shown with its folder.
    case match(WorkspaceEntry)
    /// A note under the search results.
    case note(String)
  }

  /// One visible row.
  nonisolated public struct Row: Hashable, Sendable, Identifiable {
    /// Unique among rows: the entry path, or the directory path plus a placeholder suffix.
    public var id: String
    /// The directory the row belongs to.
    public var directory: String
    /// Indentation level; top-level entries are 0.
    public var depth: Int
    /// What it shows.
    public var content: RowContent

    /// The entry, for entry rows.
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

  /// The browsed folder, relative to the session workspace.
  public private(set) var root = ""
  /// The last viewed document still open in this workspace.
  public internal(set) var activePath: String?
  /// Expanded directories.
  public private(set) var expanded: Set<String> = []
  /// The visible rows, in order.
  public private(set) var rows: [Row] = []
  /// The selected entry path.
  public var selection: String?
  /// Called when a file is opened (return, double click).
  public var onOpen: ((WorkspaceEntry) -> Void)?
  /// Shows entries whose name starts with a dot; hidden by default, as the web.
  public var showsHidden = false {
    didSet { if showsHidden != oldValue { rebuild() } }
  }
  /// Finds files whose name or path contains this text, anywhere in the workspace.
  public var filter = "" {
    didSet { if filter != oldValue { searchChanged() } }
  }
  /// Comma-separated globs a match must match ("files to include").
  public var include = "" {
    didSet { if include != oldValue { searchChanged() } }
  }
  /// Comma-separated globs a match must not match ("files to exclude").
  public var exclude = "" {
    didSet { if exclude != oldValue { searchChanged() } }
  }
  /// Whether the include and exclude fields are shown.
  public var showsSearchFilters = false
  /// How entries are ordered.
  public var sort = FileTreeSort.name {
    didSet { if sort != oldValue { rebuild() } }
  }
  /// The last search of `filter`.
  public internal(set) var search: LoadState<PathSearchResult> = .idle
  /// The pause after typing before searching.
  public var searchDelay: Duration = .milliseconds(250)

  /// A tree over `source`. Call `loadRoot()` to read the first page.
  /// - Parameters:
  ///   - source: Where entries come from.
  ///   - root: The folder to start in, relative to the workspace.
  public init(source: any WorkspaceDataSource, root: String = "") {
    self.root = root
    self.source = source
    rebuild()
  }

  /// A successful listing, including an empty directory.
  public var hasLoadedRoot: Bool { children[root] != nil }

  /// The root failure, when the root could not be read.
  public var rootFailure: WorkspaceFailure? {
    if case .failed(let failure) = listings[root] { return failure }
    return nil
  }

  /// The selected entry.
  public var selectedEntry: WorkspaceEntry? {
    guard let selection else { return nil }
    return rows.first { $0.id == selection }?.entry
  }

  /// Reads the root's first page, once.
  public func loadRoot() async {
    guard listings[root] == nil else { return }
    await load(root, after: nil)
  }

  /// Expands or collapses `path`.
  /// - Parameter path: A directory.
  public func toggle(_ path: String) async {
    if expanded.contains(path) {
      collapse(path)
    } else {
      await expand(path)
    }
  }

  /// Expands `path`, reading its first page when it has none.
  /// - Parameter path: A directory.
  public func expand(_ path: String) async {
    expanded.insert(path)
    rebuild()
    if listings[path] == nil {
      await load(path, after: nil)
    }
  }

  /// Collapses `path`. Its loaded entries are kept.
  /// - Parameter path: A directory.
  public func collapse(_ path: String) {
    expanded.remove(path)
    if let selection, selection.hasPrefix(path + "/") {
      self.selection = path
    }
    rebuild()
  }

  /// Reads the next page of `directory`.
  /// - Parameter directory: A directory with a next cursor.
  public func loadMore(_ directory: String) async {
    guard let cursor = cursors[directory], !loadingMore.contains(directory) else { return }
    loadingMore.insert(directory)
    defer { loadingMore.remove(directory) }
    await load(directory, after: cursor)
  }

  /// Retries a directory that failed.
  /// - Parameter directory: The directory.
  public func retry(_ directory: String) async {
    listings[directory] = nil
    await load(directory, after: nil)
  }

  /// Re-reads the root and every expanded directory from their first page, for example after
  /// `session.changed_files.invalidated`, and runs a search again. Collapsed directories are
  /// forgotten and reload when expanded again.
  public func refresh() async {
    let directories =
      [root] + expanded.filter { $0 != root && (root.isEmpty || $0.hasPrefix(root + "/")) }.sorted()
    for directory in children.keys where !directories.contains(directory) {
      children[directory] = nil
      cursors[directory] = nil
      listings[directory] = nil
    }
    for directory in directories {
      await load(directory, after: nil)
    }
    if isSearching { await searchNow() }
  }

  // MARK: Keyboard

  /// Moves the selection `offset` entry rows, clamped to the ends.
  /// - Parameter offset: Positive moves down.
  public func moveSelection(by offset: Int) {
    let entries = rows.compactMap(\.entry)
    guard !entries.isEmpty else { return }
    guard let selection, let index = entries.firstIndex(where: { $0.path == selection }) else {
      self.selection = (offset >= 0 ? entries.first : entries.last)?.path
      return
    }
    let target = min(max(index + offset, 0), entries.count - 1)
    self.selection = entries[target].path
  }

  /// Right arrow: expands a collapsed directory, or steps into an expanded one.
  public func stepIn() async {
    guard let entry = selectedEntry, entry.kind.isDirectory else { return }
    if expanded.contains(entry.path) {
      // The first row shown: a hidden or unsorted entry would select nothing visible.
      if let first = rows.first(where: { $0.directory == entry.path && $0.entry != nil }) {
        selection = first.id
      }
    } else {
      await expand(entry.path)
    }
  }

  /// Left arrow: collapses an expanded directory, or steps out to the parent.
  public func stepOut() {
    guard let selection else { return }
    if expanded.contains(selection) {
      collapse(selection)
      return
    }
    let parent = WorkspacePaths.directory(of: selection)
    if parent != root && !parent.isEmpty { self.selection = parent }
  }

  /// Return: opens a file or toggles a directory; a folder found by a search is shown in the
  /// tree.
  public func activateSelection(openFile: ((WorkspaceEntry) -> Void)? = nil) async {
    guard let entry = selectedEntry else { return }
    await activate(entry, openFile: openFile)
  }

  // MARK: Loading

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
    case .loaded:
      break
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
      if isExpanded {
        append(directory: entry.path, depth: depth + 1, into: &result)
      }
    }
    if cursors[directory] != nil {
      result.append(
        Row(id: directory + "#more", directory: directory, depth: depth, content: .loadMore))
    }
  }
}

// MARK: - Folder Navigation & Locations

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

  func dismissHostFolders() async {
    children = children.filter { !$0.key.hasPrefix("/") }
    cursors = cursors.filter { !$0.key.hasPrefix("/") }
    listings = listings.filter { !$0.key.hasPrefix("/") }
    expanded = expanded.filter { !$0.hasPrefix("/") }
    if root.hasPrefix("/") { await showFolder("") } else { rebuild() }
  }

  /// Shows a folder as the root of the tree and any filename search.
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
  /// A folder citation also opens the selected folder in the current tree scope.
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
}

// MARK: - Path Search

extension FileTreeModel {
  /// Whether the filter has text, so the rows are search matches.
  public var isSearching: Bool { !query.isEmpty }

  private var query: String { filter.trimmingCharacters(in: .whitespaces) }

  /// Searches the current filter now, skipping the pause.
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

  private func searchChanged() {
    pendingSearch?.cancel()
    searchGeneration += 1
    let delay = searchDelay
    pendingSearch = Task { [weak self] in
      do {
        try await Task.sleep(for: delay)
      } catch {
        return  // A newer keystroke replaced this search.
      }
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
    case .loaded:
      break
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
