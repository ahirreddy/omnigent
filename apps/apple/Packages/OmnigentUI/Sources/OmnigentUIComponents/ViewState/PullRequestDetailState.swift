public import Foundation
public import OmnigentCoreFFI

/// What the Pull Requests tab shows for the open pull request.
nonisolated public enum PullRequestDetailContent: Hashable, Sendable {
  case loading
  case hostRecovery(title: String, message: String?, retry: Bool)
  case failed(String)
  case unavailable(
    title: String, message: String, systemImage: String, selectedAccount: String? = nil)
  case stored(PullRequestStoredViewState)
  case ready(PullRequestDetailViewState)
  /// PR page URL and provider name; `nil` before the PR is known.
  public var link: (url: String, providerName: String)? {
    switch self {
    case .ready(let state): (state.url, state.providerName)
    case .stored(let state): (state.url, state.providerName)
    case .loading, .failed, .unavailable, .hostRecovery: nil
    }
  }
}
nonisolated extension CheckBucket: @retroactive CaseIterable {
  /// All check buckets in display order.
  public static let allCases: [CheckBucket] = [.passing, .pending, .failing, .cancelled, .skipped]
  /// Alias matching UI wording for `.passing`.
  public static var passed: Self { .passing }
  /// Alias matching UI wording for `.failing`.
  public static var failed: Self { .failing }
  /// Display word appended after the bucket's check count.
  public var rawValue: String {
    switch self {
    case .passing: "passed"
    case .pending: "pending"
    case .failing: "failed"
    case .cancelled: "cancelled"
    case .skipped: "skipped"
    }
  }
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
  /// Creates a condition from a summary status chip case.
  public init(_ status: PullRequestSummary.Status) {
    self = Self.statusPairs.first { $0.1 == status }?.0 ?? .unknown
  }
}
/// CI checks grouped in one bucket.
nonisolated public struct PullRequestCheckGroup: Hashable, Sendable, Identifiable {
  /// Check bucket type.
  public typealias Bucket = OmnigentCoreFFI.CheckBucket
  /// One check run.
  public struct Run: Hashable, Sendable {
    /// Job name.
    public var name: String
    /// Job web page.
    public var url: URL?
    /// Creates a check run.
    public init(name: String, url: URL?) { (self.name, self.url) = (name, url) }
  }
  /// Check bucket.
  public var bucket: Bucket
  /// Total check count in this bucket.
  public var count: Int
  /// Listed check runs.
  public var runs: [Run]
  /// Stable identifier.
  public var id: Bucket { bucket }
  /// Creates a check group.
  public init(bucket: Bucket, count: Int, runs: [Run]) {
    (self.bucket, self.count, self.runs) = (bucket, count, runs)
  }
}
/// A reviewer, label, or merge-method picker chip.
nonisolated public struct PullRequestChip: Hashable, Sendable, Identifiable {
  /// Stable chip identifier.
  public var id: String
  /// Primary chip label.
  public var title: String
  /// Optional secondary line.
  public var detail: String?
  /// Optional SF Symbol name.
  public var systemImage: String?
  /// Optional RGB hex color (`0xRRGGBB`).
  public var color: UInt32?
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
  case idle
  case loading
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
/// A PR conversation comment.
public typealias PullRequestCommentRow = OmnigentCoreFFI.PullRequestComment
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
  /// Core pull request detail payload.
  public var detail: PullRequestDetail
  /// Core capabilities gated by edit permissions and host method support.
  public var capabilities: PullRequestCapabilities
  /// Number prefix (`#`, `!`).
  public var numberPrefix: String
  /// Context line (`owner/repo · branch → base`).
  public var context: String
  /// Provider display name.
  public var providerName: String
  /// Merge area state; `nil` hides it.
  public var merge: PullRequestMergeState?
  /// Changed file count once known.
  public var fileCount: Int?
  /// Provider account comments post as.
  public var account: String?
  /// Accounts a merge can run as.
  public var mergeAccounts: [PullRequestAccount] = []
  /// Core key path for dynamic member lookup.
  public static var coreKeyPath: WritableKeyPath<Self, PullRequestDetail> { \.detail }
  /// Formatted number label (e.g. `#7`).
  public var numberLabel: String { "\(numberPrefix)\(detail.number)" }
  /// Status chip case.
  public var status: PullRequestSummary.Status {
    get { detail.condition.summaryStatus }
    set { detail.condition = PullRequestCondition(newValue) }
  }
  /// Non-empty check groups in display order.
  public var checks: [PullRequestCheckGroup] {
    get {
      let counts: [(CheckBucket, UInt64)] = [
        (.failing, detail.checks.failing), (.pending, detail.checks.pending),
        (.passing, detail.checks.passing), (.cancelled, detail.checks.cancelled),
        (.skipped, detail.checks.skipped),
      ]
      return counts.compactMap { bucket, total in
        guard total > 0 else { return nil }
        let runs = detail.checks.runs.filter { $0.bucket == bucket }.map {
          PullRequestCheckGroup.Run(name: $0.name, url: $0.url.flatMap(URL.init(string:)))
        }
        return PullRequestCheckGroup(bucket: bucket, count: Int(clamping: total), runs: runs)
      }
    }
    set {
      var counts: [CheckBucket: UInt64] = [:]
      var runs: [CheckRun] = []
      for group in newValue {
        counts[group.bucket, default: 0] += UInt64(max(0, group.count))
        runs += group.runs.map {
          CheckRun(name: $0.name, bucket: group.bucket, url: $0.url?.absoluteString)
        }
      }
      let total = counts.values.reduce(0, +)
      detail.checks = PullRequestChecks(
        passing: counts[.passing, default: 0], failing: counts[.failing, default: 0],
        pending: counts[.pending, default: 0], cancelled: counts[.cancelled, default: 0],
        skipped: counts[.skipped, default: 0], total: total, partial: detail.checks.partial,
        runs: runs)
    }
  }
  var checksNote: String? {
    if !detail.checksSupported {
      return "Checks can\u{2019}t be read with the signed-in account."
    }
    return detail.checks.partial
      ? "Some checks are unavailable. Counts include only the checks loaded." : nil
  }
  var showsReviewers: Bool { detail.reviewers != nil }
  /// Reviewer chips.
  public var reviewers: [PullRequestChip] { detail.reviewers?.map(Self.reviewerChip) ?? [] }
  var showsLabels: Bool { detail.labels != nil }
  /// Label chips.
  public var labels: [PullRequestChip] { detail.labels?.map(Self.labelChip) ?? [] }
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
      (detail.reviewers ?? []).filter { $0.state == .pending }.map {
        Self.reviewerID(login: $0.login, kind: $0.kind)
      })
  }
  /// Creates detail state from core ``PullRequestDetail`` and ``PullRequestInfo``.
  public init(detail: PullRequestDetail, info: PullRequestInfo, canEdit: Bool) {
    let branch = [info.branch ?? detail.headRef, detail.baseRef.map { "\u{2192} \($0)" }]
      .compactMap(\.self).joined(separator: " ")
    let context = [info.repository, branch.isEmpty ? nil : branch]
      .compactMap(\.self).joined(separator: " \u{00B7} ")
    var caps = info.capabilities
    caps.detailsEditing = canEdit && caps.detailsEditing
    caps.attachmentUploads = canEdit && caps.attachmentUploads
    caps.labelEditing = canEdit && caps.labelEditing
    caps.reviewerEditing = canEdit && caps.reviewerEditing
    caps.commentPosting = canEdit && caps.commentPosting
    self.init(
      detail: detail, capabilities: caps, numberPrefix: info.numberPrefix, context: context,
      providerName: info.providerName ?? "GitHub")
    if canEdit, caps.merging, detail.status == .open || detail.status == .draft,
      detail.reportsMergeState
    {
      merge = Self.mergeState(detail)
    }
    account = info.selectedAccount
    if canEdit, caps.accountSwitching, caps.mergeAsAccount, info.accounts.count > 1 {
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
  static func reviewerChip(_ reviewer: PullRequestReviewer) -> PullRequestChip {
    let (detail, symbol): (String, String) =
      switch reviewer.state {
      case .pending: ("Pending", "clock")
      case .approved: ("Approved", "checkmark.circle")
      case .commented: ("Commented", "text.bubble")
      case .changesRequested: ("Changes requested", "exclamationmark.bubble")
      case .dismissed: ("Dismissed", "minus.circle")
      }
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
  static func mergeState(_ pullRequest: PullRequestDetail) -> PullRequestMergeState {
    if pullRequest.autoMergeMethod != nil { return .autoMerge }
    let status = pullRequest.mergeStateStatus?.uppercased()
    let caveats = [
      "UNSTABLE": "Checks that aren\u{2019}t required are failing or still running.",
      "HAS_HOOKS":
        "The repository\u{2019}s pre-receive hooks run on merge and can still reject it.",
    ]
    let mergeable = status == "CLEAN" || status.map { caveats[$0] != nil } == true
    if mergeable, pullRequest.headSha != nil { return .ready(status.flatMap { caveats[$0] }) }
    if status == nil || status == "UNKNOWN" || mergeable {
      return .checking("Checking whether it can merge\u{2026}")
    }
    let blocked = [
      "BLOCKED": "Required checks or reviews haven\u{2019}t passed.",
      "BEHIND": "Update the branch first.", "DIRTY": "Resolve conflicts first.",
      "DRAFT": "Mark the pull request ready for review first.",
    ]
    return .blocked(
      status.flatMap { blocked[$0] } ?? "GitHub reports that it can\u{2019}t merge yet.")
  }
}
extension PullRequestDetailViewState {
  var feed: [PullRequestFeedEntry] {
    let entries =
      detail.comments.map(PullRequestFeedEntry.comment) + timeline.map(PullRequestFeedEntry.event)
    guard !timeline.isEmpty else { return entries }
    let dates = entries.map { $0.date ?? .distantFuture }
    return entries.indices.sorted {
      dates[$0] == dates[$1] ? $0 < $1 : dates[$0] < dates[$1]
    }.map { entries[$0] }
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
  public var watch: (@MainActor (_ resumed: Bool) async -> Void)?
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
    (
      @MainActor (_ title: String?, _ body: String?, _ done: @escaping @MainActor (Bool) -> Void)
        -> Void
    )?
  /// Upload an image or video attachment for the description.
  public var attach:
    (
      @MainActor (_ file: URL, _ done: @escaping @MainActor (PullRequestAttachmentOutcome) -> Void)
        -> Void
    )?
  /// Clear the last failure.
  public var dismissError: (@MainActor () -> Void)?
  /// Acknowledge switching detail to the Changes tab.
  public var changesOpened: (@MainActor () -> Void)?
  /// Save the provider account used to read and write the PR.
  public var setAccount: (@MainActor (String) -> Void)?
  /// Merge with the method chip id as the chosen account.
  public var mergeAs: (@MainActor (_ method: String, _ account: String) -> Void)?
  /// Creates empty actions.
  public init() {}
}

// MARK: - PullRequestCheckRow
nonisolated enum PullRequestCheckRow: Hashable, Sendable {
  case group(PullRequestCheckGroup.Bucket)
  case run(PullRequestCheckGroup.Bucket, PullRequestCheckGroup.Run, occurrence: Int)
  var bucket: PullRequestCheckGroup.Bucket {
    switch self {
    case .group(let bucket), .run(let bucket, _, _): bucket
    }
  }
  var job: PullRequestCheckGroup.Run? {
    if case .run(_, let run, _) = self { return run }
    return nil
  }
  static func visible(
    in groups: [PullRequestCheckGroup], expanded: Set<PullRequestCheckGroup.Bucket>
  ) -> [Self] {
    groups.flatMap { group in
      [.group(group.bucket)] + (expanded.contains(group.bucket) ? jobs(in: group) : [])
    }
  }
  static func jobs(in group: PullRequestCheckGroup) -> [Self] {
    var occurrences: [PullRequestCheckGroup.Run: Int] = [:]
    return group.runs.map { run in
      let occurrence = occurrences[run, default: 0]
      occurrences[run] = occurrence + 1
      return .run(group.bucket, run, occurrence: occurrence)
    }
  }
  func restored(
    in groups: [PullRequestCheckGroup], expanded: Set<PullRequestCheckGroup.Bucket>
  ) -> Self? {
    let original = groups.first { $0.bucket == bucket }
    let fallback = original.map { Self.group($0.bucket) }
    guard case .run(_, let run, let occurrence) = self else { return fallback }
    let containsRun: (PullRequestCheckGroup) -> Bool = { group in
      group.runs.lazy.filter { $0 == run }.dropFirst(occurrence).first != nil
    }
    guard
      let match = original.flatMap({ containsRun($0) ? $0 : nil })
        ?? groups.first(where: containsRun)
    else { return fallback }
    return expanded.contains(match.bucket)
      ? .run(match.bucket, run, occurrence: occurrence) : .group(match.bucket)
  }
}

// MARK: - PullRequestRowState
/// A signed-in provider account on the host.
public typealias PullRequestAccountChoice = OmnigentCoreFFI.PullRequestAccount
nonisolated extension PullRequestAccount: @retroactive Identifiable {
  /// Stable account id.
  public var id: String { login }
  /// Display title, marking the active account.
  public var title: String { active ? "\(login) (active)" : login }
}
/// Offline notice for a listed PR whose host is down or sandbox asleep.
nonisolated public struct PullRequestOfflineNote: Hashable, Sendable {
  /// Short offline title.
  public var title: String
  /// Sync timestamp and recovery hint.
  public var hint: String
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
  /// Provider display name.
  public var name: String
  /// Request noun (e.g. "pull request", "merge request").
  public var requestName: String
  /// Placeholder URL for the link field.
  public var linkPlaceholder: String
  /// Creates GitHub default wording.
  public init() { self.init(name: "GitHub", requestName: "pull request") }
  /// Creates wording for a provider.
  public init(name: String, requestName: String) {
    (self.name, self.requestName) = (name, requestName)
    linkPlaceholder =
      name == "GitHub"
      ? "https://github.com/owner/repo/pull/123"
      : "\(requestName.prefix(1).uppercased())\(requestName.dropFirst()) URL"
  }
}

// MARK: - PullRequestStoredState
/// Server-stored PR summary shown while the host is offline.
nonisolated public struct PullRequestStoredViewState: Hashable, Sendable {
  /// PR page URL.
  public var url: String
  /// Stored title or repository/number fallback.
  public var title: String
  /// Formatted number label.
  public var numberLabel: String
  /// Repository (`owner/repo`).
  public var repository: String
  /// Stored PR status.
  public var status: PullRequestSummary.Status
  /// Provider display name.
  public var providerName: String
  /// Last-synced timestamp and reconnect hint.
  public var hint: String
  /// Creates stored PR view state.
  public init(
    url: String, title: String, numberLabel: String, repository: String,
    status: PullRequestSummary.Status, providerName: String, hint: String
  ) {
    (self.url, self.title, self.numberLabel) = (url, title, numberLabel)
    (self.repository, self.status, self.providerName) = (repository, status, providerName)
    self.hint = hint
  }
}
/// A commit or force push in the Comments tab's feed.
public typealias PullRequestTimelineRow = OmnigentCoreFFI.PullRequestTimelineEvent
nonisolated extension TimelineEventKind {
  static func forcePush(previousSHA: String?) -> Self { .forcePush(previousSha: previousSHA) }
}
nonisolated extension PullRequestTimelineEvent: @retroactive Identifiable, ProviderLinkDated {
  /// Event kind alias.
  public typealias Kind = TimelineEventKind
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

// MARK: - PullRequestFileTree
/// Folder tree of changed files with single-folder chains folded.
nonisolated public indirect enum PullRequestFileTree: Hashable, Sendable {
  case file(name: String, file: PullRequestTreeFile)
  case folder(name: String, path: String, children: [Self])
  /// Stable node identifier.
  public var id: String {
    switch self {
    case .file(_, let file): "f:\(file.path)"
    case .folder(_, let path, _): "d:\(path)"
    }
  }
  /// Builds a compacted, folders-first tree for `files`.
  public static func build(_ files: [PullRequestTreeFile]) -> [Self] {
    let root = Folder(name: "", path: "")
    for file in files {
      let parts = file.path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
      var folder = root
      for (offset, component) in parts.dropLast().enumerated() {
        folder = folder.child(named: component, atRoot: offset == 0)
      }
      if let name = parts.last { folder.children.append(.file(name: name, file: file)) }
    }
    return root.children.map { $0.compacted() }.foldersFirst()
  }
  private final class Folder {
    let name: String
    let path: String
    var children: [Node] = []
    private var folders: [String: Folder] = [:]
    init(name: String, path: String) { (self.name, self.path) = (name, path) }
    func child(named name: String, atRoot: Bool) -> Folder {
      if let existing = folders[name] { return existing }
      let child = Folder(name: name, path: atRoot ? name : "\(path)/\(name)")
      folders[name] = child
      children.append(.folder(child))
      return child
    }
  }
  private enum Node {
    case file(name: String, file: PullRequestTreeFile)
    case folder(Folder)
    func compacted() -> PullRequestFileTree {
      switch self {
      case .file(let name, let file): return .file(name: name, file: file)
      case .folder(let folder):
        let children = folder.children.map { $0.compacted() }
        if children.count == 1, case .folder(let name, let path, let grandchildren) = children[0] {
          return .folder(name: "\(folder.name)/\(name)", path: path, children: grandchildren)
        }
        return .folder(name: folder.name, path: folder.path, children: children.foldersFirst())
      }
    }
  }
}
extension [PullRequestFileTree] {
  nonisolated fileprivate func foldersFirst() -> Self {
    filter { if case .folder = $0 { true } else { false } }
      + filter { if case .file = $0 { true } else { false } }
  }
}
