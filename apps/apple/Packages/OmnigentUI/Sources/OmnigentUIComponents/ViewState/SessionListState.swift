public import Foundation
public import OmnigentCoreFFI

/// The status a session list shows.
public typealias SessionListStatus = OmnigentCoreFFI.SessionListStatus

nonisolated extension OmnigentCoreFFI.SessionListStatus: @retroactive CaseIterable {
  /// All session list statuses.
  public static let allCases: [Self] = [.idle, .running, .needsResponse]

  /// Stable string key matching the wire status name.
  public var rawValue: String {
    switch self {
    case .idle: "idle"
    case .running: "running"
    case .needsResponse: "needsResponse"
    }
  }
}

/// One session as the list shows it, backed by the core's ``OmnigentCoreFFI/SessionSummary``
/// plus client-derived attention and project mute state.
nonisolated public struct SessionSummary: Hashable, Sendable, Identifiable {
  /// The core session summary record.
  public var record: OmnigentCoreFFI.SessionSummary
  /// Why it needs the user (the core's attention model).
  public var attention: SessionAttentionState
  /// This session inherits the mute from its project.
  public var isMutedByProject = false

  /// Session id.
  public var id: String {
    get { record.id }
    set { record.id = newValue }
  }
  /// Title, or "Untitled session".
  public var title: String {
    get { record.title }
    set { record.title = newValue }
  }
  /// The secondary line.
  public var preview: String {
    get { record.preview }
    set { record.preview = newValue }
  }
  /// List status.
  public var status: SessionListStatus {
    get { record.status }
    set { record.status = newValue }
  }
  /// Below edit permission, or unknown permission.
  public var isReadOnly: Bool {
    get { record.isReadOnly }
    set { record.isReadOnly = newValue }
  }
  /// Last activity, Unix seconds.
  public var updatedAt: Int64 {
    get { record.updatedAt }
    set { record.updatedAt = newValue }
  }
  /// Workspace path or label.
  public var workspace: String {
    get { record.workspace }
    set { record.workspace = newValue }
  }
  /// Agent display name.
  public var agentName: String {
    get { record.agentName }
    set { record.agentName = newValue }
  }
  /// Pinned.
  public var isPinned: Bool {
    get { record.isPinned }
    set { record.isPinned = newValue }
  }
  /// Archived.
  public var isArchived: Bool {
    get { record.isArchived }
    set { record.isArchived = newValue }
  }
  /// The caller's permission level, when known.
  public var permissionLevel: Int64? {
    get { record.permissionLevel }
    set { record.permissionLevel = newValue }
  }
  /// For a failed session: the last error, or a generic message.
  public var failureMessage: String? {
    get { record.failureMessage }
    set { record.failureMessage = newValue }
  }
  /// Whether the caller may rename it.
  public var canRename: Bool {
    get { record.canRename }
    set { record.canRename = newValue }
  }
  /// Whether the caller may pin it.
  public var canPin: Bool {
    get { record.canPin }
    set { record.canPin = newValue }
  }
  /// Whether the caller may archive it.
  public var canArchive: Bool {
    get { record.canArchive }
    set { record.canArchive = newValue }
  }
  /// Stop can end its live process.
  public var canStop: Bool {
    get { record.canStop }
    set { record.canStop = newValue }
  }
  /// A session family member nested under another representative: it is never pinned or moved
  /// on its own, and takes no pin slot.
  public var isNestedMember: Bool {
    get { record.isNestedMember }
    set { record.isNestedMember = newValue }
  }
  /// The nested-agent family it belongs to; `nil` for a session on its own or someone else's.
  public var family: SessionFamilyInfo? {
    get { record.family }
    set { record.family = newValue }
  }
  /// The automation whose runs start from a copy of it; deleting the session deletes it too.
  public var automationSourceID: String? {
    get { record.automationSourceId }
    set { record.automationSourceId = newValue }
  }
  /// A session created by running an automation.
  public var isAutomationRun: Bool {
    get { record.isAutomationRun }
    set { record.isAutomationRun = newValue }
  }
  /// The caller muted it: no unread, badge or notifications for them.
  public var isMuted: Bool {
    get { record.isMuted }
    set { record.isMuted = newValue }
  }

  /// Wraps a core summary with the core's attention for it (no read state).
  public init(_ record: OmnigentCoreFFI.SessionSummary) {
    self.init(record, attention: sessionAttention(session: record, isUnread: false))
  }

  /// Wraps a core summary with `attention` from the shared attention model.
  public init(_ record: OmnigentCoreFFI.SessionSummary, attention: OmnigentCoreFFI.SessionAttention)
  {
    self.record = record
    self.attention = attention.state
  }

  /// Creates a summary.
  /// - Parameters:
  ///   - id: Session id.
  ///   - title: Title.
  ///   - preview: Secondary line.
  ///   - status: List status.
  ///   - isReadOnly: Read only.
  ///   - updatedAt: Last activity, Unix seconds.
  ///   - workspace: Workspace label.
  ///   - agentName: Agent name.
  ///   - isPinned: Pinned.
  ///   - isArchived: Archived.
  ///   - permissionLevel: Permission level.
  ///   - failureMessage: Last failure.
  ///   - canRename: May rename.
  ///   - canPin: May pin.
  ///   - canArchive: May archive.
  ///   - attention: Attention; `nil` derives it from `status` and `failureMessage`.
  ///   - canStop: Stop can end it.
  ///   - isNestedMember: Nested under another family representative.
  ///   - family: Its nested-agent family.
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

  /// ``updatedAt`` as a date.
  public var updatedDate: Date { Date(timeIntervalSince1970: TimeInterval(updatedAt)) }
}

/// Which sessions a list shows.
public typealias SessionFilter = OmnigentCoreFFI.SessionFilter

nonisolated extension OmnigentCoreFFI.SessionFilter: @retroactive CaseIterable,
  @retroactive Identifiable
{
  /// All session filters.
  public static let allCases: [Self] = [.all, .running, .needsResponse, .archived]

  /// Identity initializer for callers converting from the core record.
  public init(_ filter: Self) {
    self = filter
  }

  /// The filter itself.
  public var id: Self { self }

  /// Stable string key matching the wire filter name.
  public var rawValue: String {
    switch self {
    case .all: "all"
    case .running: "running"
    case .needsResponse: "needsResponse"
    case .archived: "archived"
    }
  }

  /// The display title (the core's `SessionFilter::title`).
  public var title: String {
    switch self {
    case .all: "All sessions"
    case .running: "Running"
    case .needsResponse: "Needs you"
    case .archived: "Archived"
    }
  }

  /// An SF Symbol for the filter.
  public var systemImage: String {
    switch self {
    case .all: "tray.full"
    case .running: "circle.dotted.circle"
    case .needsResponse: "hand.raised"
    case .archived: "archivebox"
    }
  }
}

/// Where the list stands.
nonisolated public enum SessionListPhase: Hashable, Sendable {
  /// Loaded; the list may still be empty.
  case loaded
  /// The first page is loading.
  case loading
  /// Loading failed. Already loaded sessions stay visible.
  case failed(message: String)
}

/// The session list the sidebar renders.
nonisolated public struct SessionListViewState: Hashable, Sendable {
  /// Sessions already filtered and ordered by the core (pinned first, then most recent).
  public var sessions: [SessionSummary]
  /// The active filter.
  public var filter: SessionFilter
  /// Sessions with activity the user has not seen (client-side; not part of the core record).
  public var unreadIds: Set<String>
  /// Pending decision counts by session id, when known (client-side).
  public var attentionCounts: [String: Int]
  /// Count of sessions per filter, for sidebar badges. Missing filters show no badge.
  public var filterCounts: [SessionFilter: Int]
  /// Loading state.
  public var phase: SessionListPhase
  /// The reference "now" for date grouping. `nil` uses the current date.
  public var now: Date?

  /// Creates list state.
  /// - Parameters:
  ///   - sessions: Filtered, ordered sessions.
  ///   - filter: Active filter.
  ///   - unreadIds: Unread sessions.
  ///   - attentionCounts: Pending decisions per session.
  ///   - filterCounts: Badge counts per filter.
  ///   - phase: Loading state.
  ///   - now: Reference date for grouping.
  public init(
    sessions: [SessionSummary], filter: SessionFilter = .all, unreadIds: Set<String> = [],
    attentionCounts: [String: Int] = [:], filterCounts: [SessionFilter: Int] = [:],
    phase: SessionListPhase = .loaded, now: Date? = nil
  ) {
    self.sessions = sessions
    self.filter = filter
    self.unreadIds = unreadIds
    self.attentionCounts = attentionCounts
    self.filterCounts = filterCounts
    self.phase = phase
    self.now = now
  }
}

/// Session list actions. `nil` hides or disables the matching control.
public struct SessionListActions {
  /// Pin or unpin.
  public var setPinned: (@MainActor (SessionSummary, Bool) -> Void)?
  /// Archive or restore.
  public var setArchived: (@MainActor (SessionSummary, Bool) -> Void)?
  /// Rename to the given title.
  public var rename: (@MainActor (SessionSummary, String) -> Void)?
  /// Mark read or unread.
  public var setUnread: (@MainActor (SessionSummary, Bool) -> Void)?
  /// Mute or unmute for the caller; `nil` where the server keeps no per-viewer mute.
  public var setMuted: (@MainActor (SessionSummary, Bool) -> Void)?
  /// Whether a session is unread now, read when a command runs rather than when it is drawn.
  public var isUnread: (@MainActor (String) -> Bool)?
  /// Whether a muted session has activity the user has not seen, which it shows no unread for;
  /// read when its menu opens.
  public var hasUnseenWhileMuted: (@MainActor (String) -> Bool)?
  /// Open the Share sheet.
  public var share: (@MainActor (SessionSummary) -> Void)?
  /// Why Share is unavailable on this server (sharing turned off); it then shows disabled.
  public var shareUnavailableReason: String?
  /// Fork (clone) the whole session.
  public var fork: (@MainActor (SessionSummary) -> Void)?
  /// Why a session cannot be forked; Fork then shows disabled with the reason.
  public var forkUnavailableReason: (@MainActor (SessionSummary) -> String?)?
  /// Open a new automation whose runs each start from a copy of the session.
  public var createAutomation: (@MainActor (SessionSummary) -> Void)?
  /// Whether a session can be an automation's source; without it, every owned session can.
  public var offersCreateAutomation: (@MainActor (SessionSummary) -> Bool)?
  /// Move to a project (`nil` removes it from its project).
  public var moveToProject: (@MainActor (SessionSummary, SessionProject?) -> Void)?
  /// Move into the nest of another session (`nil` removes it from its own); `nil` where the
  /// server can't move sessions between nests.
  public var moveToNest: (@MainActor (SessionSummary, SessionSummary?) -> Void)?
  /// A session can join another nest (the server adds nested agents); without it, a nested
  /// session can only leave its own.
  public var canJoinNests = false
  /// Opens the Nests picker's server search for a session.
  public var searchNests: (@MainActor (SessionSummary) -> Void)?
  /// Stop the running session.
  public var stop: (@MainActor (SessionSummary) -> Void)?
  /// Delete (after confirmation).
  public var delete: (@MainActor (SessionSummary) -> Void)?
  /// Deleting a session an automation runs from deletes the automation too, so the
  /// confirmation says so (automations are on).
  public var deletesSourceAutomations = false
  /// Delete, also removing the session's worktree branch when `true` (irreversible). When set,
  /// the delete confirmation offers the cleanup for sessions with a branch.
  public var deleteWithBranch: (@MainActor (SessionSummary, _ deleteBranch: Bool) -> Void)?
  /// Leave a shared session (after confirmation).
  public var leave: (@MainActor (SessionSummary) -> Void)?
  /// Open in a new window or tab.
  public var gridTargets: [SidebarGrid] = []
  /// Resolves the current window's cells when the row menu opens.
  public var gridTargetsForMenu: (@MainActor () -> [SidebarGrid])?
  /// Split a chosen session beside one of the visible grid cells.
  public var openInGrid: (@MainActor (String, String, TabPaneEdge) -> Void)?
  /// Opens a session in its own window.
  public var openInNewWindow: (@MainActor (SessionSummary) -> Void)?
  /// Open beside the selected tab, splitting the window (where it can split).
  public var openInSplit: (@MainActor (SessionSummary) -> Void)?
  /// The session's shareable web link, for Copy Link.
  public var webURL: (@MainActor (SessionSummary) -> URL?)?
  /// Start a new session.
  public var newSession: (@MainActor () -> Void)?
  /// Open the Add nested agent composer beside a session; `nil` where the server can't add one.
  public var addNestedAgent: (@MainActor (SessionSummary) -> Void)?
  /// Delete an Add nested agent composer's draft, by its provisional row; offered on that row
  /// alone.
  public var deleteNestedDraft: (@MainActor (SessionSummary) -> Void)?
  /// Retry after a load failure.
  public var retry: (@MainActor () -> Void)?

  /// Creates actions.
  /// - Parameters:
  ///   - setPinned: Pin or unpin.
  ///   - setArchived: Archive or restore.
  ///   - rename: Rename.
  ///   - setUnread: Mark read or unread.
  ///   - share: Share.
  ///   - fork: Fork.
  ///   - moveToProject: Move to a project.
  ///   - stop: Stop.
  ///   - delete: Delete.
  ///   - leave: Leave.
  ///   - openInNewWindow: Open in a new window.
  ///   - webURL: Web link.
  ///   - newSession: New session.
  ///   - retry: Retry loading.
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
    newSession: (@MainActor () -> Void)? = nil,
    retry: (@MainActor () -> Void)? = nil
  ) {
    self.setPinned = setPinned
    self.setArchived = setArchived
    self.rename = rename
    self.setUnread = setUnread
    self.share = share
    self.fork = fork
    self.moveToProject = moveToProject
    self.stop = stop
    self.delete = delete
    self.leave = leave
    self.openInNewWindow = openInNewWindow
    self.webURL = webURL
    self.newSession = newSession
    self.retry = retry
  }
}

// MARK: - SessionGroupSort

/// How one sidebar group (Pinned, or a project) orders its sessions.
nonisolated public enum SessionGroupSort: String, Hashable, Sendable, CaseIterable, Codable {
  /// Most recent activity first.
  case recent
  /// By title, A to Z.
  case name
  /// Most recently created first.
  case created
  /// The user's own order (a drag, or Move).
  case custom

  /// The menu title.
  public var title: String {
    switch self {
    case .recent: "Recent activity"
    case .name: "Name"
    case .created: "Date created"
    case .custom: "Custom"
    }
  }
}

/// A sidebar group whose sessions sort on their own.
nonisolated public enum SessionGroup: Hashable, Sendable {
  /// The Pinned section.
  case pinned
  /// A project folder, by its id.
  case project(String)

  /// The key its sort and custom order are saved under.
  public var key: String {
    switch self {
    case .pinned: "pinned"
    case .project(let id): "project:\(id)"
    }
  }
}

/// Each group's sort and each project's custom order, which the host keeps per server. Pinned's
/// custom order is the server's pin order, so none is kept for it here.
nonisolated public struct SessionGroupSorts: Hashable, Sendable, Codable {
  /// The chosen sort by group key; a group without one keeps its default.
  public var chosen: [String: SessionGroupSort]
  /// A project's custom order (session ids, top to bottom) by group key.
  public var customOrder: [String: [String]]

  /// Creates the sorts.
  /// - Parameters:
  ///   - chosen: The chosen sort by group key.
  ///   - customOrder: Each project's custom order by group key.
  public init(chosen: [String: SessionGroupSort] = [:], customOrder: [String: [String]] = [:]) {
    self.chosen = chosen
    self.customOrder = customOrder
  }

  /// The sort `group` shows: the chosen one, or its default. Pinned keeps the pin order (Custom),
  /// or the creation date where the list is ordered by it; a project lists recent activity first.
  /// - Parameters:
  ///   - group: The group.
  ///   - listSort: The session list's own ordering.
  /// - Returns: The sort in effect.
  public func sort(of group: SessionGroup, listSort: SessionSort) -> SessionGroupSort {
    if let sort = chosen[group.key] { return sort }
    guard group == .pinned else { return .recent }
    return listSort == .created ? .created : .custom
  }

  /// Whether what a row says can move it: a group sorted by name, or Pinned by recent activity
  /// (a project's recent order is the list's own, which reports its moves).
  public var followsRows: Bool {
    chosen.contains { key, sort in
      sort == .name || (sort == .recent && key == SessionGroup.pinned.key)
    }
  }

  /// Chooses `sort` for `group`. A project's first Custom keeps the rows where they are.
  /// - Parameters:
  ///   - sort: The sort.
  ///   - group: The group.
  ///   - shown: The group's session ids as they show now, top to bottom.
  public mutating func choose(_ sort: SessionGroupSort, for group: SessionGroup, shown: [String]) {
    chosen[group.key] = sort
    let isRemembered = customOrder[group.key]?.isEmpty == false
    if sort == .custom, group != .pinned, !isRemembered, !shown.isEmpty {
      customOrder[group.key] = shown
    }
  }

  /// Sorts `group` by Custom with `shown` as its order (a row dragged within it, or Move).
  /// - Parameters:
  ///   - group: The group.
  ///   - shown: The group's session ids in their new order, top to bottom.
  public mutating func reorder(_ group: SessionGroup, shown: [String]) {
    chosen[group.key] = .custom
    guard group != .pinned else { return }
    customOrder[group.key] = Self.merged(stored: customOrder[group.key] ?? [], shown: shown)
  }

  /// `shown` with the remembered ids that are not on screen (a search hides them, or their page
  /// is not loaded) kept after the row each followed.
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

  /// Forgets the sort and order of every project but `projects`, the ones that exist.
  mutating func keep(projects: Set<String>) {
    let kept = Set(projects.map { SessionGroup.project($0).key } + [SessionGroup.pinned.key])
    chosen = chosen.filter { kept.contains($0.key) }
    customOrder = customOrder.filter { kept.contains($0.key) }
  }

  /// Forgets the place of sessions that left a project; `members` has every session of each
  /// project whose membership is fully known, by project id.
  mutating func keep(members: [String: Set<String>]) {
    for (project, sessions) in members {
      let key = SessionGroup.project(project).key
      guard let order = customOrder[key] else { continue }
      let remaining = order.filter(sessions.contains)
      if remaining.count != order.count { customOrder[key] = remaining.isEmpty ? nil : remaining }
    }
  }

  /// Forgets what `state` shows is gone: deleted projects, once the projects are read, and
  /// sessions that left a project whose members are all loaded with none hidden.
  /// - Parameters:
  ///   - state: The sidebar.
  ///   - isSearching: A search hides the sessions it does not match.
  public mutating func prune(to state: SidebarViewState, isSearching: Bool) {
    // Only the default grouping lists the projects.
    guard state.display.groupBy == .default else { return }
    let hidesSessions =
      isSearching || state.quickFilter != nil || state.display.show == .archived
    let complete = state.projects.filter { project in
      !hidesSessions && customOrder[SessionGroup.project(project.id).key] != nil
        && state.paging.loadedProjects.contains(project.id)
        && !state.paging.projectsWithMore.contains(project.id)
    }
    if state.projectSort != nil { keep(projects: Set(state.projects.map(\.id))) }
    // A family's place is saved under its id.
    let families = Dictionary(
      state.list.sessions.compactMap { session in session.family.map { (session.id, $0.id) } },
      uniquingKeysWith: { first, _ in first })
    keep(
      members: Dictionary(
        complete.map { project in
          (project.id, Set(project.sessionIds + project.sessionIds.compactMap { families[$0] }))
        }, uniquingKeysWith: { first, _ in first }))
  }
}

nonisolated extension SessionGroupSort {
  /// `sessions` as this sort shows them; ties keep the order given.
  /// - Parameters:
  ///   - sessions: The group's sessions, in the list's order (most recent first).
  ///   - createdAt: When a session was created, Unix seconds.
  ///   - custom: The remembered order for Custom, by ``SessionSummary/orderKey``. Sessions it
  ///     does not name go first, as given,
  ///     so none keeps the order given (Pinned's is the server's pin order).
  /// - Returns: The sessions in order.
  func ordered(
    _ sessions: [SessionSummary], createdAt: (SessionSummary) -> Int64, custom: [String]
  ) -> [SessionSummary] {
    switch self {
    case .recent:
      return Self.stablySorted(sessions) { $0.updatedAt > $1.updatedAt }
    case .name:
      return Self.stablySorted(sessions) {
        $0.title.localizedStandardCompare($1.title) == .orderedAscending
      }
    case .created:
      return Self.stablySorted(sessions) { createdAt($0) > createdAt($1) }
    case .custom:
      let place = Dictionary(
        zip(custom, custom.indices), uniquingKeysWith: { first, _ in first })
      // A family's place is by its id, so it moves as one.
      let remembered = sessions.filter { place[$0.orderKey] != nil }
      return sessions.filter { place[$0.orderKey] == nil }
        + Self.stablySorted(remembered) {
          (place[$0.orderKey] ?? 0) < (place[$1.orderKey] ?? 0)
        }
    }
  }

  /// `sessions` sorted so that `precedes` holds, equal ones staying in the order given.
  private static func stablySorted(
    _ sessions: [SessionSummary], by precedes: (SessionSummary, SessionSummary) -> Bool
  ) -> [SessionSummary] {
    sessions.enumerated().sorted { left, right in
      if precedes(left.element, right.element) { return true }
      if precedes(right.element, left.element) { return false }
      return left.offset < right.offset
    }.map(\.element)
  }
}

nonisolated extension Array where Element: Identifiable {
  /// The array with `moving` placed at `target`'s index (the web's `arrayMove`); empty when
  /// either is missing or they are the same.
  func reordered(moving: Element.ID, onto target: Element.ID) -> [Element] {
    guard let from = firstIndex(where: { $0.id == moving }),
      let to = firstIndex(where: { $0.id == target }), from != to
    else { return [] }
    var result = self
    result.insert(result.remove(at: from), at: to)
    return result
  }

  /// The array with the element `id` moved as `move` says (the web's `moveProject`); empty when
  /// it is missing or already there.
  func moved(_ id: Element.ID, _ move: ProjectMove) -> [Element] {
    guard let from = firstIndex(where: { $0.id == id }) else { return [] }
    let to =
      switch move {
      case .upOne: from - 1
      case .downOne: from + 1
      case .top: 0
      case .bottom: count - 1
      }
    guard indices.contains(to) else { return [] }
    return reordered(moving: id, onto: self[to].id)
  }
}

// MARK: - SessionAttention

/// Why a session needs (or does not need) the user. Cases are in precedence order:
/// Needs you > Failed > Working > Unread > Idle.
public typealias SessionAttentionState = OmnigentCoreFFI.AttentionState

nonisolated extension OmnigentCoreFFI.AttentionState: @retroactive CaseIterable,
  @retroactive Comparable
{
  /// All attention states, in precedence order.
  public static let allCases: [Self] = [.needsYou, .failed, .working, .unread, .idle]

  /// Identity initializer for callers converting from the core record.
  public init(_ state: Self) {
    self = state
  }

  /// The state a list status implies, for summaries that carry no attention of their own.
  /// - Parameters:
  ///   - status: The list status.
  ///   - failure: The last failure, if any.
  public init(status: SessionListStatus, failure: String?) {
    switch status {
    case .needsResponse: self = .needsYou
    case .running: self = .working
    case .idle: self = failure == nil ? .idle : .failed
    }
  }

  /// Precedence rank (`0` is most urgent).
  public var rawValue: Int {
    switch self {
    case .needsYou: 0
    case .failed: 1
    case .working: 2
    case .unread: 3
    case .idle: 4
    }
  }

  /// A short label, for tooltips and accessibility.
  public var label: String {
    switch self {
    case .needsYou: "Needs you"
    case .failed: "Failed"
    case .working: "Running"
    case .unread: "Unread"
    case .idle: "Idle"
    }
  }

  /// Whether `lhs` is more urgent than `rhs`.
  public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

// MARK: - SessionFamilyInfo

/// A session's nested-agent family (the core's `SessionFamily`): independent sessions grouped
/// under a representative for navigation. Only the viewer's own sessions carry one.
public typealias SessionFamilyInfo = OmnigentCoreFFI.SessionFamily

nonisolated extension OmnigentCoreFFI.SessionFamily {
  /// The representative: the oldest active member, else the oldest kept one.
  public var representativeID: String? {
    get { representativeId }
    set { representativeId = newValue }
  }

  /// The viewer pinned the family.
  public var isPinned: Bool {
    get { pinned }
    set { pinned = newValue }
  }

  /// Creates a family using UI property names.
  /// - Parameters:
  ///   - id: The family id.
  ///   - representativeID: The representative's session id.
  ///   - representativeTitle: The representative's title.
  ///   - isPinned: The viewer pinned the family.
  ///   - pinnedAt: The family pin's sort value.
  public init(
    id: String, representativeID: String? = nil, representativeTitle: String? = nil,
    isPinned: Bool = false, pinnedAt: String? = nil
  ) {
    self.init(
      id: id, representativeId: representativeID, representativeTitle: representativeTitle,
      pinned: isPinned, pinnedAt: pinnedAt)
  }
}

nonisolated extension SessionSummary {
  /// The representative a nested member hangs under; `nil` for a representative or any other
  /// session. A nested member's pin, project and drag are its representative's.
  public var nestedUnder: String? {
    isNestedMember ? family?.representativeID : nil
  }

  /// The key a saved order places it by: its family's, so the family moves as one.
  var orderKey: String { family?.id ?? id }
}

// MARK: - SessionProject

/// A project (folder) in the sidebar's Projects section.
nonisolated public struct SessionProject: Hashable, Sendable, Identifiable {
  /// Stable id: the project id, or the name of a label-only project.
  public var id: String
  /// Display name.
  public var name: String
  /// Its sessions, in the core's order.
  public var sessionIds: [String]
  /// The server's project id; `nil` for a legacy label-only project.
  public var projectID: String?
  /// An emoji icon, shown instead of the folder.
  public var icon: String?
  /// Whether this folder silences its sessions.
  public var isMuted: Bool
  /// It stands in for a project the viewer doesn't have yet, to hold other users' automation
  /// runs: it has no menu, board, drag or drop.
  public var isPlaceholder = false

  /// A row's project label when the enclosing folder does not already identify it.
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
    guard let name = info.projectLabel, !name.isEmpty else { return nil }
    return Self(id: name, name: name, sessionIds: [])
  }

  /// Creates a project.
  /// - Parameters:
  ///   - id: Project id.
  ///   - name: Name.
  ///   - sessionIds: Session ids.
  ///   - projectID: The server's id, when first-class.
  ///   - icon: An emoji icon.
  ///   - isMuted: Whether this folder silences its sessions.
  public init(
    id: String, name: String, sessionIds: [String], projectID: String? = nil, icon: String? = nil,
    isMuted: Bool = false
  ) {
    self.id = id
    self.name = name
    self.sessionIds = sessionIds
    self.projectID = projectID
    self.icon = icon
    self.isMuted = isMuted
  }
}

// MARK: - SessionRowPullRequest

/// The PR a row's tooltip names, as the server last stored it, backed by the core's
/// ``OmnigentCoreFFI/RowPullRequest``.
nonisolated public struct SessionRowPullRequest: Hashable, Sendable {
  /// The core pull request record.
  public var record: OmnigentCoreFFI.RowPullRequest

  /// Its number.
  public var number: UInt64 {
    get { record.number }
    set { record.number = newValue }
  }
  /// "Open", "Draft", "Merged" or "Closed"; `nil` before its host fetched it.
  public var status: String? {
    get {
      switch record.status {
      case .open: "Open"
      case .draft: "Draft"
      case .merged: "Merged"
      case .closed: "Closed"
      case .unknown: nil
      }
    }
    set { record.status = Self.statusValue(newValue) }
  }
  /// When its host last fetched it.
  public var checkedAt: Date? {
    get { record.checkedAt.map { Date(timeIntervalSince1970: TimeInterval($0)) } }
    set { record.checkedAt = newValue.map { Int64($0.timeIntervalSince1970) } }
  }

  /// Wraps a core pull request record directly.
  public init(_ record: OmnigentCoreFFI.RowPullRequest) {
    self.record = record
  }

  /// Creates a PR from UI values.
  public init(number: UInt64, status: String? = nil, checkedAt: Date? = nil) {
    record = OmnigentCoreFFI.RowPullRequest(
      number: number, status: Self.statusValue(status),
      checkedAt: checkedAt.map { Int64($0.timeIntervalSince1970) })
  }

  private static func statusValue(_ label: String?) -> PullRequestStatus {
    switch label?.lowercased() {
    case "open": .open
    case "draft": .draft
    case "merged": .merged
    case "closed": .closed
    default: .unknown
    }
  }
}
