import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents
import OmnigentWorkspaceUI
import UniformTypeIdentifiers

enum PullRequestSandbox: Equatable {
  case awake, asleep, starting
  static func of(_ header: OmnigentCoreFFI.SessionHeader?) -> Self {
    guard let header, let settings = header.settings, settings.hostResumable == true,
      settings.hostOnline == false
    else { return .awake }
    let launching = SandboxAdapter.launchNote(header.sandboxLaunch).map { $0.standing != .failed }
    return header.status == .running || launching == true ? .starting : .asleep
  }
}
enum PullRequestAdapter {
  static let freshness: TimeInterval = 5 * 60
  static func state(_ panel: SessionPanelStore, now: Date = .now) -> PullRequestsPanelState {
    state(
      features: panel.features, featuresError: panel.featuresError,
      pullRequests: panel.displayedPullRequests, live: panel.liveConditions, now: now)
  }
  static func state(
    features: PanelFeatures?, featuresError: CoreError?,
    pullRequests: CreationLoad<SessionPullRequests>, live: [String: PullRequestCondition] = [:],
    now: Date = .now
  ) -> PullRequestsPanelState {
    guard let features else { return featuresError.map { .failed($0.message) } ?? .loading }
    guard features.pullRequests else { return .unsupported }
    return pullRequests.project(
      loading: .loading, failed: { .failed($0.message) },
      loaded: { list in
        .loaded(
          list.pullRequests.map { summary($0, live: live[$0.url], now: now) }, synced: list.synced)
      })
  }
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
    let relation: String? =
      switch pullRequest.relationship {
      case "created": "Created in this session"
      case "worked_on": "Worked on in this session"
      case "attached": "Linked to this session"
      case "inferred": "From the session's branch"
      default: nil
      }
    let checked: String? = (pullRequest.stateCheckedAt?.unixDate).flatMap { date in
      guard now.timeIntervalSince(date) >= freshness else { return nil }
      let relative = RelativeDateTimeFormatter()
      relative.unitsStyle = .short
      return "Checked \(relative.localizedString(for: date, relativeTo: now))"
    }
    let detail = [relation, checked].compactMap(\.self).joined(separator: " \u{00B7} ")
    let number = "\(pullRequest.numberPrefix)\(pullRequest.number)"
    var summary = PullRequestSummary(
      id: pullRequest.url, number: Int(clamping: pullRequest.number),
      title: pullRequest.title ?? "Pull request \(number)", repo: pullRequest.repository,
      url: pullRequest.url, status: status, detail: detail.isEmpty ? nil : detail)
    summary.numberPrefix = pullRequest.numberPrefix
    return summary
  }
  static func rows(_ panel: SessionPanelStore, sandbox: PullRequestSandbox) -> [String:
    PullRequestRowExtras]
  {
    let offline = panel.linkedHostOffline || sandbox != .awake
    var rows: [String: PullRequestRowExtras] = [:]
    for pullRequest in panel.displayedPullRequests.value?.pullRequests ?? [] {
      var row = PullRequestRowExtras()
      if offline {
        row.offline = PullRequestOfflineNote(
          title: offlineTitle(sandbox), hint: storedHint(pullRequest, sandbox: sandbox))
      } else if let checks = panel.liveChecks[pullRequest.url] {
        (row.failing, row.pending) = (Int(clamping: checks.failing), Int(clamping: checks.pending))
      } else if panel.liveConditions[pullRequest.url] != nil, pullRequest.status == .open {
        row.checksUnavailable = true
      }
      if let stats = panel.listStats[pullRequest.url] {
        if let added = stats.additions, let deleted = stats.deletions {
          row.diffSize = "+\(added) −\(deleted)"
        }
        (row.updatedAt, row.changedFiles) = (
          stats.updatedAt.flatMap { try? Date($0, strategy: .iso8601) }, stats.changedFiles
        )
      }
      if !row.isEmpty { rows[pullRequest.url] = row }
    }
    return rows
  }
  static func offlineTitle(_ sandbox: PullRequestSandbox) -> String {
    switch sandbox {
    case .awake: "Host offline"
    case .asleep: "Sandbox asleep"
    case .starting: "Sandbox starting"
    }
  }
  static func storedHint(_ pullRequest: SessionPullRequest, sandbox: PullRequestSandbox) -> String {
    let synced = pullRequest.stateCheckedAt.map {
      "Last sync time: \($0.unixDate.formatted(date: .abbreviated, time: .shortened)). "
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
  static func notSyncedHint(_ panel: SessionPanelStore, sandbox: PullRequestSandbox) -> String? {
    guard panel.pullRequests.value?.synced == false, panel.linkedHostOffline || sandbox != .awake
    else { return nil }
    let lead = "This session\u{2019}s PRs haven\u{2019}t synced to the server yet."
    return switch sandbox {
    case .awake: "\(lead) To load them, please reconnect the session\u{2019}s host."
    case .asleep: "\(lead) To load them, send a message to start the session\u{2019}s sandbox."
    case .starting: "\(lead) Starting the session\u{2019}s sandbox to load them."
    }
  }
  static func wording(_ panel: SessionPanelStore) -> PullRequestProviderWording {
    guard
      let named = panel.pullRequests.value?.pullRequests.first(where: { $0.providerName != nil }),
      let name = named.providerName
    else { return PullRequestProviderWording() }
    return PullRequestProviderWording(name: name, requestName: named.requestName ?? "pull request")
  }
}
enum PullRequestDetailAdapter {
  static func content(
    _ panel: SessionPanelStore, canEdit: Bool, sandbox: PullRequestSandbox = .awake
  ) -> PullRequestDetailContent? {
    guard panel.openPullRequest != nil else { return nil }
    if sandbox == .awake, let recovery = panel.hostRecovery { return hostRecovery(recovery) }
    if let stored = stored(panel, sandbox: sandbox) { return stored }
    let content = content(detail: panel.detail, files: panel.files.value, canEdit: canEdit)
    guard case .ready(var state) = content else { return content }
    let serves = panel.servesPullRequestMethod
    if let listed = panel.changes.value, listed.available { state.fileCount = listed.files.count }
    (state.canAttach, state.canEditDetails, state.canComment) = (
      state.canAttach && serves("UploadAttachment"),
      state.canEditDetails && serves("UpdatePullRequestDetails"),
      state.canComment && serves("CreateComment")
    )
    state.canEditLabels = state.canEditLabels && serves("ListLabels") && serves("UpdateLabels")
    state.canEditReviewers =
      state.canEditReviewers && serves("ListReviewerCandidates") && serves("UpdateReviewers")
    if !serves("MergePullRequestAsAccount") { state.mergeAccounts = [] }
    if case .autoMerge = state.merge {
      if !serves("DisableAutoMerge") { state.merge = nil }
    } else if !serves("GetMergeOptions") || !serves("MergePullRequest") {
      state.merge = nil
    }
    return .ready(state)
  }
  private static func hostRecovery(_ recovery: PullRequestHostRecovery) -> PullRequestDetailContent
  {
    switch recovery {
    case .waiting: .loading
    case .reconnecting:
      .hostRecovery(title: "Reconnecting to this session’s machine…", message: nil, retry: false)
    case .unreachable(let returned):
      .hostRecovery(
        title: "Can’t reach this session’s machine",
        message: returned
          ? "It came back online but isn’t answering yet."
          : "It didn’t answer. Check again in a moment.", retry: true)
    case .repository:
      .hostRecovery(
        title: "Checking this repository",
        message: "The session’s machine just came back online and is checking the repository.",
        retry: false)
    }
  }
  static func content(
    detail: CreationLoad<PullRequestInfo>, files: PullRequestFiles?, canEdit: Bool
  ) -> PullRequestDetailContent {
    detail.project(
      loading: .loading, failed: { .failed($0.message) },
      loaded: { info in
        guard let pullRequest = info.pullRequest else { return unavailable(info) }
        var state = PullRequestDetailViewState(detail: pullRequest, info: info, canEdit: canEdit)
        state.fileCount = files.map(\.files.count)
        return .ready(state)
      })
  }
  static func reviewerID(login: String, kind: ReviewerKind) -> String {
    PullRequestDetailViewState.reviewerID(login: login, kind: kind)
  }
  static func reviewerTarget(_ id: String) -> ReviewerTarget? {
    let parts = id.split(separator: ":", maxSplits: 1).map(String.init)
    guard parts.count == 2 else { return nil }
    return ReviewerTarget(login: parts[1], kind: parts[0] == "team" ? .team : .user)
  }
  static func stored(_ panel: SessionPanelStore, sandbox: PullRequestSandbox = .awake)
    -> PullRequestDetailContent?
  {
    let asleep = sandbox != .awake && panel.detail.value?.pullRequest == nil
    guard let url = panel.openPullRequest, panel.detail.error?.isHostOffline == true || asleep,
      let pullRequest = panel.pullRequests.value?.pullRequests.first(where: { $0.url == url })
    else { return nil }
    let number = "\(pullRequest.numberPrefix)\(pullRequest.number)"
    return .stored(
      PullRequestStoredViewState(
        url: pullRequest.url,
        title: pullRequest.title?.trimmedNonEmpty ?? "\(pullRequest.repository) \(number)",
        numberLabel: number, repository: pullRequest.repository,
        status: PullRequestAdapter.summary(pullRequest).status,
        providerName: pullRequest.providerName ?? "GitHub",
        hint: PullRequestAdapter.storedHint(pullRequest, sandbox: sandbox)))
  }
  static func unresolvedAccountChoices(_ detail: CreationLoad<PullRequestInfo>)
    -> [PullRequestAccount]
  {
    guard let info = detail.value, case .repositoryUnresolved = info.availability,
      info.capabilities.accountSwitching, info.accounts.count > 1
    else { return [] }
    return info.accounts
  }
  static func unavailable(_ info: PullRequestInfo) -> PullRequestDetailContent {
    let (provider, github) = (info.providerName ?? "the git provider", info.provider == "github")
    return switch info.availability {
    case .notAGitRepository:
      .unavailable(
        title: "Not a git repository",
        message:
          "This workspace isn\u{2019}t a git checkout, so there\u{2019}s no branch or PR to show.",
        systemImage: "arrow.triangle.branch")
    case .hostOutdated:
      .unavailable(
        title: "Update your host",
        message: "The Pull Requests tab needs the host running Omnigent 0.13.0 or later.",
        systemImage: "arrow.down.circle")
    case .unsupportedRemote(let host):
      .unavailable(
        title: "No supported remote",
        message: host.map {
          "Omnigent couldn\u{2019}t identify the git provider for `\($0)`.\n\n"
            + "On the execution host, run `glab auth login --hostname \($0)` for GitLab or "
            + "`gh auth login --hostname \($0)` for GitHub Enterprise. For a GitHub SSH alias, run "
            + "`git config --local omnigent.gitprovider github` in this checkout, then refresh for "
            + "installation or sign-in help."
        } ?? "Omnigent couldn\u{2019}t identify this workspace\u{2019}s git provider.",
        systemImage: "server.rack")
    case .noCli(let cli):
      .unavailable(
        title: "\(github ? "GitHub CLI" : "\(info.providerName ?? "Git provider") CLI") not found",
        message:
          "Install the \(github ? "GitHub CLI" : "\(info.providerName ?? "Git provider") CLI") "
          + "(`\(cli)`) on the host to see this branch\u{2019}s pull request and CI status.",
        systemImage: "terminal")
    case .repositoryUnresolved(let hint):
      .unavailable(
        title: "Can\u{2019}t reach the upstream repo",
        message: github
          ? "Pick the account to use, or run `gh auth status` on the host to confirm the GitHub "
            + "CLI is signed in." : hint ?? "Sign in to \(provider) on the host.",
        systemImage: "key", selectedAccount: info.selectedAccount)
    case .noPullRequest:
      .unavailable(
        title: "No open PR for \(info.branch ?? "this branch")",
        message:
          "Pull requests created in this session appear here. You can also link an existing PR.",
        systemImage: "arrow.triangle.pull")
    case .ready, .unavailable:
      .unavailable(
        title: "Pull request unavailable",
        message: info.warnings.first
          ?? "The host couldn\u{2019}t read this pull request from \(provider).",
        systemImage: "exclamationmark.circle")
    }
  }
}
enum PullRequestAttachments {
  nonisolated private struct Failure: Error { let message: String }
  static func upload(_ file: URL, to panel: SessionPanelStore) async -> PullRequestAttachmentOutcome
  {
    let name = file.lastPathComponent
    let contentType =
      UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
    let data: Data
    do {
      data = try await Task.detached {
        let scoped = file.startAccessingSecurityScopedResource()
        defer { if scoped { file.stopAccessingSecurityScopedResource() } }
        let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        if let problem = pullRequestAttachmentProblem(
          fileName: name, contentType: contentType, size: UInt64(max(size, 0)))
        {
          throw Failure(message: problem)
        }
        return try Data(contentsOf: file)
      }.value
    } catch let failure as Failure {
      return .failed(failure.message)
    } catch { return .failed("Couldn\u{2019}t attach \(name): \(error.localizedDescription)") }
    return
      switch await panel.uploadAttachment(fileName: name, contentType: contentType, data: data)
    {
    case .success(let markdown): .attached(markdown: markdown)
    case .failure(let error): .failed("Couldn\u{2019}t attach \(name): \(error.message)")
    }
  }
}
enum ReviewThreadsAdapter {
  struct Permissions {
    var canCreate: Bool
    var canCommentLocally: Bool
    var canEdit: Bool
  }
  struct Placement {
    let environment: NativeViewContext
    let threads: [ReviewThread]
    let localComments: [LocalReviewComment]
    let matching: Bool
    let draft: ReviewThreadDraft?
    let newThread: PullRequestNewThreadState?
    let replies: [String: String]
    let permissions: Permissions
    let caps: PullRequestCapabilities
    let earlierShown: Set<String>
    let actions: PullRequestReviewActions
    let localActions: PullRequestLocalCommentActions
    let isEarlier: @MainActor (LocalReviewComment) -> Bool
    let viewer: String?
  }
  static func permissions(_ panel: SessionPanelStore, canEdit: Bool) -> Permissions {
    let (info, patch, revision) = (panel.detail.value, panel.files.value, panel.reviewRevision)
    let pullRequest = info?.pullRequest
    let open = pullRequest.map { $0.status == .open || $0.status == .draft } ?? false
    let atPatch =
      pullRequest?.headSha != nil && pullRequest?.baseSha != nil
      && patch?.headSha == pullRequest?.headSha && patch?.baseSha == pullRequest?.baseSha
    return Permissions(
      canCreate: canEdit && info?.capabilities.reviewThreadCreation == true && open && atPatch
        && panel.reviewThreads.value != nil,
      canCommentLocally: canEdit && panel.offersLocalComments && revision.head != nil
        && revision.base != nil, canEdit: canEdit)
  }
  static func annotations(
    _ panel: SessionPanelStore, files: [StackedDiffFile], permissions: Permissions,
    in environment: NativeViewContext = .init()
  ) -> StackedDiffAnnotations {
    var annotations = StackedDiffAnnotations()
    guard let info = panel.detail.value, info.pullRequest != nil else { return annotations }
    let context = placement(panel, info: info, permissions: permissions, in: environment)
    for file in files { place(file, context, into: &annotations) }
    annotations.selection = panel.newReviewThread.map {
      DiffLineSelection(
        path: $0.path, side: $0.side == .left ? .old : .new, start: $0.start, end: $0.end,
        hunk: $0.hunk)
    }
    if permissions.canCreate || permissions.canCommentLocally {
      let forced: ReviewCommentDestination? = permissions.canCreate ? nil : .agent
      annotations.select = { lines in
        panel.selectReviewLines(
          ReviewThreadDraft(
            path: lines.path, side: lines.side == .old ? .left : .right, start: lines.start,
            end: lines.end, hunk: lines.hunk), destination: forced)
      }
    }
    return annotations
  }
  static func placement(
    _ panel: SessionPanelStore, info: PullRequestInfo, permissions: Permissions,
    in environment: NativeViewContext = .init()
  ) -> Placement {
    let (pullRequest, page) = (info.pullRequest, panel.reviewThreads.value)
    var local = PullRequestLocalCommentActions()
    local.isBusy = panel.pendingEdit != nil
    if permissions.canEdit {
      local.edit = callbackAction { await panel.editLocalComment($0, body: $1) }
      local.delete = asyncAction(panel.deleteLocalComment)
    }
    return Placement(
      environment: environment, threads: info.capabilities.reviewThreads ? page?.threads ?? [] : [],
      localComments: panel.openLocalComments,
      matching: page.map {
        $0.headSha == pullRequest?.headSha && $0.baseSha == pullRequest?.baseSha
      } ?? false, draft: panel.newReviewThread,
      newThread: panel.newReviewThread.map { draft in
        var state = PullRequestNewThreadState(
          lineLabel: PullRequestReviewThreadState.lineLabel(
            old: draft.side == .left, start: draft.start, end: draft.end), body: draft.body,
          problem: draft.body.isEmpty ? nil : reviewCommentProblem(body: draft.body))
        (state.toAgent, state.offersProvider, state.offersAgent, state.isStale) = (
          draft.destination == .agent, permissions.canCreate, permissions.canCommentLocally,
          panel.newReviewThreadIsStale
        )
        return state
      }, replies: panel.reviewReplies, permissions: permissions, caps: info.capabilities,
      earlierShown: panel.changesView.shownEarlierComments,
      actions: actions(panel, permissions: permissions, caps: info.capabilities, in: environment),
      localActions: local, isEarlier: { panel.isEarlier($0) }, viewer: panel.viewedScope?()?.user)
  }
  private static func place(
    _ file: StackedDiffFile, _ context: Placement, into annotations: inout StackedDiffAnnotations
  ) {
    let paths = Set([file.path, file.previousPath, file.diff?.oldPath].compactMap(\.self))
    let earlierShown = context.earlierShown.contains(file.path)
    var placed: [DiffLineAnchor: [PullRequestReviewThreadState]] = [:]
    var placedLocal: [DiffLineAnchor: [PullRequestLocalCommentState]] = [:]
    var unplaced: [PullRequestReviewThreadState] = []
    var unplacedLocal: [PullRequestLocalCommentState] = []
    for thread in context.threads where paths.contains(thread.path) {
      guard !thread.outdated || earlierShown else { continue }
      var state = threadState(
        thread, reply: context.replies[thread.id], canEdit: context.permissions.canEdit,
        caps: context.caps)
      state.suggestionSource = suggestionSource(thread, file: context.matching ? file.diff : nil)
      if context.matching, let diff = file.diff,
        let anchor = anchor(thread, in: diff, path: file.path)
      {
        placed[anchor, default: []].append(state)
      } else {
        unplaced.append(withContext(state, thread))
      }
    }
    for comment in context.localComments where comment.path == file.path {
      let earlier = context.isEarlier(comment)
      guard !earlier || earlierShown else { continue }
      let state = localState(comment, earlier: earlier, context: context)
      if !earlier, let diff = file.diff, let anchor = anchor(comment, in: diff, path: file.path) {
        placedLocal[anchor, default: []].append(state)
      } else {
        unplacedLocal.append(state)
      }
    }
    let newAnchor = context.draft.flatMap {
      $0.path == file.path
        ? DiffLineAnchor(path: $0.path, side: $0.side == .left ? .old : .new, line: $0.end) : nil
    }
    for anchor in Set(placed.keys).union(placedLocal.keys).union(newAnchor.map { [$0] } ?? []) {
      annotations.lines[anchor] = PullRequestReviewThreadsView(
        threads: placed[anchor] ?? [], newThread: anchor == newAnchor ? context.newThread : nil,
        localComments: placedLocal[anchor] ?? [], actions: context.actions,
        localActions: context.localActions
      ).reviewSlot(in: context.environment)
    }
    if !unplaced.isEmpty || !unplacedLocal.isEmpty {
      annotations.files[file.path] = PullRequestReviewThreadsView(
        threads: unplaced, localComments: unplacedLocal, actions: context.actions,
        localActions: context.localActions
      ).reviewSlot(in: context.environment)
    }
  }
  private static func actions(
    _ panel: SessionPanelStore, permissions: Permissions, caps: PullRequestCapabilities,
    in environment: NativeViewContext
  ) -> PullRequestReviewActions {
    var actions = PullRequestReviewActions()
    actions.commentTools = {
      PublishedCommentControl.view(
        panel, canEdit: permissions.canEdit, thread: $0, id: $1, in: environment)
    }
    actions.resolution = { thread in
      guard permissions.canEdit, let action = panel.resolutionAction(thread) else { return nil }
      return ContentAction(
        action == .resolve ? "Resolve conversation" : "Reopen conversation",
        in: environment.enabled(!panel.isPullRequestBusy),
        action: asyncAction { await panel.setThreadResolution(action == .resolve, thread: thread) })
    }
    actions.isBusy = panel.isPullRequestBusy
    if panel.offersPendingReview {
      actions.canPublishImmediately = panel.canPublishReviewComment
      if permissions.canEdit && panel.canAddPendingReviewDraft {
        actions.stageTitle =
          panel.pendingReview.value?.review == nil ? "Start a review" : "Add to review"
        actions.stage = asyncAction { await panel.addPendingReviewDraft(thread: $0) }
      }
    }
    (actions.account, actions.providerName, actions.loadOlder) = (
      panel.detail.value?.selectedAccount, panel.detail.value?.providerName ?? "GitHub",
      asyncAction(panel.loadOlderReviewComments)
    )
    guard permissions.canEdit else { return actions }
    if caps.reviewThreadReplies {
      actions.setReply = { panel.setReviewReply($1, for: $0) }
      actions.reply = asyncAction(panel.replyToReviewThread)
    }
    if permissions.canCreate || permissions.canCommentLocally || panel.newReviewThread != nil {
      (actions.setNewBody, actions.postNew, actions.cancelNew) = (
        panel.setNewReviewThreadBody, asyncAction(panel.startReviewThread),
        panel.cancelNewReviewThread
      )
    }
    if permissions.canCommentLocally {
      actions.setNewToAgent = { panel.setNewReviewThreadDestination($0 ? .agent : .github) }
    }
    return actions
  }
  private static func anchor(
    _ thread: ReviewThread, in file: OmnigentWorkspaceUI.FileDiff, path: String
  ) -> DiffLineAnchor? {
    guard !thread.outdated, !thread.onFile, let line = thread.line, let side = thread.side else {
      return nil
    }
    let old = side == .left
    return file.hunks.contains { shows($0, line, old: old) }
      ? DiffLineAnchor(path: path, side: old ? .old : .new, line: line) : nil
  }
  private static func anchor(
    _ comment: LocalReviewComment, in file: OmnigentWorkspaceUI.FileDiff, path: String
  ) -> DiffLineAnchor? {
    let (old, start) = (
      comment.anchor.side == .left, comment.anchor.startLine ?? comment.anchor.line
    )
    guard let hunk = file.hunks.first(where: { shows($0, comment.anchor.line, old: old) }),
      shows(hunk, start, old: old)
    else { return nil }
    return DiffLineAnchor(path: path, side: old ? .old : .new, line: comment.anchor.line)
  }
  private static func shows(_ hunk: OmnigentWorkspaceUI.DiffHunk, _ line: UInt64, old: Bool) -> Bool
  {
    hunk.lines.contains {
      old ? $0.kind != .added && $0.oldNumber == line : $0.kind != .removed && $0.newNumber == line
    }
  }
  static func threadState(
    _ thread: ReviewThread, reply: String?, canEdit: Bool, caps: PullRequestCapabilities
  ) -> PullRequestReviewThreadState {
    PullRequestReviewThreadState(
      thread: thread, canReply: canEdit && caps.reviewThreadReplies && thread.canReply,
      reply: reply ?? "")
  }
  static func localState(_ comment: LocalReviewComment, earlier: Bool, context: Placement)
    -> PullRequestLocalCommentState
  {
    PullRequestLocalCommentState(
      id: comment.id,
      lineLabel: PullRequestLocalCommentState.lineLabel(
        old: comment.anchor.side == .left, start: comment.anchor.startLine, end: comment.anchor.line
      ), earlier: earlier, addressed: comment.status == "addressed", body: comment.body,
      canEdit: context.permissions.canEdit
        && (comment.author == nil || comment.author == context.viewer))
  }
  static func withContext(_ state: PullRequestReviewThreadState, _ thread: ReviewThread)
    -> PullRequestReviewThreadState
  {
    var state = state
    state.showsOriginalContext = !thread.diffHunk.isEmpty
    return state
  }
  private static func suggestionSource(_ thread: ReviewThread, file: OmnigentWorkspaceUI.FileDiff?)
    -> PullRequestSuggestionSource?
  {
    guard thread.comments.comments.contains(where: { $0.body.contains("suggestion") }),
      !thread.onFile, let side = thread.side, thread.startSide == nil || thread.startSide == side
    else { return nil }
    let old = side == .left
    if let file, !thread.outdated, let end = thread.line,
      file.path == thread.path || file.oldPath == thread.path
    {
      let start = thread.startLine ?? end
      let lines = lines(in: file, old: old, from: start, to: end)
      if !lines.isEmpty {
        return PullRequestSuggestionSource(line: start, lines: lines, original: false)
      }
    }
    guard let end = thread.originalLine, !thread.diffHunk.isEmpty else { return nil }
    let start = thread.originalStartLine ?? end
    let hunk = thread.diffHunk.hasSuffix("\n") ? thread.diffHunk : thread.diffHunk + "\n"
    let patch = "diff --git a/review b/review\n--- a/review\n+++ b/review\n\(hunk)"
    guard let parsed = try? parseUnifiedDiff(patch: patch).first else { return nil }
    let lines = lines(in: WorkspaceMapping.fileDiff(parsed), old: old, from: start, to: end)
    return lines.isEmpty
      ? nil : PullRequestSuggestionSource(line: start, lines: lines, original: true)
  }
  private static func lines(
    in file: OmnigentWorkspaceUI.FileDiff, old: Bool, from start: UInt64, to end: UInt64
  ) -> [String] {
    guard start >= 1, end >= start else { return [] }
    var byNumber: [UInt64: String] = [:]
    for line in file.hunks.flatMap(\.lines) {
      let number = old ? line.oldNumber : line.newNumber
      guard let number, (start...end).contains(number),
        old ? line.kind != .added : line.kind != .removed
      else { continue }
      byNumber[number] = line.text
    }
    let lines = (start...end).compactMap { byNumber[$0] }
    return lines.count == Int(end - start + 1) ? lines : []
  }
}
extension PageContent {
  func reviewSlot(in context: NativeViewContext) -> WorkspaceReviewSlot {
    { reusable in
      if let reusable {
        self.update(reusable, in: context)
        return reusable
      }
      return self.makeView(in: context)
    }
  }
}
enum PullRequestChangesAdapter {
  private static let uriComponent = CharacterSet(
    charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()")
  static func view(
    _ panel: SessionPanelStore, canEdit: Bool, openCommitInTab: (@MainActor (String) -> Void)? = nil
  ) -> @MainActor (NativeView?, NativeViewContext) -> NativeView {
    let adapter = ChangesPage(panel: panel, canEdit: canEdit, openCommitInTab: openCommitInTab)
    return { mounted, context in
      if let current = mounted as? PageAdapterContent<ChangesPage> {
        adapter.update(current, in: context)
        return current
      }
      return adapter.makeView(in: context)
    }
  }
  private struct Inputs {
    let panel: SessionPanelStore
    let canEdit: Bool
    let environment: NativeViewContext
    let files: [StackedDiffFile]
    let visible: [StackedDiffFile]
    let viewed: PullRequestViewedState
    let isLoading: Bool
    let error: String?
    let patchUnavailable: String?
    let unavailable: Bool
    let patchReady: Bool
    init(_ panel: SessionPanelStore, canEdit: Bool, in context: NativeViewContext) {
      (environment, self.panel, self.canEdit, files, visible) = (
        context, panel, canEdit, panel.listedFiles, panel.visibleFiles
      )
      viewed =
        panel.isReviewing && panel.viewedAvailable ? panel.viewedState : PullRequestViewedState()
      if panel.showsPatchView {
        let patch = panel.activeStackPatch ?? panel.commitPatch
        (isLoading, error, patchUnavailable, patchReady, unavailable) = (
          patch.isLoading, panel.staleStackDiff ? panel.stackDiffNotice : patch.errorMessage,
          patch.value?.unavailable, patch.value != nil, false
        )
      } else {
        let (list, patch) = (panel.changes, panel.files)
        (isLoading, error, patchUnavailable, patchReady) = (
          list.isLoading || patch.isLoading || list == .idle,
          list.errorMessage ?? patch.errorMessage, patch.value?.unavailable, patch.value != nil
        )
        unavailable = list.value.map { !$0.available || $0.hasMore || $0.warning != nil } ?? false
      }
    }
  }
  static func state(
    _ panel: SessionPanelStore, canEdit: Bool, in context: NativeViewContext = .init()
  ) -> PullRequestChangesState {
    let inputs = Inputs(panel, canEdit: canEdit, in: context)
    var state = PullRequestChangesState()
    let (files, view, mode, reviewing) = (
      inputs.files, panel.changesView, panel.changesMode, panel.isReviewing
    )
    let threads = reviewing ? panel.reviewThreads.value?.threads ?? [] : []
    state.showsFileControls = !files.isEmpty && mode != .commits
    if panel.commitsSupported {
      (state.offersCommits, state.showsCommitList) = (true, mode != .changes)
      if mode == .changes { state.changesSince = changesSince(panel) }
    }
    (state.canNavigateThreads, state.isLoadingThreads, state.layout) = (
      threads.contains { !$0.resolved }, reviewing && panel.reviewThreads.isLoading,
      panel.diffLayout
    )
    state.allCollapsed =
      !inputs.visible.isEmpty && inputs.visible.allSatisfy { panel.isCollapsed($0.path) }
    if mode != .commits {
      let results = panel.findResults
      var find = PullRequestFindState()
      (find.isOpen, find.query, find.matchCase, find.regex, find.total) = (
        view.find.isOpen, view.find.query, view.find.matchCase, view.find.regex,
        results.visible.matches.count
      )
      find.status = DiffFind.status(
        query: view.find.query, result: results.visible,
        position: panel.activeFindIndex(results.visible.matches).map { $0 + 1 } ?? 0)
      let hidden = results.hidden.matches.count
      if hidden > 0 {
        find.hidden = "+\(hidden)\(results.hidden.truncated ? "+" : "") in hidden files"
      }
      state.find = find
    }
    if !files.isEmpty, reviewing, panel.viewedAvailable {
      state.progress = PullRequestViewedProgress(
        viewed: files.count { inputs.viewed.viewed.contains($0.path) }, total: files.count,
        partial: panel.changes.value?.hasMore == true, hideViewed: view.hideViewed)
    }
    if case .commit(let sha) = mode {
      let neighbours = panel.openCommitNeighbours
      state.commitBar = PullRequestCommitBarState(
        sha: sha, title: neighbours.commit?.title, previous: neighbours.previous?.sha,
        next: neighbours.next?.sha)
    }
    notices(inputs, into: &state)
    (state.pathFilter, state.offersFilter, state.activePath, state.viewedPaths, state.treeLoading) =
      (
        view.pathFilter, !files.isEmpty, view.topPath ?? inputs.visible.first?.path,
        reviewing ? inputs.viewed.viewed : [], inputs.isLoading
      )
    state.treeFiles = inputs.visible.map {
      PullRequestTreeFile(path: $0.path, kind: $0.kind, added: $0.added, removed: $0.removed)
    }
    if let error = inputs.error {
      state.treeMessage = error
    } else if files.isEmpty, !inputs.isLoading {
      state.treeMessage = inputs.unavailable ? "Changed files are unavailable." : emptyText(panel)
    }
    state.body = mode == .commits ? .commits(commitsState(panel)) : body(inputs)
    state.localCommentsFailed = panel.localComments.error != nil
    return state
  }
  private static func emptyText(_ panel: SessionPanelStore) -> String {
    let commit = if case .commit = panel.changesMode { true } else { false }
    let since = panel.sinceSha != nil
    if panel.activeStackPatch != nil { return "This pull request has no changes since its parent." }
    if commit || since, panel.commitPatch == .idle {
      return "This commit's diff can't be read here."
    }
    if since { return "No changes since that commit." }
    return commit ? "This commit has no file changes." : "No changes vs base."
  }
  private static func body(_ inputs: Inputs) -> PullRequestChangesBody {
    let (panel, view) = (inputs.panel, inputs.panel.changesView)
    if let error = inputs.error { return .message(error, isLoading: false, action: nil) }
    if let unavailable = inputs.patchUnavailable {
      return .message(unavailable, isLoading: false, action: nil)
    }
    if inputs.files.isEmpty || !inputs.patchReady {
      if inputs.isLoading || !inputs.patchReady && !inputs.files.isEmpty {
        return .message("Loading changes\u{2026}", isLoading: true, action: nil)
      }
      return .message(
        inputs.unavailable ? "Changed files are unavailable." : emptyText(panel), isLoading: false,
        action: nil)
    }
    let matching = ChangedPathFilter.filter(inputs.files, query: view.pathFilter).count
    if view.hideViewed, panel.isReviewing, inputs.visible.isEmpty, matching > 0 {
      return .message(
        "All \(matching) files viewed", isLoading: false,
        action: ("Show viewed", { panel.setHideViewed(false) }))
    }
    if inputs.visible.isEmpty {
      return .message(
        "No changed files match \"\(view.pathFilter.trimmedText)\"", isLoading: false,
        action: ("Clear filter", { panel.setPathFilter("") }))
    }
    var content = StackedDiffContent(files: inputs.visible)
    (content.layout, content.shownLargeFiles, content.scroll) = (
      panel.diffLayout, view.shownLargeFiles, view.scroll
    )
    content.collapsed = Set(inputs.visible.map(\.path).filter { panel.isCollapsed($0) })
    content.context = panel.showsPatchView ? [:] : panel.fileContext
    if let target = view.findTarget, target.target.kind == .line {
      let matches = panel.findResults.visible.matches
      if let index = panel.activeFindIndex(matches) {
        content.highlight = matches[index]
        content.shownLargeFiles.insert(matches[index].target.path)
      }
    }
    let reviewing = panel.isReviewing
    let permissions = ReviewThreadsAdapter.permissions(panel, canEdit: inputs.canEdit)
    content.annotations =
      reviewing
      ? ReviewThreadsAdapter.annotations(
        panel, files: inputs.visible, permissions: permissions, in: inputs.environment)
      : StackedDiffAnnotations()
    for file in inputs.visible {
      content.annotations.headers[file.path] = headerActions(
        panel, file: file, viewed: inputs.viewed, reviewing: reviewing
      ).reviewSlot(in: inputs.environment)
    }
    content.footer = unavailableSection(
      panel, files: inputs.files, permissions: permissions, in: inputs.environment)
    return .diff(content)
  }
  static func actions(_ panel: SessionPanelStore, canEdit: Bool) -> PullRequestChangesActions {
    var actions = PullRequestChangesActions()
    (actions.loadMoreThreads, actions.dismissResetNotice, actions.showCommits, actions.setSince) = (
      asyncAction(panel.loadMoreReviewThreads), panel.dismissViewedResetNotice,
      panel.setCommitsShown, panel.setSinceSha
    )
    actions.openSince = asyncAction(panel.loadCommits)
    actions.navigateThread = { panel.navigateUnresolvedThread(forward: $0) }
    actions.setLayout = { panel.diffLayout = $0 }
    actions.toggleAll = { panel.toggleAllCollapsed(panel.visibleFiles.map(\.path)) }
    actions.setFindOpen = { $0 ? panel.openFind() : panel.closeFind() }
    (actions.setFindQuery, actions.toggleMatchCase, actions.toggleRegex) = (
      panel.setFindQuery, panel.toggleFindMatchCase, panel.toggleFindRegex
    )
    actions.stepFind = { panel.stepFind(forward: $0) }
    (actions.showHidden, actions.setHideViewed) = (panel.showHiddenFiles, panel.setHideViewed)
    actions.backToCommits = { panel.setCommitsShown(true) }
    if panel.servesPullRequestMethod("GetCommitDiff") { actions.openCommit = panel.openCommit }
    (
      actions.setCommitQuery, actions.jumpToFile, actions.setPathFilter, actions.retryLocalComments
    ) = (
      panel.setCommitQuery, panel.jumpToFile, panel.setPathFilter,
      asyncAction(panel.loadLocalComments)
    )
    var diff = StackedDiffActions()
    (diff.toggle, diff.showLargeFile, diff.topFileChanged, diff.scrolled) = (
      panel.toggleCollapsed, panel.showLargeFile, panel.setTopFile, panel.scrollFinished
    )
    if !panel.showsPatchView {
      diff.expand = { path, gap, expansion in
        Task { await panel.expandContext(path, gap: gap, expansion) }
      }
    }
    actions.diff = diff
    return actions
  }
  private static func headerActions(
    _ panel: SessionPanelStore, file: StackedDiffFile, viewed: PullRequestViewedState,
    reviewing: Bool
  ) -> PullRequestFileActionsView {
    var state = fileActions(panel, file: file)
    let threads = panel.reviewThreads.value?.threads ?? []
    let earlier =
      reviewing
      && (threads.contains { ($0.path == file.path || $0.path == file.previousPath) && $0.outdated }
        || panel.openLocalComments.contains { $0.path == file.path && panel.isEarlier($0) })
    (state.hasEarlierComments, state.earlierCommentsShown) = (
      earlier, panel.changesView.shownEarlierComments.contains(file.path)
    )
    if reviewing {
      state.conversations = threads.count {
        ($0.path == file.path || $0.path == file.previousPath)
          && (!$0.outdated || state.earlierCommentsShown)
      }
      if panel.viewedAvailable {
        (state.offersViewed, state.viewed, state.changedSinceViewed) = (
          true, viewed.viewed.contains(file.path), viewed.changed.contains(file.path)
        )
      }
    }
    let shown = state.earlierCommentsShown
    let toggleEarlier: (@MainActor () -> Void)? =
      if earlier { { panel.setEarlierCommentsShown(file.path, !shown) } } else { nil }
    let toggleViewed: (@MainActor () -> Void)? =
      if state.offersViewed { { panel.toggleViewed(file.path) } } else { nil }
    return PullRequestFileActionsView(
      state: state, toggleEarlier: toggleEarlier, toggleViewed: toggleViewed)
  }
  private static func fileActions(_ panel: SessionPanelStore, file: StackedDiffFile)
    -> PullRequestFileActionsState
  {
    let info = panel.detail.value
    let providerName = info?.providerName ?? "GitHub"
    let baseRepository = repositoryURL(
      provider: info?.provider, pullRequest: panel.openPullRequest ?? "")
    let head =
      if case .commit(let sha) = panel.changesMode { sha } else { panel.changes.value?.headSha }
    let basis = panel.activeStackPatch == nil ? nil : panel.desiredStackDiff
    let parentRepository = basis.flatMap { basis -> String? in
      guard let name = basis.parentRepository, let repository = baseRepository,
        var parts = URLComponents(string: repository),
        name.wholeMatch(of: /[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+/) != nil,
        name.split(separator: "/").allSatisfy({ $0 != "." && $0 != ".." })
      else { return nil }
      parts.path = "/" + name
      return parts.url?.absoluteString
    }
    let (headRepo, baseRepo, headSHA, baseSHA) = (
      info?.pullRequest?.headRepositoryUrl, basis == nil ? baseRepository : parentRepository,
      basis == nil ? head : info?.pullRequest?.headSha,
      basis?.parentHead ?? (panel.showsPatchView ? nil : panel.changes.value?.baseSha)
    )
    let deleted = file.kind == .deleted
    let reason: String =
      if basis == nil, panel.showsPatchView, deleted {
        if case .commit = panel.changesMode {
          "Deleted in this commit"
        } else {
          "Deleted since that commit"
        }
      } else if baseRepository == nil {
        "Opening files isn\u{2019}t supported for \(providerName)"
      } else if let source = deleted ? baseRepo : headRepo {
        source.hasPrefix("https://") ? "Revision unknown" : "Repository URL isn\u{2019}t secure"
      } else { "Source repository unavailable" }
    var openURL: URL?
    if let repo = deleted ? baseRepo : headRepo, let sha = deleted ? baseSHA : headSHA,
      repo.hasPrefix("https://")
    {
      let path = deleted ? (file.renamedFrom ?? file.path) : file.path
      let encoded = path.split(separator: "/", omittingEmptySubsequences: false).map {
        $0.addingPercentEncoding(withAllowedCharacters: uriComponent) ?? String($0)
      }.joined(separator: "/")
      let address: String? =
        switch info?.provider {
        case "github": "\(repo)/blob/\(sha)/\(encoded)"
        case "gitlab": "\(repo)/-/blob/\(sha)/\(encoded)"
        case "azure_devops": "\(repo)?path=/\(encoded)&version=GC\(sha)"
        default: nil
        }
      openURL = address.flatMap(URL.init(string:))
    }
    return PullRequestFileActionsState(
      path: file.path, previousPath: file.renamedFrom, openLabel: "Open in \(providerName)",
      openURL: openURL, openUnavailable: reason)
  }
  private static func repositoryURL(provider: String?, pullRequest url: String) -> String? {
    let markers = [
      "github": "/pull/", "gitlab": "/-/merge_requests/", "azure_devops": "/pullrequest/",
    ]
    guard let provider, let marker = markers[provider],
      let range = url.range(of: marker, options: .backwards)
    else { return nil }
    let (repo, rest) = (String(url[..<range.lowerBound]), url[range.upperBound...])
    let number = rest.prefix { $0.isNumber }
    let after = rest.dropFirst(number.count)
    guard repo.hasPrefix("http://") || repo.hasPrefix("https://"), !number.isEmpty,
      after.isEmpty || after.first.map({ "/?#".contains($0) }) == true,
      repo.count > (repo.hasPrefix("https://") ? 8 : 7)
    else { return nil }
    return repo
  }
  private static func notices(_ inputs: Inputs, into state: inout PullRequestChangesState) {
    let (panel, files, view, reviewing) = (
      inputs.panel, inputs.files, inputs.panel.changesView, inputs.panel.isReviewing
    )
    if reviewing, panel.detail.value?.capabilities.reviewThreads == true {
      let page = panel.reviewThreads.value
      state.hasMoreThreads = page?.hasMore == true
      state.reviewNotice =
        panel.reviewThreads.error.map { "Couldn\u{2019}t load review conversations: \($0.message)" }
        ?? page?.warning
    }
    if panel.changesMode != .commits, !panel.showsPatchView, let list = panel.changes.value,
      list.hasMore || list.warning != nil
    {
      state.listingNotice = list.warning ?? "The changed-file list is incomplete."
    }
    if view.find.isOpen, inputs.patchReady, inputs.error == nil {
      let patchCount = files.count { $0.diff != nil }
      let withoutText = files.count - patchCount
      let truncated = !panel.showsPatchView && panel.changes.value?.hasMore == true
      let total =
        panel.showsPatchView
        ? files.count : panel.changes.value?.totalCount.map { Int($0) } ?? files.count
      if truncated || withoutText > 0 {
        state.coverageNote =
          "Search covers the fetched patch: \(patchCount) of \(total) files"
          + (withoutText > 0 ? ", \(withoutText) without text" : "")
      }
    }
    state.showsResetNotice =
      reviewing && files.contains { inputs.viewed.changed.contains($0.path) }
      && view.dismissedResetHead != panel.renderedHead
  }
  private static func commitsState(_ panel: SessionPanelStore) -> PullRequestCommitsState {
    var state = PullRequestCommitsState()
    (state.limit, state.query, state.numberPrefix) = (
      pullRequestCommitsLimit(), panel.changesView.commitQuery,
      panel.detail.value?.numberPrefix ?? "#"
    )
    switch panel.commits {
    case .idle: state.isUnavailable = !panel.commitsSupported
    case .loading: state.isLoading = true
    case .failed(let error): state.error = error.message
    case .loaded(let commits): (state.commits, state.hasMore) = (commits.commits, commits.hasMore)
    }
    return state
  }
  private static func changesSince(_ panel: SessionPanelStore) -> PullRequestChangesSinceState {
    var state = PullRequestChangesSinceState()
    let (head, commits) = (panel.changes.value?.headSha, panel.commits.value)
    let rows = commits?.commits ?? []
    (state.commits, state.numberPrefix, state.selected, state.isLoading, state.error) = (
      rows.filter { $0.sha != head }.reversed(), panel.detail.value?.numberPrefix ?? "#",
      panel.sinceSha, panel.commits.isLoading, panel.commits.error?.message
    )
    if let since = panel.sinceSha {
      state.label =
        rows.first { $0.sha == since }.map { "Since \($0.shortSha)" } ?? "Since a commit"
    }
    if commits?.hasMore == true {
      state.limitNote = "Only the first \(pullRequestCommitsLimit()) commits are listed"
    }
    return state
  }
  private static func unavailableSection(
    _ panel: SessionPanelStore, files: [StackedDiffFile],
    permissions: ReviewThreadsAdapter.Permissions, in environment: NativeViewContext
  ) -> WorkspaceReviewSlot? {
    guard panel.isReviewing, let info = panel.detail.value else { return nil }
    let context = ReviewThreadsAdapter.placement(
      panel, info: info, permissions: permissions, in: environment)
    let threads = context.threads.filter { thread in
      !files.contains {
        $0.path == thread.path || $0.previousPath == thread.path || $0.diff?.oldPath == thread.path
      }
    }
    let comments = context.localComments.filter { comment in
      !files.contains { $0.path == comment.path }
    }
    var paths: [String] = []
    for path in threads.map(\.path) + comments.map(\.path) where !paths.contains(path) {
      paths.append(path)
    }
    guard !paths.isEmpty else { return nil }
    let groups = paths.map { path -> PullRequestUnavailableComments in
      let isShown = panel.changesView.shownEarlierComments.contains(path)
      let hasEarlier =
        threads.contains { $0.path == path && $0.outdated }
        || comments.contains { $0.path == path && panel.isEarlier($0) }
      let actions: NativeView? =
        hasEarlier
        ? ContentAction(
          isShown ? "Hide earlier comments" : "Show earlier comments", in: context.environment
        ) { panel.setEarlierCommentsShown(path, !isShown) } : nil
      let shownThreads = threads.filter { $0.path == path && (!$0.outdated || isShown) }.map {
        ReviewThreadsAdapter.withContext(
          ReviewThreadsAdapter.threadState(
            $0, reply: context.replies[$0.id], canEdit: context.permissions.canEdit,
            caps: context.caps), $0)
      }
      let shownLocal = comments.filter { $0.path == path && (!panel.isEarlier($0) || isShown) }.map
      { ReviewThreadsAdapter.localState($0, earlier: panel.isEarlier($0), context: context) }
      return PullRequestUnavailableComments(
        path: path, actions: actions,
        comments: PullRequestReviewThreadsView(
          threads: shownThreads, localComments: shownLocal, actions: context.actions,
          localActions: context.localActions
        ).makeView(in: context.environment))
    }
    return PullRequestUnavailableCommentsView(groups: groups).reviewSlot(in: environment)
  }
}
private struct ChangesPage: PageAdapter {
  let panel: SessionPanelStore
  let canEdit: Bool
  let openCommitInTab: (@MainActor (String) -> Void)?
  var local = Local()
  var identity: AnyHashable { ObjectIdentifier(panel) }
  final class Local {
    let header = NativeSlot(content: nil)
    let body = NativeSlot(content: nil)
    let column: NativeStack
    init() {
      column = NativeStack(views: [header])
      column.append(body, share: 1)
    }
  }
  func render(in page: PageAdapterContent<Self>) {
    let context = page.context
    var commands = PullRequestChangesAdapter.actions(panel, canEdit: canEdit)
    if commands.openCommit != nil { commands.openCommitInTab = openCommitInTab }
    local.header.content =
      panel.changesMode == .changes
      ? panel.stackDiffBasis.map {
        PullRequestStackBaseControl(panel: panel, basis: $0).makeView(in: context)
      } : nil
    local.body.mount(
      PullRequestChangesView(
        state: PullRequestChangesAdapter.state(panel, canEdit: canEdit, in: context),
        actions: commands), in: context)
    page.show(local.column)
    page.load("stack", key: panel.desiredStackDiff) { [panel] in await panel.loadStackDiff() }
    page.load("threads", key: panel.openPullRequest) { [panel] in
      await panel.loadLocalComments()
      if panel.detail.value?.capabilities.reviewThreads == true { await panel.watchReviewThreads() }
    }
  }
}
