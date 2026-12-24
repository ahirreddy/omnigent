public import Foundation
public import OmnigentCoreFFI
public import OmnigentPlatform
public import OmnigentWorkspaceUI

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// One commit as the Commits view and the "Changes since" picker list it (the core's `PullRequestCommit`).
public typealias PullRequestCommitRow = OmnigentCoreFFI.PullRequestCommit

nonisolated extension PullRequestCommit: @retroactive Identifiable {
  /// The id.
  public var id: String { sha }
  /// The first seven characters of the id.
  public var shortSha: String { String(sha.prefix(7)) }
  /// Parsed authored date.
  public var authoredDate: Date? { parseISO8601Date(date) }

  /// "Head of #41" when it heads another pull request.
  public func headOfLabel(numberPrefix: String = "#") -> String? {
    let numbers = headOf.map { "\(numberPrefix)\($0.number)" }
    return numbers.isEmpty ? nil : "Head of \(numbers.joined(separator: ", "))"
  }

  /// Creates a commit row from UI values.
  public init(
    sha: String, title: String, author: String?, date: Date?, headOf: [CommitHeadOf] = []
  ) {
    self.init(
      sha: sha, title: title, author: author, date: date?.formatted(.iso8601), headOf: headOf)
  }

  /// Commits whose id, title or author contains `query`, ignoring case (the web's
  /// `filterCommits`).
  public static func filter(_ commits: [Self], query: String) -> [Self] {
    let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !needle.isEmpty else { return commits }
    return commits.filter { commit in
      [commit.sha, commit.title, commit.author ?? ""].contains { $0.lowercased().contains(needle) }
    }
  }
}

/// The commit list's state.
nonisolated public struct PullRequestCommitsState: Hashable, Sendable {
  /// Oldest first.
  public var commits: [PullRequestCommitRow] = []
  /// Provider PR number prefix ("#", "!").
  public var numberPrefix = "#"
  /// The provider has more than it listed.
  public var hasMore = false
  /// The most commits listed.
  public var limit: UInt64 = 250
  /// Being read with none shown.
  public var isLoading = false
  /// The history cannot be read here.
  public var isUnavailable = false
  /// Why the read failed.
  public var error: String?
  /// The search.
  public var query = ""

  /// An empty list.
  public init() {}
}

/// The bar over one commit's patch: back to the list, and to the older or newer commit.
nonisolated public struct PullRequestCommitBarState: Hashable, Sendable {
  /// The commit.
  public var sha: String
  /// Its title, when the list has it.
  public var title: String?
  /// The older commit.
  public var previous: String?
  /// The newer commit.
  public var next: String?

  /// Creates the bar.
  public init(sha: String, title: String?, previous: String?, next: String?) {
    self.sha = sha
    self.title = title
    self.previous = previous
    self.next = next
  }
}

/// The find bar.
nonisolated public struct PullRequestFindState: Hashable, Sendable {
  /// Shows the field.
  public var isOpen = false
  /// The query.
  public var query = ""
  /// Case-sensitive.
  public var matchCase = false
  /// A regular expression.
  public var regex = false
  /// "3 of 12", "No results", "Invalid".
  public var status = ""
  /// Matches to step through.
  public var total = 0
  /// "+4 in hidden files" when the filters hide matches.
  public var hidden: String?

  /// A closed bar.
  public init() {}
}

/// The viewed count, its bar and Hide viewed.
nonisolated public struct PullRequestViewedProgress: Hashable, Sendable {
  /// Viewed files.
  public var viewed: Int
  /// Listed files.
  public var total: Int
  /// The list is truncated, so the total is a lower bound.
  public var partial: Bool
  /// Viewed files are hidden.
  public var hideViewed: Bool

  /// Creates the progress.
  public init(viewed: Int, total: Int, partial: Bool, hideViewed: Bool) {
    self.viewed = viewed
    self.total = total
    self.partial = partial
    self.hideViewed = hideViewed
  }

  /// "2 / 5 files viewed (partial)".
  public var label: String {
    "\(viewed) / \(total) files viewed\(partial ? " (partial)" : "")"
  }
}

/// The "Changes since" picker: the PR base, or one of its commits.
nonisolated public struct PullRequestChangesSinceState: Hashable, Sendable {
  /// Newest first, without the head.
  public var commits: [PullRequestCommitRow] = []
  /// Provider PR number prefix ("#", "!").
  public var numberPrefix = "#"
  /// The picked commit, or `nil` for the PR base.
  public var selected: String?
  /// "Since PR base", "Since abc1234".
  public var label = "Since PR base"
  /// The list is being read.
  public var isLoading = false
  /// Why it failed; opening the picker again retries.
  public var error: String?
  /// Only the first commits are listed.
  public var limitNote: String?

  /// The base.
  public init() {}
}

/// What the Changes tab's body shows.
public enum PullRequestChangesBody {
  /// The commit list.
  case commits(PullRequestCommitsState)
  /// A message in place of the files, with a button when something clears it.
  case message(String, isLoading: Bool, action: (title: String, run: @MainActor () -> Void)?)
  /// The files.
  case diff(StackedDiffContent)
}

/// A file of the sidebar's tree.
nonisolated public struct PullRequestTreeFile: Hashable, Sendable {
  /// The file.
  public var path: String
  /// How it changed.
  public var kind: ChangedFileKind
  /// Added lines.
  public var added: UInt64?
  /// Removed lines.
  public var removed: UInt64?

  /// Creates a file.
  public init(path: String, kind: ChangedFileKind, added: UInt64?, removed: UInt64?) {
    self.path = path
    self.kind = kind
    self.added = added
    self.removed = removed
  }
}

/// Comments on files the diff can't show: earlier revisions and files without a diff.
public struct PullRequestUnavailableComments: Identifiable {
  /// The file.
  public var path: String
  /// File actions (show earlier comments).
  public var actions: NativeView?
  /// The comments.
  public var comments: NativeView

  /// The path.
  public var id: String { path }

  /// Creates a group.
  public init(path: String, actions: NativeView?, comments: NativeView) {
    self.path = path
    self.actions = actions
    self.comments = comments
  }
}

/// The Changes tab, as the web's `PullRequestChangesTab` lays it out.
public struct PullRequestChangesState {
  /// Why review conversations are incomplete or failed.
  public var reviewNotice: String?
  /// More review conversations can be read.
  public var hasMoreThreads = false
  /// Why the changed-file list is incomplete.
  public var listingNotice: String?
  /// What find covers when the patch lacks some files.
  public var coverageNote: String?
  /// "New commits since you last viewed".
  public var showsResetNotice = false
  /// The Changes | Commits switch shows: the provider lists commits.
  public var offersCommits = false
  /// The switch is on Commits.
  public var showsCommitList = false
  /// The "Changes since" picker, in Changes with commits.
  public var changesSince: PullRequestChangesSinceState?
  /// The file list, layout and collapse controls show.
  public var showsFileControls = false
  /// Unresolved conversations can be stepped through.
  public var canNavigateThreads = false
  /// Review conversations are being read.
  public var isLoadingThreads = false
  /// Unified or side by side.
  public var layout = DiffLayoutMode.unified
  /// Every visible file is collapsed.
  public var allCollapsed = false
  /// The find bar; `nil` in the commit list.
  public var find: PullRequestFindState?
  /// The viewed progress, while marks are available.
  public var progress: PullRequestViewedProgress?
  /// The bar over an open commit.
  public var commitBar: PullRequestCommitBarState?
  /// The sidebar's files (after the filters).
  public var treeFiles: [PullRequestTreeFile] = []
  /// What the sidebar says instead of files.
  public var treeMessage: String?
  /// The sidebar is loading.
  public var treeLoading = false
  /// Viewed files, checked in the tree.
  public var viewedPaths: Set<String> = []
  /// The file at the top of the diff.
  public var activePath: String?
  /// The path filter.
  public var pathFilter = ""
  /// The filter field shows (there are files to filter).
  public var offersFilter = false
  /// The body.
  public var body = PullRequestChangesBody.message("", isLoading: true, action: nil)
  /// Comments on files the diff can't show.
  public var unavailable: [PullRequestUnavailableComments] = []
  /// Local comments could not be read.
  public var localCommentsFailed = false

  /// An empty tab.
  public init() {}
}

/// What the Changes tab's controls do. `nil` leaves a control out.
public struct PullRequestChangesActions {
  /// Reads more review conversations.
  public var loadMoreThreads: (@MainActor () -> Void)?
  /// Dismisses the viewed-marks notice.
  public var dismissResetNotice: (@MainActor () -> Void)?
  /// Shows commits (`true`) or changes.
  public var showCommits: (@MainActor (Bool) -> Void)?
  /// Picks the "Changes since" commit, or `nil` for the base.
  public var setSince: (@MainActor (String?) -> Void)?
  /// The "Changes since" picker opened; reads the commits.
  public var openSince: (@MainActor () -> Void)?
  /// Steps to the next (`true`) or previous unresolved conversation.
  public var navigateThread: (@MainActor (Bool) -> Void)?
  /// Switches unified and side by side.
  public var setLayout: (@MainActor (DiffLayoutMode) -> Void)?
  /// Collapses or expands every visible file.
  public var toggleAll: (@MainActor () -> Void)?
  /// Opens or closes the find bar.
  public var setFindOpen: (@MainActor (Bool) -> Void)?
  /// Changes the find query.
  public var setFindQuery: (@MainActor (String) -> Void)?
  /// Toggles match case.
  public var toggleMatchCase: (@MainActor () -> Void)?
  /// Toggles regular expressions.
  public var toggleRegex: (@MainActor () -> Void)?
  /// Steps to the next (`true`) or previous match.
  public var stepFind: (@MainActor (Bool) -> Void)?
  /// Clears the filters hiding matches.
  public var showHidden: (@MainActor () -> Void)?
  /// Hides or shows viewed files.
  public var setHideViewed: (@MainActor (Bool) -> Void)?
  /// Back from a commit to the list.
  public var backToCommits: (@MainActor () -> Void)?
  /// Opens a commit.
  public var openCommit: (@MainActor (String) -> Void)?
  /// Opens the same commit in a separate native tab.
  public var openCommitInTab: (@MainActor (String) -> Void)?
  /// Changes the commit search.
  public var setCommitQuery: (@MainActor (String) -> Void)?
  /// Jumps to a file from the tree.
  public var jumpToFile: (@MainActor (String) -> Void)?
  /// Changes the path filter.
  public var setPathFilter: (@MainActor (String) -> Void)?
  /// Reads the local comments again.
  public var retryLocalComments: (@MainActor () -> Void)?
  /// The diff's own actions.
  public var diff = StackedDiffActions()

  /// No actions.
  public init() {}
}

// MARK: - PullRequestReviewState

/// A comment in an inline review conversation (the core's `ReviewComment`).
public typealias PullRequestReviewCommentRow = OmnigentCoreFFI.ReviewComment

nonisolated extension ReviewComment: @retroactive Identifiable {
  /// Display author, defaulting to `"unknown"`.
  public var displayAuthor: String { author ?? "unknown" }

  /// Parsed creation date.
  public var date: Date? {
    get { parseISO8601Date(createdAt) }
    set { createdAt = newValue?.formatted(.iso8601) }
  }

  /// Parsed provider page URL.
  public var pageURL: URL? {
    get { url.flatMap(URL.init(string:)) }
    set { url = newValue?.absoluteString }
  }

  /// The provider hides it.
  public var hidden: Bool {
    get { minimized }
    set { minimized = newValue }
  }

  /// Creates a review comment from UI values.
  public init(id: String, author: String, date: Date?, body: String, url: URL?, hidden: Bool) {
    self.init(
      publication: nil, id: id, author: author, body: body,
      createdAt: date?.formatted(.iso8601), url: url?.absoluteString, minimized: hidden)
  }
}

/// An inline review conversation, embedding the core's ``ReviewThread`` plus UI-only fields.
nonisolated public struct PullRequestReviewThreadState: Hashable, Sendable, Identifiable {
  /// Core review thread payload.
  public var thread: ReviewThread
  /// The viewer can reply.
  public var canReply: Bool
  /// The reply being written.
  public var reply: String
  /// Whether the thread displays its original diff hunk (unplaced threads).
  public var showsOriginalContext = false
  /// The lines a suggestion in the conversation replaces; `nil` when they can't be read.
  public var suggestionSource: PullRequestSuggestionSource?
  private var lineLabelOverride: String?

  /// Stable id.
  public var id: String { thread.id }

  /// "New line 12", "Old lines 2–4" or "File conversation".
  public var lineLabel: String {
    if let lineLabelOverride { return lineLabelOverride }
    let line = thread.outdated ? thread.originalLine : thread.line
    let start = thread.outdated ? thread.originalStartLine : thread.startLine
    return Self.lineLabel(old: thread.side == .left, start: start, end: thread.onFile ? nil : line)
  }

  /// Its lines changed since it was written.
  public var outdated: Bool {
    get { thread.outdated }
    set { thread.outdated = newValue }
  }

  /// Resolved on the provider; it starts folded.
  public var resolved: Bool {
    get { thread.resolved }
    set { thread.resolved = newValue }
  }

  /// The comments, oldest first.
  public var comments: [ReviewComment] {
    get { thread.comments.comments }
    set { thread.comments.comments = newValue }
  }

  /// Older comments remain to be read.
  public var hasOlderComments: Bool {
    get { thread.comments.hasMore }
    set { thread.comments.hasMore = newValue }
  }

  /// Why some comments could not be read.
  public var warning: String? {
    get { thread.comments.warning }
    set { thread.comments.warning = newValue }
  }

  /// The patch lines it was written on, for a conversation no line holds.
  public var originalContext: String? {
    get { showsOriginalContext && !thread.diffHunk.isEmpty ? thread.diffHunk : nil }
    set {
      thread.diffHunk = newValue ?? ""
      showsOriginalContext = !(newValue ?? "").isEmpty
    }
  }

  /// Creates a conversation directly from the core's ``ReviewThread``.
  public init(
    thread: ReviewThread, canReply: Bool = false, reply: String = "",
    showsOriginalContext: Bool = false, suggestionSource: PullRequestSuggestionSource? = nil
  ) {
    self.thread = thread
    self.canReply = canReply
    self.reply = reply
    self.showsOriginalContext = showsOriginalContext
    self.suggestionSource = suggestionSource
  }

  /// Creates a conversation from UI values.
  public init(id: String, lineLabel: String, comments: [PullRequestReviewCommentRow]) {
    let page = ReviewCommentPage(comments: comments, hasMore: false, nextCursor: nil, warning: nil)
    self.thread = ReviewThread(
      id: id, path: "", side: nil, line: nil, startLine: nil, startSide: nil, originalLine: nil,
      originalStartLine: nil, onFile: true, resolved: false, outdated: false,
      canChangeResolution: false, canReply: false, diffHunk: "", comments: page)
    self.canReply = false
    self.reply = ""
    self.lineLabelOverride = lineLabel
  }
}

/// A new conversation being written on lines of the diff.
nonisolated public struct PullRequestNewThreadState: Hashable, Sendable {
  /// "New line 12" or "Old lines 2–4".
  public var lineLabel: String
  /// The comment.
  public var body: String
  /// Why it can't be posted yet.
  public var problem: String?
  /// Whether it goes to the agent rather than the provider.
  public var toAgent = false
  /// The provider takes new threads.
  public var offersProvider = true
  /// The server keeps local comments for the agent.
  public var offersAgent = false
  /// The PR moved since the lines were chosen.
  public var isStale = false

  /// Creates the state.
  public init(lineLabel: String, body: String, problem: String?) {
    self.lineLabel = lineLabel
    self.body = body
    self.problem = problem
  }
}

/// What review conversations can do. `nil` hides the control.
public struct PullRequestReviewActions {
  /// Host controls for changing one thread’s resolved state.
  public var resolution: (@MainActor (String) -> NativeView?)?
  /// Host controls for a published inline comment.
  public var commentTools: (@MainActor (String, String) -> NativeView?)?
  /// Keeps a reply's text, by thread.
  public var setReply: (@MainActor (_ threadID: String, _ text: String) -> Void)?
  /// Posts a thread's reply.
  public var reply: (@MainActor (_ threadID: String) -> Void)?
  /// Adds the entered reply or selected lines as a private draft.
  public var stage: (@MainActor (_ thread: String?) -> Void)?
  /// A host with pending-review support requires a confirmed empty review before posting publicly.
  public var canPublishImmediately = true
  /// What the private draft action will do.
  public var stageTitle = "Add to review"
  /// Reads a thread's older comments.
  public var loadOlder: (@MainActor (_ threadID: String) -> Void)?
  /// Keeps the new conversation's text.
  public var setNewBody: (@MainActor (String) -> Void)?
  /// Posts the new conversation.
  public var postNew: (@MainActor () -> Void)?
  /// Drops the new conversation.
  public var cancelNew: (@MainActor () -> Void)?
  /// Sends the new comment to the agent (`true`) or the provider.
  public var setNewToAgent: (@MainActor (Bool) -> Void)?
  /// A change is in flight.
  public var isBusy = false
  /// The provider account replies post as; `nil` when the host doesn't name it.
  public var account: String?
  /// The provider's name, for the unnamed account.
  public var providerName = "GitHub"

  /// No actions.
  public init() {}
}

nonisolated extension PullRequestReviewThreadState {
  /// Where a conversation sits: "New line 12", "Old lines 2–4", or "File conversation" without
  /// a line (the web's label).
  public static func lineLabel(old: Bool, start: UInt64?, end: UInt64?) -> String {
    guard let end else { return "File conversation" }
    let side = old ? "Old" : "New"
    if let start, start < end { return "\(side) lines \(start)\u{2013}\(end)" }
    return "\(side) line \(end)"
  }
}
