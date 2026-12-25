import CoreGraphics
import Foundation
import Observation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentWorkspaceUI

nonisolated enum SidebarDragItem: Hashable {
  case session(String)
  case project(String)
  private static let (sessionPrefix, projectPrefix) = ("omnigent-session:", "omnigent-project:")
  init?(payload: String) {
    if payload.hasPrefix(Self.sessionPrefix) {
      self = .session(String(payload.dropFirst(Self.sessionPrefix.count)))
    } else if payload.hasPrefix(Self.projectPrefix) {
      self = .project(String(payload.dropFirst(Self.projectPrefix.count)))
    } else {
      return nil
    }
  }
  var payload: String {
    switch self {
    case .session(let id): Self.sessionPrefix + id
    case .project(let id): Self.projectPrefix + id
    }
  }
}
/// Destination for a sidebar drag-and-drop operation.
nonisolated public enum SidebarDropTarget: Hashable, Sendable {
  /// A project folder.
  case project(SessionProject)
  /// A row inside a project folder.
  case projectSlot(SessionProject, String)
  /// The Pinned section header.
  case pinned
  /// A specific row in the Pinned section.
  case pinSlot(String)
  /// The ungrouped Sessions list.
  case sessions
  /// Middle zone of a row to join its nest.
  case nest(SessionSummary)
  /// Zone that removes a session from its nest.
  case leaveNest
  var group: SessionGroup? {
    switch self {
    case .pinSlot: .pinned
    case .projectSlot(let project, _): .project(project.id)
    case .project, .pinned, .sessions, .nest, .leaveNest: nil
    }
  }
}
/// Resolved effect of dropping a session onto a sidebar target.
nonisolated public enum SidebarDropAction: Hashable, Sendable {
  /// File into the project, optionally unpinning.
  case move(to: SessionProject, unpin: Bool)
  /// Remove from its project, optionally unpinning.
  case ungroup(unpin: Bool)
  /// Pin the session, optionally at a specific slot.
  case pin(slotOf: String?)
  /// Unpin the session.
  case unpin
  /// No-op drop.
  case none
  /// Resolves the drop action for a session onto `target`.
  public static func resolve(
    session: SessionSummary, project: SessionProject?, isShared: Bool, target: SidebarDropTarget
  ) -> Self {
    switch target {
    case .project(let dest), .projectSlot(let dest, _):
      isShared || dest.isPlaceholder || (dest.id == project?.id && !session.isPinned)
        ? .none : .move(to: dest, unpin: session.isPinned)
    case .pinned:
      session.isPinned || !session.canPin || session.isArchived ? .none : .pin(slotOf: nil)
    case .pinSlot(let id):
      id == session.id || !session.canPin || session.isArchived ? .none : .pin(slotOf: id)
    case .sessions:
      project != nil && !isShared
        ? .ungroup(unpin: session.isPinned) : (session.isPinned ? .unpin : .none)
    case .nest, .leaveNest: .none
    }
  }
}
extension SessionProject {
  static func reordered(_ projects: [Self], moving: String, onto target: String) -> [Self] {
    projects.reordered(moving: moving, onto: target)
  }
}
struct SidebarDropHandler {
  let state: SidebarViewState
  let actions: SidebarActions
  private func session(_ id: String) -> SessionSummary? {
    state.list.sessions.first { $0.id == id }
  }
  func rowTarget(
    _ session: SessionSummary, in section: SidebarSections.Section, isNested: Bool = false
  ) -> SidebarDropTarget? {
    if section.isPinned { return isNested ? .pinned : .pinSlot(session.id) }
    return state.display.groupBy == .default && section.showsDisplayMenu ? .sessions : nil
  }
  func sectionTarget(_ section: SidebarSections.Section) -> SidebarDropTarget? {
    if section.isPinned { return .pinned }
    return state.display.groupBy == .default && section.showsDisplayMenu ? .sessions : nil
  }
  func reordering(
    _ session: SessionSummary, onto target: SidebarDropTarget
  ) -> (group: SessionGroup, ids: [String])? {
    let (group, targetID): (SessionGroup, String)
    switch target {
    case .pinSlot(let id) where session.isPinned: (group, targetID) = (.pinned, id)
    case .projectSlot(let proj, let id) where proj.sessionIds.contains(session.id):
      (group, targetID) = (.project(proj.id), id)
    default: return nil
    }
    let moved = SidebarSections.units(of: group, in: state).reordered(
      moving: session.id, onto: targetID)
    return moved.isEmpty ? nil : (group, SidebarSections.orderIDs(moved, in: group))
  }
  func move(in group: SessionGroup?) -> SessionRowMove? {
    guard let group, let reorder = actions.reorderGroup,
      SidebarSections.units(of: group, in: state).count > 1
    else { return nil }
    return SessionRowMove(
      rows: { SidebarSections.units(of: group, in: state) },
      save: { reorder(group, SidebarSections.orderIDs($0, in: group)) })
  }
  @MainActor func drop(_ item: SidebarDragItem, on target: SidebarDropTarget) -> Bool {
    switch item {
    case .project(let id):
      guard case .project(let dest) = target, let reorder = actions.reorderProjects else {
        return false
      }
      let order = SessionProject.reordered(state.projects, moving: id, onto: dest.id)
      guard !order.isEmpty else { return false }
      reorder(order)
      return true
    case .session(let id):
      if case .nest(let dest) = target { return nestDrop(id, into: dest) }
      if target == .leaveNest { return nestDrop(id, into: nil) }
      guard let dropSession = actions.dropSession, let row = session(id), !row.isNestedMember
      else { return false }
      if let reorder = actions.reorderGroup, let order = reordering(row, onto: target) {
        reorder(order.group, order.ids)
        return true
      }
      let owner = state.projects.first { $0.sessionIds.contains(id) }
      let shared = state.rowInfo[id]?.isShared == true
      let action = SidebarDropAction.resolve(
        session: row, project: owner, isShared: shared, target: target)
      if action == .none { return false }
      if case .pin = action, !row.isPinned, state.pinnedCount >= state.pinLimit { return false }
      dropSession(row, action)
      return true
    }
  }
  func movesBetweenNests(_ session: SessionSummary) -> Bool {
    actions.sessions.moveToNest != nil && !session.isArchived
      && state.rowInfo[session.id]?.isShared != true
  }
  func rowDrag(_ session: SessionSummary, movesWithFamily: Bool) -> SidebarRowDrag {
    let moves = movesBetweenNests(session)
    let payload = movesWithFamily && !moves ? nil : SidebarDragItem.session(session.id).payload
    return SidebarRowDrag(
      id: session.id, payload: payload,
      joinsNest: moves && session.family != nil && actions.sessions.canJoinNests,
      gridAccount: state.gridAccount)
  }
  func leavesNest(_ id: String?) -> Bool {
    guard let id, let row = session(id) else { return false }
    return row.isNestedMember && movesBetweenNests(row)
  }
  @MainActor func rowDrop(
    _ item: SidebarDragItem, on row: SessionSummary, zone: SidebarRowDropZone,
    target: SidebarDropTarget?
  ) -> Bool {
    if zone == .nest, drop(item, on: .nest(row)) { return true }
    if case .session(let id) = item, leavesNest(id), session(id)?.family?.id != row.family?.id {
      return drop(item, on: .leaveNest)
    }
    return target.map { drop(item, on: $0) } ?? false
  }
  @MainActor func nestDrop(_ id: String, into dest: SessionSummary?) -> Bool {
    guard let move = actions.sessions.moveToNest, let row = session(id), movesBetweenNests(row)
    else { return false }
    if let dest {
      guard actions.sessions.canJoinNests, dest.id != id, dest.family?.id != row.family?.id
      else { return false }
    } else if row.family == nil {
      return false
    }
    move(row, dest)
    return true
  }
}
enum SidebarRowDropZone: Hashable {
  case row, nest
  static func at(_ offset: CGFloat, height: CGFloat) -> Self {
    height > 0 && abs(offset - height / 2) < height / 4 ? .nest : .row
  }
}
struct SidebarRowDrag {
  let id: String
  let payload: String?
  let joinsNest: Bool
  var gridAccount: String?
}
@MainActor @Observable final class SidebarBehavior {
  var searchCollapsed: Set<String> = []
  private(set) var heldOrder: [String: Int] = [:]
  func pointer(inside: Bool, sessions: [SessionSummary]) {
    if inside {
      guard heldOrder.isEmpty else { return }
      let pairs = sessions.enumerated().map { ($0.element.id, $0.offset) }
      heldOrder = Dictionary(pairs, uniquingKeysWith: { first, _ in first })
    } else if !heldOrder.isEmpty {
      heldOrder = [:]
    }
  }
  func holding(_ state: SidebarViewState) -> SidebarViewState {
    guard !heldOrder.isEmpty else { return state }
    var state = state
    state.list.sessions = Self.holding(state.list.sessions, order: heldOrder)
    return state
  }
  nonisolated static func holding(
    _ sessions: [SessionSummary], order: [String: Int]
  ) -> [SessionSummary] {
    let rest = sessions.filter { !$0.isPinned }.enumerated().sorted { lhs, rhs in
      let (lRank, rRank) = (order[lhs.element.id] ?? -1, order[rhs.element.id] ?? -1)
      return lRank != rRank ? lRank < rRank : lhs.offset < rhs.offset
    }
    return sessions.filter(\.isPinned) + rest.map(\.element)
  }
  nonisolated static func addsPin(_ old: [SessionSummary], _ new: [SessionSummary]) -> Bool {
    guard !old.isEmpty else { return false }
    let prev = SidebarFamilies.Index(old)
    return SidebarFamilies.pinnedIDs(new).contains {
      prev.loaded[$0] != nil && !prev.pinnedIDs.contains($0)
    }
  }
}
nonisolated enum SidebarMarker: Hashable {
  case needsYou(requests: Int)
  case working, background, failed, disconnected, sandboxOff, unread
  static let disconnectedSymbol = "bolt.horizontal.circle"
  @MainActor func disconnectedTint(contrast: InterfaceContrast) -> NativeColor {
    self == .sandboxOff && contrast != .increased ? .tertiaryLabel : .secondaryLabel
  }
  @MainActor var defaultHelp: String {
    if case .needsYou(let count) = self { return NeedsYouCapsule.help(requests: count) }
    return accessibilityText
  }
  static func work(backgroundOnly: Bool, unread: Bool) -> Self {
    backgroundOnly ? (unread ? .unread : .background) : .working
  }
  static func activity(
    _ state: SessionAttentionState, backgroundOnly: Bool, unread: Bool, requests: Int
  ) -> Self? {
    switch state {
    case .needsYou: .needsYou(requests: requests)
    case .failed: .failed
    case .working: .work(backgroundOnly: backgroundOnly, unread: unread)
    case .idle, .unread: nil
    }
  }
  static func hidden(_ row: SidebarRowContent) -> Self? {
    if let marker = activity(
      row.session.attention, backgroundOnly: row.info.backgroundOnly, unread: row.isUnread,
      requests: row.requests ?? 1)
    {
      return marker
    }
    if row.info.isDisconnected { return row.info.disconnectedMarker }
    return row.session.attention == .unread || row.isUnread ? .unread : nil
  }
  static func strongest(_ rows: some Sequence<SidebarRowContent>) -> Self? {
    var totals = SidebarMarkerTotals()
    for row in rows { totals.add(hidden(row), count: 1) }
    return totals.strongest
  }
  var accessibilityText: String {
    switch self {
    case .needsYou(let count): count > 1 ? "Needs you, \(count) requests" : "Needs you"
    case .working: "Running"
    case .background: "Working in the background"
    case .failed: "Failed"
    case .disconnected, .sandboxOff: "Disconnected"
    case .unread: "Unread"
    }
  }
}
extension SessionRowInfo {
  nonisolated var disconnectedMarker: SidebarMarker { isSandboxOff ? .sandboxOff : .disconnected }
}
@MainActor struct SidebarHiddenMarker {
  let sessions: [SessionSummary]
  let state: SidebarViewState
  let live: SidebarLive?
  var marker: SidebarMarker? {
    SidebarMarker.strongest(sessions.map { live?.row($0.id, false) ?? state.rowContent($0) })
  }
}
extension SidebarRowContent {
  func current(live: SidebarLive?, showsDraft: Bool) -> Self {
    var row = live?.row(session.id, showsDraft) ?? self
    row.info.hasDraft = row.info.hasDraft && showsDraft
    return row
  }
}
struct SidebarMarkerView: NativeControlConfiguration {
  typealias Control = SidebarActivityView
  typealias Coordinator = Void
  let marker: SidebarMarker
  var isInButton = false
  func makeControl(context: Context) -> Control { Control(frame: .zero) }
  func refresh(_ control: Control, context: Context) {
    let help = isInButton ? nil : marker.defaultHelp
    control.show(marker, in: context.environment, help: help, allowMotion: !isInButton)
    control.configureAccessibility(
      label: marker.accessibilityText, role: .image, isElement: !isInButton)
  }
  func measure(_ limit: ControlSizeLimit, control: Control, context: Context) -> CGSize? {
    control.idealSize
  }
}
@MainActor final class SidebarHiddenActivity {
  private final class Member {
    var (fallback, marker): (SidebarMarker?, SidebarMarker?) = (nil, nil)
    var (worker, usesFallback, occurrences): (Task<Void, Never>?, Bool, Int) = (nil, true, 1)
    deinit { worker?.cancel() }
  }
  private var (members, totals) = ([String: Member](), SidebarMarkerTotals())
  private var (owner, pending): (ObjectIdentifier?, SidebarHiddenMarker?) = (nil, nil)
  private var (published, deliver): (SidebarMarker?, ((SidebarMarker?) -> Void)?) = (nil, nil)
  private var (queued, applying, hasPublished) = (false, false, false)
  func show(_ hidden: SidebarHiddenMarker?, apply: @escaping (SidebarMarker?) -> Void) {
    deliver = apply
    guard let hidden, !hidden.sessions.isEmpty, hidden.live != nil else {
      cancel()
      apply(hidden?.marker)
      return
    }
    pending = hidden
    guard !queued else { return }
    queued = true
    MainRunLoop.onMain { [weak self] in
      self?.queued = false
      self?.startIfNeeded()
    }
  }
  func startIfNeeded() {
    guard let hidden = pending, let live = hidden.live else { return }
    (pending, applying) = (nil, true)
    defer {
      applying = false
      publish()
    }
    if owner != ObjectIdentifier(live.rowSource) {
      members.removeAll()
      (totals, owner) = (SidebarMarkerTotals(), ObjectIdentifier(live.rowSource))
    }
    var prev = members
    for session in hidden.sessions {
      let fallback = SidebarMarker.hidden(hidden.state.rowContent(session))
      if let member = prev.removeValue(forKey: session.id) {
        totals.add(member.marker, count: 1 - member.occurrences)
        (member.occurrences, member.fallback) = (1, fallback)
        if member.usesFallback { set(fallback, for: member) }
      } else if let member = members[session.id] {
        member.occurrences += 1
        totals.add(member.marker, count: 1)
      } else {
        let member = Member()
        (member.fallback, members[session.id]) = (fallback, member)
        member.worker = Task.immediate { @MainActor [weak self, weak member] in
          for await row in Observations({ live.row(session.id, false) }) {
            guard !Task.isCancelled, let self, let member else { return }
            member.usesFallback = row == nil
            set(row.map(SidebarMarker.hidden) ?? member.fallback, for: member)
          }
        }
      }
    }
    for (id, member) in prev {
      totals.add(member.marker, count: -member.occurrences)
      member.worker?.cancel()
      members.removeValue(forKey: id)
    }
  }
  func detach() { (deliver, pending, hasPublished) = (nil, nil, false) }
  func cancel() {
    detach()
    members.removeAll()
    (totals, owner, published) = (SidebarMarkerTotals(), nil, nil)
  }
  private func set(_ marker: SidebarMarker?, for member: Member) {
    guard member.marker != marker else { return }
    totals.add(member.marker, count: -member.occurrences)
    totals.add(marker, count: member.occurrences)
    member.marker = marker
    if !applying { publish() }
  }
  private func publish() {
    let next = totals.strongest
    guard !hasPublished || next != published else { return }
    (hasPublished, published) = (true, next)
    deliver?(next)
  }
}
nonisolated struct SidebarMarkerTotals {
  private var requests = 0
  private var counts: [SidebarMarker: Int] = [:]
  mutating func add(_ marker: SidebarMarker?, count: Int) {
    guard let marker else { return }
    if case .needsYou(let pending) = marker {
      requests += max(1, pending) * count
    } else {
      counts[marker, default: 0] += count
    }
  }
  var strongest: SidebarMarker? {
    let order: [SidebarMarker] = [
      .working, .background, .failed, .disconnected, .unread, .sandboxOff,
    ]
    return requests > 0 ? .needsYou(requests: requests) : order.first { counts[$0, default: 0] > 0 }
  }
}
@Observable final class SidebarMemory {
  let account: String?
  let store: UserDefaults
  var (pins, bulk) = (SidebarGadgets.Snapshot(), SidebarBulkSelection())
  var (inlineEdit, shownInProject) = (SidebarInlineEdit(), [String: Int]())
  @ObservationIgnored lazy var autoLoads = SidebarAutoLoads()
  @ObservationIgnored lazy var behavior = SidebarBehavior()
  @ObservationIgnored lazy var mobileLayouts = SidebarSectionLayouts()
  @ObservationIgnored lazy var quickActions = StoredPreference(
    InterfacePreferences.sessionRowQuickActionsKey, default: true, store: store)
  @ObservationIgnored lazy var expandedProjectIDs = disclosure(
    SidebarNavigationOrder.expandedProjectsKey)
  @ObservationIgnored lazy var collapsedSections = disclosure(
    SidebarNavigationOrder.collapsedSectionsKey)
  @ObservationIgnored lazy var harnessIcon = StoredPreference(
    InterfacePreferences.harnessIconKey, default: HarnessIconStyle.default, store: store)
  @ObservationIgnored lazy var boardsEnabled = StoredPreference(
    InterfacePreferences.projectBoardKey, default: true, store: store)
  let dialogs = SessionDialogState()
  init(account: String?, store: UserDefaults = .standard) {
    (self.account, self.store) = (account, store)
  }
  func value<Value>(_ path: ReferenceWritableKeyPath<SidebarMemory, Value>) -> NativeValue<Value> {
    NativeValue({ self[keyPath: path] }, { self[keyPath: path] = $0 })
  }
  private func disclosure(_ key: String) -> StoredPreference<String> {
    StoredPreference(
      SidebarNavigationOrder.scoped(key, account: account), default: "", store: store)
  }
}
@Observable final class SessionDialogState {
  @ObservationIgnored var present: () -> Void = {}
  var renaming: SessionSummary? { didSet { if renaming != nil { present() } } }
  var renameText = ""
  var confirmingDelete: SessionSummary? { didSet { if confirmingDelete != nil { present() } } }
  var confirmingBulkDelete: [SessionSummary] = [] {
    didSet { if !confirmingBulkDelete.isEmpty { present() } }
  }
  var confirmingLeave: SessionSummary? { didSet { if confirmingLeave != nil { present() } } }
  var confirmingStop: SessionSummary? { didSet { if confirmingStop != nil { present() } } }
  var projectPrompt: ProjectPrompt? { didSet { if projectPrompt != nil { present() } } }
  var projectName = ""
  var confirmingProjectDelete: SessionProject? {
    didSet { if confirmingProjectDelete != nil { present() } }
  }
  func value<Value>(_ path: ReferenceWritableKeyPath<SessionDialogState, Value>) -> NativeValue<
    Value
  > { NativeValue({ self[keyPath: path] }, { self[keyPath: path] = $0 }) }
  func show(
    in ctx: NativeViewContext, presenter: ProjectFormPresenter? = nil,
    rowInfo: [String: SessionRowInfo], sessions sessionsActions: SessionListActions,
    projects actions: SidebarActions, choices: [ProjectRunChoice] = [],
    deletedMany: @escaping () -> Void = {}
  ) {
    let sess = SessionDialogs(
      renaming: value(\.renaming), renameText: value(\.renameText),
      confirmingDelete: value(\.confirmingDelete),
      confirmingBulkDelete: value(\.confirmingBulkDelete),
      confirmingLeave: value(\.confirmingLeave), confirmingStop: value(\.confirmingStop),
      rowInfo: rowInfo, actions: sessionsActions, deletedMany: deletedMany)
    if sess.present(in: ctx) { return }
    let proj = ProjectDialogs(
      prompt: value(\.projectPrompt), name: value(\.projectName),
      confirmingDelete: value(\.confirmingProjectDelete), actions: actions, runChoices: choices)
    proj.present(in: ctx, presenter: presenter)
  }
}
nonisolated struct SidebarHeaderFrames {
  let size: CGSize
  let brand: CGRect
  let server: CGRect?
  let tools: CGRect
  init(
    width proposed: CGFloat?, brand: CGSize, server: CGSize?, tools: CGSize, spacing: CGFloat,
    rightToLeft: Bool = false
  ) {
    let toolsGap = tools.width > 0 ? spacing : 0
    let ideal = brand.width + (server.map { $0.width + spacing } ?? 0) + toolsGap + tools.width
    let width = proposed.flatMap { $0.isFinite ? max(0, $0) : nil } ?? ideal
    let wrapped = server != nil && width < ideal
    let firstRow = max(brand.height, tools.height, wrapped ? 0 : server?.height ?? 0)
    let toolsStart = max(0, width - tools.width)
    let available = max(0, toolsStart - toolsGap)
    func frame(_ item: CGSize, leading: CGFloat, top: CGFloat? = nil) -> CGRect {
      let xPos = rightToLeft ? width - leading - item.width : leading
      return CGRect(
        x: xPos, y: top ?? (firstRow - item.height) / 2, width: item.width, height: item.height)
    }
    self.brand = frame(CGSize(width: min(available, brand.width), height: brand.height), leading: 0)
    self.tools = frame(tools, leading: toolsStart)
    self.server = server.map { name in
      let cap = CGSize(width: min(width, name.width), height: name.height)
      return wrapped
        ? frame(cap, leading: 0, top: firstRow + spacing)
        : frame(name, leading: available - name.width)
    }
    size = CGSize(width: width, height: max(firstRow, self.server?.maxY ?? 0))
  }
}
