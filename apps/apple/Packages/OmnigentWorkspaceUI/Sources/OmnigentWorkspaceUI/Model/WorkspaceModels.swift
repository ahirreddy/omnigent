import Foundation
public import Observation

/// Content search: the query being edited, and the last search's results. Editing the query
/// does not clear the results; they stay labeled with the query that produced them until the
/// next search finishes, as in the web panel.
@Observable
public final class ContentSearchModel {
  private let source: any WorkspaceDataSource
  private var generation = 0

  /// The query being edited.
  public var query = ContentSearchQuery()
  /// Whether the include and exclude fields are shown.
  public var showsFilters = false
  /// The last search.
  public private(set) var state: LoadState<ContentSearchResult> = .idle
  /// The query that produced `state`.
  public private(set) var searchedQuery: ContentSearchQuery?
  /// The selected match id.
  public var selection: String?

  /// A search model over `source`.
  /// - Parameter source: Where results come from.
  public init(source: any WorkspaceDataSource) {
    self.source = source
  }

  /// Runs the current query. A search started later wins over one still in flight.
  public func search() async {
    guard query.isSubmittable else { return }
    generation += 1
    let current = generation
    let submitted = query
    state = .loading
    searchedQuery = submitted
    let result: LoadState<ContentSearchResult>
    do {
      result = .loaded(try await source.searchContent(submitted))
    } catch {
      result = .failed(error)
    }
    guard current == generation else { return }
    state = result
    selection = result.value?.files.first?.matches.first?.id
  }

  /// Shows `result` as the last search of the current query, for previews and restored state.
  /// - Parameter result: The result to show.
  public func restore(_ result: ContentSearchResult) {
    generation += 1
    state = .loaded(result)
    searchedQuery = query
    selection = result.files.first?.matches.first?.id
  }

  /// All matches in display order, for keyboard navigation.
  public var matches: [ContentMatch] { state.value?.files.flatMap(\.matches) ?? [] }

  /// Moves the selection `offset` matches, clamped to the ends.
  /// - Parameter offset: Positive moves down.
  public func moveSelection(by offset: Int) {
    let all = matches
    guard !all.isEmpty else { return }
    guard let selection, let index = all.firstIndex(where: { $0.id == selection }) else {
      self.selection = all.first?.id
      return
    }
    self.selection = all[min(max(index + offset, 0), all.count - 1)].id
  }
}

/// What the document area shows.
nonisolated public enum WorkspaceDocument: Hashable, Sendable {
  /// A file, optionally scrolled to a 1-based line.
  case file(path: String, line: UInt64?)
  /// A changed file's diff.
  case diff(path: String)

  /// The document's path.
  public var path: String {
    switch self {
    case .file(let path, _), .diff(let path): path
    }
  }

  /// Identifies the document's tab: one tab per file and one per diff, whatever the line.
  public var tabID: String {
    switch self {
    case .file(let path, _): "file:\(path)"
    case .diff(let path): "diff:\(path)"
    }
  }
}

/// The panels a workspace inspector offers.
nonisolated public enum WorkspaceTab: String, Hashable, Sendable, CaseIterable, Identifiable {
  /// The file tree.
  case files
  /// Content search.
  case search
  /// Changed files.
  case changes

  /// The tab title.
  public var title: String {
    switch self {
    case .files: "Files"
    case .search: "Search"
    case .changes: "Changes"
    }
  }

  /// The tab symbol.
  public var symbol: String {
    switch self {
    case .files: "folder"
    case .search: "magnifyingglass"
    case .changes: "plusminus"
    }
  }

  /// The raw value.
  public var id: String { rawValue }
}

/// One session environment's workspace: the tree, search, changes and the open document.
@Observable
public final class WorkspaceBrowserModel {
  /// Where everything is read from.
  public let source: any WorkspaceDataSource
  /// The file tree.
  public let tree: FileTreeModel
  /// Content search.
  public let search: ContentSearchModel
  /// Changed files.
  public let changes: ChangesModel
  /// The selected inspector tab.
  public var tab: WorkspaceTab = .files
  /// The shown document; `nil` shows the panel.
  public private(set) var document: WorkspaceDocument?
  /// The documents open as tabs, in the order they opened.
  public private(set) var openDocuments: [WorkspaceDocument] = []
  /// The open file, when `document` is a file.
  public private(set) var file: LoadState<WorkspaceFile> = .idle
  /// The exact review comment requested by a link to this file.
  public private(set) var linkedCommentID: String?
  /// The open diff, when `document` is a diff.
  public private(set) var diff: LoadState<FileDiff> = .idle
  /// Edits of text files, by path; they outlive their tab until saved or discarded.
  public internal(set) var editors: [String: FileEditor] = [:]
  /// Review comments on opened files, by path.
  public internal(set) var comments: [String: LoadState<[FileCommentLine]>] = [:]
  /// A tab whose close waits for its unsaved edits to be saved or discarded.
  public var pendingClose: WorkspaceDocument? {
    get { closeRequest?.edited.first }
    set { closeRequest = newValue.map { DocumentClose(tabs: [$0], kept: nil, edited: [$0]) } }
  }
  struct DocumentClose {
    let tabs: [WorkspaceDocument]
    let kept: WorkspaceDocument?
    let edited: [WorkspaceDocument]
  }
  var closeRequest: DocumentClose?
  var fileVisits: [String: WorkspaceFileVisits] = [:]
  var pendingFileVisit: WorkspaceFileVisit?
  private(set) var generation = 0

  func replaceTab(_ previous: WorkspaceDocument, with next: WorkspaceDocument) {
    if let index = openDocuments.firstIndex(where: { $0.tabID == previous.tabID }) {
      openDocuments[index] = next
    }
  }

  /// A browser over `source`.
  /// - Parameter source: Where everything is read from.
  public init(source: any WorkspaceDataSource) {
    self.source = source
    tree = FileTreeModel(source: source)
    search = ContentSearchModel(source: source)
    changes = ChangesModel(source: source)
    changes.onListingChanged = { [weak self] in
      if let self, case .diff = self.document, let document = self.document {
        await self.open(document)
      }
    }
    tree.onOpen = { [weak self] entry in
      Task { await self?.open(.file(path: entry.path, line: nil)) }
    }
    UnsavedFileEdits.register(self)
  }

  /// Opens `document` as a tab (or in its existing tab) and shows it, reading it.
  /// - Parameters:
  ///   - document: The file or diff.
  ///   - commentID: The comment to reveal after the file and its anchors arrive.
  public func open(_ document: WorkspaceDocument, commentID: String? = nil) async {
    // Excel and Parquet files open only on their table: no diff or line view, as on the web.
    let document =
      SpreadsheetFormat.of(path: document.path) == nil
      ? document : .file(path: document.path, line: nil)
    generation += 1
    let current = generation
    if let index = openDocuments.firstIndex(where: { $0.tabID == document.tabID }) {
      openDocuments[index] = document
    } else {
      openDocuments.append(document)
    }
    self.document = document
    linkedCommentID = commentID
    tree.activePath = document.path
    // Left selected under another document, the row couldn't be clicked to open its diff again.
    if case .diff(changes.selection ?? "") = document {} else { changes.selection = nil }
    switch document {
    case .file(let path, _):
      diff = .idle
      file = .loading
      let result: LoadState<WorkspaceFile>
      do {
        result = .loaded(try await source.readFile(path))
      } catch {
        result = .failed(error)
      }
      guard current == generation else { return }
      if let loaded = result.value { prepareEditor(for: loaded) }
      file = result
      if let loaded = result.value {
        await loadComments(for: loaded)
        revealLinkedComment(in: path, generation: current)
      }
    case .diff(let path):
      file = .idle
      diff = .loading
      let result: LoadState<FileDiff>
      do {
        result = .loaded(try await changes.fileDiff(path))
      } catch {
        result = .failed(error)
      }
      if current == generation { diff = result }
    }
  }

  private func revealLinkedComment(in path: String, generation request: Int) {
    guard generation == request, let linkedCommentID,
      let line = comments[path]?.value?.first(where: { $0.id == linkedCommentID })?.line
    else { return }
    reveal(line: line)
  }

  /// Marks `line` in the shown file without reading it again (a file comment's position, once
  /// the file's text is known).
  /// - Parameter line: A 1-based line.
  public func reveal(line: UInt64) {
    guard case .file(let path, let shown) = document, shown != line else { return }
    let revealed = WorkspaceDocument.file(path: path, line: line)
    if let index = openDocuments.firstIndex(where: { $0.tabID == revealed.tabID }) {
      openDocuments[index] = revealed
    }
    document = revealed
  }

  /// Closes the shown document's tab and shows the panel.
  public func close() {
    if let document {
      openDocuments.removeAll { $0.tabID == document.tabID }
      fileVisits[document.tabID] = nil
    }
    tree.activePath = openDocuments.last?.path
    hideDocument()
  }

  /// Closes `document`'s tab. When it was shown, the tab after it (else the last) shows, or
  /// the panel when no tab is left.
  /// - Parameter document: The document.
  public func close(_ document: WorkspaceDocument) async {
    guard let index = openDocuments.firstIndex(where: { $0.tabID == document.tabID }) else {
      return
    }
    if case .file(let path, _) = document, editors[path]?.isDirty == true {
      pendingClose = document
      return
    }
    openDocuments.remove(at: index)
    fileVisits[document.tabID] = nil
    if tree.activePath == document.path { tree.activePath = openDocuments.last?.path }
    guard self.document?.tabID == document.tabID else { return }
    if let next = openDocuments.indices.contains(index) ? openDocuments[index] : openDocuments.last
    {
      await open(next)
    } else {
      hideDocument()
    }
  }

  /// Closes the open file and diff tabs, optionally keeping and showing one of them.
  public func closeDocuments(except id: String?) async {
    let kept = openDocuments.first { $0.tabID == id }
    guard id == nil || kept != nil, closeRequest == nil else { return }
    let tabs = openDocuments.filter { $0.tabID != id }
    guard !tabs.isEmpty else { return }
    await requestDocumentClose(tabs, keeping: kept)
  }

  func requestDocumentClose(_ tabs: [WorkspaceDocument], keeping kept: WorkspaceDocument?) async {
    let edited = tabs.filter { tab in
      if case .file(let path, _) = tab { return editors[path]?.isDirty == true }
      return false
    }
    if let first = edited.first {
      // The document viewer presents the save dialog, including when a fixed panel was shown.
      if document == nil { await open(first) }
      closeRequest = DocumentClose(tabs: tabs, kept: kept, edited: edited)
      return
    }
    let shown = document
    for tab in tabs where tab.tabID != shown?.tabID { await close(tab) }
    if let shown, tabs.contains(where: { $0.tabID == shown.tabID }) { await close(shown) }
    if let kept, document?.tabID != kept.tabID,
      let current = openDocuments.first(where: { $0.tabID == kept.tabID })
    {
      await open(current)
    }
  }

  /// Shows the panel, keeping the open tabs.
  public func hideDocument() {
    generation += 1
    document = nil
    file = .idle
    diff = .idle
    changes.selection = nil
  }

  /// Handles `session.changed_files.invalidated`: reloads changes and the tree, and the open
  /// document when it may have changed.
  public func changedFilesInvalidated() async {
    await changes.reload()
    await tree.refresh()
    if let document { await open(document) }
  }
}
