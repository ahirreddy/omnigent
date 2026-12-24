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
  /// - Parameters:
  ///   - files: The diffs.
  ///   - unavailable: Why there are none.
  ///   - headSha: The head it was read at.
  ///   - baseSha: The base it was read at.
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
  /// - Parameter path: The path.
  /// - Returns: The diff.
  public func diff(for path: String) -> OmnigentWorkspaceUI.FileDiff? {
    files.first { $0.path == path } ?? files.first { $0.oldPath == path }
  }

  /// A patch, parsed, or `failure` when it cannot be read.
  static func parsing(_ patch: PullRequestPatch, failure: String) -> CreationLoad<Self> {
    do {
      let diffs = try parseUnifiedDiff(patch: patch.patch)
      return .loaded(
        Self(
          files: diffs, unavailable: patch.unavailable, headSha: patch.headSha,
          baseSha: patch.baseSha))
    } catch {
      return .failed(.InvalidState(message: failure))
    }
  }

  /// What a PR patch that cannot be parsed says.
  static let unreadablePatch =
    "Couldn\u{2019}t read the PR diff. Refresh or open the PR on its provider."
  /// What a commit's patch that cannot be parsed says.
  static let unreadableCommit =
    "Couldn\u{2019}t read this commit\u{2019}s diff. Refresh or open it on its provider."
}

/// A change to a pull request the panel makes.
nonisolated public enum PullRequestEdit: Equatable, Sendable {
  /// Linking a PR by address.
  case link
  /// Unlinking a PR.
  case unlink(url: String)
  /// Adding or removing a label.
  case labels
  /// Requesting or withdrawing a review.
  case reviewers
  /// Merging.
  case merge
  /// Turning off auto-merge.
  case autoMerge
  /// Posting a comment.
  case comment
  /// Changing the title or description.
  case details
  /// Replying to or starting a review thread.
  case reviewComment
  /// Closing, reopening, or changing draft status.
  case lifecycle
  /// Choosing the provider account.
  case account
  /// Changing the workspace checkout's base repository.
  case baseRemote
}

extension SessionPanelStore {
  /// Shows `url` in detail and reads it from the session's host.
  /// - Parameter url: The linked PR.
  public func showPullRequest(_ url: String) async {
    await loadFeatures()
    if openPullRequest != url {
      openPullRequest = url
      detail = .loading
      detailRefreshError = nil
      files = .idle
      repositoryLabels = .idle
      reviewCandidates = .idle
      mergeOptions = .idle
      editError = nil
      clearChanges()
      clearReviewThreads()
      restartPolling()
    }
    await reloadDetail()
  }

  /// Back to the list of linked pull requests.
  public func showPullRequestList() {
    guard openPullRequest != nil else { return }
    openPullRequest = nil
    detail = .idle
    detailRefreshError = nil
    editError = nil
    clearChanges()
    clearReviewThreads()
    restartPolling()
  }

  /// Forgets what the Changes tab read for the PR shown before.
  private func clearChanges() {
    files = .idle
    changes = .idle
    filesHead = nil
    fileContext = [:]
    commits = .idle
    commitPatch = .idle
    commitPatchKey = nil
  }

  private func clearReviewThreads() {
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
  }

  /// Re-reads the open PR's detail and patch. The shown detail stays while it reloads, and a
  /// read started later wins.
  /// - Parameter refreshingFiles: Re-read the patch too; a poll re-reads it only when the
  ///   PR's head moved.
  public func reloadDetail(refreshingFiles: Bool = true) async {
    await readDetail(refreshingFiles: refreshingFiles)
    resumePollingIfRested()
  }

  private func readDetail(refreshingFiles: Bool) async {
    guard let url = openPullRequest else { return }
    detailGeneration += 1
    let current = detailGeneration
    let heldWrite = writeToCheck(for: url)
    let result: CreationLoad<PullRequestInfo>
    do {
      result = .loaded(try await core.pullRequestInfo(sessionId: sessionID, prUrl: url))
    } catch {
      result = .failed(coreError(error))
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

  /// Reads the changed-file list and the patch pinned to the revision the detail shows, as the
  /// web's Changes tab reads both at `base:head`.
  private func reloadFiles(url: String, pullRequest: PullRequestDetail, generation current: Int)
    async
  {
    if files.value == nil { files = .loading }
    if changes.value == nil { changes = .loading }
    let base = pullRequest.baseSha
    let head = pullRequest.headSha
    async let patchRead = readPatch(url: url, base: base, head: head)
    async let listRead = readChanges(url: url, base: base, head: head)
    let patch = await patchRead
    let list = await listRead
    guard current == detailGeneration, openPullRequest == url else { return }
    let moved = filesHead != head
    if moved { fileContext = [:] }
    filesHead = head
    if files != patch { files = patch }
    if changes != list { changes = list }
    seedViewedCollapses()
    revealLocalCommentIfReady()
    // The commit list follows the listed head, as the web's query keyed by it.
    if moved, commits.value != nil || changesMode != .changes { await loadCommits() }
  }

  private func readPatch(url: String, base: String?, head: String?) async
    -> CreationLoad<PullRequestFiles>
  {
    do {
      let patch = try await core.pullRequestPatch(
        sessionId: sessionID, prUrl: url, baseSha: base, headSha: head)
      return PullRequestFiles.parsing(patch, failure: PullRequestFiles.unreadablePatch)
    } catch {
      return .failed(coreError(error))
    }
  }

  private func readChanges(url: String, base: String?, head: String?) async
    -> CreationLoad<PullRequestChanges>
  {
    do {
      return .loaded(
        try await core.pullRequestChanges(
          sessionId: sessionID, prUrl: url, baseSha: base, headSha: head))
    } catch {
      return .failed(coreError(error))
    }
  }

  /// Reads each open linked PR's live condition (checks, conflicts) for the composer's chip.
  /// Merged and closed PRs cannot change, so their stored state stands, and a PR the host
  /// cannot read keeps its stored state.
  /// - Returns: Whether a read found the session's host offline.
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

  /// Keeps a PR's condition and checks as its host read them, for the list rows and the chip.
  private func setLive(_ pullRequest: PullRequestDetail, for url: String) {
    setLiveCondition(pullRequest.condition, for: url)
    let checks = pullRequest.checksSupported ? pullRequest.checks : nil
    if liveChecks[url] != checks { liveChecks[url] = checks }  // `nil` drops unreadable checks
  }

  private func setLiveCondition(_ condition: PullRequestCondition, for url: String) {
    if liveConditions[url] != condition { liveConditions[url] = condition }
  }
}

extension SessionPanelStore {
  // MARK: - Pull Request Edits

  // The panel's changes to the session's pull requests. One runs at a time (``pendingEdit``);
  // a failure is kept in ``editError`` until the next change or a new PR is shown.
  /// Links the PR at `url` and shows it.
  /// - Parameter url: The PR's address.
  /// - Returns: Whether it was linked.
  @discardableResult
  public func linkPullRequest(_ url: String) async -> Bool {
    let info = await edit(.link) { core, session in
      try await core.linkPullRequest(sessionId: session, url: url)
    }
    guard let info else { return false }
    await reloadPullRequests()
    if let selected = info.selectedUrl { await showPullRequest(selected) }
    return true
  }

  /// Unlinks the PR at `url`; the list shows when it was the open one. A server that stores
  /// PRs unlinks it itself, so this works while the host is offline.
  /// - Parameter url: The PR's address.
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
    guard let url = openPullRequest, repositoryLabels.value == nil else { return }
    repositoryLabels = .loading
    let result: CreationLoad<RepositoryLabels>
    do {
      result = .loaded(try await core.pullRequestRepositoryLabels(sessionId: sessionID, prUrl: url))
    } catch {
      result = .failed(coreError(error))
    }
    if openPullRequest == url { repositoryLabels = result }
  }

  /// Adds or removes one label on the open PR.
  /// - Parameters:
  ///   - name: The label.
  ///   - add: Add it, or remove it.
  public func setLabel(_ name: String, added add: Bool) async {
    guard let url = openPullRequest else { return }
    let labels = await edit(.labels, evidence: .label(name: name, added: add)) { core, session in
      try await core.updatePullRequestLabels(
        sessionId: session, prUrl: url, add: add ? [name] : [], remove: add ? [] : [name])
    }
    guard let labels, openPullRequest == url, var info = detail.value else { return }
    info.pullRequest?.labels = labels
    detail = .loaded(info)
  }

  /// Reads who a review of the open PR can be requested from, once per PR.
  public func loadReviewCandidates() async {
    guard let url = openPullRequest, reviewCandidates.value == nil else { return }
    reviewCandidates = .loading
    let result: CreationLoad<ReviewCandidates>
    do {
      result = .loaded(try await core.pullRequestReviewCandidates(sessionId: sessionID, prUrl: url))
    } catch {
      result = .failed(coreError(error))
    }
    if openPullRequest == url { reviewCandidates = result }
  }

  /// Requests a review from `reviewer`, or withdraws the pending request.
  /// - Parameters:
  ///   - reviewer: The user or team.
  ///   - request: Request it, or withdraw it.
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
    guard let reviewers, openPullRequest == url, var info = detail.value else { return }
    info.pullRequest?.reviewers = reviewers
    detail = .loaded(info)
  }

  /// Reads the merge methods the open PR's repository allows, once per PR.
  public func loadMergeOptions() async {
    guard let url = openPullRequest, mergeOptions.value == nil else { return }
    mergeOptions = .loading
    let result: CreationLoad<MergeOptions>
    do {
      result = .loaded(try await core.pullRequestMergeOptions(sessionId: sessionID, prUrl: url))
    } catch {
      result = .failed(coreError(error))
    }
    if openPullRequest == url { mergeOptions = result }
  }

  /// Merges the open PR at the head the panel shows; GitHub refuses when the branch moved.
  /// - Parameters:
  ///   - method: How to merge.
  ///   - account: The provider account to merge as, through the host's `merge-as` route;
  ///     `nil` merges as the saved account.
  /// - Returns: Whether the provider accepted the merge.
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

  /// Saves the provider account the host reads and writes the open PR as (the web's
  /// account picker), and shows the PR as read with it.
  /// - Parameter account: The login.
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
  /// - Parameter body: Markdown.
  /// - Returns: Whether it was posted.
  @discardableResult
  public func postComment(_ body: String) async -> Bool {
    guard let url = openPullRequest else { return false }
    let comment = await edit(.comment, evidence: .checkProvider) { core, session in
      try await core.postPullRequestComment(sessionId: session, prUrl: url, body: body)
    }
    guard let comment else { return false }
    if openPullRequest == url, var info = detail.value {
      info.pullRequest?.comments.append(comment)
      detail = .loaded(info)
    }
    return true
  }

  /// Replaces the open PR's title and/or description; `nil` keeps one as it is.
  /// - Parameters:
  ///   - title: The new title.
  ///   - body: The new Markdown description.
  /// - Returns: Whether the provider saved it.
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
    if openPullRequest == url, var info = detail.value {
      info.pullRequest?.title = text.title
      info.pullRequest?.body = text.body
      detail = .loaded(info)
    }
    return true
  }

  /// Uploads an image or video for the open PR's description. Uploads run beside other
  /// changes, as the web's do.
  /// - Parameters:
  ///   - fileName: The file's name, for its alt text.
  ///   - contentType: Its media type.
  ///   - data: Its bytes.
  /// - Returns: The Markdown that embeds it, or why it was not uploaded.
  public func uploadAttachment(fileName: String, contentType: String, data: Data) async
    -> Result<String, CoreError>
  {
    guard let url = openPullRequest else {
      return .failure(.InvalidState(message: "Open the pull request first."))
    }
    do {
      let attachment = try await core.uploadPullRequestAttachment(
        sessionId: sessionID, prUrl: url, fileName: fileName, contentType: contentType,
        bytes: data)
      return .success(attachment.markdown)
    } catch {
      return .failure(coreError(error))
    }
  }

  /// Runs one change, keeping its failure in ``editError``; `nil` when it failed or another
  /// change is in flight.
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
  public func dismissEditError() {
    if editError != nil { editError = nil }
  }
}

// MARK: - Commits

/// The Changes tab's Commits view and "Changes since", as the web's `usePullRequestCommits` and
/// `usePullRequestCommitDiff`: the commit list at the head the changed-file list shows, one
/// commit's patch, and the changes after a commit up to that head.
extension SessionPanelStore {
  /// What the Commits view says once the server turns out to lack the routes.
  public static let commitsNeedNewerServer = "Commits need an updated Omnigent server."

  /// Reads the commit list at the listed head, once per head; a failed read is tried again.
  public func loadCommits() async {
    guard commitsSupported, let url = openPullRequest, let head = changes.value?.headSha else {
      return
    }
    if case .loading = commits { return }
    if commits.value != nil, commitsReadHead == head { return }
    if commits.value == nil { commits = .loading }
    let result: CreationLoad<PullRequestCommits>?
    do {
      result = try await core.pullRequestCommits(sessionId: sessionID, prUrl: url, headSha: head)
        .map { CreationLoad<PullRequestCommits>.loaded($0) }
    } catch {
      result = .failed(coreError(error))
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
    do {
      if case .commit(let sha) = changesMode {
        result = try await core.pullRequestCommitDiff(
          sessionId: sessionID, prUrl: url, commitSha: sha
        ).map { PullRequestFiles.parsing($0, failure: PullRequestFiles.unreadableCommit) }
      } else if let since = sinceSha, let head = changes.value?.headSha {
        let patch = try await core.pullRequestCompareDiff(
          sessionId: sessionID, prUrl: url, fromSha: since, headSha: head)
        result = PullRequestFiles.parsing(patch, failure: PullRequestFiles.unreadableCommit)
      } else {
        result = .idle
      }
    } catch {
      result = .failed(coreError(error))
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

  /// The server lacks the commit routes: Changes is the only view left, and it says why.
  private func commitsWereUnsupported(_ url: String) {
    commitsUnsupported.insert(url)
    commits = .idle
    if changesViews[url].map({ $0.mode != .changes || $0.sinceSha != nil }) == true {
      changesViews[url]?.mode = .changes
      changesViews[url]?.sinceSha = nil
      editError = .InvalidState(message: Self.commitsNeedNewerServer)
    }
  }

  /// An open commit or a "since" start the head moved past falls back: the commit list, or
  /// the PR base.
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
  /// - Parameter query: The search.
  public func setCommitQuery(_ query: String) {
    updateChangesView { $0.commitQuery = query }
  }

  /// The open commit, with the ones before (older) and after (newer) it in the list.
  public var openCommitNeighbours: PullRequestCommitNeighbours {
    guard case .commit(let sha) = changesMode, let list = commits.value?.commits,
      let index = list.firstIndex(where: { $0.sha == sha })
    else { return PullRequestCommitNeighbours() }
    return PullRequestCommitNeighbours(
      commit: list[index], previous: index > 0 ? list[index - 1] : nil,
      next: index < list.count - 1 ? list[index + 1] : nil)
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

extension SessionPanelStore {
  // MARK: - Merge Queue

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

  func writeToCheck(for url: String) -> UUID? {
    writeKey(url).flatMap(writeHolds.readToken)
  }

  private func reconcilePullRequestWrite(_ token: UUID, with info: PullRequestInfo, url: String) {
    if let key = writeKey(url) { writeHolds.reconcile(key, token: token, url: url, with: info) }
  }
}
