import Foundation
public import OmnigentAuthUI
public import OmnigentCoreFFI

/// Sidebar "Group by" option.
nonisolated public enum SessionGrouping: String, Hashable, Sendable, CaseIterable, Codable {
  case `default`
  case status
  case harness
  case created
  case updated
  /// Menu display title.
  public var title: String {
    switch self {
    case .default: "Default"
    case .status: "Status"
    case .harness: "Harness"
    case .created: "Created"
    case .updated: "Updated"
    }
  }
}
/// Sidebar "Sort by" option.
nonisolated public enum SessionSort: String, Hashable, Sendable, CaseIterable, Codable {
  case updated
  case created
  /// Menu display title.
  public var title: String { self == .updated ? "Updated" : "Created" }
}
/// Optional metadata fields shown under a sidebar session title.
nonisolated public enum SessionRowDetail: String, Hashable, Sendable, CaseIterable, Codable {
  case project
  case updated
  case environment
  case repo
  case branch
  /// Menu display title.
  public var title: String {
    switch self {
    case .project: "Project"
    case .updated: "Updated"
    case .environment: "Environment"
    case .repo: "Repo"
    case .branch: "Branch"
    }
  }
}
/// Persisted sidebar filter and display preferences.
nonisolated public struct SessionDisplayOptions: Hashable, Sendable, Codable {
  /// Session visibility scope.
  public var show: SessionShowScope
  /// Section grouping mode.
  public var groupBy: SessionGrouping
  /// Primary sort field.
  public var sortBy: SessionSort
  /// Enabled row detail fields.
  public var details: Set<SessionRowDetail>
  /// Creates display options.
  public init(
    show: SessionShowScope = .all, groupBy: SessionGrouping = .default,
    sortBy: SessionSort = .updated, details: Set<SessionRowDetail> = [.updated]
  ) { (self.show, self.groupBy, self.sortBy, self.details) = (show, groupBy, sortBy, details) }
}
/// Sidebar row metadata not carried directly on ``SessionSummary``.
nonisolated public struct SessionRowInfo: Hashable, Sendable {
  /// Harness id for grouping and tooltips.
  public var harness: String?
  /// Environment display label (host name or sandbox).
  public var environment: String?
  /// Repository name.
  public var repo: String?
  /// Git branch name.
  public var branch: String?
  /// Creation time in Unix seconds.
  public var createdAt: Int64?
  /// Whether shared with the viewer by another user.
  public var isShared: Bool
  /// Whether owner identity and owner-level permission are unknown.
  public var ownerIsUnknown = false
  /// Whether this session has an unsent draft.
  public var hasDraft: Bool
  /// Whether the runner or host is disconnected.
  public var isDisconnected: Bool
  /// Tooltip label for the disconnected mark.
  public var disconnectedLabel = "Disconnected"
  /// Current session goal.
  public var goal: ComposerGoal?
  /// Whether background tasks are running while the turn is idle.
  public var backgroundOnly = false
  /// First-class project id.
  public var projectID: String?
  /// Legacy project label.
  public var projectLabel: String?
  /// Creator display name for hover tooltips.
  public var createdBy: String?
  /// Creator session id, if spawned by an agent.
  public var creatorSessionID: String?
  /// Whether this session runs on a bound host.
  public var runsOnHost = false
  /// Whether the session's managed sandbox is alive.
  public var hasLiveSandbox = false
  /// Whether the session's managed sandbox is asleep or offline.
  public var isSandboxOff = false
  /// Server-stored PR summary for row tooltips.
  public var pullRequest: SessionRowPullRequest?
  /// Whether PR sync has completed for this session.
  public var pullRequestsSynced = false
  /// Creates sidebar row info.
  public init(
    harness: String? = nil, environment: String? = nil, repo: String? = nil, branch: String? = nil,
    createdAt: Int64? = nil, isShared: Bool = false, hasDraft: Bool = false,
    isDisconnected: Bool = false
  ) {
    (self.harness, self.environment, self.repo) = (harness, environment, repo)
    (self.branch, self.createdAt, self.isShared) = (branch, createdAt, isShared)
    (self.hasDraft, self.isDisconnected) = (hasDraft, isDisconnected)
  }
}
/// Complete sidebar view state (navigation, filters, projects, servers, account).
nonisolated public struct SidebarViewState: Hashable, Sendable {
  /// Core-ordered session list state.
  public var list: SessionListViewState
  /// Saved views for this account on this device.
  public var savedViews: [SidebarSavedView] = []
  /// Active sidebar filters.
  public var savedFilters = SidebarSessionFilters()
  /// Extra row metadata keyed by session id.
  public var rowInfo: [String: SessionRowInfo]
  /// Project folders.
  public var projects: [SessionProject]
  /// First-class projects indexed by id for row labels.
  public var projectsByID: [String: SessionProject] = [:]
  /// Saved desktop grids in creation order.
  public var grids: [SidebarGrid] = []
  /// Server/account scope for session-row drags.
  public var gridAccount: String?
  /// Session ids visible in the active grid.
  public var gridSessions: Set<String> = []
  var filingProjects: [SessionProject] { projects.filter { !$0.isPlaceholder } }
  /// Inbox badge count.
  public var inboxCount: Int
  /// Whether the server offers Canvas.
  public var showsCanvas: Bool
  /// Whether the server offers Automations.
  public var showsAutomations = false
  /// Whether the server offers Workflows.
  public var showsWorkflows = false
  /// Whether the server offers Usage.
  public var showsUsage = false
  /// Extension navigation entries.
  public var extensionEntries: [SidebarExtensionEntry] = []
  /// Display menu choices.
  public var display: SessionDisplayOptions
  /// Active quick filter (Running or Needs you).
  public var quickFilter: SessionFilter?
  /// Available servers to switch between.
  public var servers: [ServerChoice]
  /// Active server id.
  public var currentServerID: String?
  /// Transient undo banner, if any.
  public var undo: UndoBanner?
  /// Maximum pinned sessions cap.
  public var pinLimit: Int
  /// Project sort mode; `nil` until loaded.
  public var projectSort: ProjectSort?
  /// Whether the Display menu offers the Shared scope.
  public var showsSharedScope = true
  /// Main list and project folder paging state.
  public var paging = SidebarPaging()
  /// Signed-in account footer; `nil` hides the footer.
  public var account: SignedInAccount?
  /// Per-group session sort preferences.
  public var groupSorts = SessionGroupSorts()
  /// Account key scoping navigation disclosures.
  public var disclosureAccount: String?
  /// Opaque keys of collapsed session families.
  public var collapsedFamilies: Set<String> = []
  /// Project folder id hosting an open New session composer.
  public var composingFolderID: String?
  /// Run choices for creating a project from a repository.
  public var projectRunChoices: [ProjectRunChoice] = []
  /// Provisional nested-agent draft rows mapped to source session ids.
  public var nestedDrafts: [String: String] = [:]
  /// Saved-list offline or refreshing banner.
  public var savedListNotice: SidebarSavedListNotice?
  /// Error shown when offered server pages failed to load.
  public var pagesFailure: String?
  /// Whether clicking a project opens its project board.
  public var projectBoards = false
  /// Creates sidebar view state.
  public init(
    list: SessionListViewState, rowInfo: [String: SessionRowInfo] = [:],
    projects: [SessionProject] = [], inboxCount: Int = 0, showsCanvas: Bool = true,
    display: SessionDisplayOptions = SessionDisplayOptions(), quickFilter: SessionFilter? = nil,
    servers: [ServerChoice] = [], currentServerID: String? = nil, undo: UndoBanner? = nil,
    pinLimit: Int = 30
  ) {
    (self.list, self.rowInfo, self.projects) = (list, rowInfo, projects)
    (self.inboxCount, self.showsCanvas, self.display) = (inboxCount, showsCanvas, display)
    (self.quickFilter, self.servers) = (quickFilter, servers)
    (self.currentServerID, self.undo, self.pinLimit) = (currentServerID, undo, pinLimit)
  }
  var currentServer: ServerChoice? { servers.first { $0.id == currentServerID } }
  var pinnedCount: Int { list.sessions.count { $0.isPinned && !$0.isNestedMember } }
  /// Active sort for `group`.
  public func sort(of group: SessionGroup) -> SessionGroupSort {
    groupSorts.sort(of: group, listSort: display.sortBy)
  }
  /// Snapshot row content for `session` when not using ``SidebarLive``.
  public func rowContent(_ session: SessionSummary) -> SidebarRowContent {
    SidebarRowContent(
      session: session, info: rowInfo[session.id] ?? SessionRowInfo(),
      isUnread: list.unreadIds.contains(session.id), requests: list.attentionCounts[session.id])
  }
  /// Snapshot top-row badge counts.
  public var counts: SidebarCounts {
    SidebarCounts(inbox: inboxCount, filters: list.filterCounts)
  }
}
/// Sidebar actions; `nil` hides or disables the corresponding item.
public struct SidebarActions {
  /// Saved view and filter management actions.
  public var savedViews: SidebarSavedViewActions?
  /// Session row and menu actions.
  public var sessions: SessionListActions
  /// Delete a saved desktop grid by id.
  public var deleteGrid: (@MainActor (String) -> Void)?
  /// Lookup for agent-created session creator titles.
  public var creatorLookup: SessionCreatorLookup?
  /// Update display options.
  public var setDisplay: (@MainActor (SessionDisplayOptions) -> Void)?
  /// Set or clear the quick filter.
  public var setQuickFilter: (@MainActor (SessionFilter?) -> Void)?
  /// Switch window to another server.
  public var switchServer: (@MainActor (ServerChoice) -> Void)?
  /// Open Connect to Server flow.
  public var addServer: (@MainActor () -> Void)?
  /// Open server settings.
  public var openServerSettings: (@MainActor () -> Void)?
  /// Undo the active banner's mutation.
  public var undo: (@MainActor (UndoBanner) -> Void)?
  /// Dismiss the undo banner.
  public var dismissUndo: (@MainActor () -> Void)?
  /// Switch to archived sessions.
  public var viewArchived: (@MainActor () -> Void)?
  /// Create a project with name, optional emoji icon, and optional session to file.
  public var createProject: (@MainActor (String, String?, SessionSummary?) -> Void)?
  /// Rename a project and update its optional emoji icon.
  public var renameProject: (@MainActor (SessionProject, String, String?) -> Void)?
  /// Mute or unmute sessions in a project.
  public var setProjectMuted: (@MainActor (SessionProject, Bool) -> Void)?
  /// Delete a project (archiving its sessions).
  public var deleteProject: (@MainActor (SessionProject) -> Void)?
  /// Repository-backed project creation actions.
  public var repositoryProjects = ProjectCreationActions()
  /// Bulk archive or restore multiple sessions.
  public var setArchivedMany: (@MainActor ([SessionSummary], Bool) -> Void)?
  /// Bulk move multiple sessions into or out of a project.
  public var moveMany: (@MainActor ([SessionSummary], SessionProject?) -> Void)?
  /// Validates whether selected sessions can move together as a batch.
  public var canMoveTogether: @MainActor ([SessionSummary]) -> Bool = SidebarFamilies
    .canMoveTogether
  /// Execute a session drag-and-drop action.
  public var dropSession: (@MainActor (SessionSummary, SidebarDropAction) -> Void)?
  /// Persist a new manual project order.
  public var reorderProjects: (@MainActor ([SessionProject]) -> Void)?
  /// Start a new session inside a project.
  public var newSessionInProject: (@MainActor (SessionProject) -> Void)?
  /// Open a project's settings sheet.
  public var openProjectSettings: (@MainActor (SessionProject) -> Void)?
  /// Change project list sorting mode.
  public var setProjectSort: (@MainActor (ProjectSort) -> Void)?
  /// Choose a group's session sort mode.
  public var setGroupSort: (@MainActor (SessionGroup, SessionGroupSort) -> Void)?
  /// Persist custom session ordering for a group.
  public var reorderGroup: (@MainActor (SessionGroup, [String]) -> Void)?
  /// Sign out of the active server.
  public var signOut: (@MainActor () -> Void)?
  /// Load the next page of main list sessions.
  public var loadMoreSessions: (@MainActor () -> Void)?
  /// Load a project folder's first or next page.
  public var loadProjectPage: (@MainActor (SessionProject) -> Void)?
  /// Notify which project folders are expanded for prefetching.
  public var setOpenProjects: (@MainActor (Set<String>) -> Void)?
  /// Live row and badge readers isolating redraws per row.
  public var live: SidebarLive?
  /// Collapse or expand a session family by key.
  public var setFamilyCollapsed: (@MainActor (String, Bool) -> Void)?
  /// Retry reading offered server pages.
  public var retryPages: (@MainActor () -> Void)?
  /// Creates sidebar actions.
  public init(
    sessions: SessionListActions, setDisplay: (@MainActor (SessionDisplayOptions) -> Void)? = nil,
    setQuickFilter: (@MainActor (SessionFilter?) -> Void)? = nil,
    switchServer: (@MainActor (ServerChoice) -> Void)? = nil,
    addServer: (@MainActor () -> Void)? = nil, openServerSettings: (@MainActor () -> Void)? = nil,
    undo: (@MainActor (UndoBanner) -> Void)? = nil, dismissUndo: (@MainActor () -> Void)? = nil,
    viewArchived: (@MainActor () -> Void)? = nil
  ) {
    (self.sessions, self.setDisplay, self.setQuickFilter) = (sessions, setDisplay, setQuickFilter)
    (self.switchServer, self.addServer) = (switchServer, addServer)
    (self.openServerSettings, self.undo) = (openServerSettings, undo)
    (self.dismissUndo, self.viewArchived) = (dismissUndo, viewArchived)
  }
}

// MARK: - SidebarChromeState
/// Server entry available in the multi-server switcher.
nonisolated public struct ServerChoice: Hashable, Sendable, Identifiable {
  /// Normalized origin id.
  public var id: String
  /// Display name.
  public var name: String
  /// Server URL string.
  public var url: String
  /// Whether currently signed in or reachable.
  public var isConnected: Bool
  /// Whether provisioned by the user's organization.
  public var isOrganization: Bool
  /// Creates a server choice.
  public init(
    id: String, name: String, url: String, isConnected: Bool = true, isOrganization: Bool = false
  ) {
    (self.id, self.name, self.url, self.isConnected) = (id, name, url, isConnected)
    self.isOrganization = isOrganization
  }
}
/// Transient undo toast banner for pin, archive, or view deletion.
nonisolated public struct UndoBanner: Hashable, Sendable, Identifiable {
  /// Undoable action kind.
  public enum Kind: Hashable, Sendable {
    case unpinned
    case pinned
    case archived(count: Int)
    case deletedView(String)
  }
  /// Stable identifier.
  public var id: String
  /// Action kind.
  public var kind: Kind
  /// Optional caveat displayed below the message.
  public var note: String?
  /// Creates an undo banner.
  public init(id: String, kind: Kind, note: String? = nil) {
    (self.id, self.kind, self.note) = (id, kind, note)
  }
  /// Display message text.
  public var message: String {
    switch kind {
    case .deletedView(let name): "Deleted view “\(name)”"
    case .unpinned: "Unpinned session"
    case .pinned: "Pinned session"
    case .archived(let count): count == 1 ? "Archived 1 session" : "Archived \(count) sessions"
    }
  }
}

// MARK: - SidebarDestination
/// Selected sidebar destination displayed in the detail column.
nonisolated public enum SidebarDestination: Hashable, Sendable {
  case newSession
  case inbox
  case canvas
  case automations
  case workflows
  case usage
  case extensionPage(extensionID: String, route: String)
  case project(String)
  case grid(String)
  case session(String)
  case nestedSession(sourceID: String)
  /// Selected session id, if destination is `.session`.
  public var sessionID: String? {
    if case .session(let id) = self { return id }
    return nil
  }
  /// Selected project folder id, if destination is `.project`.
  public var projectID: String? {
    if case .project(let id) = self { return id }
    return nil
  }
}

// MARK: - SidebarLive
/// Live content rendered for a single sidebar session row.
nonisolated public struct SidebarRowContent: Hashable, Sendable {
  /// Session summary with attention state.
  public var session: SessionSummary
  /// Extra row metadata.
  public var info: SessionRowInfo
  /// Whether the session has unseen activity.
  public var isUnread: Bool
  /// Pending decision count when needing user response.
  public var requests: Int?
  /// Creates row content.
  public init(
    session: SessionSummary, info: SessionRowInfo = SessionRowInfo(), isUnread: Bool = false,
    requests: Int? = nil
  ) {
    (self.session, self.info, self.isUnread, self.requests) = (session, info, isUnread, requests)
  }
}
/// Top-row sidebar badge counts.
nonisolated public struct SidebarCounts: Hashable, Sendable {
  /// Inbox item count.
  public var inbox: Int
  /// Whether the true inbox count may exceed ``inbox``.
  public var inboxIsAtLeast = false
  /// Counts per quick filter.
  public var filters: [SessionFilter: Int]
  /// Creates sidebar counts.
  public init(inbox: Int = 0, inboxIsAtLeast: Bool = false, filters: [SessionFilter: Int] = [:]) {
    (self.inbox, self.inboxIsAtLeast, self.filters) = (inbox, inboxIsAtLeast, filters)
  }
  /// Formatted Inbox badge string (e.g. `"3"`, `"3+"`), or `nil` when zero.
  public var inboxBadge: String? {
    guard inbox > 0 || inboxIsAtLeast else { return nil }
    return (inbox > 0 ? "\(inbox)" : "") + (inboxIsAtLeast ? "+" : "")
  }
}
/// Live readers isolating per-row and badge observation from full sidebar rebuilds.
public struct SidebarLive {
  private final class RowSource {}
  private(set) var rowSource: AnyObject
  /// Read one session's live row content, or `nil` if removed.
  public var row: @MainActor (_ sessionID: String, _ showsDraft: Bool) -> SidebarRowContent? {
    didSet { rowSource = RowSource() }
  }
  /// Read live top-row counts.
  public var counts: @MainActor () -> SidebarCounts
  private var readInboxBadge: (@MainActor () -> String?)?
  private var readFilterCount: (@MainActor (SessionFilter) -> Int?)?
  /// Creates live sidebar readers.
  public init(
    rowSource: AnyObject? = nil,
    row: @escaping @MainActor (_ sessionID: String, _ showsDraft: Bool) -> SidebarRowContent?,
    counts: @escaping @MainActor () -> SidebarCounts,
    inboxBadge: (@MainActor () -> String?)? = nil,
    filterCount: (@MainActor (SessionFilter) -> Int?)? = nil
  ) {
    self.rowSource = rowSource ?? RowSource()
    (self.row, self.counts) = (row, counts)
    readInboxBadge = inboxBadge
    readFilterCount = filterCount
  }
  @MainActor func inboxBadge() -> String? { readInboxBadge?() ?? counts().inboxBadge }
  @MainActor func filterCount(_ filter: SessionFilter) -> Int? {
    if let readFilterCount { return readFilterCount(filter) }
    return counts().filters[filter]
  }
}
/// Snapshot of sidebar section titles and row ordering used to detect structural rearrangements.
nonisolated public struct SidebarArrangement: Equatable, Sendable {
  private var titles: [String]
  private var rows: [[String]]
  /// Captures the visible section titles and row ids of `state`.
  public init(_ state: SidebarViewState) {
    let index = SidebarFamilies.Index(state.list.sessions)
    let sections = SidebarSections.sections(state, index: index)
    titles = sections.map(\.title)
    rows =
      sections.map { $0.sessions.map(\.id) }
      + state.projects.map { SidebarSections.sessions(of: $0, in: state, index: index).map(\.id) }
  }
}

// MARK: - SidebarPaging
/// Pagination state for the main session list and individual project folders.
nonisolated public struct SidebarPaging: Hashable, Sendable {
  /// Whether more main-list sessions exist on the server.
  public var hasMore: Bool
  /// Total sessions fetched so far.
  public var loadedCount = 0
  /// Whether a main-list page is loading.
  public var isLoading: Bool
  /// Project folder ids whose first page has loaded.
  public var loadedProjects: Set<String>
  /// Project folder ids with more pages on the server.
  public var projectsWithMore: Set<String>
  /// Project folder ids currently loading a page.
  public var loadingProjects: Set<String>
  /// Creates paging state.
  public init(
    hasMore: Bool = false, isLoading: Bool = false, loadedProjects: Set<String> = [],
    projectsWithMore: Set<String> = [], loadingProjects: Set<String> = []
  ) {
    (self.hasMore, self.isLoading, self.loadedProjects) = (hasMore, isLoading, loadedProjects)
    (self.projectsWithMore, self.loadingProjects) = (projectsWithMore, loadingProjects)
  }
}
nonisolated enum ProjectFolderPaging {
  static let pageSize = 10
  static let all = Int.max
  static func visibleCount(count: Int, shown: Int, selectedIndex: Int?) -> Int {
    var limit = max(shown, pageSize)
    if let selectedIndex, selectedIndex >= limit {
      limit += ((selectedIndex + 1 - limit + pageSize - 1) / pageSize) * pageSize
    }
    return min(count, limit)
  }
}
nonisolated enum ProjectShowAll {
  static let key = "omnigent:sidebar-show-all-projects"
  static func shows(
    _ projectID: String, account: String? = nil, in defaults: UserDefaults = .standard
  ) -> Bool { ids(account: account, in: defaults).contains(projectID) }
  static func shown(
    _ projectID: String, account: String? = nil, in defaults: UserDefaults = .standard
  ) -> Int { shows(projectID, account: account, in: defaults) ? ProjectFolderPaging.all : 0 }
  static func set(
    _ projectID: String, _ isOn: Bool, account: String? = nil, in defaults: UserDefaults = .standard
  ) {
    var ids = ids(account: account, in: defaults)
    if isOn { ids.insert(projectID) } else { ids.remove(projectID) }
    defaults.set(
      ids.sorted().joined(separator: "\n"),
      forKey: SidebarNavigationOrder.scoped(key, account: account))
  }
  private static func ids(account: String?, in defaults: UserDefaults) -> Set<String> {
    Set(
      (defaults.string(forKey: SidebarNavigationOrder.scoped(key, account: account)) ?? "").split(
        separator: "\n"
      ).map(String.init))
  }
}
