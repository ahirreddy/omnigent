import CryptoKit
import Foundation
public import OmnigentCoreFFI

extension SessionPanelStore {
  private struct Receipt { let review: String? }

  /// Whether this host offers the viewer's pending-review read.
  public var offersPendingReview: Bool {
    usesHostPullRequests && servesPullRequestMethod("GetPendingReview")
      && detail.value?.provider?.lowercased() == "github"
  }

  var reviewScope: String? {
    guard offersPendingReview, let url = openPullRequest, let key = writeKey(url) else {
      return nil
    }
    return key + ":" + (detail.value?.selectedAccount ?? "")
  }

  /// Private review data for the current account and session.
  public var pendingReview: CreationLoad<PendingReviewPage> {
    guard let scope = reviewScope, scope == privateReviewScope else { return .idle }
    return privateReview
  }

  /// The host confirmed that an immediate public review comment won't bypass a pending review.
  public var canPublishReviewComment: Bool {
    !offersPendingReview || (pendingReview.value.map { $0.review == nil } ?? false)
  }

  /// The viewer may stage another private comment on the same review and revision.
  public var canAddPendingReviewDraft: Bool {
    guard let page = pendingReview.value, page.headSha == detail.value?.pullRequest?.headSha,
      detail.value?.pullRequest.map({ $0.status == .open || $0.status == .draft }) == true,
      servesPullRequestMethod("AddPendingReviewComment")
    else { return false }
    return page.review.map { $0.commitOid == page.headSha }
      ?? servesPullRequestMethod("StartPendingReview")
  }

  /// Gets the review after a route change, an explicit refresh, or a completed change.
  public func refreshPendingReview() async {
    guard let url = openPullRequest, let scope = reviewScope else { return }
    reviewReadGeneration += 1
    let generation = reviewReadGeneration
    let token = writeToCheck(for: url)
    if privateReviewScope != scope || privateReview == .idle { privateReview = .loading }
    if let prior = privateReviewScope, prior != scope {
      if newReviewThread?.destination == .github { newReviewThread = nil }
      reviewReplies.removeAll()
    }
    privateReviewScope = scope
    let answer: CreationLoad<PendingReviewPage>
    do {
      answer = .loaded(try await core.pendingPullRequestReview(sessionId: sessionID, prUrl: url))
    } catch { answer = .failed(coreError(error)) }
    guard generation == reviewReadGeneration, scope == reviewScope else { return }
    if privateReview != answer { privateReview = answer }
    if let token, let page = answer.value, let key = writeKey(url) {
      writeHolds.reconcile(key, token: token, with: page, account: detail.value?.selectedAccount)
    }
  }

  private func changeReview(
    _ change: PendingReviewChange, evidence: PullRequestWriteEvidence, scope: String
  ) async -> Receipt? {
    guard let url = openPullRequest, scope == reviewScope else { return nil }
    let receipt = await edit(.reviewComment, evidence: evidence) { core, session in
      guard scope == self.reviewScope else {
        throw CoreError.InvalidState(
          message: "The review account changed. Refresh the pull request.")
      }
      return Receipt(
        review: try await core.changePendingPullRequestReview(
          sessionId: session, prUrl: url, change: change))
    }
    guard scope == reviewScope else { return nil }
    await refreshPendingReview()
    return receipt
  }

  /// Starts a review only when a fresh host read says the viewer has none.
  @discardableResult public func startPendingReview() async -> String? {
    guard let scope = reviewScope, let page = pendingReview.value, page.review == nil,
      detail.value?.pullRequest.map({ $0.status == .open || $0.status == .draft }) == true,
      page.headSha == detail.value?.pullRequest?.headSha,
      servesPullRequestMethod("StartPendingReview")
    else { return nil }
    let receipt = await changeReview(
      .start(commit: page.headSha),
      evidence: .startedReview(commit: page.headSha, account: detail.value?.selectedAccount),
      scope: scope)
    return receipt?.review
  }

  /// Whether this review and disposition are still valid for the displayed head and account.
  public func canSubmitReview(
    _ review: PendingReviewSummary, event: PendingReviewEvent, body: String
  ) -> Bool {
    guard let page = pendingReview.value, page.review?.id == review.id,
      let commit = review.commitOid, page.headSha == commit,
      detail.value?.pullRequest?.headSha == commit,
      detail.value?.pullRequest.map({ $0.status == .open || $0.status == .draft }) == true,
      servesPullRequestMethod("SubmitPendingReview"), !hasUnconfirmedPullRequestWrite
    else { return false }
    if event != .comment, let actor = detail.value?.selectedAccount,
      let author = detail.value?.pullRequest?.author,
      actor.caseInsensitiveCompare(author) == .orderedSame
    {
      return false
    }
    return event == .approve || (event == .comment && review.commentCount > 0)
      || !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  /// Submits the review and original commit shown in the confirmation sheet.
  @discardableResult public func submitPendingReview(
    _ review: PendingReviewSummary, event: PendingReviewEvent, body: String
  ) async -> Bool {
    guard canSubmitReview(review, event: event, body: body),
      let scope = reviewScope, let page = pendingReview.value, page.review?.id == review.id,
      let commit = review.commitOid, commit == page.headSha,
      servesPullRequestMethod("SubmitPendingReview")
    else { return false }
    let receipt = await changeReview(
      .submit(review: review.id, commit: commit, event: event, body: body),
      evidence: .checkProvider, scope: scope)
    if receipt != nil { await reloadDetail() }
    return receipt != nil
  }

  /// Discards exactly the review and draft count the user confirmed.
  @discardableResult public func discardPendingReview(_ review: PendingReviewSummary) async -> Bool
  {
    guard let scope = reviewScope, pendingReview.value?.review == review,
      servesPullRequestMethod("DiscardPendingReview")
    else { return false }
    return await changeReview(.discard(review: review.id), evidence: .checkProvider, scope: scope)
      != nil
  }

  /// Replaces one draft, conditional on the original body still matching.
  @discardableResult public func editPendingDraft(
    _ draft: PendingReviewDraft, review: String, body: String
  ) async -> Bool {
    guard let scope = reviewScope, let page = pendingReview.value, page.review?.id == review,
      page.drafts.contains(draft), draft.canUpdate,
      servesPullRequestMethod("UpdatePendingReviewComment")
    else { return false }
    let digest = SHA256.hash(data: Data(draft.body.utf8)).map { byte in
      (byte < 16 ? "0" : "") + String(byte, radix: 16)
    }.joined()
    return await changeReview(
      .edit(review: review, comment: draft.id, digest: digest, body: body),
      evidence: .editedDraft(
        review: review, comment: draft.id, bodyDigest: PullRequestWriteEvidence.digest(body),
        account: detail.value?.selectedAccount), scope: scope) != nil
  }

  /// Deletes the named draft while it still belongs to the viewer's confirmed review.
  @discardableResult public func deletePendingDraft(_ draft: PendingReviewDraft, review: String)
    async -> Bool
  {
    guard let scope = reviewScope, let page = pendingReview.value, page.review?.id == review,
      page.drafts.contains(draft), draft.canDelete,
      servesPullRequestMethod("DeletePendingReviewComment")
    else { return false }
    return await changeReview(
      .delete(review: review, comment: draft.id),
      evidence: .deletedDraft(
        review: review, comment: draft.id, account: detail.value?.selectedAccount),
      scope: scope) != nil
  }

  /// A privately staged draft for an existing thread or the selected diff lines.
  @discardableResult public func addPendingReviewDraft(thread: String? = nil) async -> Bool {
    guard let scope = reviewScope, let page = pendingReview.value, !hasUnconfirmedPullRequestWrite,
      servesPullRequestMethod("AddPendingReviewComment"),
      page.headSha == detail.value?.pullRequest?.headSha
    else { return false }
    let draft = newReviewThread
    let body: String
    let build: (String) -> PendingReviewChange
    if let thread, let reply = reviewReplies[thread] {
      body = reply
      build = { .reply(review: $0, head: page.headSha, thread: thread, body: reply) }
    } else if thread == nil, let draft, draft.destination == .github, !newReviewThreadIsStale,
      draft.headSha == page.headSha, let base = draft.baseSha
    {
      let anchor = ReviewAnchor(
        path: draft.path, side: draft.side, line: draft.end,
        startLine: draft.start == draft.end ? nil : draft.start, headSha: page.headSha,
        baseSha: base)
      body = draft.body
      build = { .add(review: $0, head: page.headSha, anchor: anchor, body: draft.body) }
    } else {
      return false
    }
    guard !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
    guard canAddPendingReviewDraft else { return false }
    let recovery = PendingDraftRecovery(
      body: body, thread: thread, lines: thread == nil ? draft : nil)
    let id = await ensurePendingReview(page, keeping: recovery, scope: scope)
    guard scope == reviewScope, let id, pendingReview.value?.review?.id == id,
      pendingReview.value?.headSha == page.headSha
    else { return false }
    let receipt = await changeReview(build(id), evidence: .checkProvider, scope: scope)
    guard receipt != nil, scope == reviewScope else { return false }
    clearRecovery(matching: recovery, scope: scope)
    if let thread {
      if reviewReplies[thread] == body { setReviewReply("", for: thread) }
    } else if newReviewThread == draft {
      newReviewThread = nil
    }
    return true
  }
  private func ensurePendingReview(
    _ page: PendingReviewPage, keeping recovery: PendingDraftRecovery, scope: String
  ) async -> String? {
    if let review = page.review { return review.id }
    guard saveRecovery(recovery, scope: scope) else { return nil }
    let id = await startPendingReview()
    if let id { _ = saveRecovery(recovery.started(id), scope: scope) }
    return id
  }

}
