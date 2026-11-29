public import Foundation
import OmnigentCoreFFI

extension SessionPanelStore {
  /// The signed-in scope that currently holds a granted private image reader for this PR.
  public func imageScope(for url: String) -> PullRequestViewedScope? {
    guard openPullRequest == url, features?.hostPullRequests == true,
      hostPullRequestMethods.value?.contains("ReadPullRequestImage") == true
    else { return nil }
    return viewedScope?()
  }

  /// Reads the attachment only while its original identity, host grant and PR are current.
  public func readPullRequestImage(_ image: String, on url: String, scope: PullRequestViewedScope)
    async throws -> Data
  {
    guard imageScope(for: url) == scope else {
      throw CoreError.InvalidState(message: "This pull request’s images are unavailable.")
    }
    let data = try await core.readPullRequestImage(
      sessionId: sessionID, prUrl: url, imageUrl: image)
    try Task.checkCancellation()
    guard imageScope(for: url) == scope else { throw CancellationError() }
    return data
  }
}
