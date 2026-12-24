import Foundation
import OmnigentCoreFFI
import OmnigentStores
import OmnigentUIComponents
import UniformTypeIdentifiers

/// Maps the session's stored pull requests (``SessionPanelStore``) onto the right panel's
/// Pull Requests tab.
enum PullRequestAdapter {
  /// A stored state older than this reads "checked … ago"; the server refreshes open PRs after
  /// five minutes while the host is online.
  static let freshness: TimeInterval = 5 * 60

  /// The tab's state.
  /// - Parameters:
  ///   - panel: The session's panel store.
  ///   - now: The current time, for stale states.
  /// - Returns: Loading, the list, the failure, or unsupported on servers that store no PRs.
  static func state(_ panel: SessionPanelStore, now: Date = .now) -> PullRequestsPanelState {
    state(
      features: panel.features, featuresError: panel.featuresError,
      pullRequests: panel.displayedPullRequests, live: panel.liveConditions, now: now)
  }

  /// The tab's state from the store's values.
  /// - Parameters:
  ///   - features: The server's panel features, once read.
  ///   - featuresError: Why they could not be read.
  ///   - pullRequests: The stored pull requests.
  ///   - live: Each PR's condition as its host last read it.
  ///   - now: The current time.
  /// - Returns: The state.
  static func state(
    features: PanelFeatures?, featuresError: CoreError?,
    pullRequests: CreationLoad<SessionPullRequests>,
    live: [String: PullRequestCondition] = [:], now: Date = .now
  ) -> PullRequestsPanelState {
    guard let features else { return featuresError.map { .failed($0.message) } ?? .loading }
    guard features.pullRequests else { return .unsupported }
    switch pullRequests {
    case .idle, .loading: return .loading
    case .failed(let error): return .failed(error.message)
    case .loaded(let list):
      return .loaded(
        list.pullRequests.map { summary($0, live: live[$0.url], now: now) }, synced: list.synced)
    }
  }

  /// One row.
  /// - Parameters:
  ///   - pullRequest: The stored PR.
  ///   - live: Its condition as the host last read it; a stored merge or close wins.
  ///   - now: The current time.
  /// - Returns: The row.
  static func summary(
    _ pullRequest: SessionPullRequest, live: PullRequestCondition? = nil, now: Date = .now
  ) -> PullRequestSummary {
    let stored: PullRequestSummary.Status =
      switch pullRequest.status {
      case .open: .open
      case .draft: .draft
      case .merged: .merged
      case .closed: .closed
      case .unknown: .unknown
      }
    let settled = stored == .merged || stored == .closed
    let status = live.map(\.summaryStatus).flatMap { settled ? nil : $0 } ?? stored
    let detail = [relationship(pullRequest.relationship), checked(pullRequest, now: now)]
      .compactMap(\.self).joined(separator: " \u{00B7} ")
    let number = "\(pullRequest.numberPrefix)\(pullRequest.number)"
    var summary = PullRequestSummary(
      id: pullRequest.url, number: Int(clamping: pullRequest.number),
      title: pullRequest.title ?? "Pull request \(number)",
      repo: pullRequest.repository, url: pullRequest.url, status: status,
      detail: detail.isEmpty ? nil : detail)
    summary.numberPrefix = pullRequest.numberPrefix
    return summary
  }

  private static func relationship(_ relationship: String) -> String? {
    switch relationship {
    case "created": "Created in this session"
    case "worked_on": "Worked on in this session"
    case "attached": "Linked to this session"
    case "inferred": "From the session's branch"
    default: nil
    }
  }

  /// "Checked 2 hr. ago" once the stored state is past the freshness window.
  private static func checked(_ pullRequest: SessionPullRequest, now: Date) -> String? {
    guard let seconds = pullRequest.stateCheckedAt else { return nil }
    let date = Date(timeIntervalSince1970: seconds)
    guard now.timeIntervalSince(date) >= freshness else { return nil }
    let relative = RelativeDateTimeFormatter()
    relative.unitsStyle = .short
    return "Checked \(relative.localizedString(for: date, relativeTo: now))"
  }
}

// MARK: - Rows

/// Where a session's managed sandbox stands, for the Pull Requests tab's offline wording.
enum PullRequestSandbox: Equatable {
  /// No sandbox, or it is up.
  case awake
  /// Asleep until a message starts it.
  case asleep
  /// A message or Reconnect is starting it.
  case starting

  /// The sandbox of a session with `header`: a resumable host that is offline sleeps, and
  /// starts while a turn runs or its launch moves.
  static func of(_ header: OmnigentCoreFFI.SessionHeader?) -> Self {
    guard let header, let settings = header.settings, settings.hostResumable == true,
      settings.hostOnline == false
    else { return .awake }
    let launching = SandboxAdapter.launchNote(header.sandboxLaunch).map { $0.standing != .failed }
    return header.status == .running || launching == true ? .starting : .asleep
  }
}

/// The list rows' live extras and the offline wording, as the web's `PullRequestListRow` and
/// `storedPullRequestHint` have them.
extension PullRequestAdapter {
  /// Each listed PR's failing and running checks, or the badge saying why it can't be read.
  /// - Parameters:
  ///   - panel: The session's panel store.
  ///   - sandbox: The session's sandbox.
  /// - Returns: The extras, by URL.
  static func rows(_ panel: SessionPanelStore, sandbox: PullRequestSandbox)
    -> [String: PullRequestRowExtras]
  {
    let linked = panel.displayedPullRequests.value?.pullRequests ?? []
    let offline = panel.linkedHostOffline || sandbox != .awake
    var rows: [String: PullRequestRowExtras] = [:]
    for pullRequest in linked {
      var row = PullRequestRowExtras()
      if offline {
        row.offline = PullRequestOfflineNote(
          title: offlineTitle(sandbox), hint: storedHint(pullRequest, sandbox: sandbox))
      } else if let checks = panel.liveChecks[pullRequest.url] {
        row.failing = Int(clamping: checks.failing)
        row.pending = Int(clamping: checks.pending)
      } else if panel.liveConditions[pullRequest.url] != nil, pullRequest.status == .open {
        row.checksUnavailable = true
      }
      if let stats = panel.listStats[pullRequest.url] {
        if let added = stats.additions, let deleted = stats.deletions {
          row.diffSize = "+\(added) −\(deleted)"
        }
        row.updatedAt = stats.updatedAt.flatMap { try? Date($0, strategy: .iso8601) }
        row.changedFiles = stats.changedFiles
      }
      if !row.isEmpty { rows[pullRequest.url] = row }
    }
    return rows
  }

  /// "Host offline", "Sandbox asleep" or "Sandbox starting".
  static func offlineTitle(_ sandbox: PullRequestSandbox) -> String {
    switch sandbox {
    case .awake: "Host offline"
    case .asleep: "Sandbox asleep"
    case .starting: "Sandbox starting"
    }
  }

  /// When the stored PR last synced and what loads its details.
  static func storedHint(_ pullRequest: SessionPullRequest, sandbox: PullRequestSandbox)
    -> String
  {
    let synced = pullRequest.stateCheckedAt.map { seconds in
      let date = Date(timeIntervalSince1970: seconds)
      return "Last sync time: \(date.formatted(date: .abbreviated, time: .shortened)). "
    }
    let next =
      switch sandbox {
      case .awake: "To load the PR details, please reconnect the session\u{2019}s host."
      case .asleep: "To load the PR details, send a message to start the session\u{2019}s sandbox."
      case .starting:
        "Starting the session\u{2019}s sandbox. The PR details will load once it\u{2019}s back online."
      }
    return (synced ?? "") + next
  }

  /// Why the list hasn't synced while the host or sandbox is down; `nil` otherwise.
  static func notSyncedHint(_ panel: SessionPanelStore, sandbox: PullRequestSandbox) -> String? {
    guard panel.pullRequests.value?.synced == false,
      panel.linkedHostOffline || sandbox != .awake
    else { return nil }
    let lead = "This session\u{2019}s PRs haven\u{2019}t synced to the server yet."
    return switch sandbox {
    case .awake: "\(lead) To load them, please reconnect the session\u{2019}s host."
    case .asleep: "\(lead) To load them, send a message to start the session\u{2019}s sandbox."
    case .starting: "\(lead) Starting the session\u{2019}s sandbox to load them."
    }
  }

  /// The provider's wording for the list, from the first linked PR that names one.
  static func wording(_ panel: SessionPanelStore) -> PullRequestProviderWording {
    let named = panel.pullRequests.value?.pullRequests.first { $0.providerName != nil }
    guard let named, let name = named.providerName else { return PullRequestProviderWording() }
    return PullRequestProviderWording(name: name, requestName: named.requestName ?? "pull request")
  }
}

// MARK: - Detail

/// Maps the open pull request's live detail (``SessionPanelStore/detail``) onto the Pull
/// Requests tab's detail view, with the web PR panel's wording.
enum PullRequestDetailAdapter {
  /// The detail view's content; `nil` while the list shows.
  static func content(
    _ panel: SessionPanelStore, canEdit: Bool, sandbox: PullRequestSandbox = .awake
  ) -> PullRequestDetailContent? {
    guard panel.openPullRequest != nil else { return nil }
    if sandbox == .awake, let recovery = panel.hostRecovery {
      return recoveryContent(recovery)
    }
    if let stored = stored(panel, sandbox: sandbox) { return stored }
    let content = content(detail: panel.detail, files: panel.files.value, canEdit: canEdit)
    guard case .ready(var state) = content else { return content }
    if let listed = panel.changes.value, listed.available { state.fileCount = listed.files.count }
    state.canAttach = state.canAttach && panel.servesPullRequestMethod("UploadAttachment")
    state.canEditDetails =
      state.canEditDetails && panel.servesPullRequestMethod("UpdatePullRequestDetails")
    state.canEditLabels =
      state.canEditLabels && panel.servesPullRequestMethod("ListLabels")
      && panel.servesPullRequestMethod("UpdateLabels")
    state.canEditReviewers =
      state.canEditReviewers && panel.servesPullRequestMethod("ListReviewerCandidates")
      && panel.servesPullRequestMethod("UpdateReviewers")
    state.canComment = state.canComment && panel.servesPullRequestMethod("CreateComment")
    if !panel.servesPullRequestMethod("MergePullRequestAsAccount") { state.mergeAccounts = [] }
    if case .autoMerge = state.merge {
      if !panel.servesPullRequestMethod("DisableAutoMerge") { state.merge = nil }
    } else if !panel.servesPullRequestMethod("GetMergeOptions")
      || !panel.servesPullRequestMethod("MergePullRequest")
    {
      state.merge = nil
    }
    return .ready(state)
  }

  private static func recoveryContent(_ recovery: PullRequestHostRecovery)
    -> PullRequestDetailContent
  {
    switch recovery {
    case .waiting: return .loading
    case .reconnecting:
      return .hostRecovery(
        title: "Reconnecting to this session’s machine…", message: nil, retry: false)
    case .unreachable(let returned):
      return .hostRecovery(
        title: "Can’t reach this session’s machine",
        message: returned
          ? "It came back online but isn’t answering yet."
          : "It didn’t answer. Check again in a moment.",
        retry: true)
    case .repository:
      return .hostRecovery(
        title: "Checking this repository",
        message: "The session’s machine just came back online and is checking the repository.",
        retry: false)
    }
  }

  /// The content from the store's values.
  static func content(
    detail: CreationLoad<PullRequestInfo>, files: PullRequestFiles?, canEdit: Bool
  ) -> PullRequestDetailContent {
    switch detail {
    case .idle, .loading: return .loading
    case .failed(let error): return .failed(error.message)
    case .loaded(let info):
      guard let pullRequest = info.pullRequest else { return unavailable(info) }
      var state = PullRequestDetailViewState(detail: pullRequest, info: info, canEdit: canEdit)
      state.fileCount = files.map(\.files.count)
      return .ready(state)
    }
  }

  /// The status chip's word for a live condition.
  static func status(_ condition: PullRequestCondition) -> PullRequestSummary.Status {
    condition.summaryStatus
  }

  /// Builds detail view state from core pull request detail and info.
  static func view(_ pullRequest: PullRequestDetail, info: PullRequestInfo, canEdit: Bool)
    -> PullRequestDetailViewState
  {
    PullRequestDetailViewState(detail: pullRequest, info: info, canEdit: canEdit)
  }

  /// The merge area, as the web's merge button decides it.
  static func merge(_ pullRequest: PullRequestDetail) -> PullRequestMergeState {
    PullRequestDetailViewState.mergeState(pullRequest)
  }

  /// A reviewer chip; its id names the kind, so a team and a user never collide.
  static func reviewer(_ reviewer: PullRequestReviewer) -> PullRequestChip {
    PullRequestDetailViewState.reviewerChip(reviewer)
  }

  static func reviewerID(login: String, kind: ReviewerKind) -> String {
    PullRequestDetailViewState.reviewerID(login: login, kind: kind)
  }

  /// The reviewer a chip id names.
  static func reviewerTarget(_ id: String) -> ReviewerTarget? {
    let parts = id.split(separator: ":", maxSplits: 1).map(String.init)
    guard parts.count == 2 else { return nil }
    return ReviewerTarget(login: parts[1], kind: parts[0] == "team" ? .team : .user)
  }

  static func label(_ label: PullRequestLabel) -> PullRequestChip {
    PullRequestDetailViewState.labelChip(label)
  }
}

// MARK: - Detail Stored

/// The open PR while its host is offline, its commit activity, and description attachments.
extension PullRequestDetailAdapter {
  /// The stored PR in place of the live detail once a read found the host offline, as the
  /// web's `StoredPullRequestDetails`; `nil` while the host answers or the PR isn't stored.
  static func stored(_ panel: SessionPanelStore, sandbox: PullRequestSandbox = .awake)
    -> PullRequestDetailContent?
  {
    let asleep = sandbox != .awake && panel.detail.value?.pullRequest == nil
    guard let url = panel.openPullRequest, panel.detail.error?.isHostOffline == true || asleep,
      let pullRequest = panel.pullRequests.value?.pullRequests.first(where: { $0.url == url })
    else { return nil }
    return .stored(stored(pullRequest, sandbox: sandbox))
  }

  /// The stored PR's title, number, repository and state, and when the host last read them.
  static func stored(_ pullRequest: SessionPullRequest, sandbox: PullRequestSandbox = .awake)
    -> PullRequestStoredViewState
  {
    let title = pullRequest.title?.trimmingCharacters(in: .whitespacesAndNewlines)
    let number = "\(pullRequest.numberPrefix)\(pullRequest.number)"
    return PullRequestStoredViewState(
      url: pullRequest.url,
      title: title.flatMap { $0.isEmpty ? nil : $0 } ?? "\(pullRequest.repository) \(number)",
      numberLabel: number, repository: pullRequest.repository,
      status: PullRequestAdapter.summary(pullRequest).status,
      providerName: pullRequest.providerName ?? "GitHub",
      hint: PullRequestAdapter.storedHint(pullRequest, sandbox: sandbox))
  }
}

/// Uploads a description attachment the user picked: checks its type and size as the web
/// does, reads it off the main actor, and sends it through the panel store.
enum PullRequestAttachments {
  /// Uploads `file`.
  /// - Parameters:
  ///   - file: The picked image or video.
  ///   - panel: The session's panel store.
  /// - Returns: The Markdown that embeds it, or why it wasn't attached.
  static func upload(_ file: URL, to panel: SessionPanelStore) async
    -> PullRequestAttachmentOutcome
  {
    let name = file.lastPathComponent
    let contentType =
      UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
    let data: Data
    do {
      data = try await read(file, name: name, contentType: contentType)
    } catch let failure as AttachmentFailure {
      return .failed(failure.message)
    } catch {
      return .failed("Couldn\u{2019}t attach \(name): \(error.localizedDescription)")
    }
    switch await panel.uploadAttachment(fileName: name, contentType: contentType, data: data) {
    case .success(let markdown): return .attached(markdown: markdown)
    case .failure(let error): return .failed("Couldn\u{2019}t attach \(name): \(error.message)")
    }
  }

  nonisolated private struct AttachmentFailure: Error {
    let message: String
  }

  /// The file's bytes, read with the access the picker granted.
  private static func read(_ file: URL, name: String, contentType: String) async throws -> Data {
    try await Task.detached {
      let scoped = file.startAccessingSecurityScopedResource()
      defer { if scoped { file.stopAccessingSecurityScopedResource() } }
      let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
      if let problem = pullRequestAttachmentProblem(
        fileName: name, contentType: contentType, size: UInt64(max(size, 0)))
      {
        throw AttachmentFailure(message: problem)
      }
      return try Data(contentsOf: file)
    }.value
  }
}

// MARK: - Detail Unavailable

/// The provider accounts to pick from, and why there is no PR to show, in the web panel's
/// words.
extension PullRequestDetailAdapter {
  /// The accounts the upstream repository can be reached with, offered only while it can't
  /// (the web's `GithubAccountSelector`): once it resolves, the account is right.
  static func unresolvedAccountChoices(_ detail: CreationLoad<PullRequestInfo>)
    -> [PullRequestAccount]
  {
    guard let info = detail.value, case .repositoryUnresolved = info.availability,
      info.capabilities.accountSwitching, info.accounts.count > 1
    else { return [] }
    return info.accounts
  }

  static func unavailable(_ info: PullRequestInfo) -> PullRequestDetailContent {
    let provider = info.providerName ?? "the git provider"
    let github = info.provider == "github"
    switch info.availability {
    case .notAGitRepository:
      return .unavailable(
        title: "Not a git repository",
        message:
          "This workspace isn\u{2019}t a git checkout, so there\u{2019}s no branch or PR to show.",
        systemImage: "arrow.triangle.branch")
    case .hostOutdated:
      return .unavailable(
        title: "Update your host",
        message: "The Pull Requests tab needs the host running Omnigent 0.13.0 or later.",
        systemImage: "arrow.down.circle")
    case .unsupportedRemote(let host):
      return .unavailable(
        title: "No supported remote", message: unsupportedRemote(host), systemImage: "server.rack")
    case .noCli(let cli):
      let label = github ? "GitHub CLI" : "\(info.providerName ?? "Git provider") CLI"
      return .unavailable(
        title: "\(label) not found",
        message: "Install the \(label) (`\(cli)`) on the host to see this branch\u{2019}s pull "
          + "request and CI status.",
        systemImage: "terminal")
    case .repositoryUnresolved(let hint):
      return .unavailable(
        title: "Can\u{2019}t reach the upstream repo",
        message: github
          ? "Pick the account to use, or run `gh auth status` on the host to confirm the GitHub "
            + "CLI is signed in."
          : hint ?? "Sign in to \(provider) on the host.",
        systemImage: "key", selectedAccount: info.selectedAccount)
    case .noPullRequest:
      return .unavailable(
        title: "No open PR for \(info.branch ?? "this branch")",
        message:
          "Pull requests created in this session appear here. You can also link an existing PR.",
        systemImage: "arrow.triangle.pull")
    case .ready, .unavailable:
      return .unavailable(
        title: "Pull request unavailable",
        message: info.warnings.first
          ?? "The host couldn\u{2019}t read this pull request from \(provider).",
        systemImage: "exclamationmark.circle")
    }
  }

  /// The web's note for a remote no provider claims: how to sign in to GitLab or GitHub
  /// Enterprise on it, or mark a GitHub SSH alias.
  static func unsupportedRemote(_ host: String?) -> String {
    guard let host else {
      return "Omnigent couldn\u{2019}t identify this workspace\u{2019}s git provider."
    }
    return "Omnigent couldn\u{2019}t identify the git provider for `\(host)`.\n\n"
      + "On the execution host, run `glab auth login --hostname \(host)` for GitLab or "
      + "`gh auth login --hostname \(host)` for GitHub Enterprise. For a GitHub SSH alias, run "
      + "`git config --local omnigent.gitprovider github` in this checkout, then refresh for "
      + "installation or sign-in help."
  }
}
