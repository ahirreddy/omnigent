import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents
import OmnigentWorkspaceUI

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Maps the open pull request's Changes tab state (``SessionPanelStore``) onto
/// ``PullRequestChangesView``, with the web Changes tab's rules and wording.
enum PullRequestChangesAdapter {
  /// The Changes tab, watching review threads and local comments while it shows.
  /// - Parameters:
  ///   - panel: The session's panel store.
  ///   - canEdit: The caller can change the session.
  ///   - openCommitInTab: Opens a commit in its own native tab when the window supports it.
  /// - Returns: The view.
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

  /// What one render of the tab reads from the store.
  struct Inputs {
    let panel: SessionPanelStore
    let canEdit: Bool
    let environment: NativeViewContext
    let listing: Listing
    /// Every listed file.
    let files: [StackedDiffFile]
    /// The files the filters leave.
    let visible: [StackedDiffFile]
    let viewed: PullRequestViewedState

    init(_ panel: SessionPanelStore, canEdit: Bool, in context: NativeViewContext = .init()) {
      environment = context
      self.panel = panel
      self.canEdit = canEdit
      listing = Listing(panel)
      files = panel.listedFiles
      visible = panel.visibleFiles
      viewed =
        panel.isReviewing && panel.viewedAvailable ? panel.viewedState : PullRequestViewedState()
    }
  }

  /// The tab's state.
  static func state(
    _ panel: SessionPanelStore, canEdit: Bool, in context: NativeViewContext = .init()
  ) -> PullRequestChangesState {
    let inputs = Inputs(panel, canEdit: canEdit, in: context)
    var state = PullRequestChangesState()
    toolbar(inputs, into: &state)
    notices(inputs, into: &state)
    sidebar(inputs, into: &state)
    state.body =
      panel.changesMode == .commits ? .commits(commitsState(panel)) : body(inputs)
    state.localCommentsFailed = panel.localComments.error != nil
    return state
  }

  private static func toolbar(_ inputs: Inputs, into state: inout PullRequestChangesState) {
    let panel = inputs.panel
    let view = panel.changesView
    let mode = panel.changesMode
    let reviewing = panel.isReviewing
    let files = inputs.files
    let threads = reviewing ? panel.reviewThreads.value?.threads ?? [] : []
    state.showsFileControls = !files.isEmpty && mode != .commits
    if panel.commitsSupported {
      state.offersCommits = true
      state.showsCommitList = mode != .changes
      if mode == .changes { state.changesSince = changesSince(panel) }
    }
    state.canNavigateThreads = threads.contains { !$0.resolved }
    state.isLoadingThreads = reviewing && panel.reviewThreads.isLoading
    state.layout = panel.diffLayout
    state.allCollapsed =
      !inputs.visible.isEmpty && inputs.visible.allSatisfy { panel.isCollapsed($0.path) }
    if mode != .commits {
      let results = panel.findResults
      state.find = findState(
        view, results: results, active: panel.activeFindIndex(results.visible.matches))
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
  }

  private static func sidebar(_ inputs: Inputs, into state: inout PullRequestChangesState) {
    let panel = inputs.panel
    state.pathFilter = panel.changesView.pathFilter
    state.offersFilter = !inputs.files.isEmpty
    state.activePath = panel.changesView.topPath ?? inputs.visible.first?.path
    state.viewedPaths = panel.isReviewing ? inputs.viewed.viewed : []
    state.treeFiles = inputs.visible.map {
      PullRequestTreeFile(path: $0.path, kind: $0.kind, added: $0.added, removed: $0.removed)
    }
    state.treeLoading = inputs.listing.isLoading
    if let error = inputs.listing.error {
      state.treeMessage = error
    } else if inputs.files.isEmpty, !inputs.listing.isLoading {
      state.treeMessage =
        inputs.listing.unavailable ? "Changed files are unavailable." : emptyText(panel)
    }
  }

  /// What the shown list and patch say: the PR's, or a commit's.
  struct Listing {
    var isLoading = false
    var error: String?
    /// The patch can't be diffed here.
    var patchUnavailable: String?
    /// The list is unavailable, truncated or warned about.
    var unavailable = false
    /// The patch is read and parsed.
    var patchReady = false

    init(_ panel: SessionPanelStore) {
      if panel.showsPatchView {
        let patch = panel.activeStackPatch ?? panel.commitPatch
        isLoading = patch.isLoading
        error = panel.staleStackDiff ? panel.stackDiffNotice : patch.error?.message
        patchUnavailable = patch.value?.unavailable
        patchReady = patch.value != nil
        return
      }
      let list = panel.changes
      let patch = panel.files
      isLoading = list.isLoading || patch.isLoading || list == .idle
      error = list.error?.message ?? patch.error?.message
      patchUnavailable = patch.value?.unavailable
      patchReady = patch.value != nil
      if let changes = list.value {
        unavailable = !changes.available || changes.hasMore || changes.warning != nil
      }
    }
  }

  /// What an empty list says: an unreadable commit, a commit without changes, or a PR without
  /// any (the web's `emptyChangesText`).
  private static func emptyText(_ panel: SessionPanelStore) -> String {
    let commit: Bool
    if case .commit = panel.changesMode { commit = true } else { commit = false }
    let since = panel.sinceSha != nil
    if panel.activeStackPatch != nil { return "This pull request has no changes since its parent." }
    if commit || since, panel.commitPatch == .idle {
      return "This commit's diff can't be read here."
    }
    if since { return "No changes since that commit." }
    if commit { return "This commit has no file changes." }
    return "No changes vs base."
  }

  private static func body(_ inputs: Inputs) -> PullRequestChangesBody {
    let panel = inputs.panel
    let listing = inputs.listing
    let view = panel.changesView
    if let error = listing.error { return .message(error, isLoading: false, action: nil) }
    if let unavailable = listing.patchUnavailable {
      return .message(unavailable, isLoading: false, action: nil)
    }
    if inputs.files.isEmpty || !listing.patchReady {
      if listing.isLoading || !listing.patchReady && !inputs.files.isEmpty {
        return .message("Loading changes\u{2026}", isLoading: true, action: nil)
      }
      let text = listing.unavailable ? "Changed files are unavailable." : emptyText(panel)
      return .message(text, isLoading: false, action: nil)
    }
    let matching = ChangedPathFilter.filter(inputs.files, query: view.pathFilter).count
    if view.hideViewed, panel.isReviewing, inputs.visible.isEmpty, matching > 0 {
      return .message(
        "All \(matching) files viewed", isLoading: false,
        action: ("Show viewed", { panel.setHideViewed(false) }))
    }
    if inputs.visible.isEmpty {
      let query = view.pathFilter.trimmingCharacters(in: .whitespacesAndNewlines)
      return .message(
        "No changed files match \"\(query)\"", isLoading: false,
        action: ("Clear filter", { panel.setPathFilter("") }))
    }
    return .diff(diff(inputs))
  }

  private static func diff(_ inputs: Inputs) -> StackedDiffContent {
    let panel = inputs.panel
    let view = panel.changesView
    var content = StackedDiffContent(files: inputs.visible)
    content.layout = panel.diffLayout
    content.collapsed = Set(inputs.visible.map(\.path).filter { panel.isCollapsed($0) })
    content.shownLargeFiles = view.shownLargeFiles
    content.context = panel.showsPatchView ? [:] : panel.fileContext
    if let target = view.findTarget, target.target.kind == .line {
      let matches = panel.findResults.visible.matches
      if let index = panel.activeFindIndex(matches) {
        content.highlight = matches[index]
        content.shownLargeFiles.insert(matches[index].target.path)
      }
    }
    content.scroll = view.scroll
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
    return content
  }

  /// The tab's actions over the store.
  static func actions(_ panel: SessionPanelStore, canEdit: Bool) -> PullRequestChangesActions {
    var actions = PullRequestChangesActions()
    actions.loadMoreThreads = { Task { await panel.loadMoreReviewThreads() } }
    actions.dismissResetNotice = { panel.dismissViewedResetNotice() }
    actions.showCommits = { panel.setCommitsShown($0) }
    actions.setSince = { panel.setSinceSha($0) }
    actions.openSince = { Task { await panel.loadCommits() } }
    actions.navigateThread = { panel.navigateUnresolvedThread(forward: $0) }
    actions.setLayout = { panel.diffLayout = $0 }
    actions.toggleAll = { panel.toggleAllCollapsed(panel.visibleFiles.map(\.path)) }
    actions.setFindOpen = { open in if open { panel.openFind() } else { panel.closeFind() } }
    actions.setFindQuery = { panel.setFindQuery($0) }
    actions.toggleMatchCase = { panel.toggleFindMatchCase() }
    actions.toggleRegex = { panel.toggleFindRegex() }
    actions.stepFind = { panel.stepFind(forward: $0) }
    actions.showHidden = { panel.showHiddenFiles() }
    actions.setHideViewed = { panel.setHideViewed($0) }
    actions.backToCommits = { panel.setCommitsShown(true) }
    if panel.servesPullRequestMethod("GetCommitDiff") {
      actions.openCommit = { panel.openCommit($0) }
    }
    actions.setCommitQuery = { panel.setCommitQuery($0) }
    actions.jumpToFile = { panel.jumpToFile($0) }
    actions.setPathFilter = { panel.setPathFilter($0) }
    actions.retryLocalComments = { Task { await panel.loadLocalComments() } }
    var diff = StackedDiffActions()
    diff.toggle = { panel.toggleCollapsed($0) }
    if !panel.showsPatchView {
      diff.expand = { path, gap, expansion in
        Task { await panel.expandContext(path, gap: gap, expansion) }
      }
    }
    diff.showLargeFile = { panel.showLargeFile($0) }
    diff.topFileChanged = { panel.setTopFile($0) }
    diff.scrolled = { panel.scrollFinished($0) }
    actions.diff = diff
    return actions
  }
}

private struct ChangesPage: PageAdapter {
  let panel: SessionPanelStore
  let canEdit: Bool
  let openCommitInTab: (@MainActor (String) -> Void)?
  var local = Local()

  final class Local {
    lazy var header = NativeSlot()
    lazy var body = NativeSlot()
    lazy var column: NativeStack = {
      let stack = NativeStack()
      stack.append(header)
      stack.append(body, share: 1)
      return stack
    }()
  }

  var identity: AnyHashable { ObjectIdentifier(panel) }

  func render(in page: PageAdapterContent<Self>) {
    let context = page.context
    var commands = PullRequestChangesAdapter.actions(panel, canEdit: canEdit)
    if commands.openCommit != nil { commands.openCommitInTab = openCommitInTab }
    if panel.changesMode == .changes, let basis = panel.stackDiffBasis {
      local.header.content = PullRequestStackBaseControl(panel: panel, basis: basis).makeView(
        in: context)
    } else {
      local.header.content = nil
    }
    let changes = PullRequestChangesView(
      state: PullRequestChangesAdapter.state(panel, canEdit: canEdit, in: context),
      actions: commands)
    if let view = local.body.content {
      changes.update(view, in: context)
    } else {
      local.body.content = changes.makeView(in: context)
    }
    page.show(local.column)
    page.load("stack", key: panel.desiredStackDiff) { [panel] in await panel.loadStackDiff() }
    page.load("threads", key: panel.openPullRequest) { [panel] in await Self.watch(panel) }
  }

  /// Reads the local comments, then the review threads every 10 seconds, while the tab shows.
  private static func watch(_ panel: SessionPanelStore) async {
    await panel.loadLocalComments()
    if panel.detail.value?.capabilities.reviewThreads == true {
      await panel.watchReviewThreads()
    }
  }

}

// MARK: - Files

/// A changed file's header actions: the conversation count, earlier comments, Viewed, and
/// opening the file on its provider (the web's `PullRequestFileActions` and
/// `pullRequestFileUrl`).
extension PullRequestChangesAdapter {
  /// Where a file opens on its provider: the repositories and the revision the list shows.
  struct FileLinks {
    /// The provider's id.
    var provider: String?
    /// The source (possibly fork) repository's page.
    var headRepository: String?
    /// The base repository's page.
    var baseRepository: String?
    /// The head shown, or the open commit.
    var head: String?
    /// The base shown; a commit's patch has none.
    var base: String?
  }

  static func headerActions(
    _ panel: SessionPanelStore, file: StackedDiffFile, viewed: PullRequestViewedState,
    reviewing: Bool
  ) -> PullRequestFileActionsView {
    var state = fileActions(panel, file: file)
    let earlier =
      reviewing && hasEarlierComments(panel, path: file.path, previous: file.previousPath)
    state.hasEarlierComments = earlier
    state.earlierCommentsShown = panel.changesView.shownEarlierComments.contains(file.path)
    if reviewing {
      let threads = panel.reviewThreads.value?.threads ?? []
      state.conversations = threads.count {
        ($0.path == file.path || $0.path == file.previousPath)
          && (!$0.outdated || state.earlierCommentsShown)
      }
      if panel.viewedAvailable {
        state.offersViewed = true
        state.viewed = viewed.viewed.contains(file.path)
        state.changedSinceViewed = viewed.changed.contains(file.path)
      }
    }
    let shown = state.earlierCommentsShown
    var toggleEarlier: (@MainActor () -> Void)?
    var toggleViewed: (@MainActor () -> Void)?
    if earlier { toggleEarlier = { panel.setEarlierCommentsShown(file.path, !shown) } }
    if state.offersViewed { toggleViewed = { panel.toggleViewed(file.path) } }
    return PullRequestFileActionsView(
      state: state,
      toggleEarlier: toggleEarlier, toggleViewed: toggleViewed)
  }

  private static func hasEarlierComments(
    _ panel: SessionPanelStore, path: String, previous: String?
  ) -> Bool {
    let threads = panel.reviewThreads.value?.threads ?? []
    return threads.contains { ($0.path == path || $0.path == previous) && $0.outdated }
      || panel.openLocalComments.contains { $0.path == path && panel.isEarlier($0) }
  }

  /// Copy path, Copy previous path and Open in the provider at the revision the list shows:
  /// deleted files open at the base, others at the head; a commit's files at that commit.
  static func fileActions(_ panel: SessionPanelStore, file: StackedDiffFile)
    -> PullRequestFileActionsState
  {
    let info = panel.detail.value
    let providerName = info?.providerName ?? "GitHub"
    let baseRepository = repositoryURL(
      provider: info?.provider, pullRequest: panel.openPullRequest ?? "")
    let head: String? =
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
    let links = FileLinks(
      provider: info?.provider, headRepository: info?.pullRequest?.headRepositoryUrl,
      baseRepository: basis == nil ? baseRepository : parentRepository,
      head: basis == nil ? head : info?.pullRequest?.headSha,
      base: basis?.parentHead ?? (panel.showsPatchView ? nil : panel.changes.value?.baseSha))
    let reason: String
    if basis == nil, panel.showsPatchView, file.kind == .deleted {
      if case .commit = panel.changesMode {
        reason = "Deleted in this commit"
      } else {
        reason = "Deleted since that commit"
      }
    } else {
      let source = file.kind == .deleted ? links.baseRepository : links.headRepository
      reason = openUnavailable(
        provider: providerName, supported: baseRepository != nil, source: source)
    }
    return PullRequestFileActionsState(
      path: file.path, previousPath: file.renamedFrom, openLabel: "Open in \(providerName)",
      openURL: fileURL(links, file: file), openUnavailable: reason)
  }

  /// Why a file's Open action is unavailable (the web's `openUnavailableReason`).
  static func openUnavailable(provider: String, supported: Bool, source: String?) -> String {
    if !supported { return "Opening files isn\u{2019}t supported for \(provider)" }
    guard let source else { return "Source repository unavailable" }
    if !source.hasPrefix("https://") { return "Repository URL isn\u{2019}t secure" }
    return "Revision unknown"
  }

  /// The web page of the repository a PR URL belongs to (the web's `pullRequestRepoUrl`).
  static func repositoryURL(provider: String?, pullRequest url: String) -> String? {
    let markers = [
      "github": "/pull/", "gitlab": "/-/merge_requests/", "azure_devops": "/pullrequest/",
    ]
    guard let provider, let marker = markers[provider],
      let range = url.range(of: marker, options: .backwards)
    else { return nil }
    let repo = String(url[..<range.lowerBound])
    let rest = url[range.upperBound...]
    let number = rest.prefix { $0.isNumber }
    let after = rest.dropFirst(number.count)
    guard repo.hasPrefix("http://") || repo.hasPrefix("https://"), !number.isEmpty,
      after.isEmpty || after.first.map({ "/?#".contains($0) }) == true,
      repo.count > (repo.hasPrefix("https://") ? 8 : 7)
    else { return nil }
    return repo
  }

  /// What `encodeURIComponent` leaves unescaped.
  private static let uriComponent = CharacterSet(
    charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()")

  /// The provider page of a changed file (the web's `pullRequestFileUrl`); `nil` when the
  /// repository or revision is unknown or not served over HTTPS.
  static func fileURL(_ links: FileLinks, file: StackedDiffFile) -> URL? {
    let deleted = file.kind == .deleted
    guard let repo = deleted ? links.baseRepository : links.headRepository,
      let sha = deleted ? links.base : links.head, repo.hasPrefix("https://")
    else { return nil }
    let path = deleted ? (file.renamedFrom ?? file.path) : file.path
    let encoded = path.split(separator: "/", omittingEmptySubsequences: false)
      .map { $0.addingPercentEncoding(withAllowedCharacters: uriComponent) ?? String($0) }
      .joined(separator: "/")
    let address: String? =
      switch links.provider {
      case "github": "\(repo)/blob/\(sha)/\(encoded)"
      case "gitlab": "\(repo)/-/blob/\(sha)/\(encoded)"
      case "azure_devops": "\(repo)?path=/\(encoded)&version=GC\(sha)"
      default: nil
      }
    return address.flatMap(URL.init(string:))
  }
}

// MARK: - Parts

/// The Changes tab's notices, find bar, commits and the comments no file shows.
extension PullRequestChangesAdapter {
  static func notices(_ inputs: Inputs, into state: inout PullRequestChangesState) {
    let panel = inputs.panel
    let files = inputs.files
    let view = panel.changesView
    let reviewing = panel.isReviewing
    if reviewing, panel.detail.value?.capabilities.reviewThreads == true {
      let page = panel.reviewThreads.value
      state.hasMoreThreads = page?.hasMore == true
      state.reviewNotice =
        panel.reviewThreads.error.map {
          "Couldn\u{2019}t load review conversations: \($0.message)"
        } ?? page?.warning
    }
    if panel.changesMode != .commits, !panel.showsPatchView, let list = panel.changes.value,
      list.hasMore || list.warning != nil
    {
      state.listingNotice = list.warning ?? "The changed-file list is incomplete."
    }
    if view.find.isOpen, inputs.listing.patchReady, inputs.listing.error == nil {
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
    let changedListed = files.contains { inputs.viewed.changed.contains($0.path) }
    state.showsResetNotice =
      reviewing && changedListed && view.dismissedResetHead != panel.renderedHead
  }

  static func findState(
    _ view: PullRequestChangesTabState, results: (visible: DiffFindResult, hidden: DiffFindResult),
    active: Int?
  ) -> PullRequestFindState {
    var find = PullRequestFindState()
    find.isOpen = view.find.isOpen
    find.query = view.find.query
    find.matchCase = view.find.matchCase
    find.regex = view.find.regex
    find.total = results.visible.matches.count
    find.status = DiffFind.status(
      query: view.find.query, result: results.visible, position: active.map { $0 + 1 } ?? 0)
    let hidden = results.hidden.matches.count
    if hidden > 0 {
      find.hidden = "+\(hidden)\(results.hidden.truncated ? "+" : "") in hidden files"
    }
    return find
  }

  static func commitsState(_ panel: SessionPanelStore) -> PullRequestCommitsState {
    var state = PullRequestCommitsState()
    state.limit = pullRequestCommitsLimit()
    state.query = panel.changesView.commitQuery
    state.numberPrefix = panel.detail.value?.numberPrefix ?? "#"
    switch panel.commits {
    case .idle: state.isUnavailable = !panel.commitsSupported
    case .loading: state.isLoading = true
    case .failed(let error): state.error = error.message
    case .loaded(let commits):
      state.commits = commits.commits
      state.hasMore = commits.hasMore
    }
    return state
  }

  static func changesSince(_ panel: SessionPanelStore) -> PullRequestChangesSinceState {
    var state = PullRequestChangesSinceState()
    let head = panel.changes.value?.headSha
    let commits = panel.commits.value
    let rows = commits?.commits ?? []
    state.commits = rows.filter { $0.sha != head }.reversed()
    state.numberPrefix = panel.detail.value?.numberPrefix ?? "#"
    state.selected = panel.sinceSha
    if let since = panel.sinceSha {
      state.label =
        rows.first { $0.sha == since }.map { "Since \($0.shortSha)" } ?? "Since a commit"
    }
    state.isLoading = panel.commits.isLoading
    state.error = panel.commits.error?.message
    if commits?.hasMore == true {
      state.limitNote = "Only the first \(pullRequestCommitsLimit()) commits are listed"
    }
    return state
  }

  /// "Earlier conversations and unavailable diffs": threads and local comments whose file the
  /// diff can't show.
  static func unavailableSection(
    _ panel: SessionPanelStore, files: [StackedDiffFile],
    permissions: ReviewThreadsAdapter.Permissions, in environment: NativeViewContext = .init()
  ) -> WorkspaceReviewSlot? {
    guard panel.isReviewing, let info = panel.detail.value else { return nil }
    let context = ReviewThreadsAdapter.placement(
      panel, info: info, permissions: permissions, in: environment)
    let known = { (path: String) in
      files.contains { $0.path == path || $0.previousPath == path || $0.diff?.oldPath == path }
    }
    let threads = context.threads.filter { !known($0.path) }
    let comments = context.localComments.filter { comment in
      !files.contains { $0.path == comment.path }
    }
    var paths: [String] = []
    for path in threads.map(\.path) + comments.map(\.path) where !paths.contains(path) {
      paths.append(path)
    }
    guard !paths.isEmpty else { return nil }
    let groups = paths.map { path in
      group(path, threads: threads, comments: comments, panel: panel, context: context)
    }
    return PullRequestUnavailableCommentsView(groups: groups).reviewSlot(in: environment)
  }

  private static func group(
    _ path: String, threads: [ReviewThread], comments: [LocalReviewComment],
    panel: SessionPanelStore, context: ReviewThreadsAdapter.Placement
  ) -> PullRequestUnavailableComments {
    let isShown = panel.changesView.shownEarlierComments.contains(path)
    let hasEarlier =
      threads.contains { $0.path == path && $0.outdated }
      || comments.contains { $0.path == path && panel.isEarlier($0) }
    let actions: NativeView? =
      hasEarlier
      ? ContentAction(
        isShown ? "Hide earlier comments" : "Show earlier comments", in: context.environment
      ) {
        panel.setEarlierCommentsShown(path, !isShown)
      } : nil
    let shownThreads = threads.filter { $0.path == path && (!$0.outdated || isShown) }
      .map { thread in
        ReviewThreadsAdapter.withContext(
          ReviewThreadsAdapter.threadState(
            thread, reply: context.replies[thread.id], canEdit: context.permissions.canEdit,
            caps: context.caps),
          thread)
      }
    let shownLocal = comments.filter { $0.path == path && (!panel.isEarlier($0) || isShown) }
      .map { ReviewThreadsAdapter.localState($0, earlier: panel.isEarlier($0), context: context) }
    return PullRequestUnavailableComments(
      path: path, actions: actions,
      comments: PullRequestReviewThreadsView(
        threads: shownThreads, localComments: shownLocal, actions: context.actions,
        localActions: context.localActions
      ).makeView(in: context.environment))
  }
}
