public import Foundation
public import OmnigentCoreFFI

/// The remote destination a file viewer can open for a pushed workspace.
nonisolated public enum RepositoryFileLink: Hashable, Sendable {
  /// The repository file on GitHub.
  case available(URL)
  /// The repository is known, but the file does not yet have a pushed location.
  case unavailable(String)
}

/// Where the workspace views read from. The app implements it over the Rust core
/// (`ClientCore::list_workspace_directory`, `read_workspace_file`, `search_workspace_paths`,
/// `search_workspace_content`, `workspace_changes` and `workspace_file_diff`, with the preview,
/// tree order, grouping and diff computed by the core) and maps `WorkspaceError` to
/// `WorkspaceFailure`. Tests use `SampleWorkspaceDataSource`.
///
/// Every method throws a `WorkspaceFailure` the views show as is; nothing is retried here.
public protocol WorkspaceDataSource: AnyObject {
  /// Whether the session owner may browse the host within the environment's reach.
  var canBrowseHost: Bool { get }
  /// Absolute working folder used to position the file tree.
  var workingFolder: String? { get }
  /// Loads any folder metadata not already supplied by the session.
  func prepareFolderNavigation() async

  /// One page of a directory, in tree order.
  /// - Parameters:
  ///   - path: The directory, `""` for the root.
  ///   - cursor: The previous page's `nextCursor`.
  /// - Returns: The page.
  /// - Throws: The failure to show.
  func listDirectory(_ path: String, after cursor: String?) async throws(WorkspaceFailure)
    -> DirectoryPage

  /// A file and its preview.
  /// - Parameter path: The file.
  /// - Returns: The file.
  /// - Throws: The failure to show.
  func readFile(_ path: String) async throws(WorkspaceFailure) -> WorkspaceFile

  /// Files whose name or path contains `query`, anywhere in the workspace.
  /// - Parameters:
  ///   - query: The text to find.
  ///   - folder: The folder to search, relative to the working folder.
  ///   - include: Comma-separated globs a match must match; empty for any.
  ///   - exclude: Comma-separated globs a match must not match.
  /// - Returns: The matches.
  /// - Throws: The failure to show.
  func searchPaths(_ query: String, under folder: String, include: String, exclude: String)
    async throws(WorkspaceFailure) -> PathSearchResult

  /// Lines whose text matches `query`.
  /// - Parameter query: The search.
  /// - Returns: The matches, grouped by file.
  /// - Throws: The failure to show.
  func searchContent(_ query: ContentSearchQuery) async throws(WorkspaceFailure)
    -> ContentSearchResult

  /// The revision choices granted by the session host.
  func comparisonCapabilities() async throws(WorkspaceFailure) -> WorkspaceComparisonFeatures
  /// The changed files and their exact comparison reader.
  func comparison(_ choice: WorkspaceComparisonChoice) async throws(WorkspaceFailure)
    -> WorkspaceComparisonResult
  /// Revisions available for selection on the host.
  func revisionSuggestions(commits: Bool) async throws(WorkspaceFailure) -> [WorkspaceRevision]
  /// A server-, account- and workspace-specific key for saved revision choices.
  var comparisonPreferenceKey: String? { get }

  /// The session's changed files.
  /// - Returns: The list.
  /// - Throws: The failure to show.
  func changes() async throws(WorkspaceFailure) -> ChangesList

  /// The diff of a changed file.
  /// - Parameter path: The file.
  /// - Returns: The diff.
  /// - Throws: The failure to show.
  func diff(_ path: String) async throws(WorkspaceFailure) -> FileDiff

  /// The file's location on GitHub, if its workspace has a recognized repository.
  func repositoryLink(for path: String) async -> RepositoryFileLink?

  /// The absolute location of `path` on the machine running the environment, when known
  /// (the core's `absolute_location` over the environment's reported root).
  /// - Parameter path: An environment-relative path.
  /// - Returns: The absolute path, or `nil` when the root is unknown.
  func absoluteLocation(of path: String) -> String?

  /// The file's whole content, for sharing it or previewing it in another app.
  /// - Parameter path: The file.
  /// - Returns: Its bytes.
  /// - Throws: The failure to show.
  func fileContents(_ path: String) async throws(WorkspaceFailure) -> WorkspaceFileContents

  /// The whole file with no size cap, as the web's Download reads it.
  /// - Parameter path: The file.
  /// - Returns: Its bytes.
  /// - Throws: The failure to show.
  func download(_ path: String) async throws(WorkspaceFailure) -> WorkspaceFileContents

  /// `length` bytes of a video from `offset`, for the player to stream it.
  /// - Parameters:
  ///   - path: The video.
  ///   - offset: The first byte.
  ///   - length: How many bytes, at least one.
  /// - Returns: The bytes and what the server said about the file.
  /// - Throws: The failure to show.
  func readVideo(_ path: String, offset: UInt64, length: UInt64) async throws(WorkspaceFailure)
    -> WorkspaceVideoChunk

  /// The chapters of a recording, from its `<path>.chapters.vtt` file; none when it has none.
  /// - Parameter path: The recording.
  /// - Returns: The chapters file and its chapters, by start.
  func videoChapters(_ path: String) async -> VideoChapters

  /// The table of a data file's edited text, as the core parses it.
  /// - Parameters:
  ///   - text: The unsaved text.
  ///   - path: The `.csv` or `.tsv` file.
  /// - Returns: The table, or `nil` when the text has no rows or the source cannot parse it.
  func dataTable(_ text: String, path: String) -> DataTablePreview?

  /// Saves an edit of a text file. With `base` (the text the edit started from) a change by
  /// someone else since is a conflict and nothing is written; without it the file is overwritten.
  /// - Parameters:
  ///   - path: The file.
  ///   - text: The whole new text.
  ///   - base: The text the edit started from.
  /// - Returns: Whether it was saved.
  /// - Throws: The failure to show.
  func save(_ path: String, text: String, base: String?) async throws(WorkspaceFailure)
    -> FileSaveResult

  /// The review comments on a file, open and sent, each with the line of `text` it starts on.
  /// - Parameters:
  ///   - path: The file.
  ///   - text: The file's text.
  /// - Returns: The comments, in file order.
  /// - Throws: The failure to show.
  func comments(on path: String, text: String) async throws(WorkspaceFailure)
    -> [FileCommentLine]

  /// Where text selected in an HTML file's rendered preview is in its source, as the core
  /// matches it: the `occurrence` (0-based, counting only rendered text), whitespace-tolerant.
  /// - Parameters:
  ///   - selected: The rendered text.
  ///   - occurrence: Which copy of it was selected.
  ///   - html: The file's source.
  /// - Returns: The character range, or `nil` when the source doesn't have it.
  func htmlSourceRange(of selected: String, occurrence: Int, in html: String) -> Range<UInt64>?

  /// Leaves a review comment on a span of a file.
  /// - Parameters:
  ///   - body: The comment.
  ///   - span: What it is about.
  /// - Throws: The failure to show.
  func addComment(_ body: String, on span: FileTextSpan) async throws(WorkspaceFailure)

  // `open` mirrors the core's `Option<bool>`: `nil` keeps the state.
  // swiftlint:disable discouraged_optional_boolean
  /// Changes a comment's text, or resolves (`open` false) or reopens it.
  /// - Parameters:
  ///   - id: The comment.
  ///   - body: The new text; `nil` keeps it.
  ///   - open: The new state; `nil` keeps it.
  /// - Throws: The failure to show.
  func updateComment(_ id: String, body: String?, open: Bool?) async throws(WorkspaceFailure)
  // swiftlint:enable discouraged_optional_boolean

  /// Deletes a comment.
  /// - Parameter id: The comment.
  /// - Throws: The failure to show.
  func deleteComment(_ id: String) async throws(WorkspaceFailure)

  /// Sends comments to the agent as one message and marks them sent (the web's "Address All").
  /// - Parameter ids: The comments.
  /// - Throws: The failure to show; the comments stay open.
  func sendCommentsToAgent(_ ids: [String]) async throws(WorkspaceFailure)
}

extension WorkspaceDataSource {
  /// Sample and workspace-only sources remain at the working folder.
  public var canBrowseHost: Bool { false }
  /// The absolute location of the working folder when the source reports it.
  public var workingFolder: String? { absoluteLocation(of: "") }
  /// Sample and workspace-only sources already know their working folder.
  public func prepareFolderNavigation() {}

  /// Local-only sources do not persist comparison choices.
  public var comparisonPreferenceKey: String? { nil }
  /// Local-only sources offer ordinary changed files.
  public func comparisonCapabilities() throws(WorkspaceFailure) -> WorkspaceComparisonFeatures {
    .init()
  }
  /// Local-only sources have no Git revision suggestions.
  public func revisionSuggestions(commits: Bool) throws(WorkspaceFailure)
    -> [WorkspaceRevision]
  { [] }
  /// A source without a comparison host cannot read revision pairs.
  public func comparison(_ choice: WorkspaceComparisonChoice) throws(WorkspaceFailure)
    -> WorkspaceComparisonResult
  {
    throw WorkspaceFailure(.unavailable, message: "This host does not offer revision comparisons.")
  }

  /// Data sources without a repository do not offer this action.
  public func repositoryLink(for path: String) -> RepositoryFileLink? { nil }

  /// Files whose name or path contains `query` throughout the workspace.
  /// - Parameters:
  ///   - query: The text to find.
  ///   - include: Comma-separated globs to include.
  ///   - exclude: Comma-separated globs to exclude.
  /// - Returns: The matches.
  /// - Throws: The failure to show.
  public func searchPaths(_ query: String, include: String = "", exclude: String = "")
    async throws(WorkspaceFailure) -> PathSearchResult
  {
    try await searchPaths(query, under: "", include: include, exclude: exclude)
  }

  /// The content from the viewer's preview: complete text or a complete image. A source that
  /// can read raw bytes (the core's) overrides this, so binary files share too.
  /// - Parameter path: The file.
  /// - Returns: Its bytes.
  /// - Throws: The failure to show, also when the preview is not the whole file.
  public func fileContents(_ path: String) async throws(WorkspaceFailure)
    -> WorkspaceFileContents
  {
    let file = try await readFile(path)
    switch file.preview {
    case .text(let text) where !text.clipped && !text.serverTruncated:
      return WorkspaceFileContents(path: file.path, data: Data(text.text.utf8))
    case .image(_, let data):
      return WorkspaceFileContents(path: file.path, data: data)
    case .text, .binary, .pdf, .model, .spreadsheet, .video:
      throw WorkspaceFailure(
        .unavailable, message: "\(WorkspacePaths.name(of: path)) cannot be exported from here.")
    }
  }

  /// The previewed content; a source that downloads raw bytes (the core's) overrides this.
  /// - Parameter path: The file.
  /// - Returns: Its bytes.
  /// - Throws: The failure to show.
  public func download(_ path: String) async throws(WorkspaceFailure) -> WorkspaceFileContents {
    try await fileContents(path)
  }

  // These defaults answer at once; the requirements are async for the core's reads.
  // swiftlint:disable async_without_await
  /// No streaming; a source that reads byte ranges (the core's) overrides this.
  /// - Parameters:
  ///   - path: The video.
  ///   - offset: The first byte.
  ///   - length: How many bytes.
  /// - Returns: Never.
  /// - Throws: Always, ``WorkspaceFailure/Kind/unavailable``.
  public func readVideo(_ path: String, offset: UInt64, length: UInt64)
    async throws(WorkspaceFailure) -> WorkspaceVideoChunk
  {
    throw WorkspaceFailure(
      .unavailable, message: "\(WorkspacePaths.name(of: path)) cannot be played from here.")
  }

  /// Not found; a source that matches HTML (the core's) overrides this. The comment then keeps
  /// its text without offsets, as the web's does when its match fails.
  /// - Parameters:
  ///   - selected: The rendered text.
  ///   - occurrence: Which copy.
  ///   - html: The source.
  /// - Returns: `nil`.
  public func htmlSourceRange(of selected: String, occurrence: Int, in html: String)
    -> Range<UInt64>?
  { nil }

  /// No chapters; a source that reads the chapters file (the core's) overrides this.
  /// - Parameter path: The recording.
  /// - Returns: None.
  public func videoChapters(_ path: String) async -> VideoChapters { .none }
  // swiftlint:enable async_without_await

  /// No parsing; a source with the core's parser overrides this, so edits show in the table.
  /// - Parameters:
  ///   - text: The unsaved text.
  ///   - path: The file.
  /// - Returns: `nil`.
  public func dataTable(_ text: String, path: String) -> DataTablePreview? { nil }
}

// MARK: - Comparison Types

/// Comparison actions advertised by this session's host.
nonisolated public struct WorkspaceComparisonFeatures: Hashable, Sendable {
  /// The host can compare with the branch point.
  public var branchPoint: Bool
  /// Explicit base/head revisions are available.
  public var revisions: Bool
  /// Branch and tag suggestions are available.
  public var refs: Bool
  /// Commit suggestions are available.
  public var commits: Bool

  /// The features discovered for this host.
  public init(
    branchPoint: Bool = false, revisions: Bool = false, refs: Bool = false, commits: Bool = false
  ) {
    self.branchPoint = branchPoint
    self.revisions = revisions
    self.refs = refs
    self.commits = commits
  }
}

/// A comparison chosen from the changed-files rail.
nonisolated public enum WorkspaceComparisonChoice: Hashable, Codable, Sendable {
  case automatic, workingCopy, branchPoint
  case revisions(base: String, head: String)

  /// The explicit base, or nil for a preset.
  public var base: String? {
    if case .revisions(let base, _) = self { return base }
    return nil
  }
  /// The explicit head, or an empty string for the working copy.
  public var head: String {
    if case .revisions(_, let head) = self { return head }
    return ""
  }
  var title: String {
    switch self {
    case .automatic: "Automatic"
    case .workingCopy: "Uncommitted Changes"
    case .branchPoint: "Branch Changes"
    case .revisions(let base, let head): "\(base) → \(head.isEmpty ? "Working Copy" : head)"
    }
  }
}

/// A branch, tag or commit from the repository.
nonisolated public struct WorkspaceRevision: Hashable, Sendable {
  /// The ref or commit identifier.
  public let revision: String
  /// The commit subject, empty for refs.
  public let subject: String
  /// A revision and its optional commit subject.
  public init(revision: String, subject: String) {
    self.revision = revision
    self.subject = subject
  }
}

/// A listing retains the reader for the exact revision pair it showed.
public struct WorkspaceComparisonResult {
  /// Files in this specific comparison.
  public let files: ChangesList
  /// The host’s resolved comparison title.
  public let title: String
  /// Whether the head is the working copy.
  public let workingCopy: Bool
  /// Reads a path from this listing at its recorded commits.
  public let readDiff: (String) async throws(WorkspaceFailure) -> FileDiff

  /// The summary and reader bound to this snapshot.
  public init(
    files: ChangesList, title: String, workingCopy: Bool,
    readDiff: @escaping (String) async throws(WorkspaceFailure) -> FileDiff
  ) {
    self.files = files
    self.title = title
    self.workingCopy = workingCopy
    self.readDiff = readDiff
  }
}

// MARK: - Media, Export & Actions

/// One chapter of a recording.
nonisolated public struct VideoChapter: Hashable, Sendable {
  /// Start, in seconds.
  public var time: Double
  /// End, in seconds.
  public var end: Double
  /// The title.
  public var title: String

  /// A chapter.
  /// - Parameters:
  ///   - time: Start, in seconds.
  ///   - end: End, in seconds.
  ///   - title: The title.
  public init(time: Double, end: Double, title: String) {
    self.time = time
    self.end = end
    self.title = title
  }
}

/// A recording's chapters and the file they came from.
nonisolated public struct VideoChapters: Hashable, Sendable {
  /// The chapters file, for downloading it; `nil` without chapters.
  public var file: String?
  /// The chapters, by start.
  public var chapters: [VideoChapter]

  /// Chapters.
  /// - Parameters:
  ///   - file: The chapters file.
  ///   - chapters: The chapters, by start.
  public init(file: String?, chapters: [VideoChapter]) {
    self.file = file
    self.chapters = chapters
  }

  /// None.
  public static let none = Self(file: nil, chapters: [])
}

/// Part of a video, read for the player.
nonisolated public struct WorkspaceVideoChunk: Hashable, Sendable {
  /// The bytes.
  public var data: Data
  /// Where `data` starts in the file; 0 when the server sent the whole file.
  public var offset: UInt64
  /// The file's size, when the server said.
  public var totalLength: UInt64?
  /// The video type the player plays it as (the core's `allowed_video_type`); `nil` when the
  /// server's type is not one it accepts.
  public var videoType: String?

  /// A chunk.
  /// - Parameters:
  ///   - data: The bytes.
  ///   - offset: Where they start.
  ///   - totalLength: The file's size.
  ///   - videoType: The accepted video type.
  public init(data: Data, offset: UInt64, totalLength: UInt64?, videoType: String?) {
    self.data = data
    self.offset = offset
    self.totalLength = totalLength
    self.videoType = videoType
  }
}

/// A file's whole content, read to share or preview it outside the workspace views.
nonisolated public struct WorkspaceFileContents: Hashable, Sendable {
  /// Environment-relative path.
  public var path: String
  /// The bytes.
  public var data: Data
  /// The server returned only part of the file.
  public var truncated: Bool

  /// Content.
  /// - Parameters:
  ///   - path: Environment-relative path.
  ///   - data: The bytes.
  ///   - truncated: The server returned only part of the file.
  public init(path: String, data: Data, truncated: Bool = false) {
    self.path = path
    self.data = data
    self.truncated = truncated
  }
}

/// Host hooks for actions the package cannot perform itself. `nil` hides the action.
public struct WorkspaceActions {
  /// The link to a comment on a workspace-relative file, when shareable.
  public var commentLink: ((String, String) -> URL?)?
  /// Reveal the absolute path in Finder (macOS) or the Files app.
  public var reveal: ((String) -> Void)?
  /// Open the absolute path in the user's editor.
  public var openExternally: ((String) -> Void)?
  /// Share an environment-relative file (iOS: the share sheet).
  public var share: ((String) -> Void)?
  /// Preview an environment-relative file with Quick Look.
  public var quickLook: ((String) -> Void)?
  /// Save an environment-relative file where the person picks (macOS: a save panel).
  public var download: ((String) -> Void)?
  /// Insert a path reference into the composer, for example `@src/main.rs`; also attaches a
  /// line range as `src/main.rs:3-7`.
  public var mention: ((String) -> Void)?
  /// Quote a span of a file into the composer to ask the agent about it.
  public var ask: ((FileTextSpan) -> Void)?
  /// The viewer may edit files and leave review comments.
  public var canEdit = false

  /// Hooks.
  /// - Parameters:
  ///   - reveal: Reveal an absolute path.
  ///   - openExternally: Open an absolute path in an editor.
  ///   - mention: Insert a path reference into the composer.
  ///   - share: Share an environment-relative file.
  ///   - quickLook: Preview an environment-relative file.
  public init(
    reveal: ((String) -> Void)? = nil, openExternally: ((String) -> Void)? = nil,
    mention: ((String) -> Void)? = nil, share: ((String) -> Void)? = nil,
    quickLook: ((String) -> Void)? = nil
  ) {
    self.reveal = reveal
    self.openExternally = openExternally
    self.mention = mention
    self.share = share
    self.quickLook = quickLook
  }

  /// No hooks.
  public static let none = Self()
}
