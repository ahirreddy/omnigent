public import Foundation
public import OmnigentCoreFFI

/// A server settings pane, in sidebar order.
nonisolated public enum ServerSettingsPane: String, Hashable, Sendable, CaseIterable, Identifiable {
  /// Account: change password.
  case account
  /// Harnesses.
  case harnesses
  /// Custom agents: yours and the server's.
  case customAgents
  /// MCP registry services.
  case mcp
  /// Sandbox integrations (provider accounts).
  case integrations
  /// Sessions: the caller's title instructions.
  case sessions
  /// Omni Advisor: the caller's switch.
  case advisor
  /// Git: worktree defaults.
  case git
  /// Import local sessions from a host.
  case importSessions
  /// Admin › General: where nested agents may start (admin, or a single-user owner).
  case adminGeneral
  /// Members (admin).
  case members
  /// Policies (admin).
  case policies
  /// Sharing (admin).
  case sharing
  /// Archived sessions.
  case archived

  /// The pane itself.
  public var id: Self { self }

  /// The title.
  public var title: String {
    switch self {
    case .account: "Account"
    case .harnesses: "Harnesses"
    case .customAgents: "Custom Agents"
    case .mcp: "MCP"
    case .integrations: "Sandbox Integrations"
    case .sessions: "Sessions"
    case .advisor: "Omni Advisor"
    case .git: "Git"
    case .importSessions: "Import Sessions"
    case .members: "Members"
    case .policies: "Policies"
    case .sharing: "Sharing"
    case .adminGeneral: "General"
    case .archived: "Archived Sessions"
    }
  }

  /// The SF Symbol.
  public var systemImage: String {
    switch self {
    case .account: "person.crop.circle"
    case .harnesses: "cpu"
    case .customAgents: "person.crop.rectangle.stack"
    case .mcp: "powerplug"
    case .integrations: "square.grid.2x2"
    case .sessions: "text.bubble"
    case .advisor: "lightbulb"
    case .git: "arrow.triangle.branch"
    case .importSessions: "square.and.arrow.down"
    case .members: "person.2"
    case .policies: "hand.raised"
    case .sharing: "person.badge.plus"
    case .adminGeneral: "gearshape.2"
    case .archived: "archivebox"
    }
  }

  /// Admin panes are grouped under Admin.
  public var isAdmin: Bool { [.adminGeneral, .members, .policies, .sharing].contains(self) }
}

/// A harness the server knows.
nonisolated public struct ServerHarness: Hashable, Sendable, Identifiable {
  /// Id.
  public var id: String
  /// Name.
  public var name: String
  /// Harness id.
  public var harness: String
  /// Configured on the server.
  public var isEnabled: Bool
  /// A readiness note, for example "Needs sign-in on 1 host".
  public var note: String?

  /// Creates a harness row.
  public init(id: String, name: String, harness: String, isEnabled: Bool, note: String? = nil) {
    self.id = id
    self.name = name
    self.harness = harness
    self.isEnabled = isEnabled
    self.note = note
  }
}

/// A default policy row backed directly by ``DefaultPolicyRecord``.
public typealias ServerSettingRow = DefaultPolicyRecord

nonisolated extension DefaultPolicyRecord {
  /// Stable row identity, synthesizing one for config-file policies that omit a server id.
  public var stableID: String { id ?? "config:\(name)" }
  /// Managed elsewhere (config file or missing id): shown, not changed.
  public var isReadOnly: Bool { fromConfig || id == nil }
  /// Display detail line (handler path or URL).
  public var detail: String { handler }
  /// Whether the policy applies to new sessions.
  public var isEnabled: Bool { enabled }

  /// Convenience initializer for previews and unit tests.
  public init(
    id: String, name: String, detail: String = "", isEnabled: Bool = true, isReadOnly: Bool = false
  ) {
    self.init(id: id, name: name, handler: detail, enabled: isEnabled, fromConfig: isReadOnly)
  }
}

/// An MCP registry service row backed directly by ``McpServiceRecord``.
public typealias MCPServiceRow = McpServiceRecord

nonisolated extension McpServiceRecord {
  /// Display name, falling back to `id` when `title` is empty.
  public var name: String { title.isEmpty ? id : title }
  /// Description text, or empty when omitted.
  public var detail: String { description ?? "" }
  /// Whether the caller's account is connected.
  public var isConnected: Bool { connected }

  /// Convenience initializer for previews and unit tests.
  public init(
    id: String, name: String, detail: String = "", isConnected: Bool, tools: [String] = [],
    acceptsToken: Bool = false, canDisconnect: Bool = false, connectsInBrowser: Bool = false
  ) {
    self.init(
      id: id, title: name, description: detail.isEmpty ? nil : detail, connected: isConnected,
      tools: tools, acceptsToken: acceptsToken, canDisconnect: canDisconnect,
      connectsInBrowser: connectsInBrowser)
  }
}

/// A sandbox provider connection backed directly by ``ProviderConnectionRecord``.
public typealias ProviderConnectionRow = ProviderConnectionRecord

nonisolated extension ProviderConnectionRecord {
  /// Provider identifier.
  public var id: String { provider }
  /// Human-readable provider name.
  public var name: String {
    switch provider {
    case "github": "GitHub"
    case "databricks": "Databricks"
    default: provider
    }
  }
  /// Whether the provider account is connected.
  public var isConnected: Bool { connected }

  /// Convenience initializer for previews and unit tests.
  public init(id: String, name: String = "", isConnected: Bool, account: String? = nil) {
    self.init(provider: id, connected: isConnected, account: account)
  }
}

/// A server member backed directly by ``ServerMemberRecord``.
public typealias ServerMember = ServerMemberRecord

nonisolated extension ServerMemberRecord {
  /// Relative timestamp description for when the member last signed in.
  public func lastSignedInDetail(now: Date = .now) -> String {
    lastLoginAt.map {
      let date = Date(timeIntervalSince1970: TimeInterval($0))
      let formatter = RelativeDateTimeFormatter()
      formatter.dateTimeStyle = .named
      return "Last signed in \(formatter.localizedString(for: date, relativeTo: now))"
    } ?? "Never signed in"
  }

  /// Whether the member's password can be reset given the server's account mode.
  public func canResetPassword(accountsEnabled: Bool) -> Bool {
    accountsEnabled && hasPassword
  }

  /// Whether the member can be removed given the server's account mode and signed-in caller.
  public func canRemove(accountsEnabled: Bool, currentUserID: String?) -> Bool {
    accountsEnabled && id != currentUserID
  }

  /// Convenience initializer for previews and unit tests.
  public init(
    id: String, detail: String = "", isAdmin: Bool, canResetPassword: Bool = false,
    canRemove: Bool = false
  ) {
    self.init(
      id: id, isAdmin: isAdmin, createdAt: nil, lastLoginAt: nil, hasPassword: canResetPassword)
  }
}

/// A built-in policy handler backed directly by ``PolicyRegistryEntry``.
public typealias PolicyTemplate = PolicyRegistryEntry

nonisolated extension PolicyRegistryEntry {
  /// One parameter of a policy handler.
  public typealias Param = PolicyParam
  /// How a policy parameter is edited.
  public typealias ParamKind = PolicyParamKind

  /// The handler path identifying the template.
  public var id: String { handler }
  /// What the handler does.
  public var detail: String { description }

  /// Convenience initializer for unit tests.
  public init(
    id: String, name: String, detail: String, suggestedName: String, params: [PolicyParam]
  ) {
    self.init(
      handler: id, name: name, description: detail, isFactory: !params.isEmpty, params: params,
      suggestedName: suggestedName)
  }

  /// Whether it matches a filter, by name or description.
  public func matches(_ filter: String) -> Bool {
    let query = filter.trimmingCharacters(in: .whitespaces)
    return query.isEmpty || name.localizedCaseInsensitiveContains(query)
      || description.localizedCaseInsensitiveContains(query)
  }
}

nonisolated extension PolicyParam {
  /// The parameter name.
  public var id: String { key }
  /// What the parameter does.
  public var detail: String? { description }

  /// Convenience initializer for unit tests.
  public init(
    id: String, kind: PolicyParamKind, detail: String? = nil, defaultValue: String = "",
    options: [String] = []
  ) {
    self.init(
      key: id, kind: kind, description: detail, defaultValue: defaultValue, options: options,
      required: false)
  }
}

/// A minted invite link backed directly by ``MemberInvite``.
public typealias MemberInviteLink = MemberInvite

nonisolated extension MemberInvite {
  /// When the invite expires, as a `Date`.
  public var expiresDate: Date? {
    expiresAt.map { Date(timeIntervalSince1970: TimeInterval($0)) }
  }

  /// Convenience initializer for unit tests.
  public init(url: String, expiresAt: Date? = nil) {
    self.init(
      url: url, expiresAt: expiresAt.map { Int64($0.timeIntervalSince1970) }, isAdmin: false)
  }
}

/// A choice in a settings menu.
nonisolated public struct SettingChoice: Hashable, Sendable, Identifiable {
  /// The value sent to the server.
  public var id: String
  /// The label.
  public var title: String

  /// Creates a choice.
  public init(id: String, title: String) {
    self.id = id
    self.title = title
  }
}

/// Server-wide sharing, backed directly by ``SharingSettingsRecord``.
nonisolated public struct SharingViewState: Hashable, Sendable {
  /// Underlying core sharing settings record.
  public var record: SharingSettingsRecord

  /// Who can share sessions.
  public var mode: String { record.mode }
  /// Mode menu choices.
  public var modeChoices: [SettingChoice] { Self.choices(record.modeOptions, current: record.mode) }
  /// The mode can be changed.
  public var modeEditable: Bool { record.modeEditable }
  /// Public links may be granted.
  public var publicSharing: Bool { record.publicSharing }
  /// Public sharing can be changed.
  public var publicSharingEditable: Bool { record.publicSharingEditable }
  /// What a public link grants; `nil` when the server does not say.
  public var publicLevel: String? { record.publicMaxLevel }
  /// Public level menu choices.
  public var publicLevelChoices: [SettingChoice] {
    Self.choices(record.publicMaxLevelOptions, current: record.publicMaxLevel)
  }
  /// The public level can be changed.
  public var publicLevelEditable: Bool { record.publicMaxLevelEditable }
  /// Which new sessions start public; `nil` when the server does not say.
  public var defaultPublic: String? { record.defaultPublicSessions }
  /// Default public menu choices.
  public var defaultPublicChoices: [SettingChoice] {
    Self.choices(record.defaultPublicSessionsOptions, current: record.defaultPublicSessions)
  }
  /// The default can be changed.
  public var defaultPublicEditable: Bool { record.defaultPublicSessionsEditable }
  /// Where a nested agent may start; `nil` on a server that predates the setting.
  public var nestedAgentDestinations: String? { record.nestedAgentDestinations }
  /// Destination menu choices.
  public var nestedAgentDestinationChoices: [SettingChoice] {
    Self.choices(record.nestedAgentDestinationsOptions, current: record.nestedAgentDestinations)
  }
  /// The destinations can be changed.
  public var nestedAgentDestinationsEditable: Bool { record.nestedAgentDestinationsEditable }

  /// Wraps a server sharing settings record.
  public init(_ record: SharingSettingsRecord) {
    self.record = record
  }

  /// Convenience initializer for previews and unit tests.
  public init(
    mode: String, modeChoices: [SettingChoice], modeEditable: Bool, publicSharing: Bool,
    publicSharingEditable: Bool, publicLevel: String? = nil,
    publicLevelChoices: [SettingChoice] = [], publicLevelEditable: Bool = false,
    defaultPublic: String? = nil, defaultPublicChoices: [SettingChoice] = [],
    defaultPublicEditable: Bool = false, nestedAgentDestinations: String? = nil,
    nestedAgentDestinationChoices: [SettingChoice] = [],
    nestedAgentDestinationsEditable: Bool = false
  ) {
    self.record = SharingSettingsRecord(
      mode: mode, modeEditable: modeEditable, modeOptions: modeChoices.map(\.id),
      publicSharing: publicSharing, publicSharingEditable: publicSharingEditable,
      publicMaxLevel: publicLevel, publicMaxLevelEditable: publicLevelEditable,
      publicMaxLevelOptions: publicLevelChoices.map(\.id), defaultPublicSessions: defaultPublic,
      defaultPublicSessionsEditable: defaultPublicEditable,
      defaultPublicSessionsOptions: defaultPublicChoices.map(\.id),
      nestedAgentDestinations: nestedAgentDestinations,
      nestedAgentDestinationsEditable: nestedAgentDestinationsEditable,
      nestedAgentDestinationsOptions: nestedAgentDestinationChoices.map(\.id))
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

/// One sharing change.
nonisolated public enum SharingChange: Hashable, Sendable {
  /// Who can share sessions.
  case mode(String)
  /// Allow or stop public links.
  case publicSharing(Bool)
  /// What a public link grants.
  case publicLevel(String)
  /// Which new sessions start public.
  case defaultPublic(String)
  /// Where nested agents may start.
  case nestedAgentDestinations(String)
}

// MARK: - ServerSettingsViewState

/// Server settings: one server's administration, loaded per pane.
nonisolated public struct ServerSettingsViewState: Hashable, Sendable {
  /// Servers to pick from.
  public var servers: [ServerChoice]
  /// The panes this server and caller offer, in order.
  public var panes: [ServerSettingsPane]
  /// Harnesses.
  public var harnesses: [ServerHarness]
  /// MCP registry services.
  public var mcpServices: [McpServiceRecord]
  /// Provider accounts.
  public var connections: [ProviderConnectionRecord]
  /// Members.
  public var members: [ServerMemberRecord]
  /// Default policies.
  public var policies: [DefaultPolicyRecord]
  /// Handlers a default policy can be added from.
  public var policyTemplates: [PolicyRegistryEntry] = []
  /// Sharing; `nil` until loaded.
  public var sharing: SharingViewState?
  /// Archived sessions loaded so far.
  public var archived: [SessionSummary]
  /// More archived sessions are on the server.
  public var hasMoreArchived: Bool
  /// Hosts that can import their local sessions.
  public var importHosts: [SettingChoice]
  /// Harnesses to import from.
  public var importSources: [SettingChoice]
  /// The server can remove a session's worktree on archive.
  public var archiveWorktreeCleanup: Bool
  /// The caller is an admin.
  public var isAdmin: Bool
  /// The current pane is loading.
  public var isLoading: Bool
  /// A change is in flight.
  public var isSaving: Bool
  /// A load or save error, never swallowed.
  public var errorMessage: String?
  /// Who the caller is signed in as, for the Account pane.
  public var account: ServerAccountState?
  /// Per archived session (by id): its project, archive time and whether it can be deleted.
  public var archivedInfo: [String: ArchivedSessionInfo] = [:]
  /// Projects with archived sessions, including memberships beyond the displayed pages.
  public var archivedProjects: [SettingChoice] = []
  /// Selected server-side archive filter.
  public var selectedArchiveProject: String?
  /// Restarts discovery after a successful archive mutation.
  public var archiveProjectRevision = 0
  /// A failed archive project scan may be retried independently of reading sessions.
  public var archiveProjectFailure: String?
  /// The caller's title instructions, for the Sessions pane.
  public var titleInstructions: TitleInstructionsState = .loading
  /// Omni Advisor, where the server offers it.
  public var advisor: AdvisorViewState?

  /// Creates settings state.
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
    self.servers = servers
    self.panes = panes
    self.harnesses = harnesses
    self.mcpServices = mcpServices
    self.connections = connections
    self.members = members
    self.policies = policies
    self.sharing = sharing
    self.archived = archived
    self.hasMoreArchived = hasMoreArchived
    self.importHosts = importHosts
    self.importSources = importSources
    self.archiveWorktreeCleanup = archiveWorktreeCleanup
    self.isAdmin = isAdmin
    self.isLoading = isLoading
    self.isSaving = isSaving
    self.errorMessage = errorMessage
  }
}

/// Server settings actions; `nil` makes the control read-only or hides it.
public struct ServerSettingsActions {
  /// A pane was shown: load its data.
  public var load: (@MainActor (ServerSettingsPane) -> Void)?
  /// The pane list was shown (iPhone and iPad): load which panes the server offers.
  public var loadServer: (@MainActor () -> Void)?
  /// Enable or disable a harness.
  public var setHarnessEnabled: (@MainActor (ServerHarness, Bool) -> Void)?
  /// Connect an MCP service with a personal token; returns whether it connected.
  public var connectMCP: (@MainActor (McpServiceRecord, String) async -> Bool)?
  /// Disconnect the caller's MCP account.
  public var disconnectMCP: (@MainActor (McpServiceRecord) -> Void)?
  /// Check an MCP service; returns a one-line result, or `nil` on failure.
  public var testMCP: (@MainActor (McpServiceRecord) async -> String?)?
  /// Connect in the browser (OAuth and provider accounts, which need the web's sign-in).
  public var openInBrowser: (@MainActor (ServerSettingsPane) -> Void)?
  /// Disconnect a provider account.
  public var disconnectProvider: (@MainActor (ProviderConnectionRecord) -> Void)?
  /// Import sessions (host, source, limit, and a harness session id for one session); returns a
  /// one-line tally, or `nil` on failure.
  public var importSessions: (@MainActor (String, String, Int, String?) async -> String?)?
  /// Change the caller's password (current, new); returns whether it changed.
  public var changePassword: (@MainActor (String, String) async -> Bool)?
  /// Sign out of the server.
  public var signOut: (@MainActor () -> Void)?
  /// Open a session in a window (after Unarchive).
  public var openSession: (@MainActor (String) -> Void)?
  /// Reset a member's password; returns the new one, shown once.
  public var resetPassword: (@MainActor (ServerMemberRecord) async -> String?)?
  /// Remove a member.
  public var removeMember: (@MainActor (ServerMemberRecord) -> Void)?
  /// Mint an invite link (as an admin or not); `nil` on failure. `nil` hides Invite.
  public var invite: (@MainActor (Bool) async -> MemberInvite?)?
  /// Add a default policy (template, name, parameter values); returns whether it was added.
  public var addPolicy: (@MainActor (PolicyRegistryEntry, String, [String: String]) async -> Bool)?
  /// Enable or disable a policy.
  public var setPolicyEnabled: (@MainActor (DefaultPolicyRecord, Bool) -> Void)?
  /// Delete a policy.
  public var deletePolicy: (@MainActor (DefaultPolicyRecord) -> Void)?
  /// Change sharing.
  public var changeSharing: (@MainActor (SharingChange) -> Void)?
  /// Unarchive sessions.
  public var unarchive: (@MainActor ([String]) -> Void)?
  /// Delete sessions.
  public var delete: (@MainActor ([String]) -> Void)?
  /// Loads the index while the archive pane is mounted.
  public var discoverArchivedProjects: (@MainActor () async -> Void)?
  /// Chooses the project for subsequent archive pages, or all projects.
  public var selectArchiveProject: (@MainActor (SettingChoice?) -> Void)?
  /// Load more archived sessions.
  public var loadMoreArchived: (@MainActor () -> Void)?
  /// Save the caller's title instructions (`nil` clears them); returns whether they saved.
  public var saveTitleInstructions: (@MainActor (String?) async -> Bool)?
  /// Omni Advisor's switches, prompt and Run now.
  public var advisor = AdvisorActions()
  /// Turn the admin view on or off; the connection reconnects with it.
  public var setAdminView: (@MainActor (Bool) -> Void)?

  /// Creates actions; every one is optional.
  public init() {}
}

// MARK: - ServerSettingsAccountState

/// Who the caller is signed in as, for the Account pane.
nonisolated public struct ServerAccountState: Hashable, Sendable {
  /// The user id (a username or email).
  public var userID: String
  /// An administrator.
  public var isAdmin: Bool
  /// Password accounts: the caller can change their password here (an SSO password lives with
  /// the identity provider).
  public var canChangePassword: Bool
  /// Settings offers the Admin view switch.
  public var offersAdminView: Bool
  /// The admin view is on.
  public var adminViewOn: Bool

  /// Creates the account.
  /// - Parameters:
  ///   - userID: The user id.
  ///   - isAdmin: An administrator.
  ///   - canChangePassword: Password accounts.
  ///   - offersAdminView: Settings offers the Admin view switch.
  ///   - adminViewOn: The admin view is on.
  public init(
    userID: String, isAdmin: Bool = false, canChangePassword: Bool = false,
    offersAdminView: Bool = false, adminViewOn: Bool = true
  ) {
    self.userID = userID
    self.isAdmin = isAdmin
    self.canChangePassword = canChangePassword
    self.offersAdminView = offersAdminView
    self.adminViewOn = adminViewOn
  }
}

/// What the Archived pane knows about an archived session beyond its summary.
nonisolated public struct ArchivedSessionInfo: Hashable, Sendable {
  /// The project it is filed in (``ServerSettingsViewState/archivedProjects`` ids).
  public var projectID: String?
  /// When it was archived, Unix seconds (its last change when the server does not say).
  public var archivedAt: Int64
  /// The caller owns it, so may delete it.
  public var canDelete: Bool

  /// Creates the facts.
  /// - Parameters:
  ///   - projectID: Its project.
  ///   - archivedAt: When it was archived.
  ///   - canDelete: The caller owns it.
  public init(projectID: String? = nil, archivedAt: Int64, canDelete: Bool) {
    self.projectID = projectID
    self.archivedAt = archivedAt
    self.canDelete = canDelete
  }
}

/// How long archived sessions stay before the Archived pane marks them expired: the web's
/// `omnigent:archived-retention-days` (whole days as text; absent for never).
nonisolated public enum ArchivedRetention {
  /// The device-local key.
  public static let key = "omnigent:archived-retention-days"
  /// The choices, `nil` for never.
  public static let choices: [Int?] = [nil, 7, 30, 60, 90]

  /// The stored days, or `nil` for never (also for a value the web would not write).
  /// - Parameter stored: The stored text.
  /// - Returns: Whole days, at least one.
  public static func days(_ stored: String?) -> Int? {
    guard let stored, let days = Int(stored), days > 0 else { return nil }
    return days
  }

  /// The choice's label.
  /// - Parameter days: Days, or `nil` for never.
  /// - Returns: The label.
  public static func title(_ days: Int?) -> String {
    days.map { "After \($0) days" } ?? "Never"
  }

  /// The sessions past `days` the caller may delete, in list order.
  /// - Parameters:
  ///   - sessions: Archived sessions.
  ///   - info: Their facts; a session without any is never expired.
  ///   - days: The retention, or `nil` for never.
  ///   - now: The current time.
  /// - Returns: Their ids.
  public static func expired(
    _ sessions: [SessionSummary], info: [String: ArchivedSessionInfo], days: Int?, now: Date
  ) -> [String] {
    guard let days else { return [] }
    // A stored value too large to be a time span keeps everything, as "never" does.
    let (span, overflowed) = Int64(days).multipliedReportingOverflow(by: 86_400)
    guard !overflowed else { return [] }
    let cutoff = Int64(now.timeIntervalSince1970) - span
    return sessions.compactMap { session in
      guard let facts = info[session.id], facts.canDelete, facts.archivedAt < cutoff else {
        return nil
      }
      return session.id
    }
  }
}
