import CryptoKit
import Foundation
import Observation
import OmnigentCoreFFI

extension PullRequestStatus {
  var isActive: Bool { self == .open || self == .draft }
}

enum PullRequestWriteEvidence: Codable, Equatable {
  case label(name: String, added: Bool)
  case reviewer(login: String, team: Bool, requested: Bool)
  case details(titleDigest: String?, bodyDigest: String?)
  case openState(open: Bool)
  case draftState(draft: Bool)
  case queueMembership(queued: Bool, head: String?)
  case merged
  case autoMergeDisabled
  case account(String)
  case startedReview(commit: String, account: String?)
  case editedDraft(review: String, comment: String, bodyDigest: String, account: String?)
  case deletedDraft(review: String, comment: String, account: String?)
  case publication(account: String?, change: PullRequestPublicationEvidence)
  case checkProvider

  static func digest(_ text: String) -> String {
    Data(SHA256.hash(data: Data(text.utf8))).base64EncodedString()
  }

  func confirmed(by info: PullRequestInfo, url: String) -> Bool {
    guard let pullRequest = info.pullRequest, pullRequest.url == url else { return false }
    switch self {
    case .label(let name, let added):
      return pullRequest.labels.map { $0.contains { $0.name == name } == added } ?? false
    case .reviewer(let login, let team, let requested):
      return Self.reviewerMatches(pullRequest, login: login, team: team, requested: requested)
    case .details(let title, let body):
      return (title == nil || title == Self.digest(pullRequest.title))
        && (body == nil || body == Self.digest(pullRequest.body ?? ""))
    case .openState, .draftState, .merged, .autoMergeDisabled: return lifecycleMatches(pullRequest)
    case .account(let login): return info.selectedAccount == login
    case .publication(let account, let change):
      return account == info.selectedAccount && change.confirmed(by: pullRequest)
    case .startedReview, .editedDraft, .deletedDraft, .queueMembership, .checkProvider: return false
    }
  }
  private func lifecycleMatches(_ pullRequest: PullRequestDetail) -> Bool {
    switch self {
    case .openState(let open):
      return open ? pullRequest.status.isActive : pullRequest.status == .closed
    case .draftState(let draft):
      return pullRequest.status == (draft ? .draft : .open)
    case .merged: return pullRequest.status == .merged
    case .autoMergeDisabled:
      return pullRequest.reportsMergeState && pullRequest.autoMergeMethod == nil
    default: return false
    }
  }

  private static func reviewerMatches(
    _ pullRequest: PullRequestDetail, login: String, team: Bool, requested: Bool
  ) -> Bool {
    pullRequest.reviewers.map { reviewers in
      reviewers.contains { $0.login == login && ($0.kind == .team) == team && $0.state == .pending }
        == requested
    } ?? false
  }

  func confirmed(by page: PendingReviewPage, account: String?) -> Bool {
    guard let pending = page.review else { return false }
    switch self {
    case .startedReview(let commit, let owner):
      return owner == account && pending.commitOid == commit
    case .editedDraft(let review, let comment, let digest, let owner):
      return owner == account && pending.id == review
        && page.drafts.contains { $0.id == comment && Self.digest($0.body) == digest }
    case .deletedDraft(let review, let comment, let owner):
      return owner == account && pending.id == review && page.complete
        && !page.drafts.contains { $0.id == comment }
    default: return false
    }
  }

}

@Observable
final class PullRequestWriteHolds {
  struct Record: Codable {
    let token: UUID
    let evidence: PullRequestWriteEvidence
  }

  static let shared = PullRequestWriteHolds(defaults: .standard)
  private let defaults: UserDefaults
  private var revision = 0
  private var sending: Set<String> = []

  init(defaults: UserDefaults) { self.defaults = defaults }

  static func key(scope: PullRequestViewedScope, sessionID: String, url: String) -> String {
    let parts = [scope.server, scope.user, sessionID, url]
    let identity = parts.map { "\($0.utf8.count):\($0)" }.joined()
    return "omnigent.pullRequestPending." + PullRequestWriteEvidence.digest(identity)
  }

  func held(_ key: String) -> Bool {
    _ = revision
    return defaults.object(forKey: key) != nil
  }

  func canReview(_ key: String) -> Bool { held(key) && !sending.contains(key) }

  func begin(_ key: String, evidence: PullRequestWriteEvidence) throws -> UUID {
    guard !held(key) else {
      throw CoreError.InvalidState(message: "Check the earlier change before making another.")
    }
    let record = Record(token: UUID(), evidence: evidence)
    defaults.set(try JSONEncoder().encode(record), forKey: key)
    guard defaults.synchronize() else {
      defaults.removeObject(forKey: key)
      throw CoreError.InvalidState(message: "Couldn’t save this change on this device. Try again.")
    }
    sending.insert(key)
    revision += 1
    return record.token
  }

  func finish(_ key: String, token: UUID, uncertain: Bool) {
    guard read(key)?.token == token else { return }
    sending.remove(key)
    if uncertain { revision += 1 } else { clear(key) }
  }

  func readToken(_ key: String) -> UUID? { canReview(key) ? read(key)?.token : nil }

  func reconcile(_ key: String, token: UUID, url: String, with info: PullRequestInfo) {
    reconcile(key, token: token) { $0.confirmed(by: info, url: url) }
  }

  func reconcile(_ key: String, token: UUID, with page: PendingReviewPage, account: String?) {
    reconcile(key, token: token) { $0.confirmed(by: page, account: account) }
  }

  func reconcile(_ key: String, token: UUID, with queue: PullRequestMergeQueue) {
    reconcile(key, token: token) {
      guard case .queueMembership(let queued, let head) = $0 else { return false }
      return queue.queued == queued && (head == nil || queue.headSha == head)
    }
  }

  func reconcile(_ key: String, token: UUID, with page: ReviewThreadsPage, account: String?) {
    reconcile(key, token: token) {
      guard case .publication(let owner, let change) = $0 else { return false }
      return owner == account && change.confirmed(by: page)
    }
  }

  private func reconcile(
    _ key: String, token: UUID, if confirmed: (PullRequestWriteEvidence) -> Bool
  ) {
    guard canReview(key), let record = read(key), record.token == token, confirmed(record.evidence)
    else { return }
    clear(key)
  }

  func acknowledge(_ key: String) { if canReview(key) { clear(key) } }

  private func read(_ key: String) -> Record? { defaults.decodeJSON(Record.self, forKey: key) }

  private func clear(_ key: String) {
    defaults.removeObject(forKey: key)
    revision += 1
  }
}
