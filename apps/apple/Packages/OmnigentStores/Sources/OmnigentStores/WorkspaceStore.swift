import CoreGraphics
public import Foundation
public import Observation
public import OmnigentCoreFFI
public import OmnigentWorkspaceUI

/// One session environment's files for the workspace views, backed by the core: directory
/// pages in tree order, file previews, path and content search, the changed files and diffs.
/// The core validates paths, decodes, orders and diffs; this store only maps the records.
@Observable
public final class WorkspaceStore: WorkspaceDataSource {
  /// The session.
  public let sessionID: String
  /// The environment, for example `default`.
  public let environmentID: String
  /// The environment, once ``loadEnvironment()`` read it.
  public internal(set) var environment: OmnigentCoreFFI.WorkspaceEnvironment?
  /// A successful detail without a root or a 404 confirms there is no workspace.
  public internal(set) var environmentIsAbsent = false
  @ObservationIgnored private var environmentRead: Task<Void, Never>?
  @ObservationIgnored private var checkedConnection: Int?
  /// Bumped when the server invalidated the changed files: views showing them should reload.
  public private(set) var changesRevision = 0
  /// The changed files the core re-read on the last invalidation.
  public private(set) var lastChangedFiles: ChangedFilesUpdate?
  /// The last failure outside a data-source call (environment read, absolute location).
  public internal(set) var lastError: CoreError?
  /// The signed-in user, who may edit and delete their own comments.
  @ObservationIgnored public var viewerID: () -> String? = { nil }

  /// The server used to scope comparison preferences.
  var comparisonServer: String?
  @ObservationIgnored var ownerMayBrowse: () -> Bool = { false }
  @ObservationIgnored var sessionFolder: () -> String? = { nil }

  /// Whether the viewer can request locations outside the working folder.
  public var canBrowseHost: Bool { ownerMayBrowse() }

  /// The session's working folder while its environment metadata loads.
  public var workingFolder: String? { environment?.root ?? sessionFolder() }

  /// Resolves a missing working folder when the Files panel opens.
  public func prepareFolderNavigation() async {
    if workingFolder?.hasPrefix("/") != true { await loadEnvironment() }
  }

  private func browse(_ path: String) throws -> WorkspaceBrowseLocation {
    try core.workspaceBrowseLocation(
      sessionId: sessionID, environmentId: environmentID, path: path, allowHost: canBrowseHost)
  }

  let core: ClientCore

  init(sessionID: String, environmentID: String, core: ClientCore) {
    self.sessionID = sessionID
    self.environmentID = environmentID
    self.core = core
  }

  func changedFilesInvalidated(environmentID: String, update: ChangedFilesUpdate) {
    guard environmentID == self.environmentID else { return }
    lastChangedFiles = update
    changesRevision += 1
  }

  // MARK: WorkspaceDataSource

  /// One page of the directory `path`, in tree order.
  /// - Parameters:
  ///   - path: The directory, `""` for the root.
  ///   - cursor: The previous page's `nextCursor`.
  /// - Returns: The page.
  /// - Throws: The failure to show.
  public func listDirectory(_ path: String, after cursor: String?) async throws(WorkspaceFailure)
    -> OmnigentWorkspaceUI.DirectoryPage
  {
    try await call {
      try await browse(path).list(after: cursor, limit: nil)
    }
  }

  /// The file `path` and its preview.
  /// - Parameter path: The file.
  /// - Returns: The file.
  /// - Throws: The failure to show.
  public func readFile(_ path: String) async throws(WorkspaceFailure)
    -> OmnigentWorkspaceUI.WorkspaceFile
  {
    let file = try await call {
      try await browse(path).file()
    }
    return await WorkspaceMapping.file(file)
  }

  /// Where text selected in an HTML file's preview is in its source, as the core matches it.
  /// - Parameters:
  ///   - selected: The rendered text.
  ///   - occurrence: Which copy of it was selected.
  ///   - html: The file's source.
  /// - Returns: The character range, or `nil` when the source doesn't have it.
  public func htmlSourceRange(of selected: String, occurrence: Int, in html: String)
    -> Range<UInt64>?
  {
    OmnigentCoreFFI.htmlSourceRange(
      source: html, selected: selected, occurrence: UInt64(clamping: max(0, occurrence))
    ).map { $0.startIndex..<max($0.startIndex, $0.endIndex) }
  }

  /// The file `path`'s bytes as the server returned them, binary files included.
  /// - Parameter path: The file.
  /// - Returns: The content.
  /// - Throws: The failure to show.
  public func fileContents(_ path: String) async throws(WorkspaceFailure)
    -> OmnigentWorkspaceUI.WorkspaceFileContents
  {
    let file = try await call {
      try await browse(path).bytes()
    }
    return OmnigentWorkspaceUI.WorkspaceFileContents(
      path: file.path, data: file.bytes, truncated: file.truncated)
  }

  /// The whole file `path`, downloaded without the read cap.
  /// - Parameter path: The file.
  /// - Returns: Its bytes.
  /// - Throws: The failure to show.
  public func download(_ path: String) async throws(WorkspaceFailure)
    -> OmnigentWorkspaceUI.WorkspaceFileContents
  {
    let file = try await call {
      try await browse(path).download(offset: nil, length: nil)
    }
    return OmnigentWorkspaceUI.WorkspaceFileContents(path: file.path, data: file.bytes)
  }

  /// `length` bytes of the video `path` from `offset`, with the type the player accepts it as.
  /// - Parameters:
  ///   - path: The video.
  ///   - offset: The first byte.
  ///   - length: How many bytes.
  /// - Returns: The bytes and what the server said about the file.
  /// - Throws: The failure to show.
  public func readVideo(_ path: String, offset: UInt64, length: UInt64)
    async throws(WorkspaceFailure) -> WorkspaceVideoChunk
  {
    let part = try await call {
      try await browse(path).download(offset: offset, length: length)
    }
    return WorkspaceVideoChunk(
      data: part.bytes, offset: part.offset, totalLength: part.totalLength,
      videoType: workspaceVideoType(contentType: part.contentType, path: path))
  }

  /// The chapters of the recording `path`, from its `.chapters.vtt` file; none without one.
  /// - Parameter path: The recording.
  /// - Returns: The chapters file and its chapters, by start.
  public func videoChapters(_ path: String) async -> VideoChapters {
    let chaptersPath = videoChaptersPath(path: path)
    let file: OmnigentCoreFFI.WorkspaceFile
    do {
      file = try await browse(chaptersPath).file()
    } catch {
      // Most recordings have no chapters file; the web shows none whatever the read's error.
      return .none
    }
    guard case .text(let text) = file.preview, !text.clipped, !text.serverTruncated else {
      return .none
    }
    let chapters = parseVideoChapters(text: text.text).map {
      OmnigentWorkspaceUI.VideoChapter(time: $0.time, end: $0.end, title: $0.title)
    }
    return VideoChapters(file: chapters.isEmpty ? nil : chaptersPath, chapters: chapters)
  }

  /// Files whose name or path contains `query`, anywhere in the environment.
  /// - Parameters:
  ///   - query: The text to find.
  ///   - folder: The folder to search, relative to the working folder.
  ///   - include: Comma-separated globs a match must match.
  ///   - exclude: Comma-separated globs a match must not match.
  /// - Returns: The matches.
  /// - Throws: The failure to show.
  public func searchPaths(_ query: String, under folder: String, include: String, exclude: String)
    async throws(WorkspaceFailure) -> OmnigentWorkspaceUI.PathSearchResult
  {
    let result = try await call {
      try await browse(folder).search(
        query: query, include: splitWorkspaceGlobs(raw: include),
        exclude: splitWorkspaceGlobs(raw: exclude), limit: nil)
    }
    return OmnigentWorkspaceUI.PathSearchResult(
      entries: result.entries,
      truncated: result.truncated || result.hasMore)
  }

  /// Lines whose text matches `query`, grouped by file.
  /// - Parameter query: The search.
  /// - Returns: The matches.
  /// - Throws: The failure to show.
  public func searchContent(_ query: OmnigentWorkspaceUI.ContentSearchQuery)
    async throws(WorkspaceFailure) -> OmnigentWorkspaceUI.ContentSearchResult
  {
    try await call {
      try await core.searchWorkspaceContent(
        sessionId: sessionID, environmentId: environmentID, query: query)
    }
  }

  /// The session's changed files, sorted by path, with totals.
  /// - Returns: The list.
  /// - Throws: The failure to show.
  public func changes() async throws(WorkspaceFailure) -> OmnigentWorkspaceUI.ChangesList {
    try await call {
      try await core.workspaceChanges(sessionId: sessionID, environmentId: environmentID)
    }
  }

  /// The diff of the changed file `path`.
  /// - Parameter path: The file.
  /// - Returns: The diff.
  /// - Throws: The failure to show.
  public func diff(_ path: String) async throws(WorkspaceFailure) -> OmnigentWorkspaceUI.FileDiff {
    try await call {
      try await core.workspaceFileDiff(
        sessionId: sessionID, environmentId: environmentID, path: path)
    }
  }

  /// Saves an edit of `path`; with `base` the core first checks nobody else changed the file.
  /// - Parameters:
  ///   - path: The file.
  ///   - text: The new text.
  ///   - base: The text the edit started from.
  /// - Returns: Whether it was saved.
  /// - Throws: The failure to show.
  public func save(_ path: String, text: String, base: String?) async throws(WorkspaceFailure)
    -> FileSaveResult
  {
    let result = try await call {
      try await browse(path).save(content: text, base: base)
    }
    switch result {
    case .saved: return .saved
    case .conflict(let latest): return .conflict(latest: latest)
    }
  }

  /// The review comments on `path`, open and sent, each with the line of `text` it starts on.
  /// The viewer may edit and delete their own comments and unattributed ones, as the server.
  /// - Parameters:
  ///   - path: The file.
  ///   - text: Its text.
  /// - Returns: The comments.
  /// - Throws: The failure to show.
  public func comments(on path: String, text: String) async throws(WorkspaceFailure)
    -> [OmnigentWorkspaceUI.FileCommentLine]
  {
    let comments = try await call { try await core.sessionComments(sessionId: sessionID) }
    let viewer = viewerID()
    return fileCommentLines(comments: comments, path: path, text: text).map { line in
      var comment = OmnigentWorkspaceUI.FileCommentLine(
        id: line.comment.id, line: line.line, body: line.comment.body,
        anchor: line.comment.anchor.map(anchorDisplayText), author: line.comment.author,
        createdAt: Date(timeIntervalSince1970: TimeInterval(line.comment.createdAt)),
        isOpen: line.comment.isOpen,
        canModify: line.comment.author == nil || line.comment.author == viewer)
      if let start = line.comment.startIndex, let end = line.comment.endIndex, start < end {
        comment.sourceRange = start..<end
      }
      comment.pdfMark = Self.pdfMark(line.comment.anchor)
      comment.htmlOccurrence = line.htmlOccurrence.map { Int(clamping: $0) }
      return comment
    }
  }

  // swiftlint:disable discouraged_optional_boolean
  /// Edits, resolves (`open` false) or reopens a comment.
  /// - Parameters:
  ///   - id: The comment.
  ///   - body: The new text; `nil` keeps it.
  ///   - open: The new state; `nil` keeps it.
  /// - Throws: The failure to show.
  public func updateComment(_ id: String, body: String?, open: Bool?)
    async throws(WorkspaceFailure)
  {
    _ = try await call {
      try await core.updateSessionComment(
        sessionId: sessionID, commentId: id, body: body, open: open)
    }
  }
  // swiftlint:enable discouraged_optional_boolean

  /// Deletes a comment.
  /// - Parameter id: The comment.
  /// - Throws: The failure to show.
  public func deleteComment(_ id: String) async throws(WorkspaceFailure) {
    try await call { try await core.deleteSessionComment(sessionId: sessionID, commentId: id) }
  }

  /// Sends comments to the agent as one message; the core reopens them when it fails.
  /// - Parameter ids: The comments.
  /// - Throws: The failure to show.
  public func sendCommentsToAgent(_ ids: [String]) async throws(WorkspaceFailure) {
    _ = try await call {
      try await core.sendCommentsToAgent(sessionId: sessionID, commentIds: ids)
    }
  }

  /// Leaves a review comment on `span`.
  /// - Parameters:
  ///   - body: The comment.
  ///   - span: The commented range.
  /// - Throws: The failure to show.
  public func addComment(_ body: String, on span: FileTextSpan) async throws(WorkspaceFailure) {
    // A PDF's selection is stored as the web stores it: its page, lines and text.
    let pdf = Self.pdfAnchor(span)
    _ = try await call {
      try await core.addSessionComment(
        sessionId: sessionID, path: span.path, body: body,
        startIndex: pdf?.startIndex ?? span.start, endIndex: pdf?.endIndex ?? span.end,
        anchor: pdf?.anchorContent ?? span.text)
    }
  }

  /// The absolute location of `path` under the environment's root, once
  /// ``loadEnvironment()`` read it; `nil` before. An invalid path is recorded in ``lastError``.
  /// - Parameter path: An environment-relative path.
  /// - Returns: The absolute path.
  public func absoluteLocation(of path: String) -> String? {
    if path.hasPrefix("/") {
      guard canBrowseHost else { return nil }
      do { return try browse(path).displayPath() } catch {
        lastError = coreError(error)
        return nil
      }
    }
    guard let root = environment?.root else { return nil }
    do {
      return try OmnigentCoreFFI.absoluteLocation(root: root, path: path)
    } catch {
      lastError = coreError(error)
      return nil
    }
  }

  // MARK: Mapping

  func call<Value>(_ body: () async throws -> Value) async throws(WorkspaceFailure)
    -> Value
  {
    do {
      return try await body()
    } catch {
      throw Self.failure(coreError(error))
    }
  }

  /// The workspace view's failure for a core error, keeping its kind and the core's text.
  /// - Parameter error: The error.
  /// - Returns: The failure to show.
  public static func failure(_ error: CoreError) -> WorkspaceFailure {
    guard case .Workspace(let kind, let message, _) = error else {
      return WorkspaceFailure(
        error.requiresSignIn ? .notConnected : .server, message: error.message)
    }
    return WorkspaceFailure(kind, message: message)
  }
}

extension WorkspaceStore {
  // MARK: - Comparisons

  /// Preferences belong to the server, account, session and environment.
  public var comparisonPreferenceKey: String? {
    guard let comparisonServer else { return nil }
    let parts = [
      comparisonServer, viewerID() ?? "", sessionID, environmentID, environment?.root ?? "",
    ]
    return "workspace.gitComparison." + parts.map { "\($0.utf8.count).\($0)" }.joined()
  }

  /// Methods granted to this viewer for the host workspace.
  public func comparisonCapabilities() async throws(WorkspaceFailure) -> WorkspaceComparisonFeatures
  {
    guard environmentID == "default" else { return .init() }
    let result = try await call {
      try await core.workspaceComparisonCapabilities(sessionId: sessionID)
    }
    return .init(
      branchPoint: result.branchPoint, revisions: result.revisions, refs: result.suggestions.refs,
      commits: result.suggestions.commits)
  }

  /// List and read the committed objects named in this specific snapshot.
  public func comparison(_ choice: WorkspaceComparisonChoice) async throws(WorkspaceFailure)
    -> WorkspaceComparisonResult
  {
    let listing = try await call {
      try await core.workspaceComparisonListing(
        sessionId: sessionID, base: choice.base, head: choice.head)
    }
    return WorkspaceComparisonResult(
      files: listing.changedFiles(),
      title: listing.comparisonTitle(), workingCopy: listing.workingCopyHead()
    ) { path throws(WorkspaceFailure) in
      try await self.call {
        try await self.core.workspaceComparisonDiff(
          sessionId: self.sessionID, listing: listing, path: path)
      }
    }
  }

  /// Suggestions requested when the revision picker opens.
  public func revisionSuggestions(commits: Bool) async throws(WorkspaceFailure)
    -> [WorkspaceRevision]
  {
    let values = try await call {
      try await core.workspaceRevisionSuggestions(sessionId: sessionID, commits: commits)
    }
    return values.map { WorkspaceRevision(revision: $0.revision, subject: $0.subject) }
  }

  // MARK: - Environment

  /// Reads the environment, including its absolute root (for Reveal and Copy Path).
  public func loadEnvironment() async {
    if let environmentRead {
      await environmentRead.value
      return
    }
    let read = Task { await readEnvironment() }
    environmentRead = read
    await read.value
  }

  /// Checks the workspace when a panel opens or its connection recovers.
  /// - Parameter reconnections: The connection’s recovery count.
  public func checkPanelEnvironment(reconnections: Int) async {
    guard checkedConnection != reconnections else { return }
    await loadEnvironment()
    if lastError == nil, !environmentIsAbsent { checkedConnection = reconnections }
  }

  private func readEnvironment() async {
    defer { environmentRead = nil }
    checkedConnection = nil
    do {
      environment = try await core.workspaceEnvironment(
        sessionId: sessionID, environmentId: environmentID)
      environmentIsAbsent = environment?.root == nil
      lastError = nil
    } catch {
      let failure = coreError(error)
      if case .Workspace(.unavailable, _, _) = failure {
        environment = nil
        environmentIsAbsent = true
      }
      lastError = failure
    }
  }
}

// MARK: - Mapping

/// Converts core file payloads that need off-main-actor parsing (Excel/Parquet spreadsheets and
/// data tables) into view-layer previews. Pure 1-to-1 records are shared directly via typealiases.
nonisolated public enum WorkspaceMapping {
  /// `file` for the views, off the main actor: a workbook or Parquet file is read here.
  @concurrent
  static func file(_ file: OmnigentCoreFFI.WorkspaceFile) async
    -> OmnigentWorkspaceUI.WorkspaceFile
  {
    OmnigentWorkspaceUI.WorkspaceFile(
      path: file.path, byteCount: file.byteCount, preview: preview(file.preview),
      dataTable: file.dataTable.map(dataTable))
  }

  static func preview(_ preview: OmnigentCoreFFI.FilePreview)
    -> OmnigentWorkspaceUI.FilePreview
  {
    switch preview {
    case .text(let text):
      return .text(text)
    case .image(let format, let data):
      return .image(format: format, data: data)
    case .pdf(let data, let truncated):
      return .pdf(data: data, truncated: truncated)
    case .model(let format, let data, let truncated):
      return .model(format: format, data: data, truncated: truncated)
    case .spreadsheet(let format, let data, let truncated):
      // The app reads the bytes; the core types and ranks each table's columns.
      let kind: OmnigentWorkspaceUI.SpreadsheetFormat = format == .xlsx ? .xlsx : .parquet
      return .spreadsheet(
        format: kind,
        preview: SpreadsheetReader.read(
          data, format: kind, truncated: truncated, decompressLZO: workspaceDecompressLzo
        ) {
          spreadsheetTable($0)
        })
    case .video:
      return .video
    case .binary(let reason, _):
      return .binary(reason: reason)
    }
  }

  static func dataTable(_ table: WorkspaceDataTable) -> DataTablePreview {
    let columns = table.columns.enumerated().map { index, column in
      let type: DataColumnType =
        switch column.columnType {
        case .number: .number
        case .date: .date
        case .text: .text
        }
      return DataTableColumn(id: index, name: column.name, type: type, ranks: column.ranks)
    }
    return DataTablePreview(
      columns: columns, rows: table.rows, totalRows: Int(clamping: table.totalRows),
      totalColumns: Int(clamping: table.totalColumns), encoding: table.encoding,
      textCut: table.textCut, truncated: table.truncated)
  }

  /// A workbook sheet's or Parquet file's table, typed and ranked by the core.
  static func spreadsheetTable(_ records: SpreadsheetRecords) -> DataTablePreview? {
    workspaceDataTableFromRecords(
      records: records.records, totalRows: UInt64(clamping: records.totalRows),
      totalColumns: UInt64(clamping: records.totalColumns), description: records.description,
      textCut: records.textCut
    ).map { table in
      var preview = dataTable(table)
      preview.format = table.description
      return preview
    }
  }

  /// Identity shim preserved for callers migrating off mapped `FileDiff` conversions.
  public static func fileDiff(_ diff: OmnigentCoreFFI.FileDiff) -> OmnigentWorkspaceUI.FileDiff {
    diff
  }
}

extension WorkspaceStore {
  // MARK: - PDF Comments

  // Comments on a PDF's selected text, stored as the web stores them: the page, its lines and
  // the text, in the comment's anchor.
  /// Where a comment's `anchor` is on a PDF's page; `nil` for a comment on file text.
  private static func pdfMark(_ anchor: String?) -> PdfMark? {
    anchor.flatMap(decodePdfAnchor).map { anchor in
      PdfMark(
        page: Int(anchor.page),
        rects: anchor.rects.map { CGRect(x: $0.x, y: $0.y, width: $0.w, height: $0.h) })
    }
  }

  /// What a comment on `span` stores when it is a PDF's selected text; `nil` for file text.
  private static func pdfAnchor(_ span: FileTextSpan) -> EncodedPdfAnchor? {
    span.pdfMark.map { mark in
      encodePdfAnchor(
        anchor: PdfCommentAnchor(
          page: UInt32(clamping: mark.page),
          rects: mark.rects.map {
            PdfCommentRect(x: $0.minX, y: $0.minY, w: $0.width, h: $0.height)
          },
          text: span.text))
    }
  }

  // MARK: - Previews

  // Read-only previews for transcripts and the workspace viewer.
  /// Reads a chat image through the scope the session's server enforces.
  public func readChatImage(_ path: String) async throws(WorkspaceFailure) -> Data {
    try await call {
      try await core.readChatImage(sessionId: sessionID, environmentId: environmentID, path: path)
    }
  }

  /// The table of a data file's unsaved text, as the core parses it.
  /// - Parameters:
  ///   - text: The edited text.
  ///   - path: The file.
  /// - Returns: The table, or `nil` without rows.
  public func dataTable(_ text: String, path: String) -> DataTablePreview? {
    workspaceDataTable(text: text, path: path).map(WorkspaceMapping.dataTable)
  }

  // MARK: - Repository Link

  /// Reads the push location for the session's primary workspace.
  public func repositoryLink(for path: String) async -> RepositoryFileLink? {
    guard environmentID == "default",
      let link = try? await core.workspaceFileLink(sessionId: sessionID, path: path)
    else { return nil }
    switch link {
    case .available(let url): return URL(string: url).map(RepositoryFileLink.available)
    case .unavailable(let reason): return .unavailable(reason)
    }
  }
}
