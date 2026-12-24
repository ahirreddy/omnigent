import Foundation
import OmnigentCoreFFI
public import OmnigentWorkspaceUI

/// What the Changes tab shows: the pull request's changed files, its commit list, or one
/// commit's patch.
nonisolated public enum PullRequestChangesMode: Hashable, Sendable {
  /// The changed files.
  case changes
  /// The commit list.
  case commits
  /// One commit's patch.
  case commit(String)
}

/// The Changes tab's view of one pull request, kept while the app runs, as the web's
/// `useChangesViewState`.
nonisolated public struct PullRequestChangesTabState: Equatable, Sendable {
  /// What it shows.
  public var mode = PullRequestChangesMode.changes
  /// In Changes, only the changes after this commit, up to the head.
  public var sinceSha: String?
  /// The path filter.
  public var pathFilter = ""
  /// Hide viewed files.
  public var hideViewed = false
  /// The commit list's search.
  public var commitQuery = ""
  /// The find bar.
  public var find = DiffFindState()
  /// The match the reader navigated to; `nil` until one is chosen.
  public var findTarget: DiffFindMatch?
  /// Files shown for now (a jump, a find match), apart from the reader's collapses.
  public var revealed: Set<String> = []
  /// Files whose earlier (outdated) comments show.
  public var shownEarlierComments: Set<String> = []
  /// The head whose "lost their viewed marks" notice was dismissed.
  public var dismissedResetHead: String?
  /// Files collapsed in Changes.
  public var collapsed: Set<String> = []
  /// Collapses viewed marks made; a new head expands them again.
  public var markCollapsed: Set<String> = []
  /// The head viewed files were last collapsed for.
  public var seededHead: String?
  /// The commit or "since" start the commit collapses belong to.
  public var commitKey: String?
  /// Files collapsed in that commit's view.
  public var commitCollapsed: Set<String> = []
  /// Files revealed in that commit's view.
  public var commitRevealed: Set<String> = []
  /// Large files shown anyway.
  public var shownLargeFiles: Set<String> = []
  /// The file at the top of the view.
  public var topPath: String?
  /// Where the diff scrolls next.
  public var scroll: StackedDiffScroll?
  /// The review thread navigated to.
  public var focusedThread: String?

  /// The initial view.
  public init() {}
}

/// The Changes tab's state and actions, as the web's `PullRequestChangesTab` keeps them.
extension SessionPanelStore {
  static let diffLayoutKey = "omnigent.pullRequestDiffLayout"
  static let commentDestinationKey = "omnigent.pullRequestCommentDestination"

  /// The open pull request's view.
  public var changesView: PullRequestChangesTabState {
    openPullRequest.flatMap { changesViews[$0] } ?? PullRequestChangesTabState()
  }

  /// Changes the open pull request's view.
  func updateChangesView(_ change: (inout PullRequestChangesTabState) -> Void) {
    guard let url = openPullRequest else { return }
    var view = changesViews[url] ?? PullRequestChangesTabState()
    change(&view)
    if changesViews[url] != view { changesViews[url] = view }
  }

  // MARK: - What shows

  /// Whether the Commits view is offered: the host lists commits, the list is pinned to a
  /// head, and the server has the routes.
  public var commitsSupported: Bool {
    guard let url = openPullRequest, detail.value?.capabilities.commitHistory == true,
      changes.value?.headSha != nil
    else { return false }
    return !commitsUnsupported.contains(url)
  }

  /// What the tab shows; Changes without the Commits view.
  public var changesMode: PullRequestChangesMode {
    commitsSupported ? changesView.mode : .changes
  }

  /// The commit Changes starts after, when one is picked.
  public var sinceSha: String? {
    changesMode == .changes && commitsSupported ? changesView.sinceSha : nil
  }

  /// Whether a commit's patch or the changes since one stand in for the PR's patch.
  public var showsPatchView: Bool {
    if case .commit = changesMode { return true }
    return sinceSha != nil || activeStackPatch != nil
  }

  /// Review tools (threads, viewed marks, line comments) belong to the whole PR diff.
  public var isReviewing: Bool {
    changesMode == .changes && sinceSha == nil && activeStackPatch == nil
  }

  /// The head both the list and the patch were read at; viewed marks need it.
  public var renderedHead: String? {
    guard let head = changes.value?.headSha, files.value?.headSha == head else { return nil }
    return head
  }

  /// The files the tab lists: the PR's from the provider's list with their diffs, or the
  /// files a commit's patch changes.
  public var listedFiles: [StackedDiffFile] {
    if showsPatchView {
      return (activeStackPatch ?? commitPatch).value?.files.map(StackedDiffFile.init(diff:)) ?? []
    }
    let patch = files.value
    return (changes.value?.files ?? []).map { file in
      let diff =
        patch?.files.first { $0.path == file.path }
        ?? file.previousPath.flatMap { previous in patch?.files.first { $0.oldPath == previous } }
      return StackedDiffFile(
        path: file.path, previousPath: file.previousPath, kind: Self.kind(file.status),
        added: file.linesAdded, removed: file.linesRemoved, diff: diff)
    }
  }

  static func kind(_ status: PullRequestFileStatus) -> ChangedFileKind {
    switch status {
    case .created: .added
    case .modified: .modified
    case .deleted: .deleted
    case .renamed: .renamed
    }
  }

  // MARK: - Viewed marks

  /// The open pull request as viewed marks name it; `nil` while it is not known.
  public var viewedIdentity: PullRequestViewedIdentity? {
    guard let url = openPullRequest else { return nil }
    let linked =
      detail.value?.linked.first { $0.url == url }
      ?? pullRequests.value?.pullRequests.first { $0.url == url }
    return linked.map {
      PullRequestViewedIdentity(
        provider: $0.provider, host: $0.host, repository: $0.repository, number: $0.number)
    }
  }

  /// Who, which pull request and which head viewed marks are read for.
  private struct ViewedKey {
    let scope: PullRequestViewedScope
    let identity: PullRequestViewedIdentity
    let head: String
  }

  private var viewedKey: ViewedKey? {
    guard let scope = viewedScope?(), let identity = viewedIdentity, let head = renderedHead
    else { return nil }
    return ViewedKey(scope: scope, identity: identity, head: head)
  }

  /// Whether viewed marks can be read and set now.
  public var viewedAvailable: Bool { viewedKey != nil }

  /// Each file's fingerprint in the PR's patch at the rendered head.
  private func fingerprint(head: String) -> (String) -> String {
    let prints = Dictionary(
      (files.value?.files ?? []).compactMap { diff in
        DiffFingerprint.of(diff).map { (diff.path, $0) }
      },
      uniquingKeysWith: { first, _ in first })
    return { prints[$0] ?? DiffFingerprint.unverified(head: head) }
  }

  /// The viewed and changed files; empty while marks are unavailable.
  public var viewedState: PullRequestViewedState {
    guard let key = viewedKey else { return PullRequestViewedState() }
    return viewedMarks.state(key.scope, key.identity, fingerprint: fingerprint(head: key.head))
  }

  /// Marks a file viewed (collapsing it) or not.
  /// - Parameter path: The file.
  public func toggleViewed(_ path: String) {
    guard let key = viewedKey else { return }
    let marking = !viewedState.viewed.contains(path)
    viewedMarks.set(
      [path], viewed: marking, key.scope, key.identity, fingerprint: fingerprint(head: key.head))
    guard marking else { return }
    updateChangesView { view in
      if !view.collapsed.contains(path) { view.markCollapsed.insert(path) }
      view.revealed.remove(path)
      view.collapsed.insert(path)
    }
  }

  /// Viewed files start collapsed once per rendered head; the collapses marks made on the
  /// previous head expand again, while the reader's own stay.
  func seedViewedCollapses() {
    guard viewedAvailable, let head = renderedHead, changesView.seededHead != head else { return }
    let viewed = viewedState.viewed
    updateChangesView { view in
      let owned = viewed.filter { !view.collapsed.contains($0) || view.markCollapsed.contains($0) }
      view.collapsed = view.collapsed.subtracting(view.markCollapsed).union(viewed)
      view.markCollapsed = owned
      view.seededHead = head
    }
  }

  /// Hides the "lost their viewed marks" notice for the rendered head.
  public func dismissViewedResetNotice() {
    let head = renderedHead
    updateChangesView { $0.dismissedResetHead = head }
  }

  // MARK: - Collapse, reveal, jump

  /// Whether `path` shows collapsed in the current view.
  public func isCollapsed(_ path: String) -> Bool {
    let view = changesView
    if showsPatchView, view.commitKey == patchKey {
      return view.commitCollapsed.contains(path) && !view.commitRevealed.contains(path)
    }
    if showsPatchView { return false }
    return view.collapsed.contains(path) && !view.revealed.contains(path)
  }

  /// The key a commit view's own collapses belong to.
  var patchKey: String? {
    if case .commit(let sha) = changesMode { return sha }
    if activeStackPatch != nil, let basis = desiredStackDiff {
      return "stack:\(basis.parentHead)..\(basis.head)"
    }
    return sinceSha.map { "since:\($0)" }
  }

  /// Collapses or expands one file; the reader then owns its collapse.
  /// - Parameter path: The file.
  public func toggleCollapsed(_ path: String) {
    let collapse = !isCollapsed(path)
    let key = patchKey
    updateChangesView { view in
      if let key {
        Self.resetCommitView(&view, key: key)
        view.commitRevealed.remove(path)
        if collapse { view.commitCollapsed.insert(path) } else { view.commitCollapsed.remove(path) }
      } else {
        view.revealed.remove(path)
        view.markCollapsed.remove(path)
        if collapse { view.collapsed.insert(path) } else { view.collapsed.remove(path) }
      }
    }
  }

  /// Collapses every visible file, or expands them all when all are collapsed.
  /// - Parameter paths: The visible files.
  public func toggleAllCollapsed(_ paths: [String]) {
    let collapse = !paths.allSatisfy { isCollapsed($0) }
    let key = patchKey
    updateChangesView { view in
      if let key {
        Self.resetCommitView(&view, key: key)
        view.commitRevealed.subtract(paths)
        if collapse {
          view.commitCollapsed.formUnion(paths)
        } else {
          view.commitCollapsed.subtract(paths)
        }
      } else {
        view.revealed.subtract(paths)
        view.markCollapsed.subtract(paths)
        if collapse { view.collapsed.formUnion(paths) } else { view.collapsed.subtract(paths) }
      }
    }
  }

  private static func resetCommitView(_ view: inout PullRequestChangesTabState, key: String) {
    guard view.commitKey != key else { return }
    view.commitKey = key
    view.commitCollapsed = []
    view.commitRevealed = []
  }

  /// Shows `path` even while collapsed.
  func reveal(_ path: String) {
    let key = patchKey
    updateChangesView { view in
      if let key {
        Self.resetCommitView(&view, key: key)
        view.commitRevealed.insert(path)
      } else {
        view.revealed.insert(path)
      }
    }
  }

  /// Scrolls the diff to `target`.
  func scroll(to target: StackedDiffScroll.Target) {
    scrollTokens += 1
    let request = StackedDiffScroll(token: scrollTokens, target: target)
    updateChangesView { $0.scroll = request }
  }

  /// Jumps to a file from the file list: it opens and scrolls to its header.
  /// - Parameter path: The file.
  public func jumpToFile(_ path: String) {
    reveal(path)
    updateChangesView { $0.topPath = path }
    scroll(to: .file(path))
  }

  /// Notes the file at the top of the view as the diff scrolls.
  /// - Parameter path: The file.
  public func setTopFile(_ path: String) {
    if changesView.topPath != path { updateChangesView { $0.topPath = path } }
  }

  /// Shows a large file's diff.
  /// - Parameter path: The file.
  public func showLargeFile(_ path: String) {
    updateChangesView { _ = $0.shownLargeFiles.insert(path) }
  }

  /// Shows or hides a file's earlier (outdated) comments.
  /// - Parameters:
  ///   - path: The file.
  ///   - shown: Show them.
  public func setEarlierCommentsShown(_ path: String, _ shown: Bool) {
    updateChangesView { view in
      if shown {
        view.shownEarlierComments.insert(path)
      } else {
        view.shownEarlierComments.remove(path)
      }
    }
  }

  // MARK: - Filters and modes

  /// Narrows the list by path.
  /// - Parameter query: The filter text.
  public func setPathFilter(_ query: String) {
    updateChangesView { $0.pathFilter = query }
  }

  /// Hides or shows viewed files.
  /// - Parameter hide: Hide them.
  public func setHideViewed(_ hide: Bool) {
    updateChangesView { $0.hideViewed = hide }
  }

  /// Clears the filters that hide matches: the path filter, and Hide viewed in Changes.
  public func showHiddenFiles() {
    let reviewing = isReviewing
    updateChangesView { view in
      view.pathFilter = ""
      if reviewing { view.hideViewed = false }
    }
  }

  /// Shows the changed files or the commit list, leaving an open commit.
  /// - Parameter commits: Show the commit list.
  public func setCommitsShown(_ commits: Bool) {
    updateChangesView { view in
      view.mode = commits ? .commits : .changes
      view.findTarget = nil
    }
    if commits { Task { await loadCommits() } }
  }

  /// Opens one commit's patch.
  /// - Parameter sha: The commit.
  public func openCommit(_ sha: String) {
    updateChangesView { view in
      view.mode = .commit(sha)
      view.findTarget = nil
    }
    Task { await loadCommitPatch() }
  }

  /// Shows only the changes after `sha` up to the head, or every change from the PR base.
  /// - Parameter sha: The commit, or `nil` for the PR base.
  public func setSinceSha(_ sha: String?) {
    updateChangesView { view in
      view.sinceSha = sha
      view.findTarget = nil
    }
    if sha != nil { Task { await loadCommitPatch() } }
  }
}

// MARK: - Changes Find

/// The Changes tab's expanding context, find and conversation navigation, as the web's
/// `PullRequestChangesTab` keeps them.
extension SessionPanelStore {
  /// The diff scrolled as request `token` asked; a view shown later does not scroll again.
  /// - Parameter token: The request's token.
  public func scrollFinished(_ token: Int) {
    if changesView.scroll?.token == token { updateChangesView { $0.scroll = nil } }
  }

  // MARK: - Expanding context

  /// Expands a gap of unchanged lines, reading the file's text first when needed.
  /// - Parameters:
  ///   - path: The file.
  ///   - gap: The gap.
  ///   - expansion: Which way.
  public func expandContext(_ path: String, gap: DiffGap, _ expansion: DiffExpansion) async {
    if fileContext[path]?.text == nil {
      guard await loadFileContext(path) else { return }
    }
    guard let state = fileContext[path] else { return }
    let refreshed =
      gap.count == nil
      ? DiffContext.gaps(
        listedFiles.first { $0.path == path }?.diff ?? OmnigentWorkspaceUI.FileDiff.empty,
        lineCount: state.text?.lines.count
      ).first { $0.index == gap.index } ?? gap
      : gap
    fileContext[path] = state.expanding(refreshed, expansion)
  }

  /// Reads `path`'s text at the head for expanding context.
  /// - Returns: Whether it was read.
  private func loadFileContext(_ path: String) async -> Bool {
    guard let url = openPullRequest, let info = detail.value, let pullRequest = info.pullRequest
    else { return false }
    let previous = listedFiles.first { $0.path == path }?.renamedFrom
    var state = fileContext[path] ?? DiffContextState()
    guard !state.isLoading else { return false }
    state.isLoading = true
    state.failure = nil
    fileContext[path] = state
    let head = pullRequest.headSha
    do {
      let contents = try await core.pullRequestFileContents(
        sessionId: sessionID, path: path, base: info.baseRef, prUrl: url, previousPath: previous,
        baseSha: pullRequest.baseSha, headSha: head)
      guard openPullRequest == url, filesHead == head else { return false }
      state.text = DiffContextText(
        lines: DiffContextState.lines(of: contents.after ?? contents.before ?? ""))
      state.isLoading = false
      fileContext[path] = state
      return true
    } catch {
      guard openPullRequest == url else { return false }
      state.isLoading = false
      state.failure = coreError(error).message
      fileContext[path] = state
      return false
    }
  }

  // MARK: - Find

  /// Opens the find bar, or with it open keeps it (the view selects the query).
  public func openFind() {
    updateChangesView { $0.find.isOpen = true }
  }

  /// Closes the find bar.
  public func closeFind() {
    updateChangesView { view in
      view.find.isOpen = false
      view.findTarget = nil
    }
  }

  /// Changes the query; the match at or below the top of the view becomes the active one.
  /// - Parameter query: The query.
  public func setFindQuery(_ query: String) {
    updateChangesView { view in
      view.find.query = query
      view.findTarget = nil
    }
    seedFindMatch()
  }

  /// Turns match case on or off.
  public func toggleFindMatchCase() {
    updateChangesView { view in
      view.find.matchCase.toggle()
      view.findTarget = nil
    }
    seedFindMatch()
  }

  /// Turns regular expressions on or off.
  public func toggleFindRegex() {
    updateChangesView { view in
      view.find.regex.toggle()
      view.findTarget = nil
    }
    seedFindMatch()
  }

  /// The visible files the find bar searches.
  public var visibleFiles: [StackedDiffFile] {
    let hidden = changesView.hideViewed && isReviewing ? viewedState.viewed : []
    return ChangedPathFilter.visible(listedFiles, query: changesView.pathFilter, hiding: hidden)
  }

  /// The query's matches in the visible files, and in the files the filters hide.
  public var findResults: (visible: DiffFindResult, hidden: DiffFindResult) {
    let view = changesView
    guard view.find.isOpen, changesMode != .commits else {
      return (DiffFindResult(), DiffFindResult())
    }
    let visible = visibleFiles
    let shown = Set(visible.map(\.path))
    let search = { (files: [StackedDiffFile]) in
      DiffFind.matches(
        in: DiffFind.corpus(files), query: view.find.query, matchCase: view.find.matchCase,
        regex: view.find.regex)
    }
    return (search(visible), search(listedFiles.filter { !shown.contains($0.path) }))
  }

  /// The active match's index among `matches`.
  public func activeFindIndex(_ matches: [DiffFindMatch]) -> Int? {
    guard let target = changesView.findTarget, !matches.isEmpty else { return nil }
    return DiffFind.refreshedIndex(matches, previous: target)
  }

  /// Steps to the next or previous match, wrapping.
  /// - Parameter forward: Toward the end.
  public func stepFind(forward: Bool) {
    let matches = findResults.visible.matches
    guard !matches.isEmpty else { return }
    let index = DiffFind.step(
      from: activeFindIndex(matches), forward: forward, count: matches.count)
    show(matches[index])
  }

  private func seedFindMatch() {
    let matches = findResults.visible.matches
    guard !matches.isEmpty else { return }
    let index = DiffFind.firstAtOrBelow(
      matches, paths: visibleFiles.map(\.path), top: changesView.topPath)
    show(matches[index])
  }

  private func show(_ match: DiffFindMatch) {
    updateChangesView { $0.findTarget = match }
    reveal(match.target.path)
    if match.target.kind == .line, let side = match.target.side, let line = match.target.line {
      scroll(to: .line(path: match.target.path, side: side, line: line))
    } else {
      scroll(to: .file(match.target.path))
    }
  }
}

extension SessionPanelStore {
  /// Steps to the next or previous unresolved review conversation, wrapping: its file opens,
  /// filters hiding it clear, an outdated one's earlier comments show, and the diff scrolls to
  /// it.
  /// - Parameter forward: Toward the end.
  public func navigateUnresolvedThread(forward: Bool) {
    guard isReviewing else { return }
    let unresolved = (reviewThreads.value?.threads ?? []).filter { !$0.resolved }
    guard !unresolved.isEmpty else { return }
    let current = unresolved.firstIndex { $0.id == changesView.focusedThread }
    let start = current ?? (forward ? -1 : 0)
    let index = (start + (forward ? 1 : -1) + unresolved.count) % unresolved.count
    let next = unresolved[index]
    let file = listedFiles.first {
      $0.path == next.path || $0.previousPath == next.path || $0.diff?.oldPath == next.path
    }
    if next.outdated { setEarlierCommentsShown(file?.path ?? next.path, true) }
    updateChangesView { $0.focusedThread = next.id }
    guard let file else { return }
    if !visibleFiles.contains(where: { $0.path == file.path }) {
      let view = changesView
      if !ChangedPathFilter.matches(file, query: view.pathFilter) { setPathFilter("") }
      if view.hideViewed, viewedState.viewed.contains(file.path) { setHideViewed(false) }
    }
    reveal(file.path)
    updateChangesView { $0.topPath = file.path }
    if !next.outdated, !next.onFile, let line = next.line, let side = next.side {
      scroll(to: .line(path: file.path, side: side == .left ? .old : .new, line: line))
    } else {
      scroll(to: .file(file.path))
    }
  }
}

extension CreationLoad {
  /// Whether a read is in flight.
  public var isLoading: Bool {
    if case .loading = self { return true }
    return false
  }
}

extension OmnigentWorkspaceUI.FileDiff {
  /// A diff with nothing in it.
  static let empty = OmnigentWorkspaceUI.FileDiff(
    oldPath: nil, newPath: nil, change: .modified, hunks: [], splitRows: [], added: 0, removed: 0)
}

// MARK: - Stack Diff

/// The reviewer's choice of base for the Changes tab of a stacked pull request.
nonisolated public enum PullRequestStackDiffChoice: String, CaseIterable, Sendable {
  /// Follow the connected app’s policy.
  case automatic
  /// Compare with the previous pull request in this stack.
  case previous
  /// Show the complete pull request.
  case all

  /// The label shown in the diff base picker.
  public var title: String {
    switch self {
    case .automatic: "Automatic"
    case .previous: "This PR only"
    case .all: "All changes"
    }
  }
}

/// The exact provider revision on which a previous-member comparison depends.
nonisolated public struct PullRequestStackDiffBasis: Equatable, Hashable, Sendable {
  let scope: String
  let url: String
  let head: String
  let base: String
  let body: String
  /// Repository and commit of the previous pull request's head.
  public let parentRepository: String?
  /// The previous member’s commit.
  public let parentHead: String
  /// The pull request shown in the base menu.
  public let parentNumber: UInt64
  let parentOpen: Bool
  let baseIsParent: Bool
}

extension SessionPanelStore {
  /// The preceding provider-ordered stack member, when the order and both revisions are known.
  public var stackDiffBasis: PullRequestStackDiffBasis? {
    guard servesPullRequestMethod("ComparePullRequestRange"), let scope = stackScope,
      let pullRequest = detail.value?.pullRequest, pullRequest.url == openPullRequest,
      let head = pullRequest.headSha, !head.isEmpty, let base = pullRequest.baseSha, !base.isEmpty,
      case .loaded(let stack?) = pullRequestStack, stack.native, !stack.partial,
      let index = stack.members.firstIndex(where: { $0.url == pullRequest.url }), index > 0,
      stack.members[index].headSha == head
    else { return nil }
    let parent = stack.members[index - 1]
    guard let parentHead = parent.headSha else { return nil }
    let sameBranch = pullRequest.baseRef != nil && pullRequest.baseRef == parent.head
    let sameRepo =
      parent.headRepository?.lowercased() == detail.value?.repository?.lowercased()
      && parent.headRepository != nil
    return PullRequestStackDiffBasis(
      scope: scope, url: pullRequest.url, head: head, base: base,
      body: pullRequest.body ?? "", parentRepository: parent.headRepository, parentHead: parentHead,
      parentNumber: parent.number, parentOpen: parent.status == .open || parent.status == .draft,
      baseIsParent: sameBranch && sameRepo)
  }

  private static let stackChoicesKey = "omnigent.pullRequest.stackDiffBases.v1"
  private var stackChoiceKey: String? {
    guard let viewer = viewedScope?(), let pullRequest = openPullRequest else { return nil }
    return PullRequestWriteHolds.key(scope: viewer, sessionID: "", url: pullRequest)
  }

  /// The saved choice on this device, scoped to the signed-in viewer and PR.
  public var stackDiffChoice: PullRequestStackDiffChoice {
    _ = stackChoiceRevision
    guard let key = stackChoiceKey,
      let rows = preferences.array(forKey: Self.stackChoicesKey) as? [[String: String]],
      let raw = rows.first(where: { $0["key"] == key })?["choice"]
    else { return .automatic }
    return PullRequestStackDiffChoice(rawValue: raw) ?? .automatic
  }

  /// Selects a base and returns to the PR’s Changes tab.
  public func chooseStackDiff(_ choice: PullRequestStackDiffChoice) {
    guard let key = stackChoiceKey, stackDiffBasis != nil else { return }
    var rows = preferences.array(forKey: Self.stackChoicesKey) as? [[String: String]] ?? []
    rows.removeAll { $0["key"] == key }
    if choice != .automatic { rows.insert(["key": key, "choice": choice.rawValue], at: 0) }
    preferences.set(Array(rows.prefix(200)), forKey: Self.stackChoicesKey)
    stackChoiceRevision += 1
    setCommitsShown(false)
    setSinceSha(nil)
    opensChangesTab = true
  }

  /// A comparison can be requested when the user is looking at the full PR’s changes.
  public var desiredStackDiff: PullRequestStackDiffBasis? {
    guard changesMode == .changes, sinceSha == nil, let basis = stackDiffBasis else { return nil }
    switch stackDiffChoice {
    case .all: return nil
    case .automatic: return automaticStackDiff() && !basis.baseIsParent ? basis : nil
    case .previous: return basis
    }
  }

  /// A previous comparison for this PR was invalidated by a revision or stack edit.
  public var staleStackDiff: Bool {
    guard let wanted = desiredStackDiff, wanted.parentOpen, let previous = comparedStackBasis,
      wanted.scope == previous.scope
    else { return false }
    return wanted != previous && comparedStackPatch.value != nil
  }

  /// The read-only diff to display. A failed comparison falls back to the ordinary PR diff.
  public var activeStackPatch: CreationLoad<PullRequestFiles>? {
    guard let basis = desiredStackDiff, basis.parentOpen else { return nil }
    if comparedStackBasis != basis { return .loading }
    if comparedStackPatch.error != nil || comparedStackPatch.value?.unavailable != nil {
      return nil
    }
    return comparedStackPatch
  }

  /// What happened to an explicit request to compare with the parent.
  public var stackDiffNotice: String? {
    guard let basis = desiredStackDiff else { return nil }
    if staleStackDiff { return "This stack changed since it was compared." }
    guard stackDiffChoice == .previous else { return nil }
    let parent = "#\(basis.parentNumber)"
    if !basis.parentOpen { return "\(parent) was closed. Showing all changes." }
    guard comparedStackBasis == basis else { return nil }
    if let message = comparedStackPatch.error?.message ?? comparedStackPatch.value?.unavailable {
      if message.localizedCaseInsensitiveContains("not part of the selected pull request") {
        return "\(parent) changed after this PR was pushed. Showing all changes."
      }
      if message.localizedCaseInsensitiveContains("pull request changed") {
        return "This stack changed since it was compared. Reload to compare the new revision."
      }
      return "Couldn’t compare this PR with \(parent). Showing all changes."
    }
    return nil
  }

  /// Reads the parent-to-child patch through the host, then checks the viewer and both revisions again.
  public func loadStackDiff(reload: Bool = false) async {
    if reload {
      await reloadDetail()
      await refreshPullRequestStack()
    }
    guard let basis = desiredStackDiff, basis.parentOpen else { return }
    if !reload, staleStackDiff || comparedStackBasis == basis && comparedStackPatch != .idle {
      return
    }
    comparingStackGeneration += 1
    let generation = comparingStackGeneration
    comparedStackBasis = basis
    comparedStackPatch = .loading
    let result: CreationLoad<PullRequestFiles>
    do {
      let patch = try await core.pullRequestCompareDiff(
        sessionId: sessionID, prUrl: basis.url,
        fromSha: basis.parentHead, headSha: basis.head)
      if let answer = patch.headSha, answer != basis.head {
        throw CoreError.InvalidState(message: "The pull request changed during comparison.")
      }
      result = PullRequestFiles.parsing(patch, failure: PullRequestFiles.unreadableCommit)
    } catch {
      result = .failed(coreError(error))
    }
    guard generation == comparingStackGeneration, comparedStackBasis == basis else { return }
    guard desiredStackDiff == basis else {
      comparedStackBasis = nil
      comparedStackPatch = .idle
      return
    }
    comparedStackPatch = result
  }
}
