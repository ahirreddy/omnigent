import Foundation
public import OmnigentCoreFFI

extension SessionPanelStore {
  /// The host grants an immediate review method and confirms there is no pending review to finish.
  public var immediateReviewEvents: [PendingReviewEvent] {
    guard publicationScope != nil, canPublishReviewComment, let info = detail.value,
      let pullRequest = info.pullRequest,
      pullRequest.status == .open || pullRequest.status == .draft,
      pullRequest.headSha?.isEmpty == false
    else { return [] }
    var events: [PendingReviewEvent] = []
    if servesPullRequestMethod("SubmitReview") { events.append(.comment) }
    if servesPullRequestMethod("SubmitReviewVerdict"),
      info.selectedAccount?.lowercased() != pullRequest.author?.lowercased()
        || info.selectedAccount == nil
    {
      events.append(contentsOf: [.approve, .requestChanges])
    }
    return events
  }

  /// Publishes the selected verdict only at the reviewed revision.
  @discardableResult public func submitImmediateReview(
    _ event: PendingReviewEvent, on url: String, head: String, body: String
  ) async -> Bool {
    await sendPublication(
      .review(event: event, head: head, body: body), evidence: nil, inline: false
    ) {
      self.openPullRequest == url && self.immediateReviewEvents.contains(event)
        && self.detail.value?.pullRequest?.headSha == head
        && (event == .approve || !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        && (body.isEmpty || reviewCommentProblem(body: body) == nil)
    }
  }

  /// GitHub owns the merge for native stacks or when its stack lookup was inconclusive.
  public var providerHandlesStackMerge: Bool {
    guard publicationScope != nil, servesPullRequestMethod("GetPullRequestNativeStack") else {
      return false
    }
    return confirmedStackScope != stackScope || stackMergesOnProvider
  }

  /// Automatic merging applies to blocked non-draft PRs whose base is confirmed to have no queue.
  public var offersEnableAutoMerge: Bool {
    guard publicationScope != nil, !providerHandlesStackMerge,
      servesPullRequestMethod("EnableAutoMerge"),
      servesPullRequestMethod("GetMergeOptions"), mergeQueue.value?.enabled == false,
      let pullRequest = detail.value?.pullRequest, pullRequest.status == .open,
      pullRequest.autoMergeMethod == nil, pullRequest.headSha?.isEmpty == false
    else { return false }
    return ["BLOCKED", "BEHIND"].contains(pullRequest.mergeStateStatus?.uppercased() ?? "")
  }

  /// Enables the selected repository method for the commit shown in the confirmation.
  @discardableResult public func enableAutoMerge(
    _ method: MergeMethod, on url: String, head: String
  ) async -> Bool {
    let wire: String =
      switch method {
      case .squash: "squash"
      case .merge: "merge"
      case .rebase: "rebase"
      }
    return await sendPublication(
      .autoMerge(method: method, head: head), evidence: .autoMerge(head: head, method: wire),
      inline: false
    ) {
      self.openPullRequest == url && self.offersEnableAutoMerge
        && self.detail.value?.pullRequest?.headSha == head
        && self.mergeOptions.value?.methods.contains(method) == true
    }
  }
}
