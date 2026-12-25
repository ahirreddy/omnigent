public import Foundation
public import OmnigentCoreFFI

/// A server settings pane in sidebar order.
nonisolated public enum ServerSettingsPane: String, Hashable, Sendable, CaseIterable, Identifiable {
  case account, harnesses, customAgents, mcp, integrations, sessions, advisor, git
  case importSessions, adminGeneral, members, policies, sharing, archived
  private static let info: [Self: (title: String, symbol: String)] = [
    .account: ("Account", "person.crop.circle"), .harnesses: ("Harnesses", "cpu"),
    .customAgents: ("Custom Agents", "person.crop.rectangle.stack"), .mcp: ("MCP", "powerplug"),
    .integrations: ("Sandbox Integrations", "square.grid.2x2"),
    .sessions: ("Sessions", "text.bubble"), .advisor: ("Omni Advisor", "lightbulb"),
    .git: ("Git", "arrow.triangle.branch"),
    .importSessions: ("Import Sessions", "square.and.arrow.down"),
    .adminGeneral: ("General", "gearshape.2"), .members: ("Members", "person.2"),
    .policies: ("Policies", "hand.raised"), .sharing: ("Sharing", "person.badge.plus"),
    .archived: ("Archived Sessions", "archivebox"),
  ]
  /// The pane itself.
  public var id: Self { self }
  /// Display title.
  public var title: String { Self.info[self]?.title ?? "" }
  /// SF Symbol name.
  public var systemImage: String { Self.info[self]?.symbol ?? "gearshape" }
  /// Whether this pane belongs under Admin.
  public var isAdmin: Bool { [.adminGeneral, .members, .policies, .sharing].contains(self) }
}
/// A harness row known to the server.
nonisolated public struct ServerHarness: Hashable, Sendable, Identifiable {
  /// Stable identifier.
  public var id: String
  /// Display name.
  public var name: String
  /// Harness id.
  public var harness: String
  /// Whether enabled on the server.
  public var isEnabled: Bool
  /// Optional readiness note.
  public var note: String?
  /// Creates a harness row.
  public init(id: String, name: String, harness: String, isEnabled: Bool, note: String? = nil) {
    (self.id, self.name, self.harness, self.isEnabled) = (id, name, harness, isEnabled)
    self.note = note
  }
}
/// Default policy row backed by ``DefaultPolicyRecord``.
public typealias ServerSettingRow = DefaultPolicyRecord
/// MCP registry service row backed by ``McpServiceRecord``.
public typealias MCPServiceRow = McpServiceRecord
/// Sandbox provider connection backed by ``ProviderConnectionRecord``.
public typealias ProviderConnectionRow = ProviderConnectionRecord
/// Server member backed by ``ServerMemberRecord``.
public typealias ServerMember = ServerMemberRecord
/// Built-in policy handler backed by ``PolicyRegistryEntry``.
public typealias PolicyTemplate = PolicyRegistryEntry
/// Minted invite link backed by ``MemberInvite``.
public typealias MemberInviteLink = MemberInvite
/// Server-wide sharing settings backed by ``SharingSettingsRecord``.
public typealias SharingViewState = SharingSettingsRecord
nonisolated extension DefaultPolicyRecord {
  var stableID: String { id ?? "config:\(name)" }
  /// Whether the policy is managed outside the UI.
  public var isReadOnly: Bool { fromConfig || id == nil }
  /// Display detail line (handler path or URL).
  public var detail: String { handler }
  /// Whether the policy applies to new sessions.
  public var isEnabled: Bool { enabled }
}
nonisolated extension McpServiceRecord {
  /// Display name, falling back to `id` when `title` is empty.
  public var name: String { title.isEmpty ? id : title }
  /// Description text, or empty when omitted.
  public var detail: String { description ?? "" }
  /// Whether the caller's account is connected.
  public var isConnected: Bool { connected }
}
nonisolated extension ProviderConnectionRecord {
  /// Provider identifier.
  public var id: String { provider }
  /// Whether the provider account is connected.
  public var isConnected: Bool { connected }
  /// Human-readable provider name.
  public var name: String {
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
  /// Whether the member can be removed.
  public func canRemove(accountsEnabled: Bool, currentUserID: String?) -> Bool {
    accountsEnabled && id != currentUserID
  }
}
nonisolated extension PolicyRegistryEntry {
  /// One parameter of a policy handler.
  public typealias Param = PolicyParam
  /// Handler path identifying the template.
  public var id: String { handler }
  /// Handler description.
  public var detail: String { description }
  /// Convenience initializer for unit tests.
  public init(
    id: String, name: String, detail: String, suggestedName: String, params: [PolicyParam]
  ) {
    self.init(
      handler: id, name: name, description: detail, isFactory: !params.isEmpty, params: params,
      suggestedName: suggestedName)
  }
  /// Whether this template matches a filter string.
  public func matches(_ filter: String) -> Bool {
    let query = filter.trimmingCharacters(in: .whitespaces)
    return query.isEmpty || name.localizedCaseInsensitiveContains(query)
      || description.localizedCaseInsensitiveContains(query)
  }
}
nonisolated extension PolicyParam {
  /// Parameter name.
  public var id: String { key }
  /// Parameter description.
  public var detail: String? { description }
}
nonisolated extension MemberInvite { var expiresDate: Date? { expiresAt?.unixDate } }
/// A choice in a settings menu.
nonisolated public struct SettingChoice: Hashable, Sendable, Identifiable {
  /// Wire value.
  public var id: String
  /// Display label.
  public var title: String
  /// Creates a choice.
  public init(id: String, title: String) { (self.id, self.title) = (id, title) }
}
nonisolated extension SharingSettingsRecord {
  /// Identity initializer for callers converting from the core record.
  public init(_ record: Self) { self = record }
  var modeChoices: [SettingChoice] { Self.choices(modeOptions, current: mode) }
  /// Maximum public link grant level.
  public var publicLevel: String? { publicMaxLevel }
  var publicLevelChoices: [SettingChoice] {
    Self.choices(publicMaxLevelOptions, current: publicMaxLevel)
  }
  var publicLevelEditable: Bool { publicMaxLevelEditable }
  /// Which new sessions start public.
  public var defaultPublic: String? { defaultPublicSessions }
  var defaultPublicChoices: [SettingChoice] {
    Self.choices(defaultPublicSessionsOptions, current: defaultPublicSessions)
  }
  var defaultPublicEditable: Bool { defaultPublicSessionsEditable }
  var nestedAgentDestinationChoices: [SettingChoice] {
    Self.choices(nestedAgentDestinationsOptions, current: nestedAgentDestinations)
  }
  /// Menu choices for `options`, keeping `current` listed when omitted by the server.
  public static func choices(_ options: [String], current: String?) -> [SettingChoice] {
    var values = options
    if let current, !options.contains(current) { values.insert(current, at: 0) }
    return values.map { SettingChoice(id: $0, title: title($0)) }
  }
  private static let titles = [
    "on": "Anyone can share", "read_only": "Read-only sharing",
    "restricted_read_only": "Read-only, with people on this server", "off": "Off",
    "read": "Read", "edit": "Edit", "sandbox": "Cloud sandbox sessions", "all": "All sessions",
    "current_host": "Current host only",
    "current_host_or_new_sandbox": "Current host or new sandbox",
    "any_host": "Any available host",
  ]
  /// Human-readable label for a sharing or nested-agent option value.
  public static func title(_ value: String) -> String {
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
  /// Servers to pick from.
  public var servers: [ServerChoice]
  /// Panes offered by this server and caller.
  public var panes: [ServerSettingsPane]
  /// Server harnesses.
  public var harnesses: [ServerHarness]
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
  public var sharing: SharingViewState?
  /// Loaded archived sessions.
  public var archived: [SessionSummary]
  /// Whether more archived sessions exist on the server.
  public var hasMoreArchived: Bool
  /// Hosts supporting local session import.
  public var importHosts: [SettingChoice]
  /// Harnesses supporting import.
  public var importSources: [SettingChoice]
  /// Whether the server can remove a session's worktree on archive.
  public var archiveWorktreeCleanup: Bool
  /// Whether the caller is an admin.
  public var isAdmin: Bool
  /// Whether the current pane is loading.
  public var isLoading: Bool
  /// Whether a change is in flight.
  public var isSaving: Bool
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
    policies: [DefaultPolicyRecord] = [], sharing: SharingViewState? = nil,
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
  /// Enable or disable a harness.
  public var setHarnessEnabled: (@MainActor (ServerHarness, Bool) -> Void)?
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
  /// User identifier.
  public var userID: String
  /// Whether the caller is an administrator.
  public var isAdmin: Bool
  /// Whether password change is available.
  public var canChangePassword: Bool
  /// Whether Settings offers the Admin view toggle.
  public var offersAdminView: Bool
  /// Whether Admin view is enabled.
  public var adminViewOn: Bool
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
  /// Project id filter key.
  public var projectID: String?
  /// Archive timestamp in Unix seconds.
  public var archivedAt: Int64
  /// Whether the caller owns and may delete the session.
  public var canDelete: Bool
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
    return sessions.filter {
      info[$0.id].map { $0.canDelete && $0.archivedAt < cutoff } == true
    }.map(\.id)
  }
}
/// One Inbox triage item.
nonisolated public struct InboxItem: Hashable, Sendable, Identifiable {
  /// Kind of Inbox item.
  public enum Kind: Hashable, Sendable {
    case approval, question, comment, unread, suggestion, automationFailure
    private static let titles: [Self: String] = [
      .approval: "Approval needed", .question: "Question", .comment: "Comment", .unread: "Unread",
      .suggestion: "Suggestion", .automationFailure: "Automation failed",
    ]
    /// Display label.
    public var title: String { Self.titles[self] ?? "Unread" }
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
    phase == .pending
      ? (decision.map { !$0.answered } ?? (kind == .approval || kind == .question))
      : !phase.isAnswered
  }
  var canApprove: Bool {
    guard !isReadOnly, isUnresolved, let decision, case .approval = decision.kind,
      phase != .resolving, !phase.isAnswered
    else { return false }
    return true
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
  case idle, sending, sent
  case failed(message: String)
}
/// Inbox filter tabs.
nonisolated public enum InboxFilter: String, Hashable, Sendable, CaseIterable, Identifiable {
  case all, unread, awaiting, advisor
  /// The filter itself.
  public var id: Self { self }
  /// Display title.
  public var title: String {
    self == .all
      ? "All" : self == .unread ? "Unread" : self == .awaiting ? "Needs you" : "Omni Advisor"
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
  case hidden, loading, shown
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
    (self.record, self.sourceTitle) = (stored, sourceTitle)
    (self.dismissChoices, self.isAdvisor) = (dismissChoices, isAdvisor)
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
/// One board of the Canvas (Main or a project).
nonisolated public struct CanvasBoard: Hashable, Sendable, Identifiable {
  /// Board id.
  public var id: String
  /// Display name.
  public var name: String
  /// Optional emoji icon.
  public var icon: String?
  /// Creates a Canvas board.
  public init(id: String, name: String, icon: String? = nil) {
    (self.id, self.name, self.icon) = (id, name, icon)
  }
}
/// Pull request link displayed on a Canvas card.
nonisolated public struct CanvasPullRequest: Hashable, Sendable {
  /// Formatted PR chip text.
  public var text: String
  /// PR page URL.
  public var url: URL
  /// Hover tooltip describing title, status, and freshness.
  public var tooltip: String
  /// Accessibility label for the link.
  public var accessibilityLabel: String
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
    private static let labels: [Self: String] = [
      .needsYou: "Needs response", .running: "Running", .unread: "New messages", .failed: "Failed",
      .idle: "Idle",
    ]
    private static let fromAttention: [SessionAttentionState: Self] = [
      .needsYou: .needsYou, .failed: .failed, .working: .running, .unread: .unread, .idle: .idle,
    ]
    /// Display label shown under the title.
    public var label: String { Self.labels[self] ?? "Idle" }
    /// Maps a sidebar attention state to a card badge state.
    public init(_ attention: SessionAttentionState) {
      self = Self.fromAttention[attention] ?? .idle
    }
  }
  /// Session id.
  public var id: String
  /// Session title.
  public var title: String
  /// Badge state.
  public var state: State
  /// Workspace directory label.
  public var workspace: String
  /// Optional git branch name.
  public var branch: String?
  /// Pending request count.
  public var requests = 1
  /// Stored PR link, if any.
  public var pullRequest: CanvasPullRequest?
  /// Card left edge in points.
  public var left: Int
  /// Card top edge in points.
  public var top: Int
  /// Creates a Canvas card.
  public init(
    id: String, title: String, state: State, workspace: String, branch: String? = nil,
    left: Int, top: Int
  ) {
    (self.id, self.title, self.state, self.workspace) = (id, title, state, workspace)
    (self.branch, self.left, self.top) = (branch, left, top)
  }
}
/// Canvas page view state.
nonisolated public struct CanvasViewState: Hashable, Sendable {
  /// Available boards, Main first.
  public var boards: [CanvasBoard]
  /// Active board id.
  public var activeBoard: String
  /// Cards on the active board.
  public var cards: [CanvasCard]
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
  /// Open a session by id.
  public var open: (@MainActor (String) -> Void)?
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
  /// Display title.
  public var title: String
  /// Secondary detail line.
  public var detail: String
  /// SF Symbol name.
  public var symbol: String
  /// Formatted keyboard shortcut.
  public var shortcut: String
  /// Whether the command is currently enabled.
  public var isEnabled: Bool
  /// Hidden search keywords.
  public var keywords: [String]
  /// Destination executed when chosen.
  public var target: PaletteTarget
  /// Linked PR metadata for session rows.
  public var pullRequest: PalettePullRequest?
  /// Whether the target session is archived.
  public var archivedSession = false
  /// Ancestor breadcrumb for nested sessions.
  public var breadcrumb: PaletteBreadcrumb?
  /// Creates a palette entry.
  public init(
    id: String, title: String, detail: String = "", symbol: String,
    shortcut: String = "", isEnabled: Bool = true, keywords: [String] = [],
    target: PaletteTarget, breadcrumb: PaletteBreadcrumb? = nil
  ) {
    (self.id, self.title, self.detail, self.symbol) = (id, title, detail, symbol)
    (self.shortcut, self.isEnabled, self.keywords) = (shortcut, isEnabled, keywords)
    (self.target, self.breadcrumb) = (target, breadcrumb)
  }
}
/// Server-backed session search results for the command palette.
nonisolated public struct PaletteSearchResults: Hashable, Sendable {
  /// Sessions matching by title.
  public var titles: [PaletteEntry]
  /// Sessions matching by message content.
  public var messages: [PaletteEntry]
  /// Search failure message.
  public var failure: String?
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
  /// Active server display name.
  public var scope: String
  /// Loaded sessions, newest first.
  public var sessions: [PaletteEntry]
  /// Saved view commands for this account.
  public var sidebarViewCommands: [PaletteEntry] = []
  /// Configured servers in preference order.
  public var servers: [PaletteEntry]
  /// Whether a waiting request exists for Next Request.
  public var hasNextRequest: Bool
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
  /// Execute a chosen target after dismissing the palette.
  public var perform: @MainActor (PaletteTarget) -> Void
  /// Search the server for matching sessions.
  public var search: (@MainActor (_ query: String, _ limit: Int) async -> PaletteSearchResults)?
  /// Load archive-inclusive recent sessions.
  public var recent: (@MainActor (_ limit: Int) async -> PaletteSearchResults?)?
  /// Creates palette actions.
  public init(
    perform: @escaping @MainActor (PaletteTarget) -> Void,
    search: (@MainActor (_ query: String, _ limit: Int) async -> PaletteSearchResults)? = nil,
    recent: (@MainActor (Int) async -> PaletteSearchResults?)? = nil
  ) { (self.perform, self.search, self.recent) = (perform, search, recent) }
}
/// Sidebar navigation entry contributed by an extension.
nonisolated public struct SidebarExtensionEntry: Hashable, Sendable, Identifiable {
  /// Entry id.
  public var id: String
  /// Display label.
  public var label: String
  /// SF Symbol name.
  public var systemImage: String
  /// Target destination.
  public var destination: SidebarDestination
  /// Creates a sidebar extension entry.
  public init(id: String, label: String, icon: String?, extensionID: String, route: String) {
    (self.id, self.label) = (id, label)
    systemImage = Self.systemImage(forIcon: icon)
    destination = .extensionPage(extensionID: extensionID, route: route)
  }
  private static let iconSymbols = [
    "dashboard": "rectangle.3.group", "panels-top-left": "sidebar.left",
    "search": "magnifyingglass",
  ]
  /// Maps web extension icon names to SF Symbols.
  public static func systemImage(forIcon icon: String?) -> String {
    icon.flatMap { iconSymbols[$0] } ?? "puzzlepiece.extension"
  }
}
/// Lifecycle state of a mounted extension page.
nonisolated public struct ExtensionPageState: Hashable, Sendable {
  /// Startup phase of the extension page.
  public enum Phase: Hashable, Sendable {
    case loading, activating, ready
    case failed(String)
    case notFound
  }
  /// Page display title.
  public var title: String
  /// Current startup phase.
  public var phase: Phase
  /// Native host HTML framing the bundle once loaded.
  public var hostPage: String?
  /// Mount token changing on each retry.
  public var mountID: String
  /// Creates extension page state.
  public init(title: String, phase: Phase, hostPage: String? = nil, mountID: String = "") {
    (self.title, self.phase, self.hostPage, self.mountID) = (title, phase, hostPage, mountID)
  }
  /// Failure card heading.
  public var failureTitle: String { "\(title) could not start" }
}
/// Host callbacks for an extension page.
public struct ExtensionPageActions {
  /// Retry loading after failure.
  public var retry: @MainActor () -> Void
  /// Notify the page when dark mode changes.
  public var themeChanged: @MainActor (Bool) -> Void
  /// Creates extension page actions.
  public init(
    retry: @escaping @MainActor () -> Void, themeChanged: @escaping @MainActor (Bool) -> Void
  ) { (self.retry, self.themeChanged) = (retry, themeChanged) }
  /// No-op actions for previews and tests.
  public static let inert = Self(retry: {}, themeChanged: { _ in })
}
