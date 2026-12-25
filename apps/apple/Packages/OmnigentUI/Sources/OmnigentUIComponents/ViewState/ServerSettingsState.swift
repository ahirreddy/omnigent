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
