import CoreGraphics
import Foundation
import Observation
import OmnigentCoreFFI

/// Groups nested-agent families together under their head row.
nonisolated enum SidebarFamilies {
  enum GroupRule: Hashable {
    case head
    case first
    case earliest(order: [String])
  }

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
  public static func section(_ title: String) -> Self {
    Self(name: title == "Pinned" ? "section:Pinned" : "section:Sessions")
  }

  /// Restores a saved disclosure, normalizing legacy entries keyed by changing group headings.
  public static func restoredKey(_ key: String) -> String {
    let prefix = "section:"
    guard key.hasPrefix(prefix), let separator = key.firstIndex(of: "\n") else { return key }
    let title = key[..<separator].dropFirst(prefix.count)
    return section(String(title)).key(family: String(key[key.index(after: separator)...]))
  }

  /// A project folder's scope.
  public static func project(_ id: String) -> Self { Self(name: "project:\(id)") }

  /// The key ``SidebarViewState/collapsedFamilies`` holds for a family collapsed here.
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

/// Position of a row within its session family.
enum SessionRowFamily {
  case standalone
  case nested(continues: Bool)
  case head(isExpanded: Bool, toggle: @MainActor () -> Void)

  var isNested: Bool {
    if case .nested = self { return true }
    return false
  }

  func movesWithFamily(_ session: SessionSummary) -> Bool {
    isNested || session.isNestedMember
  }

  var indent: CGFloat { isNested ? SessionFamilyMetrics.step : 0 }
}

/// Family disclosure and nesting layout for one section or project folder.
struct SidebarFamilyLayout {
  let visible: [SessionSummary]
  private let scope: SidebarFamilyScope
  private let heads: Set<String>
  private let continuing: Set<String>
  private let familySizes: [String: Int]
  private let memberCounts: [String: Int]
  private let headTitles: [String: String]
  private let collapsedFamilies: Set<String>
  private let setCollapsed: (@MainActor (String, Bool) -> Void)?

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

/// Sidebar nesting gutter and tree-connector geometry.
enum SessionFamilyMetrics {
  static let gutter: CGFloat = 12
  static let chevronWidth: CGFloat = 6
  static let gutterSpacing = Theme.Spacing.extraSmall
  static let lead = gutter + gutterSpacing
  static let step = Theme.Spacing.small
  static let markWidth: CGFloat = 16
  static let folderNoteIndent = lead
  static let connectorX = chevronWidth / 2
  static let connectorEnd = step + lead - Theme.Spacing.extraSmall
  static let connectorRadius: CGFloat = 5
}

/// Tree connector path drawn beside a nested session row.
nonisolated struct SessionFamilyConnector {
  let turn: CGFloat
  let continues: Bool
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

/// Coordinates automatic and manual next-page loading across platform paging cells.
@MainActor final class SidebarPagingTracker {
  private var appeared = false
  private var shouldContinue = false
  private var lastRead: Int?
  private var task: Task<Void, Never>?

  deinit { task?.cancel() }

  func reset() {
    task?.cancel()
    task = nil
    appeared = false
    shouldContinue = false
    lastRead = nil
  }

  @discardableResult
  func transition(from previous: SidebarNextPage?, to next: SidebarNextPage?) -> Bool {
    if next == nil
      || (previous != nil
        && (previous?.scope != next?.scope || previous?.autoLoads !== next?.autoLoads))
    {
      reset()
      return next != nil
    }
    if let next, next.shouldContinue(wasLoading: previous?.isLoading == true, lastRead: lastRead) {
      shouldContinue = true
    }
    return false
  }

  func triggerAutoLoad(
    for page: SidebarNextPage?, isReady: @escaping @MainActor () -> Bool,
    latest: @escaping @MainActor () -> SidebarNextPage?
  ) {
    guard let page, !appeared || shouldContinue else { return }
    appeared = true
    shouldContinue = false
    guard !page.isLoading, task == nil else { return }
    task = Task { @MainActor [weak self] in
      guard let self, !Task.isCancelled else { return }
      task = nil
      guard isReady(), let current = latest(), current.takeAutomaticRead() else { return }
      lastRead = current.loaded
      current.load()
    }
  }

  func loadManually(_ page: SidebarNextPage?) {
    guard let page, !page.isLoading else { return }
    task?.cancel()
    task = nil
    lastRead = page.loaded
    page.load()
  }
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
