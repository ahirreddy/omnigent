public import Foundation
public import OmnigentCoreFFI

/// The panel's changes to the session's pull requests. One runs at a time (``pendingEdit``);
/// a failure is kept in ``editError`` until the next change or a new PR is shown.
extension SessionPanelStore {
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
