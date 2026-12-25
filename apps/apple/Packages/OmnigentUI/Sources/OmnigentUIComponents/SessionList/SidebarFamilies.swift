import CoreGraphics
import Foundation
import Observation
import OmnigentCoreFFI

nonisolated enum SidebarFamilies {
  enum GroupRule: Hashable {
    case head, first
    case earliest(order: [String])
  }

  static func groups(_ sessions: [SessionSummary], createdAt: (SessionSummary) -> Int64)
    -> [String: [SessionSummary]]
  {
    var families: [String: [SessionSummary]] = [:]
    for session in sessions {
      if let family = session.family { families[family.id, default: []].append(session) }
    }
    return families.mapValues { $0.sorted { leads($0, $1, createdAt: createdAt) } }
  }

  private static func leads(
    _ member: SessionSummary, _ other: SessionSummary, createdAt: (SessionSummary) -> Int64
  ) -> Bool {
    let (mRep, oRep) = (
      member.family?.representativeID == member.id, other.family?.representativeID == other.id
    )
    if mRep != oRep { return mRep }
    let (mCreated, oCreated) = (createdAt(member), createdAt(other))
    if mCreated != oCreated { return mCreated < oCreated }
    let (mSrc, oSrc) = (member.family?.id == member.id, other.family?.id == other.id)
    return mSrc != oSrc ? mSrc : member.id < other.id
  }

  static func ordered(_ sessions: [SessionSummary], createdAt: (SessionSummary) -> Int64)
    -> [SessionSummary]
  {
    let families = groups(sessions, createdAt: createdAt)
    var listed = Set<String>(minimumCapacity: sessions.count)
    var result: [SessionSummary] = []
    result.reserveCapacity(sessions.count)
    for session in sessions {
      if let family = session.family, let members = families[family.id] {
        guard !listed.contains(session.id) else { continue }
        for member in members where listed.insert(member.id).inserted { result.append(member) }
      } else if listed.insert(session.id).inserted {
        result.append(session)
      }
    }
    return result
  }

  static func nestDestinations(
    for session: SessionSummary, among sessions: [SessionSummary], isShared: (String) -> Bool
  ) -> [SessionSummary] {
    var (destinations, indexes) = ([SessionSummary](), [String: Int]())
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

  static func visible(_ rows: some Sequence<SessionSummary>, isCollapsed: (String) -> Bool)
    -> [SessionSummary]
  {
    var heads = Set<String>()
    return rows.filter { row in
      guard let family = row.family else { return true }
      return heads.insert(family.id).inserted || !isCollapsed(family.id)
    }
  }

  struct LoadedSessions {
    private let sessions: [SessionSummary]
    private let positions: [String: Int]
    init(_ sessions: [SessionSummary]) {
      self.sessions = sessions
      positions = Dictionary(
        sessions.indices.lazy.map { (sessions[$0].id, $0) }, uniquingKeysWith: { first, _ in first }
      )
    }
    subscript(id: String) -> SessionSummary? { positions[id].map { sessions[$0] } }
  }

  struct Index {
    let loaded: LoadedSessions
    let pinnedIDs: Set<String>
    init(_ sessions: [SessionSummary]) {
      let loaded = LoadedSessions(sessions)
      self.loaded = loaded
      pinnedIDs = Set(sessions.lazy.filter { isShownPinned($0, loaded: loaded) }.map(\.id))
    }
  }

  static func pinnedIDs(_ sessions: [SessionSummary]) -> Set<String> { Index(sessions).pinnedIDs }

  private static func isShownPinned(_ session: SessionSummary, loaded: LoadedSessions) -> Bool {
    guard session.isNestedMember else { return session.isPinned }
    return session.nestedUnder.flatMap { loaded[$0] }?.isPinned
      ?? (session.family?.isPinned == true)
  }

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
      case .first: if chosen[familyID] == nil { chosen[familyID] = candidate }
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

  static func canMoveTogether(_ selected: [SessionSummary]) -> Bool {
    let ids = Set(selected.map(\.id))
    return selected.allSatisfy { $0.nestedUnder.map(ids.contains) ?? true }
  }
}

/// Scope for family collapse disclosure keys across sections and project folders.
nonisolated public struct SidebarFamilyScope: Hashable, Sendable {
  private let name: String

  /// Scope for a list section.
  public static func section(_ title: String) -> Self {
    Self(name: title == "Pinned" ? "section:Pinned" : "section:Sessions")
  }
  /// Normalizes a persisted disclosure key.
  public static func restoredKey(_ key: String) -> String {
    let prefix = "section:"
    guard key.hasPrefix(prefix), let separator = key.firstIndex(of: "\n") else { return key }
    return section(String(key[..<separator].dropFirst(prefix.count))).key(
      family: String(key[key.index(after: separator)...]))
  }
  /// Scope for a project folder.
  public static func project(_ id: String) -> Self { Self(name: "project:\(id)") }
  /// Persistence key for `family` within this scope.
  public func key(family: String) -> String { "\(name)\n\(family)" }
}

nonisolated extension SidebarViewState {
  func isFamilyCollapsed(_ family: String, in scope: SidebarFamilyScope) -> Bool {
    collapsedFamilies.contains(scope.key(family: family))
  }
  func createdAt(_ session: SessionSummary) -> Int64 {
    rowInfo[session.id]?.createdAt ?? session.updatedAt
  }
  func visibleRows(_ rows: some Sequence<SessionSummary>, in scope: SidebarFamilyScope)
    -> [SessionSummary]
  { SidebarFamilies.visible(rows) { isFamilyCollapsed($0, in: scope) } }
}

nonisolated extension SidebarSections {
  static func units(of group: SessionGroup, in state: SidebarViewState) -> [SessionSummary] {
    var seen = Set<String>()
    return rows(of: group, in: state).filter { seen.insert($0.orderKey).inserted }
  }
  static func orderIDs(_ rows: [SessionSummary], in group: SessionGroup) -> [String] {
    group == .pinned ? rows.filter { !$0.isNestedMember }.map(\.id) : rows.map(\.orderKey)
  }
}

enum SessionRowFamily {
  case standalone
  case nested(continues: Bool)
  case head(isExpanded: Bool, toggle: @MainActor () -> Void)
  var isNested: Bool { if case .nested = self { true } else { false } }
  func movesWithFamily(_ session: SessionSummary) -> Bool { isNested || session.isNestedMember }
  var indent: CGFloat { isNested ? SessionFamilyMetrics.step : 0 }
}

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
    state: SidebarViewState, setCollapsed: (@MainActor (String, Bool) -> Void)?
  ) {
    var (heads, folded, continuing) = (Set<String>(), Set<String>(), Set<String>())
    var (familySizes, memberCounts, headTitles) = ([String: Int](), [String: Int](), [String: String]())
    for (index, row) in rows.enumerated() {
      guard let family = row.family else { continue }
      familySizes[family.id, default: 0] += 1
      if state.nestedDrafts[row.id] == nil { memberCounts[family.id, default: 0] += 1 }
      if headTitles[family.id] == nil {
        heads.insert(row.id)
        headTitles[family.id] = row.title
        if index < listedCount, !state.collapsedFamilies.isEmpty,
          state.isFamilyCollapsed(family.id, in: scope)
        { folded.insert(family.id) }
      }
    }
    let visible =
      folded.isEmpty
      ? (listedCount >= rows.count ? rows : Array(rows.prefix(listedCount)))
      : SidebarFamilies.visible(rows.prefix(listedCount), isCollapsed: folded.contains)
    if !heads.isEmpty {
      for (row, next) in zip(visible, visible.dropFirst()) {
        if let family = row.family?.id, next.family?.id == family, !heads.contains(next.id) {
          continuing.insert(row.id)
        }
      }
    }
    (
      self.visible, self.scope, self.heads, self.continuing, self.familySizes, self.memberCounts,
      self.headTitles, collapsedFamilies
    ) = (
      visible, scope, heads, continuing, familySizes, memberCounts, headTitles,
      state.collapsedFamilies
    )
    self.setCollapsed = setCollapsed
  }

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

  func detail(of session: SessionSummary) -> String? {
    guard let family = session.family, familySizes[family.id, default: 0] > 1 else { return nil }
    if heads.contains(session.id) {
      let nested = memberCounts[family.id, default: 1] - 1
      return nested > 0 ? "Nested sessions: \(nested)" : nil
    }
    return headTitles[family.id].map { "Nested in: \($0)" }
  }
}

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

@MainActor
final class SidebarGroups {
  @MainActor final class Snapshot {
    let sections: [SidebarSections.Section]
    let projectIndex: SidebarFamilies.Index
    fileprivate init(_ state: SidebarViewState, behavior: SidebarBehavior, calendar: Calendar) {
      projectIndex = SidebarFamilies.Index(state.list.sessions)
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

  func snapshot(_ state: SidebarViewState, behavior: SidebarBehavior, calendar: Calendar = .current)
    -> Snapshot
  {
    let (grouping, pinnedOrder) = (state.display.groupBy, state.sort(of: .pinned))
    let dateGroups = grouping == .created || grouping == .updated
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
    let action: (@MainActor (String, Bool) -> Void)? =
      if setCollapsed != nil {
        { [weak self] key, value in self?.setCollapsed?(key, value) }
      } else { nil }
    let layout = SidebarFamilyLayout(
      rows: section.sessions, scope: .section(section.title), state: state, setCollapsed: action)
    layouts[section.title] = (section.sessions, layout)
    return layout
  }
}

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
    let search: (@MainActor () -> Void)? =
      if let palette, showsSearch(hasPalette: true) {
        { palette.searchSessions(searchText) }
      } else { nil }
    return SidebarPagingCommands(
      search: search,
      nextPage: showsLoadMore
        ? load.map {
          SidebarNextPage(
            isLoading: state.paging.isLoading, loaded: state.paging.loadedCount,
            autoLoads: autoLoads,
            scope:
              "\(state.display.show)-\(state.quickFilter.map { "\($0)" } ?? "")-\(searchText)",
            quickFilter: state.quickFilter, hasMatches: !state.list.sessions.isEmpty, load: $0)
        } : nil)
  }
}

@MainActor
final class SidebarAutoLoads {
  static let limit = 3
  private var scope = ""
  private var count = 0

  func take(in scope: String) -> Bool {
    if scope != self.scope { (self.scope, count) = (scope, 0) }
    guard count < Self.limit else { return false }
    count += 1
    return true
  }
}

struct SidebarPagingCommands {
  var search: (@MainActor () -> Void)?
  var nextPage: SidebarNextPage?
}

struct SidebarNextPage {
  let isLoading: Bool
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

@MainActor final class SidebarPagingTracker {
  private var appeared = false
  private var shouldContinue = false
  private var lastRead: Int?
  private var task: Task<Void, Never>?
  deinit { task?.cancel() }

  func reset() {
    task?.cancel()
    (task, appeared, shouldContinue, lastRead) = (nil, false, false, nil)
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
    (appeared, shouldContinue) = (true, false)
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
    (task, lastRead) = (nil, page.loaded)
    page.load()
  }
}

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
    (subscription, latest) = (nil, nil)
  }
}

extension SidebarView {
  func tableSession(_ summary: SessionSummary, place: SidebarRowPlace, box: SidebarBoxPart? = nil)
    -> SidebarSessionSource
  {
    let selected =
      selection == state.destination(of: summary) || state.gridSessions.contains(summary.id)
    return SidebarSessionSource(
      account: state.disclosureAccount, selected: selected,
      drag: rowDrag(summary, family: place.family), box: box, snapshot: state.rowContent(summary),
      live: actions.live,
      row: { sessionRow($0.current(live: nil, showsDraft: !selected), place: place) },
      drop: {
        !isBulkSelecting && dropHandler.rowDrop($0, on: summary, zone: $1, target: place.target)
      })
  }
}

@MainActor final class SidebarCellObservation {
  private var pending: (() -> Void)?
  private var queued = false
  private var revision = 0
  private var worker: Task<Void, Never>?
  deinit { worker?.cancel() }

  func cancel() {
    revision &+= 1
    worker?.cancel()
    pending = nil
    worker = nil
  }

  func observe<Value: Sendable>(
    _ read: @escaping @MainActor @Sendable () -> Value, apply: @escaping @MainActor (Value) -> Void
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
      if !Task.isCancelled { receive(title) }
    }
  }
  deinit { task.cancel() }
}
