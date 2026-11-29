public import Foundation
import OmnigentCoreFFI

extension SessionPanelStore {
  /// The active PR viewer after the host capability decision has settled.
  public func attachmentViewer(for url: String) -> PullRequestViewedScope? {
    guard openPullRequest == url, let features,
      !features.hostPullRequests || hostPullRequestMethods.value != nil
    else { return nil }
    return viewedScope?()
  }

  /// The active PR viewer when the host also grants the private image method.
  public func imageScope(for url: String) -> PullRequestViewedScope? {
    guard let page = URLComponents(string: url), page.scheme?.lowercased() == "https",
      page.host?.lowercased() == "github.com", page.user == nil, page.password == nil,
      page.port == nil || page.port == 443, features?.hostPullRequests == true,
      hostPullRequestMethods.value?.contains("ReadPullRequestImage") == true
    else { return nil }
    return attachmentViewer(for: url)
  }

  /// A missing host method or an attachment the host did not find can use the public reader.
  public func readPullRequestImage(
    _ image: String, on url: String, scope: PullRequestViewedScope, readsThroughHost: Bool = true,
    publicReader: (@MainActor (String) async throws -> Data)? = nil
  ) async throws -> Data {
    func current() -> Bool {
      attachmentViewer(for: url) == scope && (imageScope(for: url) == scope) == readsThroughHost
    }
    guard current() else {
      throw CoreError.InvalidState(message: "This pull request’s images are unavailable.")
    }
    if readsThroughHost {
      let bytes = try await core.readPullRequestImage(
        sessionId: sessionID, prUrl: url, imageUrl: image)
      try Task.checkCancellation()
      guard current() else { throw CancellationError() }
      if let bytes { return bytes }
    }
    guard let publicReader else {
      throw CoreError.InvalidState(message: "The attachment could not be found.")
    }
    let bytes = try await publicReader(image)
    try Task.checkCancellation()
    guard current() else { throw CancellationError() }
    return bytes
  }
}
