import Foundation
import OmnigentCoreFFI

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
