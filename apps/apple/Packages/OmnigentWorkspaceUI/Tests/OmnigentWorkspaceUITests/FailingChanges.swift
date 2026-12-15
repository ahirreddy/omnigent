import Foundation

@testable import OmnigentWorkspaceUI

// swiftlint:disable async_without_await
/// A source whose changes fail until told otherwise.
@MainActor
final class FailingChanges: WorkspaceDataSource {
  private let source: ListedSource
  var features = WorkspaceComparisonFeatures()
  var comparisonFailure: WorkspaceFailure?
  var comparedPaths: [String] = []
  var branches: [WorkspaceRevision] = []
  var commits: [WorkspaceRevision] = []
  var choice: WorkspaceComparisonChoice?
  var comparisonPreferenceKey: String?
  var fails = true
  var reads = 0
  var list = WorkspaceSamples.changes

  init(source: ListedSource) { self.source = source }

  func comparisonCapabilities() async throws(WorkspaceFailure) -> WorkspaceComparisonFeatures {
    features
  }
  func revisionSuggestions(commits: Bool) async throws(WorkspaceFailure) -> [WorkspaceRevision] {
    commits ? self.commits : branches
  }

  func comparison(_ choice: WorkspaceComparisonChoice) async throws(WorkspaceFailure)
    -> WorkspaceComparisonResult
  {
    if let comparisonFailure { throw comparisonFailure }
    self.choice = choice
    return .init(files: list, title: "main → topic", workingCopy: false) { path in
      self.comparedPaths.append(path)
      return WorkspaceSamples.mainDiff
    }
  }

  func changes() async throws(WorkspaceFailure) -> ChangesList {
    reads += 1
    if fails { throw WorkspaceFailure(.server, message: "The server broke") }
    return list
  }

  func listDirectory(_ path: String, after cursor: String?) async throws(WorkspaceFailure)
    -> DirectoryPage
  { try await source.listDirectory(path, after: cursor) }
  func readFile(_ path: String) async throws(WorkspaceFailure) -> WorkspaceFile {
    try await source.readFile(path)
  }
  func searchPaths(_ query: String, under folder: String, include: String, exclude: String)
    async throws(WorkspaceFailure) -> PathSearchResult
  { try await source.searchPaths(query, under: folder, include: include, exclude: exclude) }
  func searchContent(_ query: ContentSearchQuery) async throws(WorkspaceFailure)
    -> ContentSearchResult
  { try await source.searchContent(query) }
  func diff(_ path: String) async throws(WorkspaceFailure) -> FileDiff {
    try await source.diff(path)
  }
  func absoluteLocation(of path: String) -> String? { nil }
  func save(_ path: String, text: String, base: String?) async throws(WorkspaceFailure)
    -> FileSaveResult
  { try await source.save(path, text: text, base: base) }
  func comments(on path: String, text: String) async throws(WorkspaceFailure)
    -> [FileCommentLine]
  { try await source.comments(on: path, text: text) }
  func addComment(_ body: String, on span: FileTextSpan) async throws(WorkspaceFailure) {}
  // swiftlint:disable:next discouraged_optional_boolean
  func updateComment(_ id: String, body: String?, open: Bool?) async throws(WorkspaceFailure) {}
  func deleteComment(_ id: String) async throws(WorkspaceFailure) {}
  func sendCommentsToAgent(_ ids: [String]) async throws(WorkspaceFailure) {}
}
// swiftlint:enable async_without_await
