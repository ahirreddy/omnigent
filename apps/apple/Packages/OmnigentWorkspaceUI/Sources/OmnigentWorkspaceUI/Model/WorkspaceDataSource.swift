public import Foundation
public import OmnigentCoreFFI

/// Remote repository destination for a pushed workspace file.
nonisolated public enum RepositoryFileLink: Hashable, Sendable {
  /// Available remote repository file URL.
  case available(URL)
  /// Reason no pushed file URL is available.
  case unavailable(String)
}

/// Data source backing workspace tree, files, search, diffs, media, and review comments.
public protocol WorkspaceDataSource: AnyObject {
  /// Whether host filesystem browsing above the workspace root is allowed.
  var canBrowseHost: Bool { get }
  /// Absolute working folder path, when known.
  var workingFolder: String? { get }
  /// Preference key for persisting revision comparison choices.
  var comparisonPreferenceKey: String? { get }

  /// Loads any folder metadata not already supplied by the session.
  func prepareFolderNavigation() async
  /// Reads one page of `path` after `cursor`.
  func listDirectory(_ path: String, after cursor: String?) async throws(WorkspaceFailure)
    -> DirectoryPage
  /// Reads a file and its preview.
  func readFile(_ path: String) async throws(WorkspaceFailure) -> WorkspaceFile
  /// Searches paths matching `query` under `folder`.
  func searchPaths(_ query: String, under folder: String, include: String, exclude: String)
    async throws(WorkspaceFailure) -> PathSearchResult
  /// Searches file contents matching `query`.
  func searchContent(_ query: ContentSearchQuery) async throws(WorkspaceFailure)
    -> ContentSearchResult
  /// Returns comparison features supported by the host.
  func comparisonCapabilities() async throws(WorkspaceFailure) -> WorkspaceComparisonFeatures
  /// Reads changed files and diff reader for `choice`.
  func comparison(_ choice: WorkspaceComparisonChoice) async throws(WorkspaceFailure)
    -> WorkspaceComparisonResult
  /// Lists ref or commit suggestions for revision pickers.
  func revisionSuggestions(commits: Bool) async throws(WorkspaceFailure) -> [WorkspaceRevision]
  /// Reads the session's working-copy changed files.
  func changes() async throws(WorkspaceFailure) -> ChangesList
  /// Reads the diff for `path`.
  func diff(_ path: String) async throws(WorkspaceFailure) -> FileDiff
  /// Resolves the remote repository link for `path`, if any.
  func repositoryLink(for path: String) async -> RepositoryFileLink?
  /// Resolves the absolute host path of `path`, if known.
  func absoluteLocation(of path: String) -> String?
  /// Reads full exportable contents of `path`.
  func fileContents(_ path: String) async throws(WorkspaceFailure) -> WorkspaceFileContents
  /// Downloads raw bytes of `path` without preview caps.
  func download(_ path: String) async throws(WorkspaceFailure) -> WorkspaceFileContents
  /// Reads a byte range of a video at `path`.
  func readVideo(_ path: String, offset: UInt64, length: UInt64) async throws(WorkspaceFailure)
    -> WorkspaceVideoChunk
  /// Reads recording chapters for `path`.
  func videoChapters(_ path: String) async -> VideoChapters
  /// Parses edited delimited text into a `DataTablePreview`.
  func dataTable(_ text: String, path: String) -> DataTablePreview?
  /// Saves edited text for `path` with optional optimistic concurrency `base`.
  func save(_ path: String, text: String, base: String?) async throws(WorkspaceFailure)
    -> FileSaveResult
  /// Reads review comments for `path` anchored against `text`.
  func comments(on path: String, text: String) async throws(WorkspaceFailure) -> [FileCommentLine]
  /// Maps a rendered HTML selection occurrence to its source scalar range.
  func htmlSourceRange(of selected: String, occurrence: Int, in html: String) -> Range<UInt64>?
  /// Adds a review comment on `span`.
  func addComment(_ body: String, on span: FileTextSpan) async throws(WorkspaceFailure)
  // swiftlint:disable discouraged_optional_boolean
  /// Updates comment body and/or open state.
  func updateComment(_ id: String, body: String?, open: Bool?) async throws(WorkspaceFailure)
  // swiftlint:enable discouraged_optional_boolean
  /// Deletes a review comment.
  func deleteComment(_ id: String) async throws(WorkspaceFailure)
  /// Sends review comments to the agent and marks them sent.
  func sendCommentsToAgent(_ ids: [String]) async throws(WorkspaceFailure)
}

extension WorkspaceDataSource {
  /// Defaults to workspace-scoped browsing only.
  public var canBrowseHost: Bool { false }
  /// Defaults to the absolute location of the workspace root.
  public var workingFolder: String? { absoluteLocation(of: "") }
  /// Defaults to a no-op when folder metadata is already known.
  public func prepareFolderNavigation() {}
  /// Defaults to no persisted comparison preference key.
  public var comparisonPreferenceKey: String? { nil }
  /// Defaults to no host comparison features.
  public func comparisonCapabilities() throws(WorkspaceFailure) -> WorkspaceComparisonFeatures {
    .init()
  }
  /// Defaults to no revision suggestions.
  public func revisionSuggestions(commits: Bool) throws(WorkspaceFailure) -> [WorkspaceRevision] {
    []
  }
  /// Defaults to unavailable revision comparisons.
  public func comparison(_ choice: WorkspaceComparisonChoice) throws(WorkspaceFailure)
    -> WorkspaceComparisonResult
  {
    throw WorkspaceFailure(.unavailable, message: "This host does not offer revision comparisons.")
  }
  /// Defaults to no remote repository link.
  public func repositoryLink(for path: String) -> RepositoryFileLink? { nil }

  /// Searches paths matching `query` from the workspace root.
  public func searchPaths(_ query: String, include: String = "", exclude: String = "")
    async throws(WorkspaceFailure) -> PathSearchResult
  {
    try await searchPaths(query, under: "", include: include, exclude: exclude)
  }

  /// Exports complete text or image preview content when available.
  public func fileContents(_ path: String) async throws(WorkspaceFailure) -> WorkspaceFileContents {
    let file = try await readFile(path)
    switch file.preview {
    case .text(let text) where !text.clipped && !text.serverTruncated:
      return WorkspaceFileContents(path: file.path, data: Data(text.text.utf8))
    case .image(_, let data): return WorkspaceFileContents(path: file.path, data: data)
    case .text, .binary, .pdf, .model, .spreadsheet, .video:
      throw WorkspaceFailure(
        .unavailable, message: "\(WorkspacePaths.name(of: path)) cannot be exported from here.")
    }
  }

  /// Defaults download to `fileContents`.
  public func download(_ path: String) async throws(WorkspaceFailure) -> WorkspaceFileContents {
    try await fileContents(path)
  }

  // swiftlint:disable async_without_await
  /// Defaults video reads to unavailable.
  public func readVideo(_ path: String, offset: UInt64, length: UInt64)
    async throws(WorkspaceFailure) -> WorkspaceVideoChunk
  {
    throw WorkspaceFailure(
      .unavailable, message: "\(WorkspacePaths.name(of: path)) cannot be played from here.")
  }

  /// Defaults HTML source mapping to unavailable.
  public func htmlSourceRange(of selected: String, occurrence: Int, in html: String)
    -> Range<UInt64>?
  { nil }

  /// Defaults recording chapters to none.
  public func videoChapters(_ path: String) async -> VideoChapters { .none }
  // swiftlint:enable async_without_await

  /// Defaults edited data table parsing to unavailable.
  public func dataTable(_ text: String, path: String) -> DataTablePreview? { nil }
}

/// Comparison capabilities advertised by the session host.
nonisolated public struct WorkspaceComparisonFeatures: Hashable, Sendable {
  /// Supports branch-point comparison.
  public var branchPoint: Bool
  /// Supports explicit base/head revision pairs.
  public var revisions: Bool
  /// Supports branch and tag suggestions.
  public var refs: Bool
  /// Supports commit suggestions.
  public var commits: Bool

  /// Creates host comparison capabilities.
  public init(
    branchPoint: Bool = false, revisions: Bool = false, refs: Bool = false, commits: Bool = false
  ) {
    self.branchPoint = branchPoint
    self.revisions = revisions
    self.refs = refs
    self.commits = commits
  }
}

/// Selected comparison mode for the changed-files list.
nonisolated public enum WorkspaceComparisonChoice: Hashable, Codable, Sendable {
  /// Host-selected default comparison.
  case automatic
  /// Uncommitted working copy changes.
  case workingCopy
  /// Changes since branch point.
  case branchPoint
  /// Explicit base and head revision comparison.
  case revisions(base: String, head: String)

  /// Explicit base revision, or `nil` for presets.
  public var base: String? {
    if case .revisions(let base, _) = self { base } else { nil }
  }

  /// Explicit head revision, or empty for working copy.
  public var head: String {
    if case .revisions(_, let head) = self { head } else { "" }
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

/// Git ref or commit suggestion item.
nonisolated public struct WorkspaceRevision: Hashable, Sendable {
  /// Ref name or commit SHA.
  public let revision: String
  /// Commit subject, or empty for refs.
  public let subject: String

  /// Creates a revision suggestion.
  public init(revision: String, subject: String) {
    self.revision = revision
    self.subject = subject
  }
}

/// Resolved comparison listing paired with its bound diff reader.
public struct WorkspaceComparisonResult {
  /// Changed files in this comparison.
  public let files: ChangesList
  /// Display title of the resolved comparison.
  public let title: String
  /// Whether the comparison head is the working copy.
  public let workingCopy: Bool
  /// Reads a file diff at the comparison's pinned commits.
  public let readDiff: (String) async throws(WorkspaceFailure) -> FileDiff

  /// Creates a comparison snapshot.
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

/// Recording chapter marker.
nonisolated public struct VideoChapter: Hashable, Sendable {
  /// Start time in seconds.
  public var time: Double
  /// End time in seconds.
  public var end: Double
  /// Chapter title.
  public var title: String

  /// Creates a video chapter.
  public init(time: Double, end: Double, title: String) {
    self.time = time
    self.end = end
    self.title = title
  }
}

/// Recording chapters and optional backing `.vtt` file path.
nonisolated public struct VideoChapters: Hashable, Sendable {
  /// Path to the chapters `.vtt` file, if present.
  public var file: String?
  /// Chapters ordered by start time.
  public var chapters: [VideoChapter]

  /// Creates a chapters collection.
  public init(file: String?, chapters: [VideoChapter]) {
    self.file = file
    self.chapters = chapters
  }

  /// Empty chapters placeholder.
  public static let none = Self(file: nil, chapters: [])
}

/// Byte chunk returned for video streaming.
nonisolated public struct WorkspaceVideoChunk: Hashable, Sendable {
  /// Chunk bytes.
  public var data: Data
  /// Starting byte offset in the file.
  public var offset: UInt64
  /// Total video byte length, when known.
  public var totalLength: UInt64?
  /// Allowed playback MIME type, or `nil` when unsupported.
  public var videoType: String?

  /// Creates a video byte chunk.
  public init(data: Data, offset: UInt64, totalLength: UInt64?, videoType: String?) {
    self.data = data
    self.offset = offset
    self.totalLength = totalLength
    self.videoType = videoType
  }
}

/// Exportable file payload.
nonisolated public struct WorkspaceFileContents: Hashable, Sendable {
  /// Workspace-relative file path.
  public var path: String
  /// File bytes.
  public var data: Data
  /// Whether the payload was truncated.
  public var truncated: Bool

  /// Creates exported file contents.
  public init(path: String, data: Data, truncated: Bool = false) {
    self.path = path
    self.data = data
    self.truncated = truncated
  }
}

/// Host-supplied action hooks for workspace views.
public struct WorkspaceActions {
  /// Builds a shareable link for a file comment.
  public var commentLink: ((String, String) -> URL?)?
  /// Reveals an absolute path in Finder or Files.
  public var reveal: ((String) -> Void)?
  /// Opens an absolute path in an external editor.
  public var openExternally: ((String) -> Void)?
  /// Shares a workspace-relative path.
  public var share: ((String) -> Void)?
  /// Previews a workspace-relative path in Quick Look.
  public var quickLook: ((String) -> Void)?
  /// Downloads a workspace-relative path.
  public var download: ((String) -> Void)?
  /// Mentions a path or span reference in the composer.
  public var mention: ((String) -> Void)?
  /// Quotes a file span to ask the agent.
  public var ask: ((FileTextSpan) -> Void)?
  /// Enables file editing and review comments when true.
  public var canEdit = false

  /// Creates workspace host actions.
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

  /// Empty actions set.
  public static let none = Self()
}
