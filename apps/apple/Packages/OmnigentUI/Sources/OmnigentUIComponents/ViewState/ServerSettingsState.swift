public import Foundation

/// A server settings pane in sidebar order.
nonisolated public enum ServerSettingsPane: String, Hashable, Sendable, CaseIterable, Identifiable {
  case account, harnesses, customAgents, mcp, integrations, sessions, advisor, git
  case importSessions, adminGeneral, members, policies, sharing, archived
  /// The pane itself.
  public var id: Self { self }
  /// Display title.
  public var title: String {
    pick("Account", "Harnesses", "Custom Agents", "MCP", "Sandbox Integrations", "Sessions", "Omni Advisor", "Git", "Import Sessions", "General", "Members", "Policies", "Sharing", "Archived Sessions")
  }
  var systemImage: String {
    pick("person.crop.circle", "cpu", "person.crop.rectangle.stack", "powerplug", "square.grid.2x2", "text.bubble", "lightbulb", "arrow.triangle.branch", "square.and.arrow.down", "gearshape.2", "person.2", "hand.raised", "person.badge.plus", "archivebox")
  }
  var isAdmin: Bool { [.adminGeneral, .members, .policies, .sharing].contains(self) }
}
/// Server settings view state loaded per pane.
nonisolated public struct ServerSettingsViewState: Hashable, Sendable {
  var (servers, panes): ([ServerChoice], [ServerSettingsPane])
  var (archiveWorktreeCleanup, isLoading, isSaving): (Bool, Bool, Bool)
  /// Load or save error message.
  public var errorMessage: String?
  /// Signed-in account summary for the Account pane.
  public var account: ServerAccountState?
  /// Caller's session title instructions state.
  public var titleInstructions: TitleInstructionsState = .loading
  /// Omni Advisor settings state, when offered.
  public var advisor: AdvisorViewState?
  /// Creates server settings state.
  public init(
    servers: [ServerChoice], panes: [ServerSettingsPane] = ServerSettingsPane.allCases,
    archiveWorktreeCleanup: Bool = false, isLoading: Bool = false, isSaving: Bool = false,
    errorMessage: String? = nil
  ) {
    (self.servers, self.panes, self.archiveWorktreeCleanup) = (servers, panes, archiveWorktreeCleanup)
    (self.isLoading, self.isSaving, self.errorMessage) = (isLoading, isSaving, errorMessage)
  }
}
/// Server settings actions; `nil` hides or disables the corresponding control.
public struct ServerSettingsActions {
  /// Load data for the shown pane.
  public var load: (@MainActor (ServerSettingsPane) -> Void)?
  /// Load available panes for the server.
  public var loadServer: (@MainActor () -> Void)?
  /// Change the caller's password.
  public var changePassword: (@MainActor (String, String) async -> Bool)?
  /// Sign out of the server.
  public var signOut: (@MainActor () -> Void)?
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
  var (userID, isAdmin, canChangePassword, offersAdminView, adminViewOn): (String, Bool, Bool, Bool, Bool)
  /// Creates account state.
  public init(userID: String, isAdmin: Bool = false, canChangePassword: Bool = false, offersAdminView: Bool = false, adminViewOn: Bool = true) {
    (self.userID, self.isAdmin, self.canChangePassword, self.offersAdminView, self.adminViewOn) = (userID, isAdmin, canChangePassword, offersAdminView, adminViewOn)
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
  var (title, detail, symbol, shortcut, isEnabled): (String, String, String, String, Bool)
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
    isEnabled: Bool = true, keywords: [String] = [], target: PaletteTarget, breadcrumb: PaletteBreadcrumb? = nil
  ) {
    (self.id, self.title, self.detail, self.symbol, self.shortcut) = (id, title, detail, symbol, shortcut)
    (self.isEnabled, self.keywords, self.target, self.breadcrumb) = (isEnabled, keywords, target, breadcrumb)
  }
}
/// Server-backed session search results for the command palette.
nonisolated public struct PaletteSearchResults: Hashable, Sendable {
  var (titles, messages, failure): ([PaletteEntry], [PaletteEntry], String?)
  /// Whether more results exist on the server.
  public var hasMore = false
  /// Creates palette search results.
  public init(titles: [PaletteEntry] = [], messages: [PaletteEntry] = [], failure: String? = nil) { (self.titles, self.messages, self.failure) = (titles, messages, failure) }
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
  var (scope, sessions): (String, [PaletteEntry])
  /// Saved view commands for this account.
  public var sidebarViewCommands: [PaletteEntry] = []
  var (servers, hasNextRequest): ([PaletteEntry], Bool)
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
  public init(scope: String, sessions: [PaletteEntry], servers: [PaletteEntry] = [], hasNextRequest: Bool = false) {
    (self.scope, self.sessions, self.servers, self.hasNextRequest) = (scope, sessions, servers, hasNextRequest)
  }
}
/// Navigation and search callbacks for the command palette.
public struct PaletteActions {
  var perform: @MainActor (PaletteTarget) -> Void
  var search: (@MainActor (String, Int) async -> PaletteSearchResults)?
  var recent: (@MainActor (Int) async -> PaletteSearchResults?)?
  /// Creates palette actions.
  public init(perform: @escaping @MainActor (PaletteTarget) -> Void, search: (@MainActor (String, Int) async -> PaletteSearchResults)? = nil, recent: (@MainActor (Int) async -> PaletteSearchResults?)? = nil) {
    (self.perform, self.search, self.recent) = (perform, search, recent)
  }
}
/// Sidebar navigation entry contributed by an extension.
nonisolated public struct SidebarExtensionEntry: Hashable, Sendable, Identifiable {
  /// Entry id.
  public var id: String
  var (label, systemImage, destination): (String, String, SidebarDestination)
  /// Creates a sidebar extension entry.
  public init(id: String, label: String, icon: String?, extensionID: String, route: String) {
    (self.id, self.label, systemImage, destination) = (id, label, Self.systemImage(forIcon: icon), .extensionPage(extensionID: extensionID, route: route))
  }
  static func systemImage(forIcon icon: String?) -> String {
    ["dashboard": "rectangle.3.group", "panels-top-left": "sidebar.left", "search": "magnifyingglass"][icon ?? ""] ?? "puzzlepiece.extension"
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
  var (hostPage, mountID): (String?, String)
  /// Creates extension page state.
  public init(title: String, phase: Phase, hostPage: String? = nil, mountID: String = "") { (self.title, self.phase, self.hostPage, self.mountID) = (title, phase, hostPage, mountID) }
  var failureTitle: String { "\(title) could not start" }
}
/// Host callbacks for an extension page.
public struct ExtensionPageActions {
  var (retry, themeChanged): (@MainActor () -> Void, @MainActor (Bool) -> Void)
  /// Creates extension page actions.
  public init(retry: @escaping @MainActor () -> Void, themeChanged: @escaping @MainActor (Bool) -> Void) { (self.retry, self.themeChanged) = (retry, themeChanged) }
  public static let inert = Self(retry: {}, themeChanged: { _ in })
}
