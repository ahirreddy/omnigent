import Foundation
public import Observation
public import OmnigentCoreFFI

/// Workspace host availability reported by the server.
public nonisolated enum SessionHostAvailability: Equatable, Sendable {
  /// No host availability report received.
  case unknown
  /// Host is online.
  case online
  /// Host is offline.
  case offline
}

/// Content search query state and latest results.
@Observable
public final class ContentSearchModel {
  private let source: any WorkspaceDataSource
  private var generation = 0

  /// Query currently being edited.
  public var query = ContentSearchQuery()
  /// Whether include and exclude filter fields are visible.
  public var showsFilters = false
  /// Latest search load state.
  public private(set) var state: LoadState<ContentSearchResult> = .idle
  /// Query that produced `state`.
  public private(set) var searchedQuery: ContentSearchQuery?
  /// Selected match identifier.
  public var selection: String?

  /// Creates a content search model backed by `source`.
  public init(source: any WorkspaceDataSource) { self.source = source }

  /// Runs the current query, keeping only the latest in-flight result.
  public func search() async {
    guard query.isSubmittable else { return }
    generation += 1
    let current = generation
    let submitted = query
    state = .loading
    searchedQuery = submitted
    let result: LoadState<ContentSearchResult>
    do { result = .loaded(try await source.searchContent(submitted)) } catch {
      result = .failed(error)
    }
    guard current == generation else { return }
    state = result
    selection = result.value?.files.first?.matches.first?.id
  }

  /// Restores `result` as the loaded search output.
  public func restore(_ result: ContentSearchResult) {
    generation += 1
    state = .loaded(result)
    searchedQuery = query
    selection = result.files.first?.matches.first?.id
  }

  /// Flattened matches in display order.
  public var matches: [ContentMatch] { state.value?.files.flatMap(\.matches) ?? [] }

  /// Moves selection by `offset`, clamped to valid bounds.
  public func moveSelection(by offset: Int) {
    selection = stepSelection(selection, in: matches.map(\.id), by: offset)
  }
}

private func stepSelection(_ current: String?, in items: [String], by offset: Int) -> String? {
  guard !items.isEmpty else { return current }
  guard let current, let index = items.firstIndex(of: current) else { return items.first }
  return items[min(max(index + offset, 0), items.count - 1)]
}

/// Changed-files listing and revision comparison model.
@Observable
public final class ChangesModel {
  private let source: any WorkspaceDataSource
  private var generation = 0
  private var discovered = false
  var onListingChanged: (() async -> Void)?

  /// Current changes load state.
  public private(set) var state: LoadState<ChangesList> = .idle
  /// Selected changed file path.
  public var selection: String?
  /// Host comparison capabilities.
  public private(set) var features = WorkspaceComparisonFeatures()
  /// Active comparison choice.
  public private(set) var choice = WorkspaceComparisonChoice.automatic
  /// Active revision comparison snapshot, if any.
  public private(set) var snapshot: WorkspaceComparisonResult?
  /// Explanation when Automatic falls back to working-copy changes.
  public private(set) var fallback: String?

  /// Creates a changes model backed by `source`.
  public init(source: any WorkspaceDataSource) { self.source = source }

  func choose(_ choice: WorkspaceComparisonChoice) async {
    guard self.choice != choice else { return }
    self.choice = choice
    if let key = source.comparisonPreferenceKey, let bytes = try? JSONEncoder().encode(choice) {
      UserDefaults.standard.set(bytes, forKey: key)
    }
    snapshot = nil
    selection = nil
    state = .loading
    await reload()
  }

  func suggestions(commits: Bool) async throws(WorkspaceFailure) -> [WorkspaceRevision] {
    try await source.revisionSuggestions(commits: commits)
  }

  func fileDiff(_ path: String) async throws(WorkspaceFailure) -> FileDiff {
    if case .idle = state, source.comparisonPreferenceKey != nil { await load(notify: false) }
    if let snapshot { return try await snapshot.readDiff(path) }
    if case .failed(let error) = state { throw error }
    if choice != .automatic && choice != .workingCopy {
      throw WorkspaceFailure(.unavailable, message: "Wait for the selected comparison to load.")
    }
    return try await source.diff(path)
  }

  /// Reloads the active comparison listing.
  public func reload() async { await load(notify: true) }

  private func discover(_ current: Int) async throws(WorkspaceFailure) {
    guard !discovered else { return }
    let capabilities = try await source.comparisonCapabilities()
    guard generation == current else { return }
    features = capabilities
    discovered = true
    if let key = source.comparisonPreferenceKey,
      let bytes = UserDefaults.standard.data(forKey: key),
      let previous = try? JSONDecoder().decode(WorkspaceComparisonChoice.self, from: bytes)
    {
      choice = previous
    }
  }

  private func readComparison(_ choice: WorkspaceComparisonChoice) async throws(WorkspaceFailure)
    -> (WorkspaceComparisonResult?, String?)
  {
    guard choice != .workingCopy, features.branchPoint || choice != .automatic else {
      return (nil, nil)
    }
    do throws(WorkspaceFailure) {
      guard features.branchPoint && (choice.base == nil || features.revisions) else {
        throw WorkspaceFailure(
          .unavailable, message: "This host does not offer the selected comparison.")
      }
      return (try await source.comparison(choice), nil)
    } catch {
      guard choice == .automatic, error.kind != .forbidden, error.kind != .notConnected else {
        throw error
      }
      return (nil, error.message)
    }
  }

  private func load(notify: Bool) async {
    generation += 1
    let current = generation
    if state.value == nil { state = .loading }
    do throws(WorkspaceFailure) {
      try await discover(current)
      guard current == generation else { return }
      let (listed, note) = try await readComparison(choice)
      let files: ChangesList
      if let listed { files = listed.files } else { files = try await source.changes() }
      guard generation == current else { return }
      snapshot = listed
      fallback = note
      state = .loaded(files)
      if let selection, !files.files.contains(where: { $0.path == selection }) {
        self.selection = nil
      }
    } catch {
      guard generation == current else { return }
      state = .failed(error)
      snapshot = nil
      fallback = nil
    }
    if notify { await onListingChanged?() }
  }

  /// Moves selection by `offset`, clamped to valid bounds.
  public func moveSelection(by offset: Int) {
    selection = stepSelection(selection, in: (state.value?.files ?? []).map(\.path), by: offset)
  }
}

/// Document shown in the workspace document area.
nonisolated public enum WorkspaceDocument: Hashable, Sendable {
  /// File document, optionally targeting a 1-based line.
  case file(path: String, line: UInt64?)
  /// Diff document for a changed path.
  case diff(path: String)

  /// Document path.
  public var path: String {
    switch self {
    case .file(let path, _), .diff(let path): path
    }
  }

  /// Stable tab identifier per file or diff.
  public var tabID: String {
    switch self {
    case .file(let path, _): "file:\(path)"
    case .diff(let path): "diff:\(path)"
    }
  }
}

/// Sidebar inspector tabs in the workspace browser.
nonisolated public enum WorkspaceTab: String, Hashable, Sendable, CaseIterable, Identifiable {
  /// File tree tab.
  case files
  /// Content search tab.
  case search
  /// Changed files tab.
  case changes

  /// Raw identifier.
  public var id: String { rawValue }
  /// Tab display title.
  public var title: String { rawValue.capitalized }

  /// Tab SF Symbol name.
  public var symbol: String {
    switch self {
    case .files: "folder"
    case .search: "magnifyingglass"
    case .changes: "plusminus"
    }
  }
}

struct WorkspaceFileVisits {
  var entries: [WorkspaceDocument]
  var index: Int
  var canGoBack: Bool { index > 0 }
  var canGoForward: Bool { index + 1 < entries.count }
}

struct WorkspaceFileVisit {
  let leaving: WorkspaceDocument
  let target: WorkspaceDocument
  let history: WorkspaceFileVisits
}

/// Workspace browser state coordinating tree, search, changes, open documents, editors, and comments.
@Observable
public final class WorkspaceBrowserModel {
  struct DocumentClose {
    let tabs: [WorkspaceDocument]
    let kept: WorkspaceDocument?
    let edited: [WorkspaceDocument]
  }

  /// Backing workspace data source.
  public let source: any WorkspaceDataSource
  /// File tree model.
  public let tree: FileTreeModel
  /// Content search model.
  public let search: ContentSearchModel
  /// Changed files model.
  public let changes: ChangesModel
  /// Selected sidebar inspector tab.
  public var tab: WorkspaceTab = .files
  /// Currently displayed document, or `nil`.
  public private(set) var document: WorkspaceDocument?
  /// Open document tabs in opening order.
  public private(set) var openDocuments: [WorkspaceDocument] = []
  /// Loaded file state for the active file document.
  public private(set) var file: LoadState<WorkspaceFile> = .idle
  /// Linked review comment identifier for the active file.
  public private(set) var linkedCommentID: String?
  /// Loaded diff state for the active diff document.
  public private(set) var diff: LoadState<FileDiff> = .idle
  /// Open text editors keyed by path.
  public internal(set) var editors: [String: FileEditor] = [:]
  /// Loaded review comments keyed by path.
  public internal(set) var comments: [String: LoadState<[FileCommentLine]>] = [:]
  /// Tab waiting on an unsaved-changes confirmation before closing.
  public var pendingClose: WorkspaceDocument? {
    get { closeRequest?.edited.first }
    set { closeRequest = newValue.map { DocumentClose(tabs: [$0], kept: nil, edited: [$0]) } }
  }
  var closeRequest: DocumentClose?
  var fileVisits: [String: WorkspaceFileVisits] = [:]
  var pendingFileVisit: WorkspaceFileVisit?
  private(set) var generation = 0

  /// Creates a workspace browser model over `source`.
  public init(source: any WorkspaceDataSource) {
    self.source = source
    tree = FileTreeModel(source: source)
    search = ContentSearchModel(source: source)
    changes = ChangesModel(source: source)
    changes.onListingChanged = { [weak self] in
      if let self, case .diff = document, let document { await open(document) }
    }
    tree.onOpen = { [weak self] entry in
      Task { await self?.open(.file(path: entry.path, line: nil)) }
    }
    UnsavedFileEdits.register(self)
  }

  /// Opens `document` in its tab and loads its content.
  public func open(_ document: WorkspaceDocument, commentID: String? = nil) async {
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
    if case .diff(changes.selection ?? "") = document {} else { changes.selection = nil }
    switch document {
    case .file(let path, _):
      diff = .idle
      file = .loading
      let result: LoadState<WorkspaceFile>
      do { result = .loaded(try await source.readFile(path)) } catch { result = .failed(error) }
      guard current == generation else { return }
      if let loaded = result.value { prepareEditor(for: loaded) }
      file = result
      if let loaded = result.value {
        await loadComments(for: loaded)
        if generation == current, let linkedCommentID,
          let line = comments[path]?.value?.first(where: { $0.id == linkedCommentID })?.line
        {
          reveal(line: line)
        }
      }
    case .diff(let path):
      file = .idle
      diff = .loading
      let result: LoadState<FileDiff>
      do { result = .loaded(try await changes.fileDiff(path)) } catch { result = .failed(error) }
      if current == generation { diff = result }
    }
  }

  /// Updates the active file tab to highlight `line` without reloading.
  public func reveal(line: UInt64) {
    guard case .file(let path, let shown) = document, shown != line else { return }
    let revealed = WorkspaceDocument.file(path: path, line: line)
    replaceTab(revealed, with: revealed)
    document = revealed
  }

  /// Closes the active document tab and hides the document view.
  public func close() {
    if let document {
      openDocuments.removeAll { $0.tabID == document.tabID }
      fileVisits[document.tabID] = nil
    }
    tree.activePath = openDocuments.last?.path
    hideDocument()
  }

  /// Closes `document`'s tab, prompting if it has unsaved edits.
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

  /// Closes all open tabs except the optional tab matching `id`.
  public func closeDocuments(except id: String?) async {
    let kept = openDocuments.first { $0.tabID == id }
    guard id == nil || kept != nil, closeRequest == nil else { return }
    let tabs = openDocuments.filter { $0.tabID != id }
    if !tabs.isEmpty { await requestDocumentClose(tabs, keeping: kept) }
  }

  func requestDocumentClose(_ tabs: [WorkspaceDocument], keeping kept: WorkspaceDocument?) async {
    let edited = tabs.filter {
      if case .file(let path, _) = $0 { editors[path]?.isDirty == true } else { false }
    }
    if let first = edited.first {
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

  /// Hides the active document while keeping open tabs intact.
  public func hideDocument() {
    generation += 1
    document = nil
    file = .idle
    diff = .idle
    changes.selection = nil
  }

  /// Reloads changes, file tree, and open document after workspace invalidation.
  public func changedFilesInvalidated() async {
    await changes.reload()
    await tree.refresh()
    if let document { await open(document) }
  }

  /// Returns editable `TextPreview` if `file` is complete with uniform line endings.
  public static func editableText(of file: WorkspaceFile) -> TextPreview? {
    guard case .text(let text) = file.preview, !text.clipped, !text.serverTruncated,
      text.lineEnding != .mixed
    else { return nil }
    return text
  }

  func prepareEditor(for file: WorkspaceFile) {
    guard let text = Self.editableText(of: file) else { return }
    if let editor = editors[file.path] {
      editor.serverChanged(text.text)
      return
    }
    let (source, path) = (source, file.path)
    editors[path] = FileEditor(path: path, text: text.text, lineEnding: text.lineEnding) {
      content, base throws(WorkspaceFailure) in
      try await source.save(path, text: content, base: base)
    }
  }

  func loadComments(for file: WorkspaceFile) async {
    let text: String
    switch file.preview {
    case .text(let preview): text = preview.text
    case .pdf: text = ""
    default: return
    }
    if comments[file.path]?.value == nil { comments[file.path] = .loading }
    let visit = generation
    let result: LoadState<[FileCommentLine]>
    do { result = .loaded(try await source.comments(on: file.path, text: text)) } catch {
      result = .failed(error)
    }
    if visit == generation { comments[file.path] = result }
  }

  /// Adds a review comment on `span` and reloads the file's comments.
  public func addComment(_ body: String, on span: FileTextSpan) async throws(WorkspaceFailure) {
    try await source.addComment(body, on: span)
    await reloadComments(on: span.path)
  }

  // swiftlint:disable discouraged_optional_boolean
  /// Updates or toggles open state for a comment on `path` and reloads comments.
  public func updateComment(_ id: String, on path: String, body: String? = nil, open: Bool? = nil)
    async throws(WorkspaceFailure)
  {
    try await source.updateComment(id, body: body, open: open)
    await reloadComments(on: path)
  }
  // swiftlint:enable discouraged_optional_boolean

  /// Deletes a comment on `path` and reloads comments.
  public func deleteComment(_ id: String, on path: String) async throws(WorkspaceFailure) {
    try await source.deleteComment(id)
    await reloadComments(on: path)
  }

  /// Sends open comments on `path` to the agent and reloads comments.
  public func sendOpenComments(on path: String) async throws(WorkspaceFailure) {
    let ids = (comments[path]?.value ?? []).filter(\.isOpen).map(\.id)
    guard !ids.isEmpty else { return }
    do {
      try await source.sendCommentsToAgent(ids)
    } catch {
      await reloadComments(on: path)
      throw error
    }
    await reloadComments(on: path)
  }

  /// Resolves `pendingClose` by saving or discarding edits.
  public func finishPendingClose(saving save: Bool) async {
    if let closeRequest { await finishClose(closeRequest, saving: save) }
  }

  /// Resolves closing `document` by saving or discarding edits.
  public func finishClose(of document: WorkspaceDocument, saving save: Bool) async {
    await finishClose(DocumentClose(tabs: [document], kept: nil, edited: [document]), saving: save)
  }

  func finishClose(_ request: DocumentClose, saving save: Bool) async {
    closeRequest = nil
    for document in request.edited {
      guard case .file(let path, _) = document, let editor = editors[path] else { continue }
      if save {
        await editor.save()
        guard !editor.isDirty else { return }
      } else {
        editor.revert()
      }
    }
    for document in request.edited where editors[document.path]?.isDirty == false {
      editors[document.path] = nil
    }
    await requestDocumentClose(request.tabs, keeping: request.kept)
  }

  /// Sorted paths with unsaved edits.
  public var unsavedPaths: [String] { editors.values.filter(\.isDirty).map(\.path).sorted() }

  /// Saves all non-conflicting dirty editors and returns remaining unsaved paths.
  @discardableResult
  public func saveAll() async -> [String] {
    for editor in editors.values where editor.isDirty && editor.conflict == nil {
      await editor.save()
    }
    return unsavedPaths
  }

  /// Discards all unsaved edits and conflict states.
  public func discardAll() {
    for editor in editors.values where editor.isDirty || editor.conflict != nil { editor.revert() }
  }

  var currentFileVisits: WorkspaceFileVisits? {
    document.map { fileVisits[$0.tabID] ?? WorkspaceFileVisits(entries: [$0], index: 0) }
  }

  func chooseFile(_ path: String) async {
    guard let document, path != document.path, var trail = currentFileVisits else { return }
    let target = WorkspaceDocument.file(path: path, line: nil)
    trail.entries[trail.index] = document
    trail.entries.removeSubrange((trail.index + 1)..<trail.entries.count)
    trail.entries.append(target)
    if trail.entries.count > 50 { trail.entries.removeFirst() }
    trail.index = trail.entries.count - 1
    await requestVisit(WorkspaceFileVisit(leaving: document, target: target, history: trail))
  }

  func moveFileHistory(forward: Bool) async {
    guard let document, var trail = currentFileVisits,
      forward ? trail.canGoForward : trail.canGoBack
    else { return }
    trail.entries[trail.index] = document
    trail.index += forward ? 1 : -1
    await requestVisit(
      WorkspaceFileVisit(leaving: document, target: trail.entries[trail.index], history: trail))
  }

  func finishVisit(_ visit: WorkspaceFileVisit, save: Bool) async {
    pendingFileVisit = nil
    guard document?.tabID == visit.leaving.tabID else { return }
    if let editor = editors[visit.leaving.path], editor.isDirty {
      if save {
        await editor.save()
        guard !editor.isDirty else { return }
      } else {
        editor.revert()
      }
    }
    await applyVisit(visit)
  }

  private func replaceTab(_ previous: WorkspaceDocument, with next: WorkspaceDocument) {
    if let index = openDocuments.firstIndex(where: { $0.tabID == previous.tabID }) {
      openDocuments[index] = next
    }
  }

  private func reloadComments(on path: String) async {
    if let file = file.value, file.path == path { await loadComments(for: file) }
  }

  private func requestVisit(_ visit: WorkspaceFileVisit) async {
    if openDocuments.contains(where: { $0.tabID == visit.target.tabID }) {
      await open(visit.target)
    } else if editors[visit.leaving.path]?.isDirty == true {
      pendingFileVisit = visit
    } else {
      await applyVisit(visit)
    }
  }

  private func applyVisit(_ visit: WorkspaceFileVisit) async {
    guard document?.tabID == visit.leaving.tabID else { return }
    if !openDocuments.contains(where: { $0.tabID == visit.target.tabID }) {
      replaceTab(visit.leaving, with: visit.target)
      fileVisits[visit.leaving.tabID] = nil
      fileVisits[visit.target.tabID] = visit.history
    }
    await open(visit.target)
  }
}
