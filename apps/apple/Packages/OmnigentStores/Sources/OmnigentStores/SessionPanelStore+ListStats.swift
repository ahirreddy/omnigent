import Foundation
public import OmnigentCoreFFI

extension SessionPanelStore {
  /// List-row counts and times bound to the signed-in viewer.
  public var listStats: [String: PullRequestListStat] {
    guard usesHostPullRequests, let viewer = viewedScope?(), viewer == statsViewer else {
      return [:]
    }
    return currentStats
  }

  func sortedPullRequests(_ requests: [SessionPullRequest]) -> [SessionPullRequest] {
    let stats = listStats
    let order = listOrder
    func size(_ row: PullRequestListStat?) -> Double {
      guard let added = row?.additions, let deleted = row?.deletions else { return -1 }
      return Double(added) + Double(deleted)
    }
    return requests.enumerated().sorted { left, right in
      let lhs = stats[left.element.url]
      let rhs = stats[right.element.url]
      if order == .diff, size(lhs) != size(rhs) { return size(lhs) > size(rhs) }
      if order == .updated, lhs?.updatedAt != rhs?.updatedAt {
        return (lhs?.updatedAt ?? "") > (rhs?.updatedAt ?? "")
      }
      return left.offset < right.offset
    }.map(\.element)
  }

  /// Batches requests by their provider host; a failed batch retains its previously displayed counts.
  func refreshListStats() async {
    guard usesHostPullRequests, servesPullRequestMethod("GetPullRequestListStats"),
      let viewer = viewedScope?(), let linked = displayedPullRequests.value?.pullRequests
    else { return }
    statsGeneration += 1
    let generation = statsGeneration
    let urls = Set(linked.filter { $0.provider == "github" }.map(\.url))
    var found = listStats.filter { urls.contains($0.key) }
    let hosts = Dictionary(grouping: urls) { URL(string: $0)?.host?.lowercased() }
    for group in hosts.values {
      for start in stride(from: 0, to: group.count, by: 25) {
        let batch = Array(group[start..<min(group.count, start + 25)])
        if let stats = try? await core.pullRequestListStats(sessionId: sessionID, prUrls: batch) {
          for url in batch { found.removeValue(forKey: url) }
          for row in stats { found[row.url] = row }
        }
        guard generation == statsGeneration, viewedScope?() == viewer else { return }
      }
    }
    statsViewer = viewer
    if currentStats != found { currentStats = found }
  }

  /// The host-search results followed by choices already listed for this repository.
  public var availableReviewerChoices: CreationLoad<ReviewCandidates> {
    guard let scope = publicationScope, reviewerSearchScope == scope,
      var found = reviewerSearchResult
    else { return reviewCandidates }
    let ids = Set(found.candidates.map { "\($0.kind):\($0.login.lowercased())" })
    found.candidates += (reviewCandidates.value?.candidates ?? []).filter {
      !ids.contains("\($0.kind):\($0.login.lowercased())")
    }
    return .loaded(found)
  }

  /// Searches only the current account's host. A later query or a PR switch invalidates older results.
  public func searchReviewers(_ text: String) async {
    guard let scope = publicationScope, let url = openPullRequest,
      servesPullRequestMethod("SearchReviewers")
    else { return }
    reviewerSearchGeneration += 1
    let generation = reviewerSearchGeneration
    let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if query.isEmpty || query.count > 256 {
      reviewerSearchResult = nil
      return
    }
    guard
      let found = try? await core.searchPullRequestReviewers(
        sessionId: sessionID, prUrl: url, text: query),
      !Task.isCancelled, generation == reviewerSearchGeneration, scope == publicationScope
    else { return }
    reviewerSearchScope = scope
    reviewerSearchResult = found
  }
  /// A stable viewer, PR and provider account scope for Markdown completion results.
  public var editorCompletionScope: String? {
    servesPullRequestMethod("SearchCompletions") ? publicationScope : nil
  }

  /// Returns only results for the authenticated PR that requested the search.
  public func editorCompletions(references: Bool, text: String) async
    -> [PullRequestEditorCompletion]
  {
    guard let scope = editorCompletionScope, let url = openPullRequest else { return [] }
    let candidates = try? await core.pullRequestCompletions(
      sessionId: sessionID, prUrl: url, references: references, query: text)
    return editorCompletionScope == scope ? candidates ?? [] : []
  }

}
