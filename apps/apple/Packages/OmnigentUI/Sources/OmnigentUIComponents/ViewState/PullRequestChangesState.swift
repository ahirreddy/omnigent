import Foundation
public import OmnigentCoreFFI
public import OmnigentPlatform
public import OmnigentWorkspaceUI

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// One commit in the Commits view and "Changes since" picker.
public typealias PullRequestCommitRow = OmnigentCoreFFI.PullRequestCommit
nonisolated extension PullRequestCommit: @retroactive Identifiable {
  /// Commit SHA identifier.
  public var id: String { sha }
  /// First seven characters of the commit SHA.
  public var shortSha: String { String(sha.prefix(7)) }
  var authoredDate: Date? { parseISO8601Date(date) }
  func headOfLabel(numberPrefix: String = "#") -> String? {
    let numbers = headOf.map { "\(numberPrefix)\($0.number)" }
    return numbers.isEmpty ? nil : "Head of \(numbers.joined(separator: ", "))"
  }
  /// Filters commits matching `query` by SHA, title, or author.
  public static func filter(_ commits: [Self], query: String) -> [Self] {
    guard let needle = query.trimmedNonEmpty?.lowercased() else { return commits }
    return commits.filter { commit in
      [commit.sha, commit.title, commit.author ?? ""].contains { $0.lowercased().contains(needle) }
    }
  }
}
/// Commit list state.
nonisolated public struct PullRequestCommitsState: Hashable, Sendable {
  /// Commits, oldest first.
  public var commits: [PullRequestCommitRow] = []
  /// Provider PR number prefix (`#`, `!`).
  public var numberPrefix = "#"
  /// Whether more commits exist on the provider.
  public var hasMore = false
  /// Maximum number of commits listed.
  public var limit: UInt64 = 250
  /// Whether commits are loading.
  public var isLoading = false
  /// Whether commit history is unavailable.
  public var isUnavailable = false
  /// Load failure message.
  public var error: String?
  /// Current search query.
  public var query = ""
  /// Creates an empty commit list.
  public init() {}
}
/// Navigation bar above an individual commit patch.
nonisolated public struct PullRequestCommitBarState: Hashable, Sendable {
  /// Open commit SHA.
  public var sha: String
  /// Commit title, when known.
  public var title: String?
  /// Older commit SHA.
  public var previous: String?
  /// Newer commit SHA.
  public var next: String?
  /// Creates commit bar state.
  public init(sha: String, title: String?, previous: String?, next: String?) {
    (self.sha, self.title, self.previous, self.next) = (sha, title, previous, next)
  }
}
/// Find bar state for PR changes.
nonisolated public struct PullRequestFindState: Hashable, Sendable {
  /// Whether the find bar is open.
  public var isOpen = false
  /// Search query text.
  public var query = ""
  /// Case-sensitive search flag.
  public var matchCase = false
  /// Regular expression search flag.
  public var regex = false
  /// Status text (e.g. `"3 of 12"`).
  public var status = ""
  /// Total visible matches.
  public var total = 0
  /// Hidden match summary, if any.
  public var hidden: String?
  /// Creates a closed find bar.
  public init() {}
}
/// Viewed-file progress counter and filter flag.
nonisolated public struct PullRequestViewedProgress: Hashable, Sendable {
  /// Count of viewed files.
  public var viewed: Int
  /// Total listed files.
  public var total: Int
  /// Whether the file list is truncated.
  public var partial: Bool
  /// Whether viewed files are hidden.
  public var hideViewed: Bool
  /// Creates viewed progress state.
  public init(viewed: Int, total: Int, partial: Bool, hideViewed: Bool) {
    (self.viewed, self.total, self.partial) = (viewed, total, partial)
    self.hideViewed = hideViewed
  }
  /// Formatted progress label.
  public var label: String { "\(viewed) / \(total) files viewed\(partial ? " (partial)" : "")" }
}
/// State for the "Changes since" commit picker.
nonisolated public struct PullRequestChangesSinceState: Hashable, Sendable {
  /// Commits newest first, excluding head.
  public var commits: [PullRequestCommitRow] = []
  /// Provider PR number prefix.
  public var numberPrefix = "#"
  /// Selected commit SHA, or `nil` for PR base.
  public var selected: String?
  /// Picker button label.
  public var label = "Since PR base"
  /// Whether commits are loading.
  public var isLoading = false
  /// Load error message.
  public var error: String?
  /// Note when commit list is truncated.
  public var limitNote: String?
  /// Creates base-selected picker state.
  public init() {}
}
/// Main body content of the Changes tab.
public enum PullRequestChangesBody {
  case commits(PullRequestCommitsState)
  case message(String, isLoading: Bool, action: (title: String, run: @MainActor () -> Void)?)
  case diff(StackedDiffContent)
}
/// One changed file in the sidebar tree.
nonisolated public struct PullRequestTreeFile: Hashable, Sendable {
  /// File path.
  public var path: String
  /// Change kind.
  public var kind: ChangedFileKind
  /// Added lines count.
  public var added: UInt64?
  /// Removed lines count.
  public var removed: UInt64?
  /// Creates a tree file entry.
  public init(path: String, kind: ChangedFileKind, added: UInt64?, removed: UInt64?) {
    (self.path, self.kind, self.added, self.removed) = (path, kind, added, removed)
  }
}
/// Comments attached to files without a displayable diff.
public struct PullRequestUnavailableComments: Identifiable {
  /// File path.
  public var path: String
  /// Optional header action view.
  public var actions: NativeView?
  /// Comments view.
  public var comments: NativeView
  /// Stable identifier.
  public var id: String { path }
  /// Creates an unavailable-comments group.
  public init(path: String, actions: NativeView?, comments: NativeView) {
    (self.path, self.actions, self.comments) = (path, actions, comments)
  }
}
/// State for the PR Changes tab.
public struct PullRequestChangesState {
  /// Review conversations warning or error.
  public var reviewNotice: String?
  /// Whether more review conversations can be loaded.
  public var hasMoreThreads = false
  /// Changed-file list truncation or warning note.
  public var listingNotice: String?
  /// Search coverage note when patch lacks some files.
  public var coverageNote: String?
  /// Whether to show the viewed-marks reset notice.
  public var showsResetNotice = false
  /// Whether the provider offers commit history.
  public var offersCommits = false
  /// Whether Commits mode is active.
  public var showsCommitList = false
  /// "Changes since" picker state.
  public var changesSince: PullRequestChangesSinceState?
  /// Whether file list, layout, and collapse controls show.
  public var showsFileControls = false
  /// Whether unresolved conversations can be stepped through.
  public var canNavigateThreads = false
  /// Whether review conversations are loading.
  public var isLoadingThreads = false
  /// Diff layout mode.
  public var layout = DiffLayoutMode.unified
  /// Whether all visible files are collapsed.
  public var allCollapsed = false
  /// Find bar state; `nil` in commits mode.
  public var find: PullRequestFindState?
  /// Viewed-files progress state.
  public var progress: PullRequestViewedProgress?
  /// Commit navigation bar above an open commit.
  public var commitBar: PullRequestCommitBarState?
  /// Sidebar tree files after filtering.
  public var treeFiles: [PullRequestTreeFile] = []
  /// Placeholder message in the sidebar.
  public var treeMessage: String?
  /// Whether the sidebar tree is loading.
  public var treeLoading = false
  /// Viewed file paths.
  public var viewedPaths: Set<String> = []
  /// Top visible diff file path.
  public var activePath: String?
  /// Current path filter query.
  public var pathFilter = ""
  /// Whether the path filter field is offered.
  public var offersFilter = false
  /// Tab body content.
  public var body = PullRequestChangesBody.message("", isLoading: true, action: nil)
  /// Comments on files without diffs.
  public var unavailable: [PullRequestUnavailableComments] = []
  /// Whether local comments failed to load.
  public var localCommentsFailed = false
  /// Creates an empty Changes tab state.
  public init() {}
}
/// Actions for the PR Changes tab; `nil` hides the corresponding control.
public struct PullRequestChangesActions {
  /// Load more review conversations.
  public var loadMoreThreads: (@MainActor () -> Void)?
  /// Dismiss the viewed-marks reset notice.
  public var dismissResetNotice: (@MainActor () -> Void)?
  /// Switch between commits (`true`) and changes (`false`).
  public var showCommits: (@MainActor (Bool) -> Void)?
  /// Choose the "Changes since" commit, or `nil` for PR base.
  public var setSince: (@MainActor (String?) -> Void)?
  /// Load commits when opening "Changes since".
  public var openSince: (@MainActor () -> Void)?
  /// Step to next (`true`) or previous unresolved conversation.
  public var navigateThread: (@MainActor (Bool) -> Void)?
  /// Switch unified/side-by-side layout.
  public var setLayout: (@MainActor (DiffLayoutMode) -> Void)?
  /// Collapse or expand all visible files.
  public var toggleAll: (@MainActor () -> Void)?
  /// Open or close the find bar.
  public var setFindOpen: (@MainActor (Bool) -> Void)?
  /// Update the find query.
  public var setFindQuery: (@MainActor (String) -> Void)?
  /// Toggle case-sensitive find.
  public var toggleMatchCase: (@MainActor () -> Void)?
  /// Toggle regex find.
  public var toggleRegex: (@MainActor () -> Void)?
  /// Step to next (`true`) or previous find match.
  public var stepFind: (@MainActor (Bool) -> Void)?
  /// Clear filters hiding find matches.
  public var showHidden: (@MainActor () -> Void)?
  /// Hide or show viewed files.
  public var setHideViewed: (@MainActor (Bool) -> Void)?
  /// Return from a commit patch to the commit list.
  public var backToCommits: (@MainActor () -> Void)?
  /// Open a commit patch inline.
  public var openCommit: (@MainActor (String) -> Void)?
  /// Open a commit patch in a separate tab.
  public var openCommitInTab: (@MainActor (String) -> Void)?
  /// Update commit search query.
  public var setCommitQuery: (@MainActor (String) -> Void)?
  /// Jump to a file from the sidebar tree.
  public var jumpToFile: (@MainActor (String) -> Void)?
  /// Update path filter text.
  public var setPathFilter: (@MainActor (String) -> Void)?
  /// Retry loading local comments.
  public var retryLocalComments: (@MainActor () -> Void)?
  /// Stacked diff actions.
  public var diff = StackedDiffActions()
  /// Creates empty actions.
  public init() {}
}

// MARK: - PullRequestReviewState
/// A comment inside an inline review conversation.
public typealias PullRequestReviewCommentRow = OmnigentCoreFFI.ReviewComment
nonisolated extension ReviewComment: @retroactive Identifiable, ProviderLinkDated {
  var displayAuthor: String { author ?? "unknown" }
  /// Whether the provider hides this comment.
  public var hidden: Bool { minimized }
}
/// Inline review conversation wrapping ``ReviewThread`` with UI-only reply state.
@dynamicMemberLookup
nonisolated public struct PullRequestReviewThreadState: Hashable, Sendable, Identifiable,
  CoreRecordWrapping
{
  /// Core review thread payload.
  public var thread: ReviewThread
  /// Whether the viewer can reply.
  public var canReply: Bool
  /// Draft reply text.
  public var reply: String
  /// Whether to show the original diff hunk for unplaced threads.
  public var showsOriginalContext = false
  /// Lines replaced by a review suggestion, if available.
  public var suggestionSource: PullRequestSuggestionSource?
  var lineLabelOverride: String?
  /// Core key path for dynamic member lookup.
  public static var coreKeyPath: WritableKeyPath<Self, ReviewThread> { \.thread }
  /// Stable thread identifier.
  public var id: String { thread.id }
  /// Human-readable line range or file-conversation label.
  public var lineLabel: String {
    if let lineLabelOverride { return lineLabelOverride }
    let line = thread.outdated ? thread.originalLine : thread.line
    let start = thread.outdated ? thread.originalStartLine : thread.startLine
    return Self.lineLabel(old: thread.side == .left, start: start, end: thread.onFile ? nil : line)
  }
  /// Thread comments, oldest first.
  public var comments: [ReviewComment] {
    get { thread.comments.comments }
    set { thread.comments.comments = newValue }
  }
  var hasOlderComments: Bool { thread.comments.hasMore }
  /// Comment loading warning, if any.
  public var warning: String? { thread.comments.warning }
  var originalContext: String? {
    showsOriginalContext && !thread.diffHunk.isEmpty ? thread.diffHunk : nil
  }
  /// Creates a conversation directly from ``ReviewThread``.
  public init(
    thread: ReviewThread, canReply: Bool = false, reply: String = "",
    showsOriginalContext: Bool = false, suggestionSource: PullRequestSuggestionSource? = nil
  ) {
    (self.thread, self.canReply, self.reply) = (thread, canReply, reply)
    (self.showsOriginalContext, self.suggestionSource) = (showsOriginalContext, suggestionSource)
  }
  /// Formats a thread's line range label.
  public static func lineLabel(old: Bool, start: UInt64?, end: UInt64?) -> String {
    guard let end else { return "File conversation" }
    let side = old ? "Old" : "New"
    return start.map { $0 < end ? "\(side) lines \($0)\u{2013}\(end)" : "\(side) line \(end)" }
      ?? "\(side) line \(end)"
  }
}
/// Draft state for a new conversation anchored to diff lines.
nonisolated public struct PullRequestNewThreadState: Hashable, Sendable {
  /// Formatted target line range label.
  public var lineLabel: String
  /// Draft comment body.
  public var body: String
  /// Validation problem preventing posting.
  public var problem: String?
  /// Whether the comment targets the agent instead of the provider.
  public var toAgent = false
  /// Whether the provider accepts new threads.
  public var offersProvider = true
  /// Whether local agent comments are offered.
  public var offersAgent = false
  /// Whether the PR moved since lines were selected.
  public var isStale = false
  /// Creates new-thread draft state.
  public init(lineLabel: String, body: String, problem: String?) {
    (self.lineLabel, self.body, self.problem) = (lineLabel, body, problem)
  }
}
/// Actions for inline review conversations; `nil` hides the corresponding control.
public struct PullRequestReviewActions {
  /// Host controls for changing a thread's resolved state.
  public var resolution: (@MainActor (String) -> NativeView?)?
  /// Host controls for a published inline comment.
  public var commentTools: (@MainActor (String, String) -> NativeView?)?
  /// Update a thread's draft reply text.
  public var setReply: (@MainActor (_ threadID: String, _ text: String) -> Void)?
  /// Post a thread's reply.
  public var reply: (@MainActor (_ threadID: String) -> Void)?
  /// Stage a reply or new thread as a pending review draft.
  public var stage: (@MainActor (_ thread: String?) -> Void)?
  /// Whether comments can publish immediately without confirming a pending review.
  public var canPublishImmediately = true
  /// Button title for staging a private review draft.
  public var stageTitle = "Add to review"
  /// Load older comments for a thread.
  public var loadOlder: (@MainActor (_ threadID: String) -> Void)?
  /// Update the new conversation body text.
  public var setNewBody: (@MainActor (String) -> Void)?
  /// Post the new conversation.
  public var postNew: (@MainActor () -> Void)?
  /// Discard the new conversation draft.
  public var cancelNew: (@MainActor () -> Void)?
  /// Direct the new comment to the agent (`true`) or provider (`false`).
  public var setNewToAgent: (@MainActor (Bool) -> Void)?
  /// Whether a review mutation is in flight.
  public var isBusy = false
  /// Provider account replies post as.
  public var account: String?
  /// Provider display name.
  public var providerName = "GitHub"
  /// Creates empty review actions.
  public init() {}
}
