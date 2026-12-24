public import Foundation
public import OmnigentCoreFFI

/// One Inbox item.
nonisolated public struct InboxItem: Hashable, Sendable, Identifiable {
  /// What the item is.
  public enum Kind: Hashable, Sendable {
    /// "Approval needed".
    case approval
    /// "Question".
    case question
    /// "Comment".
    case comment
    /// An unread session.
    case unread
    /// An item an agent posted for its owner: a follow-up, information or a reminder.
    case suggestion
    /// An automation whose latest run failed before it made a session.
    case automationFailure

    /// The label.
    public var title: String {
      switch self {
      case .approval: "Approval needed"
      case .question: "Question"
      case .comment: "Comment"
      case .unread: "Unread"
      case .suggestion: "Suggestion"
      case .automationFailure: "Automation failed"
      }
    }
  }

  /// Stable id.
  public var id: String
  /// Kind.
  public var kind: Kind
  /// The session.
  public var sessionId: String
  /// The session title.
  public var sessionTitle: String
  /// One line.
  public var preview: String
  /// When.
  public var date: Date
  /// Not read yet.
  public var isUnread: Bool
  /// The decision to answer in place, for approvals and questions.
  public var decision: DecisionCard?

  /// The agent responsible for this request.
  public var agentName: String = ""
  /// Server, host and workspace context supplied by the adapter.
  public var executionContext: String = ""
  /// Pinned items remain available after reading or resolving them.
  public var isPinned = false
  /// Request creation time, when the server supplies it.
  public var waitingSince: Date?
  /// Resolution progress and errors.
  public var phase: DecisionPhase = .pending
  /// Whether this account can respond.
  public var isReadOnly = false
  /// A file comment's details, for ``Kind/comment``.
  public var comment: InboxComment?
  /// An unread session that ended in an error ("Error" rather than "Done").
  public var isError = false
  /// Whether a reply can be sent from the Inbox (editor access to an unread session).
  public var canReply = false
  /// The inline reply's progress.
  public var reply: InboxReplyPhase = .idle
  /// The agent's whole reply when ``preview`` is cut from it.
  public var fullText: String?
  /// An agent-posted item's details, for ``Kind/suggestion``.
  public var suggestion: InboxSuggestion?
  /// A failed automation's details, for ``Kind/automationFailure``.
  public var automationFailure: InboxAutomationFailure?

  /// Bulk reading leaves decisions and in-flight replies available for follow-up.
  public var canMarkInBulk: Bool {
    isUnread && kind != .approval && kind != .question && reply != .sending
  }

  /// A pending request is independent of whether it has been read.
  public var isUnresolved: Bool {
    switch phase {
    case .answered: return false
    case .resolving, .failed: return true
    case .pending: break
    }
    if let decision { return !decision.answered }
    return kind == .approval || kind == .question
  }

  /// A binary approval that can be accepted without filling in a form.
  public var canApprove: Bool {
    guard !isReadOnly, isUnresolved, let decision, case .approval = decision.kind else {
      return false
    }
    switch phase {
    case .pending, .failed: return true
    case .resolving, .answered: return false
    }
  }

  /// A binary approval that needs no review first: one shortcut or swipe answers it. A plan is
  /// read before it is approved, so it never qualifies.
  public var approvesDirectly: Bool { canApprove && decision?.permissions.plan == nil }

  /// Creates an item.
  /// - Parameters:
  ///   - id: Id.
  ///   - kind: Kind.
  ///   - sessionId: Session.
  ///   - sessionTitle: Session title.
  ///   - preview: Preview.
  ///   - date: When.
  ///   - isUnread: Unread.
  ///   - decision: Decision card.
  public init(
    id: String, kind: Kind, sessionId: String, sessionTitle: String, preview: String, date: Date,
    isUnread: Bool = true, decision: DecisionCard? = nil
  ) {
    self.id = id
    self.kind = kind
    self.sessionId = sessionId
    self.sessionTitle = sessionTitle
    self.preview = preview
    self.date = date
    self.isUnread = isUnread
    self.decision = decision
  }
}

/// A comment someone left on a session's file.
nonisolated public struct InboxComment: Hashable, Sendable {
  /// Who left it.
  public var author: String
  /// File path relative to the workspace.
  public var path: String
  /// The commented text.
  public var anchor: String?
  /// The comment.
  public var body: String

  /// Creates a comment.
  public init(author: String, path: String, anchor: String? = nil, body: String) {
    self.author = author
    self.path = path
    self.anchor = anchor
    self.body = body
  }
}

/// Where an inline Inbox reply stands.
nonisolated public enum InboxReplyPhase: Hashable, Sendable {
  /// Nothing sent.
  case idle
  /// In flight.
  case sending
  /// Sent; the agent's answer shows up here.
  case sent
  /// Not sent; the draft stays.
  case failed(message: String)
}

/// The Inbox's filter.
nonisolated public enum InboxFilter: String, Hashable, Sendable, CaseIterable, Identifiable {
  /// All.
  case all
  /// Unread.
  case unread
  /// Awaiting response.
  case awaiting
  /// Omni Advisor's suggestions, while it runs for the caller.
  case advisor

  /// The filter itself.
  public var id: Self { self }

  /// The label.
  public var title: String {
    switch self {
    case .all: "All"
    case .unread: "Unread"
    case .awaiting: "Needs you"
    case .advisor: "Omni Advisor"
    }
  }

  /// The tabs to offer: Omni Advisor's only while it runs for the caller, or, while its settings
  /// load, where it was already chosen, so a viewer who turned it off never sees it flash.
  /// - Parameters:
  ///   - advisorTab: Whether the advisor runs for the caller.
  ///   - chosen: The stored choice.
  /// - Returns: The tabs, in order.
  public static func offered(advisorTab: InboxAdvisorTab, chosen: Self) -> [Self] {
    let showsAdvisor =
      switch advisorTab {
      case .shown: true
      case .hidden: false
      case .loading: chosen == .advisor
      }
    return showsAdvisor ? allCases : allCases.filter { $0 != .advisor }
  }

  /// The tab that applies: the chosen one, or All when it isn't offered.
  public static func effective(_ chosen: Self, advisorTab: InboxAdvisorTab) -> Self {
    offered(advisorTab: advisorTab, chosen: chosen).contains(chosen) ? chosen : .all
  }
}

/// Whether the Inbox offers Omni Advisor's tab.
nonisolated public enum InboxAdvisorTab: Hashable, Sendable {
  /// The server doesn't offer the advisor, or it is off for the caller.
  case hidden
  /// Its settings are being read.
  case loading
  /// It runs for the caller.
  case shown
}

/// The Inbox.
nonisolated public struct InboxViewState: Hashable, Sendable {
  /// Items, newest first.
  public var items: [InboxItem]
  /// The reference "now" for grouping; `nil` uses the current date.
  public var now: Date?

  /// The shared attention model's count; never inferred from loaded rows.
  public var needsYouCount: Int?
  /// Sessions whose Inbox items could not be read; their items are missing.
  public var failedSessionCount = 0
  /// Items are still being read (the session list, requests, comments or replies), so an empty
  /// list does not yet mean nothing is waiting.
  public var isAssembling = false
  /// More sessions exist after the loaded ones; their items are not known yet.
  public var hasMoreSessions = false
  /// A page of them is loading.
  public var isLoadingMoreSessions = false
  /// Agent-posted items could not be read.
  public var suggestionsFailed = false
  /// More agent-posted items are on the server.
  public var hasMoreSuggestions = false
  /// Continue a partial mark-all even when every visible Advisor suggestion has been read.
  public var advisorReadPending = false
  /// Continue an incomplete unfiltered scan after its loaded rows have been read.
  public var allSuggestionsReadPending = false
  /// A page of them is loading.
  public var isLoadingMoreSuggestions = false
  /// The server refused a response to an agent-posted item.
  public var suggestionWriteFailed = false
  /// Agent-posted items the caller has not read, as the server counts them.
  public var unreadSuggestionCount = 0
  /// The server stopped counting them at its cap.
  public var unreadSuggestionsCapped = false
  /// Omni Advisor's tab.
  public var advisorTab = InboxAdvisorTab.hidden
  /// Omni Advisor's settings could not be read, so its suggestions can't be told apart.
  public var advisorSettingsFailed = false
  /// Automation failures could not be read.
  public var automationsFailed = false
  /// More automations remain to check.
  public var hasMoreAutomations = false
  /// A page of them is loading.
  public var isLoadingMoreAutomations = false

  /// Creates Inbox state.
  /// - Parameters:
  ///   - items: Items.
  ///   - now: Reference date.
  public init(items: [InboxItem], now: Date? = nil) {
    self.items = items
    self.now = now
  }
}

/// Inbox actions.
public struct InboxActions {
  /// Open the item's session.
  public var open: (@MainActor (InboxItem) -> Void)?
  /// Opens a session mentioned in a question answer on this server.
  public var openTaggedSession: (@MainActor (String) -> Void)?
  /// Mark as read.
  public var markRead: (@MainActor (InboxItem) -> Void)?
  /// Mark the supplied matches as read. The last argument requests the entire unsearched filter.
  public var markAllRead: (@MainActor ([InboxItem], InboxFilter, Bool) async -> Void)?
  /// Reply to the session in place.
  public var reply: (@MainActor (InboxItem, String) -> Void)?
  /// Answer the item's decision in place.
  public var respond: (@MainActor (DecisionCard, DecisionResponse) -> Void)?
  /// Validates a form request's answers with the core (`validate_form`); returns the first
  /// problem and the field it is about.
  public var validateForm:
    (@MainActor (DecisionCard, [String: ElicitationValue]) -> DecisionFormProblem?)?
  /// The reply draft changed after a failure or a sent reply.
  public var editReply: (@MainActor (InboxItem) -> Void)?
  /// Read the items that failed again.
  public var retry: (@MainActor () -> Void)?
  /// Load the page of sessions after the loaded ones ("Load more sessions").
  public var loadMoreSessions: (@MainActor () -> Void)?
  /// Take an agent-posted item's action at an index: it opens a new session with its prompt.
  public var takeSuggestionAction: (@MainActor (InboxItem, Int) -> Void)?
  /// Dismiss an agent-posted item for a reason.
  public var dismissSuggestion: (@MainActor (InboxItem, InboxDismissChoice) -> Void)?
  /// Open a link on an agent-posted item.
  public var openLink: (@MainActor (InboxLink) -> Void)?
  /// Open the session an agent-posted item came from.
  public var openSource: (@MainActor (InboxItem) -> Void)?
  /// Open a failed automation.
  public var openAutomation: (@MainActor (InboxItem) -> Void)?
  /// Read agent-posted items again.
  public var retrySuggestions: (@MainActor () -> Void)?
  /// Load more agent-posted items.
  public var loadMoreSuggestions: (@MainActor () -> Void)?
  /// Read automation failures again.
  public var retryAutomations: (@MainActor () -> Void)?
  /// Read Omni Advisor's settings again.
  public var retryAdvisorSettings: (@MainActor () -> Void)?
  /// Check more automations for failures.
  public var loadMoreAutomations: (@MainActor () -> Void)?

  /// Creates actions.
  /// - Parameters:
  ///   - open: Open session.
  ///   - markRead: Mark as read.
  ///   - reply: Reply.
  ///   - respond: Answer a decision.
  public init(
    open: (@MainActor (InboxItem) -> Void)? = nil,
    markRead: (@MainActor (InboxItem) -> Void)? = nil,
    reply: (@MainActor (InboxItem, String) -> Void)? = nil,
    respond: (@MainActor (DecisionCard, DecisionResponse) -> Void)? = nil
  ) {
    self.open = open
    self.markRead = markRead
    self.reply = reply
    self.respond = respond
  }
}

// MARK: - InboxFeedState

/// An item an agent posted to its owner's Inbox, backed directly by ``AgentInboxItemRecord``.
nonisolated public struct InboxSuggestion: Hashable, Sendable {
  /// The core item record.
  public var record: AgentInboxItemRecord
  /// The session the agent posted from, named as the sidebar names it, else "its session".
  public var sourceTitle: String
  /// The Dismiss menu's reasons.
  public var dismissChoices: [InboxDismissChoice]
  /// Omni Advisor posted it: the Omni Advisor tab lists it, and it names no source session.
  public var isAdvisor: Bool

  /// "Suggested follow-up", "Reminder" or "For your information".
  public var kindLabel: String {
    get { record.kindLabel }
    set { record.kindLabel = newValue }
  }
  /// Title.
  public var title: String {
    get { record.title }
    set { record.title = newValue }
  }
  /// The body, as Markdown.
  public var body: String {
    get { record.bodyMd }
    set { record.bodyMd = newValue }
  }
  /// Charts the agent attached.
  public var charts: [InboxChart] { record.charts.map(InboxChart.init) }
  /// Links the agent attached, each target once.
  public var links: [InboxLink] { record.links }
  /// Action labels, the first the primary one; each opens a new session with its prompt.
  public var actions: [String] { record.actions.map(\.label) }

  /// Creates a suggestion directly from a core record.
  public init(
    _ record: AgentInboxItemRecord, sourceTitle: String = "its session",
    dismissChoices: [InboxDismissChoice] = inboxDismissOptions(), isAdvisor: Bool = false
  ) {
    var stored = record
    if isAdvisor { stored.kindLabel = "\(advisorName()) \u{00B7} \(record.kindLabel)" }
    self.record = stored
    self.sourceTitle = sourceTitle
    self.dismissChoices = dismissChoices
    self.isAdvisor = isAdvisor
  }

  /// Creates a suggestion from individual values.
  public init(
    kindLabel: String, title: String, body: String, charts: [InboxChart] = [],
    links: [InboxLink] = [], actions: [String] = [], sourceTitle: String = "its session",
    dismissChoices: [InboxDismissChoice] = [], isAdvisor: Bool = false
  ) {
    self.record = AgentInboxItemRecord(
      id: "", sourceSessionId: "", agentId: "", kind: "", kindLabel: kindLabel, title: title,
      bodyMd: body, preview: "", links: links,
      actions: actions.map { InboxActionRecord(label: $0, prompt: "") },
      charts: charts.map(\.record), isUnread: true, isOpen: true, createdAt: 0)
    self.sourceTitle = sourceTitle
    self.dismissChoices = dismissChoices
    self.isAdvisor = isAdvisor
  }
}

/// A link on an agent-posted item: a session here or a web page.
public typealias InboxLink = InboxLinkRecord

nonisolated extension InboxLinkRecord {
  /// The link's target.
  public var id: String { sessionId.map { "session:\($0)" } ?? webUrl ?? title }

  /// The session it opens.
  public var sessionID: String? {
    get { sessionId }
    set { sessionId = newValue }
  }

  /// The web page it opens.
  public var url: URL? {
    get { webUrl.flatMap(URL.init) }
    set { webUrl = newValue?.absoluteString }
  }

  /// Creates a link.
  public init(title: String, sessionID: String? = nil, url: URL? = nil) {
    self.init(title: title, sessionId: sessionID, webUrl: url?.absoluteString)
  }
}

nonisolated extension InboxChartSeriesRecord {
  /// Creates a series with default emphasis.
  public init(name: String, values: [Double?]) {
    self.init(name: name, values: values, emphasis: false)
  }
}

/// A line or bar chart on an agent-posted item, backed directly by ``InboxChartRecord``.
nonisolated public struct InboxChart: Hashable, Sendable, Identifiable {
  /// One series: a name and one value (or a gap) per label.
  public typealias Series = InboxChartSeriesRecord

  /// The core chart record.
  public var record: InboxChartRecord

  /// Bars rather than lines.
  public var isBar: Bool {
    get { record.isBar }
    set { record.isBar = newValue }
  }
  /// The caption.
  public var title: String {
    get { record.title }
    set { record.title = newValue }
  }
  /// The x labels.
  public var labels: [String] {
    get { record.labels }
    set { record.labels = newValue }
  }
  /// The series.
  public var series: [Series] {
    get { record.series }
    set { record.series = newValue }
  }
  /// A shaded band from one label to another.
  public var highlight: ClosedRange<Int>? {
    guard let from = record.highlightFrom.flatMap({ record.labels.firstIndex(of: $0) }),
      let to = record.highlightTo.flatMap({ record.labels.firstIndex(of: $0) })
    else { return nil }
    return min(from, to)...max(from, to)
  }
  /// Labelled vertical lines, by label index.
  public var markers: [Int: String] {
    var result: [Int: String] = [:]
    for marker in record.markers {
      if let index = record.labels.firstIndex(of: marker.at) { result[index] = marker.label }
    }
    return result
  }
  /// Where the numbers come from, and its link.
  public var source: String? {
    get { record.sourceLabel }
    set { record.sourceLabel = newValue }
  }
  /// The source's web page.
  public var sourceURL: URL? {
    get { record.sourceUrl.flatMap(URL.init) }
    set { record.sourceUrl = newValue?.absoluteString }
  }
  /// The values' unit, such as `ms` or `%`.
  public var unit: String? {
    get { record.unit }
    set { record.unit = newValue }
  }

  /// The caption names the chart.
  public var id: String { record.title }

  /// Creates a chart from a core record.
  public init(_ record: InboxChartRecord) {
    self.record = record
  }

  /// Creates a chart from individual values.
  public init(
    isBar: Bool, title: String, labels: [String], series: [Series],
    highlight: ClosedRange<Int>? = nil, markers: [Int: String] = [:], source: String? = nil,
    sourceURL: URL? = nil, unit: String? = nil
  ) {
    let highlightFrom = highlight.flatMap { labels.indices.contains($0.lowerBound) ? labels[$0.lowerBound] : nil }
    let highlightTo = highlight.flatMap { labels.indices.contains($0.upperBound) ? labels[$0.upperBound] : nil }
    let markerRecords = markers.sorted { $0.key < $1.key }.compactMap { index, label in
      labels.indices.contains(index) ? InboxChartMarkerRecord(at: labels[index], label: label) : nil
    }
    self.record = InboxChartRecord(
      isBar: isBar, title: title, unit: unit, labels: labels, series: series,
      highlightFrom: highlightFrom, highlightTo: highlightTo, markers: markerRecords,
      sourceLabel: source, sourceUrl: sourceURL?.absoluteString)
  }
}

/// An automation whose latest run failed before it made a session.
public typealias InboxAutomationFailure = AutomationFailureRecord

nonisolated extension AutomationFailureRecord {
  /// The automation id.
  public var automationID: String {
    get { taskId }
    set { taskId = newValue }
  }
  /// Its name.
  public var name: String {
    get { taskName }
    set { taskName = newValue }
  }

  /// Creates a failure record.
  public init(automationID: String, name: String, reason: String) {
    self.init(taskId: automationID, taskName: name, runId: "", reason: reason, at: 0)
  }
}

/// A reason the Dismiss menu offers.
public typealias InboxDismissChoice = InboxDismissOption

nonisolated extension InboxDismissOption {
  /// The reason itself.
  public var id: InboxDismissReason { reason }
  /// The menu's label.
  public var title: String {
    get { label }
    set { label = newValue }
  }
}
