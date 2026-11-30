import Foundation
import Observation
public import OmnigentCoreFFI
import OmnigentWorkspaceUI

/// How the user ordered the PR list.
public enum PullRequestListOrder: Hashable, Sendable {
  /// The session's association order.
  case session
  /// Most changed lines first.
  case diff
  /// Most recently updated first.
  case updated
}

/// A branch selection lasts across windows during the current run under the same viewer and host.
@Observable final class BranchPullRequestChoices {
  enum Selection {
    case none
    case pullRequest(String)
  }
  static let shared = BranchPullRequestChoices()
  var values: [String: Selection] = [:]
}

extension SessionPanelStore {
  private var listScope: String? {
    guard usesHostPullRequests else { return nil }
    return writeKey("list")
  }

  /// The checked-out branch and candidates are visible only to the viewer who read them.
  public var currentBranch: String? { observedListScope == listScope ? discoveredBranch : nil }
  /// Current candidates or a failure retryable from the list.
  public var branchCandidates: CreationLoad<BranchPullRequests> {
    guard listScope != nil, listScope == observedListScope else { return .idle }
    return discoveredPulls
  }

  /// The session, account and branch for which a choice was offered.
  public var branchChoiceScope: String? {
    guard let key = listScope, let branch = currentBranch else { return nil }
    return [key, branch, branchReader ?? ""].map { "\($0.utf8.count):\($0)" }.joined()
  }

  /// An explicit choice of none is retained until the user changes their mind.
  public var declinedBranchCandidates: Bool {
    guard let key = branchChoiceScope,
      case .some(.none) = BranchPullRequestChoices.shared.values[key]
    else { return false }
    return true
  }

  /// The unique authoritative match, or the candidate selected by the user for this branch.
  public var chosenBranchPullRequest: DiscoveredPullRequest? {
    guard let result = branchCandidates.value, let key = branchChoiceScope else { return nil }
    if let choice = BranchPullRequestChoices.shared.values[key] {
      switch choice {
      case .none: return nil
      case .pullRequest(let url):
        if let row = result.candidates.first(where: { $0.url == url }) { return row }
      }
    }
    return result.candidates.count == 1 && !result.hasMore ? result.candidates.first : nil
  }

  /// Selects a visible candidate or explicitly says this branch has none of them.
  public func chooseBranchPullRequest(_ url: String?) {
    guard let key = branchChoiceScope else { return }
    if let url {
      guard branchCandidates.value?.candidates.contains(where: { $0.url == url }) == true else {
        return
      }
      BranchPullRequestChoices.shared.values[key] = .pullRequest(url)
    } else {
      BranchPullRequestChoices.shared.values[key] = BranchPullRequestChoices.Selection.none
    }
  }

  /// Removes the temporary choice so the branch candidates can be chosen again.
  public func forgetBranchChoice() {
    if let key = branchChoiceScope {
      BranchPullRequestChoices.shared.values.removeValue(forKey: key)
    }
  }

  /// The stored list, with the host's confirmed branch in place of any inferred association.
  public var displayedPullRequests: CreationLoad<SessionPullRequests> {
    guard var list = pullRequests.value else { return pullRequests }
    if branchCandidates.value != nil {
      list.pullRequests.removeAll { $0.relationship == "inferred" }
      if let row = chosenBranchPullRequest, let url = URL(string: row.url),
        !list.pullRequests.contains(where: { $0.url == row.url })
      {
        let repository = url.pathComponents.dropFirst().prefix(2).joined(separator: "/")
        list.pullRequests.insert(
          SessionPullRequest(
            url: row.url, host: url.host ?? "", repository: repository, number: row.number,
            title: row.title, relationship: "inferred", providerName: "GitHub", status: row.status,
            stateCheckedAt: nil, provider: "github"), at: 0)
      }
    }
    if listOrder != .session { list.pullRequests = sortedPullRequests(list.pullRequests) }
    return .loaded(list)
  }

  /// Looks up the current branch only on a capable host. Failed reads preserve established associations.
  func refreshBranchCandidates() async {
    guard let scope = writeKey("list"), reportedHostAvailability != .offline,
      servesPullRequestMethod("GetPullRequest")
    else { return }
    let discoverBranches = listScope != nil && servesPullRequestMethod("ListBranchPullRequests")
    branchGeneration += 1
    let generation = branchGeneration
    var readOverview = false
    do {
      let info = try await core.pullRequestInfo(sessionId: sessionID, prUrl: nil)
      guard generation == branchGeneration, scope == writeKey("list") else { return }
      readOverview = true
      baseRemoteScope = scope
      workspaceBaseChoices = info.baseRemotes
      guard discoverBranches else { return }
      try await readBranchCandidates(info, scope: scope, generation: generation)
    } catch {
      guard generation == branchGeneration, scope == writeKey("list") else { return }
      if !readOverview && !coreError(error).isConnectivityProblem { workspaceBaseChoices = [] }
      guard discoverBranches else { return }
      observedListScope = scope
      if discoveredPulls.value == nil { discoveredPulls = .failed(coreError(error)) }
    }
  }

  private func readBranchCandidates(_ info: PullRequestInfo, scope: String, generation: Int)
    async throws
  {
    if currentBranch != info.branch || branchReader != info.selectedAccount {
      discoveredPulls = .idle
    }
    observedListScope = scope
    guard info.provider == "github" else {
      discoveredBranch = nil
      discoveredPulls = .idle
      return
    }
    discoveredBranch = info.branch
    branchReader = info.selectedAccount
    guard let branch = info.branch, !branch.isEmpty else { return }
    let result = try await core.branchPullRequests(sessionId: sessionID, branch: branch)
    guard generation == branchGeneration, scope == listScope else { return }
    if discoveredPulls != .loaded(result) { discoveredPulls = .loaded(result) }
  }

  /// Workspace remotes offered by the currently connected viewer's host.
  public var workspaceBaseRemotes: [PullRequestBaseRemote] {
    guard let scope = baseRemoteScope, scope == writeKey("list"),
      offersPullRequests, servesPullRequestMethod("GetPullRequest"),
      reportedHostAvailability != .offline, workspaceBaseChoices.count > 1
    else { return [] }
    return workspaceBaseChoices
  }

  /// Sets the checkout's base. A fresh host read reconciles a lost acknowledgement.
  public func setBaseRemote(_ remote: PullRequestBaseRemote) async {
    guard let scope = baseRemoteScope, workspaceBaseRemotes.contains(remote), !remote.selected,
      pendingEdit == nil
    else { return }
    let result = await edit(.baseRemote) { core, session in
      try await core.setPullRequestBaseRemote(
        sessionId: session, remote: remote.name, repository: remote.repository)
    }
    guard writeKey("list") == scope else { return }
    if let result {
      workspaceBaseChoices = result.baseRemotes
      referenceInfo = result
    }
    await reloadPullRequests()
  }

  /// Resolves a full link, or a number relative to the host's current repository, without linking it.
  public func findPullRequest(_ text: String) async throws -> DiscoveredPullRequest {
    guard listScope != nil, servesPullRequestMethod("LookupPullRequest") else {
      throw CoreError.InvalidState(message: "This host cannot look up pull requests.")
    }
    let scope = listScope
    var link = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if let number = UInt64(link.trimmingCharacters(in: CharacterSet(charactersIn: "#"))), number > 0
    {
      let info = try await core.pullRequestInfo(sessionId: sessionID, prUrl: nil)
      guard let repo = info.repository, let host = info.workspaceHost, !host.isEmpty else {
        throw CoreError.InvalidState(message: "Enter a full pull request URL for this repository.")
      }
      link = "https://\(host)/\(repo)/pull/\(number)"
    }
    let result = try await core.lookupPullRequest(sessionId: sessionID, prUrl: link)
    guard listScope == scope else {
      throw CoreError.InvalidState(message: "The selected server or viewer changed.")
    }
    return result
  }
}
