public import Foundation
public import OmnigentCoreFFI

/// A server settings pane in sidebar order.
nonisolated public enum ServerSettingsPane: String, Hashable, Sendable, CaseIterable, Identifiable {
  case account, harnesses, customAgents, mcp, integrations, sessions, advisor, git
  case importSessions, adminGeneral, members, policies, sharing, archived
  /// The pane itself.
  public var id: Self { self }
  /// Display title.
  public var title: String {
    pick(
      "Account", "Harnesses", "Custom Agents", "MCP", "Sandbox Integrations", "Sessions",
      "Omni Advisor", "Git", "Import Sessions", "General", "Members", "Policies", "Sharing",
      "Archived Sessions")
  }
  var systemImage: String {
    pick(
      "person.crop.circle", "cpu", "person.crop.rectangle.stack", "powerplug", "square.grid.2x2",
      "text.bubble", "lightbulb", "arrow.triangle.branch", "square.and.arrow.down", "gearshape.2",
      "person.2", "hand.raised", "person.badge.plus", "archivebox")
  }
  var isAdmin: Bool { [.adminGeneral, .members, .policies, .sharing].contains(self) }
}
/// A harness row known to the server.
nonisolated public struct ServerHarness: Hashable, Sendable, Identifiable {
  /// Stable identifier.
  public var id: String
  var name: String
  var harness: String
  var isEnabled: Bool
  var note: String?
}
typealias ServerSettingRow = DefaultPolicyRecord
typealias MCPServiceRow = McpServiceRecord
typealias ProviderConnectionRow = ProviderConnectionRecord
typealias ServerMember = ServerMemberRecord
/// Built-in policy handler backed by ``PolicyRegistryEntry``.
public typealias PolicyTemplate = PolicyRegistryEntry
typealias MemberInviteLink = MemberInvite
typealias SharingViewState = SharingSettingsRecord
nonisolated extension DefaultPolicyRecord {
  var stableID: String { id ?? "config:\(name)" }
  var isReadOnly: Bool { fromConfig || id == nil }
  var detail: String { handler }
  var isEnabled: Bool { enabled }
}
nonisolated extension McpServiceRecord {
  var name: String { title.isEmpty ? id : title }
  var detail: String { description ?? "" }
  var isConnected: Bool { connected }
}
nonisolated extension ProviderConnectionRecord {
  /// Provider identifier.
  public var id: String { provider }
  var isConnected: Bool { connected }
  var name: String {
    provider == "github" ? "GitHub" : provider == "databricks" ? "Databricks" : provider
  }
}
nonisolated extension ServerMemberRecord {
  func lastSignedInDetail(now: Date = .now) -> String {
    lastLoginAt.map {
      let formatter = RelativeDateTimeFormatter()
      formatter.dateTimeStyle = .named
      return "Last signed in \(formatter.localizedString(for: $0.unixDate, relativeTo: now))"
    } ?? "Never signed in"
  }
  func canResetPassword(accountsEnabled: Bool) -> Bool { accountsEnabled && hasPassword }
  func canRemove(accountsEnabled: Bool, currentUserID: String?) -> Bool {
    accountsEnabled && id != currentUserID
  }
}
nonisolated extension PolicyRegistryEntry {
  typealias Param = PolicyParam
  /// Handler path identifying the template.
  public var id: String { handler }
  var detail: String { description }
  /// Convenience initializer for unit tests.
  public init(
    id: String, name: String, detail: String, suggestedName: String, params: [PolicyParam]
  ) {
    self.init(
      handler: id, name: name, description: detail, isFactory: !params.isEmpty, params: params,
      suggestedName: suggestedName)
  }
  func matches(_ filter: String) -> Bool {
    let query = filter.trimmingCharacters(in: .whitespaces)
    return query.isEmpty || name.localizedCaseInsensitiveContains(query)
      || description.localizedCaseInsensitiveContains(query)
  }
}
nonisolated extension PolicyParam {
  var id: String { key }
  var detail: String? { description }
}
nonisolated extension MemberInvite { var expiresDate: Date? { expiresAt?.unixDate } }
/// A choice in a settings menu.
nonisolated public struct SettingChoice: Hashable, Sendable, Identifiable {
  /// Wire value.
  public var id: String
  public var title: String
  /// Creates a choice.
  public init(id: String, title: String) { (self.id, self.title) = (id, title) }
}
nonisolated extension SharingSettingsRecord {
  var modeChoices: [SettingChoice] { Self.choices(modeOptions, current: mode) }
  var publicLevel: String? { publicMaxLevel }
  var publicLevelChoices: [SettingChoice] {
    Self.choices(publicMaxLevelOptions, current: publicMaxLevel)
  }
  var publicLevelEditable: Bool { publicMaxLevelEditable }
  var defaultPublic: String? { defaultPublicSessions }
  var defaultPublicChoices: [SettingChoice] {
    Self.choices(defaultPublicSessionsOptions, current: defaultPublicSessions)
  }
  var defaultPublicEditable: Bool { defaultPublicSessionsEditable }
  var nestedAgentDestinationChoices: [SettingChoice] {
    Self.choices(nestedAgentDestinationsOptions, current: nestedAgentDestinations)
  }
  static func choices(_ options: [String], current: String?) -> [SettingChoice] {
    ((current.map { options.contains($0) ? [] : [$0] } ?? []) + options).map {
      SettingChoice(id: $0, title: title($0))
    }
  }
  private static let titles = [
    "on": "Anyone can share", "read_only": "Read-only sharing",
    "restricted_read_only": "Read-only, with people on this server", "off": "Off", "read": "Read",
    "edit": "Edit", "sandbox": "Cloud sandbox sessions", "all": "All sessions",
    "current_host": "Current host only", "any_host": "Any available host",
    "current_host_or_new_sandbox": "Current host or new sandbox",
  ]
  static func title(_ value: String) -> String {
    titles[value] ?? value.replacingOccurrences(of: "_", with: " ").capitalized
  }
}
/// One server sharing setting mutation.
nonisolated public enum SharingChange: Hashable, Sendable {
  case mode(String)
  case publicSharing(Bool)
  case publicLevel(String)
  case defaultPublic(String)
  case nestedAgentDestinations(String)
}
/// Server administration view state loaded per pane.
nonisolated public struct ServerSettingsViewState: Hashable, Sendable {
  var servers: [ServerChoice]
  var panes: [ServerSettingsPane]
  var harnesses: [ServerHarness]
  /// MCP registry services.
  public var mcpServices: [McpServiceRecord]
  /// Provider connections.
  public var connections: [ProviderConnectionRecord]
  /// Server members.
  public var members: [ServerMemberRecord]
  /// Default policies.
  public var policies: [DefaultPolicyRecord]
  /// Available policy templates.
  public var policyTemplates: [PolicyRegistryEntry] = []
  /// Sharing settings; `nil` until loaded.
  public var sharing: SharingSettingsRecord?
  /// Loaded archived sessions.
  public var archived: [SessionSummary]
  var hasMoreArchived: Bool
  /// Hosts supporting local session import.
  public var importHosts: [SettingChoice]
  var importSources: [SettingChoice]
  var archiveWorktreeCleanup: Bool
  var isAdmin: Bool
  var isLoading: Bool
  var isSaving: Bool
  /// Load or save error message.
  public var errorMessage: String?
  /// Signed-in account summary for the Account pane.
  public var account: ServerAccountState?
  /// Per-session archive metadata keyed by session id.
  public var archivedInfo: [String: ArchivedSessionInfo] = [:]
  /// Projects with archived sessions.
  public var archivedProjects: [SettingChoice] = []
  /// Selected archive project filter.
  public var selectedArchiveProject: String?
  /// Revision counter restarting archive project discovery.
  public var archiveProjectRevision = 0
  /// Error from archive project scan.
  public var archiveProjectFailure: String?
  /// Caller's session title instructions state.
  public var titleInstructions: TitleInstructionsState = .loading
  /// Omni Advisor settings state, when offered.
  public var advisor: AdvisorViewState?
  /// Creates server settings state.
  public init(
    servers: [ServerChoice], panes: [ServerSettingsPane] = ServerSettingsPane.allCases,
    harnesses: [ServerHarness] = [], mcpServices: [McpServiceRecord] = [],
    connections: [ProviderConnectionRecord] = [], members: [ServerMemberRecord] = [],
    policies: [DefaultPolicyRecord] = [], sharing: SharingSettingsRecord? = nil,
    archived: [SessionSummary] = [], hasMoreArchived: Bool = false,
    importHosts: [SettingChoice] = [], importSources: [SettingChoice] = [],
    archiveWorktreeCleanup: Bool = false, isAdmin: Bool = false, isLoading: Bool = false,
    isSaving: Bool = false, errorMessage: String? = nil
  ) {
    (self.servers, self.panes, self.harnesses) = (servers, panes, harnesses)
    (self.mcpServices, self.connections, self.members) = (mcpServices, connections, members)
    (self.policies, self.sharing, self.archived) = (policies, sharing, archived)
    (self.hasMoreArchived, self.importHosts, self.isAdmin) = (hasMoreArchived, importHosts, isAdmin)
    (self.importSources, self.archiveWorktreeCleanup) = (importSources, archiveWorktreeCleanup)
    (self.isLoading, self.isSaving, self.errorMessage) = (isLoading, isSaving, errorMessage)
  }
}
/// Server settings actions; `nil` hides or disables the corresponding control.
public struct ServerSettingsActions {
  /// Load data for the shown pane.
  public var load: (@MainActor (ServerSettingsPane) -> Void)?
  /// Load available panes for the server.
  public var loadServer: (@MainActor () -> Void)?
  var setHarnessEnabled: (@MainActor (ServerHarness, Bool) -> Void)?
  /// Connect an MCP service with a personal token.
  public var connectMCP: (@MainActor (McpServiceRecord, String) async -> Bool)?
  /// Disconnect an MCP account.
  public var disconnectMCP: (@MainActor (McpServiceRecord) -> Void)?
  /// Test an MCP service connection.
  public var testMCP: (@MainActor (McpServiceRecord) async -> String?)?
  /// Open browser-based OAuth or provider connection flow.
  public var openInBrowser: (@MainActor (ServerSettingsPane) -> Void)?
  /// Disconnect a provider account.
  public var disconnectProvider: (@MainActor (ProviderConnectionRecord) -> Void)?
  /// Import local sessions from a host.
  public var importSessions: (@MainActor (String, String, Int, String?) async -> String?)?
  /// Change the caller's password.
  public var changePassword: (@MainActor (String, String) async -> Bool)?
  /// Sign out of the server.
  public var signOut: (@MainActor () -> Void)?
  /// Open a session in a window.
  public var openSession: (@MainActor (String) -> Void)?
  /// Reset a member's password, returning the new password once.
  public var resetPassword: (@MainActor (ServerMemberRecord) async -> String?)?
  /// Remove a member.
  public var removeMember: (@MainActor (ServerMemberRecord) -> Void)?
  /// Mint an invite link.
  public var invite: (@MainActor (Bool) async -> MemberInvite?)?
  /// Add a default policy from a template.
  public var addPolicy: (@MainActor (PolicyRegistryEntry, String, [String: String]) async -> Bool)?
  /// Enable or disable a policy.
  public var setPolicyEnabled: (@MainActor (DefaultPolicyRecord, Bool) -> Void)?
  /// Delete a policy.
  public var deletePolicy: (@MainActor (DefaultPolicyRecord) -> Void)?
  /// Apply a sharing setting change.
  public var changeSharing: (@MainActor (SharingChange) -> Void)?
  /// Unarchive sessions by id.
  public var unarchive: (@MainActor ([String]) -> Void)?
  /// Delete sessions by id.
  public var delete: (@MainActor ([String]) -> Void)?
  /// Discover archived projects while mounted.
  public var discoverArchivedProjects: (@MainActor () async -> Void)?
  /// Select an archived project filter.
  public var selectArchiveProject: (@MainActor (SettingChoice?) -> Void)?
  /// Load more archived sessions.
  public var loadMoreArchived: (@MainActor () -> Void)?
  /// Save or clear session title instructions.
  public var saveTitleInstructions: (@MainActor (String?) async -> Bool)?
  /// Omni Advisor actions.
  public var advisor = AdvisorActions()
  /// Toggle admin view.
  public var setAdminView: (@MainActor (Bool) -> Void)?
  /// Creates empty actions.
  public init() {}
}
/// Signed-in account summary for the Account pane.
nonisolated public struct ServerAccountState: Hashable, Sendable {
  var userID: String
  var isAdmin: Bool
  var canChangePassword: Bool
  var offersAdminView: Bool
  var adminViewOn: Bool
  /// Creates account state.
  public init(
    userID: String, isAdmin: Bool = false, canChangePassword: Bool = false,
    offersAdminView: Bool = false, adminViewOn: Bool = true
  ) {
    (self.userID, self.isAdmin, self.canChangePassword) = (userID, isAdmin, canChangePassword)
    (self.offersAdminView, self.adminViewOn) = (offersAdminView, adminViewOn)
  }
}
/// Extra metadata for an archived session row.
nonisolated public struct ArchivedSessionInfo: Hashable, Sendable {
  var projectID: String?
  var archivedAt: Int64
  var canDelete: Bool
  /// Creates archived session info.
  public init(projectID: String? = nil, archivedAt: Int64, canDelete: Bool) {
    (self.projectID, self.archivedAt, self.canDelete) = (projectID, archivedAt, canDelete)
  }
}
nonisolated enum ArchivedRetention {
  static let key = "omnigent:archived-retention-days"
  static let choices: [Int?] = [nil, 7, 30, 60, 90]
  static func days(_ stored: String?) -> Int? {
    stored.flatMap(Int.init).flatMap { $0 > 0 ? $0 : nil }
  }
  static func title(_ days: Int?) -> String { days.map { "After \($0) days" } ?? "Never" }
  static func expired(
    _ sessions: [SessionSummary], info: [String: ArchivedSessionInfo], days: Int?, now: Date
  ) -> [String] {
    guard let days, case (let span, false) = Int64(days).multipliedReportingOverflow(by: 86_400)
    else { return [] }
    let cutoff = now.unixSeconds - span
    return sessions.filter { info[$0.id].map { $0.canDelete && $0.archivedAt < cutoff } == true }
      .map(\.id)
  }
}
/// One Inbox triage item.
nonisolated public struct InboxItem: Hashable, Sendable, Identifiable {
  /// Kind of Inbox item.
  public enum Kind: Hashable, Sendable {
    case approval, question, comment, unread, suggestion, automationFailure
    var title: String {
      [
        .approval: "Approval needed", .question: "Question", .comment: "Comment",
        .suggestion: "Suggestion", .automationFailure: "Automation failed",
      ][self] ?? "Unread"
    }
  }
  /// Stable item identifier.
  public var id: String
  /// Item kind.
  public var kind: Kind
  /// Associated session id.
  public var sessionId: String
  var sessionTitle: String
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
  var waitingSince: Date?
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
  public var automationFailure: AutomationFailureRecord?
  /// Whether Mark All as Read may clear this item.
  public var canMarkInBulk: Bool {
    isUnread && kind != .approval && kind != .question && reply != .sending
  }
  /// Whether this approval or question still awaits a response.
  public var isUnresolved: Bool {
    phase == .pending
      ? (decision.map { !$0.answered } ?? (kind == .approval || kind == .question))
      : !phase.isAnswered
  }
  var canApprove: Bool {
    if !isReadOnly, isUnresolved, let decision, case .approval = decision.kind {
      phase != .resolving && !phase.isAnswered
    } else {
      false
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
  var author: String
  var path: String
  var anchor: String?
  var body: String
  /// Creates an Inbox comment.
  public init(author: String, path: String, anchor: String? = nil, body: String) {
    (self.author, self.path, self.anchor, self.body) = (author, path, anchor, body)
  }
}
/// Progress state of an inline Inbox reply.
nonisolated public enum InboxReplyPhase: Hashable, Sendable {
  case idle, sending, sent
  case failed(message: String)
}
/// Inbox filter tabs.
nonisolated public enum InboxFilter: String, Hashable, Sendable, CaseIterable, Identifiable {
  case all, unread, awaiting, advisor
  /// The filter itself.
  public var id: Self { self }
  var title: String { pick("All", "Unread", "Needs you", "Omni Advisor") }
  static func offered(advisorTab: InboxAdvisorTab, chosen: Self) -> [Self] {
    advisorTab == .shown || (advisorTab == .loading && chosen == .advisor)
      ? allCases : allCases.filter { $0 != .advisor }
  }
  static func effective(_ chosen: Self, advisorTab: InboxAdvisorTab) -> Self {
    offered(advisorTab: advisorTab, chosen: chosen).contains(chosen) ? chosen : .all
  }
}
/// Visibility state of the Omni Advisor Inbox tab.
nonisolated public enum InboxAdvisorTab: Hashable, Sendable { case hidden, loading, shown }
/// Inbox page view state.
nonisolated public struct InboxViewState: Hashable, Sendable {
  /// Items ordered newest first.
  public var items: [InboxItem]
  var now: Date?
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
  var open: (@MainActor (InboxItem) -> Void)?
  /// Open a tagged session by id.
  public var openTaggedSession: (@MainActor (String) -> Void)?
  var markRead: (@MainActor (InboxItem) -> Void)?
  /// Mark matching items as read; final flag targets the entire unsearched filter.
  public var markAllRead: (@MainActor ([InboxItem], InboxFilter, Bool) async -> Void)?
  var reply: (@MainActor (InboxItem, String) -> Void)?
  var respond: (@MainActor (DecisionCard, DecisionResponse) -> Void)?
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
  public var dismissSuggestion: (@MainActor (InboxItem, InboxDismissOption) -> Void)?
  /// Open a suggestion link.
  public var openLink: (@MainActor (InboxLinkRecord) -> Void)?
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
/// Agent-posted Inbox item backed by ``AgentInboxItemRecord``.
@dynamicMemberLookup
nonisolated public struct InboxSuggestion: Hashable, Sendable, CoreRecordWrapping {
  var record: AgentInboxItemRecord
  var sourceTitle: String
  var dismissChoices: [InboxDismissOption]
  /// Whether posted by Omni Advisor.
  public var isAdvisor: Bool
  /// Core key path for dynamic member lookup.
  public static var coreKeyPath: WritableKeyPath<Self, AgentInboxItemRecord> { \.record }
  var body: String { record.bodyMd }
  var charts: [InboxChart] { record.charts.map(InboxChart.init) }
  var actions: [String] { record.actions.map(\.label) }
  /// Creates a suggestion from a core record.
  public init(
    _ record: AgentInboxItemRecord, sourceTitle: String = "its session",
    dismissChoices: [InboxDismissOption] = inboxDismissOptions(), isAdvisor: Bool = false
  ) {
    var stored = record
    if isAdvisor { stored.kindLabel = "\(advisorName()) \u{00B7} \(record.kindLabel)" }
    (self.record, self.sourceTitle) = (stored, sourceTitle)
    (self.dismissChoices, self.isAdvisor) = (dismissChoices, isAdvisor)
  }
}
typealias InboxLink = InboxLinkRecord
typealias InboxAutomationFailure = AutomationFailureRecord
typealias InboxDismissChoice = InboxDismissOption
nonisolated extension InboxLinkRecord {
  var id: String { sessionId.map { "session:\($0)" } ?? webUrl ?? title }
  /// Target session id, if this link opens a session.
  public var sessionID: String? { sessionId }
  /// Target web URL, if this link opens a web page.
  public var url: URL? { webUrl.flatMap(URL.init) }
}
@dynamicMemberLookup
nonisolated struct InboxChart: Hashable, Sendable, Identifiable, CoreRecordWrapping {
  var record: InboxChartRecord
  static var coreKeyPath: WritableKeyPath<Self, InboxChartRecord> { \.record }
  var id: String { record.title }
  var highlight: ClosedRange<Int>? {
    guard let from = record.highlightFrom.flatMap({ record.labels.firstIndex(of: $0) }),
      let to = record.highlightTo.flatMap({ record.labels.firstIndex(of: $0) })
    else { return nil }
    return min(from, to)...max(from, to)
  }
  var markers: [Int: String] {
    Dictionary(
      record.markers.compactMap { marker in
        record.labels.firstIndex(of: marker.at).map { ($0, marker.label) }
      }, uniquingKeysWith: { _, latest in latest })
  }
  var source: String? { record.sourceLabel }
  var sourceURL: URL? { record.sourceUrl.flatMap(URL.init) }
  init(_ record: InboxChartRecord) { self.record = record }
}
nonisolated extension AutomationFailureRecord {
  /// Automation id.
  public var automationID: String { taskId }
  var name: String { taskName }
}
nonisolated extension InboxDismissOption {
  var id: InboxDismissReason { reason }
  var title: String { label }
}
/// One board of the Canvas (Main or a project).
nonisolated public struct CanvasBoard: Hashable, Sendable, Identifiable {
  /// Board id.
  public var id: String
  /// Display name.
  public var name: String
  var icon: String?
  /// Creates a Canvas board.
  public init(id: String, name: String, icon: String? = nil) {
    (self.id, self.name, self.icon) = (id, name, icon)
  }
}
/// Pull request link displayed on a Canvas card.
nonisolated public struct CanvasPullRequest: Hashable, Sendable {
  var text: String
  var url: URL
  var tooltip: String
  var accessibilityLabel: String
  /// Creates a Canvas PR link.
  public init(text: String, url: URL, tooltip: String, accessibilityLabel: String) {
    (self.text, self.url, self.tooltip) = (text, url, tooltip)
    self.accessibilityLabel = accessibilityLabel
  }
  /// Formats the card PR tooltip with stored status and age once past freshness.
  public static func tooltip(title: String, _ pullRequest: SessionRowPullRequest, now: Date)
    -> String
  {
    guard let status = pullRequest.status else { return title }
    let age =
      pullRequest.checkedAt.flatMap {
        now.timeIntervalSince($0) >= SessionRowTooltip.pullRequestFreshness
          ? ", as of \(RelativeTime.short($0, now: now)) ago" : nil
      } ?? ""
    return "\(title) (\(status.lowercased())\(age))"
  }
}
/// One session card positioned on a Canvas board.
nonisolated public struct CanvasCard: Hashable, Sendable, Identifiable {
  /// Card status badge state.
  public enum State: Hashable, Sendable {
    case needsYou, running, unread, failed, idle
    var label: String {
      [
        .needsYou: "Needs response", .running: "Running", .unread: "New messages",
        .failed: "Failed",
      ][self] ?? "Idle"
    }
    init(_ attention: SessionAttentionState) {
      self =
        [.needsYou: .needsYou, .failed: .failed, .working: .running, .unread: .unread][attention]
        ?? .idle
    }
  }
  /// Session id.
  public var id: String
  var title: String
  var state: State
  var workspace: String
  var branch: String?
  /// Pending request count.
  public var requests = 1
  /// Stored PR link, if any.
  public var pullRequest: CanvasPullRequest?
  var left: Int
  var top: Int
  /// Creates a Canvas card.
  public init(
    id: String, title: String, state: State, workspace: String, branch: String? = nil, left: Int,
    top: Int
  ) {
    (self.id, self.title, self.state, self.workspace) = (id, title, state, workspace)
    (self.branch, self.left, self.top) = (branch, left, top)
  }
}
/// Canvas page view state.
nonisolated public struct CanvasViewState: Hashable, Sendable {
  var boards: [CanvasBoard]
  var activeBoard: String
  var cards: [CanvasCard]
  /// Whether the first load is in flight.
  public var isLoading = false
  /// Whether a background refresh is in flight.
  public var isRefreshing = false
  /// Initial load failure message.
  public var loadError: String?
  /// Refresh failure message while keeping existing cards.
  public var refreshError: String?
  /// Placeholder heading when the active board is empty.
  public var emptyTitle = "No sessions"
  /// Session id open in quick view beside the board.
  public var quickViewID: String?
  /// Creates Canvas view state.
  public init(boards: [CanvasBoard], activeBoard: String, cards: [CanvasCard]) {
    (self.boards, self.activeBoard, self.cards) = (boards, activeBoard, cards)
  }
}
/// Actions for the Canvas page.
public struct CanvasActions {
  var open: (@MainActor (String) -> Void)?
  /// Select a board by id.
  public var selectBoard: (@MainActor (String) -> Void)?
  /// Move a card to `(left, top)` coordinates.
  public var move: (@MainActor (String, Int, Int) -> Void)?
  /// Reset the active board's layout.
  public var resetLayout: (@MainActor () -> Void)?
  /// Start a new session in the active board's project.
  public var newSession: (@MainActor () -> Void)?
  /// Retry loading after failure.
  public var retry: (@MainActor () -> Void)?
  /// Show or close a session in quick view beside the board.
  public var quickView: (@MainActor (String?) -> Void)?
  /// Creates Canvas actions.
  public init(open: (@MainActor (String) -> Void)? = nil) { self.open = open }
}
/// Destination or command offered by the command palette.
nonisolated public enum PaletteTarget: Hashable, Sendable {
  case focusedCommand(String)
  case pageCommand(source: UUID, id: String)
  case pullRequests
  case recentSessions(holdingDirection: Int?)
  case pickSession(String)
  case sessionCommand(source: UUID, session: String, id: String)
  case finishReview, discardReview
  case pullRequestCommand(String)
  case sidebarView(SidebarViewCommand)
  case featureOverrides, enableQuickPick, findSession, newSession, nextRequest, changes
  case switchServer, composer, toggleTerminal, inbox, automations, workflows, usage, settings
  case searchSettings, toggleSidebar, toggleInspector
  case session(String)
  case server(String)
}
/// Command palette action for managing saved sidebar views.
nonisolated public enum SidebarViewCommand: Hashable, Sendable {
  case save
  case apply(String)
  case delete(String)
}
/// One searchable entry in the command palette.
nonisolated public struct PaletteEntry: Hashable, Sendable, Identifiable {
  /// Stable result identity.
  public var id: String
  var title: String
  var detail: String
  var symbol: String
  var shortcut: String
  var isEnabled: Bool
  /// Hidden search keywords.
  public var keywords: [String]
  public var target: PaletteTarget
  /// Linked PR metadata for session rows.
  public var pullRequest: PalettePullRequest?
  /// Whether the target session is archived.
  public var archivedSession = false
  var breadcrumb: PaletteBreadcrumb?
  /// Creates a palette entry.
  public init(
    id: String, title: String, detail: String = "", symbol: String, shortcut: String = "",
    isEnabled: Bool = true, keywords: [String] = [], target: PaletteTarget,
    breadcrumb: PaletteBreadcrumb? = nil
  ) {
    (self.id, self.title, self.detail, self.symbol) = (id, title, detail, symbol)
    (self.shortcut, self.isEnabled, self.keywords) = (shortcut, isEnabled, keywords)
    (self.target, self.breadcrumb) = (target, breadcrumb)
  }
}
/// Server-backed session search results for the command palette.
nonisolated public struct PaletteSearchResults: Hashable, Sendable {
  var titles: [PaletteEntry]
  var messages: [PaletteEntry]
  var failure: String?
  /// Whether more results exist on the server.
  public var hasMore = false
  /// Creates palette search results.
  public init(titles: [PaletteEntry] = [], messages: [PaletteEntry] = [], failure: String? = nil) {
    (self.titles, self.messages, self.failure) = (titles, messages, failure)
  }
}
/// Window-local data powering the command palette.
nonisolated public struct PaletteViewState: Hashable, Sendable {
  /// Whether QuickPick mode is active.
  public var quickPickAvailable = false
  /// Whether fuzzy matching is enabled.
  public var usesFuzzySearch = true
  /// Whether the pull request page is available.
  public var showsPullRequests = false
  /// Whether Finish review is offered.
  public var canFinishReview = false
  /// Stack comparison base commands for the active PR.
  public var pullRequestCommands: [PaletteEntry] = []
  /// Whether Discard review is offered.
  public var canDiscardReview = false
  var scope: String
  var sessions: [PaletteEntry]
  /// Saved view commands for this account.
  public var sidebarViewCommands: [PaletteEntry] = []
  var servers: [PaletteEntry]
  var hasNextRequest: Bool
  /// Whether Automations is offered.
  public var showsAutomations = false
  /// Whether Workflows is offered.
  public var showsWorkflows = false
  /// Whether Usage is offered.
  public var showsUsage = false
  /// Whether Add nested agent is offered.
  public var offersNestedAgents = false
  /// Whether Terminal split shortcuts are offered.
  public var offersTerminalSplit = false
  /// Creates palette view state.
  public init(
    scope: String, sessions: [PaletteEntry], servers: [PaletteEntry] = [],
    hasNextRequest: Bool = false
  ) {
    (self.scope, self.sessions, self.servers) = (scope, sessions, servers)
    self.hasNextRequest = hasNextRequest
  }
}
/// Navigation and search callbacks for the command palette.
public struct PaletteActions {
  var perform: @MainActor (PaletteTarget) -> Void
  var search: (@MainActor (String, Int) async -> PaletteSearchResults)?
  var recent: (@MainActor (Int) async -> PaletteSearchResults?)?
  /// Creates palette actions.
  public init(
    perform: @escaping @MainActor (PaletteTarget) -> Void,
    search: (@MainActor (String, Int) async -> PaletteSearchResults)? = nil,
    recent: (@MainActor (Int) async -> PaletteSearchResults?)? = nil
  ) { (self.perform, self.search, self.recent) = (perform, search, recent) }
}
/// Sidebar navigation entry contributed by an extension.
nonisolated public struct SidebarExtensionEntry: Hashable, Sendable, Identifiable {
  /// Entry id.
  public var id: String
  var label: String
  var systemImage: String
  var destination: SidebarDestination
  /// Creates a sidebar extension entry.
  public init(id: String, label: String, icon: String?, extensionID: String, route: String) {
    (self.id, self.label) = (id, label)
    systemImage = Self.systemImage(forIcon: icon)
    destination = .extensionPage(extensionID: extensionID, route: route)
  }
  static func systemImage(forIcon icon: String?) -> String {
    [
      "dashboard": "rectangle.3.group", "panels-top-left": "sidebar.left",
      "search": "magnifyingglass",
    ][icon ?? ""] ?? "puzzlepiece.extension"
  }
}
/// Lifecycle state of a mounted extension page.
nonisolated public struct ExtensionPageState: Hashable, Sendable {
  /// Startup phase of the extension page.
  public enum Phase: Hashable, Sendable {
    case loading, activating, ready, notFound
    case failed(String)
  }
  var title: String
  /// Current startup phase.
  public var phase: Phase
  var hostPage: String?
  var mountID: String
  /// Creates extension page state.
  public init(title: String, phase: Phase, hostPage: String? = nil, mountID: String = "") {
    (self.title, self.phase, self.hostPage, self.mountID) = (title, phase, hostPage, mountID)
  }
  var failureTitle: String { "\(title) could not start" }
}
/// Host callbacks for an extension page.
public struct ExtensionPageActions {
  var retry: @MainActor () -> Void
  var themeChanged: @MainActor (Bool) -> Void
  /// Creates extension page actions.
  public init(
    retry: @escaping @MainActor () -> Void, themeChanged: @escaping @MainActor (Bool) -> Void
  ) { (self.retry, self.themeChanged) = (retry, themeChanged) }
  public static let inert = Self(retry: {}, themeChanged: { _ in })
}
