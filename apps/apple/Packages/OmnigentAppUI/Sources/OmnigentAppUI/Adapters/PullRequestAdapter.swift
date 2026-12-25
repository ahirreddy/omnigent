import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents
import OmnigentWorkspaceUI
import UniformTypeIdentifiers

enum PullRequestSandbox: Equatable {
  case awake, asleep, starting
  static func of(_ header: CoreHeader?) -> Self {
    guard let header, let settings = header.settings, settings.hostResumable == true,
      settings.hostOnline == false
    else { return .awake }
    let launching = SandboxAdapter.launchNote(header.sandboxLaunch).map { $0.standing != .failed }
    return header.status == .running || launching == true ? .starting : .asleep
  }
}
enum PullRequestAdapter {
  static let freshness: TimeInterval = 5 * 60
  static func state(_ panel: PanelStore, now: Date = .now) -> PullRequestsPanelState {
    state(
      features: panel.features, featuresError: panel.featuresError,
      pullRequests: panel.displayedPullRequests, live: panel.liveConditions, now: now)
  }
  static func state(
    features: PanelFeatures?, featuresError: CoreError?, pullRequests: Load<SessionPullRequests>,
    live: [String: PullRequestCondition] = [:], now: Date = .now
  ) -> PullRequestsPanelState {
    guard let features else { return featuresError.map { .failed($0.message) } ?? .loading }
    guard features.pullRequests else { return .unsupported }
    return pullRequests.project(
      loading: .loading, failed: { .failed($0.message) },
      loaded: {
        .loaded(
          $0.pullRequests.map { summary($0, live: live[$0.url], now: now) }, synced: $0.synced)
      })
  }
  static func summary(
    _ item: SessionPullRequest, live: PullRequestCondition? = nil, now: Date = .now
  ) -> PullRequestSummary {
    let stored: PullRequestSummary.Status =
      switch item.status {
      case .open: .open
      case .draft: .draft
      case .merged: .merged
      case .closed: .closed
      case .unknown: .unknown
      }
    let settled = stored == .merged || stored == .closed
    let status = live.map(\.summaryStatus).flatMap { settled ? nil : $0 } ?? stored
    let relation: String? =
      switch item.relationship {
      case "created": "Created in this session"
      case "worked_on": "Worked on in this session"
      case "attached": "Linked to this session"
      case "inferred": "From the session's branch"
      default: nil
      }
    let checked: String? = (item.stateCheckedAt?.unixDate).flatMap { date in
      guard now.timeIntervalSince(date) >= freshness else { return nil }
      let relative = RelativeDateTimeFormatter()
      relative.unitsStyle = .short
      return "Checked \(relative.localizedString(for: date, relativeTo: now))"
    }
    let detail = [relation, checked].compactMap(\.self).joined(separator: " \u{00B7} ")
    let number = "\(item.numberPrefix)\(item.number)"
    var summary = PullRequestSummary(
      id: item.url, number: Int(clamping: item.number),
      title: item.title ?? "Pull request \(number)", repo: item.repository, url: item.url,
      status: status, detail: detail.isEmpty ? nil : detail)
    summary.numberPrefix = item.numberPrefix
    return summary
  }
  static func rows(_ panel: PanelStore, sandbox: PullRequestSandbox) -> [String:
    PullRequestRowExtras]
  {
    let offline = panel.linkedHostOffline || sandbox != .awake
    var rows: [String: PullRequestRowExtras] = [:]
    for item in panel.displayedPullRequests.value?.pullRequests ?? [] {
      var row = PullRequestRowExtras()
      if offline {
        row.offline = PullRequestOfflineNote(
          title: offlineTitle(sandbox), hint: storedHint(item, sandbox: sandbox))
      } else if let checks = panel.liveChecks[item.url] {
        (row.failing, row.pending) = (Int(clamping: checks.failing), Int(clamping: checks.pending))
      } else if panel.liveConditions[item.url] != nil, item.status == .open {
        row.checksUnavailable = true
      }
      if let stats = panel.listStats[item.url] {
        if let add = stats.additions, let del = stats.deletions { row.diffSize = "+\(add) −\(del)" }
        row.updatedAt = stats.updatedAt.flatMap { try? Date($0, strategy: .iso8601) }
        row.changedFiles = stats.changedFiles
      }
      if !row.isEmpty { rows[item.url] = row }
    }
    return rows
  }
  static func offlineTitle(_ sandbox: PullRequestSandbox) -> String {
    sandbox == .awake ? "Host offline" : sandbox == .asleep ? "Sandbox asleep" : "Sandbox starting"
  }
  static func storedHint(_ item: SessionPullRequest, sandbox: PullRequestSandbox) -> String {
    let synced = item.stateCheckedAt.map {
      "Last sync time: \($0.unixDate.formatted(date: .abbreviated, time: .shortened)). "
    }
    let next =
      sandbox == .awake
      ? "To load the PR details, please reconnect the session\u{2019}s host."
      : sandbox == .asleep
        ? "To load the PR details, send a message to start the session\u{2019}s sandbox."
        : "Starting the session\u{2019}s sandbox. The PR details will load once it\u{2019}s back online."
    return (synced ?? "") + next
  }
  static func notSyncedHint(_ panel: PanelStore, sandbox: PullRequestSandbox) -> String? {
    guard panel.pullRequests.value?.synced == false, panel.linkedHostOffline || sandbox != .awake
    else { return nil }
    let lead = "This session\u{2019}s PRs haven\u{2019}t synced to the server yet."
    return sandbox == .awake
      ? "\(lead) To load them, please reconnect the session\u{2019}s host."
      : sandbox == .asleep
        ? "\(lead) To load them, send a message to start the session\u{2019}s sandbox."
        : "\(lead) Starting the session\u{2019}s sandbox to load them."
  }
  static func wording(_ panel: PanelStore) -> PullRequestProviderWording {
    guard
      let named = panel.pullRequests.value?.pullRequests.first(where: { $0.providerName != nil }),
      let name = named.providerName
    else { return PullRequestProviderWording() }
    return PullRequestProviderWording(name: name, requestName: named.requestName ?? "pull request")
  }
}
enum PullRequestDetailAdapter {
  static func content(_ panel: PanelStore, canEdit: Bool, sandbox: PullRequestSandbox = .awake)
    -> PullRequestDetailContent?
  {
    guard panel.openPullRequest != nil else { return nil }
    if sandbox == .awake, let recovery = panel.hostRecovery {
      return switch recovery {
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
    if let stored = stored(panel, sandbox: sandbox) { return stored }
    let content = content(detail: panel.detail, files: panel.files.value, canEdit: canEdit)
    guard case .ready(var state) = content else { return content }
    let (serves, listed) = (panel.serves, panel.changes.value)
    if let listed, listed.available { state.fileCount = listed.files.count }
    state.canAttach = state.canAttach && serves("UploadAttachment")
    state.canEditDetails = state.canEditDetails && serves("UpdatePullRequestDetails")
    state.canComment = state.canComment && serves("CreateComment")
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
  static func content(detail: Load<PullRequestInfo>, files: PullRequestFiles?, canEdit: Bool)
    -> PullRequestDetailContent
  {
    detail.project(
      loading: .loading, failed: { .failed($0.message) },
      loaded: { info in
        guard let item = info.pullRequest else { return unavailable(info) }
        var state = PullRequestDetailViewState(detail: item, info: info, canEdit: canEdit)
        state.fileCount = files.map(\.files.count)
        return .ready(state)
      })
  }
  static func reviewerID(login: String, kind: ReviewerKind) -> String {
    PullRequestDetailViewState.reviewerID(login: login, kind: kind)
  }
  static func reviewerTarget(_ id: String) -> ReviewerTarget? {
    let parts = id.split(separator: ":", maxSplits: 1).map(String.init)
    return parts.count == 2
      ? ReviewerTarget(login: parts[1], kind: parts[0] == "team" ? .team : .user) : nil
  }
  static func stored(_ panel: PanelStore, sandbox: PullRequestSandbox = .awake)
    -> PullRequestDetailContent?
  {
    let asleep = sandbox != .awake && panel.openPR == nil
    guard let url = panel.openPullRequest, panel.detail.error?.isHostOffline == true || asleep,
      let item = panel.pullRequests.value?.pullRequests.first(where: { $0.url == url })
    else { return nil }
    let number = "\(item.numberPrefix)\(item.number)"
    return .stored(
      PullRequestStoredViewState(
        url: item.url, title: item.title?.trimmedNonEmpty ?? "\(item.repository) \(number)",
        numberLabel: number, repository: item.repository,
        status: PullRequestAdapter.summary(item).status,
        providerName: item.providerName ?? "GitHub",
        hint: PullRequestAdapter.storedHint(item, sandbox: sandbox)))
  }
  static func unresolvedAccountChoices(_ detail: Load<PullRequestInfo>) -> [PullRequestAccount] {
    guard let info = detail.value, case .repositoryUnresolved = info.availability,
      info.capabilities.accountSwitching, info.accounts.count > 1
    else { return [] }
    return info.accounts
  }
  static func unavailable(_ info: PullRequestInfo) -> PullRequestDetailContent {
    let (provider, github) = (info.providerName ?? "the git provider", info.provider == "github")
    let cliName = github ? "GitHub CLI" : "\(info.providerName ?? "Git provider") CLI"
    func note(_ title: String, _ message: String, _ icon: String, account: String? = nil)
      -> PullRequestDetailContent
    { .unavailable(title: title, message: message, systemImage: icon, selectedAccount: account) }
    return switch info.availability {
    case .notAGitRepository:
      note(
        "Not a git repository",
        "This workspace isn\u{2019}t a git checkout, so there\u{2019}s no branch or PR to show.",
        "arrow.triangle.branch")
    case .hostOutdated:
      note(
        "Update your host",
        "The Pull Requests tab needs the host running Omnigent 0.13.0 or later.",
        "arrow.down.circle")
    case .unsupportedRemote(let host):
      note(
        "No supported remote",
        host.map {
          "Omnigent couldn\u{2019}t identify the git provider for `\($0)`.\n\n"
            + "On the execution host, run `glab auth login --hostname \($0)` for GitLab or "
            + "`gh auth login --hostname \($0)` for GitHub Enterprise. For a GitHub SSH alias, run "
            + "`git config --local omnigent.gitprovider github` in this checkout, then refresh for "
            + "installation or sign-in help."
        } ?? "Omnigent couldn\u{2019}t identify this workspace\u{2019}s git provider.",
        "server.rack")
    case .noCli(let cli):
      note(
        "\(cliName) not found",
        "Install the \(cliName) (`\(cli)`) on the host to see this branch\u{2019}s pull request and CI status.",
        "terminal")
    case .repositoryUnresolved(let hint):
      note(
        "Can\u{2019}t reach the upstream repo",
        github
          ? "Pick the account to use, or run `gh auth status` on the host to confirm the GitHub "
            + "CLI is signed in." : hint ?? "Sign in to \(provider) on the host.", "key",
        account: info.selectedAccount)
    case .noPullRequest:
      note(
        "No open PR for \(info.branch ?? "this branch")",
        "Pull requests created in this session appear here. You can also link an existing PR.",
        "arrow.triangle.pull")
    case .ready, .unavailable:
      note(
        "Pull request unavailable",
        info.warnings.first ?? "The host couldn\u{2019}t read this pull request from \(provider).",
        "exclamationmark.circle")
    }
  }
}
enum PullRequestAttachments {
  nonisolated private struct Failure: Error { let message: String }
  static func upload(_ file: URL, to panel: PanelStore) async -> PullRequestAttachmentOutcome {
    let name = file.lastPathComponent
    let type =
      UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
    let data: Data
    do {
      data = try await Task.detached {
        let scoped = file.startAccessingSecurityScopedResource()
        defer { if scoped { file.stopAccessingSecurityScopedResource() } }
        let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        if let problem = pullRequestAttachmentProblem(
          fileName: name, contentType: type, size: UInt64(max(size, 0)))
        {
          throw Failure(message: problem)
        }
        return try Data(contentsOf: file)
      }.value
    } catch let failure as Failure { return .failed(failure.message) } catch {
      return .failed("Couldn\u{2019}t attach \(name): \(error.localizedDescription)")
    }
    return switch await panel.uploadAttachment(fileName: name, contentType: type, data: data) {
    case .success(let markdown): .attached(markdown: markdown)
    case .failure(let error): .failed("Couldn\u{2019}t attach \(name): \(error.message)")
    }
  }
}
enum ReviewThreadsAdapter {
  struct Permissions { var canCreate, canCommentLocally, canEdit: Bool }
  struct Placement {
    let environment: ViewContext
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
    func view(
      _ rows: [PullRequestReviewThreadState], new: PullRequestNewThreadState? = nil,
      local: [PullRequestLocalCommentState]
    ) -> PullRequestReviewThreadsView {
      PullRequestReviewThreadsView(
        threads: rows, newThread: new, localComments: local, actions: actions,
        localActions: localActions)
    }
  }
  static func permissions(_ panel: PanelStore, canEdit: Bool) -> Permissions {
    let (info, patch, revision) = (panel.detail.value, panel.files.value, panel.reviewRevision)
    let item = info?.pullRequest
    let open = item.map { $0.status == .open || $0.status == .draft } ?? false
    let atPatch =
      item?.headSha != nil && item?.baseSha != nil && patch?.headSha == item?.headSha
      && patch?.baseSha == item?.baseSha
    return Permissions(
      canCreate: canEdit && info?.capabilities.reviewThreadCreation == true && open && atPatch
        && panel.reviewThreads.value != nil,
      canCommentLocally: canEdit && panel.offersLocalComments && revision.head != nil
        && revision.base != nil, canEdit: canEdit)
  }
  static func annotations(
    _ panel: PanelStore, files: [StackedDiffFile], permissions: Permissions,
    in environment: ViewContext = .init()
  ) -> StackedDiffAnnotations {
    var annotations = StackedDiffAnnotations()
    guard let info = panel.detail.value, info.pullRequest != nil else { return annotations }
    let ctx = placement(panel, info: info, permissions: permissions, in: environment)
    for file in files {
      let paths = Set([file.path, file.previousPath, file.diff?.oldPath].compactMap(\.self))
      let earlierShown = ctx.earlierShown.contains(file.path)
      var placed: [DiffLineAnchor: [PullRequestReviewThreadState]] = [:]
      var placedLocal: [DiffLineAnchor: [PullRequestLocalCommentState]] = [:]
      var unplaced: [PullRequestReviewThreadState] = []
      var unplacedLocal: [PullRequestLocalCommentState] = []
      for thread in ctx.threads
      where paths.contains(thread.path) && (!thread.outdated || earlierShown) {
        var state = threadState(
          thread, reply: ctx.replies[thread.id], canEdit: ctx.permissions.canEdit, caps: ctx.caps)
        state.suggestionSource = suggestionSource(thread, file: ctx.matching ? file.diff : nil)
        if ctx.matching, let diff = file.diff, !thread.outdated, !thread.onFile,
          let line = thread.line, let side = thread.side,
          diff.hunks.contains(where: { shows($0, line, old: side == .left) })
        {
          placed[
            DiffLineAnchor(path: file.path, side: side == .left ? .old : .new, line: line),
            default: []
          ].append(state)
        } else {
          unplaced.append(withContext(state, thread))
        }
      }
      for comment in ctx.localComments where comment.path == file.path {
        let earlier = ctx.isEarlier(comment)
        guard !earlier || earlierShown else { continue }
        let state = localState(comment, earlier: earlier, context: ctx)
        let (old, start) = (
          comment.anchor.side == .left, comment.anchor.startLine ?? comment.anchor.line
        )
        if !earlier, let diff = file.diff,
          let hunk = diff.hunks.first(where: { shows($0, comment.anchor.line, old: old) }),
          shows(hunk, start, old: old)
        {
          placedLocal[
            DiffLineAnchor(path: file.path, side: old ? .old : .new, line: comment.anchor.line),
            default: []
          ].append(state)
        } else {
          unplacedLocal.append(state)
        }
      }
      let newAnchor = ctx.draft.flatMap {
        $0.path == file.path
          ? DiffLineAnchor(path: $0.path, side: $0.side == .left ? .old : .new, line: $0.end) : nil
      }
      for key in Set(placed.keys).union(placedLocal.keys).union(newAnchor.map { [$0] } ?? []) {
        annotations.lines[key] = ctx.view(
          placed[key] ?? [], new: key == newAnchor ? ctx.newThread : nil,
          local: placedLocal[key] ?? []
        ).reviewSlot(in: ctx.environment)
      }
      if !unplaced.isEmpty || !unplacedLocal.isEmpty {
        annotations.files[file.path] = ctx.view(unplaced, local: unplacedLocal).reviewSlot(
          in: ctx.environment)
      }
    }
    annotations.selection = panel.newReviewThread.map {
      DiffLineSelection(
        path: $0.path, side: $0.side == .left ? .old : .new, start: $0.start, end: $0.end,
        hunk: $0.hunk)
    }
    if permissions.canCreate || permissions.canCommentLocally {
      let forced: ReviewCommentDestination? = permissions.canCreate ? nil : .agent
      annotations.select = {
        panel.selectReviewLines(
          ReviewThreadDraft(
            path: $0.path, side: $0.side == .old ? .left : .right, start: $0.start, end: $0.end,
            hunk: $0.hunk), destination: forced)
      }
    }
    return annotations
  }
  static func placement(
    _ panel: PanelStore, info: PullRequestInfo, permissions: Permissions,
    in environment: ViewContext = .init()
  ) -> Placement {
    let (item, page, caps) = (info.pullRequest, panel.reviewThreads.value, info.capabilities)
    var local = PullRequestLocalCommentActions()
    local.isBusy = panel.pendingEdit != nil
    if permissions.canEdit {
      local.edit = callbackAction { await panel.editLocalComment($0, body: $1) }
      local.delete = asyncAction(panel.deleteLocalComment)
    }
    var review = PullRequestReviewActions()
    review.commentTools = {
      PublishedCommentControl.view(
        panel, canEdit: permissions.canEdit, thread: $0, id: $1, in: environment)
    }
    review.resolution = { thread in
      guard permissions.canEdit, let action = panel.resolutionAction(thread) else { return nil }
      return ContentAction(
        action == .resolve ? "Resolve conversation" : "Reopen conversation",
        in: environment.enabled(!panel.isPullRequestBusy),
        action: asyncAction { await panel.setThreadResolution(action == .resolve, thread: thread) })
    }
    (review.isBusy, review.account) = (panel.isPullRequestBusy, panel.detail.value?.selectedAccount)
    review.providerName = panel.detail.value?.providerName ?? "GitHub"
    review.loadOlder = asyncAction(panel.loadOlderReviewComments)
    if panel.offersPendingReview {
      review.canPublishImmediately = panel.canPublishReviewComment
      if permissions.canEdit && panel.canAddPendingReviewDraft {
        review.stageTitle =
          panel.pendingReview.value?.review == nil ? "Start a review" : "Add to review"
        review.stage = asyncAction { await panel.addPendingReviewDraft(thread: $0) }
      }
    }
    if permissions.canEdit {
      if caps.reviewThreadReplies {
        review.setReply = { panel.setReviewReply($1, for: $0) }
        review.reply = asyncAction(panel.replyToReviewThread)
      }
      if permissions.canCreate || permissions.canCommentLocally || panel.newReviewThread != nil {
        review.setNewBody = panel.setNewReviewThreadBody
        review.cancelNew = panel.cancelNewReviewThread
        review.postNew = asyncAction(panel.startReviewThread)
      }
      if permissions.canCommentLocally {
        review.setNewToAgent = { panel.setNewReviewThreadDestination($0 ? .agent : .github) }
      }
    }
    return Placement(
      environment: environment, threads: caps.reviewThreads ? page?.threads ?? [] : [],
      localComments: panel.openLocalComments,
      matching: page.map { $0.headSha == item?.headSha && $0.baseSha == item?.baseSha } ?? false,
      draft: panel.newReviewThread,
      newThread: panel.newReviewThread.map { draft in
        var state = PullRequestNewThreadState(
          lineLabel: PullRequestReviewThreadState.lineLabel(
            old: draft.side == .left, start: draft.start, end: draft.end), body: draft.body,
          problem: draft.body.isEmpty ? nil : reviewCommentProblem(body: draft.body))
        (state.toAgent, state.offersProvider) = (draft.destination == .agent, permissions.canCreate)
        state.offersAgent = permissions.canCommentLocally
        state.isStale = panel.newReviewThreadIsStale
        return state
      }, replies: panel.reviewReplies, permissions: permissions, caps: caps,
      earlierShown: panel.changesView.shownEarlierComments, actions: review, localActions: local,
      isEarlier: { panel.isEarlier($0) }, viewer: panel.viewedScope?()?.user)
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
      let rows = lines(in: file, old: old, from: start, to: end)
      if !rows.isEmpty {
        return PullRequestSuggestionSource(line: start, lines: rows, original: false)
      }
    }
    guard let end = thread.originalLine, !thread.diffHunk.isEmpty else { return nil }
    let start = thread.originalStartLine ?? end
    let hunk = thread.diffHunk.hasSuffix("\n") ? thread.diffHunk : thread.diffHunk + "\n"
    let patch = "diff --git a/review b/review\n--- a/review\n+++ b/review\n\(hunk)"
    guard let parsed = try? parseUnifiedDiff(patch: patch).first else { return nil }
    let rows = lines(in: WorkspaceMapping.fileDiff(parsed), old: old, from: start, to: end)
    return rows.isEmpty
      ? nil : PullRequestSuggestionSource(line: start, lines: rows, original: true)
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
    let rows = (start...end).compactMap { byNumber[$0] }
    return rows.count == Int(end - start + 1) ? rows : []
  }
}
extension PageContent {
  func reviewSlot(in context: ViewContext) -> WorkspaceReviewSlot {
    { mount(in: $0, context: context) }
  }
}
enum PullRequestChangesAdapter {
  private static let uriComponent = CharacterSet(
    charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()")
  static func view(_ panel: PanelStore, canEdit: Bool, openCommitInTab: IDAction? = nil)
    -> @MainActor (NativeView?, ViewContext) -> NativeView
  {
    let page = ChangesPage(panel: panel, canEdit: canEdit, openCommitInTab: openCommitInTab)
    return { page.mount(in: $0, context: $1) }
  }
  private struct Inputs {
    let panel: PanelStore
    let environment: ViewContext
    let files, visible: [StackedDiffFile]
    let viewed: PullRequestViewedState
    let canEdit, isLoading, unavailable, patchReady: Bool
    let error, patchUnavailable: String?
    init(_ panel: PanelStore, canEdit: Bool, in context: ViewContext) {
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
        isLoading = list.isLoading || patch.isLoading || list == .idle
        error = list.errorMessage ?? patch.errorMessage
        (patchUnavailable, patchReady) = (patch.value?.unavailable, patch.value != nil)
        unavailable = list.value.map { !$0.available || $0.hasMore || $0.warning != nil } ?? false
      }
    }
  }
  static func state(_ panel: PanelStore, canEdit: Bool, in context: ViewContext = .init())
    -> PullRequestChangesState
  {
    let inputs = Inputs(panel, canEdit: canEdit, in: context)
    var state = PullRequestChangesState()
    let (files, view, mode, reviewing) = (
      inputs.files, panel.changesView, panel.changesMode, panel.isReviewing
    )
    let threads = reviewing ? panel.reviewThreads.value?.threads ?? [] : []
    state.showsFileControls = !files.isEmpty && mode != .commits
    if panel.commitsSupported {
      (state.offersCommits, state.showsCommitList) = (true, mode != .changes)
      if mode == .changes {
        var sinceState = PullRequestChangesSinceState()
        let (head, commits) = (panel.changes.value?.headSha, panel.commits.value)
        let rows = commits?.commits ?? []
        sinceState.commits = rows.filter { $0.sha != head }.reversed()
        sinceState.numberPrefix = panel.detail.value?.numberPrefix ?? "#"
        (sinceState.selected, sinceState.isLoading) = (panel.sinceSha, panel.commits.isLoading)
        sinceState.error = panel.commits.error?.message
        if let since = panel.sinceSha {
          sinceState.label =
            rows.first { $0.sha == since }.map { "Since \($0.shortSha)" } ?? "Since a commit"
        }
        if commits?.hasMore == true {
          sinceState.limitNote = "Only the first \(pullRequestCommitsLimit()) commits are listed"
        }
        state.changesSince = sinceState
      }
    }
    (state.layout, state.isLoadingThreads) = (
      panel.diffLayout, reviewing && panel.reviewThreads.isLoading
    )
    state.canNavigateThreads = threads.contains { !$0.resolved }
    state.allCollapsed =
      !inputs.visible.isEmpty && inputs.visible.allSatisfy { panel.isCollapsed($0.path) }
    if mode != .commits {
      let results = panel.findResults
      var find = PullRequestFindState()
      (find.isOpen, find.query) = (view.find.isOpen, view.find.query)
      find.total = results.visible.matches.count
      (find.matchCase, find.regex) = (view.find.matchCase, view.find.regex)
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
      let near = panel.openCommitNeighbours
      state.commitBar = PullRequestCommitBarState(
        sha: sha, title: near.commit?.title, previous: near.previous?.sha, next: near.next?.sha)
    }
    if reviewing, panel.detail.value?.capabilities.reviewThreads == true {
      let page = panel.reviewThreads.value
      state.hasMoreThreads = page?.hasMore == true
      state.reviewNotice =
        panel.reviewThreads.error.map { "Couldn\u{2019}t load review conversations: \($0.message)" }
        ?? page?.warning
    }
    if mode != .commits, !panel.showsPatchView, let list = panel.changes.value,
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
    (state.pathFilter, state.offersFilter) = (view.pathFilter, !files.isEmpty)
    (state.treeLoading, state.viewedPaths) = (
      inputs.isLoading, reviewing ? inputs.viewed.viewed : []
    )
    state.activePath = view.topPath ?? inputs.visible.first?.path
    state.treeFiles = inputs.visible.map {
      PullRequestTreeFile(path: $0.path, kind: $0.kind, added: $0.added, removed: $0.removed)
    }
    if let error = inputs.error {
      state.treeMessage = error
    } else if files.isEmpty, !inputs.isLoading {
      state.treeMessage = inputs.unavailable ? "Changed files are unavailable." : emptyText(panel)
    }
    if mode == .commits {
      var commits = PullRequestCommitsState()
      (commits.limit, commits.query) = (pullRequestCommitsLimit(), view.commitQuery)
      commits.numberPrefix = panel.detail.value?.numberPrefix ?? "#"
      switch panel.commits {
      case .idle: commits.isUnavailable = !panel.commitsSupported
      case .loading: commits.isLoading = true
      case .failed(let error): commits.error = error.message
      case .loaded(let loaded):
        (commits.commits, commits.hasMore) = (loaded.commits, loaded.hasMore)
      }
      state.body = .commits(commits)
    } else {
      state.body = body(inputs)
    }
    state.localCommentsFailed = panel.localComments.error != nil
    return state
  }
  private static func emptyText(_ panel: PanelStore) -> String {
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
      let loading = inputs.isLoading || !inputs.patchReady && !inputs.files.isEmpty
      return .message(
        loading
          ? "Loading changes\u{2026}"
          : inputs.unavailable ? "Changed files are unavailable." : emptyText(panel),
        isLoading: loading, action: nil)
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
    (content.layout, content.shownLargeFiles) = (panel.diffLayout, view.shownLargeFiles)
    content.scroll = view.scroll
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
    let info = panel.detail.value
    let providerName = info?.providerName ?? "GitHub"
    let baseRepository: String? = {
      let markers = [
        "github": "/pull/", "gitlab": "/-/merge_requests/", "azure_devops": "/pullrequest/",
      ]
      let url = panel.openPullRequest ?? ""
      guard let provider = info?.provider, let marker = markers[provider],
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
    }()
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
    let threads = panel.reviewThreads.value?.threads ?? []
    for file in inputs.visible {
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
      var state = PullRequestFileActionsState(
        path: file.path, previousPath: file.renamedFrom, openLabel: "Open in \(providerName)",
        openURL: openURL, openUnavailable: reason)
      let earlier =
        reviewing
        && (threads.contains {
          ($0.path == file.path || $0.path == file.previousPath) && $0.outdated
        } || panel.openLocalComments.contains { $0.path == file.path && panel.isEarlier($0) })
      state.hasEarlierComments = earlier
      state.earlierCommentsShown = view.shownEarlierComments.contains(file.path)
      if reviewing {
        state.conversations = threads.count {
          ($0.path == file.path || $0.path == file.previousPath)
            && (!$0.outdated || state.earlierCommentsShown)
        }
        if panel.viewedAvailable {
          (state.offersViewed, state.viewed) = (true, inputs.viewed.viewed.contains(file.path))
          state.changedSinceViewed = inputs.viewed.changed.contains(file.path)
        }
      }
      let shown = state.earlierCommentsShown
      content.annotations.headers[file.path] = PullRequestFileActionsView(
        state: state,
        toggleEarlier: earlier
          ? { @MainActor in panel.setEarlierCommentsShown(file.path, !shown) } : nil,
        toggleViewed: state.offersViewed ? { @MainActor in panel.toggleViewed(file.path) } : nil
      ).reviewSlot(in: inputs.environment)
    }
    if reviewing, let info {
      let ctx = ReviewThreadsAdapter.placement(
        panel, info: info, permissions: permissions, in: inputs.environment)
      let unattachedThreads = ctx.threads.filter { thread in
        !inputs.files.contains {
          $0.path == thread.path || $0.previousPath == thread.path
            || $0.diff?.oldPath == thread.path
        }
      }
      let unattachedComments = ctx.localComments.filter { comment in
        !inputs.files.contains { $0.path == comment.path }
      }
      var paths: [String] = []
      for path in unattachedThreads.map(\.path) + unattachedComments.map(\.path)
      where !paths.contains(path) { paths.append(path) }
      if !paths.isEmpty {
        let groups = paths.map { path -> PullRequestUnavailableComments in
          let isShown = view.shownEarlierComments.contains(path)
          let hasEarlier =
            unattachedThreads.contains { $0.path == path && $0.outdated }
            || unattachedComments.contains { $0.path == path && panel.isEarlier($0) }
          let actions: NativeView? =
            hasEarlier
            ? ContentAction(
              isShown ? "Hide earlier comments" : "Show earlier comments", in: ctx.environment
            ) { panel.setEarlierCommentsShown(path, !isShown) } : nil
          let shownThreads = unattachedThreads.filter {
            $0.path == path && (!$0.outdated || isShown)
          }.map {
            ReviewThreadsAdapter.withContext(
              ReviewThreadsAdapter.threadState(
                $0, reply: ctx.replies[$0.id], canEdit: ctx.permissions.canEdit, caps: ctx.caps), $0
            )
          }
          let shownLocal = unattachedComments.filter {
            $0.path == path && (!panel.isEarlier($0) || isShown)
          }.map { ReviewThreadsAdapter.localState($0, earlier: panel.isEarlier($0), context: ctx) }
          return PullRequestUnavailableComments(
            path: path, actions: actions,
            comments: ctx.view(shownThreads, local: shownLocal).makeView(in: ctx.environment))
        }
        content.footer = PullRequestUnavailableCommentsView(groups: groups).reviewSlot(
          in: inputs.environment)
      }
    }
    return .diff(content)
  }
  static func actions(_ panel: PanelStore, canEdit: Bool) -> PullRequestChangesActions {
    var act = PullRequestChangesActions()
    (act.showCommits, act.setPathFilter) = (panel.setCommitsShown, panel.setPathFilter)
    act.loadMoreThreads = asyncAction(panel.loadMoreReviewThreads)
    act.retryLocalComments = asyncAction(panel.loadLocalComments)
    act.dismissResetNotice = panel.dismissViewedResetNotice
    (act.setLayout, act.backToCommits) = (
      { panel.diffLayout = $0 }, { panel.setCommitsShown(true) }
    )
    (act.setSince, act.openSince) = (panel.setSinceSha, asyncAction(panel.loadCommits))
    act.navigateThread = { panel.navigateUnresolvedThread(forward: $0) }
    act.toggleAll = { panel.toggleAllCollapsed(panel.visibleFiles.map(\.path)) }
    act.setFindOpen = { $0 ? panel.openFind() : panel.closeFind() }
    (act.setFindQuery, act.toggleMatchCase) = (panel.setFindQuery, panel.toggleFindMatchCase)
    (act.toggleRegex, act.stepFind) = (panel.toggleFindRegex, { panel.stepFind(forward: $0) })
    (act.showHidden, act.setHideViewed) = (panel.showHiddenFiles, panel.setHideViewed)
    if panel.serves("GetCommitDiff") { act.openCommit = panel.openCommit }
    (act.setCommitQuery, act.jumpToFile) = (panel.setCommitQuery, panel.jumpToFile)
    var diff = StackedDiffActions()
    (diff.toggle, diff.showLargeFile) = (panel.toggleCollapsed, panel.showLargeFile)
    (diff.topFileChanged, diff.scrolled) = (panel.setTopFile, panel.scrollFinished)
    if !panel.showsPatchView {
      diff.expand = asyncAction { await panel.expandContext($0, gap: $1, $2) }
    }
    act.diff = diff
    return act
  }
}
private struct ChangesPage: PageAdapter {
  let panel: PanelStore
  let canEdit: Bool
  let openCommitInTab: IDAction?
  var local = HeaderBodySlot()
  var identity: AnyHashable { ObjectIdentifier(panel) }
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
    page.show(local)
    page.load("stack", key: panel.desiredStackDiff) { [panel] in await panel.loadStackDiff() }
    page.load("threads", key: panel.openPullRequest) { [panel] in
      await panel.loadLocalComments()
      if panel.detail.value?.capabilities.reviewThreads == true { await panel.watchReviewThreads() }
    }
  }
}
