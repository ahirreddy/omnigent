public import Foundation
public import OmnigentCoreFFI

/// What the Pull Requests tab shows for the PR the user opened.
nonisolated public enum PullRequestDetailContent: Hashable, Sendable {
  /// The first read is in flight.
  case loading
  /// A scoped host read is reconnecting, retryable, or waiting for the provider.
  case hostRecovery(title: String, message: String?, retry: Bool)
  /// The read failed, with the host's reason.
  case failed(String)
  /// There is nothing to show, and why.
  case unavailable(
    title: String, message: String, systemImage: String, selectedAccount: String? = nil)
  /// The host is offline: the PR as the server stored it.
  case stored(PullRequestStoredViewState)
  /// The PR.
  case ready(PullRequestDetailViewState)

  /// The PR page and the provider's name, for Open on GitHub; `nil` before the PR is known.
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

  /// Alias matching the UI wording for `.passing`.
  public static var passed: Self { .passing }

  /// Alias matching the UI wording for `.failing`.
  public static var failed: Self { .failing }

  /// Display word appended after the bucket's check count ("3 passed", "1 failed").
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
  /// The corresponding status chip case.
  public var summaryStatus: PullRequestSummary.Status {
    switch self {
    case .conflict: .conflicts
    case .checksFailing: .failing
    case .ready: .ready
    case .checksRunning: .running
    case .open: .open
    case .draft: .draft
    case .unknown: .unknown
    case .merged: .merged
    case .closed: .closed
    }
  }

  /// Creates a condition from a summary status chip case.
  public init(_ status: PullRequestSummary.Status) {
    switch status {
    case .conflicts: self = .conflict
    case .failing: self = .checksFailing
    case .ready: self = .ready
    case .running: self = .checksRunning
    case .open: self = .open
    case .draft: self = .draft
    case .unknown: self = .unknown
    case .merged: self = .merged
    case .closed: self = .closed
    }
  }
}

/// The CI checks in one bucket.
nonisolated public struct PullRequestCheckGroup: Hashable, Sendable, Identifiable {
  /// The bucket (the core's `CheckBucket`).
  public typealias Bucket = OmnigentCoreFFI.CheckBucket

  /// One check.
  public struct Run: Hashable, Sendable {
    /// The job name.
    public var name: String
    /// Its page.
    public var url: URL?

    /// Creates a check.
    public init(name: String, url: URL?) {
      self.name = name
      self.url = url
    }
  }

  /// The bucket.
  public var bucket: Bucket
  /// How many.
  public var count: Int
  /// The checks, by name.
  public var runs: [Run]
  /// Stable id.
  public var id: Bucket { bucket }

  /// Creates a group.
  public init(bucket: Bucket, count: Int, runs: [Run]) {
    self.bucket = bucket
    self.count = count
    self.runs = runs
  }
}

/// A reviewer or a label, and anything the panel can choose from (merge methods included).
nonisolated public struct PullRequestChip: Hashable, Sendable, Identifiable {
  /// Stable id: a login with its kind, a label name, or a merge method.
  public var id: String
  /// What it shows.
  public var title: String
  /// A second line, for example a review's state or a display name.
  public var detail: String?
  /// An SF Symbol.
  public var systemImage: String?
  /// A label's color, `0xRRGGBB`.
  public var color: UInt32?

  /// Creates a chip.
  public init(
    id: String, title: String, detail: String? = nil, systemImage: String? = nil,
    color: UInt32? = nil
  ) {
    self.id = id
    self.title = title
    self.detail = detail
    self.systemImage = systemImage
    self.color = color
  }
}

/// Choices read on demand (repository labels, review candidates, merge methods).
nonisolated public enum PullRequestChoices: Hashable, Sendable {
  /// Not read yet.
  case idle
  /// Reading.
  case loading
  /// The read failed.
  case failed(String)
  /// The choices.
  case loaded([PullRequestChip])
}

/// What the merge area shows.
nonisolated public enum PullRequestMergeState: Hashable, Sendable {
  /// Auto-merge is on.
  case autoMerge
  /// GitHub is still computing whether it can merge.
  case checking(String)
  /// It cannot merge yet, and why.
  case blocked(String)
  /// It can merge, with an optional caveat.
  case ready(String?)
}

/// A conversation comment (the core's `PullRequestComment`).
public typealias PullRequestCommentRow = OmnigentCoreFFI.PullRequestComment

nonisolated extension PullRequestComment: @retroactive Identifiable {
  /// Stable id: provider URL, publication number, or content fallback.
  public var id: String {
    url ?? publication.map { "\($0.number)" } ?? "\(author ?? ""):\(createdAt ?? ""):\(body)"
  }

  /// Display author, defaulting to `"Unknown"`.
  public var displayAuthor: String { author ?? "Unknown" }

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

  /// Creates a comment row from UI values.
  public init(id: String, author: String, date: Date?, body: String, url: URL?) {
    self.init(
      publication: nil, author: author, body: body,
      createdAt: date?.formatted(.iso8601), url: url?.absoluteString)
  }
}

/// The open PR's header, Summary and Comments, backed by the core's ``PullRequestDetail`` and
/// ``PullRequestCapabilities``.
nonisolated public struct PullRequestDetailViewState: Hashable, Sendable {
  /// Core pull request detail payload.
  public var detail: PullRequestDetail
  /// Core capabilities gated by edit permissions and host method support.
  public var capabilities: PullRequestCapabilities
  /// Number prefix ("#", "!").
  public var numberPrefix: String
  /// "owner/repo · branch → base".
  public var context: String
  /// The provider's name, for "Open on GitHub".
  public var providerName: String
  /// The merge area; `nil` hides it.
  public var merge: PullRequestMergeState?
  /// How many files changed, once the patch is read.
  public var fileCount: Int?
  /// The provider account comments post as; `nil` when the host doesn't say.
  public var account: String?
  /// The accounts a merge can run as; empty when the merge can't choose one.
  public var mergeAccounts: [PullRequestAccount] = []
  private var checksNoteOverride: String?
  private var reviewerOverrides: [PullRequestChip]?
  private var requestedReviewerOverrides: Set<String>?

  /// The PR page.
  public var url: String {
    get { detail.url }
    set { detail.url = newValue }
  }
  /// The title.
  public var title: String {
    get { detail.title }
    set { detail.title = newValue }
  }
  /// "#7", or "!7" on Azure DevOps.
  public var numberLabel: String { "\(numberPrefix)\(detail.number)" }
  /// Live condition from the core.
  public var condition: PullRequestCondition {
    get { detail.condition }
    set { detail.condition = newValue }
  }
  /// The status chip.
  public var status: PullRequestSummary.Status {
    get { detail.condition.summaryStatus }
    set { detail.condition = PullRequestCondition(newValue) }
  }
  /// Markdown description.
  public var body: String? {
    get { detail.body }
    set { detail.body = newValue }
  }
  /// Checks per bucket, empty buckets left out.
  public var checks: [PullRequestCheckGroup] {
    get {
      let buckets: [CheckBucket] = [.failing, .pending, .passing, .cancelled, .skipped]
      return buckets.compactMap { bucket in
        let total = Self.checkCount(detail.checks, bucket)
        guard total > 0 else { return nil }
        return PullRequestCheckGroup(
          bucket: bucket, count: Int(clamping: total),
          runs: detail.checks.runs.filter { $0.bucket == bucket }.map {
            PullRequestCheckGroup.Run(name: $0.name, url: $0.url.flatMap(URL.init(string:)))
          })
      }
    }
    set {
      var passing: UInt64 = 0
      var failing: UInt64 = 0
      var pending: UInt64 = 0
      var cancelled: UInt64 = 0
      var skipped: UInt64 = 0
      var runs: [CheckRun] = []
      for group in newValue {
        let count = UInt64(max(0, group.count))
        switch group.bucket {
        case .passing: passing += count
        case .failing: failing += count
        case .pending: pending += count
        case .cancelled: cancelled += count
        case .skipped: skipped += count
        }
        runs.append(
          contentsOf: group.runs.map {
            CheckRun(name: $0.name, bucket: group.bucket, url: $0.url?.absoluteString)
          })
      }
      detail.checks = PullRequestChecks(
        passing: passing, failing: failing, pending: pending, cancelled: cancelled,
        skipped: skipped, total: passing + failing + pending + cancelled + skipped,
        partial: detail.checks.partial, runs: runs)
    }
  }
  /// A note above the checks (some unreadable, or none readable).
  public var checksNote: String? {
    get {
      if let checksNoteOverride { return checksNoteOverride }
      if !detail.checksSupported { return "Checks can\u{2019}t be read with the signed-in account." }
      if detail.checks.partial {
        return "Some checks are unavailable. Counts include only the checks loaded."
      }
      return nil
    }
    set { checksNoteOverride = newValue }
  }
  /// The host reports reviewers, so the section shows.
  public var showsReviewers: Bool {
    get { detail.reviewers != nil || reviewerOverrides != nil }
    set {
      if newValue {
        if detail.reviewers == nil { detail.reviewers = [] }
      } else {
        detail.reviewers = nil
        reviewerOverrides = nil
      }
    }
  }
  /// Reviewers.
  public var reviewers: [PullRequestChip] {
    get { reviewerOverrides ?? detail.reviewers?.map(Self.reviewerChip) ?? [] }
    set { reviewerOverrides = newValue }
  }
  /// The host reports labels, so the section shows.
  public var showsLabels: Bool {
    get { detail.labels != nil }
    set {
      if newValue {
        if detail.labels == nil { detail.labels = [] }
      } else {
        detail.labels = nil
      }
    }
  }
  /// Labels.
  public var labels: [PullRequestChip] {
    get { detail.labels?.map(Self.labelChip) ?? [] }
    set {
      detail.labels = newValue.map {
        PullRequestLabel(
          name: $0.title,
          color: $0.color.map { value in
            let hex = String(value, radix: 16)
            return String(repeating: "0", count: max(0, 6 - hex.count)) + hex
          },
          description: $0.detail)
      }
    }
  }
  /// Conversation comments, oldest first.
  public var comments: [PullRequestCommentRow] {
    get { detail.comments }
    set { detail.comments = newValue }
  }
  /// Some comments could not be read.
  public var commentsPartial: Bool {
    get { detail.commentsPartial }
    set { detail.commentsPartial = newValue }
  }
  /// Commits and force pushes, oldest first.
  public var timeline: [PullRequestTimelineRow] {
    get { detail.timelineEvents }
    set { detail.timelineEvents = newValue }
  }
  /// Some commit and push history could not be read.
  public var timelinePartial: Bool {
    get { detail.timelinePartial }
    set { detail.timelinePartial = newValue }
  }
  /// The title and description can be edited.
  public var canEditDetails: Bool {
    get { capabilities.detailsEditing }
    set { capabilities.detailsEditing = newValue }
  }
  /// Images and videos can be uploaded into the description.
  public var canAttach: Bool {
    get { capabilities.attachmentUploads }
    set { capabilities.attachmentUploads = newValue }
  }
  /// Labels can be changed.
  public var canEditLabels: Bool {
    get { capabilities.labelEditing }
    set { capabilities.labelEditing = newValue }
  }
  /// Reviews can be requested and withdrawn.
  public var canEditReviewers: Bool {
    get { capabilities.reviewerEditing }
    set { capabilities.reviewerEditing = newValue }
  }
  /// Comments can be posted.
  public var canComment: Bool {
    get { capabilities.commentPosting }
    set { capabilities.commentPosting = newValue }
  }
  /// The PR's author, whom the provider refuses as a reviewer.
  public var author: String? {
    get { detail.author }
    set { detail.author = newValue }
  }
  /// The reviewers with a pending request, by chip id.
  public var requestedReviewers: Set<String> {
    get {
      if let requestedReviewerOverrides { return requestedReviewerOverrides }
      return Set(
        (detail.reviewers ?? []).filter { $0.state == .pending }.map {
          Self.reviewerID(login: $0.login, kind: $0.kind)
        })
    }
    set { requestedReviewerOverrides = newValue }
  }

  /// Creates detail state directly from core ``PullRequestDetail`` and ``PullRequestInfo``.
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
    self.detail = detail
    self.capabilities = caps
    self.numberPrefix = info.numberPrefix
    self.context = context
    self.providerName = info.providerName ?? "GitHub"
    let open = detail.status == .open || detail.status == .draft
    if canEdit, caps.merging, open, detail.reportsMergeState {
      self.merge = Self.mergeState(detail)
    }
    self.account = info.selectedAccount
    if canEdit, caps.accountSwitching, caps.mergeAsAccount, info.accounts.count > 1 {
      self.mergeAccounts = info.accounts
    }
  }

  /// Creates a detail with nothing editable.
  public init(
    url: String, title: String, numberLabel: String, status: PullRequestSummary.Status,
    context: String, providerName: String
  ) {
    let digits = numberLabel.drop(while: { !$0.isNumber })
    let prefix = String(numberLabel.prefix(numberLabel.count - digits.count))
    let number = UInt64(digits) ?? 0
    let checks = PullRequestChecks(
      passing: 0, failing: 0, pending: 0, cancelled: 0, skipped: 0, total: 0, partial: false,
      runs: [])
    self.detail = PullRequestDetail(
      number: number, title: title, url: url, status: .open,
      condition: PullRequestCondition(status), author: nil, baseRef: nil, headRef: nil,
      headSha: nil, baseSha: nil, body: nil, checks: checks, checksSupported: true, comments: [],
      commentsPartial: false, timelineEvents: [], timelinePartial: false, reviewers: nil,
      labels: nil, mergeStateStatus: nil, reportsMergeState: false, autoMergeMethod: nil,
      headRepositoryUrl: nil)
    self.capabilities = PullRequestCapabilities(
      labelEditing: false, merging: false, commentPosting: false, reviewerEditing: false,
      detailsEditing: false, attachmentUploads: false, reviewThreads: false,
      reviewThreadReplies: false, reviewThreadCreation: false, commitHistory: false,
      lineCounts: false, linkedPrDiff: false, accountSwitching: false, baseRemoteSelection: false,
      mergeAsAccount: false)
    self.numberPrefix = prefix.isEmpty ? "#" : prefix
    self.context = context
    self.providerName = providerName
  }

  /// A reviewer chip; its id names the kind, so a team and a user never collide.
  public static func reviewerChip(_ reviewer: PullRequestReviewer) -> PullRequestChip {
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

  /// The merge area, as the web's merge button decides it.
  public static func mergeState(_ pullRequest: PullRequestDetail) -> PullRequestMergeState {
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
      "BEHIND": "Update the branch first.",
      "DIRTY": "Resolve conflicts first.",
      "DRAFT": "Mark the pull request ready for review first.",
    ]
    return .blocked(
      status.flatMap { blocked[$0] } ?? "GitHub reports that it can\u{2019}t merge yet.")
  }

  private static func checkCount(_ checks: PullRequestChecks, _ bucket: CheckBucket) -> UInt64 {
    switch bucket {
    case .passing: checks.passing
    case .failing: checks.failing
    case .pending: checks.pending
    case .cancelled: checks.cancelled
    case .skipped: checks.skipped
    }
  }
}

extension PullRequestDetailViewState {
  /// Comments and commit activity in one feed, by time; without activity, the comments' own
  /// order stands. Entries with no time go last.
  public var feed: [PullRequestFeedEntry] {
    let entries =
      comments.map(PullRequestFeedEntry.comment) + timeline.map(PullRequestFeedEntry.event)
    guard !timeline.isEmpty else { return entries }
    let dates = entries.map { $0.date ?? .distantFuture }
    return entries.indices.sorted { left, right in
      dates[left] == dates[right] ? left < right : dates[left] < dates[right]
    }.map { entries[$0] }
  }
}

/// How an attachment upload ended.
nonisolated public enum PullRequestAttachmentOutcome: Hashable, Sendable {
  /// Uploaded: the Markdown that embeds it.
  case attached(markdown: String)
  /// Not uploaded, and why.
  case failed(String)
}

/// The Pull Requests tab's actions. `nil` hides the control.
public struct PullRequestPanelActions {
  /// Shows a linked PR in detail.
  public var select: (@MainActor (String) -> Void)?
  /// Back to the list.
  public var showList: (@MainActor () -> Void)?
  /// Links a PR by address; the callback says whether it was linked.
  public var link: (@MainActor (String, @escaping @MainActor (Bool) -> Void) -> Void)?
  /// Unlinks a PR.
  public var unlink: (@MainActor (String) -> Void)?
  /// Re-reads the list and the open PR.
  public var refresh: (@MainActor () -> Void)?
  /// Keeps the PRs fresh while the tab shows, until its task is cancelled; the argument says
  /// the tab shows again after being hidden.
  public var watch: (@MainActor (_ resumed: Bool) async -> Void)?
  /// Reads the repository's labels.
  public var loadLabels: (@MainActor () -> Void)?
  /// Adds (`true`) or removes a label by name.
  public var setLabel: (@MainActor (String, Bool) -> Void)?
  /// Reads who a review can be requested from.
  public var loadReviewers: (@MainActor () -> Void)?
  /// Requests (`true`) or withdraws a review, by chip id.
  public var setReviewer: (@MainActor (String, Bool) -> Void)?
  /// Reads the merge methods.
  public var loadMergeMethods: (@MainActor () -> Void)?
  /// Merges with the method of that chip id.
  public var merge: (@MainActor (String) -> Void)?
  /// Turns off auto-merge.
  public var disableAutoMerge: (@MainActor () -> Void)?
  /// Posts a comment; the callback says whether it was posted.
  public var comment: (@MainActor (String, @escaping @MainActor (Bool) -> Void) -> Void)?
  /// Why a comment can't be posted as written (too long), or `nil`.
  public var commentProblem: (@MainActor (String) -> String?)?
  /// Replaces the title and/or the description (`nil` keeps one); the callback says whether it
  /// was saved.
  public var editDetails:
    (
      @MainActor (_ title: String?, _ body: String?, _ done: @escaping @MainActor (Bool) -> Void)
        -> Void
    )?
  /// Uploads an image or video for the description; the callback gets the Markdown that embeds
  /// it, or why it failed.
  public var attach:
    (
      @MainActor (_ file: URL, _ done: @escaping @MainActor (PullRequestAttachmentOutcome) -> Void)
        -> Void
    )?
  /// Clears the last failure.
  public var dismissError: (@MainActor () -> Void)?
  /// The detail switched to its Changes tab as ``PullRequestPanelExtras/opensChanges`` asked.
  public var changesOpened: (@MainActor () -> Void)?
  /// Saves the provider account the host reads and writes the PR as.
  public var setAccount: (@MainActor (String) -> Void)?
  /// Merges with the method of that chip id as that account.
  public var mergeAs: (@MainActor (_ method: String, _ account: String) -> Void)?

  /// No actions.
  public init() {}
}

// MARK: - PullRequestCheckRow

/// A repeated job name can refer to different pages; providers can also repeat the same check.
nonisolated enum PullRequestCheckRow: Hashable, Sendable {
  case group(PullRequestCheckGroup.Bucket)
  case run(PullRequestCheckGroup.Bucket, PullRequestCheckGroup.Run, occurrence: Int)

  var bucket: PullRequestCheckGroup.Bucket {
    switch self {
    case .group(let bucket), .run(let bucket, _, _): bucket
    }
  }

  var job: PullRequestCheckGroup.Run? {
    guard case .run(_, let run, _) = self else { return nil }
    return run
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
    func containsRun(_ group: PullRequestCheckGroup) -> Bool {
      group.runs.lazy.filter { $0 == run }.dropFirst(occurrence).first != nil
    }
    let match = original.flatMap { containsRun($0) ? $0 : nil } ?? groups.first(where: containsRun)
    guard let match else { return fallback }
    return expanded.contains(match.bucket)
      ? .run(match.bucket, run, occurrence: occurrence) : .group(match.bucket)
  }
}

// MARK: - PullRequestRowState

/// An account the provider's CLI is signed in as on the host, to pick from (the core's `PullRequestAccount`).
public typealias PullRequestAccountChoice = OmnigentCoreFFI.PullRequestAccount

nonisolated extension PullRequestAccount: @retroactive Identifiable {
  /// Stable id.
  public var id: String { login }
  /// "ann (active)", as the web's picker names it.
  public var title: String { active ? "\(login) (active)" : login }
}

/// Why a listed PR's live state can't be read: its host is offline or its sandbox asleep.
nonisolated public struct PullRequestOfflineNote: Hashable, Sendable {
  /// "Host offline", "Sandbox asleep" or "Sandbox starting".
  public var title: String
  /// When it last synced and what loads it.
  public var hint: String

  /// Creates a note.
  public init(title: String, hint: String) {
    self.title = title
    self.hint = hint
  }
}

/// A listed PR's live extras: its failing and running checks, or why it can't be read now.
nonisolated public struct PullRequestRowExtras: Hashable, Sendable {
  /// Failing checks.
  public var failing = 0
  /// Running checks.
  public var pending = 0
  /// The signed-in account can't read the checks.
  public var checksUnavailable = false
  /// The host can't read it now.
  public var offline: PullRequestOfflineNote?
  /// Added and removed lines on the provider.
  public var diffSize: String?
  /// Number of changed files.
  public var changedFiles: UInt64?
  /// Last provider update.
  public var updatedAt: Date?

  /// Creates extras with nothing to show.
  public init() {}

  /// Whether the row has anything to show.
  public var isEmpty: Bool {
    failing == 0 && pending == 0 && !checksUnavailable && offline == nil && diffSize == nil
      && updatedAt == nil && changedFiles == nil
  }
}

/// What the session's git provider calls things, as the web's `gitProviderCopy`.
nonisolated public struct PullRequestProviderWording: Hashable, Sendable {
  /// The provider's name.
  public var name: String
  /// "pull request", or the provider's own ("merge request").
  public var requestName: String
  /// The example address in the link field.
  public var linkPlaceholder: String

  /// GitHub's wording.
  public init() {
    self.init(name: "GitHub", requestName: "pull request")
  }

  /// A provider's wording; only GitHub gets an example address.
  public init(name: String, requestName: String) {
    self.name = name
    self.requestName = requestName
    linkPlaceholder =
      name == "GitHub"
      ? "https://github.com/owner/repo/pull/123"
      : "\(requestName.prefix(1).uppercased())\(requestName.dropFirst()) URL"
  }

  /// "Link a pull request", "Link a merge request".
  public var linkTitle: String { "Link a \(requestName)" }
}

// MARK: - PullRequestStoredState

/// The open PR as the server last stored it, shown while the session's host is offline: its
/// title, link and state, and when the host can load the rest.
nonisolated public struct PullRequestStoredViewState: Hashable, Sendable {
  /// The PR page.
  public var url: String
  /// The stored title, or the repository and number.
  public var title: String
  /// "#7".
  public var numberLabel: String
  /// `owner/repo`.
  public var repository: String
  /// The stored state.
  public var status: PullRequestSummary.Status
  /// The provider's name, for "Open on GitHub".
  public var providerName: String
  /// When the state was read, and what loads the rest.
  public var hint: String

  /// Creates the state.
  public init(
    url: String, title: String, numberLabel: String, repository: String,
    status: PullRequestSummary.Status, providerName: String, hint: String
  ) {
    self.url = url
    self.title = title
    self.numberLabel = numberLabel
    self.repository = repository
    self.status = status
    self.providerName = providerName
    self.hint = hint
  }
}

/// A commit or force push in the Comments tab's feed (the core's `PullRequestTimelineEvent`).
public typealias PullRequestTimelineRow = OmnigentCoreFFI.PullRequestTimelineEvent

nonisolated extension TimelineEventKind {
  /// A force push, from the previous head.
  public static func forcePush(previousSHA: String?) -> Self {
    .forcePush(previousSha: previousSHA)
  }
}

nonisolated func parseISO8601Date(_ raw: String?) -> Date? {
  guard let raw else { return nil }
  return (try? Date(raw, strategy: .iso8601))
    ?? (try? Date(raw, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
}

nonisolated extension PullRequestTimelineEvent: @retroactive Identifiable {
  /// Event kind alias.
  public typealias Kind = TimelineEventKind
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

  /// Creates a timeline row from UI values.
  public init(
    id: String, kind: TimelineEventKind, author: String, date: Date?, sha: String?,
    message: String?, url: URL?
  ) {
    self.init(
      id: id, kind: kind, author: author, createdAt: date?.formatted(.iso8601),
      url: url?.absoluteString, sha: sha, message: message)
  }
}

/// One entry of the Comments tab's chronological feed.
nonisolated public enum PullRequestFeedEntry: Hashable, Sendable, Identifiable {
  /// A conversation comment.
  case comment(PullRequestCommentRow)
  /// A commit or force push.
  case event(PullRequestTimelineRow)

  /// Stable id.
  public var id: String {
    switch self {
    case .comment(let comment): "comment-\(comment.id)"
    case .event(let event): "event-\(event.id)"
    }
  }

  /// When it happened; `nil` sorts last.
  public var date: Date? {
    switch self {
    case .comment(let comment): comment.date
    case .event(let event): event.date
    }
  }
}

// MARK: - PullRequestFileTree

/// The changed files as a folder tree, as the web's Changes sidebar builds it: a chain of
/// single-folder children folds into one row ("omnigent/runner"), folders come before files, and
/// each group keeps the order its first file appeared in.
nonisolated public indirect enum PullRequestFileTree: Hashable, Sendable {
  /// A file leaf; `name` is its last path component.
  case file(name: String, file: PullRequestTreeFile)
  /// A folder: its name, possibly a folded chain, and the full path of its deepest folder.
  case folder(name: String, path: String, children: [Self])

  /// A stable id: the file's or folder's path.
  public var id: String {
    switch self {
    case .file(_, let file): "f:\(file.path)"
    case .folder(_, let path, _): "d:\(path)"
    }
  }

  /// The tree of `files`.
  /// - Parameter files: The files, in list order.
  /// - Returns: The top-level nodes.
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

    init(name: String, path: String) {
      self.name = name
      self.path = path
    }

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

    /// Folds single-folder chains, children first so one merge per level suffices.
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
  /// Folders, then files, each in first-seen order.
  nonisolated fileprivate func foldersFirst() -> Self {
    filter { if case .folder = $0 { true } else { false } }
      + filter { if case .file = $0 { true } else { false } }
  }
}
