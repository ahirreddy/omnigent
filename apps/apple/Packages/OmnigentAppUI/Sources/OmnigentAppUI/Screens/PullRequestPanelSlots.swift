import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentServices
import OmnigentStores
import OmnigentUIComponents
import OmnigentWorkspaceUI

/// The Pull Requests tab's detail, choices and actions over ``SessionPanelStore``: the open PR
/// read live from the session's host, its files as a stacked diff, and the web panel's changes
/// (link and unlink, labels, reviewers, merge, comments).
enum PullRequestPanelSlots {
  static func imageReader(_ panel: SessionPanelStore) -> PullRequestImageReader? {
    guard let url = panel.openPullRequest, let scope = panel.attachmentViewer(for: url) else {
      return nil
    }
    let usesHost = panel.imageScope(for: url) == scope
    return PullRequestImageReader(
      server: scope.server, user: scope.user, session: panel.sessionID, pullRequest: url,
      readsThroughHost: usesHost,
      isCurrent: {
        panel.attachmentViewer(for: url) == scope
          && (panel.imageScope(for: url) == scope) == usesHost
      },
      read: { image in
        try await panel.readPullRequestImage(
          image, on: url, scope: scope, readsThroughHost: usesHost,
          publicReader: { address in
            guard let attachment = PullRequestMarkdownAttachment(address) else {
              throw CoreError.InvalidState(message: "Unsupported pull request image.")
            }
            return try await PublicPullRequestImage.read(attachment.id)
          })
      })
  }

  /// The tab's extras.
  /// - Parameters:
  ///   - panel: The session's panel store.
  ///   - canEdit: The caller can change the session; read-only viewers only browse.
  ///   - sandbox: The session's managed sandbox, for the offline wording.
  ///   - openCommitInTab: Opens a commit in its own native tab when the window supports it.
  ///   - openStackMember: Opens a related PR in the current session.
  ///   - context: The presentation context for the tab’s native controls.
  /// - Returns: The extras.
  static func extras(
    _ panel: SessionPanelStore, canEdit: Bool, sandbox: PullRequestSandbox = .awake,
    openCommitInTab: (@MainActor (String) -> Void)? = nil,
    openStackMember: (@MainActor (String) -> Void)? = nil, in context: NativeViewContext = .init()
  ) -> PullRequestPanelExtras {
    var extras = PullRequestPanelExtras()
    extras.detail = PullRequestDetailAdapter.content(panel, canEdit: canEdit, sandbox: sandbox)
    extras.rows = PullRequestAdapter.rows(panel, sandbox: sandbox)
    extras.imageReader = imageReader(panel)
    extras.provider = PullRequestAdapter.wording(panel)
    extras.notSyncedHint = PullRequestAdapter.notSyncedHint(panel, sandbox: sandbox)
    if canEdit {
      extras.accountChoices = PullRequestDetailAdapter.unresolvedAccountChoices(panel.detail)
      if sandbox == .awake { addBaseRemotes(to: &extras, panel: panel) }
    }
    extras.reviewersTruncated = panel.reviewCandidates.value?.hasMore == true
    if panel.openPullRequest != nil {
      extras.changes = PullRequestChangesAdapter.view(
        panel, canEdit: canEdit, openCommitInTab: openCommitInTab)
    }
    addHostControls(
      to: &extras, panel: panel, canEdit: canEdit, openStackMember: openStackMember, in: context)
    extras.opensChanges = panel.opensChangesTab
    extras.labelChoices = choices(panel.repositoryLabels) {
      $0.labels.map(PullRequestDetailAdapter.label)
    }
    extras.labelsTruncated = panel.repositoryLabels.value?.hasMore == true
    extras.reviewerChoices = choices(panel.availableReviewerChoices) { candidates in
      candidates.candidates.map {
        PullRequestChip(
          id: PullRequestDetailAdapter.reviewerID(login: $0.login, kind: $0.kind),
          title: $0.login, detail: $0.name, systemImage: $0.kind == .team ? "person.2" : "person")
      }
    }
    extras.mergeMethods = choices(panel.mergeOptions, mergeMethods)
    extras.isBusy = panel.pendingEdit != nil || panel.hasUnconfirmedPullRequestWrite
    if panel.hasUnconfirmedPullRequestWrite {
      extras.acknowledgeWrite = { panel.acknowledgePullRequestWrite() }
    }
    extras.showsLastLoadedDetail = panel.showsLastLoadedHostDetail
    extras.hostAvailability = panel.reportedHostAvailability
    extras.hostStatusChanged = { availability in
      if panel.observeHostAvailability(availability) {
        Task {
          if panel.pullRequests == .idle {
            await panel.reloadDetail()
          } else {
            await panel.refreshPullRequestsIfShown()
          }
        }
      }
    }
    extras.error = panel.editError?.message
    extras.actions = actions(panel, canEdit: canEdit)
    return extras
  }

  private static func addBaseRemotes(
    to extras: inout PullRequestPanelExtras, panel: SessionPanelStore
  ) {
    let remotes = panel.workspaceBaseRemotes
    extras.baseRemotes = remotes.map {
      PullRequestChip(
        id: $0.name, title: "\($0.name) · \($0.repository)",
        systemImage: $0.selected ? "checkmark" : nil)
    }
    extras.setBaseRemote = { name in
      guard let remote = remotes.first(where: { $0.name == name }) else { return }
      Task { await panel.setBaseRemote(remote) }
    }
  }

  private static func addHostControls(
    to extras: inout PullRequestPanelExtras, panel: SessionPanelStore, canEdit: Bool,
    openStackMember: (@MainActor (String) -> Void)?, in context: NativeViewContext
  ) {
    if panel.offersPullRequestStack || (canEdit && !panel.offeredLifecycleChanges.isEmpty) {
      extras.lifecycle = PullRequestLifecycleMenu(
        panel: panel, canEdit: canEdit,
        open: openStackMember ?? { url in Task { await panel.showPullRequest(url) } }
      ).makeView(in: context)
    }
    if panel.usesHostPullRequests {
      extras.discovery = PullRequestDiscoveryControl(
        panel: panel,
        open: openStackMember ?? { url in Task { await panel.showPullRequest(url) } }
      ).makeView(in: context)
      if canEdit, panel.servesPullRequestMethod("SearchReviewers") {
        extras.searchReviewers = { await panel.searchReviewers($0) }
      }
    }
    if canEdit, let scope = panel.editorCompletionScope {
      extras.markdownSearch = PullRequestMarkdownSearch(scope: scope) { references, text in
        guard panel.editorCompletionScope == scope else { return [] }
        let rows = await panel.editorCompletions(references: references, text: text)
        guard panel.editorCompletionScope == scope else { return [] }
        return rows.map { PullRequestMarkdownChoice(insert: $0.insert, title: $0.title) }
      }
    }
    var environment = context
    environment.pullRequestMarkdownSearch = extras.markdownSearch
    extras.commentTools = { id in
      PublishedCommentControl.view(panel, canEdit: canEdit, thread: nil, id: id, in: environment)
    }
    if canEdit, panel.offersEnableAutoMerge {
      extras.autoMerge = EnableAutoMergeControl(panel: panel).makeView(in: environment)
    }
    if panel.offersPendingReview || !panel.immediateReviewEvents.isEmpty {
      extras.pendingReview = PendingReviewMenu(panel: panel, canEdit: canEdit).makeView(
        in: environment)
    }
    if panel.replacesDirectMerge {
      extras.mergeQueue = PullRequestMergeQueueControl(panel: panel, canEdit: canEdit).makeView(
        in: environment)
    }
  }

  private static func actions(_ panel: SessionPanelStore, canEdit: Bool) -> PullRequestPanelActions
  {
    var actions = PullRequestPanelActions()
    actions.select = { url in Task { await panel.showPullRequest(url) } }
    actions.showList = { panel.showPullRequestList() }
    actions.refresh = {
      Task {
        await panel.reloadPullRequests()
        await panel.reloadDetail()
      }
    }
    actions.dismissError = { panel.dismissEditError() }
    actions.changesOpened = { panel.changesTabOpened() }
    actions.watch = { resumed in await panel.watch(.panel, resumed: resumed) }
    guard canEdit else { return actions }
    actions.link = { url, done in
      Task { done(await panel.linkPullRequest(url)) }
    }
    actions.unlink = { url in Task { await panel.unlinkPullRequest(url) } }
    actions.loadLabels = { Task { await panel.loadRepositoryLabels() } }
    actions.setLabel = { name, add in Task { await panel.setLabel(name, added: add) } }
    actions.loadReviewers = { Task { await panel.loadReviewCandidates() } }
    actions.setReviewer = { id, request in
      guard let target = PullRequestDetailAdapter.reviewerTarget(id) else { return }
      Task { await panel.setReviewer(target, requested: request) }
    }
    actions.loadMergeMethods = { Task { await panel.loadMergeOptions() } }
    actions.merge = { id in
      guard let method = mergeMethod(id) else { return }
      Task { await panel.mergePullRequest(method) }
    }
    actions.mergeAs = { id, account in
      guard let method = mergeMethod(id) else { return }
      Task { await panel.mergePullRequest(method, as: account) }
    }
    actions.setAccount = { account in Task { await panel.setAccount(account) } }
    actions.disableAutoMerge = { Task { await panel.disableAutoMerge() } }
    actions.commentProblem = { reviewCommentProblem(body: $0) }
    actions.comment = { body, done in
      Task { done(await panel.postComment(body)) }
    }
    actions.editDetails = { title, body, done in
      Task { done(await panel.updateDetails(title: title, body: body)) }
    }
    actions.attach = { file, done in
      Task { done(await PullRequestAttachments.upload(file, to: panel)) }
    }
    return actions
  }

  /// The merge methods, the repository's default first, named as GitHub's merge menu names them.
  static func mergeMethods(_ options: MergeOptions) -> [PullRequestChip] {
    let ordered =
      options.defaultMethod.map { method in [method] + options.methods.filter { $0 != method } }
      ?? options.methods
    return ordered.map { method in
      switch method {
      case .squash: PullRequestChip(id: "squash", title: "Squash and Merge")
      case .merge: PullRequestChip(id: "merge", title: "Create a Merge Commit")
      case .rebase: PullRequestChip(id: "rebase", title: "Rebase and Merge")
      }
    }
  }

  static func mergeMethod(_ id: String) -> MergeMethod? {
    switch id {
    case "squash": .squash
    case "merge": .merge
    case "rebase": .rebase
    default: nil
    }
  }

  private static func choices<Value>(
    _ load: CreationLoad<Value>, _ map: (Value) -> [PullRequestChip]
  ) -> PullRequestChoices {
    switch load {
    case .idle: .idle
    case .loading: .loading
    case .failed(let error): .failed(error.message)
    case .loaded(let value): .loaded(map(value))
    }
  }
}
