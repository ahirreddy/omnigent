public import Foundation
public import OmnigentCoreFFI
public import OmnigentPlatform
public import OmnigentWorkspaceUI

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif
/// What the Pull Requests tab shows for the open pull request.
nonisolated public enum PullRequestDetailContent: Hashable, Sendable {
  case loading
  case hostRecovery(title: String, message: String?, retry: Bool)
  case failed(String)
  case unavailable(
    title: String, message: String, systemImage: String, selectedAccount: String? = nil)
  case stored(PullRequestStoredViewState)
  case ready(PullRequestDetailViewState)
  var link: (url: String, providerName: String)? {
    if case .ready(let state) = self { return (state.url, state.providerName) }
    if case .stored(let state) = self { return (state.url, state.providerName) }
    return nil
  }
}
nonisolated extension CheckBucket: @retroactive CaseIterable {
  /// All check buckets in display order.
  public static let allCases: [Self] = [.passing, .pending, .failing, .cancelled, .skipped]
  static var passed: Self { .passing }
  static var failed: Self { .failing }
  var rawValue: String { pick("passed", "pending", "failed", "cancelled", "skipped") }
}
nonisolated extension PullRequestCondition {
  private static let statusPairs: [(Self, PullRequestSummary.Status)] = [
    (.conflict, .conflicts), (.checksFailing, .failing), (.ready, .ready),
    (.checksRunning, .running), (.open, .open), (.draft, .draft), (.unknown, .unknown),
    (.merged, .merged), (.closed, .closed),
  ]
  /// Corresponding status chip case.
  public var summaryStatus: PullRequestSummary.Status {
    Self.statusPairs.first { $0.0 == self }?.1 ?? .unknown
  }
  init(_ status: PullRequestSummary.Status) {
    self = Self.statusPairs.first { $0.1 == status }?.0 ?? .unknown
  }
}
nonisolated struct PullRequestCheckGroup: Hashable, Sendable, Identifiable {
  typealias Bucket = OmnigentCoreFFI.CheckBucket
  struct Run: Hashable, Sendable {
    var name: String
    var url: URL?
  }
  var bucket: Bucket
  var count: Int
  var runs: [Run]
  var id: Bucket { bucket }
}
/// A reviewer, label, or merge-method picker chip.
nonisolated public struct PullRequestChip: Hashable, Sendable, Identifiable {
  /// Stable chip identifier.
  public var id: String
  public var title: String
  public var detail: String?
  public var systemImage: String?
  var color: UInt32?
  /// Creates a chip.
  public init(
    id: String, title: String, detail: String? = nil, systemImage: String? = nil,
    color: UInt32? = nil
  ) {
    (self.id, self.title, self.detail, self.systemImage) = (id, title, detail, systemImage)
    self.color = color
  }
}
/// Choices loaded on demand (labels, reviewer candidates, merge methods).
nonisolated public enum PullRequestChoices: Hashable, Sendable {
  case idle, loading
  case failed(String)
  case loaded([PullRequestChip])
}
/// State shown in the PR merge area.
nonisolated public enum PullRequestMergeState: Hashable, Sendable {
  case autoMerge
  case checking(String)
  case blocked(String)
  case ready(String?)
}
typealias PullRequestCommentRow = OmnigentCoreFFI.PullRequestComment
nonisolated extension PullRequestComment: @retroactive Identifiable, ProviderLinkDated {
  /// Stable id from provider URL, publication number, or content fallback.
  public var id: String {
    url ?? publication.map { "\($0.number)" } ?? "\(author ?? ""):\(createdAt ?? ""):\(body)"
  }
  var displayAuthor: String { author ?? "Unknown" }
}
/// Open PR header, Summary, and Comments state backed by ``PullRequestDetail``.
@dynamicMemberLookup
nonisolated public struct PullRequestDetailViewState: Hashable, Sendable, CoreRecordWrapping {
  var detail: PullRequestDetail
  var capabilities: PullRequestCapabilities
  var numberPrefix: String
  var context: String
  var providerName: String
  /// Merge area state; `nil` hides it.
  public var merge: PullRequestMergeState?
  /// Changed file count once known.
  public var fileCount: Int?
  var account: String?
  /// Accounts a merge can run as.
  public var mergeAccounts: [PullRequestAccount] = []
  /// Core key path for dynamic member lookup.
  public static var coreKeyPath: WritableKeyPath<Self, PullRequestDetail> { \.detail }
  var numberLabel: String { "\(numberPrefix)\(detail.number)" }
  var status: PullRequestSummary.Status { detail.condition.summaryStatus }
  var checks: [PullRequestCheckGroup] {
    get {
      let summary = detail.checks
      return [
        (.failing, summary.failing), (.pending, summary.pending), (.passing, summary.passing),
        (.cancelled, summary.cancelled), (.skipped, summary.skipped),
      ].compactMap { bucket, total in
        guard total > 0 else { return nil }
        return PullRequestCheckGroup(
          bucket: bucket, count: Int(clamping: total),
          runs: summary.runs.filter { $0.bucket == bucket }.map {
            .init(name: $0.name, url: $0.url.flatMap(URL.init(string:)))
          })
      }
    }
    set {
      var counts: [CheckBucket: UInt64] = [:]
      let runs = newValue.flatMap { group in
        counts[group.bucket, default: 0] += UInt64(max(0, group.count))
        return group.runs.map {
          CheckRun(name: $0.name, bucket: group.bucket, url: $0.url?.absoluteString)
        }
      }
      detail.checks = PullRequestChecks(
        passing: counts[.passing, default: 0], failing: counts[.failing, default: 0],
        pending: counts[.pending, default: 0], cancelled: counts[.cancelled, default: 0],
        skipped: counts[.skipped, default: 0], total: counts.values.reduce(0, +),
        partial: detail.checks.partial, runs: runs)
    }
  }
  var checksNote: String? {
    !detail.checksSupported
      ? "Checks can\u{2019}t be read with the signed-in account."
      : detail.checks.partial
        ? "Some checks are unavailable. Counts include only the checks loaded." : nil
  }
  var showsReviewers: Bool { detail.reviewers != nil }
  var reviewers: [PullRequestChip] { detail.reviewers?.map(Self.reviewerChip) ?? [] }
  var showsLabels: Bool { detail.labels != nil }
  var labels: [PullRequestChip] { detail.labels?.map(Self.labelChip) ?? [] }
  var timeline: [PullRequestTimelineRow] {
    get { detail.timelineEvents }
    set { detail.timelineEvents = newValue }
  }
  /// Whether title and description can be edited.
  public var canEditDetails: Bool {
    get { capabilities.detailsEditing }
    set { capabilities.detailsEditing = newValue }
  }
  /// Whether attachments can be uploaded into the description.
  public var canAttach: Bool {
    get { capabilities.attachmentUploads }
    set { capabilities.attachmentUploads = newValue }
  }
  /// Whether labels can be changed.
  public var canEditLabels: Bool {
    get { capabilities.labelEditing }
    set { capabilities.labelEditing = newValue }
  }
  /// Whether reviews can be requested and withdrawn.
  public var canEditReviewers: Bool {
    get { capabilities.reviewerEditing }
    set { capabilities.reviewerEditing = newValue }
  }
  /// Whether comments can be posted.
  public var canComment: Bool {
    get { capabilities.commentPosting }
    set { capabilities.commentPosting = newValue }
  }
  var requestedReviewers: Set<String> {
    Set(
      (detail.reviewers ?? []).compactMap {
        $0.state == .pending ? Self.reviewerID(login: $0.login, kind: $0.kind) : nil
      })
  }
  /// Creates detail state from core ``PullRequestDetail`` and ``PullRequestInfo``.
  public init(detail: PullRequestDetail, info: PullRequestInfo, canEdit: Bool) {
    let branch = [info.branch ?? detail.headRef, detail.baseRef.map { "\u{2192} \($0)" }]
      .joinedNonNil(" ")
    var perms = info.capabilities
    if !canEdit {
      (perms.detailsEditing, perms.attachmentUploads, perms.labelEditing) = (false, false, false)
      (perms.reviewerEditing, perms.commentPosting) = (false, false)
    }
    self.init(
      detail: detail, capabilities: perms, numberPrefix: info.numberPrefix,
      context: [info.repository, branch.nilIfEmpty].joinedNonNil(),
      providerName: info.providerName ?? "GitHub")
    if canEdit, perms.merging, detail.status == .open || detail.status == .draft,
      detail.reportsMergeState
    {
      merge = Self.mergeState(detail)
    }
    account = info.selectedAccount
    if canEdit, perms.accountSwitching, perms.mergeAsAccount, info.accounts.count > 1 {
      mergeAccounts = info.accounts
    }
  }
  init(
    detail: PullRequestDetail, capabilities: PullRequestCapabilities, numberPrefix: String,
    context: String, providerName: String
  ) {
    (self.detail, self.capabilities, self.numberPrefix) = (detail, capabilities, numberPrefix)
    (self.context, self.providerName) = (context, providerName)
  }
  private static let reviewerInfo: [ReviewState: (String, String)] = [
    .pending: ("Pending", "clock"), .approved: ("Approved", "checkmark.circle"),
    .commented: ("Commented", "text.bubble"), .dismissed: ("Dismissed", "minus.circle"),
    .changesRequested: ("Changes requested", "exclamationmark.bubble"),
  ]
  static func reviewerChip(_ reviewer: PullRequestReviewer) -> PullRequestChip {
    let (detail, symbol) = reviewerInfo[reviewer.state] ?? ("Dismissed", "minus.circle")
    return PullRequestChip(
      id: reviewerID(login: reviewer.login, kind: reviewer.kind), title: reviewer.login,
      detail: detail, systemImage: reviewer.kind == .team ? "person.2" : symbol)
  }
  /// Stable reviewer chip identifier combining kind and lowercased login.
  public static func reviewerID(login: String, kind: ReviewerKind) -> String {
    "\(kind == .team ? "team" : "user"):\(login.lowercased())"
  }
  /// Maps a core label to its display chip.
  public static func labelChip(_ label: PullRequestLabel) -> PullRequestChip {
    PullRequestChip(
      id: label.name, title: label.name, detail: label.description,
      color: label.color.flatMap { UInt32($0, radix: 16) })
  }
  private static let mergeCaveats = [
    "UNSTABLE": "Checks that aren\u{2019}t required are failing or still running.",
    "HAS_HOOKS": "The repository\u{2019}s pre-receive hooks run on merge and can still reject it.",
  ]
  private static let mergeBlocked = [
    "BLOCKED": "Required checks or reviews haven\u{2019}t passed.",
    "BEHIND": "Update the branch first.",
    "DIRTY": "Resolve conflicts first.", "DRAFT": "Mark the pull request ready for review first.",
  ]
  static func mergeState(_ pullRequest: PullRequestDetail) -> PullRequestMergeState {
    if pullRequest.autoMergeMethod != nil { return .autoMerge }
    let status = pullRequest.mergeStateStatus?.uppercased()
    let caveat = status.flatMap { mergeCaveats[$0] }
    let mergeable = status == "CLEAN" || caveat != nil
    if mergeable, pullRequest.headSha != nil { return .ready(caveat) }
    if status == nil || status == "UNKNOWN" || mergeable {
      return .checking("Checking whether it can merge\u{2026}")
    }
    return .blocked(
      status.flatMap { mergeBlocked[$0] } ?? "GitHub reports that it can\u{2019}t merge yet.")
  }
  var feed: [PullRequestFeedEntry] {
    let entries =
      detail.comments.map(PullRequestFeedEntry.comment) + timeline.map(PullRequestFeedEntry.event)
    guard !timeline.isEmpty else { return entries }
    let dates = entries.map { $0.date ?? .distantFuture }
    return entries.indices.sorted { dates[$0] == dates[$1] ? $0 < $1 : dates[$0] < dates[$1] }.map {
      entries[$0]
    }
  }
}
/// Outcome of a PR description attachment upload.
nonisolated public enum PullRequestAttachmentOutcome: Hashable, Sendable {
  case attached(markdown: String)
  case failed(String)
}
/// Actions for the Pull Requests tab; `nil` hides the corresponding control.
public struct PullRequestPanelActions {
  /// Show a linked PR in detail.
  public var select: (@MainActor (String) -> Void)?
  /// Return to the PR list.
  public var showList: (@MainActor () -> Void)?
  /// Link a PR by address; callback reports success.
  public var link: (@MainActor (String, @escaping @MainActor (Bool) -> Void) -> Void)?
  /// Unlink a PR.
  public var unlink: (@MainActor (String) -> Void)?
  /// Re-read the list and open PR.
  public var refresh: (@MainActor () -> Void)?
  /// Keep PRs fresh while visible; argument indicates resume after hiding.
  public var watch: (@MainActor (Bool) async -> Void)?
  /// Load repository labels.
  public var loadLabels: (@MainActor () -> Void)?
  /// Add or remove a label by name.
  public var setLabel: (@MainActor (String, Bool) -> Void)?
  /// Load reviewer candidates.
  public var loadReviewers: (@MainActor () -> Void)?
  /// Request or withdraw a review by chip id.
  public var setReviewer: (@MainActor (String, Bool) -> Void)?
  /// Load merge methods.
  public var loadMergeMethods: (@MainActor () -> Void)?
  /// Merge with the chosen method chip id.
  public var merge: (@MainActor (String) -> Void)?
  /// Turn off auto-merge.
  public var disableAutoMerge: (@MainActor () -> Void)?
  /// Post a comment; callback reports success.
  public var comment: (@MainActor (String, @escaping @MainActor (Bool) -> Void) -> Void)?
  /// Validation problem for a draft comment, or `nil`.
  public var commentProblem: (@MainActor (String) -> String?)?
  /// Replace title and/or description; callback reports success.
  public var editDetails:
    (@MainActor (String?, String?, @escaping @MainActor (Bool) -> Void) -> Void)?
  /// Upload an image or video attachment for the description.
  public var attach:
    (@MainActor (URL, @escaping @MainActor (PullRequestAttachmentOutcome) -> Void) -> Void)?
  /// Clear the last failure.
  public var dismissError: (@MainActor () -> Void)?
  /// Acknowledge switching detail to the Changes tab.
  public var changesOpened: (@MainActor () -> Void)?
  /// Save the provider account used to read and write the PR.
  public var setAccount: (@MainActor (String) -> Void)?
  /// Merge with the method chip id as the chosen account.
  public var mergeAs: (@MainActor (String, String) -> Void)?
  /// Creates empty actions.
  public init() {}
}
nonisolated enum PullRequestCheckRow: Hashable, Sendable {
  case group(PullRequestCheckGroup.Bucket)
  case run(PullRequestCheckGroup.Bucket, PullRequestCheckGroup.Run, occurrence: Int)
  var bucket: PullRequestCheckGroup.Bucket {
    switch self {
    case .group(let bucket), .run(let bucket, _, _): bucket
    }
  }
  var job: PullRequestCheckGroup.Run? { if case .run(_, let run, _) = self { run } else { nil } }
  static func visible(in groups: [PullRequestCheckGroup], expanded: Set<CheckBucket>) -> [Self] {
    groups.flatMap { [.group($0.bucket)] + (expanded.contains($0.bucket) ? jobs(in: $0) : []) }
  }
  static func jobs(in group: PullRequestCheckGroup) -> [Self] {
    var seen: [PullRequestCheckGroup.Run: Int] = [:]
    return group.runs.map { run in
      defer { seen[run, default: 0] += 1 }
      return .run(group.bucket, run, occurrence: seen[run, default: 0])
    }
  }
  func restored(in groups: [PullRequestCheckGroup], expanded: Set<CheckBucket>) -> Self? {
    let original = groups.first { $0.bucket == bucket }
    let fallback = original.map { Self.group($0.bucket) }
    guard case .run(_, let run, let occurrence) = self else { return fallback }
    let hasRun: (PullRequestCheckGroup) -> Bool = {
      $0.runs.lazy.filter { $0 == run }.dropFirst(occurrence).first != nil
    }
    guard let match = original.flatMap({ hasRun($0) ? $0 : nil }) ?? groups.first(where: hasRun)
    else { return fallback }
    return expanded.contains(match.bucket)
      ? .run(match.bucket, run, occurrence: occurrence) : .group(match.bucket)
  }
}
/// A signed-in provider account on the host.
public typealias PullRequestAccountChoice = OmnigentCoreFFI.PullRequestAccount
nonisolated extension PullRequestAccount: @retroactive Identifiable {
  /// Stable account id.
  public var id: String { login }
  var title: String { active ? "\(login) (active)" : login }
}
/// Offline notice for a listed PR whose host is down or sandbox asleep.
nonisolated public struct PullRequestOfflineNote: Hashable, Sendable {
  var title: String
  var hint: String
  /// Creates an offline note.
  public init(title: String, hint: String) { (self.title, self.hint) = (title, hint) }
}
/// Live extras shown on a listed PR row.
nonisolated public struct PullRequestRowExtras: Hashable, Sendable {
  /// Failing check count.
  public var failing = 0
  /// Pending check count.
  public var pending = 0
  /// Whether checks cannot be read with the signed-in account.
  public var checksUnavailable = false
  /// Offline notice when the host cannot read the PR.
  public var offline: PullRequestOfflineNote?
  /// Formatted added/removed line counts.
  public var diffSize: String?
  /// Number of changed files.
  public var changedFiles: UInt64?
  /// Last provider update timestamp.
  public var updatedAt: Date?
  /// Creates empty row extras.
  public init() {}
  /// Whether there is nothing to show.
  public var isEmpty: Bool {
    failing == 0 && pending == 0 && !checksUnavailable && offline == nil && diffSize == nil
      && updatedAt == nil && changedFiles == nil
  }
}
/// Provider-specific copy for the Pull Requests tab.
nonisolated public struct PullRequestProviderWording: Hashable, Sendable {
  var name: String
  var requestName: String
  var linkPlaceholder: String
  /// Creates GitHub default wording.
  public init() { self.init(name: "GitHub", requestName: "pull request") }
  /// Creates wording for a provider.
  public init(name: String, requestName: String) {
    (self.name, self.requestName) = (name, requestName)
    linkPlaceholder =
      name == "GitHub"
      ? "https://github.com/owner/repo/pull/123" : "\(requestName.sentenceCased) URL"
  }
}
/// Server-stored PR summary shown while the host is offline.
nonisolated public struct PullRequestStoredViewState: Hashable, Sendable {
  var url: String
  var title: String
  var numberLabel: String
  var repository: String
  var status: PullRequestSummary.Status
  var providerName: String
  var hint: String
  /// Creates stored PR view state.
  public init(
    url: String, title: String, numberLabel: String, repository: String,
    status: PullRequestSummary.Status, providerName: String, hint: String
  ) {
    (self.providerName, self.numberLabel, self.repository) = (providerName, numberLabel, repository)
    (self.url, self.title, self.status, self.hint) = (url, title, status, hint)
  }
}
typealias PullRequestTimelineRow = OmnigentCoreFFI.PullRequestTimelineEvent
nonisolated extension TimelineEventKind {
  static func forcePush(previousSHA: String?) -> Self { .forcePush(previousSha: previousSHA) }
}
nonisolated extension PullRequestTimelineEvent: @retroactive Identifiable, ProviderLinkDated {
  typealias Kind = TimelineEventKind
  var displayAuthor: String { author ?? "unknown" }
}
nonisolated enum PullRequestFeedEntry: Hashable, Sendable, Identifiable {
  case comment(PullRequestCommentRow)
  case event(PullRequestTimelineRow)
  var id: String {
    switch self {
    case .comment(let comment): "comment-\(comment.id)"
    case .event(let event): "event-\(event.id)"
    }
  }
  var date: Date? {
    switch self {
    case .comment(let comment): comment.date
    case .event(let event): event.date
    }
  }
}
nonisolated indirect enum PullRequestFileTree: Hashable, Sendable {
  case file(name: String, file: PullRequestTreeFile)
  case folder(name: String, path: String, children: [Self])
  var id: String {
    switch self {
    case .file(_, let file): "f:\(file.path)"
    case .folder(_, let path, _): "d:\(path)"
    }
  }
  static func build(_ files: [PullRequestTreeFile]) -> [Self] {
    typealias Entry = (parts: [Substring], file: PullRequestTreeFile)
    func tree(_ items: [Entry], prefix: String) -> [Self] {
      var (order, grouped, leaves): ([Substring], [Substring: [Entry]], [Self]) = ([], [:], [])
      for item in items {
        if item.parts.count == 1 {
          leaves.append(.file(name: String(item.parts[0]), file: item.file))
        } else if let head = item.parts.first {
          if grouped[head] == nil { order.append(head) }
          grouped[head, default: []].append((Array(item.parts.dropFirst()), item.file))
        }
      }
      return order.map { head -> Self in
        let (name, path) = (String(head), prefix.isEmpty ? String(head) : "\(prefix)/\(head)")
        let kids = tree(grouped[head] ?? [], prefix: path)
        if kids.count == 1, case .folder(let sub, let subPath, let grand) = kids[0] {
          return .folder(name: "\(name)/\(sub)", path: subPath, children: grand)
        }
        return .folder(name: name, path: path, children: kids)
      } + leaves
    }
    return tree(
      files.map { ($0.path.split(separator: "/", omittingEmptySubsequences: false), $0) },
      prefix: "")
  }
}
typealias PullRequestCommitRow = OmnigentCoreFFI.PullRequestCommit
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
  static func filter(_ commits: [Self], query: String) -> [Self] {
    guard let needle = query.trimmedNonEmpty?.lowercased() else { return commits }
    return commits.filter { commit in
      [commit.sha, commit.title, commit.author ?? ""].contains { $0.lowercased().contains(needle) }
    }
  }
}
/// Commit list state.
nonisolated public struct PullRequestCommitsState: Hashable, Sendable {
  /// Commits, oldest first.
  public var commits: [PullRequestCommit] = []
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
  var sha: String
  var title: String?
  var previous: String?
  var next: String?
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
  var viewed: Int
  var total: Int
  var partial: Bool
  var hideViewed: Bool
  /// Creates viewed progress state.
  public init(viewed: Int, total: Int, partial: Bool, hideViewed: Bool) {
    (self.viewed, self.total, self.partial, self.hideViewed) = (viewed, total, partial, hideViewed)
  }
  var label: String { "\(viewed) / \(total) files viewed\(partial ? " (partial)" : "")" }
}
/// State for the "Changes since" commit picker.
nonisolated public struct PullRequestChangesSinceState: Hashable, Sendable {
  /// Commits newest first, excluding head.
  public var commits: [PullRequestCommit] = []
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
  var path: String
  var kind: ChangedFileKind
  var added: UInt64?
  var removed: UInt64?
  /// Creates a tree file entry.
  public init(path: String, kind: ChangedFileKind, added: UInt64?, removed: UInt64?) {
    (self.path, self.kind, self.added, self.removed) = (path, kind, added, removed)
  }
}
/// Comments attached to files without a displayable diff.
public struct PullRequestUnavailableComments: Identifiable {
  var path: String
  var actions: NativeView?
  var comments: NativeView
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
typealias PullRequestReviewCommentRow = OmnigentCoreFFI.ReviewComment
nonisolated extension ReviewComment: @retroactive Identifiable, ProviderLinkDated {
  var displayAuthor: String { author ?? "unknown" }
  var hidden: Bool { minimized }
}
/// Inline review conversation wrapping ``ReviewThread`` with UI-only reply state.
@dynamicMemberLookup
nonisolated public struct PullRequestReviewThreadState: Hashable, Sendable,
  Identifiable, CoreRecordWrapping
{
  var thread: ReviewThread
  var canReply: Bool
  var reply: String
  /// Whether to show the original diff hunk for unplaced threads.
  public var showsOriginalContext = false
  /// Lines replaced by a review suggestion, if available.
  public var suggestionSource: PullRequestSuggestionSource?
  var lineLabelOverride: String?
  /// Core key path for dynamic member lookup.
  public static var coreKeyPath: WritableKeyPath<Self, ReviewThread> { \.thread }
  /// Stable thread identifier.
  public var id: String { thread.id }
  var lineLabel: String {
    if let lineLabelOverride { return lineLabelOverride }
    let (line, start) =
      thread.outdated
      ? (thread.originalLine, thread.originalStartLine) : (thread.line, thread.startLine)
    return Self.lineLabel(old: thread.side == .left, start: start, end: thread.onFile ? nil : line)
  }
  var comments: [ReviewComment] { thread.comments.comments }
  var hasOlderComments: Bool { thread.comments.hasMore }
  var warning: String? { thread.comments.warning }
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
  var lineLabel: String
  var body: String
  var problem: String?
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
  public var setReply: (@MainActor (String, String) -> Void)?
  /// Post a thread's reply.
  public var reply: (@MainActor (String) -> Void)?
  /// Stage a reply or new thread as a pending review draft.
  public var stage: (@MainActor (String?) -> Void)?
  /// Whether comments can publish immediately without confirming a pending review.
  public var canPublishImmediately = true
  /// Button title for staging a private review draft.
  public var stageTitle = "Add to review"
  /// Load older comments for a thread.
  public var loadOlder: (@MainActor (String) -> Void)?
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
