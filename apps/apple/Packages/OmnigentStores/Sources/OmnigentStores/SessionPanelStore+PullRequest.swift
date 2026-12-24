public import Foundation
public import OmnigentCoreFFI
public import OmnigentWorkspaceUI

/// A patch of the open pull request, parsed: the whole PR, one commit, or the changes since one.
nonisolated public struct PullRequestFiles: Equatable, Sendable {
  /// Each file's diff, in patch order.
  public var files: [OmnigentWorkspaceUI.FileDiff]
  /// Why the host cannot diff the PR.
  public var unavailable: String?
  /// The head the patch was read at, when the host names it.
  public var headSha: String?
  /// The base the patch was read at, when the host names it.
  public var baseSha: String?

  /// Creates the files.
  public init(
    files: [OmnigentWorkspaceUI.FileDiff], unavailable: String? = nil, headSha: String? = nil,
    baseSha: String? = nil
  ) {
    self.files = files
    self.unavailable = unavailable
    self.headSha = headSha
    self.baseSha = baseSha
  }

  /// The diff of `path`, by its current or old path.
  public func diff(for path: String) -> OmnigentWorkspaceUI.FileDiff? {
    files.first { $0.path == path } ?? files.first { $0.oldPath == path }
  }

  static func parse(_ patch: PullRequestPatch, failure: String) throws -> Self {
    do {
      return Self(
        files: try parseUnifiedDiff(patch: patch.patch), unavailable: patch.unavailable,
        headSha: patch.headSha, baseSha: patch.baseSha)
    } catch {
      throw CoreError.InvalidState(message: failure)
    }
  }

  static let unreadablePatch =
    "Couldn\u{2019}t read the PR diff. Refresh or open the PR on its provider."
  static let unreadableCommit =
    "Couldn\u{2019}t read this commit\u{2019}s diff. Refresh or open it on its provider."
}

/// A change to a pull request the panel makes.
nonisolated public enum PullRequestEdit: Equatable, Sendable {
  case link
  case unlink(url: String)
  case labels
  case reviewers
  case merge
  case autoMerge
  case comment
  case details
  case reviewComment
  case lifecycle
  case account
  case baseRemote
}

extension SessionPanelStore {
  /// Shows `url` in detail and reads it from the session's host.
  public func showPullRequest(_ url: String) async {
    await loadFeatures()
    if openPullRequest != url { resetOpenPullRequest(to: url) }
    await reloadDetail()
  }

  /// Back to the list of linked pull requests.
  public func showPullRequestList() {
    guard openPullRequest != nil else { return }
    resetOpenPullRequest(to: nil)
  }

  private func resetOpenPullRequest(to url: String?) {
    openPullRequest = url
    detail = url == nil ? .idle : .loading
    detailRefreshError = nil
    editError = nil
    if url != nil {
      repositoryLabels = .idle
      reviewCandidates = .idle
      mergeOptions = .idle
    }
    files = .idle
    changes = .idle
    filesHead = nil
    fileContext = [:]
    commits = .idle
    commitPatch = .idle
    commitPatchKey = nil
    failedHostReads = 0
    queueGeneration += 1
    queueReadScope = nil
    queueRead = .idle
    confirmedStackScope = nil
    stackReadGeneration += 1
    readStack = .idle
    readStackScope = nil
    privateReview = .idle
    privateReviewScope = nil
    reviewReadGeneration += 1
    reviewThreads = .idle
    newReviewThread = nil
    reviewReplies = [:]
    restartPolling()
  }

  /// Re-reads the open PR's detail and patch.
  public func reloadDetail(refreshingFiles: Bool = true) async {
    await readDetail(refreshingFiles: refreshingFiles)
    resumePollingIfRested()
  }

  private func readDetail(refreshingFiles: Bool) async {
    guard let url = openPullRequest else { return }
    detailGeneration += 1
    let current = detailGeneration
    let heldWrite = writeToCheck(for: url)
    let result: CreationLoad<PullRequestInfo> = await .fetch {
      try await core.pullRequestInfo(sessionId: sessionID, prUrl: url)
    }
    guard current == detailGeneration, openPullRequest == url else { return }
    observeHostRead(result)
    if let failure = result.error, usesHostPullRequests, detail.value != nil,
      failure.isHostOffline || failure.isConnectivityProblem
    {
      detailRefreshError = failure
      return
    }
    detailRefreshError = nil
    if detail != result { detail = result }
    if let heldWrite, let info = result.value {
      reconcilePullRequestWrite(heldWrite, with: info, url: url)
    }
    if let pullRequest = result.value?.pullRequest {
      setLive(pullRequest, for: url)
      async let queue: Void = refreshMergeQueue()
      await loadStackIfNeeded()
      if refreshingFiles || pendingReview == .idle { await refreshPendingReview() }
      await queue
      guard current == detailGeneration, openPullRequest == url else { return }
      let moved = files == .idle || filesHead != pullRequest.headSha
      if refreshingFiles || moved {
        await reloadFiles(url: url, pullRequest: pullRequest, generation: current)
      }
    }
  }

  private func reloadFiles(url: String, pullRequest: PullRequestDetail, generation current: Int)
    async
  {
    if files.value == nil { files = .loading }
    if changes.value == nil { changes = .loading }
    let base = pullRequest.baseSha
    let head = pullRequest.headSha
    async let patchRead: CreationLoad<PullRequestFiles> = .fetch {
      let patch = try await core.pullRequestPatch(
        sessionId: sessionID, prUrl: url, baseSha: base, headSha: head)
      return try PullRequestFiles.parse(patch, failure: PullRequestFiles.unreadablePatch)
    }
    async let listRead: CreationLoad<PullRequestChanges> = .fetch {
      try await core.pullRequestChanges(
        sessionId: sessionID, prUrl: url, baseSha: base, headSha: head)
    }
    let (patch, list) = await (patchRead, listRead)
    guard current == detailGeneration, openPullRequest == url else { return }
    let moved = filesHead != head
    if moved { fileContext = [:] }
    filesHead = head
    if files != patch { files = patch }
    if changes != list { changes = list }
    seedViewedCollapses()
    revealLocalCommentIfReady()
    if moved, commits.value != nil || changesMode != .changes { await loadCommits() }
  }

  /// Reads each open linked PR's live condition (checks, conflicts) for the composer's chip.
  @discardableResult
  public func refreshLiveConditions() async -> Bool {
    guard let linked = pullRequests.value?.pullRequests else { return false }
    let open = linked.filter { pullRequest in
      pullRequest.status != .merged && pullRequest.status != .closed
        && liveConditions[pullRequest.url] != .merged
        && liveConditions[pullRequest.url] != .closed
    }
    var offline = false
    for url in open.map(\.url) {
      let info: PullRequestInfo
      do {
        info = try await core.pullRequestInfo(sessionId: sessionID, prUrl: url)
      } catch {
        offline = offline || coreError(error).isHostOffline
        continue
      }
      guard let pullRequest = info.pullRequest, pullRequest.url == url else { continue }
      setLive(pullRequest, for: url)
    }
    if !open.isEmpty, linkedHostOffline != offline { linkedHostOffline = offline }
    return offline
  }

  private func setLive(_ pullRequest: PullRequestDetail, for url: String) {
    if liveConditions[url] != pullRequest.condition { liveConditions[url] = pullRequest.condition }
    let checks = pullRequest.checksSupported ? pullRequest.checks : nil
    if liveChecks[url] != checks { liveChecks[url] = checks }
  }

  // MARK: - Pull Request Edits

  private func updateOpenDetail(for url: String, _ mutate: (inout PullRequestDetail) -> Void) {
    guard openPullRequest == url, var info = detail.value, var pullRequest = info.pullRequest
    else { return }
    mutate(&pullRequest)
    info.pullRequest = pullRequest
    detail = .loaded(info)
  }

  /// Links the PR at `url` and shows it.
  @discardableResult
  public func linkPullRequest(_ url: String) async -> Bool {
    let info = await edit(.link) { try await $0.linkPullRequest(sessionId: $1, url: url) }
    guard let info else { return false }
    await reloadPullRequests()
    if let selected = info.selectedUrl { await showPullRequest(selected) }
    return true
  }

  /// Unlinks the PR at `url`; the list shows when it was the open one.
  public func unlinkPullRequest(_ url: String) async {
    await loadFeatures()
    let stored = offersPullRequests
    let unlinked: Void? = await edit(.unlink(url: url)) { core, session in
      if stored {
        try await core.unlinkSessionPullRequest(sessionId: session, url: url)
      } else {
        _ = try await core.unlinkPullRequest(sessionId: session, url: url)
      }
    }
    guard unlinked != nil else { return }
    if openPullRequest == url { showPullRequestList() }
    await reloadPullRequests()
  }

  /// Reads the labels the open PR's repository offers, once per PR.
  public func loadRepositoryLabels() async {
    await loadForOpenPR(\.repositoryLabels) {
      try await core.pullRequestRepositoryLabels(sessionId: sessionID, prUrl: $0)
    }
  }

  /// Adds or removes one label on the open PR.
  public func setLabel(_ name: String, added add: Bool) async {
    guard let url = openPullRequest else { return }
    let labels = await edit(.labels, evidence: .label(name: name, added: add)) { core, session in
      try await core.updatePullRequestLabels(
        sessionId: session, prUrl: url, add: add ? [name] : [], remove: add ? [] : [name])
    }
    if let labels { updateOpenDetail(for: url) { $0.labels = labels } }
  }

  /// Reads who a review of the open PR can be requested from, once per PR.
  public func loadReviewCandidates() async {
    await loadForOpenPR(\.reviewCandidates) {
      try await core.pullRequestReviewCandidates(sessionId: sessionID, prUrl: $0)
    }
  }

  /// Requests a review from `reviewer`, or withdraws the pending request.
  public func setReviewer(_ reviewer: ReviewerTarget, requested request: Bool) async {
    guard let url = openPullRequest else { return }
    let reviewers = await edit(
      .reviewers,
      evidence: .reviewer(login: reviewer.login, team: reviewer.kind == .team, requested: request)
    ) { core, session in
      try await core.updatePullRequestReviewers(
        sessionId: session, prUrl: url, add: request ? [reviewer] : [],
        remove: request ? [] : [reviewer])
    }
    if let reviewers { updateOpenDetail(for: url) { $0.reviewers = reviewers } }
  }

  /// Reads the merge methods the open PR's repository allows, once per PR.
  public func loadMergeOptions() async {
    await loadForOpenPR(\.mergeOptions) {
      try await core.pullRequestMergeOptions(sessionId: sessionID, prUrl: $0)
    }
  }

  /// Merges the open PR at the head the panel shows; GitHub refuses when the branch moved.
  @discardableResult
  public func mergePullRequest(_ method: MergeMethod, as account: String? = nil) async -> Bool {
    guard !replacesDirectMerge, let url = openPullRequest,
      let head = detail.value?.pullRequest?.headSha
    else {
      return false
    }
    let merged: Void? = await edit(.merge, evidence: .merged) { core, session in
      guard !self.replacesDirectMerge, self.detail.value?.pullRequest?.headSha == head else {
        throw CoreError.InvalidState(message: "The pull request changed. Refresh before merging.")
      }
      if let account {
        try await core.mergePullRequestAs(
          sessionId: session, prUrl: url, method: method, expectedHead: head, account: account)
      } else {
        try await core.mergePullRequest(
          sessionId: session, prUrl: url, method: method, expectedHead: head)
      }
    }
    guard merged != nil else { return false }
    await reloadDetail()
    await reloadPullRequests()
    return true
  }

  /// Saves the provider account the host reads and writes the open PR as.
  public func setAccount(_ account: String) async {
    let url = openPullRequest
    let info = await edit(.account, evidence: .account(account)) { core, session in
      try await core.setPullRequestAccount(sessionId: session, prUrl: url, account: account)
    }
    guard info != nil, openPullRequest == url else { return }
    reviewCandidates = .idle
    repositoryLabels = .idle
    reviewerSearchResult = nil
    statsViewer = nil
    // Merge options name the account's last-used method.
    mergeOptions = .idle
    await reloadDetail()
  }

  /// Turns off the open PR's auto-merge.
  public func disableAutoMerge() async {
    guard let url = openPullRequest else { return }
    let disabled: Void? = await edit(.autoMerge, evidence: .autoMergeDisabled) { core, session in
      try await core.disablePullRequestAutoMerge(sessionId: session, prUrl: url)
    }
    if disabled != nil { await reloadDetail() }
  }

  /// Posts a conversation comment on the open PR and shows it.
  @discardableResult
  public func postComment(_ body: String) async -> Bool {
    guard let url = openPullRequest else { return false }
    let comment = await edit(.comment, evidence: .checkProvider) { core, session in
      try await core.postPullRequestComment(sessionId: session, prUrl: url, body: body)
    }
    guard let comment else { return false }
    updateOpenDetail(for: url) { $0.comments.append(comment) }
    return true
  }

  /// Replaces the open PR's title and/or description; `nil` keeps one as it is.
  @discardableResult
  public func updateDetails(title: String?, body: String?) async -> Bool {
    guard let url = openPullRequest else { return false }
    let text = await edit(
      .details,
      evidence: .details(
        titleDigest: title.map(PullRequestWriteEvidence.digest),
        bodyDigest: body.map(PullRequestWriteEvidence.digest))
    ) { core, session in
      try await core.updatePullRequestDetails(
        sessionId: session, prUrl: url, title: title, body: body)
    }
    guard let text else { return false }
    updateOpenDetail(for: url) {
      $0.title = text.title
      $0.body = text.body
    }
    return true
  }

  /// Uploads an image or video for the open PR's description.
  public func uploadAttachment(fileName: String, contentType: String, data: Data) async
    -> Result<String, CoreError>
  {
    guard let url = openPullRequest else {
      return .failure(.InvalidState(message: "Open the pull request first."))
    }
    return await coreResult {
      try await core.uploadPullRequestAttachment(
        sessionId: sessionID, prUrl: url, fileName: fileName, contentType: contentType,
        bytes: data
      ).markdown
    }
  }

  func edit<Value>(
    _ kind: PullRequestEdit, evidence: PullRequestWriteEvidence? = nil,
    _ operation: (ClientCore, String) async throws -> Value
  ) async -> Value? {
    guard pendingEdit == nil else { return nil }
    pendingEdit = kind
    if editError != nil { editError = nil }
    defer { pendingEdit = nil }
    let originalURL = openPullRequest
    let key = originalURL.flatMap(writeKey)
    var token: UUID?
    do {
      if evidence != nil { try await checkWriteRoute(originalURL: originalURL, key: key) }
      if let key, writeHolds.held(key) {
        throw CoreError.InvalidState(message: "Check the earlier change before making another.")
      }
      if let evidence, usesHostPullRequests {
        guard let key else {
          throw CoreError.InvalidState(message: "Reconnect before making this change.")
        }
        token = try writeHolds.begin(key, evidence: evidence)
      }
      let result = try await operation(core, sessionID)
      if let key, let token { writeHolds.finish(key, token: token, uncertain: false) }
      return result
    } catch {
      let failure = coreError(error)
      if let key, let token {
        let unreadable: Bool =
          if case .Session(.malformedResponse, _, _, _, _) = failure { true } else { false }
        writeHolds.finish(key, token: token, uncertain: failure.isDeliveryUncertain || unreadable)
      }
      editError = failure
      return nil
    }
  }

  /// Clears the last change's failure.
  public func dismissEditError() { if editError != nil { editError = nil } }

  // MARK: - Commits

  /// What the Commits view says once the server turns out to lack the routes.
  public static let commitsNeedNewerServer = "Commits need an updated Omnigent server."

  /// Reads the commit list at the listed head, once per head; a failed read is tried again.
  public func loadCommits() async {
    guard commitsSupported, let url = openPullRequest, let head = changes.value?.headSha else {
      return
    }
    if commits.isLoading || (commits.value != nil && commitsReadHead == head) { return }
    if commits.value == nil { commits = .loading }
    let result: CreationLoad<PullRequestCommits>? = await .fetchOptional {
      try await core.pullRequestCommits(sessionId: sessionID, prUrl: url, headSha: head)
    }
    guard openPullRequest == url, changes.value?.headSha == head else { return }
    guard let result else {
      commitsWereUnsupported(url)
      return
    }
    commitsReadHead = head
    commits = result
    dropCommitsOutsideTheList()
  }

  /// Shows the commit saved with a standalone native PR tab.
  public func showPullRequestCommit(_ sha: String) {
    guard commitsSupported, servesPullRequestMethod("GetCommitDiff") else { return }
    opensChangesTab = true
    openCommit(sha)
  }

  /// Reads the open commit's patch, or the changes since the picked commit, once per pick.
  public func loadCommitPatch() async {
    guard let url = openPullRequest, let key = patchKey else { return }
    if commitPatchKey == key, commitPatch.value != nil || commitPatch.isLoading { return }
    commitPatchKey = key
    commitPatch = .loading
    let result: CreationLoad<PullRequestFiles>?
    if case .commit(let sha) = changesMode {
      result = await .fetchOptional {
        let patch = try await core.pullRequestCommitDiff(
          sessionId: sessionID, prUrl: url, commitSha: sha)
        return try patch.map {
          try PullRequestFiles.parse($0, failure: PullRequestFiles.unreadableCommit)
        }
      }
    } else if let since = sinceSha, let head = changes.value?.headSha {
      result = await .fetch {
        let patch = try await core.pullRequestCompareDiff(
          sessionId: sessionID, prUrl: url, fromSha: since, headSha: head)
        return try PullRequestFiles.parse(patch, failure: PullRequestFiles.unreadableCommit)
      }
    } else {
      result = .idle
    }
    guard openPullRequest == url, commitPatchKey == key else { return }
    guard let result else {
      commitPatch = .idle
      commitPatchKey = nil
      commitsWereUnsupported(url)
      return
    }
    commitPatch = result
  }

  private func commitsWereUnsupported(_ url: String) {
    commitsUnsupported.insert(url)
    commits = .idle
    if changesViews[url].map({ $0.mode != .changes || $0.sinceSha != nil }) == true {
      changesViews[url]?.mode = .changes
      changesViews[url]?.sinceSha = nil
      editError = .InvalidState(message: Self.commitsNeedNewerServer)
    }
  }

  private func dropCommitsOutsideTheList() {
    guard let listed = commits.value?.commits.map(\.sha) else { return }
    let view = changesView
    if case .commit(let sha) = view.mode, !listed.contains(sha) {
      updateChangesView { $0.mode = .commits }
    }
    if let since = view.sinceSha, !listed.contains(since) {
      updateChangesView { $0.sinceSha = nil }
    }
  }

  /// Keeps the commit list's search.
  public func setCommitQuery(_ query: String) { updateChangesView { $0.commitQuery = query } }

  /// The open commit, with the ones before (older) and after (newer) it in the list.
  public var openCommitNeighbours: PullRequestCommitNeighbours {
    guard case .commit(let sha) = changesMode, let list = commits.value?.commits,
      let index = list.firstIndex(where: { $0.sha == sha })
    else { return PullRequestCommitNeighbours() }
    return PullRequestCommitNeighbours(
      commit: list[index], previous: index > 0 ? list[index - 1] : nil,
      next: index < list.count - 1 ? list[index + 1] : nil)
  }

  // MARK: - Merge Queue

  private var queueScope: String? {
    guard hasLifecycleHost, servesPullRequestMethod("GetMergeQueue"),
      let pullRequest = detail.value?.pullRequest, pullRequest.status == .open,
      pullRequest.autoMergeMethod == nil, pullRequest.url == openPullRequest
    else { return nil }
    return scopedKey(url: pullRequest.url, suffix: pullRequest.headSha ?? "")
  }

  /// Membership as read for the active session, account and head revision.
  public var mergeQueue: CreationLoad<PullRequestMergeQueue> {
    scopedLoad(queueRead, scope: queueScope, read: queueReadScope)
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
    let token = writeToCheck(for: url)
    let slot = ScopedPRSlot(
      value: \.queueRead, scope: \.queueReadScope, current: \.queueScope,
      generation: \.queueGeneration)
    let result = await loadScopedPR(slot, scope: scope, options: [.keepExisting, .keepOnError]) {
      _ in try await core.pullRequestMergeQueue(sessionId: sessionID, prUrl: url)
    }
    if let result, let token, let key = writeKey(url) {
      writeHolds.reconcile(key, token: token, with: result)
      if !writeHolds.held(key) { dismissEditError() }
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
    head.map { $0 == enqueueHead } ?? canLeaveMergeQueue
  }

  // MARK: - Pull Request Images

  /// The active PR viewer after the host capability decision has settled.
  public func attachmentViewer(for url: String) -> PullRequestViewedScope? {
    guard openPullRequest == url, let features,
      !features.hostPullRequests || hostPullRequestMethods.value != nil
    else { return nil }
    return viewedScope?()
  }

  /// The active PR viewer when the host also grants the private image method.
  public func imageScope(for url: String) -> PullRequestViewedScope? {
    guard let page = URLComponents(string: url), page.scheme?.lowercased() == "https",
      page.host?.lowercased() == "github.com", page.user == nil, page.password == nil,
      page.port == nil || page.port == 443, features?.hostPullRequests == true,
      hostPullRequestMethods.value?.contains("ReadPullRequestImage") == true
    else { return nil }
    return attachmentViewer(for: url)
  }

  /// A missing host method or an attachment the host did not find can use the public reader.
  public func readPullRequestImage(
    _ image: String, on url: String, scope: PullRequestViewedScope, readsThroughHost: Bool = true,
    publicReader: (@MainActor (String) async throws -> Data)? = nil
  ) async throws -> Data {
    func current() -> Bool {
      attachmentViewer(for: url) == scope && (imageScope(for: url) == scope) == readsThroughHost
    }
    guard current() else {
      throw CoreError.InvalidState(message: "This pull request’s images are unavailable.")
    }
    if readsThroughHost {
      let bytes = try await core.readPullRequestImage(
        sessionId: sessionID, prUrl: url, imageUrl: image)
      try Task.checkCancellation()
      guard current() else { throw CancellationError() }
      if let bytes { return bytes }
    }
    guard let publicReader else {
      throw CoreError.InvalidState(message: "The attachment could not be found.")
    }
    let bytes = try await publicReader(image)
    try Task.checkCancellation()
    guard current() else { throw CancellationError() }
    return bytes
  }

  // MARK: - Host Pull Requests

  /// The host granted all reads the workspace pull request page needs.
  public var usesHostPullRequests: Bool { hostPullRequestMethods.value?.isEmpty == false }

  /// Whether the selected route offers a particular pull request operation.
  public func servesPullRequestMethod(_ method: String) -> Bool {
    guard features?.hostPullRequests == true else { return true }
    guard let methods = hostPullRequestMethods.value else { return false }
    return methods.isEmpty || methods.contains(method)
  }

  func loadHostPullRequestMethods() async {
    guard features?.hostPullRequests == true else { return }
    do {
      hostPullRequestMethods = .loaded(
        Set(try await core.pullRequestHostMethods(sessionId: sessionID)))
      featuresError = nil
    } catch {
      featuresError = coreError(error)
    }
  }

  private func checkWriteRoute(originalURL: String?, key: String?) async throws {
    await loadFeatures()
    guard features != nil, originalURL == openPullRequest, key == originalURL.flatMap(writeKey),
      features?.hostPullRequests != true || hostPullRequestMethods.value != nil
    else { throw CoreError.InvalidState(message: "Reconnect before making this change.") }
  }

  func writeKey(_ url: String) -> String? {
    viewedScope?().map { PullRequestWriteHolds.key(scope: $0, sessionID: sessionID, url: url) }
  }

  /// A provider change needs checking after its reply was lost or the app closed before it arrived.
  public var hasUnconfirmedPullRequestWrite: Bool {
    guard let url = openPullRequest, let key = writeKey(url) else { return false }
    return writeHolds.canReview(key)
  }

  /// The user checked the provider and elected to allow another change to this PR.
  public func acknowledgePullRequestWrite() {
    guard let url = openPullRequest, let key = writeKey(url) else { return }
    writeHolds.acknowledge(key)
    dismissEditError()
  }

  func writeToCheck(for url: String) -> UUID? { writeKey(url).flatMap(writeHolds.readToken) }

  private func reconcilePullRequestWrite(_ token: UUID, with info: PullRequestInfo, url: String) {
    if let key = writeKey(url) { writeHolds.reconcile(key, token: token, url: url, with: info) }
  }
}

/// The open commit and the commits beside it in the list.
nonisolated public struct PullRequestCommitNeighbours: Equatable, Sendable {
  /// The open commit, when the list has it.
  public var commit: PullRequestCommit?
  /// The older commit.
  public var previous: PullRequestCommit?
  /// The newer commit.
  public var next: PullRequestCommit?
}
