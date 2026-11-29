import Foundation
import OmnigentCoreFFI

extension SessionPanelStore {
  /// The host granted all reads the workspace pull request page needs.
  public var usesHostPullRequests: Bool { hostPullRequestMethods.value?.isEmpty == false }

  /// Whether the selected route offers a particular pull request operation.
  public func servesPullRequestMethod(_ method: String) -> Bool {
    guard features?.hostPullRequests == true else { return true }
    guard let methods = hostPullRequestMethods.value else { return false }
    return methods.isEmpty || methods.contains(method)
  }

  func loadHostPullRequestMethods() async {
    guard features?.hostPullRequests == true else { return }
    do {
      hostPullRequestMethods = .loaded(
        Set(try await core.pullRequestHostMethods(sessionId: sessionID)))
      featuresError = nil
    } catch {
      featuresError = coreError(error)
    }
  }

  func checkWriteRoute(originalURL: String?, key: String?) async throws {
    await loadFeatures()
    guard features != nil, originalURL == openPullRequest, key == originalURL.flatMap(writeKey),
      features?.hostPullRequests != true || hostPullRequestMethods.value != nil
    else { throw CoreError.InvalidState(message: "Reconnect before making this change.") }
  }

  func writeKey(_ url: String) -> String? {
    viewedScope?().map { PullRequestWriteHolds.key(scope: $0, sessionID: sessionID, url: url) }
  }

  /// A provider change needs checking after its reply was lost or the app closed before it arrived.
  public var hasUnconfirmedPullRequestWrite: Bool {
    guard let url = openPullRequest, let key = writeKey(url) else { return false }
    return writeHolds.canReview(key)
  }

  /// The user checked the provider and elected to allow another change to this PR.
  public func acknowledgePullRequestWrite() {
    guard let url = openPullRequest, let key = writeKey(url) else { return }
    writeHolds.acknowledge(key)
    dismissEditError()
  }

  func writeToCheck(for url: String) -> UUID? {
    writeKey(url).flatMap(writeHolds.readToken)
  }

  func reconcilePullRequestWrite(_ token: UUID, with info: PullRequestInfo, url: String) {
    if let key = writeKey(url) { writeHolds.reconcile(key, token: token, url: url, with: info) }
  }
}
