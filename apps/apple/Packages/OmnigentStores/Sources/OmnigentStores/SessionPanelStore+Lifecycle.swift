import Foundation
public import OmnigentCoreFFI

extension SessionPanelStore {
  /// The current authenticated session offers a GitHub lifecycle action or stack read.
  private var hasLifecycleHost: Bool {
    usesHostPullRequests && detail.value?.provider == "github"
  }

  /// Lifecycle transitions appropriate to the exact pull request and the methods its host serves.
  public var offeredLifecycleChanges: [PullRequestLifecycleChange] {
    guard hasLifecycleHost, let status = detail.value?.pullRequest?.status else { return [] }
    switch status {
    case .open, .draft:
      var choices: [PullRequestLifecycleChange] = []
      if servesPullRequestMethod("SetPullRequestDraft") {
        choices.append(status == .draft ? .markReady : .makeDraft)
      }
      if servesPullRequestMethod("SetPullRequestState") { choices.append(.close) }
      return choices
    case .closed: return servesPullRequestMethod("SetPullRequestState") ? [.reopen] : []
    case .merged, .unknown: return []
    }
  }

  /// Sends the chosen transition once through the route on which it was offered.
  @discardableResult public func changeLifecycle(
    _ change: PullRequestLifecycleChange, on url: String
  ) async -> Bool {
    guard openPullRequest == url, offeredLifecycleChanges.contains(change) else { return false }
    let evidence: PullRequestWriteEvidence =
      switch change {
      case .close: .openState(open: false)
      case .reopen: .openState(open: true)
      case .makeDraft: .draftState(draft: true)
      case .markReady: .draftState(draft: false)
      }
    let changed: Void? = await edit(.lifecycle, evidence: evidence) { core, session in
      guard self.openPullRequest == url, self.offeredLifecycleChanges.contains(change) else {
        throw CoreError.InvalidState(
          message: "The pull request changed. Refresh before continuing.")
      }
      try await core.changePullRequestLifecycle(sessionId: session, prUrl: url, change: change)
    }
    if changed != nil, openPullRequest == url {
      await reloadDetail()
      await reloadPullRequests()
      if pullRequestStack.value != nil { await refreshPullRequestStack() }
    }
    return changed != nil
  }

  /// The host can read native or branch-derived stack members.
  public var offersPullRequestStack: Bool {
    hasLifecycleHost
      && (servesPullRequestMethod("GetPullRequestNativeStack")
        || servesPullRequestMethod("GetPullRequestStack"))
  }

  /// Identifies this stack read across changes of server, viewer, session, PR and provider account.
  public var stackScope: String? {
    guard offersPullRequestStack, let url = openPullRequest, let key = writeKey(url) else {
      return nil
    }
    return key + ":" + (detail.value?.selectedAccount ?? "")
  }

  /// Stack members can only be shown under the account that read them.
  public var pullRequestStack: CreationLoad<PullRequestStack?> {
    guard let scope = stackScope, readStackScope == scope else { return .idle }
    return readStack
  }

  func loadStackIfNeeded() async {
    if offersPullRequestStack, pullRequestStack == .idle { await refreshPullRequestStack() }
  }

  /// Reads native positions first, then branch relationships if the provider has no native stack.
  public func refreshPullRequestStack() async {
    guard let url = openPullRequest, let scope = stackScope else { return }
    stackReadGeneration += 1
    let generation = stackReadGeneration
    if pullRequestStack.value == nil { readStack = .loading }
    readStackScope = scope
    do {
      var stack: PullRequestStack?
      if servesPullRequestMethod("GetPullRequestNativeStack") {
        stack = try await core.pullRequestStack(sessionId: sessionID, prUrl: url, native: true)
        guard generation == stackReadGeneration, stackScope == scope else { return }
        confirmedStackScope = scope
        stackMergesOnProvider = stack != nil
      }
      if stack == nil, servesPullRequestMethod("GetPullRequestStack") {
        stack = try await core.pullRequestStack(sessionId: sessionID, prUrl: url, native: false)
      }
      guard generation == stackReadGeneration, stackScope == scope else { return }
      if readStack != .loaded(stack) { readStack = .loaded(stack) }
    } catch {
      guard generation == stackReadGeneration, stackScope == scope else { return }
      readStack = .failed(coreError(error))
    }
  }
}
