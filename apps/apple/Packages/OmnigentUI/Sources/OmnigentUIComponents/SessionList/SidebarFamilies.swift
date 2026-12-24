import CoreGraphics
import Foundation
import Observation
import OmnigentCoreFFI

/// Session families (nested agents) as the sidebar lists them, as the web's `sessionFamilies.ts`:
/// a family stays together where its best-ranked member stands, its head first and the rest
/// nested under it.
nonisolated enum SidebarFamilies {
  /// How a grouped view keeps a family in one group.
  enum GroupRule: Hashable {
    /// The group of the family's head (Created, Harness).
    case head
    /// The group of its first member in the list's order (Updated).
    case first
    /// The earliest of its members' groups in this order (Status).
    case earliest(order: [String])
  }

  /// Each family's loaded members by family id, head first: the representative when it is
  /// loaded, then oldest first, the original source session, and id.
  static func groups(
    _ sessions: [SessionSummary], createdAt: (SessionSummary) -> Int64
  ) -> [String: [SessionSummary]] {
    var families: [String: [SessionSummary]] = [:]
    for session in sessions {
      if let family = session.family { families[family.id, default: []].append(session) }
    }
    return families.mapValues { members in
      members.sorted { leads($0, $1, createdAt: createdAt) }
    }
  }

  /// Whether `member` stands before `other` in their family.
  private static func leads(
    _ member: SessionSummary, _ other: SessionSummary, createdAt: (SessionSummary) -> Int64
  ) -> Bool {
    let isRepresentative = { (session: SessionSummary) in
      session.family?.representativeID == session.id
    }
    if isRepresentative(member) != isRepresentative(other) { return isRepresentative(member) }
    if createdAt(member) != createdAt(other) { return createdAt(member) < createdAt(other) }
    let isSource = { (session: SessionSummary) in session.family?.id == session.id }
    if isSource(member) != isSource(other) { return isSource(member) }
    return member.id < other.id
  }

  /// `sessions`, in the list's order, with each family gathered where its first member stands,
  /// head first.
  static func ordered(
    _ sessions: [SessionSummary], createdAt: (SessionSummary) -> Int64
  ) -> [SessionSummary] {
    let families = groups(sessions, createdAt: createdAt)
    var listed = Set<String>(minimumCapacity: sessions.count)
    var result: [SessionSummary] = []
    result.reserveCapacity(sessions.count)
    for session in sessions {
      if let family = session.family, let members = families[family.id] {
        guard !listed.contains(session.id) else { continue }
        for member in members where listed.insert(member.id).inserted {
          result.append(member)
        }
      } else if listed.insert(session.id).inserted {
        result.append(session)
      }
    }
    return result
  }

  /// The nests `session` can join, in the list's order: one row of each other family the viewer
  /// owns and hasn't archived, its representative when loaded (the web's `NestPickerMenu`).
  static func nestDestinations(
    for session: SessionSummary, among sessions: [SessionSummary], isShared: (String) -> Bool
  ) -> [SessionSummary] {
    var destinations: [SessionSummary] = []
    var indexes: [String: Int] = [:]
    for row in sessions {
      guard let family = row.family, family.id != session.family?.id, row.id != session.id,
        !row.isArchived, !isShared(row.id)
      else { continue }
      if let index = indexes[family.id] {
        if family.representativeID == row.id { destinations[index] = row }
      } else {
        indexes[family.id] = destinations.count
        destinations.append(row)
      }
    }
    return destinations
  }

  /// The rows of a family-ordered list that show: a collapsed family keeps its head (its first
  /// row) and hides the rest.
  static func visible(
    _ rows: some Sequence<SessionSummary>, isCollapsed: (String) -> Bool
  ) -> [SessionSummary] {
    var heads = Set<String>()
    return rows.filter { row in
      guard let family = row.family else { return true }
      return heads.insert(family.id).inserted || !isCollapsed(family.id)
    }
  }

  /// Share the snapshot's storage. Only the first position of each session needs indexing.
  struct LoadedSessions {
    private let sessions: [SessionSummary]
    private let positions: [String: Int]

    init(_ sessions: [SessionSummary]) {
      self.sessions = sessions
      positions = Dictionary(
        sessions.indices.lazy.map { (sessions[$0].id, $0) },
        uniquingKeysWith: { first, _ in first })
    }

    subscript(id: String) -> SessionSummary? {
      positions[id].map { sessions[$0] }
    }
  }

  /// One lookup for all the project folders drawn from the same list snapshot.
  struct Index {
    let loaded: LoadedSessions
    let pinnedIDs: Set<String>

    init(_ sessions: [SessionSummary]) {
      let loaded = LoadedSessions(sessions)
      self.loaded = loaded
      pinnedIDs = Set(sessions.lazy.filter { isShownPinned($0, loaded: loaded) }.map(\.id))
    }
  }

  /// The sessions shown pinned, by the core's `session_shows_pinned`: a nested member follows its
  /// loaded representative, else its family's pin, so a legacy pin of its own never pulls it out
  /// of its family; any other session shows its own pin.
  static func pinnedIDs(_ sessions: [SessionSummary]) -> Set<String> {
    Index(sessions).pinnedIDs
  }

  private static func isShownPinned(
    _ session: SessionSummary, loaded: LoadedSessions
  ) -> Bool {
    guard session.isNestedMember else { return session.isPinned }
    let representative = session.nestedUnder.flatMap { loaded[$0] }
    return representative?.isPinned ?? (session.family?.isPinned == true)
  }

  /// Each session's group by id, with every family moved into one group by `rule`.
  static func groupTitles(
    _ sessions: [SessionSummary], rule: GroupRule, createdAt: (SessionSummary) -> Int64,
    title: (SessionSummary) -> String
  ) -> [String: String] {
    let families = groups(sessions, createdAt: createdAt)
    var chosen: [String: String] = [:]
    for session in sessions {
      guard let familyID = session.family?.id else { continue }
      let candidate = title(session)
      switch rule {
      case .head:
        if chosen[familyID] == nil { chosen[familyID] = families[familyID]?.first.map(title) }
      case .first:
        if chosen[familyID] == nil { chosen[familyID] = candidate }
      case .earliest(let order):
        let rank = { (group: String) in order.firstIndex(of: group) ?? order.count }
        if chosen[familyID].map({ rank($0) > rank(candidate) }) ?? true {
          chosen[familyID] = candidate
        }
      }
    }
    return Dictionary(
      sessions.map { ($0.id, $0.family.flatMap { chosen[$0.id] } ?? title($0)) },
      uniquingKeysWith: { first, _ in first })
  }

  /// Whether `selected` can move together (the core's `sessions_can_move_together`): each
  /// nested member's representative is among them, since only that moves its family.
  static func canMoveTogether(_ selected: [SessionSummary]) -> Bool {
    let ids = Set(selected.map(\.id))
    return selected.allSatisfy { session in session.nestedUnder.map(ids.contains) ?? true }
  }
}

/// Pinned and each project have separate disclosures. A list family's choice follows it
/// between group headings as its activity, status or date changes.
nonisolated public struct SidebarFamilyScope: Hashable, Sendable {
  private let name: String

  /// A list section's scope.
  /// - Parameter title: The section's title.
  /// - Returns: The scope.
  public static func section(_ title: String) -> Self {
    Self(name: title == "Pinned" ? "section:Pinned" : "section:Sessions")
  }

  /// Restores a saved disclosure, including older entries keyed by a changing group heading.
  /// - Parameter key: A saved section or project disclosure.
  /// - Returns: The key used by the current sidebar.
  public static func restoredKey(_ key: String) -> String {
    let prefix = "section:"
    guard key.hasPrefix(prefix), let separator = key.firstIndex(of: "\n") else { return key }
    let title = key[..<separator].dropFirst(prefix.count)
    return section(String(title)).key(family: String(key[key.index(after: separator)...]))
  }

  /// A project folder's scope.
  /// - Parameter id: The folder's id.
  /// - Returns: The scope.
  public static func project(_ id: String) -> Self { Self(name: "project:\(id)") }

  /// The key ``SidebarViewState/collapsedFamilies`` holds for a family collapsed here.
  /// - Parameter family: The family's id.
  /// - Returns: The key.
  public func key(family: String) -> String { "\(name)\n\(family)" }
}

nonisolated extension SidebarViewState {
  /// Whether `family` is collapsed in `scope`.
  func isFamilyCollapsed(_ family: String, in scope: SidebarFamilyScope) -> Bool {
    collapsedFamilies.contains(scope.key(family: family))
  }

  /// When a session was created, Unix seconds; its last update when unknown.
  func createdAt(_ session: SessionSummary) -> Int64 {
    rowInfo[session.id]?.createdAt ?? session.updatedAt
  }

  /// `rows`, family-ordered, as `scope` shows them with its collapsed families.
  func visibleRows(_ rows: some Sequence<SessionSummary>, in scope: SidebarFamilyScope)
    -> [SessionSummary]
  {
    SidebarFamilies.visible(rows) { isFamilyCollapsed($0, in: scope) }
  }
}

nonisolated extension SidebarSections {
  /// A group's reorder units top to bottom: each family's head and every other row.
  static func units(of group: SessionGroup, in state: SidebarViewState) -> [SessionSummary] {
    var seen = Set<String>()
    return rows(of: group, in: state).filter { seen.insert($0.orderKey).inserted }
  }

  /// What a group's saved order holds for `rows`: Pinned's pin order its pins (a nested head's
  /// pin is its representative's), a project's order each family by its id.
  static func orderIDs(_ rows: [SessionSummary], in group: SessionGroup) -> [String] {
    switch group {
    case .pinned: rows.filter { !$0.isNestedMember }.map(\.id)
    case .project: rows.map(\.orderKey)
    }
  }
}

// MARK: - SessionRowFamily

/// How a sidebar row sits in its session family, as the web's nested rows.
enum SessionRowFamily {
  /// On its own, or its family's only loaded member here.
  case standalone
  /// Nested under its family's head: one step in, with a connector from the head that runs on
  /// down when another member `continues` the family below it.
  case nested(continues: Bool)
  /// The family's head, led by the chevron that collapses and expands the rest.
  case head(isExpanded: Bool, toggle: @MainActor () -> Void)

  /// Nested under its family's head.
  var isNested: Bool {
    if case .nested = self { return true }
    return false
  }

  /// Whether `session`'s row pins and moves only with its family: nested here, or nested under
  /// another representative on the server.
  func movesWithFamily(_ session: SessionSummary) -> Bool {
    isNested || session.isNestedMember
  }

  /// How far the row sits in: a step when nested. A project's box, not an indent, marks its rows.
  var indent: CGFloat { isNested ? SessionFamilyMetrics.step : 0 }
}

/// A family's rows in one section or folder: which rows show, which head leads with a chevron
/// and which rows nest. A family's head is its first row here, as the rows are family-ordered.
struct SidebarFamilyLayout {
  /// The rows to draw: a collapsed family's head without the rest.
  let visible: [SessionSummary]
  private let scope: SidebarFamilyScope
  private let heads: Set<String>
  /// Nested rows with another member of their family right below them.
  private let continuing: Set<String>
  private let familySizes: [String: Int]
  /// Each family's loaded members here, without unsent nested-agent drafts.
  private let memberCounts: [String: Int]
  /// Each family's head row title here.
  private let headTitles: [String: String]
  private let collapsedFamilies: Set<String>
  private let setCollapsed: (@MainActor (String, Bool) -> Void)?

  /// - Parameters:
  ///   - rows: Every row of the section or folder, family-ordered, hidden ones included.
  ///   - listedCount: How many of `rows` its page lists; all by default.
  ///   - scope: The section's or folder's ``SidebarFamilyScope``.
  ///   - state: The sidebar, with its collapsed families.
  ///   - setCollapsed: Collapses or expands a family by key; `nil` shows no chevrons.
  init(
    rows: [SessionSummary], listedCount: Int = .max, scope: SidebarFamilyScope,
    state: SidebarViewState,
    setCollapsed: (@MainActor (String, Bool) -> Void)?
  ) {
    var heads = Set<String>()
    var folded = Set<String>()
    var familySizes: [String: Int] = [:]
    var memberCounts: [String: Int] = [:]
    var headTitles: [String: String] = [:]
    for (index, row) in rows.enumerated() {
      guard let family = row.family else { continue }
      familySizes[family.id, default: 0] += 1
      if state.nestedDrafts[row.id] == nil { memberCounts[family.id, default: 0] += 1 }
      if headTitles[family.id] == nil {
        heads.insert(row.id)
        headTitles[family.id] = row.title
        if index < listedCount, !state.collapsedFamilies.isEmpty,
          state.isFamilyCollapsed(family.id, in: scope)
        {
          folded.insert(family.id)
        }
      }
    }
    let visible: [SessionSummary]
    if folded.isEmpty {
      visible = listedCount >= rows.count ? rows : Array(rows.prefix(listedCount))
    } else {
      visible = SidebarFamilies.visible(rows.prefix(listedCount), isCollapsed: folded.contains)
    }
    var continuing = Set<String>()
    if !heads.isEmpty {
      for (row, next) in zip(visible, visible.dropFirst()) {
        if let family = row.family?.id, next.family?.id == family, !heads.contains(next.id) {
          continuing.insert(row.id)
        }
      }
    }
    self.visible = visible
    self.scope = scope
    self.heads = heads
    self.continuing = continuing
    self.familySizes = familySizes
    self.memberCounts = memberCounts
    self.headTitles = headTitles
    collapsedFamilies = state.collapsedFamilies
    self.setCollapsed = setCollapsed
  }

  /// How `session` sits in its family here: a chevron leads a head only when the family has
  /// more than one loaded row here.
  func family(of session: SessionSummary) -> SessionRowFamily {
    guard let family = session.family, familySizes[family.id, default: 0] > 1 else {
      return .standalone
    }
    guard heads.contains(session.id) else {
      return .nested(continues: continuing.contains(session.id))
    }
    guard let setCollapsed else { return .standalone }
    let key = scope.key(family: family.id)
    let isExpanded = !collapsedFamilies.contains(key)
    return .head(isExpanded: isExpanded, toggle: { setCollapsed(key, isExpanded) })
  }

  /// The tooltip's family line (the web's `SessionFamilyDetail`): a head's "Nested sessions: 2"
  /// over its members loaded here, or a member's "Nested in: <head>".
  func detail(of session: SessionSummary) -> String? {
    guard let family = session.family, familySizes[family.id, default: 0] > 1 else { return nil }
    if heads.contains(session.id) {
      let nested = memberCounts[family.id, default: 1] - 1
      return nested > 0 ? "Nested sessions: \(nested)" : nil
    }
    return headTitles[family.id].map { "Nested in: \($0)" }
  }
}

/// The sidebar's nesting grid. Every session row and project folder leads with a gutter for its
/// chevron, left empty on a row without one, so a head and its childless siblings line up; a
/// family's members sit one small step in. A project's rows don't indent: its box marks them.
enum SessionFamilyMetrics {
  /// The gutter: the chevron's square hit box.
  static let gutter: CGFloat = 12
  /// The chevron itself, at the gutter's leading edge.
  static let chevronWidth: CGFloat = 6
  /// Between the gutter and the row's icon.
  static let gutterSpacing = Theme.Spacing.extraSmall
  /// From a row's leading edge to its icon: the gutter and its spacing.
  static let lead = gutter + gutterSpacing
  /// One level of nesting, a family's members under its head.
  static let step = Theme.Spacing.small
  /// A session row's harness mark; a folder's icon takes the same width so its name lines up
  /// with the session titles.
  static let markWidth: CGFloat = 16
  /// A folder's rows that are no session (loading, No sessions, Show more): past the gutter, so
  /// their text starts at the icons of the folder's sessions.
  static let folderNoteIndent = lead
  /// Where a nested row's connector runs down, from its family's leading edge: under the middle
  /// of its head's chevron, clear of the member's own gutter and icon.
  static let connectorX = chevronWidth / 2
  /// Where the connector ends, just short of the nested row's icon.
  static let connectorEnd = step + lead - Theme.Spacing.extraSmall
  /// The connector's corner, where it turns toward the nested row.
  static let connectorRadius: CGFloat = 5
}

/// The connector beside a nested row, under its head's chevron: a line from the row's top that
/// turns toward the row at its mark's midline, and runs on to the row's bottom when another
/// member follows.
nonisolated struct SessionFamilyConnector {
  /// Where the line turns, from the top of its frame.
  let turn: CGFloat
  /// Whether the line runs on to the bottom, past the turn.
  let continues: Bool
  /// The turn's corner.
  let cornerRadius: CGFloat

  func path(in rect: CGRect, transform: CGAffineTransform = .identity) -> CGPath {
    let turnY = min(max(rect.minY + turn, rect.minY), rect.maxY)
    let radius = min(cornerRadius, rect.width, turnY - rect.minY)
    let path = CGMutablePath()
    path.move(to: CGPoint(x: rect.minX, y: rect.minY), transform: transform)
    path.addLine(to: CGPoint(x: rect.minX, y: turnY - radius), transform: transform)
    path.addQuadCurve(
      to: CGPoint(x: rect.minX + radius, y: turnY), control: CGPoint(x: rect.minX, y: turnY),
      transform: transform)
    path.addLine(to: CGPoint(x: rect.maxX, y: turnY), transform: transform)
    if continues {
      path.move(to: CGPoint(x: rect.minX, y: turnY - radius), transform: transform)
      path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY), transform: transform)
    }
    return path
  }
}

// MARK: - SidebarGroups

/// The section order and project membership for the rows installed in one native table.
@MainActor
final class SidebarGroups {
  @MainActor final class Snapshot {
    let sections: [SidebarSections.Section]
    let projectIndex: SidebarFamilies.Index

    fileprivate init(_ state: SidebarViewState, behavior: SidebarBehavior, calendar: Calendar) {
      projectIndex = SidebarFamilies.Index(state.list.sessions)
      // Project lookups follow server order. The displayed sections honor pointer-held order.
      sections = SidebarSections.sections(
        behavior.holding(state), calendar: calendar,
        index: behavior.heldOrder.isEmpty ? projectIndex : nil)
    }
  }

  private struct Inputs: Equatable {
    var sessions: [SessionSummary]
    var rowInfo: [String: SessionRowInfo]
    var projects: [SessionProject]
    var grouping: SessionGrouping
    var unread: Set<String>
    var calendar: Calendar?
    var day: Date?
    var order: SessionSort
    var pinnedOrder: SessionGroupSort
    var heldOrder: [String: Int]
    var locale: Locale?
  }

  private var previous: (inputs: Inputs, snapshot: Snapshot)?

  func snapshot(
    _ state: SidebarViewState, behavior: SidebarBehavior, calendar: Calendar = .current
  ) -> Snapshot {
    let grouping = state.display.groupBy
    let dateGroups = grouping == .created || grouping == .updated
    let pinnedOrder = state.sort(of: .pinned)
    let inputs = Inputs(
      sessions: state.list.sessions, rowInfo: state.rowInfo, projects: state.projects,
      grouping: grouping, unread: grouping == .status ? state.list.unreadIds : [],
      calendar: dateGroups ? calendar : nil,
      day: dateGroups ? calendar.startOfDay(for: state.list.now ?? Date()) : nil,
      order: state.display.sortBy, pinnedOrder: pinnedOrder, heldOrder: behavior.heldOrder,
      locale: grouping == .harness || pinnedOrder == .name ? .current : nil)
    if let previous, previous.inputs == inputs { return previous.snapshot }
    let snapshot = Snapshot(state, behavior: behavior, calendar: calendar)
    previous = (inputs, snapshot)
    return snapshot
  }
}

/// Project disclosure and selection can update the table while its session sections stay intact.
@MainActor final class SidebarSectionLayouts {
  let groups = SidebarGroups()
  private var state: SidebarViewState?
  private var setCollapsed: (@MainActor (String, Bool) -> Void)?
  private var layouts: [String: (rows: [SessionSummary], layout: SidebarFamilyLayout)] = [:]

  func update(_ state: SidebarViewState, setCollapsed: (@MainActor (String, Bool) -> Void)?) {
    if self.state != state || (self.setCollapsed == nil) != (setCollapsed == nil) {
      layouts.removeAll(keepingCapacity: true)
      self.state = state
    }
    self.setCollapsed = setCollapsed
  }

  func layout(_ section: SidebarSections.Section, state: SidebarViewState) -> SidebarFamilyLayout {
    if let saved = layouts[section.title], saved.rows == section.sessions { return saved.layout }
    let action: (@MainActor (String, Bool) -> Void)?
    if setCollapsed != nil {
      action = { [weak self] key, value in self?.setCollapsed?(key, value) }
    } else {
      action = nil
    }
    let layout = SidebarFamilyLayout(
      rows: section.sessions, scope: .section(section.title), state: state, setCollapsed: action)
    layouts[section.title] = (section.sessions, layout)
    return layout
  }
}

// MARK: - SidebarPagingControls

/// Older matching sessions and the server-backed title and message search.
@MainActor
struct SidebarPagingControls {
  let state: SidebarViewState
  let searchText: String
  let autoLoads: SidebarAutoLoads
  let hasOpenSection: Bool
  let load: (@MainActor () -> Void)?

  func showsSearch(hasPalette: Bool) -> Bool {
    hasPalette && !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  var showsLoadMore: Bool {
    state.paging.hasMore && load != nil
      && (!searchText.isEmpty || state.quickFilter != nil || hasOpenSection)
  }

  func commands(palette: OpenCommandPaletteAction?) -> SidebarPagingCommands {
    var commands = SidebarPagingCommands()
    if let palette, showsSearch(hasPalette: true) {
      commands.search = { palette.searchSessions(searchText) }
    }
    if showsLoadMore, let load {
      commands.nextPage = SidebarNextPage(
        isLoading: state.paging.isLoading, loaded: state.paging.loadedCount,
        autoLoads: autoLoads, scope: loadMoreScope, quickFilter: state.quickFilter,
        hasMatches: !state.list.sessions.isEmpty, load: load)
    }
    return commands
  }

  /// What the list shows; each choice gets its own automatic Load more budget, as the web's tabs.
  private var loadMoreScope: String {
    "\(state.display.show)-\(state.quickFilter.map { "\($0)" } ?? "")-\(searchText)"
  }

}

/// How many pages the Load more row read by itself in the current scope: the web loads up to
/// three as the row scrolls into view, then waits for a click.
@MainActor
final class SidebarAutoLoads {
  static let limit = 3
  private var scope = ""
  private var count = 0

  /// Counts one automatic load in `scope`; `false` once the scope used its three.
  func take(in scope: String) -> Bool {
    if scope != self.scope {
      self.scope = scope
      count = 0
    }
    guard count < Self.limit else { return false }
    count += 1
    return true
  }
}

/// Search and page actions shared by the sidebar's standard and native controls.
struct SidebarPagingCommands {
  var search: (@MainActor () -> Void)?
  var nextPage: SidebarNextPage?
}

struct SidebarNextPage {
  let isLoading: Bool
  /// Sessions loaded so far, read out to VoiceOver.
  let loaded: Int
  let autoLoads: SidebarAutoLoads
  let scope: String
  let quickFilter: SessionFilter?
  let hasMatches: Bool
  let load: @MainActor () -> Void

  var title: String {
    switch quickFilter {
    case .running: "Find older running sessions"
    case .needsResponse: "Find older sessions that need you"
    default: "Load more"
    }
  }

  var accessibilityLabel: String { isLoading ? "Loading more sessions" : title }
  var accessibilityValue: String { String(localized: "\(loaded) sessions loaded") }

  func shouldContinue(wasLoading: Bool, lastRead: Int?) -> Bool {
    wasLoading && !isLoading && quickFilter != nil && !hasMatches && lastRead != loaded
  }

  @MainActor func takeAutomaticRead() -> Bool { !isLoading && autoLoads.take(in: scope) }
}

// MARK: - SidebarSessionSource

struct SidebarSessionSource {
  struct Identity: Equatable {
    let account: String?
    let sessionID: String
  }

  var account: String?
  var identity: Identity { Identity(account: account, sessionID: snapshot.session.id) }
  var selected: Bool
  var drag: SidebarRowDrag
  var box: SidebarBoxPart?
  var snapshot: SidebarRowContent
  var live: SidebarLive?
  var row: @MainActor (SidebarRowContent) -> SessionRow
  var drop: @MainActor (SidebarDragItem, SidebarRowDropZone) -> Bool
}

/// Keep the store subscription when a table update only rebinds the row's presentation and actions.
@MainActor final class SidebarSessionFeed {
  private struct Subscription: Equatable {
    let store: ObjectIdentifier
    let identity: SidebarSessionSource.Identity
    let showsDraft: Bool
  }

  private var latest: SidebarRowContent?
  private var subscription: Subscription?
  private let observation = SidebarCellObservation()
  private var display: ((SidebarRowContent?) -> Void)?

  func follow(_ source: SidebarSessionSource, apply: @escaping (SessionRow) -> Void) {
    let next = source.live.map {
      Subscription(
        store: ObjectIdentifier($0.rowSource), identity: source.identity,
        showsDraft: !source.selected)
    }
    let changed = next != subscription
    if changed { cancel() }
    display = { apply(source.row($0 ?? source.snapshot)) }
    display?(latest)
    guard changed, let next, let live = source.live else { return }
    subscription = next
    observation.observe {
      live.row(next.identity.sessionID, next.showsDraft)
    } apply: { [weak self] content in
      guard let self, latest != content else { return }
      latest = content
      display?(content)
    }
  }

  func startIfNeeded() { observation.startIfNeeded() }

  func cancel() {
    observation.cancel()
    display = nil
    subscription = nil
    latest = nil
  }
}

extension SidebarView {
  func tableSession(
    _ summary: SessionSummary, place: SidebarRowPlace, box: SidebarBoxPart? = nil
  )
    -> SidebarSessionSource
  {
    let selected =
      selection == state.destination(of: summary) || state.gridSessions.contains(summary.id)
    let snapshot = state.rowContent(summary)
    let drag = rowDrag(summary, family: place.family)
    return SidebarSessionSource(
      account: state.disclosureAccount, selected: selected, drag: drag, box: box,
      snapshot: snapshot, live: actions.live,
      row: { content in
        sessionRow(content.current(live: nil, showsDraft: !selected), place: place)
      },
      drop: { item, zone in
        !isBulkSelecting
          && dropHandler.rowDrop(item, on: summary, zone: zone, target: place.target)
      })
  }
}

// MARK: - SidebarCellObservation

/// Start live reads after the table update so the parent doesn't observe every cell's data.
@MainActor final class SidebarCellObservation {
  private var pending: (() -> Void)?
  private var queued = false
  private var revision = 0
  private var worker: Task<Void, Never>?

  deinit { worker?.cancel() }

  func cancel() {
    revision &+= 1
    pending = nil
    worker?.cancel()
    worker = nil
  }

  func observe<Value: Sendable>(
    _ read: @escaping @MainActor @Sendable () -> Value,
    apply: @escaping @MainActor (Value) -> Void
  ) {
    cancel()
    let revision = revision
    pending = { [weak self] in
      let task = Task.immediate { @MainActor [weak self] in
        for await value in Observations(read) {
          guard !Task.isCancelled, self?.revision == revision else { return }
          apply(value)
        }
      }
      if self?.revision == revision { self?.worker = task } else { task.cancel() }
    }
    guard !queued else { return }
    queued = true
    MainRunLoop.perform { [weak self] in
      MainActor.assumeIsolated {
        self?.queued = false
        self?.startIfNeeded()
      }
    }
  }

  func startIfNeeded() {
    let start = pending
    pending = nil
    start?()
  }
}

// MARK: - SidebarCreatorTooltip

/// Cancels a lookup when its sidebar cell changes sessions, leaves hover, or is recycled.
@MainActor final class SidebarCreatorTooltip {
  let request: SessionCreatorLookup.Request
  private let task: Task<Void, Never>

  init(
    _ request: SessionCreatorLookup.Request, lookup: SessionCreatorLookup,
    receive: @escaping @MainActor (String?) -> Void
  ) {
    self.request = request
    task = Task {
      let title = await lookup.title(afterHover: request)
      guard !Task.isCancelled else { return }
      receive(title)
    }
  }

  deinit { task.cancel() }
}
