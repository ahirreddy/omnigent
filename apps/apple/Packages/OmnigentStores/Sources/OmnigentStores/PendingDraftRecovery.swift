import Foundation
import OmnigentCoreFFI

/// The exact draft kept when Start a Review performs its two provider writes.
nonisolated struct PendingDraftRecovery: Codable, Equatable {
  struct Lines: Codable, Equatable {
    let path: String
    let left: Bool
    let start: UInt64
    let end: UInt64
    let hunk: Int
    let head: String?
    let base: String?
  }
  let body: String
  let thread: String?
  let lines: Lines?
  var review: String?

  init(body: String, thread: String?, lines: ReviewThreadDraft?) {
    self.body = body
    self.thread = thread
    self.lines = lines.map {
      Lines(
        path: $0.path, left: $0.side == .left, start: $0.start, end: $0.end, hunk: $0.hunk,
        head: $0.headSha, base: $0.baseSha)
    }
  }

  func started(_ id: String) -> Self {
    var copy = self
    copy.review = id
    return copy
  }
}

extension SessionPanelStore {
  private func recovered(scope: String) -> PendingDraftRecovery? {
    _ = draftRecoveryRevision
    return preferences.data(forKey: "omnigent.reviewDraft." + scope).flatMap {
      try? JSONDecoder().decode(PendingDraftRecovery.self, from: $0)
    }
  }

  func saveRecovery(_ draft: PendingDraftRecovery, scope: String) -> Bool {
    if let prior = recovered(scope: scope),
      prior.body != draft.body || prior.lines != draft.lines || prior.thread != draft.thread
    {
      editError = .InvalidState(
        message: "Restore your earlier review comment before starting another.")
      return false
    }
    guard let encoded = try? JSONEncoder().encode(draft) else { return false }
    preferences.set(encoded, forKey: "omnigent.reviewDraft." + scope)
    draftRecoveryRevision += 1
    guard preferences.synchronize() else {
      editError = .InvalidState(message: "Couldn’t save your comment before starting its review.")
      return false
    }
    return true
  }

  func clearRecovery(matching draft: PendingDraftRecovery, scope: String) {
    guard let previous = recovered(scope: scope), previous.body == draft.body,
      previous.thread == draft.thread, previous.lines == draft.lines
    else { return }
    preferences.removeObject(forKey: "omnigent.reviewDraft." + scope)
    draftRecoveryRevision += 1
  }

  /// Text kept across reopening the affected PR when starting a review didn't finish adding the comment.
  public var recoveredDraftBody: String? {
    reviewScope.flatMap { recovered(scope: $0)?.body }
  }

  /// The pending review on this host still matches the review that started for the draft.
  public var recoveredDraftReviewIsCurrent: Bool {
    guard let scope = reviewScope, let review = recovered(scope: scope)?.review else {
      return false
    }
    return pendingReview.value?.review?.id == review
  }

  /// Restores the saved words and original location into Changes without contacting the provider.
  @discardableResult public func restorePendingDraft() -> Bool {
    guard let scope = reviewScope, let recovery = recovered(scope: scope) else { return false }
    if let thread = recovery.thread {
      guard reviewReplies[thread].map({ $0 == recovery.body }) ?? true else { return false }
      setReviewReply(recovery.body, for: thread)
    } else if let lines = recovery.lines {
      guard newReviewThread.map({ $0.body == recovery.body || $0.body.isEmpty }) ?? true else {
        return false
      }
      var draft = ReviewThreadDraft(
        path: lines.path, side: lines.left ? .left : .right,
        start: lines.start, end: lines.end, hunk: lines.hunk, body: recovery.body)
      draft.headSha = lines.head
      draft.baseSha = lines.base
      newReviewThread = draft
    } else {
      return false
    }
    opensChangesTab = true
    if !recoveredDraftReviewIsCurrent, pendingReview.value != nil {
      clearRecovery(matching: recovery, scope: scope)
    }
    return true
  }
}
