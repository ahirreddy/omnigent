public import Foundation
public import OmnigentAuthUI
public import OmnigentCoreFFI

/// Sidebar "Group by" option.
nonisolated public enum SessionGrouping: String, Hashable, Sendable, CaseIterable, Codable {
  case `default`
  case status, harness, created, updated
  private static let titles: [Self: String] = [
    .default: "Default", .status: "Status", .harness: "Harness", .created: "Created",
    .updated: "Updated",
  ]
  /// Menu display title.
  public var title: String { Self.titles[self] ?? "Default" }
}
/// Sidebar "Sort by" option.
nonisolated public enum SessionSort: String, Hashable, Sendable, CaseIterable, Codable {
  case updated, created
  /// Menu display title.
  public var title: String { self == .updated ? "Updated" : "Created" }
}
/// Optional metadata fields shown under a sidebar session title.
nonisolated public enum SessionRowDetail: String, Hashable, Sendable, CaseIterable, Codable {
  case project, updated, environment, repo, branch
  private static let titles: [Self: String] = [
    .project: "Project", .updated: "Updated", .environment: "Environment", .repo: "Repo",
    .branch: "Branch",
  ]
  /// Menu display title.
  public var title: String { Self.titles[self] ?? "Updated" }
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
  public var counts: SidebarCounts { SidebarCounts(inbox: inboxCount, filters: list.filterCounts) }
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
    case unpinned, pinned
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
/// Selected sidebar destination displayed in the detail column.
nonisolated public enum SidebarDestination: Hashable, Sendable {
  case newSession, inbox, canvas, automations, workflows, usage
  case extensionPage(extensionID: String, route: String)
  case project(String)
  case grid(String)
  case session(String)
  case nestedSession(sourceID: String)
  /// Selected session id, if destination is `.session`.
  public var sessionID: String? { if case .session(let id) = self { id } else { nil } }
  /// Selected project folder id, if destination is `.project`.
  public var projectID: String? { if case .project(let id) = self { id } else { nil } }
}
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
    counts: @escaping @MainActor () -> SidebarCounts, inboxBadge: (@MainActor () -> String?)? = nil,
    filterCount: (@MainActor (SessionFilter) -> Int?)? = nil
  ) {
    (self.rowSource, self.row, self.counts) = (rowSource ?? RowSource(), row, counts)
    (readInboxBadge, readFilterCount) = (inboxBadge, filterCount)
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
/// Status displayed for a session in the list.
public typealias SessionListStatus = OmnigentCoreFFI.SessionListStatus
/// Session list filter.
public typealias SessionFilter = OmnigentCoreFFI.SessionFilter
/// Urgency-ordered attention state for a session.
public typealias SessionAttentionState = OmnigentCoreFFI.AttentionState
/// Nested-agent family metadata for a session.
public typealias SessionFamilyInfo = OmnigentCoreFFI.SessionFamily
nonisolated extension OmnigentCoreFFI.SessionListStatus: @retroactive CaseIterable {
  /// All session list statuses.
  public static let allCases: [Self] = [.idle, .running, .needsResponse]
  /// Stable string key matching the wire status name.
  public var rawValue: String {
    self == .idle ? "idle" : self == .running ? "running" : "needsResponse"
  }
}
/// One session row backed by ``OmnigentCoreFFI/SessionSummary`` plus attention and mute flags.
@dynamicMemberLookup
nonisolated public struct SessionSummary: Hashable, Sendable, Identifiable, CoreRecordWrapping {
  /// Core session summary record.
  public var record: OmnigentCoreFFI.SessionSummary
  /// Derived attention state.
  public var attention: SessionAttentionState
  /// Whether this session inherits mute from its project.
  public var isMutedByProject = false
  /// Core key path for dynamic member lookup.
  public static var coreKeyPath: WritableKeyPath<Self, OmnigentCoreFFI.SessionSummary> { \.record }
  /// Session id.
  public var id: String {
    get { record.id }
    set { record.id = newValue }
  }
  /// Automation whose runs start from a copy of this session.
  public var automationSourceID: String? {
    get { record.automationSourceId }
    set { record.automationSourceId = newValue }
  }
  /// Wraps a core summary with default attention (no read state).
  public init(_ record: OmnigentCoreFFI.SessionSummary) {
    self.init(record, attention: sessionAttention(session: record, isUnread: false))
  }
  /// Wraps a core summary with shared attention state.
  public init(_ record: OmnigentCoreFFI.SessionSummary, attention: OmnigentCoreFFI.SessionAttention)
  {
    self.record = record
    self.attention = attention.state
  }
  /// Creates a session summary.
  public init(
    id: String, title: String, preview: String = "", status: SessionListStatus = .idle,
    isReadOnly: Bool = false, updatedAt: Int64 = 0, workspace: String = "",
    agentName: String = "", isPinned: Bool = false, isArchived: Bool = false,
    permissionLevel: Int64? = nil, failureMessage: String? = nil, canRename: Bool = true,
    canPin: Bool = true, canArchive: Bool = true, attention: SessionAttentionState? = nil,
    canStop: Bool = false, isNestedMember: Bool = false, family: SessionFamilyInfo? = nil
  ) {
    record = OmnigentCoreFFI.SessionSummary(
      id: id, title: title, preview: preview, status: status, isReadOnly: isReadOnly,
      updatedAt: updatedAt, workspace: workspace, agentName: agentName, isPinned: isPinned,
      isArchived: isArchived, permissionLevel: permissionLevel, failureMessage: failureMessage,
      canRename: canRename, canPin: canPin, canArchive: canArchive, canStop: canStop,
      family: family, isNestedMember: isNestedMember)
    self.attention = attention ?? SessionAttentionState(status: status, failure: failureMessage)
  }
  var updatedDate: Date { record.updatedAt.unixDate }
  var nestedUnder: String? { record.isNestedMember ? record.family?.representativeID : nil }
  var orderKey: String { record.family?.id ?? record.id }
}
nonisolated extension OmnigentCoreFFI.SessionFilter: @retroactive CaseIterable,
  @retroactive Identifiable
{
  /// All session filters.
  public static let allCases: [Self] = [.all, .running, .needsResponse, .archived]
  private static let info: [Self: (raw: String, title: String, symbol: String)] = [
    .all: ("all", "All sessions", "tray.full"),
    .running: ("running", "Running", "circle.dotted.circle"),
    .needsResponse: ("needsResponse", "Needs you", "hand.raised"),
    .archived: ("archived", "Archived", "archivebox"),
  ]
  /// Identity initializer for callers converting from the core record.
  public init(_ filter: Self) { self = filter }
  /// The filter itself.
  public var id: Self { self }
  /// Stable wire filter name.
  public var rawValue: String { Self.info[self]?.raw ?? "all" }
  /// Display title.
  public var title: String { Self.info[self]?.title ?? "All sessions" }
  /// SF Symbol for the filter.
  public var systemImage: String { Self.info[self]?.symbol ?? "tray.full" }
}
/// Load phase of a session list.
nonisolated public enum SessionListPhase: Hashable, Sendable {
  case loaded, loading
  case failed(message: String)
}
/// Session list state rendered by the sidebar.
nonisolated public struct SessionListViewState: Hashable, Sendable {
  /// Ordered sessions.
  public var sessions: [SessionSummary]
  /// Active filter.
  public var filter: SessionFilter
  /// Unread session ids.
  public var unreadIds: Set<String>
  /// Pending decision counts keyed by session id.
  public var attentionCounts: [String: Int]
  /// Badge counts per filter.
  public var filterCounts: [SessionFilter: Int]
  /// Load phase.
  public var phase: SessionListPhase
  /// Reference "now" for date grouping; `nil` uses current time.
  public var now: Date?
  /// Creates session list view state.
  public init(
    sessions: [SessionSummary], filter: SessionFilter = .all, unreadIds: Set<String> = [],
    attentionCounts: [String: Int] = [:], filterCounts: [SessionFilter: Int] = [:],
    phase: SessionListPhase = .loaded, now: Date? = nil
  ) {
    (self.attentionCounts, self.filterCounts, self.filter) = (attentionCounts, filterCounts, filter)
    (self.sessions, self.unreadIds, self.phase, self.now) = (sessions, unreadIds, phase, now)
  }
}
/// Session list actions; `nil` hides or disables the corresponding control.
public struct SessionListActions {
  /// Pin or unpin a session.
  public var setPinned: (@MainActor (SessionSummary, Bool) -> Void)?
  /// Archive or restore a session.
  public var setArchived: (@MainActor (SessionSummary, Bool) -> Void)?
  /// Rename a session.
  public var rename: (@MainActor (SessionSummary, String) -> Void)?
  /// Mark a session read or unread.
  public var setUnread: (@MainActor (SessionSummary, Bool) -> Void)?
  /// Mute or unmute a session for the caller.
  public var setMuted: (@MainActor (SessionSummary, Bool) -> Void)?
  /// Query live unread state for a session id.
  public var isUnread: (@MainActor (String) -> Bool)?
  /// Query whether a muted session has unseen activity.
  public var hasUnseenWhileMuted: (@MainActor (String) -> Bool)?
  /// Open the Share sheet.
  public var share: (@MainActor (SessionSummary) -> Void)?
  /// Reason Share shows disabled, if any.
  public var shareUnavailableReason: String?
  /// Fork (clone) a session.
  public var fork: (@MainActor (SessionSummary) -> Void)?
  /// Reason Fork shows disabled for a session, if any.
  public var forkUnavailableReason: (@MainActor (SessionSummary) -> String?)?
  /// Open a new automation starting from a copy of the session.
  public var createAutomation: (@MainActor (SessionSummary) -> Void)?
  /// Whether a session can source a new automation.
  public var offersCreateAutomation: (@MainActor (SessionSummary) -> Bool)?
  /// Move a session to a project, or remove it (`nil`).
  public var moveToProject: (@MainActor (SessionSummary, SessionProject?) -> Void)?
  /// Move a session into or out of (`nil`) another session's nest.
  public var moveToNest: (@MainActor (SessionSummary, SessionSummary?) -> Void)?
  /// Whether sessions can join another nest.
  public var canJoinNests = false
  /// Open the Nests picker's server search.
  public var searchNests: (@MainActor (SessionSummary) -> Void)?
  /// Stop a running session.
  public var stop: (@MainActor (SessionSummary) -> Void)?
  /// Delete a session after confirmation.
  public var delete: (@MainActor (SessionSummary) -> Void)?
  /// Whether deleting a source session also deletes dependent automations.
  public var deletesSourceAutomations = false
  /// Delete a session, optionally removing its worktree branch.
  public var deleteWithBranch: (@MainActor (SessionSummary, _ deleteBranch: Bool) -> Void)?
  /// Leave a shared session after confirmation.
  public var leave: (@MainActor (SessionSummary) -> Void)?
  /// Saved grid targets for row menus.
  public var gridTargets: [SidebarGrid] = []
  /// Resolve current window grid cells when a row menu opens.
  public var gridTargetsForMenu: (@MainActor () -> [SidebarGrid])?
  /// Split a session beside a visible grid cell.
  public var openInGrid: (@MainActor (String, String, TabPaneEdge) -> Void)?
  /// Open a session in a new window.
  public var openInNewWindow: (@MainActor (SessionSummary) -> Void)?
  /// Open a session beside the selected tab in a split.
  public var openInSplit: (@MainActor (SessionSummary) -> Void)?
  /// Shareable web link for Copy Link.
  public var webURL: (@MainActor (SessionSummary) -> URL?)?
  /// Start a new session.
  public var newSession: (@MainActor () -> Void)?
  /// Open the Add nested agent composer beside a session.
  public var addNestedAgent: (@MainActor (SessionSummary) -> Void)?
  /// Delete a provisional nested-agent draft row.
  public var deleteNestedDraft: (@MainActor (SessionSummary) -> Void)?
  /// Retry loading after failure.
  public var retry: (@MainActor () -> Void)?
  /// Creates session list actions.
  public init(
    setPinned: (@MainActor (SessionSummary, Bool) -> Void)? = nil,
    setArchived: (@MainActor (SessionSummary, Bool) -> Void)? = nil,
    rename: (@MainActor (SessionSummary, String) -> Void)? = nil,
    setUnread: (@MainActor (SessionSummary, Bool) -> Void)? = nil,
    share: (@MainActor (SessionSummary) -> Void)? = nil,
    fork: (@MainActor (SessionSummary) -> Void)? = nil,
    moveToProject: (@MainActor (SessionSummary, SessionProject?) -> Void)? = nil,
    stop: (@MainActor (SessionSummary) -> Void)? = nil,
    delete: (@MainActor (SessionSummary) -> Void)? = nil,
    leave: (@MainActor (SessionSummary) -> Void)? = nil,
    openInNewWindow: (@MainActor (SessionSummary) -> Void)? = nil,
    webURL: (@MainActor (SessionSummary) -> URL?)? = nil,
    newSession: (@MainActor () -> Void)? = nil, retry: (@MainActor () -> Void)? = nil
  ) {
    (self.openInNewWindow, self.moveToProject, self.share) = (openInNewWindow, moveToProject, share)
    (self.setPinned, self.setArchived, self.newSession) = (setPinned, setArchived, newSession)
    (self.setUnread, self.rename, self.delete, self.webURL) = (setUnread, rename, delete, webURL)
    (self.fork, self.stop, self.leave, self.retry) = (fork, stop, leave, retry)
  }
}
/// Ordering mode for a sidebar group (Pinned or a project).
nonisolated public enum SessionGroupSort: String, Hashable, Sendable, CaseIterable, Codable {
  case recent, name, created, custom
  /// Menu display title.
  public var title: String {
    self == .recent
      ? "Recent activity" : self == .name ? "Name" : self == .created ? "Date created" : "Custom"
  }
}
/// Sidebar group with independent session sorting.
nonisolated public enum SessionGroup: Hashable, Sendable {
  case pinned
  case project(String)
  /// Persistence key for this group's sort and custom order.
  public var key: String { if case .project(let id) = self { "project:\(id)" } else { "pinned" } }
}
/// Per-group sort selection and per-project custom session order persisted per server.
nonisolated public struct SessionGroupSorts: Hashable, Sendable, Codable {
  /// Chosen sort by group key.
  public var chosen: [String: SessionGroupSort]
  /// Custom session order (top to bottom) by project group key.
  public var customOrder: [String: [String]]
  /// Creates group sort preferences.
  public init(chosen: [String: SessionGroupSort] = [:], customOrder: [String: [String]] = [:]) {
    (self.chosen, self.customOrder) = (chosen, customOrder)
  }
  /// Active sort for `group`, falling back to its default under `listSort`.
  public func sort(of group: SessionGroup, listSort: SessionSort) -> SessionGroupSort {
    if let sort = chosen[group.key] { return sort }
    guard group == .pinned else { return .recent }
    return listSort == .created ? .created : .custom
  }
  /// Whether row content updates can reorder any group.
  public var followsRows: Bool {
    chosen.contains { key, sort in
      sort == .name || (sort == .recent && key == SessionGroup.pinned.key)
    }
  }
  /// Selects `sort` for `group`, seeding custom order on first switch.
  public mutating func choose(_ sort: SessionGroupSort, for group: SessionGroup, shown: [String]) {
    chosen[group.key] = sort
    if sort == .custom, group != .pinned, customOrder[group.key]?.isEmpty != false, !shown.isEmpty {
      customOrder[group.key] = shown
    }
  }
  /// Switches `group` to custom sort with `shown` merged into any off-screen remembered ids.
  public mutating func reorder(_ group: SessionGroup, shown: [String]) {
    chosen[group.key] = .custom
    guard group != .pinned else { return }
    customOrder[group.key] = Self.merged(stored: customOrder[group.key] ?? [], shown: shown)
  }
  static func merged(stored: [String], shown: [String]) -> [String] {
    let onScreen = Set(shown)
    var leading: [String] = []
    var following: [String: [String]] = [:]
    var anchor: String?
    for id in stored {
      if onScreen.contains(id) {
        anchor = id
      } else if let anchor {
        following[anchor, default: []].append(id)
      } else {
        leading.append(id)
      }
    }
    return leading + shown.flatMap { [$0] + (following[$0] ?? []) }
  }
  mutating func keep(projects: Set<String>) {
    let kept = Set(projects.map { SessionGroup.project($0).key } + [SessionGroup.pinned.key])
    chosen = chosen.filter { kept.contains($0.key) }
    customOrder = customOrder.filter { kept.contains($0.key) }
  }
  mutating func keep(members: [String: Set<String>]) {
    for (project, sessions) in members {
      let key = SessionGroup.project(project).key
      guard let order = customOrder[key] else { continue }
      let remaining = order.filter(sessions.contains)
      if remaining.count != order.count { customOrder[key] = remaining.isEmpty ? nil : remaining }
    }
  }
  /// Prunes deleted projects and removed sessions from saved sorts and custom orders.
  public mutating func prune(to state: SidebarViewState, isSearching: Bool) {
    guard state.display.groupBy == .default else { return }
    if state.projectSort != nil { keep(projects: Set(state.projects.map(\.id))) }
    guard !isSearching, state.quickFilter == nil, state.display.show != .archived else { return }
    let complete = state.projects.filter {
      customOrder[SessionGroup.project($0.id).key] != nil
        && state.paging.loadedProjects.contains($0.id)
        && !state.paging.projectsWithMore.contains($0.id)
    }
    let families = Dictionary(
      state.list.sessions.compactMap { row in row.family.map { (row.id, $0.id) } },
      uniquingKeysWith: { first, _ in first })
    keep(
      members: complete.keyed(by: \.id).mapValues {
        Set($0.sessionIds + $0.sessionIds.compactMap { families[$0] })
      })
  }
}
nonisolated extension SessionGroupSort {
  func ordered(
    _ sessions: [SessionSummary], createdAt: (SessionSummary) -> Int64, custom: [String]
  ) -> [SessionSummary] {
    if self == .custom {
      let place = Dictionary(zip(custom, custom.indices), uniquingKeysWith: { first, _ in first })
      return sessions.filter { place[$0.orderKey] == nil }
        + Self.stablySorted(sessions.filter { place[$0.orderKey] != nil }) {
          (place[$0.orderKey] ?? 0) < (place[$1.orderKey] ?? 0)
        }
    }
    return Self.stablySorted(sessions) {
      self == .recent
        ? $0.updatedAt > $1.updatedAt
        : self == .created
          ? createdAt($0) > createdAt($1)
          : $0.title.localizedStandardCompare($1.title) == .orderedAscending
    }
  }
  private static func stablySorted(
    _ sessions: [SessionSummary], by precedes: (SessionSummary, SessionSummary) -> Bool
  ) -> [SessionSummary] {
    sessions.enumerated().sorted { left, right in
      precedes(left.element, right.element)
        || (!precedes(right.element, left.element) && left.offset < right.offset)
    }.map(\.element)
  }
}
nonisolated extension Array where Element: Identifiable {
  func reordered(moving: Element.ID, onto target: Element.ID) -> [Element] {
    guard let from = firstIndex(where: { $0.id == moving }),
      let to = firstIndex(where: { $0.id == target }), from != to
    else { return [] }
    var result = self
    result.insert(result.remove(at: from), at: to)
    return result
  }
  func moved(_ id: Element.ID, _ move: ProjectMove) -> [Element] {
    guard let from = firstIndex(where: { $0.id == id }) else { return [] }
    let to = move == .upOne ? from - 1 : move == .downOne ? from + 1 : move == .top ? 0 : count - 1
    return indices.contains(to) ? reordered(moving: id, onto: self[to].id) : []
  }
}
nonisolated extension OmnigentCoreFFI.AttentionState: @retroactive CaseIterable,
  @retroactive Comparable
{
  /// All attention states in urgency precedence order.
  public static let allCases: [Self] = [.needsYou, .failed, .working, .unread, .idle]
  private static let info: [Self: (rank: Int, label: String)] = [
    .needsYou: (0, "Needs you"), .failed: (1, "Failed"), .working: (2, "Running"),
    .unread: (3, "Unread"), .idle: (4, "Idle"),
  ]
  /// Identity initializer for callers converting from the core record.
  public init(_ state: Self) { self = state }
  /// Derives attention state from list status and optional failure message.
  public init(status: SessionListStatus, failure: String?) {
    self =
      status == .needsResponse
      ? .needsYou : status == .running ? .working : failure == nil ? .idle : .failed
  }
  /// Precedence rank (`0` is most urgent).
  public var rawValue: Int { Self.info[self]?.rank ?? 4 }
  /// Short accessibility and tooltip label.
  public var label: String { Self.info[self]?.label ?? "Idle" }
  /// Orders more urgent states first.
  public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}
nonisolated extension OmnigentCoreFFI.SessionFamily {
  /// Representative session id.
  public var representativeID: String? { representativeId }
  /// Whether the viewer pinned the family.
  public var isPinned: Bool {
    get { pinned }
    set { pinned = newValue }
  }
  /// Creates a family using UI property names.
  public init(
    id: String, representativeID: String? = nil, representativeTitle: String? = nil,
    isPinned: Bool = false, pinnedAt: String? = nil
  ) {
    self.init(
      id: id, representativeId: representativeID, representativeTitle: representativeTitle,
      pinned: isPinned, pinnedAt: pinnedAt)
  }
}
/// A project folder in the sidebar's Projects section.
nonisolated public struct SessionProject: Hashable, Sendable, Identifiable {
  /// Stable folder identifier.
  public var id: String
  /// Display name.
  public var name: String
  /// Member session ids in display order.
  public var sessionIds: [String]
  /// First-class server project id; `nil` for legacy label projects.
  public var projectID: String?
  /// Optional emoji icon replacing the folder glyph.
  public var icon: String?
  /// Whether this project mutes its sessions.
  public var isMuted: Bool
  /// Placeholder folder standing in for shared automation runs.
  public var isPlaceholder = false
  static func rowLabel(
    info: SessionRowInfo, projectsByID: [String: Self], enclosing: Self?
  ) -> Self? {
    if !info.isShared, let enclosing,
      (info.projectID != nil && enclosing.projectID == info.projectID)
        || (info.projectLabel != nil && enclosing.name == info.projectLabel)
    {
      return nil
    }
    if let id = info.projectID, let project = projectsByID[id] { return project }
    return info.projectLabel?.nilIfEmpty.map { Self(id: $0, name: $0, sessionIds: []) }
  }
  /// Creates a sidebar project folder.
  public init(
    id: String, name: String, sessionIds: [String], projectID: String? = nil, icon: String? = nil,
    isMuted: Bool = false
  ) {
    (self.id, self.name, self.sessionIds, self.projectID) = (id, name, sessionIds, projectID)
    (self.icon, self.isMuted) = (icon, isMuted)
  }
}
/// Stored PR summary shown in a sidebar row tooltip, backed by ``OmnigentCoreFFI/RowPullRequest``.
nonisolated public struct SessionRowPullRequest: Hashable, Sendable {
  private static let statusLabels: [PullRequestStatus: String] = [
    .open: "Open", .draft: "Draft", .merged: "Merged", .closed: "Closed",
  ]
  /// Core pull request record.
  public var record: OmnigentCoreFFI.RowPullRequest
  /// Pull request number.
  public var number: UInt64 { record.number }
  /// Display status label (`"Open"`, `"Draft"`, `"Merged"`, `"Closed"`), or `nil`.
  public var status: String? { Self.statusLabels[record.status] }
  /// Timestamp when the host last fetched this PR.
  public var checkedAt: Date? { record.checkedAt?.unixDate }
  /// Wraps a core pull request record directly.
  public init(_ record: OmnigentCoreFFI.RowPullRequest) { self.record = record }
}
