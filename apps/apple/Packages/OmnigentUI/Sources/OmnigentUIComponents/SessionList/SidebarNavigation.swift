public import Foundation
import OmnigentCoreFFI

enum SidebarNavigationItem: Hashable {
  static let pagesFailureText = "Couldn\u{2019}t load Automations and other pages"

  case newSession, automations, workflows, pagesFailure, inbox, gadgets, canvas, usage
  case grid(SidebarGrid)
  case gadget(GadgetPin)
  case extensionPage(SidebarExtensionEntry)
  case filter(SessionFilter)

  static func rows(_ state: SidebarViewState, gadgets: SidebarGadgets?, filters: Bool) -> [Self] {
    var rows: [Self] = [.newSession]
    if state.showsAutomations { rows.append(.automations) }
    if state.showsWorkflows { rows.append(.workflows) }
    if state.pagesFailure != nil { rows.append(.pagesFailure) }
    rows.append(.inbox)
    if let gadgets {
      rows.append(.gadgets)
      rows += gadgets.snapshot.pins.map(Self.gadget)
    }
    if state.showsCanvas { rows.append(.canvas) }
    rows += state.extensionEntries.map(Self.extensionPage)
    if state.showsUsage { rows.append(.usage) }
    if filters { rows += [.filter(.running), .filter(.needsResponse)] }
    return rows
  }

  struct LabelInfo: Equatable {
    var title: String
    var symbol: String
    var identifier: String
  }

  var labelInfo: LabelInfo? {
    switch self {
    case .newSession:
      .init(
        title: String(localized: "New session"), symbol: "plus.bubble",
        identifier: "sidebar-new-session")
    case .automations:
      .init(
        title: String(localized: "Automations"), symbol: "clock", identifier: "sidebar-automations")
    case .workflows:
      .init(
        title: String(localized: "Workflows"), symbol: "flowchart", identifier: "sidebar-workflows")
    case .inbox:
      .init(title: String(localized: "Inbox"), symbol: "tray", identifier: "sidebar-inbox")
    case .canvas:
      .init(
        title: String(localized: "Canvas"), symbol: "square.grid.2x2", identifier: "sidebar-canvas")
    case .usage:
      .init(title: String(localized: "Usage"), symbol: "creditcard", identifier: "sidebar-usage")
    case .grid(let grid): grid.labelInfo
    case .extensionPage(let entry):
      .init(
        title: entry.label, symbol: entry.systemImage, identifier: "sidebar-extension-\(entry.id)")
    case .filter(let filter):
      .init(
        title: filter.title, symbol: filter.systemImage,
        identifier: "quick-filter-\(filter.rawValue)")
    case .gadgets:
      .init(
        title: String(localized: "Gadgets"), symbol: "rectangle.3.group",
        identifier: "sidebar-gadgets")
    case .gadget(let pin):
      .init(title: pin.name, symbol: "pin", identifier: "sidebar-gadget-" + pin.id)
    case .pagesFailure: nil
    }
  }

  var indent: CGFloat { if case .gadget = self { 12 } else { 0 } }
  var title: String? { destination == nil ? nil : labelInfo?.title }

  func isSelected(in state: SidebarViewState, selection: SidebarDestination?) -> Bool {
    if case .filter(let filter) = self { return state.quickFilter == filter }
    return destination != nil && selection == destination
      && !(self == .newSession && state.composesInFolder)
  }

  var destination: SidebarDestination? {
    switch self {
    case .newSession: .newSession
    case .inbox: .inbox
    case .automations: .automations
    case .workflows: .workflows
    case .canvas: .canvas
    case .usage: .usage
    case .grid(let grid): .grid(grid.id)
    case .extensionPage(let entry): entry.destination
    case .pagesFailure, .gadgets, .gadget, .filter: nil
    }
  }
}

nonisolated extension SessionFilter {
  func sidebarHelp(active: Bool) -> String { active ? "Show all sessions" : "Show only: \(title)" }
  func sidebarHint(active: Bool) -> String {
    active ? "Shows all sessions" : "Shows only these sessions"
  }
}

struct SidebarNavigationSource {
  let item: SidebarNavigationItem
  let label: SidebarNavigationItem.LabelInfo
  let selected: Bool
  var snapshotBadge: String?
  var liveBadge: (@MainActor () -> String?)?
  var refreshPins: (@MainActor () -> Void)?
  var toggle: (@MainActor () -> Void)?
  var deleteGrid: (@MainActor () -> Void)?
  var help: String?
  var hint: String?

  private static func badgeText(_ count: Int?) -> String? {
    count.flatMap { $0 > 0 ? String($0) : nil }
  }

  init?(
    _ item: SidebarNavigationItem, state: SidebarViewState, selection: SidebarDestination?,
    actions: SidebarActions, gadgets: SidebarGadgets? = nil
  ) {
    guard let label = item.labelInfo else { return nil }
    self.item = item
    self.label = label
    selected = item.isSelected(in: state, selection: selection)
    switch item {
    case .gadgets:
      guard let gadgets else { return nil }
      toggle = { gadgets.action(nil) }
      refreshPins = gadgets.action.refresh
      help = gadgets.snapshot.failure
      hint = help
    case .gadget(let pin):
      guard let gadgets else { return nil }
      toggle = { gadgets.action.openPin(pin.id) }
    case .grid(let grid): deleteGrid = grid.deleteAction(in: actions)
    case .inbox:
      snapshotBadge = state.counts.inboxBadge
      if let live = actions.live { liveBadge = { live.inboxBadge() } }
    case .filter(let filter):
      guard let set = actions.setQuickFilter else { return nil }
      let active = selected
      snapshotBadge = Self.badgeText(state.list.filterCounts[filter])
      if let live = actions.live { liveBadge = { Self.badgeText(live.filterCount(filter)) } }
      toggle = { set(active ? nil : filter) }
      help = filter.sidebarHelp(active: active)
      hint = filter.sidebarHint(active: active)
    default: break
    }
  }
}

/// Visible sidebar row order for session navigation and numbered shortcuts.
public enum SidebarNavigationOrder {
  static let collapsedSectionsKey = "omnigent:sidebar-collapsed-sections"
  static let expandedProjectsKey = "omnigent:sidebar-expanded-projects"

  nonisolated static func scoped(_ key: String, account: String?) -> String {
    account.map { "\(key):\($0)" } ?? key
  }

  /// Adopts legacy device-wide disclosures for the first identified account.
  @MainActor public static func adoptLegacyDisclosures(
    for account: String, defaults: UserDefaults = .standard
  ) {
    let owner = "omnigent:sidebar-legacy-disclosure-account"
    guard defaults.string(forKey: owner) == nil else { return }
    for key in [expandedProjectsKey, collapsedSectionsKey, ProjectShowAll.key] {
      if let text = defaults.string(forKey: key) {
        let target = scoped(key, account: account)
        if defaults.object(forKey: target) == nil { defaults.set(text, forKey: target) }
      }
    }
    defaults.set(account, forKey: owner)
  }

  /// Saved expanded project folder IDs for `account`.
  public static func expandedProjects(account: String? = nil, defaults: UserDefaults = .standard)
    -> Set<String>
  {
    lines(defaults.string(forKey: scoped(expandedProjectsKey, account: account)))
  }

  /// Visible session IDs top to bottom across open sections and expanded projects.
  @MainActor public static func sessionIDs(
    _ state: SidebarViewState, defaults: UserDefaults = .standard
  ) -> [String] {
    sessionIDs(
      state,
      collapsed: lines(
        defaults.string(forKey: scoped(collapsedSectionsKey, account: state.disclosureAccount))),
      expandedProjects: expandedProjects(account: state.disclosureAccount, defaults: defaults),
      defaults: defaults)
  }

  /// First ten unique non-draft visible session IDs for numbered keyboard shortcuts.
  @MainActor public static func numberedIDs(
    _ state: SidebarViewState, defaults: UserDefaults = .standard
  ) -> [String] {
    numbered(sessionIDs(state, defaults: defaults), drafts: Set(state.nestedDrafts.keys))
  }

  static func numbered(_ ids: [String], drafts: Set<String>) -> [String] {
    var seen = Set<String>()
    return Array(ids.filter { !drafts.contains($0) && seen.insert($0).inserted }.prefix(10))
  }

  /// Visible session IDs in the Pinned section, or empty while Pinned is collapsed.
  @MainActor public static func pinnedIDs(
    _ state: SidebarViewState, defaults: UserDefaults = .standard
  ) -> [String] {
    let collapsed = lines(
      defaults.string(forKey: scoped(collapsedSectionsKey, account: state.disclosureAccount)))
    guard let pinned = SidebarSections.sections(state).first(where: \.isPinned),
      !collapsed.contains(pinned.title)
    else { return [] }
    return state.visibleRows(pinned.sessions, in: .section(pinned.title)).map(\.id)
  }

  /// Saved-order IDs top to bottom for Pinned or a project group.
  public static func groupIDs(_ group: SessionGroup, in state: SidebarViewState) -> [String] {
    SidebarSections.orderIDs(SidebarSections.units(of: group, in: state), in: group)
  }

  /// Returns the session `offset` rows from `current`, wrapping at the ends.
  public static func step(from current: String?, by offset: Int, in ids: [String]) -> String? {
    guard !ids.isEmpty else { return nil }
    guard let current, let index = ids.firstIndex(of: current) else {
      return offset > 0 ? ids.first : ids.last
    }
    let next = ids[((index + offset) % ids.count + ids.count) % ids.count]
    return next == current ? nil : next
  }

  /// Expands any collapsed section, project folder, or family hiding `sessionID`.
  @MainActor public static func reveal(
    _ sessionID: String, in state: SidebarViewState, defaults: UserDefaults = .standard
  ) -> Set<String> {
    let family = state.list.sessions.first { $0.id == sessionID }?.family?.id ?? sessionID
    let sections = SidebarSections.sections(state)
    let folder = state.projects.first { $0.sessionIds.contains(sessionID) }
    let scopes =
      sections.map { SidebarFamilyScope.section($0.title) }
      + state.projects.map { SidebarFamilyScope.project($0.id) }
    let section =
      folder != nil
      ? sections.first(where: \.isProjects)
      : sections.first { $0.sessions.contains { $0.id == sessionID } }
    if let section {
      let key = scoped(collapsedSectionsKey, account: state.disclosureAccount)
      defaults.set(
        lines(defaults.string(forKey: key)).subtracting([section.title]).sorted().joined(
          separator: "\n"), forKey: key)
    }
    if let folder {
      let key = scoped(expandedProjectsKey, account: state.disclosureAccount)
      defaults.set(
        lines(defaults.string(forKey: key)).union([folder.id]).sorted().joined(separator: "\n"),
        forKey: key)
    }
    return state.collapsedFamilies.subtracting(scopes.map { $0.key(family: family) })
  }

  static func sessionIDs(
    _ state: SidebarViewState, collapsed: Set<String>, expandedProjects: Set<String>,
    shownInProject: [String: Int] = [:], defaults: UserDefaults = .standard
  ) -> [String] {
    let index = SidebarFamilies.Index(state.list.sessions)
    let open = SidebarSections.sections(state, index: index).filter {
      !collapsed.contains($0.title)
    }
    return open.flatMap { (section: SidebarSections.Section) -> [String] in
      guard section.isProjects else {
        return state.visibleRows(section.sessions, in: .section(section.title)).map(\.id)
      }
      return state.projects.filter { expandedProjects.contains($0.id) }.flatMap { project in
        let members = SidebarSections.sessions(of: project, in: state, index: index)
        let count = ProjectFolderPaging.visibleCount(
          count: members.count,
          shown: shownInProject[project.id]
            ?? ProjectShowAll.shown(project.id, account: state.disclosureAccount, in: defaults),
          selectedIndex: nil)
        return state.visibleRows(members.prefix(count), in: .project(project.id)).map(\.id)
      }
    }
  }

  static func lines(_ text: String?) -> Set<String> {
    Set((text ?? "").split(separator: "\n").map(String.init))
  }
}

nonisolated extension SidebarViewState {
  var composesInFolder: Bool {
    composingFolderID.map { id in projects.contains { $0.id == id } } ?? false
  }

  /// Returns the navigation destination for `session`, reopening provisional nested drafts.
  public func destination(of session: SessionSummary) -> SidebarDestination {
    nestedDrafts[session.id].map { .nestedSession(sourceID: $0) } ?? .session(session.id)
  }

  @MainActor func rowActions(_ session: SessionSummary, _ actions: SessionListActions)
    -> SessionListActions
  {
    guard nestedDrafts[session.id] != nil else {
      var sessionActions = actions
      sessionActions.deleteNestedDraft = nil
      return sessionActions
    }
    var draftActions = SessionListActions()
    draftActions.deleteNestedDraft = actions.deleteNestedDraft
    return draftActions
  }
}

/// Tracks rows whose sidebar placement depends on draft marks in status grouping or filters.
nonisolated public struct SidebarDraftRows {
  private let index: SidebarFamilies.Index
  private let families: [String: [SessionSummary]]
  private let filters: SidebarSessionFilters
  private let projectIDs: [String: String]

  /// Builds a lookup when the current grouping or saved filter uses a session's status.
  public init?(_ state: SidebarViewState, filters: SidebarSessionFilters) {
    guard state.display.groupBy == .status || filters.status != nil else { return nil }
    index = SidebarFamilies.Index(state.list.sessions)
    self.filters = filters
    projectIDs = filters.projectIDs(in: state)
    var families: [String: [SessionSummary]] = [:]
    if state.display.groupBy == .status {
      for row in state.list.sessions where !index.pinnedIDs.contains(row.id) {
        if let family = row.family { families[family.id, default: []].append(row) }
      }
    }
    self.families = families
  }

  /// Whether changed draft marks moved a visible row or changed its filter membership.
  public func moved(_ ids: Set<String>, from previous: SidebarViewState, to next: SidebarViewState)
    -> Bool
  {
    var checkedFamilies = Set<String>()
    for id in ids {
      guard let row = index.loaded[id],
        SidebarSections.statusTitle(row, state: previous)
          != SidebarSections.statusTitle(row, state: next)
      else { continue }
      if filters.status != nil,
        filters.matches(row, in: previous, projectID: projectIDs[id])
          != filters.matches(row, in: next, projectID: projectIDs[id])
      {
        return true
      }
      guard next.display.groupBy == .status, !index.pinnedIDs.contains(id) else { continue }
      guard let family = row.family?.id, let members = families[family] else { return true }
      if checkedFamilies.insert(family).inserted,
        status(of: members, in: previous) != status(of: members, in: next)
      {
        return true
      }
    }
    return false
  }

  private func status(of members: [SessionSummary], in state: SidebarViewState) -> String? {
    let titles = Set(members.map { SidebarSections.statusTitle($0, state: state) })
    return SidebarSections.statusTitles.first(where: titles.contains)
  }
}

nonisolated enum SidebarSections {
  struct Section: Identifiable, Hashable {
    let title: String
    var sessions: [SessionSummary]
    var isProjects = false
    var showsDisplayMenu = false
    var isPinned = false
    var id: String { title }
  }

  static let statusTitles = ["Needs attention", "Unread", "Working", "Draft", "Done"]
  static let dateBuckets = [
    "today", "yesterday", "in the last 7 days", "in the last 30 days", "earlier",
  ]

  static func recents(_ state: SidebarViewState, limit: Int = 10) -> [SessionSummary] {
    guard limit > 0 else { return [] }
    let roots = state.list.sessions.lazy.filter {
      !$0.isNestedMember && !$0.isAutomationRun && !$0.isArchived
        && state.nestedDrafts[$0.id] == nil
    }
    var candidates: [SessionSummary] = []
    var unpinned = 0
    for row in roots {
      candidates.append(row)
      if !row.isPinned { unpinned += 1 }
      if unpinned >= limit { break }
    }
    return Array(order(candidates, by: .recent, state: state).prefix(limit))
  }

  static func sections(
    _ state: SidebarViewState, calendar: Calendar = .current, index: SidebarFamilies.Index? = nil
  ) -> [Section] {
    let pinnedIDs = index?.pinnedIDs ?? SidebarFamilies.pinnedIDs(state.list.sessions)
    let pinned = pinned(state, pinnedIDs: pinnedIDs)
    let unpinned =
      pinnedIDs.isEmpty
      ? state.list.sessions : state.list.sessions.filter { !pinnedIDs.contains($0.id) }
    let rest =
      state.display.sortBy == .created ? order(unpinned, by: .created, state: state) : unpinned
    guard state.display.groupBy != .default else {
      return defaultSections(pinned: pinned, rest: rest, state: state)
    }
    let groups: [Section] =
      switch state.display.groupBy {
      case .default, .status: statusSections(rest, state: state)
      case .harness: harnessSections(rest, state: state)
      case .created, .updated: dateSections(rest, state: state, calendar: calendar)
      }
    return (pinned.isEmpty ? [] : [Section(title: "Pinned", sessions: pinned, isPinned: true)])
      + groups
  }

  private static func order(
    _ sessions: [SessionSummary], by sort: SessionGroupSort, custom: [String] = [],
    state: SidebarViewState
  ) -> [SessionSummary] {
    sort.ordered(sessions, createdAt: state.createdAt, custom: custom)
  }

  private static func families(_ sessions: [SessionSummary], state: SidebarViewState)
    -> [SessionSummary]
  {
    SidebarFamilies.ordered(sessions, createdAt: state.createdAt)
  }

  static func pinned(_ state: SidebarViewState) -> [SessionSummary] {
    pinned(state, pinnedIDs: SidebarFamilies.pinnedIDs(state.list.sessions))
  }

  private static func pinned(_ state: SidebarViewState, pinnedIDs: Set<String>) -> [SessionSummary]
  {
    guard !pinnedIDs.isEmpty else { return [] }
    return families(
      order(
        state.list.sessions.filter { pinnedIDs.contains($0.id) }, by: state.sort(of: .pinned),
        state: state), state: state)
  }

  static func sessions(of project: SessionProject, in state: SidebarViewState) -> [SessionSummary] {
    sessions(of: project, in: state, index: SidebarFamilies.Index(state.list.sessions))
  }

  static func sessions(
    of project: SessionProject, in state: SidebarViewState, index: SidebarFamilies.Index,
    ordered: Bool = true
  ) -> [SessionSummary] {
    let sessions = project.sessionIds.compactMap {
      index.pinnedIDs.contains($0) ? nil : index.loaded[$0]
    }
    guard ordered else { return sessions }
    let group = SessionGroup.project(project.id)
    let sort = state.sort(of: group)
    guard sort != .recent else { return families(sessions, state: state) }
    return families(
      order(
        sessions, by: sort, custom: state.groupSorts.customOrder[group.key] ?? [], state: state),
      state: state)
  }

  static func rows(of group: SessionGroup, in state: SidebarViewState) -> [SessionSummary] {
    switch group {
    case .pinned: pinned(state)
    case .project(let id):
      state.projects.first { $0.id == id }.map { sessions(of: $0, in: state) } ?? []
    }
  }

  private static func defaultSections(
    pinned: [SessionSummary], rest sessions: [SessionSummary], state: SidebarViewState
  ) -> [Section] {
    let inProject = Set(state.projects.flatMap(\.sessionIds))
    var shared: [SessionSummary] = []
    var rest: [SessionSummary] = []
    for session in sessions where !inProject.contains(session.id) {
      if state.rowInfo[session.id]?.isShared == true {
        shared.append(session)
      } else {
        rest.append(session)
      }
    }
    var result: [Section] = []
    if !pinned.isEmpty { result.append(Section(title: "Pinned", sessions: pinned, isPinned: true)) }
    result.append(Section(title: "Projects", sessions: [], isProjects: true))
    if !shared.isEmpty { result.append(Section(title: "Shared", sessions: shared)) }
    result.append(
      Section(title: "Sessions", sessions: families(rest, state: state), showsDisplayMenu: true))
    return result
  }

  private static func statusSections(_ sessions: [SessionSummary], state: SidebarViewState)
    -> [Section]
  {
    let buckets = buckets(sessions, rule: .earliest(order: statusTitles), state: state) {
      statusTitle($0, state: state)
    }
    return withMenu(
      statusTitles.map { Section(title: $0, sessions: buckets[$0] ?? []) }, keepEmpty: "Working")
  }

  private static func buckets(
    _ sessions: [SessionSummary], rule: SidebarFamilies.GroupRule, state: SidebarViewState,
    title: (SessionSummary) -> String
  ) -> [String: [SessionSummary]] {
    let titles = SidebarFamilies.groupTitles(
      sessions, rule: rule, createdAt: state.createdAt, title: title)
    var buckets: [String: [SessionSummary]] = [:]
    for session in sessions {
      buckets[titles[session.id] ?? title(session), default: []].append(session)
    }
    return buckets.mapValues { families($0, state: state) }
  }

  static func statusTitle(_ session: SessionSummary, state: SidebarViewState) -> String {
    switch session.attention {
    case .needsYou, .failed: return "Needs attention"
    case .working: return "Working"
    case .unread, .idle:
      if session.attention == .unread || state.list.unreadIds.contains(session.id) {
        return "Unread"
      }
      return state.rowInfo[session.id]?.hasDraft == true ? "Draft" : "Done"
    }
  }

  private static func harnessSections(_ sessions: [SessionSummary], state: SidebarViewState)
    -> [Section]
  {
    let buckets = buckets(sessions, rule: .head, state: state) {
      HarnessAppearance(harness: state.rowInfo[$0.id]?.harness).label
    }
    let order = buckets.keys.sorted { $0.localizedCompare($1) == .orderedAscending }
    return withMenu(order.map { Section(title: $0, sessions: buckets[$0] ?? []) })
  }

  private static func dateSections(
    _ sessions: [SessionSummary], state: SidebarViewState, calendar: Calendar
  ) -> [Section] {
    let dates = DateBuckets(now: state.list.now ?? Date(), calendar: calendar)
    let prefix = state.display.groupBy.title
    let isCreated = state.display.groupBy == .created
    let buckets = buckets(sessions, rule: isCreated ? .head : .first, state: state) { session in
      dates.bucket(
        for: Date(
          timeIntervalSince1970: TimeInterval(
            isCreated ? state.createdAt(session) : session.updatedAt)))
    }
    return withMenu(
      dateBuckets.compactMap { b in
        buckets[b].map { Section(title: "\(prefix) \(b)", sessions: $0) }
      })
  }

  struct DateBuckets {
    private let today: Date
    private let yesterday: Date
    private let week: Date
    private let month: Date
    init(now: Date, calendar: Calendar) {
      let midnight = calendar.startOfDay(for: now)
      today = midnight
      yesterday = calendar.date(byAdding: .day, value: -1, to: midnight) ?? now
      week = calendar.date(byAdding: .day, value: -7, to: midnight) ?? now
      month = calendar.date(byAdding: .day, value: -30, to: midnight) ?? now
    }
    func bucket(for date: Date) -> String {
      if date >= today { return "today" }
      if date >= yesterday { return "yesterday" }
      if date >= week { return "in the last 7 days" }
      if date >= month { return "in the last 30 days" }
      return "earlier"
    }
  }

  private static func withMenu(_ sections: [Section], keepEmpty: String? = nil) -> [Section] {
    var result = sections.filter { !$0.sessions.isEmpty || $0.title == keepEmpty }
    if result.isEmpty { result = [Section(title: "Sessions", sessions: [])] }
    result[0].showsDisplayMenu = true
    return result
  }
}
