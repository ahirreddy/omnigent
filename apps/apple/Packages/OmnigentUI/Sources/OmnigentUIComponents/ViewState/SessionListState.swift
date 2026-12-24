public import Foundation
public import OmnigentCoreFFI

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
    switch self {
    case .idle: "idle"
    case .running: "running"
    case .needsResponse: "needsResponse"
    }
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
  /// Identity initializer for callers converting from the core record.
  public init(_ filter: Self) { self = filter }
  /// The filter itself.
  public var id: Self { self }
  /// Stable wire filter name.
  public var rawValue: String { metadata.raw }
  /// Display title.
  public var title: String { metadata.title }
  /// SF Symbol for the filter.
  public var systemImage: String { metadata.symbol }
  private var metadata: (raw: String, title: String, symbol: String) {
    switch self {
    case .all: ("all", "All sessions", "tray.full")
    case .running: ("running", "Running", "circle.dotted.circle")
    case .needsResponse: ("needsResponse", "Needs you", "hand.raised")
    case .archived: ("archived", "Archived", "archivebox")
    }
  }
}
/// Load phase of a session list.
nonisolated public enum SessionListPhase: Hashable, Sendable {
  case loaded
  case loading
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
    (self.sessions, self.filter, self.unreadIds) = (sessions, filter, unreadIds)
    (self.attentionCounts, self.filterCounts, self.phase) = (attentionCounts, filterCounts, phase)
    self.now = now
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
    (self.setPinned, self.setArchived, self.rename) = (setPinned, setArchived, rename)
    (self.setUnread, self.share, self.fork) = (setUnread, share, fork)
    (self.moveToProject, self.stop, self.delete) = (moveToProject, stop, delete)
    (self.leave, self.openInNewWindow, self.webURL) = (leave, openInNewWindow, webURL)
    (self.newSession, self.retry) = (newSession, retry)
  }
}

// MARK: - SessionGroupSort
/// Ordering mode for a sidebar group (Pinned or a project).
nonisolated public enum SessionGroupSort: String, Hashable, Sendable, CaseIterable, Codable {
  case recent
  case name
  case created
  case custom
  /// Menu display title.
  public var title: String {
    switch self {
    case .recent: "Recent activity"
    case .name: "Name"
    case .created: "Date created"
    case .custom: "Custom"
    }
  }
}
/// Sidebar group with independent session sorting.
nonisolated public enum SessionGroup: Hashable, Sendable {
  case pinned
  case project(String)
  /// Persistence key for this group's sort and custom order.
  public var key: String {
    switch self {
    case .pinned: "pinned"
    case .project(let id): "project:\(id)"
    }
  }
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
    let hidesSessions = isSearching || state.quickFilter != nil || state.display.show == .archived
    let complete = state.projects.filter { project in
      !hidesSessions && customOrder[SessionGroup.project(project.id).key] != nil
        && state.paging.loadedProjects.contains(project.id)
        && !state.paging.projectsWithMore.contains(project.id)
    }
    if state.projectSort != nil { keep(projects: Set(state.projects.map(\.id))) }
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
  func ordered(
    _ sessions: [SessionSummary], createdAt: (SessionSummary) -> Int64, custom: [String]
  ) -> [SessionSummary] {
    switch self {
    case .recent: return Self.stablySorted(sessions) { $0.updatedAt > $1.updatedAt }
    case .name:
      return Self.stablySorted(sessions) {
        $0.title.localizedStandardCompare($1.title) == .orderedAscending
      }
    case .created: return Self.stablySorted(sessions) { createdAt($0) > createdAt($1) }
    case .custom:
      let place = Dictionary(
        zip(custom, custom.indices), uniquingKeysWith: { first, _ in first })
      return sessions.filter { place[$0.orderKey] == nil }
        + Self.stablySorted(sessions.filter { place[$0.orderKey] != nil }) {
          (place[$0.orderKey] ?? 0) < (place[$1.orderKey] ?? 0)
        }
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
    let to =
      switch move {
      case .upOne: from - 1
      case .downOne: from + 1
      case .top: 0
      case .bottom: count - 1
      }
    return indices.contains(to) ? reordered(moving: id, onto: self[to].id) : []
  }
}

// MARK: - SessionAttention
nonisolated extension OmnigentCoreFFI.AttentionState: @retroactive CaseIterable,
  @retroactive Comparable
{
  /// All attention states in urgency precedence order.
  public static let allCases: [Self] = [.needsYou, .failed, .working, .unread, .idle]
  /// Identity initializer for callers converting from the core record.
  public init(_ state: Self) { self = state }
  /// Derives attention state from list status and optional failure message.
  public init(status: SessionListStatus, failure: String?) {
    switch status {
    case .needsResponse: self = .needsYou
    case .running: self = .working
    case .idle: self = failure == nil ? .idle : .failed
    }
  }
  /// Precedence rank (`0` is most urgent).
  public var rawValue: Int { metadata.rank }
  /// Short accessibility and tooltip label.
  public var label: String { metadata.label }
  /// Orders more urgent states first.
  public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
  private var metadata: (rank: Int, label: String) {
    switch self {
    case .needsYou: (0, "Needs you")
    case .failed: (1, "Failed")
    case .working: (2, "Running")
    case .unread: (3, "Unread")
    case .idle: (4, "Idle")
    }
  }
}

// MARK: - SessionFamilyInfo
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

// MARK: - SessionProject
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
    guard let name = info.projectLabel, !name.isEmpty else { return nil }
    return Self(id: name, name: name, sessionIds: [])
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

// MARK: - SessionRowPullRequest
/// Stored PR summary shown in a sidebar row tooltip, backed by ``OmnigentCoreFFI/RowPullRequest``.
nonisolated public struct SessionRowPullRequest: Hashable, Sendable {
  /// Core pull request record.
  public var record: OmnigentCoreFFI.RowPullRequest
  /// Pull request number.
  public var number: UInt64 { record.number }
  /// Display status label (`"Open"`, `"Draft"`, `"Merged"`, `"Closed"`), or `nil`.
  public var status: String? {
    switch record.status {
    case .open: "Open"
    case .draft: "Draft"
    case .merged: "Merged"
    case .closed: "Closed"
    case .unknown: nil
    }
  }
  /// Timestamp when the host last fetched this PR.
  public var checkedAt: Date? { record.checkedAt?.unixDate }
  /// Wraps a core pull request record directly.
  public init(_ record: OmnigentCoreFFI.RowPullRequest) { self.record = record }
}
