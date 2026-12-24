import Foundation
public import OmnigentAuthUI
public import OmnigentCoreFFI

/// The web's sidebar "Group by" choice.
nonisolated public enum SessionGrouping: String, Hashable, Sendable, CaseIterable, Codable {
  /// Pinned, Projects, Shared, Sessions.
  case `default`
  /// By status.
  case status
  /// By harness.
  case harness
  /// By creation date.
  case created
  /// By last update.
  case updated

  /// The menu title.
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

/// The web's sidebar "Sort by" choice.
nonisolated public enum SessionSort: String, Hashable, Sendable, CaseIterable, Codable {
  /// Most recently updated first.
  case updated
  /// Most recently created first.
  case created

  /// The menu title.
  public var title: String {
    switch self {
    case .updated: "Updated"
    case .created: "Created"
    }
  }
}

/// The web's sidebar row details.
nonisolated public enum SessionRowDetail: String, Hashable, Sendable, CaseIterable, Codable {
  /// The project outside its own folder.
  case project
  /// The relative update time.
  case updated
  /// The environment (host or sandbox).
  case environment
  /// The repository.
  case repo
  /// The branch.
  case branch

  /// The menu title.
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

/// The filter and display menu's choices, persisted by the host under `omnigent:sidebar-view`.
nonisolated public struct SessionDisplayOptions: Hashable, Sendable, Codable {
  /// Show.
  public var show: SessionShowScope
  /// Group by.
  public var groupBy: SessionGrouping
  /// Sort by.
  public var sortBy: SessionSort
  /// Row details shown under the title.
  public var details: Set<SessionRowDetail>

  /// Creates options.
  /// - Parameters:
  ///   - show: Show scope.
  ///   - groupBy: Grouping.
  ///   - sortBy: Sort.
  ///   - details: Row details.
  public init(
    show: SessionShowScope = .all, groupBy: SessionGrouping = .default,
    sortBy: SessionSort = .updated, details: Set<SessionRowDetail> = [.updated]
  ) {
    self.show = show
    self.groupBy = groupBy
    self.sortBy = sortBy
    self.details = details
  }
}

/// Facts the sidebar row shows that the core's `SessionSummary` does not carry yet.
nonisolated public struct SessionRowInfo: Hashable, Sendable {
  /// The harness id, for Group by Harness and the hover tooltip.
  public var harness: String?
  /// The environment label (host name or sandbox).
  public var environment: String?
  /// The repository.
  public var repo: String?
  /// The branch.
  public var branch: String?
  /// Created, Unix seconds.
  public var createdAt: Int64?
  /// Shared with the viewer by someone else.
  public var isShared: Bool
  /// The server supplied neither an owner nor an owner-level permission.
  public var ownerIsUnknown = false
  /// Has an unsent draft.
  public var hasDraft: Bool
  /// The runner or host is disconnected.
  public var isDisconnected: Bool
  /// What the disconnected mark says: "Disconnected", or why a sandbox launch failed.
  public var disconnectedLabel = "Disconnected"
  /// The current goal for this session.
  public var goal: ComposerGoal?
  /// A background task is still running between turns.
  public var backgroundOnly = false
  /// The session’s first-class project ID.
  public var projectID: String?
  /// The legacy project name supplied by the session.
  public var projectLabel: String?
  /// Who created it ("You" for the viewer), for the hover tooltip.
  public var createdBy: String?
  /// The session that created it, when supplied by the server.
  public var creatorSessionID: String?
  /// It runs on a host, whose runner Stop session also stops.
  public var runsOnHost = false
  /// The managed sandbox it runs in (a child, its parent's) is launching, waking or up, so its
  /// harness mark can show in color.
  public var hasLiveSandbox = false
  /// Its managed sandbox is stopped or offline.
  public var isSandboxOff = false
  /// The PR the server stores for it, for the tooltip.
  public var pullRequest: SessionRowPullRequest?
  /// A completed import can distinguish no PR from one that hasn’t been fetched yet.
  public var pullRequestsSynced = false

  /// Creates row info.
  /// - Parameters:
  ///   - harness: Harness id.
  ///   - environment: Environment.
  ///   - repo: Repository.
  ///   - branch: Branch.
  ///   - createdAt: Created, Unix seconds.
  ///   - isShared: Shared with me.
  ///   - hasDraft: Has a draft.
  ///   - isDisconnected: Disconnected.
  public init(
    harness: String? = nil, environment: String? = nil, repo: String? = nil, branch: String? = nil,
    createdAt: Int64? = nil, isShared: Bool = false, hasDraft: Bool = false,
    isDisconnected: Bool = false
  ) {
    self.harness = harness
    self.environment = environment
    self.repo = repo
    self.branch = branch
    self.createdAt = createdAt
    self.isShared = isShared
    self.hasDraft = hasDraft
    self.isDisconnected = isDisconnected
  }
}

/// The sidebar: navigation, quick filters, sections, the server switcher and the account.
nonisolated public struct SidebarViewState: Hashable, Sendable {
  /// The sessions (core-ordered) with unread, attention, counts and load state.
  public var list: SessionListViewState
  /// Named views saved by this account on this device.
  public var savedViews: [SidebarSavedView] = []
  /// The active sidebar filters.
  public var savedFilters = SidebarSessionFilters()
  /// Facts per session id that the summary lacks.
  public var rowInfo: [String: SessionRowInfo]
  /// Projects.
  public var projects: [SessionProject]
  /// First-class projects available to label a row in any grouping.
  public var projectsByID: [String: SessionProject] = [:]
  /// Saved grids for this desktop account, in creation order.
  public var grids: [SidebarGrid] = []
  /// The server/account a session-row drag belongs to.
  public var gridAccount: String?
  /// The sessions visible in the selected grid.
  public var gridSessions: Set<String> = []
  /// The projects a session can be filed into: every folder but a placeholder.
  public var filingProjects: [SessionProject] { projects.filter { !$0.isPlaceholder } }
  /// The Inbox count.
  public var inboxCount: Int
  /// The server offers Canvas.
  public var showsCanvas: Bool
  /// The server offers Automations.
  public var showsAutomations = false
  /// The server offers Workflows.
  public var showsWorkflows = false
  /// The server offers Usage.
  public var showsUsage = false
  /// The extensions' sidebar entries, between Canvas and Usage.
  public var extensionEntries: [SidebarExtensionEntry] = []
  /// The display menu choices.
  public var display: SessionDisplayOptions
  /// A one-click quick filter (Running or Needs you), or `nil` for none.
  public var quickFilter: SessionFilter?
  /// Servers to switch between.
  public var servers: [ServerChoice]
  /// The current server id.
  public var currentServerID: String?
  /// An undo banner to show.
  public var undo: UndoBanner?
  /// The pin cap (the web's 30).
  public var pinLimit: Int
  /// How projects are sorted; `nil` until known (the sort choice is disabled).
  public var projectSort: ProjectSort?
  /// The Display menu offers Shared sessions (a server with sharing).
  public var showsSharedScope = true
  /// Load more and the folders' pages.
  public var paging = SidebarPaging()
  /// The signed-in account at the sidebar's foot; `nil` shows no footer.
  public var account: SignedInAccount?
  /// How Pinned and each project sort their sessions.
  public var groupSorts = SessionGroupSorts()
  /// The server and viewer whose navigation disclosures are shown.
  public var disclosureAccount: String?
  /// The families collapsed under their head, one opaque key per section or folder and family.
  public var collapsedFamilies: Set<String> = []
  /// The folder whose New session page is open: it lists a "New session" row of its own.
  public var composingFolderID: String?
  /// New project can start from a repository on these, the first the default; empty without.
  public var projectRunChoices: [ProjectRunChoice] = []
  /// The provisional rows of open Add nested agent composers, by row id: each one's source.
  public var nestedDrafts: [String: String] = [:]
  /// The list is what this device saved: the line under it, offline or while it is refreshed.
  public var savedListNotice: SidebarSavedListNotice?
  /// Why the pages the server offers could not be read, when none were: Automations, Usage and
  /// Canvas are missing because of it, and a quiet row says so where they would be.
  public var pagesFailure: String?
  /// The server offers project boards: a project row opens its board unless Settings says no.
  public var projectBoards = false

  /// Creates sidebar state.
  /// - Parameters:
  ///   - list: Sessions.
  ///   - rowInfo: Per-session facts.
  ///   - projects: Projects.
  ///   - inboxCount: Inbox count.
  ///   - showsCanvas: Canvas is available.
  ///   - display: Display options.
  ///   - quickFilter: Quick filter.
  ///   - servers: Servers.
  ///   - currentServerID: Current server.
  ///   - undo: Undo banner.
  ///   - pinLimit: Pin cap.
  public init(
    list: SessionListViewState, rowInfo: [String: SessionRowInfo] = [:],
    projects: [SessionProject] = [], inboxCount: Int = 0, showsCanvas: Bool = true,
    display: SessionDisplayOptions = SessionDisplayOptions(), quickFilter: SessionFilter? = nil,
    servers: [ServerChoice] = [], currentServerID: String? = nil, undo: UndoBanner? = nil,
    pinLimit: Int = 30
  ) {
    self.list = list
    self.rowInfo = rowInfo
    self.projects = projects
    self.inboxCount = inboxCount
    self.showsCanvas = showsCanvas
    self.display = display
    self.quickFilter = quickFilter
    self.servers = servers
    self.currentServerID = currentServerID
    self.undo = undo
    self.pinLimit = pinLimit
  }

  /// The current server.
  public var currentServer: ServerChoice? {
    servers.first { $0.id == currentServerID }
  }

  /// Pin slots in use: pinned standalone sessions and family representatives. A nested family
  /// member never takes one, even with a pin of its own.
  public var pinnedCount: Int { list.sessions.count { $0.isPinned && !$0.isNestedMember } }

  /// The sort `group` shows: the one chosen for it, or its default.
  /// - Parameter group: Pinned, or a project.
  /// - Returns: The sort in effect.
  public func sort(of group: SessionGroup) -> SessionGroupSort {
    groupSorts.sort(of: group, listSort: display.sortBy)
  }
}

/// Sidebar actions. `nil` hides or disables the matching item.
public struct SidebarActions {
  /// Filter and saved-view management on a supporting server.
  public var savedViews: SidebarSavedViewActions?
  /// Session row and title-menu actions.
  public var sessions: SessionListActions
  /// Forget a saved grid; its sessions stay available.
  public var deleteGrid: (@MainActor (String) -> Void)?
  /// Reads the creator when an agent-created session’s tooltip opens.
  public var creatorLookup: SessionCreatorLookup?
  /// Change the display options.
  public var setDisplay: (@MainActor (SessionDisplayOptions) -> Void)?
  /// Set or clear the quick filter.
  public var setQuickFilter: (@MainActor (SessionFilter?) -> Void)?
  /// Switch this window to another server.
  public var switchServer: (@MainActor (ServerChoice) -> Void)?
  /// Add a server ("Connect to Server…").
  public var addServer: (@MainActor () -> Void)?
  /// Open server settings.
  public var openServerSettings: (@MainActor () -> Void)?
  /// Undo the banner's change.
  public var undo: (@MainActor (UndoBanner) -> Void)?
  /// Dismiss the banner.
  public var dismissUndo: (@MainActor () -> Void)?
  /// Show archived sessions (from the archive banner).
  public var viewArchived: (@MainActor () -> Void)?
  /// Create a project with a name and optional emoji icon, moving the session into it when one
  /// is given.
  public var createProject: (@MainActor (String, String?, SessionSummary?) -> Void)?
  /// Rename a project and set or clear its emoji icon.
  public var renameProject: (@MainActor (SessionProject, String, String?) -> Void)?
  /// Mute or unmute the sessions filed in a project.
  public var setProjectMuted: (@MainActor (SessionProject, Bool) -> Void)?
  /// Delete a project (its sessions are archived, never deleted).
  public var deleteProject: (@MainActor (SessionProject) -> Void)?
  /// New project from a repository.
  public var repositoryProjects = ProjectCreationActions()
  /// Archive or restore several sessions at once, with one Undo (bulk selection).
  public var setArchivedMany: (@MainActor ([SessionSummary], Bool) -> Void)?
  /// File several sessions into a project, or out of theirs (`nil`), as one change (bulk
  /// selection); a nested family member moves with its representative.
  public var moveMany: (@MainActor ([SessionSummary], SessionProject?) -> Void)?
  /// Whether sessions can move together: every nested member's representative is among them.
  public var canMoveTogether: @MainActor ([SessionSummary]) -> Bool = SidebarFamilies
    .canMoveTogether
  /// Carry out a session drag (pin into a slot, file into or out of a project).
  public var dropSession: (@MainActor (SessionSummary, SidebarDropAction) -> Void)?
  /// Save a new project order (a project dragged onto another, or Move).
  public var reorderProjects: (@MainActor ([SessionProject]) -> Void)?
  /// Start a new session in a project (its hover + and New session).
  public var newSessionInProject: (@MainActor (SessionProject) -> Void)?
  /// Open a project's settings (its new-session defaults).
  public var openProjectSettings: (@MainActor (SessionProject) -> Void)?
  /// Sort projects by name or keep the current order as the manual one.
  public var setProjectSort: (@MainActor (ProjectSort) -> Void)?
  /// Choose how a group (Pinned, or a project) sorts its sessions.
  public var setGroupSort: (@MainActor (SessionGroup, SessionGroupSort) -> Void)?
  /// Save a group's sessions in a new order (a row dragged within it, or Move); the group
  /// then sorts by Custom.
  public var reorderGroup: (@MainActor (SessionGroup, [String]) -> Void)?
  /// Sign out of the current server.
  public var signOut: (@MainActor () -> Void)?
  /// Load the page of sessions after the loaded ones.
  public var loadMoreSessions: (@MainActor () -> Void)?
  /// Load a folder's first page, or its next one.
  public var loadProjectPage: (@MainActor (SessionProject) -> Void)?
  /// The folders shown open changed (``SessionProject/id``s), so their pages load ahead.
  public var setOpenProjects: (@MainActor (Set<String>) -> Void)?
  /// Rows and counts read as they are now; `nil` draws them from the state.
  public var live: SidebarLive?
  /// Collapse (`true`) or expand a family by its key in ``SidebarViewState/collapsedFamilies``;
  /// `nil` shows no family chevrons.
  public var setFamilyCollapsed: (@MainActor (String, Bool) -> Void)?
  /// Read the pages the server offers again, after ``SidebarViewState/pagesFailure``.
  public var retryPages: (@MainActor () -> Void)?

  /// Creates actions.
  /// - Parameters:
  ///   - sessions: Session actions.
  ///   - setDisplay: Display options.
  ///   - setQuickFilter: Quick filter.
  ///   - switchServer: Switch server.
  ///   - addServer: Add a server.
  ///   - openServerSettings: Server settings.
  ///   - undo: Undo.
  ///   - dismissUndo: Dismiss undo.
  ///   - viewArchived: View archived.
  public init(
    sessions: SessionListActions, setDisplay: (@MainActor (SessionDisplayOptions) -> Void)? = nil,
    setQuickFilter: (@MainActor (SessionFilter?) -> Void)? = nil,
    switchServer: (@MainActor (ServerChoice) -> Void)? = nil,
    addServer: (@MainActor () -> Void)? = nil, openServerSettings: (@MainActor () -> Void)? = nil,
    undo: (@MainActor (UndoBanner) -> Void)? = nil, dismissUndo: (@MainActor () -> Void)? = nil,
    viewArchived: (@MainActor () -> Void)? = nil
  ) {
    self.sessions = sessions
    self.setDisplay = setDisplay
    self.setQuickFilter = setQuickFilter
    self.switchServer = switchServer
    self.addServer = addServer
    self.openServerSettings = openServerSettings
    self.undo = undo
    self.dismissUndo = dismissUndo
    self.viewArchived = viewArchived
  }
}

// MARK: - SidebarChromeState

/// One server this window can switch to (native multi-server windows).
nonisolated public struct ServerChoice: Hashable, Sendable, Identifiable {
  /// Stable id (the origin).
  public var id: String
  /// Display name.
  public var name: String
  /// The server URL.
  public var url: String
  /// Signed in or reachable.
  public var isConnected: Bool
  /// Provided by the user's organization (a managed server), not a recent one.
  public var isOrganization: Bool

  /// Creates a server choice.
  /// - Parameters:
  ///   - id: Id.
  ///   - name: Name.
  ///   - url: URL.
  ///   - isConnected: Connected.
  ///   - isOrganization: Provided by the organization.
  public init(
    id: String, name: String, url: String, isConnected: Bool = true, isOrganization: Bool = false
  ) {
    self.id = id
    self.name = name
    self.url = url
    self.isConnected = isConnected
    self.isOrganization = isOrganization
  }
}

/// A transient banner offering Undo after pin, unpin or archive (the web's toasts).
nonisolated public struct UndoBanner: Hashable, Sendable, Identifiable {
  /// What the banner undoes.
  public enum Kind: Hashable, Sendable {
    /// "Unpinned session".
    case unpinned
    /// "Pinned session".
    case pinned
    /// "Archived N session(s)", with View archived.
    case archived(count: Int)
    /// The user deleted a saved sidebar view.
    case deletedView(String)
  }

  /// Stable id.
  public var id: String
  /// What happened.
  public var kind: Kind
  /// A caveat under the message, such as a worktree that Undo cannot bring back.
  public var note: String?

  /// Creates a banner.
  /// - Parameters:
  ///   - id: Id.
  ///   - kind: What happened.
  ///   - note: A caveat.
  public init(id: String, kind: Kind, note: String? = nil) {
    self.id = id
    self.kind = kind
    self.note = note
  }

  /// The banner text, in the web's words.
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

/// What the sidebar selects; the detail column shows it.
nonisolated public enum SidebarDestination: Hashable, Sendable {
  /// The new-session page ("What should we build?").
  case newSession
  /// The Inbox.
  case inbox
  /// The Canvas.
  case canvas
  /// Automations (scheduled tasks).
  case automations
  /// Saved workflows.
  case workflows
  /// Usage and spend.
  case usage
  /// An extension's page, by the extension and the page's route.
  case extensionPage(extensionID: String, route: String)
  /// A project's board, by its folder id (``SessionProject/id``).
  case project(String)
  /// A saved desktop session grid.
  case grid(String)
  /// A session.
  case session(String)
  /// The new-session page adding a nested agent beside a session ("Add nested agent").
  case nestedSession(sourceID: String)

  /// The selected session id, if a session is selected.
  public var sessionID: String? {
    if case .session(let id) = self { return id }
    return nil
  }

  /// The project whose board is shown, by its folder id.
  public var projectID: String? {
    if case .project(let id) = self { return id }
    return nil
  }
}

// MARK: - SidebarLive

/// Everything one sidebar row draws for its session.
nonisolated public struct SidebarRowContent: Hashable, Sendable {
  /// The session, with its attention.
  public var session: SessionSummary
  /// Facts the summary lacks.
  public var info: SessionRowInfo
  /// It has activity the user has not seen.
  public var isUnread: Bool
  /// Pending decisions the user can answer; `nil` when it does not need them.
  public var requests: Int?

  /// Creates a row's content.
  /// - Parameters:
  ///   - session: The session.
  ///   - info: Facts the summary lacks.
  ///   - isUnread: Unread.
  ///   - requests: Pending decisions.
  public init(
    session: SessionSummary, info: SessionRowInfo = SessionRowInfo(), isUnread: Bool = false,
    requests: Int? = nil
  ) {
    self.session = session
    self.info = info
    self.isUnread = isUnread
    self.requests = requests
  }
}

/// The counts on the sidebar's top rows.
nonisolated public struct SidebarCounts: Hashable, Sendable {
  /// The Inbox badge.
  public var inbox: Int
  /// The Inbox holds at least ``inbox`` items: the server stopped counting, or older
  /// automations are not checked yet. The badge then reads "N+".
  public var inboxIsAtLeast = false
  /// The quick filters' counts. A missing filter shows none.
  public var filters: [SessionFilter: Int]

  /// Creates counts.
  /// - Parameters:
  ///   - inbox: The Inbox badge.
  ///   - inboxIsAtLeast: The Inbox holds at least that many.
  ///   - filters: The quick filters' counts.
  public init(inbox: Int = 0, inboxIsAtLeast: Bool = false, filters: [SessionFilter: Int] = [:]) {
    self.inbox = inbox
    self.inboxIsAtLeast = inboxIsAtLeast
    self.filters = filters
  }

  /// The Inbox badge's text, as the web's: "3", "3+" or a lone "+"; `nil` for none.
  public var inboxBadge: String? {
    guard inbox > 0 || inboxIsAtLeast else { return nil }
    return (inbox > 0 ? "\(inbox)" : "") + (inboxIsAtLeast ? "+" : "")
  }
}

/// What the sidebar reads as it is now instead of from its state, so that one session's new text,
/// status or mark draws that session's row and not the list. Each reader is called in the body of
/// the view that shows the value, which is then the only view the value's change draws again.
public struct SidebarLive {
  private final class RowSource {}
  private(set) var rowSource: AnyObject

  /// One session's row; `nil` once the session is gone. Its draft is read only when
  /// `showsDraft`, so a row that hides the mark is not drawn for it.
  public var row: @MainActor (_ sessionID: String, _ showsDraft: Bool) -> SidebarRowContent? {
    didSet { rowSource = RowSource() }
  }
  /// The counts on the top rows.
  public var counts: @MainActor () -> SidebarCounts
  private var readInboxBadge: (@MainActor () -> String?)?
  private var readFilterCount: (@MainActor (SessionFilter) -> Int?)?

  /// Creates the readers.
  /// - Parameters:
  ///   - rowSource: The store shared by equivalent row readers across sidebar updates.
  ///   - row: One session's row.
  ///   - counts: The top rows' counts.
  ///   - inboxBadge: A reader that observes just the Inbox.
  ///   - filterCount: A reader that observes just the given filter.
  public init(
    rowSource: AnyObject? = nil,
    row: @escaping @MainActor (_ sessionID: String, _ showsDraft: Bool) -> SidebarRowContent?,
    counts: @escaping @MainActor () -> SidebarCounts,
    inboxBadge: (@MainActor () -> String?)? = nil,
    filterCount: (@MainActor (SessionFilter) -> Int?)? = nil
  ) {
    self.rowSource = rowSource ?? RowSource()
    self.row = row
    self.counts = counts
    readInboxBadge = inboxBadge
    readFilterCount = filterCount
  }

  @MainActor func inboxBadge() -> String? {
    if let readInboxBadge { return readInboxBadge() }
    return counts().inboxBadge
  }

  @MainActor func filterCount(_ filter: SessionFilter) -> Int? {
    if let readFilterCount { return readFilterCount(filter) }
    return counts().filters[filter]
  }
}

extension SidebarViewState {
  /// A session's row as this state has it: what is drawn without ``SidebarLive``.
  /// - Parameter session: The session.
  /// - Returns: Its row.
  public func rowContent(_ session: SessionSummary) -> SidebarRowContent {
    SidebarRowContent(
      session: session, info: rowInfo[session.id] ?? SessionRowInfo(),
      isUnread: list.unreadIds.contains(session.id), requests: list.attentionCounts[session.id])
  }

  /// The top rows' counts as this state has them.
  public var counts: SidebarCounts {
    SidebarCounts(inbox: inboxCount, filters: list.filterCounts)
  }
}

/// The sidebar's sections and the order of their rows: what only drawing the list can change.
nonisolated public struct SidebarArrangement: Equatable, Sendable {
  private var titles: [String]
  private var rows: [[String]]

  /// The arrangement `state` draws.
  /// - Parameter state: The sidebar's state.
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

/// The sidebar's paging: the main list's "Load more" and each project folder's pages.
nonisolated public struct SidebarPaging: Hashable, Sendable {
  /// More sessions exist on the server after the loaded ones.
  public var hasMore: Bool
  /// Sessions read so far, including those hidden by the current filter.
  public var loadedCount = 0
  /// A page of them is loading.
  public var isLoading: Bool
  /// Folders whose first page was read, by folder id.
  public var loadedProjects: Set<String>
  /// Folders with members left on the server, by folder id.
  public var projectsWithMore: Set<String>
  /// Folders reading a page, by folder id.
  public var loadingProjects: Set<String>

  /// Creates paging state.
  /// - Parameters:
  ///   - hasMore: More sessions exist.
  ///   - isLoading: A page is loading.
  ///   - loadedProjects: Folders whose first page was read.
  ///   - projectsWithMore: Folders with members left.
  ///   - loadingProjects: Folders reading a page.
  public init(
    hasMore: Bool = false, isLoading: Bool = false, loadedProjects: Set<String> = [],
    projectsWithMore: Set<String> = [], loadingProjects: Set<String> = []
  ) {
    self.hasMore = hasMore
    self.isLoading = isLoading
    self.loadedProjects = loadedProjects
    self.projectsWithMore = projectsWithMore
    self.loadingProjects = loadingProjects
  }
}

/// How many rows a folder shows per Show more, as the web's.
nonisolated enum ProjectFolderPaging {
  static let pageSize = 10
  /// Show all: every member, and every page read.
  static let all = Int.max

  /// The folder's rows: `shown` of its loaded sessions, rounded up to keep the open session
  /// visible (the web never leaves it hidden).
  /// - Parameters:
  ///   - count: Loaded members.
  ///   - shown: Rows Show more has revealed.
  ///   - selectedIndex: The open session's index among the members, if it is one.
  /// - Returns: How many rows to list.
  static func visibleCount(count: Int, shown: Int, selectedIndex: Int?) -> Int {
    var limit = max(shown, pageSize)
    if let selectedIndex, selectedIndex >= limit {
      limit += ((selectedIndex + 1 - limit + pageSize - 1) / pageSize) * pageSize
    }
    return min(count, limit)
  }
}

/// The projects whose open folder lists every session (the project menu's Show All Sessions),
/// kept across launches.
nonisolated enum ProjectShowAll {
  static let key = "omnigent:sidebar-show-all-projects"

  static func shows(
    _ projectID: String, account: String? = nil, in defaults: UserDefaults = .standard
  ) -> Bool {
    ids(account: account, in: defaults).contains(projectID)
  }

  /// The rows a folder lists before any Show more: all of them, or one page.
  static func shown(
    _ projectID: String, account: String? = nil, in defaults: UserDefaults = .standard
  ) -> Int {
    shows(projectID, account: account, in: defaults) ? ProjectFolderPaging.all : 0
  }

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
