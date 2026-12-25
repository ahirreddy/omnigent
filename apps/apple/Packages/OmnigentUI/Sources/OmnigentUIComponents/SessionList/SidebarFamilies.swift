import CoreGraphics
import Foundation
import Observation
import OmnigentCoreFFI

nonisolated enum SidebarFamilies {
  enum GroupRule: Hashable {
    case head, first
    case earliest(order: [String])
  }
  static func groups(
    _ sessions: [SessionSummary], createdAt: (SessionSummary) -> Int64
  ) -> [String: [SessionSummary]] {
    var families: [String: [SessionSummary]] = [:]
    for row in sessions { if let fam = row.family { families[fam.id, default: []].append(row) } }
    return families.mapValues { $0.sorted { leads($0, $1, createdAt: createdAt) } }
  }
  private static func leads(
    _ member: SessionSummary, _ other: SessionSummary, createdAt: (SessionSummary) -> Int64
  ) -> Bool {
    let mRep = member.family?.representativeID == member.id
    let oRep = other.family?.representativeID == other.id
    if mRep != oRep { return mRep }
    let (mTime, oTime) = (createdAt(member), createdAt(other))
    if mTime != oTime { return mTime < oTime }
    let (mSrc, oSrc) = (member.family?.id == member.id, other.family?.id == other.id)
    return mSrc != oSrc ? mSrc : member.id < other.id
  }
  static func ordered(
    _ sessions: [SessionSummary], createdAt: (SessionSummary) -> Int64
  ) -> [SessionSummary] {
    let families = groups(sessions, createdAt: createdAt)
    var (listed, result) = (Set<String>(minimumCapacity: sessions.count), [SessionSummary]())
    result.reserveCapacity(sessions.count)
    for row in sessions {
      if let fam = row.family, let members = families[fam.id] {
        guard !listed.contains(row.id) else { continue }
        for item in members where listed.insert(item.id).inserted { result.append(item) }
      } else if listed.insert(row.id).inserted {
        result.append(row)
      }
    }
    return result
  }
  static func nestDestinations(
    for session: SessionSummary, among sessions: [SessionSummary], isShared: (String) -> Bool
  ) -> [SessionSummary] {
    var (dests, indexes) = ([SessionSummary](), [String: Int]())
    for row in sessions {
      guard let fam = row.family, fam.id != session.family?.id, row.id != session.id,
        !row.isArchived, !isShared(row.id)
      else { continue }
      if let idx = indexes[fam.id] {
        if fam.representativeID == row.id { dests[idx] = row }
      } else {
        indexes[fam.id] = dests.count
        dests.append(row)
      }
    }
    return dests
  }
  static func visible(
    _ rows: some Sequence<SessionSummary>, isCollapsed: (String) -> Bool
  ) -> [SessionSummary] {
    var heads = Set<String>()
    return rows.filter { row in
      guard let fam = row.family else { return true }
      return heads.insert(fam.id).inserted || !isCollapsed(fam.id)
    }
  }
  struct LoadedSessions {
    private let sessions: [SessionSummary]
    private let positions: [String: Int]
    init(_ sessions: [SessionSummary]) {
      self.sessions = sessions
      let pairs = sessions.indices.lazy.map { (sessions[$0].id, $0) }
      positions = Dictionary(pairs, uniquingKeysWith: { first, _ in first })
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
    for row in sessions {
      guard let fid = row.family?.id else { continue }
      let cand = title(row)
      switch rule {
      case .head: if chosen[fid] == nil { chosen[fid] = families[fid]?.first.map(title) }
      case .first: if chosen[fid] == nil { chosen[fid] = cand }
      case .earliest(let order):
        let rank = { (grp: String) in order.firstIndex(of: grp) ?? order.count }
        if chosen[fid].map({ rank($0) > rank(cand) }) ?? true { chosen[fid] = cand }
      }
    }
    let pairs = sessions.map { ($0.id, $0.family.flatMap { chosen[$0.id] } ?? title($0)) }
    return Dictionary(pairs, uniquingKeysWith: { first, _ in first })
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
    guard key.hasPrefix(prefix), let sep = key.firstIndex(of: "\n") else { return key }
    let title = String(key[..<sep].dropFirst(prefix.count))
    return section(title).key(family: String(key[key.index(after: sep)...]))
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
  func visibleRows(
    _ rows: some Sequence<SessionSummary>, in scope: SidebarFamilyScope
  ) -> [SessionSummary] { SidebarFamilies.visible(rows) { isFamilyCollapsed($0, in: scope) } }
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
  private let (scope, heads, continuing, collapsedFamilies):
    (SidebarFamilyScope, Set<String>, Set<String>, Set<String>)
  private let (familySizes, memberCounts, headTitles):
    ([String: Int], [String: Int], [String: String])
  private let setCollapsed: (@MainActor (String, Bool) -> Void)?
  init(
    rows: [SessionSummary], listedCount: Int = .max, scope: SidebarFamilyScope,
    state: SidebarViewState, setCollapsed: (@MainActor (String, Bool) -> Void)?
  ) {
    var (heads, folded, cont) = (Set<String>(), Set<String>(), Set<String>())
    var (sizes, counts, titles) = ([String: Int](), [String: Int](), [String: String]())
    for (idx, row) in rows.enumerated() {
      guard let fam = row.family else { continue }
      sizes[fam.id, default: 0] += 1
      if state.nestedDrafts[row.id] == nil { counts[fam.id, default: 0] += 1 }
      if titles[fam.id] == nil {
        heads.insert(row.id)
        titles[fam.id] = row.title
        if idx < listedCount, !state.collapsedFamilies.isEmpty,
          state.isFamilyCollapsed(fam.id, in: scope)
        {
          folded.insert(fam.id)
        }
      }
    }
    let vis =
      folded.isEmpty
      ? (listedCount >= rows.count ? rows : Array(rows.prefix(listedCount)))
      : SidebarFamilies.visible(rows.prefix(listedCount), isCollapsed: folded.contains)
    if !heads.isEmpty {
      for (row, next) in zip(vis, vis.dropFirst()) {
        if let fam = row.family?.id, next.family?.id == fam, !heads.contains(next.id) {
          cont.insert(row.id)
        }
      }
    }
    (visible, self.scope, self.heads, continuing) = (vis, scope, heads, cont)
    (familySizes, memberCounts, headTitles) = (sizes, counts, titles)
    (collapsedFamilies, self.setCollapsed) = (state.collapsedFamilies, setCollapsed)
  }
  func family(of session: SessionSummary) -> SessionRowFamily {
    guard let fam = session.family, familySizes[fam.id, default: 0] > 1 else { return .standalone }
    guard heads.contains(session.id) else {
      return .nested(continues: continuing.contains(session.id))
    }
    guard let setCollapsed else { return .standalone }
    let key = scope.key(family: fam.id)
    let expanded = !collapsedFamilies.contains(key)
    return .head(isExpanded: expanded, toggle: { setCollapsed(key, expanded) })
  }
  func detail(of session: SessionSummary) -> String? {
    guard let fam = session.family, familySizes[fam.id, default: 0] > 1 else { return nil }
    if heads.contains(session.id) {
      let nested = memberCounts[fam.id, default: 1] - 1
      return nested > 0 ? "Nested sessions: \(nested)" : nil
    }
    return headTitles[fam.id].map { "Nested in: \($0)" }
  }
}
enum SessionFamilyMetrics {
  static let (gutter, chevronWidth): (CGFloat, CGFloat) = (12, 6)
  static let (markWidth, connectorRadius): (CGFloat, CGFloat) = (16, 5)
  static let (gutterSpacing, step) = (Space.extraSmall, Space.small)
  static let (lead, folderNoteIndent) = (gutter + gutterSpacing, gutter + gutterSpacing)
  static let (connectorX, connectorEnd) = (chevronWidth / 2, step + lead - Space.extraSmall)
}
nonisolated struct SessionFamilyConnector {
  let turn: CGFloat
  let continues: Bool
  let cornerRadius: CGFloat
  func path(in rect: CGRect, transform: CGAffineTransform = .identity) -> CGPath {
    let turnY = min(max(rect.minY + turn, rect.minY), rect.maxY)
    let (rad, path) = (min(cornerRadius, rect.width, turnY - rect.minY), CGMutablePath())
    path.move(to: CGPoint(x: rect.minX, y: rect.minY), transform: transform)
    path.addLine(to: CGPoint(x: rect.minX, y: turnY - rad), transform: transform)
    let ctrl = CGPoint(x: rect.minX, y: turnY)
    path.addQuadCurve(
      to: CGPoint(x: rect.minX + rad, y: turnY), control: ctrl, transform: transform)
    path.addLine(to: CGPoint(x: rect.maxX, y: turnY), transform: transform)
    if continues {
      path.move(to: CGPoint(x: rect.minX, y: turnY - rad), transform: transform)
      path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY), transform: transform)
    }
    return path
  }
}
@MainActor final class SidebarGroups {
  @MainActor final class Snapshot {
    let sections: [SidebarSections.Section]
    let projectIndex: SidebarFamilies.Index
    fileprivate init(_ state: SidebarViewState, behavior: SidebarBehavior, calendar: Calendar) {
      projectIndex = SidebarFamilies.Index(state.list.sessions)
      let idx = behavior.heldOrder.isEmpty ? projectIndex : nil
      sections = SidebarSections.sections(behavior.holding(state), calendar: calendar, index: idx)
    }
  }
  private struct Inputs: Equatable {
    var (sessions, rowInfo, projects):
      ([SessionSummary], [String: SessionRowInfo], [SessionProject])
    var (grouping, unread, calendar, day): (SessionGrouping, Set<String>, Calendar?, Date?)
    var (order, pinnedOrder, heldOrder, locale):
      (
        SessionSort, SessionGroupSort, [String: Int], Locale?
      )
  }
  private var previous: (inputs: Inputs, snapshot: Snapshot)?
  func snapshot(
    _ state: SidebarViewState, behavior: SidebarBehavior, calendar: Calendar = .current
  ) -> Snapshot {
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
      setCollapsed == nil ? nil : { @MainActor [weak self] in self?.setCollapsed?($0, $1) }
    let layout = SidebarFamilyLayout(
      rows: section.sessions, scope: .section(section.title), state: state, setCollapsed: action)
    layouts[section.title] = (section.sessions, layout)
    return layout
  }
}
@MainActor struct SidebarPagingControls {
  let (state, searchText, autoLoads, hasOpenSection):
    (
      SidebarViewState, String, SidebarAutoLoads, Bool
    )
  let load: (@MainActor () -> Void)?
  func showsSearch(hasPalette: Bool) -> Bool { hasPalette && !searchText.trimmed.isEmpty }
  var showsLoadMore: Bool {
    state.paging.hasMore && load != nil
      && (!searchText.isEmpty || state.quickFilter != nil || hasOpenSection)
  }
  func commands(palette: OpenCommandPaletteAction?) -> SidebarPagingCommands {
    var search: (@MainActor () -> Void)?
    if let palette, showsSearch(hasPalette: true) {
      search = { palette.searchSessions(searchText) }
    }
    let scope = "\(state.display.show)-\(state.quickFilter.map { "\($0)" } ?? "")-\(searchText)"
    let next =
      showsLoadMore
      ? load.map {
        SidebarNextPage(
          isLoading: state.paging.isLoading, loaded: state.paging.loadedCount, autoLoads: autoLoads,
          scope: scope, quickFilter: state.quickFilter, hasMatches: !state.list.sessions.isEmpty,
          load: $0)
      } : nil
    return SidebarPagingCommands(search: search, nextPage: next)
  }
}
@MainActor final class SidebarAutoLoads {
  static let limit = 3
  private var (scope, count) = ("", 0)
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
  let (isLoading, loaded, autoLoads, scope): (Bool, Int, SidebarAutoLoads, String)
  let (quickFilter, hasMatches, load): (SessionFilter?, Bool, @MainActor () -> Void)
  var title: String {
    switch quickFilter {
    case .running: "Find older running sessions"
    case .needsResponse: "Find older sessions that need you"
    default: "Load more"
    }
  }
  var accessibilityLabel: String { isLoading ? "Loading more sessions" : title }
  var accessibilityValue: String { sloc("\(loaded) sessions loaded") }
  func shouldContinue(wasLoading: Bool, lastRead: Int?) -> Bool {
    wasLoading && !isLoading && quickFilter != nil && !hasMatches && lastRead != loaded
  }
  @MainActor func takeAutomaticRead() -> Bool { !isLoading && autoLoads.take(in: scope) }
}
@MainActor final class SidebarPagingTracker {
  private var (appeared, shouldContinue) = (false, false)
  private var (lastRead, task): (Int?, Task<Void, Never>?) = (nil, nil)
  deinit { task?.cancel() }
  func reset() {
    task?.cancel()
    (task, appeared, shouldContinue, lastRead) = (nil, false, false, nil)
  }
  @discardableResult func transition(
    from previous: SidebarNextPage?, to next: SidebarNextPage?
  ) -> Bool {
    let changed =
      previous != nil && (previous?.scope != next?.scope || previous?.autoLoads !== next?.autoLoads)
    if next == nil || changed {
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
      guard isReady(), let cur = latest(), cur.takeAutomaticRead() else { return }
      lastRead = cur.loaded
      cur.load()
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
  private var (latest, subscription): (SidebarRowContent?, Subscription?) = (nil, nil)
  private var display: ((SidebarRowContent?) -> Void)?
  private let observation = SidebarCellObservation()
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
    observation.observe(
      { live.row(next.identity.sessionID, next.showsDraft) },
      apply: { [weak self] content in
        guard let self, latest != content else { return }
        latest = content
        display?(content)
      })
  }
  func startIfNeeded() { observation.startIfNeeded() }
  func cancel() {
    observation.cancel()
    (display, subscription, latest) = (nil, nil, nil)
  }
}
extension SidebarView {
  func tableSession(
    _ summary: SessionSummary, place: SidebarRowPlace, box: SidebarBoxPart? = nil
  ) -> SidebarSessionSource {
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
  private var (pending, worker): ((() -> Void)?, Task<Void, Never>?) = (nil, nil)
  private var (queued, revision) = (false, 0)
  deinit { worker?.cancel() }
  func cancel() {
    revision &+= 1
    worker?.cancel()
    (pending, worker) = (nil, nil)
  }
  func observe<Value: Sendable>(
    _ read: @escaping @MainActor @Sendable () -> Value, apply: @escaping @MainActor (Value) -> Void
  ) {
    cancel()
    let rev = revision
    pending = { [weak self] in
      let task = Task.immediate { @MainActor [weak self] in
        for await value in Observations(read) {
          guard !Task.isCancelled, self?.revision == rev else { return }
          apply(value)
        }
      }
      if self?.revision == rev { self?.worker = task } else { task.cancel() }
    }
    guard !queued else { return }
    queued = true
    MainRunLoop.onMain { [weak self] in
      self?.queued = false
      self?.startIfNeeded()
    }
  }
  func startIfNeeded() {
    let start = pending
    pending = nil
    start?()
  }
}
