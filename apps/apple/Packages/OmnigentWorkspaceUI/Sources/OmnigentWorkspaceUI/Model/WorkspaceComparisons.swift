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

extension WorkspaceDataSource {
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
}
