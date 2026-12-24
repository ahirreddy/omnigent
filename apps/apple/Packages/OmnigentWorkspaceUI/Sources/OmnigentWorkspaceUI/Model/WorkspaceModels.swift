import Foundation
public import Observation
public import OmnigentCoreFFI

/// The workspace host's last availability report, when the server provided one.
public nonisolated enum SessionHostAvailability: Equatable, Sendable {
  /// The session has no report for this host.
  case unknown
  /// The host reported that it is online.
  case online
  /// The host reported that it is offline.
  case offline
}

// MARK: - Content Search & Changes Models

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

/// The changed-files list.
@Observable
public final class ChangesModel {
  private let source: any WorkspaceDataSource
  private var generation = 0

  /// The list.
  public private(set) var state: LoadState<ChangesList> = .idle
  /// The selected path.
  public var selection: String?

  /// A list over `source`.
  /// - Parameter source: Where changes come from.
  public init(source: any WorkspaceDataSource) {
    self.source = source
  }

  /// The host's available revision choices.
  public private(set) var features = WorkspaceComparisonFeatures()
  /// The displayed comparison choice.
  public private(set) var choice = WorkspaceComparisonChoice.automatic
  /// The active commit snapshot, or the ordinary changes listing.
  public private(set) var snapshot: WorkspaceComparisonResult?
  /// The reason Automatic is using the session's ordinary changes.
  public private(set) var fallback: String?
  private var discovered = false
  var onListingChanged: (() async -> Void)?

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

  /// Ordinary changes or the precise active snapshot; unavailable comparisons stay unavailable.
  func fileDiff(_ path: String) async throws(WorkspaceFailure) -> FileDiff {
    if case .idle = state, source.comparisonPreferenceKey != nil { await load(notify: false) }
    if let snapshot { return try await snapshot.readDiff(path) }
    if case .failed(let error) = state { throw error }
    if choice != .automatic && choice != .workingCopy {
      throw WorkspaceFailure(.unavailable, message: "Wait for the selected comparison to load.")
    }
    return try await source.diff(path)
  }

  /// Re-reads the active comparison and ignores late answers from the previous choice.
  public func reload() async { await load(notify: true) }

  private func discover(_ current: Int) async throws(WorkspaceFailure) {
    if !discovered {
      let features = try await source.comparisonCapabilities()
      guard generation == current else { return }
      self.features = features
      discovered = true
      if let key = source.comparisonPreferenceKey,
        let bytes = UserDefaults.standard.data(forKey: key),
        let previous = try? JSONDecoder().decode(WorkspaceComparisonChoice.self, from: bytes)
      {
        choice = previous
      }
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

  /// Moves the selection `offset` files, clamped to the ends.
  /// - Parameter offset: Positive moves down.
  public func moveSelection(by offset: Int) {
    let files = state.value?.files ?? []
    guard !files.isEmpty else { return }
    guard let selection, let index = files.firstIndex(where: { $0.path == selection }) else {
      self.selection = files.first?.path
      return
    }
    self.selection = files[min(max(index + offset, 0), files.count - 1)].path
  }
}

// MARK: - Workspace Browser Model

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

/// Navigation within a file tab, including the line it opened at.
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

  private func replaceTab(_ previous: WorkspaceDocument, with next: WorkspaceDocument) {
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

// MARK: - Review, Editing & Unsaved Close

extension WorkspaceBrowserModel {
  /// Whether a file's text can be edited here: complete text with one kind of line break.
  /// - Parameter file: The file.
  /// - Returns: The text preview to edit, or `nil`.
  public static func editableText(of file: WorkspaceFile) -> TextPreview? {
    guard case .text(let text) = file.preview, !text.clipped, !text.serverTruncated,
      text.lineEnding != .mixed
    else { return nil }
    return text
  }

  /// Keeps an editor for every opened text file; a file read again updates its editor.
  func prepareEditor(for file: WorkspaceFile) {
    guard let text = Self.editableText(of: file) else { return }
    if let editor = editors[file.path] {
      editor.serverChanged(text.text)
      return
    }
    let source = source
    let path = file.path
    editors[file.path] = FileEditor(
      path: path, text: text.text, lineEnding: text.lineEnding
    ) { content, base throws(WorkspaceFailure) in
      try await source.save(path, text: content, base: base)
    }
  }

  /// Reads the open review comments on `file`: a text file's, or a PDF's on its selected text.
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
    do {
      result = .loaded(try await source.comments(on: file.path, text: text))
    } catch {
      result = .failed(error)
    }
    if visit == generation { comments[file.path] = result }
  }

  /// Leaves a review comment on `span` and reads the file's comments again.
  /// - Parameters:
  ///   - body: The comment.
  ///   - span: What it is about.
  /// - Throws: The failure to show.
  public func addComment(_ body: String, on span: FileTextSpan) async throws(WorkspaceFailure) {
    try await source.addComment(body, on: span)
    await reloadComments(on: span.path)
  }

  // swiftlint:disable discouraged_optional_boolean
  /// Edits, resolves or reopens a comment on `path`, then reads the file's comments again.
  /// - Parameters:
  ///   - id: The comment.
  ///   - path: Its file.
  ///   - body: The new text; `nil` keeps it.
  ///   - open: The new state; `nil` keeps it.
  /// - Throws: The failure to show.
  public func updateComment(_ id: String, on path: String, body: String? = nil, open: Bool? = nil)
    async throws(WorkspaceFailure)
  {
    try await source.updateComment(id, body: body, open: open)
    await reloadComments(on: path)
  }
  // swiftlint:enable discouraged_optional_boolean

  /// Deletes a comment on `path`, then reads the file's comments again.
  /// - Parameters:
  ///   - id: The comment.
  ///   - path: Its file.
  /// - Throws: The failure to show.
  public func deleteComment(_ id: String, on path: String) async throws(WorkspaceFailure) {
    try await source.deleteComment(id)
    await reloadComments(on: path)
  }

  /// Sends `path`'s open comments to the agent as one message ("Address All"), then reads them
  /// again. A failed send leaves them open, so the comments are read again then too.
  /// - Parameter path: The file.
  /// - Throws: The failure to show.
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

  private func reloadComments(on path: String) async {
    if let file = file.value, file.path == path { await loadComments(for: file) }
  }

  /// Finishes the close `pendingClose` waits on: saves first (the tab stays open when that
  /// fails or conflicts), or discards the edits.
  /// - Parameter save: Save the edits rather than discard them.
  public func finishPendingClose(saving save: Bool) async {
    guard let closeRequest else { return }
    await finishClose(closeRequest, saving: save)
  }

  /// Finishes closing `document` after the question was answered. The answer's button passes the
  /// document, since dismissing the question clears `pendingClose` before its task runs.
  /// - Parameters:
  ///   - document: The document the question was about.
  ///   - save: Whether to save its edits first.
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

  /// Paths with edits not yet saved.
  public var unsavedPaths: [String] {
    editors.values.filter(\.isDirty).map(\.path).sorted()
  }

  /// Saves every unsaved edit now, as when a window closes or the app quits or goes to the
  /// background. Edits held by a conflict stay unsaved.
  /// - Returns: The paths still unsaved: a save failed or waits on a conflict.
  @discardableResult
  public func saveAll() async -> [String] {
    for editor in editors.values where editor.isDirty && editor.conflict == nil {
      await editor.save()
    }
    return unsavedPaths
  }

  /// Discards every unsaved edit, keeping the last saved text.
  public func discardAll() {
    for editor in editors.values where editor.isDirty || editor.conflict != nil { editor.revert() }
  }
}

// MARK: - File Tab Visit History

extension WorkspaceBrowserModel {
  var currentFileVisits: WorkspaceFileVisits? {
    guard let document else { return nil }
    return fileVisits[document.tabID] ?? WorkspaceFileVisits(entries: [document], index: 0)
  }

  /// Opens a sibling in the same tab. Explicit file links elsewhere still open their own tabs.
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

  private func requestVisit(_ visit: WorkspaceFileVisit) async {
    if openDocuments.contains(where: { $0.tabID == visit.target.tabID }) {
      await open(visit.target)
    } else if editors[visit.leaving.path]?.isDirty == true {
      pendingFileVisit = visit
    } else {
      await applyVisit(visit)
    }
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
