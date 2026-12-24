import Foundation
public import OmnigentCoreFFI

/// A server settings pane in sidebar order.
nonisolated public enum ServerSettingsPane: String, Hashable, Sendable, CaseIterable, Identifiable {
  case account
  case harnesses
  case customAgents
  case mcp
  case integrations
  case sessions
  case advisor
  case git
  case importSessions
  case adminGeneral
  case members
  case policies
  case sharing
  case archived
  /// The pane itself.
  public var id: Self { self }
  /// Display title.
  public var title: String { metadata.title }
  /// SF Symbol name.
  public var systemImage: String { metadata.symbol }
  /// Whether this pane belongs under Admin.
  public var isAdmin: Bool { [.adminGeneral, .members, .policies, .sharing].contains(self) }
  private var metadata: (title: String, symbol: String) {
    switch self {
    case .account: ("Account", "person.crop.circle")
    case .harnesses: ("Harnesses", "cpu")
    case .customAgents: ("Custom Agents", "person.crop.rectangle.stack")
    case .mcp: ("MCP", "powerplug")
    case .integrations: ("Sandbox Integrations", "square.grid.2x2")
    case .sessions: ("Sessions", "text.bubble")
    case .advisor: ("Omni Advisor", "lightbulb")
    case .git: ("Git", "arrow.triangle.branch")
    case .importSessions: ("Import Sessions", "square.and.arrow.down")
    case .adminGeneral: ("General", "gearshape.2")
    case .members: ("Members", "person.2")
    case .policies: ("Policies", "hand.raised")
    case .sharing: ("Sharing", "person.badge.plus")
    case .archived: ("Archived Sessions", "archivebox")
    }
  }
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
    switch provider {
    case "github": "GitHub"
    case "databricks": "Databricks"
    default: provider
    }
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
nonisolated extension MemberInvite {
  var expiresDate: Date? { expiresAt?.unixDate }
}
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

// MARK: - ServerSettingsViewState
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
    (self.hasMoreArchived, self.importHosts) = (hasMoreArchived, importHosts)
    (self.importSources, self.archiveWorktreeCleanup) = (importSources, archiveWorktreeCleanup)
    (self.isAdmin, self.isLoading, self.isSaving) = (isAdmin, isLoading, isSaving)
    self.errorMessage = errorMessage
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

// MARK: - ServerSettingsAccountState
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
    guard let days else { return [] }
    let (span, overflowed) = Int64(days).multipliedReportingOverflow(by: 86_400)
    guard !overflowed else { return [] }
    let cutoff = now.unixSeconds - span
    return sessions.compactMap { session in
      guard let facts = info[session.id], facts.canDelete, facts.archivedAt < cutoff else {
        return nil
      }
      return session.id
    }
  }
}
