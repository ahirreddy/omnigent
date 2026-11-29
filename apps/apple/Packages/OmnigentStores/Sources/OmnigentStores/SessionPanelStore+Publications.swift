import Foundation
public import OmnigentCoreFFI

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

  func sendPublication(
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
