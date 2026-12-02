import Foundation

@testable import OmnigentWorkspaceUI

// A fake's witnesses are async because the protocol's are.
// swiftlint:disable async_without_await

/// A directory listing with no more behavior than the tests ask of it.
@MainActor
final class ListedSource: WorkspaceDataSource {
  var entries: [String: [WorkspaceEntry]]
  var nextCursors: [String: String] = [:]
  var canBrowseHost = false
  var absoluteRoot: String?
  var requests: [String] = []
  /// Each path search's query, include globs and exclude globs, in order.
  var pathSearches: [[String]] = []
  var failure: WorkspaceFailure?
  var commentsFailure: WorkspaceFailure?
  var beforeDirectoryRead: (() async -> Void)?
  /// Runs before a content search answers, to hold one in flight.
  var beforeContentSearch: (() async -> Void)?
  var searchedFolders: [String] = []
  var matches = PathSearchResult(entries: [])
  private let sample = SampleWorkspaceDataSource()

  init(_ entries: [String: [WorkspaceEntry]], absoluteRoot: String? = nil) {
    self.entries = entries
    self.absoluteRoot = absoluteRoot
  }

  func listDirectory(_ path: String, after cursor: String?) async throws(WorkspaceFailure)
    -> DirectoryPage
  {
    requests.append("list \(path)")
    let failure = failure
    await beforeDirectoryRead?()
    if let failure { throw failure }
    return DirectoryPage(
      directory: path, entries: entries[path] ?? [],
      nextCursor: cursor == nil ? nextCursors[path] : nil)
  }
  func readFile(_ path: String) async throws(WorkspaceFailure) -> WorkspaceFile {
    try await sample.readFile(path)
  }
  func searchPaths(_ query: String, under folder: String, include: String, exclude: String)
    async throws(WorkspaceFailure) -> PathSearchResult
  {
    requests.append("search \(query)")
    pathSearches.append([query, include, exclude])
    searchedFolders.append(folder)
    if let failure { throw failure }
    return matches
  }
  func searchContent(_ query: ContentSearchQuery) async throws(WorkspaceFailure)
    -> ContentSearchResult
  {
    await beforeContentSearch?()
    return try await sample.searchContent(query)
  }
  func changes() async throws(WorkspaceFailure) -> ChangesList { try await sample.changes() }
  func diff(_ path: String) async throws(WorkspaceFailure) -> FileDiff {
    try await sample.diff(path)
  }
  func absoluteLocation(of path: String) -> String? {
    absoluteRoot.map { path.isEmpty ? $0 : "\($0)/\(path)" }
  }
  func save(_ path: String, text: String, base: String?) async throws(WorkspaceFailure)
    -> FileSaveResult
  { .saved }
  func comments(on path: String, text: String) async throws(WorkspaceFailure)
    -> [FileCommentLine]
  {
    if let commentsFailure { throw commentsFailure }
    return []
  }
  func addComment(_ body: String, on span: FileTextSpan) async throws(WorkspaceFailure) {}
  // swiftlint:disable:next discouraged_optional_boolean
  func updateComment(_ id: String, body: String?, open: Bool?) async throws(WorkspaceFailure) {}
  func deleteComment(_ id: String) async throws(WorkspaceFailure) {}
  func sendCommentsToAgent(_ ids: [String]) async throws(WorkspaceFailure) {}
}
// swiftlint:enable async_without_await
