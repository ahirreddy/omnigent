public import Foundation
public import OmnigentCoreFFI

/// One Inbox triage item.
nonisolated public struct InboxItem: Hashable, Sendable, Identifiable {
  /// Kind of Inbox item.
  public enum Kind: Hashable, Sendable {
    case approval
    case question
    case comment
    case unread
    case suggestion
    case automationFailure
    /// Display label.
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
  /// Stable item identifier.
  public var id: String
  /// Item kind.
  public var kind: Kind
  /// Associated session id.
  public var sessionId: String
  /// Session title.
  public var sessionTitle: String
  /// Single-line preview text.
  public var preview: String
  /// Item timestamp.
  public var date: Date
  /// Whether the item is unread.
  public var isUnread: Bool
  /// Decision card for inline approval or question resolution.
  public var decision: DecisionCard?
  /// Responsible agent display name.
  public var agentName: String = ""
  /// Server, host, and workspace execution context line.
  public var executionContext: String = ""
  /// Whether the item is pinned.
  public var isPinned = false
  /// Request creation timestamp, when known.
  public var waitingSince: Date?
  /// Decision resolution progress phase.
  public var phase: DecisionPhase = .pending
  /// Whether this account is read-only for the item.
  public var isReadOnly = false
  /// File comment payload for ``Kind/comment``.
  public var comment: InboxComment?
  /// Whether an unread session ended in an error.
  public var isError = false
  /// Whether an inline reply can be sent from the Inbox.
  public var canReply = false
  /// Inline reply progress phase.
  public var reply: InboxReplyPhase = .idle
  /// Full agent reply text when ``preview`` is truncated.
  public var fullText: String?
  /// Agent-posted suggestion payload for ``Kind/suggestion``.
  public var suggestion: InboxSuggestion?
  /// Failed automation payload for ``Kind/automationFailure``.
  public var automationFailure: InboxAutomationFailure?
  /// Whether Mark All as Read may clear this item.
  public var canMarkInBulk: Bool {
    isUnread && kind != .approval && kind != .question && reply != .sending
  }
  /// Whether this request still awaits resolution.
  public var isUnresolved: Bool {
    switch phase {
    case .answered: return false
    case .resolving, .failed: return true
    case .pending: return decision.map { !$0.answered } ?? (kind == .approval || kind == .question)
    }
  }
  var canApprove: Bool {
    guard !isReadOnly, isUnresolved, let decision, case .approval = decision.kind else {
      return false
    }
    switch phase {
    case .pending, .failed: return true
    case .resolving, .answered: return false
    }
  }
  var approvesDirectly: Bool { canApprove && decision?.permissions.plan == nil }
  /// Creates an Inbox item.
  public init(
    id: String, kind: Kind, sessionId: String, sessionTitle: String, preview: String, date: Date,
    isUnread: Bool = true, decision: DecisionCard? = nil
  ) {
    (self.id, self.kind, self.sessionId, self.sessionTitle) = (id, kind, sessionId, sessionTitle)
    (self.preview, self.date, self.isUnread, self.decision) = (preview, date, isUnread, decision)
  }
}
/// File comment details for an Inbox item.
nonisolated public struct InboxComment: Hashable, Sendable {
  /// Comment author name.
  public var author: String
  /// Workspace-relative file path.
  public var path: String
  /// Quoted anchor snippet.
  public var anchor: String?
  /// Comment body text.
  public var body: String
  /// Creates an Inbox comment.
  public init(author: String, path: String, anchor: String? = nil, body: String) {
    (self.author, self.path, self.anchor, self.body) = (author, path, anchor, body)
  }
}
/// Progress state of an inline Inbox reply.
nonisolated public enum InboxReplyPhase: Hashable, Sendable {
  case idle
  case sending
  case sent
  case failed(message: String)
}
/// Inbox filter tabs.
nonisolated public enum InboxFilter: String, Hashable, Sendable, CaseIterable, Identifiable {
  case all
  case unread
  case awaiting
  case advisor
  /// The filter itself.
  public var id: Self { self }
  /// Display title.
  public var title: String {
    switch self {
    case .all: "All"
    case .unread: "Unread"
    case .awaiting: "Needs you"
    case .advisor: "Omni Advisor"
    }
  }
  /// Offered filter tabs given the Omni Advisor tab state and active selection.
  public static func offered(advisorTab: InboxAdvisorTab, chosen: Self) -> [Self] {
    let showsAdvisor = advisorTab == .shown || (advisorTab == .loading && chosen == .advisor)
    return showsAdvisor ? allCases : allCases.filter { $0 != .advisor }
  }
  /// Active tab after clamping to offered tabs.
  public static func effective(_ chosen: Self, advisorTab: InboxAdvisorTab) -> Self {
    offered(advisorTab: advisorTab, chosen: chosen).contains(chosen) ? chosen : .all
  }
}
/// Visibility state of the Omni Advisor Inbox tab.
nonisolated public enum InboxAdvisorTab: Hashable, Sendable {
  case hidden
  case loading
  case shown
}
/// Inbox page view state.
nonisolated public struct InboxViewState: Hashable, Sendable {
  /// Items ordered newest first.
  public var items: [InboxItem]
  /// Reference "now" for date grouping; `nil` uses current time.
  public var now: Date?
  /// Shared attention count of sessions needing attention.
  public var needsYouCount: Int?
  /// Count of sessions whose Inbox details failed to load.
  public var failedSessionCount = 0
  /// Whether Inbox sources are still loading.
  public var isAssembling = false
  /// Whether more sessions exist on the server.
  public var hasMoreSessions = false
  /// Whether another page of sessions is loading.
  public var isLoadingMoreSessions = false
  /// Whether agent-posted suggestions failed to load.
  public var suggestionsFailed = false
  /// Whether more suggestions exist on the server.
  public var hasMoreSuggestions = false
  /// Whether a partial Advisor mark-all continuation remains.
  public var advisorReadPending = false
  /// Whether a partial unfiltered mark-all continuation remains.
  public var allSuggestionsReadPending = false
  /// Whether another page of suggestions is loading.
  public var isLoadingMoreSuggestions = false
  /// Whether the last suggestion mutation failed.
  public var suggestionWriteFailed = false
  /// Server-reported unread suggestion count.
  public var unreadSuggestionCount = 0
  /// Whether the server capped the unread suggestion count.
  public var unreadSuggestionsCapped = false
  /// Omni Advisor tab state.
  public var advisorTab = InboxAdvisorTab.hidden
  /// Whether Omni Advisor settings failed to load.
  public var advisorSettingsFailed = false
  /// Whether automation failures failed to load.
  public var automationsFailed = false
  /// Whether more automations remain to check.
  public var hasMoreAutomations = false
  /// Whether more automations are loading.
  public var isLoadingMoreAutomations = false
  /// Creates Inbox view state.
  public init(items: [InboxItem], now: Date? = nil) { (self.items, self.now) = (items, now) }
}
/// Actions for the Inbox page.
public struct InboxActions {
  /// Open the item's session.
  public var open: (@MainActor (InboxItem) -> Void)?
  /// Open a tagged session by id.
  public var openTaggedSession: (@MainActor (String) -> Void)?
  /// Mark one item as read.
  public var markRead: (@MainActor (InboxItem) -> Void)?
  /// Mark matching items as read; final flag targets the entire unsearched filter.
  public var markAllRead: (@MainActor ([InboxItem], InboxFilter, Bool) async -> Void)?
  /// Send an inline reply to an unread session.
  public var reply: (@MainActor (InboxItem, String) -> Void)?
  /// Answer a decision card in place.
  public var respond: (@MainActor (DecisionCard, DecisionResponse) -> Void)?
  /// Validate form answers with the core.
  public var validateForm:
    (@MainActor (DecisionCard, [String: ElicitationValue]) -> DecisionFormProblem?)?
  /// Clear reply status after editing the reply draft.
  public var editReply: (@MainActor (InboxItem) -> Void)?
  /// Retry failed Inbox reads.
  public var retry: (@MainActor () -> Void)?
  /// Load the next page of sessions.
  public var loadMoreSessions: (@MainActor () -> Void)?
  /// Execute a suggestion action by index.
  public var takeSuggestionAction: (@MainActor (InboxItem, Int) -> Void)?
  /// Dismiss a suggestion with a chosen reason.
  public var dismissSuggestion: (@MainActor (InboxItem, InboxDismissChoice) -> Void)?
  /// Open a suggestion link.
  public var openLink: (@MainActor (InboxLink) -> Void)?
  /// Open a suggestion's source session.
  public var openSource: (@MainActor (InboxItem) -> Void)?
  /// Open a failed automation.
  public var openAutomation: (@MainActor (InboxItem) -> Void)?
  /// Retry loading suggestions.
  public var retrySuggestions: (@MainActor () -> Void)?
  /// Load next page of suggestions.
  public var loadMoreSuggestions: (@MainActor () -> Void)?
  /// Retry loading automation failures.
  public var retryAutomations: (@MainActor () -> Void)?
  /// Retry loading Omni Advisor settings.
  public var retryAdvisorSettings: (@MainActor () -> Void)?
  /// Load more automation failures.
  public var loadMoreAutomations: (@MainActor () -> Void)?
  /// Creates Inbox actions.
  public init(
    open: (@MainActor (InboxItem) -> Void)? = nil,
    markRead: (@MainActor (InboxItem) -> Void)? = nil,
    reply: (@MainActor (InboxItem, String) -> Void)? = nil,
    respond: (@MainActor (DecisionCard, DecisionResponse) -> Void)? = nil
  ) { (self.open, self.markRead, self.reply, self.respond) = (open, markRead, reply, respond) }
}

// MARK: - InboxFeedState
/// Agent-posted Inbox item backed by ``AgentInboxItemRecord``.
@dynamicMemberLookup
nonisolated public struct InboxSuggestion: Hashable, Sendable, CoreRecordWrapping {
  /// Core inbox item record.
  public var record: AgentInboxItemRecord
  /// Display title of the source session.
  public var sourceTitle: String
  /// Available dismiss reasons.
  public var dismissChoices: [InboxDismissChoice]
  /// Whether posted by Omni Advisor.
  public var isAdvisor: Bool
  /// Core key path for dynamic member lookup.
  public static var coreKeyPath: WritableKeyPath<Self, AgentInboxItemRecord> { \.record }
  /// Markdown body text.
  public var body: String { record.bodyMd }
  var charts: [InboxChart] { record.charts.map(InboxChart.init) }
  /// Action button labels.
  public var actions: [String] { record.actions.map(\.label) }
  /// Creates a suggestion from a core record.
  public init(
    _ record: AgentInboxItemRecord, sourceTitle: String = "its session",
    dismissChoices: [InboxDismissChoice] = inboxDismissOptions(), isAdvisor: Bool = false
  ) {
    var stored = record
    if isAdvisor { stored.kindLabel = "\(advisorName()) \u{00B7} \(record.kindLabel)" }
    self.record = stored
    (self.sourceTitle, self.dismissChoices) = (sourceTitle, dismissChoices)
    self.isAdvisor = isAdvisor
  }
}
/// Link on an agent-posted Inbox item.
public typealias InboxLink = InboxLinkRecord
/// Automation failure item backed by ``AutomationFailureRecord``.
public typealias InboxAutomationFailure = AutomationFailureRecord
/// Dismiss menu choice backed by ``InboxDismissOption``.
public typealias InboxDismissChoice = InboxDismissOption
nonisolated extension InboxLinkRecord {
  /// Stable link identifier.
  public var id: String { sessionId.map { "session:\($0)" } ?? webUrl ?? title }
  /// Target session id, if this link opens a session.
  public var sessionID: String? {
    get { sessionId }
    set { sessionId = newValue }
  }
  /// Target web URL, if this link opens a web page.
  public var url: URL? { webUrl.flatMap(URL.init) }
}
/// Line or bar chart attached to an agent-posted Inbox item, backed by ``InboxChartRecord``.
@dynamicMemberLookup
nonisolated public struct InboxChart: Hashable, Sendable, Identifiable, CoreRecordWrapping {
  /// Core chart record.
  public var record: InboxChartRecord
  /// Core key path for dynamic member lookup.
  public static var coreKeyPath: WritableKeyPath<Self, InboxChartRecord> { \.record }
  /// Stable chart identifier.
  public var id: String { record.title }
  /// Shaded band index range between highlight labels.
  public var highlight: ClosedRange<Int>? {
    guard let from = record.highlightFrom.flatMap({ record.labels.firstIndex(of: $0) }),
      let to = record.highlightTo.flatMap({ record.labels.firstIndex(of: $0) })
    else { return nil }
    return min(from, to)...max(from, to)
  }
  /// Labeled vertical markers keyed by label index.
  public var markers: [Int: String] {
    Dictionary(
      record.markers.compactMap { marker in
        record.labels.firstIndex(of: marker.at).map { ($0, marker.label) }
      }, uniquingKeysWith: { _, latest in latest })
  }
  /// Source label.
  public var source: String? { record.sourceLabel }
  /// Source web URL.
  public var sourceURL: URL? { record.sourceUrl.flatMap(URL.init) }
  /// Creates a chart from a core record.
  public init(_ record: InboxChartRecord) { self.record = record }
}
nonisolated extension AutomationFailureRecord {
  /// Automation id.
  public var automationID: String { taskId }
  /// Automation name.
  public var name: String { taskName }
}
nonisolated extension InboxDismissOption {
  /// Dismiss reason identifier.
  public var id: InboxDismissReason { reason }
  /// Menu display label.
  public var title: String {
    get { label }
    set { label = newValue }
  }
}
