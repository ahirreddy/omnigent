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

/// Places the open PR's review threads and local comments on its stacked diff, as the web's
/// `reviewThreadAnnotations` and `PullRequestFileSection` do: a thread or comment on a line the
/// diff shows sits under that line; one that is outdated, about the whole file, read at another
/// revision, or outside the diff's hunks sits under its file's header. Earlier (outdated) ones
/// show only once the file's "Show earlier comments" is on.
enum ReviewThreadsAdapter {
  /// What may be written on the diff.
  struct Permissions {
    /// The provider takes new threads at the revision shown.
    var canCreate: Bool
    /// The server keeps local comments for the agent.
    var canCommentLocally: Bool
    /// The viewer may change the session.
    var canEdit: Bool
  }

  /// The diff's annotations for `files`: threads, local comments, the new thread, and choosing
  /// lines.
  /// - Parameters:
  ///   - panel: The session's panel store.
  ///   - files: The diff's files.
  ///   - canEdit: The caller can change the session.
  /// - Returns: The annotations; none when the host has no review threads.
  static func annotations(
    _ panel: SessionPanelStore, files: [OmnigentWorkspaceUI.FileDiff], canEdit: Bool
  ) -> StackedDiffAnnotations {
    annotations(
      panel, files: files.map(StackedDiffFile.init(diff:)),
      permissions: permissions(panel, canEdit: canEdit))
  }

  /// Who may write what on the open PR's diff, as the web's `threadContext.canCreate` and
  /// `canCommentLocally`.
  static func permissions(_ panel: SessionPanelStore, canEdit: Bool) -> Permissions {
    let info = panel.detail.value
    let pullRequest = info?.pullRequest
    let patch = panel.files.value
    let open = pullRequest.map { $0.status == .open || $0.status == .draft } ?? false
    let atPatch =
      pullRequest?.headSha != nil && pullRequest?.baseSha != nil
      && patch?.headSha == pullRequest?.headSha && patch?.baseSha == pullRequest?.baseSha
    let canCreate =
      canEdit && info?.capabilities.reviewThreadCreation == true && open && atPatch
      && panel.reviewThreads.value != nil
    let revision = panel.reviewRevision
    let local =
      canEdit && panel.offersLocalComments && revision.head != nil && revision.base != nil
    return Permissions(canCreate: canCreate, canCommentLocally: local, canEdit: canEdit)
  }

  /// The annotations for `files` with `permissions`.
  static func annotations(
    _ panel: SessionPanelStore, files: [StackedDiffFile], permissions: Permissions,
    in environment: NativeViewContext = .init()
  ) -> StackedDiffAnnotations {
    var annotations = StackedDiffAnnotations()
    guard let info = panel.detail.value, info.pullRequest != nil else { return annotations }
    let context = placement(panel, info: info, permissions: permissions, in: environment)
    for file in files { place(file, context, into: &annotations) }
    annotations.selection = panel.newReviewThread.map(selection)
    if permissions.canCreate || permissions.canCommentLocally {
      let forced: ReviewCommentDestination? = permissions.canCreate ? nil : .agent
      annotations.select = { lines in
        panel.selectReviewLines(
          ReviewThreadDraft(
            path: lines.path, side: lines.side == .old ? .left : .right, start: lines.start,
            end: lines.end, hunk: lines.hunk),
          destination: forced)
      }
    }
    return annotations
  }

  /// What placing one file's threads and comments needs.
  struct Placement {
    let environment: NativeViewContext
    let threads: [ReviewThread]
    let localComments: [LocalReviewComment]
    /// The threads were read at the revision the diff shows.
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

  static func placement(
    _ panel: SessionPanelStore, info: PullRequestInfo, permissions: Permissions,
    in environment: NativeViewContext = .init()
  ) -> Placement {
    let pullRequest = info.pullRequest
    let page = panel.reviewThreads.value
    return Placement(
      environment: environment,
      threads: info.capabilities.reviewThreads ? page?.threads ?? [] : [],
      localComments: panel.openLocalComments,
      matching: page.map {
        $0.headSha == pullRequest?.headSha && $0.baseSha == pullRequest?.baseSha
      }
        ?? false,
      draft: panel.newReviewThread,
      newThread: panel.newReviewThread.map { newThreadState($0, panel, permissions) },
      replies: panel.reviewReplies, permissions: permissions, caps: info.capabilities,
      earlierShown: panel.changesView.shownEarlierComments,
      actions: actions(panel, permissions: permissions, caps: info.capabilities, in: environment),
      localActions: localActions(panel, canEdit: permissions.canEdit),
      isEarlier: { panel.isEarlier($0) }, viewer: panel.viewedScope?()?.user)
  }

  /// Puts `file`'s threads and comments under their lines, or under its header.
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
    let draft = context.draft.flatMap { $0.path == file.path ? $0 : nil }
    let newAnchor = draft.map(newThreadAnchor)
    let anchors = Set(placed.keys).union(placedLocal.keys).union(newAnchor.map { [$0] } ?? [])
    for anchor in anchors {
      annotations.lines[anchor] = PullRequestReviewThreadsView(
        threads: placed[anchor] ?? [],
        newThread: anchor == newAnchor ? context.newThread : nil,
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

  private static func newThreadAnchor(_ draft: ReviewThreadDraft) -> DiffLineAnchor {
    DiffLineAnchor(path: draft.path, side: draft.side == .left ? .old : .new, line: draft.end)
  }

  private static func newThreadState(
    _ draft: ReviewThreadDraft, _ panel: SessionPanelStore, _ permissions: Permissions
  ) -> PullRequestNewThreadState {
    var state = PullRequestNewThreadState(
      lineLabel: PullRequestReviewThreadState.lineLabel(
        old: draft.side == .left, start: draft.start, end: draft.end),
      body: draft.body,
      problem: draft.body.isEmpty ? nil : reviewCommentProblem(body: draft.body))
    state.toAgent = draft.destination == .agent
    state.offersProvider = permissions.canCreate
    state.offersAgent = permissions.canCommentLocally
    state.isStale = panel.newReviewThreadIsStale
    return state
  }

  private static func selection(_ draft: ReviewThreadDraft) -> DiffLineSelection {
    DiffLineSelection(
      path: draft.path, side: draft.side == .left ? .old : .new, start: draft.start,
      end: draft.end, hunk: draft.hunk)
  }

  private static func actions(
    _ panel: SessionPanelStore, permissions: Permissions, caps: PullRequestCapabilities,
    in environment: NativeViewContext
  ) -> PullRequestReviewActions {
    var actions = PullRequestReviewActions()
    actions.commentTools = { thread, id in
      PublishedCommentControl.view(
        panel, canEdit: permissions.canEdit, thread: thread, id: id, in: environment)
    }
    actions.resolution = { thread in
      guard permissions.canEdit, let action = panel.resolutionAction(thread) else { return nil }
      let button = ContentAction(
        action == .resolve ? "Resolve conversation" : "Reopen conversation", in: environment
      ) {
        Task { await panel.setThreadResolution(action == .resolve, thread: thread) }
      }
      button.isEnabled =
        environment.isEnabled && panel.pendingEdit == nil && !panel.hasUnconfirmedPullRequestWrite
      return button
    }
    actions.isBusy = panel.pendingEdit != nil || panel.hasUnconfirmedPullRequestWrite
    if panel.offersPendingReview {
      actions.canPublishImmediately = panel.canPublishReviewComment
      if permissions.canEdit && panel.canAddPendingReviewDraft {
        actions.stageTitle =
          panel.pendingReview.value?.review == nil ? "Start a review" : "Add to review"
        actions.stage = { thread in Task { await panel.addPendingReviewDraft(thread: thread) } }
      }
    }
    actions.account = panel.detail.value?.selectedAccount
    actions.providerName = panel.detail.value?.providerName ?? "GitHub"
    actions.loadOlder = { id in Task { await panel.loadOlderReviewComments(id) } }
    guard permissions.canEdit else { return actions }
    if caps.reviewThreadReplies {
      actions.setReply = { id, text in panel.setReviewReply(text, for: id) }
      actions.reply = { id in Task { await panel.replyToReviewThread(id) } }
    }
    if permissions.canCreate || permissions.canCommentLocally || panel.newReviewThread != nil {
      actions.setNewBody = { panel.setNewReviewThreadBody($0) }
      actions.postNew = { Task { await panel.startReviewThread() } }
      actions.cancelNew = { panel.cancelNewReviewThread() }
    }
    if permissions.canCommentLocally {
      actions.setNewToAgent = { panel.setNewReviewThreadDestination($0 ? .agent : .github) }
    }
    return actions
  }

  private static func localActions(_ panel: SessionPanelStore, canEdit: Bool)
    -> PullRequestLocalCommentActions
  {
    var actions = PullRequestLocalCommentActions()
    actions.isBusy = panel.pendingEdit != nil
    guard canEdit else { return actions }
    actions.edit = { id, body, done in Task { done(await panel.editLocalComment(id, body: body)) } }
    actions.delete = { id in Task { await panel.deleteLocalComment(id) } }
    return actions
  }
}

extension PullRequestFileActionsView: PageContent {}
extension PullRequestUnavailableCommentsView: PageContent {}
extension PullRequestReviewThreadsView: PageContent {}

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

// MARK: - States

/// Where threads and local comments sit on a file's diff, and their cards' states.
extension ReviewThreadsAdapter {
  /// Where a thread sits, when the diff shows its line on its side.
  static func anchor(
    _ thread: ReviewThread, in file: OmnigentWorkspaceUI.FileDiff, path: String? = nil
  ) -> DiffLineAnchor? {
    guard !thread.outdated, !thread.onFile, let line = thread.line, let side = thread.side else {
      return nil
    }
    return shown(line, old: side == .left, in: file, path: path ?? file.path)
  }

  /// Where a local comment sits, when the diff shows its whole range on its side.
  static func anchor(
    _ comment: LocalReviewComment, in file: OmnigentWorkspaceUI.FileDiff, path: String
  ) -> DiffLineAnchor? {
    let old = comment.anchor.side == .left
    let start = comment.anchor.startLine ?? comment.anchor.line
    guard
      let hunk = file.hunks.first(where: { hunk in shows(hunk, comment.anchor.line, old: old) }),
      shows(hunk, start, old: old)
    else { return nil }
    return DiffLineAnchor(path: path, side: old ? .old : .new, line: comment.anchor.line)
  }

  private static func shown(
    _ line: UInt64, old: Bool, in file: OmnigentWorkspaceUI.FileDiff, path: String
  ) -> DiffLineAnchor? {
    let isShown = file.hunks.contains { shows($0, line, old: old) }
    return isShown ? DiffLineAnchor(path: path, side: old ? .old : .new, line: line) : nil
  }

  private static func shows(_ hunk: OmnigentWorkspaceUI.DiffHunk, _ line: UInt64, old: Bool)
    -> Bool
  {
    hunk.lines.contains { row in
      old
        ? row.kind != .added && row.oldNumber == line
        : row.kind != .removed && row.newNumber == line
    }
  }

  static func threadState(
    _ thread: ReviewThread, reply: String?, canEdit: Bool, caps: PullRequestCapabilities
  ) -> PullRequestReviewThreadState {
    PullRequestReviewThreadState(
      thread: thread, canReply: canEdit && caps.reviewThreadReplies && thread.canReply,
      reply: reply ?? "")
  }

  static func localState(
    _ comment: LocalReviewComment, earlier: Bool, context: Placement
  ) -> PullRequestLocalCommentState {
    // Anyone who may edit the session edits a comment without an author (single-user mode).
    let own =
      context.permissions.canEdit && (comment.author == nil || comment.author == context.viewer)
    return PullRequestLocalCommentState(
      id: comment.id,
      lineLabel: PullRequestLocalCommentState.lineLabel(
        old: comment.anchor.side == .left, start: comment.anchor.startLine,
        end: comment.anchor.line),
      earlier: earlier, addressed: comment.status == "addressed", body: comment.body,
      canEdit: own)
  }

  static func withContext(
    _ state: PullRequestReviewThreadState, _ thread: ReviewThread
  ) -> PullRequestReviewThreadState {
    var state = state
    state.showsOriginalContext = !thread.diffHunk.isEmpty
    return state
  }
}

// MARK: - Suggestions

/// The lines a review suggestion replaces, as the web's `reviewSuggestionSource`: the range in
/// the diff on screen, or the comment's own snippet once the code moved on.
extension ReviewThreadsAdapter {
  /// The source for `thread`'s suggestions; `nil` when no comment suggests anything or the
  /// lines can't be read whole.
  /// - Parameters:
  ///   - thread: The conversation.
  ///   - file: Its file's diff at the revision shown; `nil` when read at another one.
  /// - Returns: The lines and where they start.
  static func suggestionSource(_ thread: ReviewThread, file: OmnigentWorkspaceUI.FileDiff?)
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
    guard !lines.isEmpty else { return nil }
    return PullRequestSuggestionSource(line: start, lines: lines, original: true)
  }

  /// Lines `start` through `end` of one side of `file`; none unless the diff holds them all.
  static func lines(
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
