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

  var indent: CGFloat {
    if case .gadget = self { return 12 }
    return 0
  }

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
  func sidebarHelp(active: Bool) -> String {
    active ? "Show all sessions" : "Show only: \(title)"
  }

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

  private mutating func bindInbox(_ counts: SidebarCounts, live: SidebarLive?) {
    snapshotBadge = counts.inboxBadge
    if let live { liveBadge = { live.inboxBadge() } }
  }

  private mutating func bindFilter(_ filter: SessionFilter, count: Int?, live: SidebarLive?) {
    snapshotBadge = Self.badgeText(count)
    if let live { liveBadge = { Self.badgeText(live.filterCount(filter)) } }
  }

  private static func badgeText(_ count: Int?) -> String? {
    guard let count, count > 0 else { return nil }
    return String(count)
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
      bindInbox(state.counts, live: actions.live)
    case .filter(let filter):
      guard let set = actions.setQuickFilter else { return nil }
      let active = selected
      bindFilter(filter, count: state.list.filterCounts[filter], live: actions.live)
      toggle = { set(active ? nil : filter) }
      help = filter.sidebarHelp(active: active)
      hint = filter.sidebarHint(active: active)
    default: break
    }
  }
}

// MARK: - SidebarNavigationOrder

/// The sidebar's rows in the order the user sees them, for Previous and Next Session and the
/// numbered session keys (the web's `useSessionNumberHotkeys`).
public enum SidebarNavigationOrder {
  /// Collapsed section titles, newline-separated (the sidebar's `@AppStorage`).
  static let collapsedSectionsKey = "omnigent:sidebar-collapsed-sections"
  /// Expanded project ids, newline-separated (the sidebar's `@AppStorage`).
  static let expandedProjectsKey = "omnigent:sidebar-expanded-projects"

  nonisolated static func scoped(_ key: String, account: String?) -> String {
    account.map { "\(key):\($0)" } ?? key
  }

  /// Adopts the old device-wide choices for the first identified workspace that opens them.
  /// - Parameters:
  ///   - account: The server and viewer restoring their sidebar.
  ///   - defaults: The preference store.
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

  /// The project folders the sidebar keeps open, as it saved them.
  /// - Parameters:
  ///   - account: The server and viewer, if supplied.
  ///   - defaults: Where the sidebar keeps them.
  /// - Returns: Their ids.
  public static func expandedProjects(account: String? = nil, defaults: UserDefaults = .standard)
    -> Set<String>
  {
    lines(defaults.string(forKey: scoped(expandedProjectsKey, account: account)))
  }

  /// Session ids top to bottom, open sections and expanded projects only.
  /// - Parameters:
  ///   - state: The sidebar.
  ///   - defaults: Where the sidebar keeps its collapsed sections and expanded projects.
  /// - Returns: The ids.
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

  /// The sessions Control-Command-1 to 9 and 0 open: the first ten rows on screen, top to
  /// bottom, once each and without unsent nested-agent drafts (the web's numbered rows).
  /// - Parameters:
  ///   - state: The sidebar.
  ///   - defaults: Where the sidebar keeps its collapsed sections and expanded projects.
  /// - Returns: Up to ten ids.
  @MainActor public static func numberedIDs(
    _ state: SidebarViewState, defaults: UserDefaults = .standard
  ) -> [String] {
    numbered(sessionIDs(state, defaults: defaults), drafts: Set(state.nestedDrafts.keys))
  }

  static func numbered(_ ids: [String], drafts: Set<String>) -> [String] {
    var seen = Set<String>()
    return Array(ids.filter { !drafts.contains($0) && seen.insert($0).inserted }.prefix(10))
  }

  /// The Pinned section's ids in order, without the members of collapsed families; none while
  /// it is collapsed, as on the web.
  /// - Parameters:
  ///   - state: The sidebar.
  ///   - defaults: Where the sidebar keeps its collapsed sections.
  /// - Returns: The ids.
  @MainActor public static func pinnedIDs(
    _ state: SidebarViewState, defaults: UserDefaults = .standard
  ) -> [String] {
    let collapsed = lines(
      defaults.string(forKey: scoped(collapsedSectionsKey, account: state.disclosureAccount)))
    let pinned = SidebarSections.sections(state).first(where: \.isPinned)
    guard let pinned, !collapsed.contains(pinned.title) else { return [] }
    return state.visibleRows(pinned.sessions, in: .section(pinned.title))
      .map(\.id)
  }

  /// A group's saved-order ids top to bottom, as its sort shows them: a project's families by
  /// their ids, once each, and Pinned's pins.
  /// - Parameters:
  ///   - group: Pinned, or a project.
  ///   - state: The sidebar.
  /// - Returns: The ids.
  public static func groupIDs(_ group: SessionGroup, in state: SidebarViewState) -> [String] {
    SidebarSections.orderIDs(SidebarSections.units(of: group, in: state), in: group)
  }

  /// The session `offset` rows from `current`, wrapping at the ends. Off the list, forward
  /// enters at the top and back at the bottom.
  /// - Parameters:
  ///   - current: The open session, if any.
  ///   - offset: `1` for next, `-1` for previous.
  ///   - ids: The sidebar's order.
  /// - Returns: The session to open, or `nil` when there is none to move to.
  public static func step(from current: String?, by offset: Int, in ids: [String]) -> String? {
    guard !ids.isEmpty else { return nil }
    guard let current, let index = ids.firstIndex(of: current) else {
      return offset > 0 ? ids.first : ids.last
    }
    let next = ids[((index + offset) % ids.count + ids.count) % ids.count]
    return next == current ? nil : next
  }

  static func sessionIDs(
    _ state: SidebarViewState, collapsed: Set<String>, expandedProjects: Set<String>,
    shownInProject: [String: Int] = [:], defaults: UserDefaults = .standard
  ) -> [String] {
    let index = SidebarFamilies.Index(state.list.sessions)
    let open = SidebarSections.sections(state, index: index).filter {
      !collapsed.contains($0.title)
    }
    // A collapsed family's members are not on screen; its head is.
    return open.flatMap { (section: SidebarSections.Section) -> [String] in
      guard section.isProjects else {
        return state.visibleRows(section.sessions, in: .section(section.title))
          .map(\.id)
      }
      return state.projects.filter { expandedProjects.contains($0.id) }.flatMap { project in
        let members = SidebarSections.sessions(of: project, in: state, index: index)
        let count = ProjectFolderPaging.visibleCount(
          count: members.count,
          shown: shownInProject[project.id]
            ?? ProjectShowAll.shown(project.id, account: state.disclosureAccount, in: defaults),
          selectedIndex: nil)
        return state.visibleRows(members.prefix(count), in: .project(project.id))
          .map(\.id)
      }
    }
  }

  static func lines(_ text: String?) -> Set<String> {
    Set((text ?? "").split(separator: "\n").map(String.init))
  }
}

// MARK: - SidebarNestedDrafts

nonisolated extension SidebarViewState {
  /// A listed folder's New session page is open, so the global New session row isn't drawn
  /// selected.
  var composesInFolder: Bool {
    composingFolderID.map { id in projects.contains { $0.id == id } } ?? false
  }

  /// What choosing a row opens: an Add nested agent composer's provisional row reopens that
  /// composer, so it stays highlighted while it is open; any other row opens its session.
  /// - Parameter session: The row.
  /// - Returns: The destination the row stands for.
  public func destination(of session: SessionSummary) -> SidebarDestination {
    nestedDrafts[session.id].map { .nestedSession(sourceID: $0) } ?? .session(session.id)
  }

  /// The actions a row's menu offers: a provisional row, which is no session yet, offers only
  /// Delete Draft, and only it does.
  @MainActor
  func rowActions(_ session: SessionSummary, _ actions: SessionListActions) -> SessionListActions {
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

extension SidebarNavigationOrder {
  /// Opens what hides `sessionID`'s row, as opening its Add nested agent composer does on the
  /// web: its family wherever it is collapsed, its project folder, and the section it is in.
  /// - Parameters:
  ///   - sessionID: The session.
  ///   - state: The sidebar.
  ///   - defaults: Where the sidebar keeps its collapsed sections and expanded projects.
  /// - Returns: The collapsed families left (``SidebarViewState/collapsedFamilies``).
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
      let collapsed = lines(defaults.string(forKey: key)).subtracting([
        section.title
      ])
      defaults.set(collapsed.sorted().joined(separator: "\n"), forKey: key)
    }
    if let folder {
      let key = scoped(expandedProjectsKey, account: state.disclosureAccount)
      let expanded = lines(defaults.string(forKey: key)).union([folder.id])
      defaults.set(expanded.sorted().joined(separator: "\n"), forKey: key)
    }
    return state.collapsedFamilies.subtracting(scopes.map { $0.key(family: family) })
  }
}

// MARK: - SidebarDraftRows

/// The rows whose placement can depend on a draft mark in this sidebar snapshot.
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

  /// Whether the changed draft marks moved a visible row or changed its filter membership.
  public func moved(
    _ ids: Set<String>, from previous: SidebarViewState, to next: SidebarViewState
  ) -> Bool {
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

// MARK: - SidebarSections

/// Splits the core-ordered sessions into the sidebar's sections for the chosen grouping. The
/// default is the web's: Pinned, Projects, Shared, Sessions; other groupings keep Pinned on top.
nonisolated enum SidebarSections {
  struct Section: Identifiable, Hashable {
    let title: String
    var sessions: [SessionSummary]
    var isProjects = false
    var showsDisplayMenu = false
    var isPinned = false
    var id: String { title }
  }

  /// Recent conversations across folders and pins. Automation runs and nested agents stay in
  /// their own groups.
  static func recents(_ state: SidebarViewState, limit: Int = 10) -> [SessionSummary] {
    guard limit > 0 else { return [] }
    let roots = state.list.sessions.lazy.filter {
      !$0.isNestedMember && !$0.isAutomationRun && !$0.isArchived
        && state.nestedDrafts[$0.id] == nil
    }
    // The core puts pins first, then orders the rest by activity. Older unpinned rows cannot win.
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
    let rest = sorted(unpinned, state: state)
    guard state.display.groupBy != .default else {
      return defaultSections(pinned: pinned, rest: rest, state: state)
    }
    // Grouped views keep Pinned on top and group the rest, as the web does.
    let groups: [Section] =
      switch state.display.groupBy {
      case .default, .status: statusSections(rest, state: state)
      case .harness: harnessSections(rest, state: state)
      case .created, .updated: dateSections(rest, state: state, calendar: calendar)
      }
    let pinnedSection = Section(title: "Pinned", sessions: pinned, isPinned: true)
    return (pinned.isEmpty ? [] : [pinnedSection]) + groups
  }

  /// The sessions outside Pinned, in the list's Ordering.
  private static func sorted(_ sessions: [SessionSummary], state: SidebarViewState)
    -> [SessionSummary]
  {
    guard state.display.sortBy == .created else { return sessions }
    return order(sessions, by: .created, state: state)
  }

  /// `sessions` in `sort`'s order; a session without a creation date sorts by its last update.
  private static func order(
    _ sessions: [SessionSummary], by sort: SessionGroupSort, custom: [String] = [],
    state: SidebarViewState
  ) -> [SessionSummary] {
    sort.ordered(sessions, createdAt: state.createdAt, custom: custom)
  }

  /// `sessions` with each family together, head first.
  private static func families(_ sessions: [SessionSummary], state: SidebarViewState)
    -> [SessionSummary]
  {
    SidebarFamilies.ordered(sessions, createdAt: state.createdAt)
  }

  /// The Pinned group's rows top to bottom, a pinned family's members nested under its head;
  /// its Custom order is the server's pin order.
  static func pinned(_ state: SidebarViewState) -> [SessionSummary] {
    pinned(state, pinnedIDs: SidebarFamilies.pinnedIDs(state.list.sessions))
  }

  private static func pinned(_ state: SidebarViewState, pinnedIDs: Set<String>)
    -> [SessionSummary]
  {
    guard !pinnedIDs.isEmpty else { return [] }
    let sessions = state.list.sessions.filter { pinnedIDs.contains($0.id) }
    return families(order(sessions, by: state.sort(of: .pinned), state: state), state: state)
  }

  /// A project's loaded sessions top to bottom, in its sort's order with each family together;
  /// a pinned family shows in Pinned instead.
  static func sessions(of project: SessionProject, in state: SidebarViewState)
    -> [SessionSummary]
  {
    sessions(of: project, in: state, index: SidebarFamilies.Index(state.list.sessions))
  }

  static func sessions(
    of project: SessionProject, in state: SidebarViewState, index: SidebarFamilies.Index,
    ordered: Bool = true
  )
    -> [SessionSummary]
  {
    let sessions = project.sessionIds.compactMap { id in
      index.pinnedIDs.contains(id) ? nil : index.loaded[id]
    }
    guard ordered else { return sessions }
    let group = SessionGroup.project(project.id)
    let sort = state.sort(of: group)
    // A project's sessions arrive most recent first: the list's own order.
    guard sort != .recent else { return families(sessions, state: state) }
    let custom = state.groupSorts.customOrder[group.key] ?? []
    return families(order(sessions, by: sort, custom: custom, state: state), state: state)
  }

  /// A group's rows top to bottom: Pinned's, or a project's loaded sessions.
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
    // Always shown, as on the web, so New project stays reachable.
    result.append(Section(title: "Projects", sessions: [], isProjects: true))
    // Shared sessions are someone else's, which never carry a family.
    if !shared.isEmpty { result.append(Section(title: "Shared", sessions: shared)) }
    result.append(
      Section(title: "Sessions", sessions: families(rest, state: state), showsDisplayMenu: true))
    return result
  }

  /// The web's status buckets, in its order.
  static let statusTitles = ["Needs attention", "Unread", "Working", "Draft", "Done"]

  private static func statusSections(_ sessions: [SessionSummary], state: SidebarViewState)
    -> [Section]
  {
    // A family goes where its most urgent member would.
    let buckets = buckets(sessions, rule: .earliest(order: statusTitles), state: state) {
      statusTitle($0, state: state)
    }
    // Working stays visible while empty, as on the web.
    return withMenu(
      statusTitles.map { Section(title: $0, sessions: buckets[$0] ?? []) }, keepEmpty: "Working")
  }

  /// `sessions` by group title, each family kept in one group by `rule` and gathered in it.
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

  /// The web's `statusBucket`: pending or failed first, then running, unread, draft, done.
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
    let buckets = buckets(sessions, rule: .head, state: state) { session in
      HarnessAppearance(harness: state.rowInfo[session.id]?.harness).label
    }
    let order = buckets.keys.sorted { $0.localizedCompare($1) == .orderedAscending }
    return withMenu(order.map { Section(title: $0, sessions: buckets[$0] ?? []) })
  }

  /// The web's date buckets; titles read "Updated today", "Created in the last 7 days", ….
  static let dateBuckets = [
    "today", "yesterday", "in the last 7 days", "in the last 30 days", "earlier",
  ]

  private static func dateSections(
    _ sessions: [SessionSummary], state: SidebarViewState, calendar: Calendar
  ) -> [Section] {
    let dates = DateBuckets(now: state.list.now ?? Date(), calendar: calendar)
    let prefix = state.display.groupBy.title
    let isCreated = state.display.groupBy == .created
    // Created follows the family's head; Updated its first member in the list's order.
    let buckets = buckets(sessions, rule: isCreated ? .head : .first, state: state) { session in
      let stamp = isCreated ? state.createdAt(session) : session.updatedAt
      return dates.bucket(for: Date(timeIntervalSince1970: TimeInterval(stamp)))
    }
    return withMenu(
      dateBuckets.compactMap { bucket in
        buckets[bucket].map { Section(title: "\(prefix) \(bucket)", sessions: $0) }
      })
  }

  /// The web's `dateBucket`: by local calendar day relative to `now`.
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

  /// Drops empty sections (but `keepEmpty`) and puts the display menu on the first.
  private static func withMenu(_ sections: [Section], keepEmpty: String? = nil) -> [Section] {
    var result = sections.filter { !$0.sessions.isEmpty || $0.title == keepEmpty }
    if result.isEmpty { result = [Section(title: "Sessions", sessions: [])] }
    result[0].showsDisplayMenu = true
    return result
  }
}
