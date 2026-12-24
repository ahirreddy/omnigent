import CryptoKit
import Foundation
public import OmnigentCoreFFI
import OmnigentWorkspaceUI

/// Where a new comment on the diff goes.
nonisolated public enum ReviewCommentDestination: String, Equatable, Sendable {
  /// A review thread on the provider's pull request.
  case github
  /// A local comment for the session's agent.
  case agent
}

/// A new review thread being written: the lines it goes on and its text.
nonisolated public struct ReviewThreadDraft: Equatable, Sendable {
  /// The file.
  public var path: String
  /// The side of the diff.
  public var side: ReviewSide
  /// The first line.
  public var start: UInt64
  /// The last line, where the thread shows.
  public var end: UInt64
  /// The hunk the lines are in.
  public var hunk: Int
  /// The comment.
  public var body: String
  /// Where it goes.
  public var destination = ReviewCommentDestination.github
  /// The head the lines were chosen at.
  public var headSha: String?
  /// The base the lines were chosen at.
  public var baseSha: String?

  /// Creates a draft.
  /// - Parameters:
  ///   - path: File.
  ///   - side: Side.
  ///   - start: First line.
  ///   - end: Last line.
  ///   - hunk: The hunk.
  ///   - body: Comment.
  public init(
    path: String, side: ReviewSide, start: UInt64, end: UInt64, hunk: Int = 0, body: String = ""
  ) {
    self.path = path
    self.side = side
    self.start = min(start, end)
    self.end = max(start, end)
    self.hunk = hunk
    self.body = body
  }
}

/// The open PR's inline review threads, as the web's `usePullRequestReviewThreads`: read while
/// the Changes tab shows and every 10 seconds there, paged, replied to and started from lines.
extension SessionPanelStore {
  /// How often the Changes tab re-reads the threads.
  private static let reviewThreadsPoll = Duration.seconds(10)

  private var reviewsReadable: Bool { detail.value?.capabilities.reviewThreads == true }

  /// Reads the first page of threads, keeping older comments and later pages already read at
  /// the same revision. A failed re-read keeps what shows.
  public func loadReviewThreads() async {
    guard let url = openPullRequest, reviewsReadable else { return }
    let scope = publicationScope
    let token = writeToCheck(for: url)
    if threadReadScope != scope { reviewThreads = .idle }
    threadReadScope = scope
    if reviewThreads.value == nil { reviewThreads = .loading }
    do {
      let page = try await core.pullRequestReviewThreads(
        sessionId: sessionID, prUrl: url, afterCursor: nil, headSha: "", baseSha: "")
      guard openPullRequest == url, publicationScope == scope else { return }
      if let token, let key = writeKey(url) {
        writeHolds.reconcile(key, token: token, with: page, account: detail.value?.selectedAccount)
      }
      let merged = Self.reconcile(page, previous: reviewThreads.value)
      if reviewThreads != .loaded(merged) { reviewThreads = .loaded(merged) }
    } catch {
      guard openPullRequest == url, reviewThreads.value == nil else { return }
      reviewThreads = .failed(coreError(error))
    }
  }

  /// Reads threads while the Changes tab shows, until the calling task is cancelled.
  public func watchReviewThreads() async {
    while !Task.isCancelled {
      await loadReviewThreads()
      await pollTimer.wait(Self.reviewThreadsPoll)
    }
  }

  /// Reads the next page of threads at the first page's revision.
  public func loadMoreReviewThreads() async {
    guard let url = openPullRequest, let page = reviewThreads.value,
      let cursor = page.nextCursor
    else { return }
    do {
      let next = try await core.pullRequestReviewThreads(
        sessionId: sessionID, prUrl: url, afterCursor: cursor, headSha: page.headSha,
        baseSha: page.baseSha)
      guard openPullRequest == url, var current = reviewThreads.value,
        current.headSha == next.headSha, current.baseSha == next.baseSha
      else { return }
      current.threads = Self.merging(current.threads, next.threads)
      current.hasMore = next.hasMore
      current.nextCursor = next.nextCursor
      reviewThreads = .loaded(current)
    } catch {
      editError = coreError(error)
    }
  }

  /// Reads a thread's older comments.
  /// - Parameter threadID: The thread.
  public func loadOlderReviewComments(_ threadID: String) async {
    guard let url = openPullRequest,
      let thread = reviewThreads.value?.threads.first(where: { $0.id == threadID }),
      let cursor = thread.comments.nextCursor
    else { return }
    do {
      let older = try await core.reviewThreadComments(
        sessionId: sessionID, prUrl: url, threadId: threadID, cursor: cursor)
      guard openPullRequest == url else { return }
      updateThread(threadID) { thread in
        thread.comments.comments = Self.merging(thread.comments.comments, older.comments)
        thread.comments.hasMore = older.hasMore
        thread.comments.nextCursor = older.nextCursor
        thread.comments.warning = older.warning
      }
    } catch {
      editError = coreError(error)
    }
  }

  /// Keeps a reply's text while it is written.
  /// - Parameters:
  ///   - text: The reply.
  ///   - threadID: Its thread.
  public func setReviewReply(_ text: String, for threadID: String) {
    if reviewReplies[threadID] != text { reviewReplies[threadID] = text.isEmpty ? nil : text }
  }

  /// Replies to a thread with its draft.
  /// - Parameter threadID: The thread.
  /// - Returns: Whether the reply was posted.
  @discardableResult
  public func replyToReviewThread(_ threadID: String) async -> Bool {
    guard canPublishReviewComment, let url = openPullRequest, let body = reviewReplies[threadID]
    else { return false }
    let comment = await edit(.reviewComment, evidence: .checkProvider) { core, session in
      try await core.replyToReviewThread(
        sessionId: session, prUrl: url, threadId: threadID, body: body)
    }
    guard let comment, openPullRequest == url else { return false }
    if reviewReplies[threadID] == body { reviewReplies[threadID] = nil }
    updateThread(threadID) { thread in
      thread.comments.comments = Self.merging(thread.comments.comments, [comment])
    }
    return true
  }

  /// Starts writing a thread on lines of one side at the revision on screen; a draft's text
  /// and destination stay when the lines change. A first draft goes where the last one went,
  /// or wherever `destination` says when only one place takes comments.
  /// - Parameters:
  ///   - lines: The lines.
  ///   - destination: Where it must go.
  public func selectReviewLines(
    _ lines: ReviewThreadDraft, destination: ReviewCommentDestination? = nil
  ) {
    guard pendingEdit != .reviewComment else { return }
    var draft = lines
    draft.body = newReviewThread?.body ?? lines.body
    let remembered =
      preferences.string(forKey: Self.commentDestinationKey)
      .flatMap(ReviewCommentDestination.init) ?? .github
    draft.destination =
      destination ?? newReviewThread?.destination
      ?? (features?.commentAnchors == true ? remembered : .github)
    draft.headSha = reviewRevision.head
    draft.baseSha = reviewRevision.base
    if newReviewThread != draft { newReviewThread = draft }
  }

  /// Sends the new comment to the provider or to the agent, and remembers the choice.
  /// - Parameter destination: Where it goes.
  public func setNewReviewThreadDestination(_ destination: ReviewCommentDestination) {
    guard pendingEdit != .reviewComment, newReviewThread != nil else { return }
    newReviewThread?.destination = destination
    preferences.set(destination.rawValue, forKey: Self.commentDestinationKey)
  }

  /// The revision new comments go on: the one the patch on screen was read at.
  public var reviewRevision: (head: String?, base: String?) {
    let pullRequest = detail.value?.pullRequest
    return (
      files.value?.headSha ?? pullRequest?.headSha, files.value?.baseSha ?? pullRequest?.baseSha
    )
  }

  /// Whether the draft's lines were chosen at another revision than the one on screen.
  public var newReviewThreadIsStale: Bool {
    guard let draft = newReviewThread, draft.headSha != nil || draft.baseSha != nil else {
      return false
    }
    let revision = reviewRevision
    return draft.headSha != revision.head || draft.baseSha != revision.base
  }

  /// Keeps the new thread's text while it is written.
  /// - Parameter text: The comment.
  public func setNewReviewThreadBody(_ text: String) {
    if newReviewThread?.body != text { newReviewThread?.body = text }
  }

  /// Drops the new thread.
  public func cancelNewReviewThread() {
    guard pendingEdit != .reviewComment else { return }
    if newReviewThread != nil { newReviewThread = nil }
  }

  /// Posts the new thread at the revision on screen, to the provider or as a local comment for
  /// the agent.
  /// - Returns: Whether it was posted.
  @discardableResult
  public func startReviewThread() async -> Bool {
    if newReviewThreadIsStale {
      editError = .InvalidState(
        message: "The pull request changed. Reselect the lines before posting.")
      return false
    }
    if newReviewThread?.destination == .agent { return await startLocalComment() }
    guard canPublishReviewComment, let url = openPullRequest, let draft = newReviewThread,
      let pullRequest = detail.value?.pullRequest, let head = pullRequest.headSha,
      let base = pullRequest.baseSha
    else { return false }
    let anchor = ReviewAnchor(
      path: draft.path, side: draft.side, line: draft.end,
      startLine: draft.start == draft.end ? nil : draft.start, headSha: head, baseSha: base)
    let thread = await edit(.reviewComment, evidence: .checkProvider) { core, session in
      try await core.createReviewThread(
        sessionId: session, prUrl: url, body: draft.body, anchor: anchor)
    }
    guard let thread, openPullRequest == url else { return false }
    if newReviewThread == draft { newReviewThread = nil }
    if var page = reviewThreads.value, page.headSha == head, page.baseSha == base {
      page.threads = Self.merging(page.threads, [thread])
      reviewThreads = .loaded(page)
    }
    return true
  }

  private func updateThread(_ threadID: String, _ change: (inout ReviewThread) -> Void) {
    guard var page = reviewThreads.value,
      let index = page.threads.firstIndex(where: { $0.id == threadID })
    else { return }
    change(&page.threads[index])
    reviewThreads = .loaded(page)
  }

  /// A first page, with what the previous read at the same revision paged in kept: older
  /// comments, replies the provider hasn't listed yet, and later pages of threads.
  static func reconcile(_ page: ReviewThreadsPage, previous: ReviewThreadsPage?)
    -> ReviewThreadsPage
  {
    guard let previous, previous.headSha == page.headSha, previous.baseSha == page.baseSha
    else { return page }
    if page.warning != nil, page.threads.isEmpty {
      var kept = previous
      kept.warning = page.warning
      return kept
    }
    var merged = page
    merged.threads = page.threads.map { thread in
      guard let old = previous.threads.first(where: { $0.id == thread.id }) else { return thread }
      var thread = thread
      thread.comments.comments = merging(old.comments.comments, thread.comments.comments)
      return thread
    }
    let first = Set(page.threads.map(\.id))
    let later = previous.threads.dropFirst(page.threads.count).filter { !first.contains($0.id) }
    if !later.isEmpty {
      merged.threads += later
      merged.hasMore = previous.hasMore
      merged.nextCursor = previous.nextCursor
    }
    return merged
  }

  /// `current` with `incoming` added, the incoming copy of an id winning.
  static func merging(_ current: [ReviewThread], _ incoming: [ReviewThread]) -> [ReviewThread] {
    var merged = current
    for thread in incoming {
      if let index = merged.firstIndex(where: { $0.id == thread.id }) {
        merged[index] = thread
      } else {
        merged.append(thread)
      }
    }
    return merged
  }

  /// Comments by id, oldest first (the web's `mergeReviewComments`).
  static func merging(_ current: [ReviewComment], _ incoming: [ReviewComment]) -> [ReviewComment] {
    var byID: [String: ReviewComment] = [:]
    var order: [String] = []
    for comment in current + incoming {
      if byID[comment.id] == nil { order.append(comment.id) }
      byID[comment.id] = comment
    }
    return order.compactMap { byID[$0] }.enumerated()
      .sorted { ($0.element.createdAt ?? "", $0.offset) < ($1.element.createdAt ?? "", $1.offset) }
      .map(\.element)
  }
}

extension SessionPanelStore {
  // MARK: - Pending Review

  private struct Receipt { let review: String? }

  /// Whether this host offers the viewer's pending-review read.
  public var offersPendingReview: Bool {
    usesHostPullRequests && servesPullRequestMethod("GetPendingReview")
      && detail.value?.provider?.lowercased() == "github"
  }

  private var reviewScope: String? {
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

  // MARK: - Local Comments

  // Local review comments: comments for the session's agent on lines of a pull request's diff,
  // as the web's `LocalReviewComment` keeps them. They are session comments carrying the diff's
  // coordinates (`/v1/info.comment_anchor_metadata`); a new one goes to the composer, which sends
  // it with the next message.
  /// Whether the server keeps a comment's place on a pull request's diff.
  public var offersLocalComments: Bool { features?.commentAnchors == true }

  /// The open pull request's local comments.
  public var openLocalComments: [LocalReviewComment] {
    guard let url = openPullRequest else { return [] }
    return (localComments.value ?? []).filter { $0.anchor.prUrl == url }
  }

  /// Whether a local comment was written at another revision than the patch on screen.
  /// - Parameter comment: The comment.
  /// - Returns: Whether it is from an earlier revision.
  public func isEarlier(_ comment: LocalReviewComment) -> Bool {
    let revision = reviewRevision
    return comment.anchor.headSha != revision.head || comment.anchor.baseSha != revision.base
  }

  /// Reads the session's local review comments; a failed re-read keeps what shows.
  public func loadLocalComments() async {
    await loadFeatures()
    guard offersLocalComments else { return }
    if localComments.value == nil { localComments = .loading }
    do {
      let comments = try await core.sessionReviewComments(sessionId: sessionID)
      if localComments != .loaded(comments) { localComments = .loaded(comments) }
    } catch {
      if localComments.value == nil { localComments = .failed(coreError(error)) }
    }
    revealLocalCommentIfReady()
  }

  /// Posts the new thread's draft as a local comment and attaches it to the composer.
  /// - Returns: Whether it was posted.
  private func startLocalComment() async -> Bool {
    guard let url = openPullRequest, let draft = newReviewThread else { return false }
    guard offersLocalComments else {
      editError = .InvalidState(
        message: "Agent comments require a newer server. Your draft is saved.")
      return false
    }
    let revision = reviewRevision
    guard let head = revision.head, let base = revision.base else { return false }
    let anchor = ReviewCommentAnchor(
      prUrl: url, side: draft.side, line: draft.end,
      startLine: draft.start == draft.end ? nil : draft.start, headSha: head, baseSha: base)
    let comment = await edit(.reviewComment) { core, session in
      try await core.addReviewComment(
        sessionId: session, path: draft.path, body: draft.body, anchor: anchor)
    }
    await loadLocalComments()
    guard let comment else { return false }
    if newReviewThread == draft { newReviewThread = nil }
    attachReviewComment?(comment)
    return true
  }

  /// Changes a local comment's text.
  /// - Parameters:
  ///   - id: The comment.
  ///   - body: The new text.
  /// - Returns: Whether it changed.
  @discardableResult
  public func editLocalComment(_ id: String, body: String) async -> Bool {
    let edited = await edit(.reviewComment) { core, session in
      try await core.updateSessionComment(
        sessionId: session, commentId: id, body: body, open: nil)
    }
    await loadLocalComments()
    return edited != nil
  }

  /// Deletes a local comment and takes it off the composer.
  /// - Parameter id: The comment.
  /// - Returns: Whether it was deleted.
  @discardableResult
  public func deleteLocalComment(_ id: String) async -> Bool {
    let deleted: Void? = await edit(.reviewComment) { core, session in
      try await core.deleteSessionComment(sessionId: session, commentId: id)
    }
    guard deleted != nil else { return false }
    detachReviewComment?(id)
    await loadLocalComments()
    return true
  }

  /// Shows `comment` in its pull request's Changes tab: the PR opens, filters that would hide
  /// the file clear, and the diff scrolls to the comment once it is read.
  /// - Parameter comment: The comment.
  public func revealLocalComment(_ comment: LocalReviewComment) async {
    localCommentTarget = comment
    opensChangesTab = true
    if openPullRequest != comment.anchor.prUrl {
      await showPullRequest(comment.anchor.prUrl)
    }
    updateChangesView { view in
      view.mode = .changes
      view.sinceSha = nil
      view.pathFilter = ""
      view.hideViewed = false
    }
    await loadLocalComments()
  }

  /// The detail switched to its Changes tab as ``opensChangesTab`` asked.
  public func changesTabOpened() {
    if opensChangesTab { opensChangesTab = false }
  }

  /// Once the target comment's PR and comments are read, shows it, or says it is gone.
  func revealLocalCommentIfReady() {
    guard let target = localCommentTarget, openPullRequest == target.anchor.prUrl,
      localComments.value != nil, files.value != nil
    else { return }
    localCommentTarget = nil
    guard let comment = openLocalComments.first(where: { $0.id == target.id }) else {
      editError = .InvalidState(message: "This review comment is no longer available.")
      return
    }
    let path = comment.path
    if isEarlier(comment) { setEarlierCommentsShown(path, true) }
    reveal(path)
    let side: DiffLineAnchor.Side = comment.anchor.side == .left ? .old : .new
    scroll(to: .line(path: path, side: side, line: comment.anchor.line))
  }

  // MARK: - Review Submission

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

// MARK: - Publications

/// The comment, body and provider rights shown when a user opens its controls.
public struct PublishedCommentTarget: Equatable {
  /// The account, session and pull request that supplied these rights.
  public let scope: String
  /// The review thread, or nil for a top-level comment.
  public let thread: String?
  /// The provider's comment identity and reported permissions.
  public let rights: CommentPublication
  /// The Markdown the viewer saw before editing.
  public let body: String
}

/// An action the provider allows on a particular conversation.
public enum ThreadResolution: Equatable, Sendable {
  /// Mark this conversation resolved.
  case resolve
  /// Reopen this conversation.
  case reopen
}

extension SessionPanelStore {
  var publicationScope: String? {
    guard usesHostPullRequests, let info = detail.value, info.provider == "github",
      let pullRequest = info.pullRequest, pullRequest.url == openPullRequest,
      let key = writeKey(pullRequest.url)
    else { return nil }
    return key + ":" + (info.selectedAccount ?? "")
  }

  /// Looks up the exact comment the native panel rendered using its provider-issued identifier.
  public func publishedComment(thread: String?, id: String) -> PublishedCommentTarget? {
    guard let scope = publicationScope else { return nil }
    if let thread {
      guard threadReadScope == scope,
        let row = reviewThreads.value?.threads.first(where: { $0.id == thread })?.comments.comments
          .first(where: { $0.id == id && !$0.minimized }), let rights = row.publication
      else { return nil }
      return PublishedCommentTarget(scope: scope, thread: thread, rights: rights, body: row.body)
    }
    guard let row = detail.value?.pullRequest?.comments.first(where: { $0.url == id }),
      let rights = row.publication
    else { return nil }
    return PublishedCommentTarget(scope: scope, thread: nil, rights: rights, body: row.body)
  }

  /// Returns the opposite state only if the provider explicitly granted that transition.
  public func resolutionAction(_ id: String) -> ThreadResolution? {
    guard let scope = publicationScope, scope == threadReadScope,
      servesPullRequestMethod("SetReviewThreadResolved"),
      let thread = reviewThreads.value?.threads.first(where: { $0.id == id }),
      thread.canChangeResolution
    else { return nil }
    return thread.resolved ? .reopen : .resolve
  }

  /// Resolves or reopens the displayed conversation once.
  @discardableResult public func setThreadResolution(_ resolved: Bool, thread: String) async -> Bool
  {
    await sendPublication(
      .resolution(thread: thread, resolved: resolved),
      evidence: .resolution(thread: thread, resolved: resolved), inline: true
    ) {
      self.resolutionAction(thread) == (resolved ? .resolve : .reopen)
    }
  }

  /// Changes the user's published comment only while its original text and permission still match.
  @discardableResult public func editPublishedComment(
    _ target: PublishedCommentTarget, id: String, body: String
  ) async -> Bool {
    let number = target.rights.number
    return await sendPublication(
      .edit(inline: target.thread != nil, number: number, original: target.body, body: body),
      evidence: .edit(
        thread: target.thread, number: number, bodyDigest: PullRequestWriteEvidence.digest(body)),
      inline: target.thread != nil
    ) {
      self.servesPullRequestMethod("EditComment") && target.rights.canEdit
        && !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        && self.publishedComment(thread: target.thread, id: id) == target
    }
  }

  /// Removes the specific comment the user confirmed.
  @discardableResult public func deletePublishedComment(
    _ target: PublishedCommentTarget, id: String
  ) async -> Bool {
    let number = target.rights.number
    return await sendPublication(
      .delete(inline: target.thread != nil, number: number),
      evidence: .delete(thread: target.thread, number: number), inline: target.thread != nil
    ) {
      self.servesPullRequestMethod("DeleteComment") && target.rights.canDelete
        && self.publishedComment(thread: target.thread, id: id) == target
    }
  }

  /// Sets a reaction without turning a stale remove into an add.
  @discardableResult public func reactToPublishedComment(
    _ target: PublishedCommentTarget, id: String, content: String, add: Bool
  ) async -> Bool {
    let number = target.rights.number
    return await sendPublication(
      .react(inline: target.thread != nil, number: number, content: content, add: add),
      evidence: .reaction(thread: target.thread, number: number, content: content, added: add),
      inline: target.thread != nil
    ) {
      let reacted = target.rights.reactions.first { $0.content == content }?.viewerReacted ?? false
      return add != reacted && target.rights.canReact
        && self.servesPullRequestMethod(add ? "AddReaction" : "RemoveReaction")
        && self.publishedComment(thread: target.thread, id: id) == target
    }
  }

  private func sendPublication(
    _ change: PublishedPullRequestChange, evidence: PullRequestPublicationEvidence?, inline: Bool,
    valid: @MainActor () -> Bool
  ) async -> Bool {
    guard let scope = publicationScope, let url = openPullRequest, valid() else { return false }
    let confirm =
      evidence.map {
        PullRequestWriteEvidence.publication(account: detail.value?.selectedAccount, change: $0)
      } ?? .checkProvider
    let sent: Void? = await edit(.reviewComment, evidence: confirm) { core, session in
      guard self.publicationScope == scope, valid() else {
        throw CoreError.InvalidState(
          message: "The pull request changed. Check it again before continuing.")
      }
      try await core.publishPullRequestChange(sessionId: session, prUrl: url, change: change)
    }
    if scope == publicationScope {
      if inline { await loadReviewThreads() } else { await reloadDetail() }
    }
    return sent != nil
  }
}

// MARK: - PendingDraftRecovery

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

  private func saveRecovery(_ draft: PendingDraftRecovery, scope: String) -> Bool {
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

  private func clearRecovery(matching draft: PendingDraftRecovery, scope: String) {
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

// MARK: - PullRequestPublicationEvidence

/// Evidence identifying the provider change independently of a network acknowledgement.
enum PullRequestPublicationEvidence: Equatable, Codable {
  case autoMerge(head: String, method: String)
  case resolution(thread: String, resolved: Bool)
  case edit(thread: String?, number: UInt64, bodyDigest: String)
  case delete(thread: String?, number: UInt64)
  case reaction(thread: String?, number: UInt64, content: String, added: Bool)

  func confirmed(by detail: PullRequestDetail) -> Bool {
    if case .autoMerge(let head, let method) = self {
      return detail.headSha == head && detail.autoMergeMethod?.lowercased() == method
    }
    return matches(
      thread: nil,
      comments: detail.comments.compactMap { comment in
        comment.publication.map { ($0, comment.body) }
      }, complete: !detail.commentsPartial && detail.comments.allSatisfy { $0.publication != nil })
  }

  func confirmed(by page: ReviewThreadsPage) -> Bool {
    if case .resolution(let id, let resolved) = self {
      return page.threads.contains { $0.id == id && $0.resolved == resolved }
    }
    return page.threads.contains { thread in
      matches(
        thread: thread.id,
        comments: thread.comments.comments.compactMap { comment in
          comment.publication.map { ($0, comment.body) }
        },
        complete: !thread.comments.hasMore && thread.comments.warning == nil
          && thread.comments.comments.allSatisfy { $0.publication != nil })
    }
  }

  private func matches(thread: String?, comments: [(CommentPublication, String)], complete: Bool)
    -> Bool
  {
    switch self {
    case .edit(let id, let number, let digest) where id == thread:
      return comments.contains {
        $0.0.number == number && PullRequestWriteEvidence.digest($0.1) == digest
      }
    case .delete(let id, let number) where id == thread:
      return complete && !comments.contains { $0.0.number == number }
    case .reaction(let id, let number, let content, let added) where id == thread:
      guard let target = comments.first(where: { $0.0.number == number })?.0, target.canReact else {
        return false
      }
      return (target.reactions.first { $0.content == content }?.viewerReacted ?? false) == added
    default: return false
    }
  }
}
