public import OmnigentCoreFFI

extension SessionPanelStore {
  private var queueScope: String? {
    guard usesHostPullRequests, servesPullRequestMethod("GetMergeQueue"),
      let info = detail.value, info.provider == "github", let pullRequest = info.pullRequest,
      pullRequest.status == .open, pullRequest.autoMergeMethod == nil,
      pullRequest.url == openPullRequest,
      let key = writeKey(pullRequest.url)
    else { return nil }
    return key + ":" + (info.selectedAccount ?? "") + ":" + (pullRequest.headSha ?? "")
  }

  /// Membership as read for the active session, account and head revision.
  public var mergeQueue: CreationLoad<PullRequestMergeQueue> {
    guard let scope = queueScope, scope == queueReadScope else { return .idle }
    return queueRead
  }

  /// A served queue must finish checking the branch before direct merge can be offered.
  public var replacesDirectMerge: Bool {
    providerHandlesStackMerge
      || (queueScope != nil
        && (mergeQueue.value?.enabled != false || mergeQueue.value?.queued == true))
  }

  /// The exact revision eligible for an enqueue confirmation.
  public var enqueueHead: String? {
    guard !providerHandlesStackMerge, servesPullRequestMethod("EnqueuePullRequest"),
      mergeQueue.value?.enabled == true,
      mergeQueue.value?.queued == false, let pullRequest = detail.value?.pullRequest,
      let head = pullRequest.headSha,
      !head.isEmpty, mergeQueue.value?.headSha == head,
      ["CLEAN", "UNSTABLE", "HAS_HOOKS"].contains(pullRequest.mergeStateStatus?.uppercased() ?? "")
    else { return nil }
    return head
  }

  /// The host reports current membership and grants this caller permission to remove it.
  public var canLeaveMergeQueue: Bool {
    !providerHandlesStackMerge && mergeQueue.value?.queued == true
      && servesPullRequestMethod("DequeuePullRequest")
  }

  /// Refreshes the current membership, settling only an exact read begun after an uncertain change.
  public func refreshMergeQueue() async {
    guard let scope = queueScope, let url = openPullRequest else { return }
    queueGeneration += 1
    let generation = queueGeneration
    let token = writeToCheck(for: url)
    if mergeQueue.value == nil { queueRead = .loading }
    queueReadScope = scope
    do {
      let result = try await core.pullRequestMergeQueue(sessionId: sessionID, prUrl: url)
      guard queueGeneration == generation, queueScope == scope else { return }
      if queueRead != .loaded(result) { queueRead = .loaded(result) }
      if let token, let key = writeKey(url) {
        writeHolds.reconcile(key, token: token, with: result)
        if !writeHolds.held(key) { dismissEditError() }
      }
    } catch {
      guard queueGeneration == generation, queueScope == scope else { return }
      if queueRead.value == nil { queueRead = .failed(coreError(error)) }
    }
  }

  /// Changes queue membership once, scoped to the exact PR and head that the user confirmed.
  @discardableResult public func changeMergeQueue(on url: String, addingHead: String?) async -> Bool
  {
    guard url == openPullRequest, let scope = queueScope, permitsQueueChange(addingHead) else {
      return false
    }
    let receipt = await edit(
      .merge, evidence: .queueMembership(queued: addingHead != nil, head: addingHead)
    ) { core, session in
      guard self.queueScope == scope, self.permitsQueueChange(addingHead) else {
        throw CoreError.InvalidState(message: "The pull request changed. Check the queue again.")
      }
      return try await core.changePullRequestQueue(
        sessionId: session, prUrl: url, enqueueHead: addingHead)
    }
    guard scope == queueScope else { return receipt != nil }
    if let receipt {
      queueGeneration += 1
      queueRead = .loaded(receipt)
    } else {
      await refreshMergeQueue()
    }
    return receipt != nil
  }

  private func permitsQueueChange(_ head: String?) -> Bool {
    if let head { return head == enqueueHead }
    return canLeaveMergeQueue
  }
}
