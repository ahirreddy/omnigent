import Foundation
import OmnigentCoreFFI

/// The reviewer's choice of base for the Changes tab of a stacked pull request.
nonisolated public enum PullRequestStackDiffChoice: String, CaseIterable, Sendable {
  /// Follow the connected app’s policy.
  case automatic
  /// Compare with the previous pull request in this stack.
  case previous
  /// Show the complete pull request.
  case all

  /// The label shown in the diff base picker.
  public var title: String {
    switch self {
    case .automatic: "Automatic"
    case .previous: "This PR only"
    case .all: "All changes"
    }
  }
}

/// The exact provider revision on which a previous-member comparison depends.
nonisolated public struct PullRequestStackDiffBasis: Equatable, Hashable, Sendable {
  let scope: String
  let url: String
  let head: String
  let base: String
  let body: String
  /// Repository and commit of the previous pull request's head.
  public let parentRepository: String?
  /// The previous member’s commit.
  public let parentHead: String
  /// The pull request shown in the base menu.
  public let parentNumber: UInt64
  let parentOpen: Bool
  let baseIsParent: Bool
}

extension SessionPanelStore {
  /// The preceding provider-ordered stack member, when the order and both revisions are known.
  public var stackDiffBasis: PullRequestStackDiffBasis? {
    guard servesPullRequestMethod("ComparePullRequestRange"), let scope = stackScope,
      let pullRequest = detail.value?.pullRequest, pullRequest.url == openPullRequest,
      let head = pullRequest.headSha, !head.isEmpty, let base = pullRequest.baseSha, !base.isEmpty,
      case .loaded(let stack?) = pullRequestStack, stack.native, !stack.partial,
      let index = stack.members.firstIndex(where: { $0.url == pullRequest.url }), index > 0,
      stack.members[index].headSha == head
    else { return nil }
    let parent = stack.members[index - 1]
    guard let parentHead = parent.headSha else { return nil }
    let sameBranch = pullRequest.baseRef != nil && pullRequest.baseRef == parent.head
    let sameRepo =
      parent.headRepository?.lowercased() == detail.value?.repository?.lowercased()
      && parent.headRepository != nil
    return PullRequestStackDiffBasis(
      scope: scope, url: pullRequest.url, head: head, base: base,
      body: pullRequest.body ?? "", parentRepository: parent.headRepository, parentHead: parentHead,
      parentNumber: parent.number, parentOpen: parent.status == .open || parent.status == .draft,
      baseIsParent: sameBranch && sameRepo)
  }

  private static let stackChoicesKey = "omnigent.pullRequest.stackDiffBases.v1"
  private var stackChoiceKey: String? {
    guard let viewer = viewedScope?(), let pullRequest = openPullRequest else { return nil }
    return PullRequestWriteHolds.key(scope: viewer, sessionID: "", url: pullRequest)
  }

  /// The saved choice on this device, scoped to the signed-in viewer and PR.
  public var stackDiffChoice: PullRequestStackDiffChoice {
    _ = stackChoiceRevision
    guard let key = stackChoiceKey,
      let rows = preferences.array(forKey: Self.stackChoicesKey) as? [[String: String]],
      let raw = rows.first(where: { $0["key"] == key })?["choice"]
    else { return .automatic }
    return PullRequestStackDiffChoice(rawValue: raw) ?? .automatic
  }

  /// Selects a base and returns to the PR’s Changes tab.
  public func chooseStackDiff(_ choice: PullRequestStackDiffChoice) {
    guard let key = stackChoiceKey, stackDiffBasis != nil else { return }
    var rows = preferences.array(forKey: Self.stackChoicesKey) as? [[String: String]] ?? []
    rows.removeAll { $0["key"] == key }
    if choice != .automatic { rows.insert(["key": key, "choice": choice.rawValue], at: 0) }
    preferences.set(Array(rows.prefix(200)), forKey: Self.stackChoicesKey)
    stackChoiceRevision += 1
    setCommitsShown(false)
    setSinceSha(nil)
    opensChangesTab = true
  }

  /// A comparison can be requested when the user is looking at the full PR’s changes.
  public var desiredStackDiff: PullRequestStackDiffBasis? {
    guard changesMode == .changes, sinceSha == nil, let basis = stackDiffBasis else { return nil }
    switch stackDiffChoice {
    case .all: return nil
    case .automatic: return automaticStackDiff() && !basis.baseIsParent ? basis : nil
    case .previous: return basis
    }
  }

  /// A previous comparison for this PR was invalidated by a revision or stack edit.
  public var staleStackDiff: Bool {
    guard let wanted = desiredStackDiff, wanted.parentOpen, let previous = comparedStackBasis,
      wanted.scope == previous.scope
    else { return false }
    return wanted != previous && comparedStackPatch.value != nil
  }

  /// The read-only diff to display. A failed comparison falls back to the ordinary PR diff.
  public var activeStackPatch: CreationLoad<PullRequestFiles>? {
    guard let basis = desiredStackDiff, basis.parentOpen else { return nil }
    if comparedStackBasis != basis { return .loading }
    if comparedStackPatch.error != nil || comparedStackPatch.value?.unavailable != nil {
      return nil
    }
    return comparedStackPatch
  }

  /// What happened to an explicit request to compare with the parent.
  public var stackDiffNotice: String? {
    guard let basis = desiredStackDiff else { return nil }
    if staleStackDiff { return "This stack changed since it was compared." }
    guard stackDiffChoice == .previous else { return nil }
    let parent = "#\(basis.parentNumber)"
    if !basis.parentOpen { return "\(parent) was closed. Showing all changes." }
    guard comparedStackBasis == basis else { return nil }
    if let message = comparedStackPatch.error?.message ?? comparedStackPatch.value?.unavailable {
      if message.localizedCaseInsensitiveContains("not part of the selected pull request") {
        return "\(parent) changed after this PR was pushed. Showing all changes."
      }
      if message.localizedCaseInsensitiveContains("pull request changed") {
        return "This stack changed since it was compared. Reload to compare the new revision."
      }
      return "Couldn’t compare this PR with \(parent). Showing all changes."
    }
    return nil
  }

  /// Reads the parent-to-child patch through the host, then checks the viewer and both revisions again.
  public func loadStackDiff(reload: Bool = false) async {
    if reload {
      await reloadDetail()
      await refreshPullRequestStack()
    }
    guard let basis = desiredStackDiff, basis.parentOpen else { return }
    if !reload, staleStackDiff || comparedStackBasis == basis && comparedStackPatch != .idle {
      return
    }
    comparingStackGeneration += 1
    let generation = comparingStackGeneration
    comparedStackBasis = basis
    comparedStackPatch = .loading
    let result: CreationLoad<PullRequestFiles>
    do {
      let patch = try await core.pullRequestCompareDiff(
        sessionId: sessionID, prUrl: basis.url,
        fromSha: basis.parentHead, headSha: basis.head)
      if let answer = patch.headSha, answer != basis.head {
        throw CoreError.InvalidState(message: "The pull request changed during comparison.")
      }
      result = PullRequestFiles.parsing(patch, failure: PullRequestFiles.unreadableCommit)
    } catch {
      result = .failed(coreError(error))
    }
    guard generation == comparingStackGeneration, comparedStackBasis == basis else { return }
    guard desiredStackDiff == basis else {
      comparedStackBasis = nil
      comparedStackPatch = .idle
      return
    }
    comparedStackPatch = result
  }
}
