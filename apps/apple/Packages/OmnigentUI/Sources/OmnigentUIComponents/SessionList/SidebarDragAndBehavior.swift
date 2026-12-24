import CoreGraphics
import Foundation
import Observation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentWorkspaceUI

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// What a sidebar drag carries: a session or a project, as tagged text so a drop from outside
/// the sidebar is ignored.
nonisolated enum SidebarDragItem: Hashable {
  case session(String)
  case project(String)

  private static let sessionPrefix = "omnigent-session:"
  private static let projectPrefix = "omnigent-project:"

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

/// Where a session was dropped (the web's `SidebarDropTarget`).
nonisolated public enum SidebarDropTarget: Hashable, Sendable {
  /// A project folder.
  case project(SessionProject)
  /// A row of a project: a session of that project takes its slot, any other is filed there.
  case projectSlot(SessionProject, String)
  /// The Pinned header.
  case pinned
  /// A pinned row: the dragged session takes its slot.
  case pinSlot(String)
  /// The Sessions list: out of its project.
  case sessions
  /// A row's middle: into that session's nest.
  case nest(SessionSummary)
  /// The Remove from nest zone: out of its nest.
  case leaveNest
}

/// What a session drop does (the web's `resolveSidebarDrop`).
nonisolated public enum SidebarDropAction: Hashable, Sendable {
  /// File into the project, unpinning a pin so it shows there.
  case move(to: SessionProject, unpin: Bool)
  /// Take it out of its project, unpinning a pin.
  case ungroup(unpin: Bool)
  /// Pin it, into a pinned row's slot when given (also reorders a pin).
  case pin(slotOf: String?)
  /// Unpin it.
  case unpin
  /// Nothing to do.
  case none

  /// The action for dropping `session` (filed in `project`, shared with the viewer or not) on
  /// `target`. Filing is owner-only, so a shared session only pins and unpins.
  public static func resolve(
    session: SessionSummary, project: SessionProject?, isShared: Bool, target: SidebarDropTarget
  ) -> Self {
    switch target {
    case .project(let destination), .projectSlot(let destination, _):
      let isSame = destination.id == project?.id && !session.isPinned
      if isShared || destination.isPlaceholder || isSame { return .none }
      return .move(to: destination, unpin: session.isPinned)
    case .pinned:
      return session.isPinned || !session.canPin || session.isArchived ? .none : .pin(slotOf: nil)
    case .pinSlot(let id):
      return id == session.id || !session.canPin || session.isArchived ? .none : .pin(slotOf: id)
    case .sessions:
      if project != nil, !isShared { return .ungroup(unpin: session.isPinned) }
      return session.isPinned ? .unpin : .none
    case .nest, .leaveNest:
      return .none
    }
  }
}

nonisolated extension SidebarDropTarget {
  /// The group whose rows change places when one is dropped on this row.
  var group: SessionGroup? {
    switch self {
    case .pinSlot: .pinned
    case .projectSlot(let project, _): .project(project.id)
    case .project, .pinned, .sessions, .nest, .leaveNest: nil
    }
  }
}

extension SessionProject {
  /// `projects` with `moving` placed at `target`'s index (the web's `arrayMove`); empty when
  /// either is missing or they are the same.
  static func reordered(_ projects: [Self], moving: String, onto target: String) -> [Self] {
    projects.reordered(moving: moving, onto: target)
  }
}

/// Resolves sidebar drops into host actions: a session onto Pinned, a pinned row, a project or
/// the Sessions list, and a project onto another project (reorder). Only the default grouping
/// has drop targets, as on the web.
struct SidebarDropHandler {
  let state: SidebarViewState
  let actions: SidebarActions

  /// Where a drop on a row of `section` goes: a pinned row's slot, or out of a project. A row
  /// nested in its family stands for Pinned itself, so nothing lands inside a family.
  func rowTarget(
    _ session: SessionSummary, in section: SidebarSections.Section, isNested: Bool = false
  ) -> SidebarDropTarget? {
    if section.isPinned { return isNested ? .pinned : .pinSlot(session.id) }
    guard state.display.groupBy == .default else { return nil }
    return section.showsDisplayMenu ? .sessions : nil
  }

  /// Where a drop on `section`'s header goes.
  func sectionTarget(_ section: SidebarSections.Section) -> SidebarDropTarget? {
    if section.isPinned { return .pinned }
    guard state.display.groupBy == .default else { return nil }
    return section.showsDisplayMenu ? .sessions : nil
  }

  /// The group and its new order when `session` is dropped on another row of its own group; a
  /// family moves as one.
  func reordering(_ session: SessionSummary, onto target: SidebarDropTarget)
    -> (group: SessionGroup, ids: [String])?
  {
    let (group, targetID): (SessionGroup, String)
    switch target {
    case .pinSlot(let id) where session.isPinned: (group, targetID) = (.pinned, id)
    case .projectSlot(let project, let id) where project.sessionIds.contains(session.id):
      (group, targetID) = (.project(project.id), id)
    case .pinSlot, .projectSlot, .project, .pinned, .sessions, .nest, .leaveNest: return nil
    }
    let units = SidebarSections.units(of: group, in: state)
    let moved = units.reordered(moving: session.id, onto: targetID)
    return moved.isEmpty ? nil : (group, SidebarSections.orderIDs(moved, in: group))
  }

  /// A row's Move submenu in `group`, among its families and other rows; none outside a group
  /// that orders itself, for a group of one, or without the host's action.
  func move(in group: SessionGroup?) -> SessionRowMove? {
    guard let group, let reorder = actions.reorderGroup,
      SidebarSections.units(of: group, in: state).count > 1
    else { return nil }
    return SessionRowMove(
      rows: { SidebarSections.units(of: group, in: state) },
      save: { rows in reorder(group, SidebarSections.orderIDs(rows, in: group)) })
  }

  /// Carries out the drop; `false` when it does nothing.
  @MainActor func drop(_ item: SidebarDragItem, on target: SidebarDropTarget) -> Bool {
    switch item {
    case .project(let id):
      guard case .project(let destination) = target, let reorder = actions.reorderProjects
      else { return false }
      let order = SessionProject.reordered(state.projects, moving: id, onto: destination.id)
      if order.isEmpty { return false }
      reorder(order)
      return true
    case .session(let id):
      if case .nest(let destination) = target { return nestDrop(id, into: destination) }
      if target == .leaveNest { return nestDrop(id, into: nil) }
      // A nested member pins, moves and orders with its representative.
      guard let dropSession = actions.dropSession,
        let session = state.list.sessions.first(where: { $0.id == id }),
        !session.isNestedMember
      else { return false }
      if let reorder = actions.reorderGroup, let order = reordering(session, onto: target) {
        reorder(order.group, order.ids)
        return true
      }
      let action = SidebarDropAction.resolve(
        session: session, project: state.projects.first { $0.sessionIds.contains(id) },
        isShared: state.rowInfo[id]?.isShared == true, target: target)
      if action == .none { return false }
      if case .pin = action, !session.isPinned, state.pinnedCount >= state.pinLimit {
        return false
      }
      dropSession(session, action)
      return true
    }
  }
}

// MARK: - SidebarNestDrop

/// Where a drag over a session row would land: the row itself (a slot, Pinned or a project), or
/// its middle half, the row's nest (the web's `session-nest` target).
enum SidebarRowDropZone: Hashable {
  case row
  case nest

  /// Where a drop `offset` points down a row `height` tall lands: its middle half is the nest.
  static func at(_ offset: CGFloat, height: CGFloat) -> Self {
    height > 0 && abs(offset - height / 2) < height / 4 ? .nest : .row
  }
}

/// A session row as a drag source and a drop target.
struct SidebarRowDrag {
  /// The session.
  let id: String
  /// What a drag of the row carries; `nil` makes it no drag source.
  let payload: String?
  /// A drop on the row's middle joins its nest.
  let joinsNest: Bool
  var gridAccount: String?
}

extension SidebarDropHandler {
  /// An owned, active session, which the server can move between nests (the web's
  /// `canMoveNest`).
  func movesBetweenNests(_ session: SessionSummary) -> Bool {
    actions.sessions.moveToNest != nil && !session.isArchived
      && state.rowInfo[session.id]?.isShared != true
  }

  /// `session`'s row as a drag source and target: a nested member drags only to move between
  /// nests, and a row of a nest takes sessions into it where the server lets them join.
  func rowDrag(_ session: SessionSummary, movesWithFamily: Bool) -> SidebarRowDrag {
    let moves = movesBetweenNests(session)
    return SidebarRowDrag(
      id: session.id,
      payload: movesWithFamily && !moves ? nil : SidebarDragItem.session(session.id).payload,
      joinsNest: moves && session.family != nil && actions.sessions.canJoinNests,
      gridAccount: state.gridAccount)
  }

  /// Whether the dragged session `id` is a nested member, which leaves its nest when dropped
  /// outside it.
  func leavesNest(_ id: String?) -> Bool {
    guard let id, let session = state.list.sessions.first(where: { $0.id == id }) else {
      return false
    }
    return session.isNestedMember && movesBetweenNests(session)
  }

  /// A drop on a session row: on its middle into its nest; elsewhere a nested member dragged
  /// out of its nest leaves it, and anything else lands on `target`, the row's slot.
  @MainActor func rowDrop(
    _ item: SidebarDragItem, on row: SessionSummary, zone: SidebarRowDropZone,
    target: SidebarDropTarget?
  ) -> Bool {
    if zone == .nest, drop(item, on: .nest(row)) { return true }
    if case .session(let id) = item, leavesNest(id),
      state.list.sessions.first(where: { $0.id == id })?.family?.id != row.family?.id
    {
      return drop(item, on: .leaveNest)
    }
    return target.map { drop(item, on: $0) } ?? false
  }

  /// Carries out a drop of `id` into `destination`'s nest, or with `nil` out of its own; `false`
  /// when it does nothing.
  @MainActor func nestDrop(_ id: String, into destination: SessionSummary?) -> Bool {
    guard let move = actions.sessions.moveToNest,
      let session = state.list.sessions.first(where: { $0.id == id }), movesBetweenNests(session)
    else { return false }
    if let destination {
      guard actions.sessions.canJoinNests, destination.id != id,
        destination.family?.id != session.family?.id
      else { return false }
    } else if session.family == nil {
      return false
    }
    move(session, destination)
    return true
  }
}

// MARK: - SidebarBehavior

/// The web sidebar's behavior beyond its saved choices: every section opens while searching
/// (the user can still collapse one for that search), and rows hold still while the pointer is
/// over the list, so a session that updates doesn't jump out from under it.
@MainActor
@Observable
final class SidebarBehavior {
  /// Sections collapsed during the current search; the others are open while it lasts.
  var searchCollapsed: Set<String> = []
  /// Each session's position when the pointer entered the list; empty while it is outside.
  private(set) var heldOrder: [String: Int] = [:]

  /// The pointer entered or left the list.
  /// - Parameters:
  ///   - inside: Whether it is over the list now.
  ///   - sessions: The order to hold.
  func pointer(inside: Bool, sessions: [SessionSummary]) {
    if inside {
      guard heldOrder.isEmpty else { return }
      var order: [String: Int] = [:]
      for (index, session) in sessions.enumerated() where order[session.id] == nil {
        order[session.id] = index
      }
      heldOrder = order
    } else if !heldOrder.isEmpty {
      heldOrder = [:]
    }
  }

  /// `state` with its sessions in the held order, if any.
  func holding(_ state: SidebarViewState) -> SidebarViewState {
    guard !heldOrder.isEmpty else { return state }
    var state = state
    state.list.sessions = Self.holding(state.list.sessions, order: heldOrder)
    return state
  }

  /// Pins keep the core's order (they move only when dragged); the other sessions keep their
  /// held positions, and sessions that arrived since go first.
  nonisolated static func holding(_ sessions: [SessionSummary], order: [String: Int])
    -> [SessionSummary]
  {
    let pinned = sessions.filter(\.isPinned)
    let rest = sessions.filter { !$0.isPinned }.enumerated().sorted { left, right in
      let leftHeld = order[left.element.id] ?? -1
      let rightHeld = order[right.element.id] ?? -1
      return leftHeld != rightHeld ? leftHeld < rightHeld : left.offset < right.offset
    }
    return pinned + rest.map(\.element)
  }

  /// A loaded session became pinned. Discovering an existing pin during a list load keeps
  /// the user's disclosure choice.
  nonisolated static func addsPin(_ old: [SessionSummary], _ new: [SessionSummary]) -> Bool {
    guard !old.isEmpty else { return false }
    let previous = SidebarFamilies.Index(old)
    return SidebarFamilies.pinnedIDs(new).contains {
      previous.loaded[$0] != nil && !previous.pinnedIDs.contains($0)
    }
  }
}

/// The strongest state among a collapsed section's or folder's hidden rows, shown on its header
/// as the row itself would show it (the web's `projectMarkerState`).
nonisolated enum SidebarMarker: Hashable {
  case needsYou(requests: Int)
  case working
  case background
  case failed
  case disconnected
  case sandboxOff
  case unread

  static let disconnectedSymbol = "bolt.horizontal.circle"

  @MainActor
  func disconnectedTint(contrast: InterfaceContrast) -> NativeColor {
    let quiet = self == .sandboxOff && contrast != .increased
    #if os(macOS)
      return quiet ? .tertiaryLabelColor : .secondaryLabelColor
    #else
      return quiet ? .tertiaryLabel : .secondaryLabel
    #endif
  }

  static func work(backgroundOnly: Bool, unread: Bool) -> Self {
    guard backgroundOnly else { return .working }
    return unread ? .unread : .background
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

  /// The marker for `rows`, or `nil` when none has anything to show.
  static func strongest(_ rows: some Sequence<SidebarRowContent>) -> Self? {
    var totals = SidebarMarkerTotals()
    for row in rows { totals.add(hidden(row), count: 1) }
    return totals.strongest
  }

  /// What the marker says to VoiceOver.
  var accessibilityText: String {
    switch self {
    case .needsYou(let requests): requests > 1 ? "Needs you, \(requests) requests" : "Needs you"
    case .working: "Running"
    case .background: "Working in the background"
    case .failed: "Failed"
    case .disconnected, .sandboxOff: "Disconnected"
    case .unread: "Unread"
    }
  }
}

/// The marker of a collapsed section's or folder's hidden rows. It reads those rows as they are
/// now, so a hidden session's change draws the marker and not the list.
@MainActor
struct SidebarHiddenMarker {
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

/// A ``SidebarMarker`` drawn as a row draws the same state.
struct SidebarMarkerView: NativeControlConfiguration {
  typealias Coordinator = Void
  let marker: SidebarMarker
  /// Inside a button: no tooltip of its own, and running drawn as a symbol, since a progress
  /// control would stand in for the button in accessibility.
  var isInButton = false

  #if os(macOS)
    typealias Control = MacSidebarSessionActivity

    func makeControl(context: Context) -> Control { Control() }

    func refresh(_ control: Control, context: Context) {
      let label = marker.accessibilityText
      var help = label
      if case .needsYou(let requests) = marker { help = NeedsYouCapsule.help(requests: requests) }
      control.show(marker, appearance: .init(marker, in: context.environment), help: help)
      if isInButton { control.toolTip = nil }
      control.setAccessibilityElement(!isInButton)
      control.setAccessibilityRole(.image)
      control.setAccessibilityLabel(label)
    }

    func measure(_ limit: ControlSizeLimit, control: Control, context: Context) -> CGSize? {
      control.idealSize
    }
  #else
    typealias Control = MobileSessionIndicatorView

    func makeControl(context: Context) -> Control { Control() }

    func refresh(_ control: Control, context: Context) {
      let environment = context.environment
      control.show(
        .init(marker: marker, in: environment), caption: environment.font(.caption1),
        small: environment.font(.caption2), bold: environment.legibilityWeight == .bold)
      control.isAccessibilityElement = !isInButton
      control.accessibilityLabel = marker.accessibilityText
    }
  #endif
}

// MARK: - SidebarHiddenActivity

#if os(macOS) || os(iOS)

  /// A mounted heading reads each hidden session once, then only the members whose activity changes.
  @MainActor final class SidebarHiddenActivity {
    private final class Member {
      var fallback: SidebarMarker?
      var usesFallback = true
      var occurrences = 1
      var marker: SidebarMarker?
      var worker: Task<Void, Never>?
      deinit { worker?.cancel() }
    }

    private var members: [String: Member] = [:]
    private var totals = SidebarMarkerTotals()
    private var owner: ObjectIdentifier?
    private var pending: SidebarHiddenMarker?
    private var queued = false
    private var applying = false
    private var published: SidebarMarker?
    private var hasPublished = false
    private var deliver: ((SidebarMarker?) -> Void)?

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
      MainRunLoop.perform { [weak self] in
        MainActor.assumeIsolated {
          self?.queued = false
          self?.startIfNeeded()
        }
      }
    }

    func startIfNeeded() {
      guard let hidden = pending, let live = hidden.live else { return }
      pending = nil
      applying = true
      defer {
        applying = false
        publish()
      }
      if owner != ObjectIdentifier(live.rowSource) {
        members.removeAll()
        totals = SidebarMarkerTotals()
        owner = ObjectIdentifier(live.rowSource)
      }
      var previous = members
      for session in hidden.sessions {
        let fallback = SidebarMarker.hidden(hidden.state.rowContent(session))
        if let member = previous.removeValue(forKey: session.id) {
          totals.add(member.marker, count: 1 - member.occurrences)
          member.occurrences = 1
          member.fallback = fallback
          if member.usesFallback { set(fallback, for: member) }
        } else if let member = members[session.id] {
          member.occurrences += 1
          totals.add(member.marker, count: 1)
        } else {
          follow(session.id, live: live, fallback: fallback)
        }
      }
      for (id, member) in previous {
        totals.add(member.marker, count: -member.occurrences)
        member.worker?.cancel()
        members.removeValue(forKey: id)
      }
    }

    func detach() {
      pending = nil
      hasPublished = false
      deliver = nil
    }

    func cancel() {
      detach()
      members.removeAll()
      totals = SidebarMarkerTotals()
      owner = nil
      published = nil
    }

    private func follow(_ id: String, live: SidebarLive, fallback: SidebarMarker?) {
      let member = Member()
      member.fallback = fallback
      members[id] = member
      member.worker = Task.immediate { @MainActor [weak self, weak member] in
        for await row in Observations({ live.row(id, false) }) {
          guard !Task.isCancelled, let self, let member else { return }
          member.usesFallback = row == nil
          if let row {
            set(SidebarMarker.hidden(row), for: member)
          } else {
            set(member.fallback, for: member)
          }
        }
      }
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
      hasPublished = true
      published = next
      deliver?(next)
    }
  }
#endif

// MARK: - SidebarMarkerTotals

extension SessionRowInfo {
  nonisolated var disconnectedMarker: SidebarMarker { isSandboxOff ? .sandboxOff : .disconnected }
}

extension SidebarMarker {
  nonisolated static func hidden(_ row: SidebarRowContent) -> Self? {
    if let marker = activity(
      row.session.attention, backgroundOnly: row.info.backgroundOnly, unread: row.isUnread,
      requests: row.requests ?? 1)
    {
      return marker
    }
    if row.info.isDisconnected { return row.info.disconnectedMarker }
    return row.session.attention == .unread || row.isUnread ? .unread : nil
  }
}

/// The strongest hidden status, with decision counts combined across the group.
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
    if requests > 0 { return .needsYou(requests: requests) }
    return [SidebarMarker.working, .background, .failed, .disconnected, .unread, .sandboxOff].first
    {
      counts[$0, default: 0] > 0
    }
  }
}

// MARK: - SidebarMemory

/// Selection, paging and account-scoped disclosures live as long as this sidebar.
@Observable
final class SidebarMemory {
  let account: String?
  let store: UserDefaults
  var pins = SidebarGadgets.Snapshot()
  var bulk = SidebarBulkSelection()
  var inlineEdit = SidebarInlineEdit()
  var shownInProject: [String: Int] = [:]

  @ObservationIgnored lazy var autoLoads = SidebarAutoLoads()
  @ObservationIgnored lazy var behavior = SidebarBehavior()
  #if os(iOS)
    @ObservationIgnored lazy var mobileLayouts = SidebarSectionLayouts()
  #else
    @ObservationIgnored lazy var quickActions = StoredPreference(
      InterfacePreferences.sessionRowQuickActionsKey, default: true, store: store)
  #endif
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
    self.account = account
    self.store = store
  }

  func value<Value>(_ path: ReferenceWritableKeyPath<SidebarMemory, Value>) -> NativeValue<Value> {
    NativeValue(get: { self[keyPath: path] }, set: { self[keyPath: path] = $0 })
  }

  private func disclosure(_ key: String) -> StoredPreference<String> {
    StoredPreference(
      SidebarNavigationOrder.scoped(key, account: account), default: "", store: store)
  }
}

/// Both the sidebar and project board present these requests from row and project menus.
@Observable
final class SessionDialogState {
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
  > {
    NativeValue(get: { self[keyPath: path] }, set: { self[keyPath: path] = $0 })
  }

  func show(
    in context: NativeViewContext, presenter: ProjectFormPresenter? = nil,
    rowInfo: [String: SessionRowInfo], sessions sessionsActions: SessionListActions,
    projects actions: SidebarActions, choices: [ProjectRunChoice] = [],
    deletedMany: @escaping () -> Void = {}
  ) {
    let sessions = SessionDialogs(
      renaming: value(\.renaming), renameText: value(\.renameText),
      confirmingDelete: value(\.confirmingDelete),
      confirmingBulkDelete: value(\.confirmingBulkDelete),
      confirmingLeave: value(\.confirmingLeave),
      confirmingStop: value(\.confirmingStop), rowInfo: rowInfo,
      actions: sessionsActions, deletedMany: deletedMany)
    if sessions.present(in: context) { return }
    ProjectDialogs(
      prompt: value(\.projectPrompt), name: value(\.projectName),
      confirmingDelete: value(\.confirmingProjectDelete), actions: actions,
      runChoices: choices
    ).present(in: context, presenter: presenter)
  }

}

// MARK: - SidebarHeaderLayout

/// Keep the tools visible and move a long server name below the brand.
nonisolated struct SidebarHeaderFrames {
  let size: CGSize
  let brand: CGRect
  let server: CGRect?
  let tools: CGRect

  init(
    width proposed: CGFloat?, brand: CGSize, server: CGSize?, tools: CGSize,
    spacing: CGFloat, rightToLeft: Bool = false
  ) {
    let toolsGap = tools.width > 0 ? spacing : 0
    let ideal = brand.width + (server.map { $0.width + spacing } ?? 0) + toolsGap + tools.width
    let width = proposed.flatMap { $0.isFinite ? max(0, $0) : nil } ?? ideal
    let wrapped = server != nil && width < ideal
    let firstRow = max(brand.height, tools.height, wrapped ? 0 : server?.height ?? 0)
    let toolsStart = max(0, width - tools.width)
    let available = max(0, toolsStart - toolsGap)
    func frame(_ size: CGSize, leading: CGFloat, top: CGFloat? = nil) -> CGRect {
      CGRect(
        x: rightToLeft ? width - leading - size.width : leading,
        y: top ?? (firstRow - size.height) / 2, width: size.width, height: size.height)
    }
    self.brand = frame(CGSize(width: min(available, brand.width), height: brand.height), leading: 0)
    self.tools = frame(tools, leading: toolsStart)
    self.server = server.map { name in
      wrapped
        ? frame(
          CGSize(width: min(width, name.width), height: name.height), leading: 0,
          top: firstRow + spacing)
        : frame(name, leading: available - name.width)
    }
    size = CGSize(width: width, height: max(firstRow, self.server?.maxY ?? 0))
  }
}
