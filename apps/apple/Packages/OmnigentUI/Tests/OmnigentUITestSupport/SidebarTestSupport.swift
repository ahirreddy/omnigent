import enum OmnigentCoreFFI.AttentionState
import enum OmnigentCoreFFI.SessionFilter
import enum OmnigentCoreFFI.SessionListStatus
import struct OmnigentCoreFFI.SessionFamily
import Foundation
import OmnigentPlatform

@testable import OmnigentUIComponents

#if os(macOS)
  import AppKit
  import Observation
  import OmnigentViewTesting
  import Testing
#elseif os(iOS)
  import UIKit
#endif

/// Keeps the sidebar mounted as its observable fixtures change.
@MainActor
final class SidebarHarness: NativeSlot {
  private let observation = NativeObservation()

  init(in context: NativeViewContext = .init(), build: @escaping @MainActor () -> SidebarView) {
    super.init(frame: .zero)
    observation.observe { [weak self] in
      guard let self else { return }
      let next = build()
      if let content {
        next.update(content, in: context)
      } else {
        content = next.makeView(in: context)
      }
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
}

#if os(macOS)
  /// The list, its rows and the hover a real pointer causes, on top of `OffscreenWindow`.
  extension OffscreenWindow {
    /// The first list in the window.
    var list: NSTableView? { allViews.lazy.compactMap { $0 as? NSTableView }.first }

    /// Borderless actions in tree order, excluding hidden controls and popup menus.
    var plainButtons: [NSButton] {
      drawnViews.compactMap { $0 as? NSButton }.filter {
        !($0 is NSPopUpButton) && !$0.isBordered && !$0.isHiddenOrHasHiddenAncestor
      }
    }

    /// The buttons that collapse and expand a list's sections, top to bottom.
    var sectionToggles: [NSButton] {
      guard let list else { return [] }
      return allViews.compactMap { $0 as? MacSidebarHeadingButton }
        .filter { $0.accessibilityIdentifier().hasPrefix("sidebar-disclosure-") }
        .sorted { list.row(for: $0) < list.row(for: $1) }
    }

    /// A list row's middle, from the top left of the view.
    func center(ofRow row: Int) throws -> CGPoint {
      let list = try #require(list)
      let frame = list.convert(list.rect(ofRow: row), to: activeWindow.contentView)
      return CGPoint(x: frame.midX, y: frame.midY)
    }

    /// Clicks a list row with the real mouse path: a session row and a navigation row alike.
    func clickRow(_ row: Int, modifiers: NSEvent.ModifierFlags = []) throws {
      try click(center(ofRow: row), modifiers: modifiers)
    }

    /// Selects a row without an event, as the list's own click handling ends up doing.
    func selectRow(_ row: Int) throws {
      try #require(list).selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
      settle()
    }

    /// The context menu of a list row, with its actions wired as a right click wires them.
    func menu(ofRow row: Int) throws -> NSMenu? {
      try contextMenu(at: center(ofRow: row))
    }

    /// Opens the `Menu` that is this control in `controlFrames`, and returns its items.
    func openMenu(control index: Int) throws -> NSMenu {
      let frame = try #require(controlFrames.indices.contains(index) ? controlFrames[index] : nil)
      return try openMenu(CGPoint(x: frame.midX, y: frame.midY))
    }

    /// Opens a `Menu`, and returns its items.
    func openMenu(_ popUp: NSView) throws -> NSMenu {
      let frame = popUp.convert(popUp.bounds, to: activeWindow.contentView)
      return try openMenu(CGPoint(x: frame.midX, y: frame.midY))
    }

    /// Captures and dismisses the menu opened by a keyboard or accessibility action.
    func menuOpened(perform: () throws -> Void) rethrows -> NSMenu? {
      nonisolated(unsafe) var opened: NSMenu?
      let center = NotificationCenter.default
      let token = center.addObserver(
        forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil
      ) { note in
        nonisolated(unsafe) let menu = note.object as? NSMenu
        unsafe opened = menu
        let tracking = CFRunLoopMode(RunLoop.Mode.eventTracking.rawValue as CFString)
        CFRunLoopPerformBlock(CFRunLoopGetMain(), tracking.rawValue) {
          MainActor.assumeIsolated { unsafe menu?.cancelTrackingWithoutAnimation() }
        }
        CFRunLoopWakeUp(CFRunLoopGetMain())
      }
      defer { center.removeObserver(token) }
      try perform()
      let deadline = ProcessInfo.processInfo.systemUptime + 1
      while unsafe opened == nil, ProcessInfo.processInfo.systemUptime < deadline {
        MainLoop.run(for: 0.02)
      }
      return unsafe opened
    }

    /// Delivers hover events to the native tracking areas at the row center.
    func hoverRow(_ row: Int) throws {
      let point = try center(ofRow: row)
      let event = try #require(
        NSEvent.mouseEvent(
          with: .mouseMoved, location: host.convert(point, to: nil), modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
          context: nil, eventNumber: 1, clickCount: 0, pressure: 0))
      let targets = trackedListViews.filter { $0.convert($0.visibleRect, to: host).contains(point) }
      for target in targets {
        target.mouseEntered(with: event)
        target.mouseMoved(with: event)
      }
      settle()
    }

    /// The list row that shows `sessionID`, by its row's accessibility frame.
    func listRow(of sessionID: String) throws -> Int? {
      let list = try #require(list)
      let frame = try withAccessibilityTree { try listElementFrame("session-row-\(sessionID)") }
      let row = list.row(at: list.convert(CGPoint(x: frame.midX, y: frame.midY), from: host))
      return row < 0 ? nil : row
    }

    /// Native cells can expose custom accessibility elements alongside their child controls.
    func listElement(_ identifier: String) throws -> NSObject {
      var pending: [Any] = allViews.filter { !$0.isHiddenOrHasHiddenAncestor }
      var seen = Set<ObjectIdentifier>()
      while let next = pending.popLast() {
        guard let element = next as? NSObject, seen.insert(ObjectIdentifier(element)).inserted
        else { continue }
        if Self.listAttribute("accessibilityIdentifier", of: element) as? String == identifier {
          return element
        }
        pending.append(
          contentsOf: Self.listAttribute("accessibilityChildren", of: element) as? [Any] ?? [])
      }
      throw OffscreenWindowError.notFound(identifier)
    }

    /// Where the element is, from the top left of the window's root view.
    func listElementFrame(_ identifier: String) throws -> CGRect {
      let frame = Self.listAttribute("accessibilityFrame", of: try listElement(identifier))
      guard let onScreen = (frame as? NSValue)?.rectValue else {
        throw OffscreenWindowError.notFound("the frame of \(identifier)")
      }
      return host.convert(window.convertFromScreen(onScreen), from: nil)
    }

    /// Clicks the middle of the element.
    func clickListElement(_ identifier: String) throws {
      let frame = try withAccessibilityTree { try listElementFrame(identifier) }
      try click(CGPoint(x: frame.midX, y: frame.midY))
    }

    private static func listAttribute(_ name: String, of element: NSObject) -> Any? {
      element.responds(to: NSSelectorFromString(name)) ? element.value(forKey: name) : nil
    }

    /// Ends a hover over a list row.
    func endRowHover() throws {
      let event = try #require(
        NSEvent.mouseEvent(
          with: .mouseMoved, location: .zero, modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
          context: nil, eventNumber: 1, clickCount: 0, pressure: 0))
      for target in trackedListViews {
        target.mouseExited(with: event)
      }
      settle()
    }

    private var trackedListViews: [NSView] {
      guard let list else { return [] }
      return drawnViews.filter { view in
        view.isDescendant(of: list) && !view.isHiddenOrHasHiddenAncestor
          && view.trackingAreas.contains { $0.options.contains(.mouseEnteredAndExited) }
      }
    }

    /// The borderless buttons in a list row.
    func plainButtons(inRow row: Int) throws -> [NSButton] {
      let list = try #require(list)
      return plainButtons.filter { button in
        let frame = button.convert(button.bounds, to: list)
        return list.row(at: CGPoint(x: frame.midX, y: frame.midY)) == row
      }
    }

    /// The `Menu`s in a list row.
    func popUps(inRow row: Int) throws -> [NSButton] {
      let list = try #require(list)
      return popUps.filter { button in
        let frame = button.convert(button.bounds, to: list)
        return list.row(at: CGPoint(x: frame.midX, y: frame.midY)) == row
      }
    }
  }

  extension NSMenu {
    /// Every item's title at this level, without separators.
    var titles: [String] { items.filter { !$0.isSeparatorItem }.map(\.title) }

    /// The item with this title, at any depth.
    func item(named title: String) -> NSMenuItem? {
      for item in items {
        if item.title == title { return item }
        if let found = item.submenu?.item(named: title) { return found }
      }
      return nil
    }
  }

  /// Records what the sidebar asks its host to do, and holds the state a host would.
  @MainActor
  @Observable
  final class SidebarSpy {
    var calls: [String] = []
    var selection: SidebarDestination?
    var search = ""
    var state: SidebarViewState
    /// Deleting a session an automation runs from deletes the automation too.
    var deletesSourceAutomations = false
    /// The server keeps a mute per viewer, so rows offer Mute.
    var offersMute = false
    /// Muted sessions with activity not seen, which their menus offer to mark read.
    var mutedUnseen: Set<String> = []

    init(_ state: SidebarViewState) {
      self.state = state
      // The sidebar keeps these across launches; each test starts from a fresh install.
      UserDefaults.standard.removeObject(forKey: SidebarNavigationOrder.collapsedSectionsKey)
      UserDefaults.standard.removeObject(forKey: SidebarNavigationOrder.expandedProjectsKey)
      SystemSideEffects.reset()
    }

    var sessionActions: SessionListActions {
      var actions = SessionListActions()
      actions.deletesSourceAutomations = deletesSourceAutomations
      actions.setPinned = { [self] in calls.append("pin \($0.id) \($1)") }
      actions.setArchived = { [self] in calls.append("archive \($0.id) \($1)") }
      actions.rename = { [self] in calls.append("rename \($0.id) \($1)") }
      actions.setUnread = { [self] in calls.append("unread \($0.id) \($1)") }
      if offersMute {
        actions.setMuted = { [self] in calls.append("mute \($0.id) \($1)") }
        actions.hasUnseenWhileMuted = { [self] in mutedUnseen.contains($0) }
      }
      actions.share = { [self] in calls.append("share \($0.id)") }
      actions.fork = { [self] in calls.append("fork \($0.id)") }
      actions.moveToProject = { [self] in calls.append("move \($0.id) \($1?.id ?? "none")") }
      actions.stop = { [self] in calls.append("stop \($0.id)") }
      actions.delete = { [self] in calls.append("delete \($0.id)") }
      actions.leave = { [self] in calls.append("leave \($0.id)") }
      actions.openInNewWindow = { [self] in calls.append("window \($0.id)") }
      actions.openInSplit = { [self] in calls.append("split \($0.id)") }
      actions.webURL = { URL(string: "https://example.test/s/\($0.id)") }
      actions.newSession = { [self] in calls.append("new session") }
      actions.retry = { [self] in calls.append("retry") }
      return actions
    }

    var actions: SidebarActions {
      var actions = SidebarActions(
        sessions: sessionActions, setDisplay: { [self] in calls.append("display \($0.show)") },
        setQuickFilter: { [self] in calls.append("filter \($0?.rawValue ?? "none")") },
        switchServer: { [self] in calls.append("server \($0.id)") },
        addServer: { [self] in calls.append("add server") },
        openServerSettings: { [self] in calls.append("server settings") },
        undo: { [self] in calls.append("undo \($0.id)") },
        dismissUndo: { [self] in calls.append("dismiss undo") },
        viewArchived: { [self] in calls.append("view archived") })
      actions.createProject = { [self] in calls.append("create \($0) \($1 ?? "-") \($2?.id ?? "-")")
      }
      actions.renameProject = { [self] in calls.append("rename project \($0.id) \($1) \($2 ?? "-")")
      }
      actions.deleteProject = { [self] in calls.append("delete project \($0.id)") }
      actions.setArchivedMany = { [self] in
        calls.append("archive many \($0.map(\.id).joined(separator: ",")) \($1)")
      }
      actions.moveMany = { [self] in
        calls.append("move many \($0.map(\.id).joined(separator: ",")) \($1?.id ?? "none")")
      }
      actions.dropSession = { [self] in calls.append("drop \($0.id) \($1)") }
      actions.reorderProjects = { [self] in
        calls.append("reorder \($0.map(\.id).joined(separator: ","))")
      }
      actions.newSessionInProject = { [self] in calls.append("new in \($0.id)") }
      actions.openProjectSettings = { [self] in calls.append("project settings \($0.id)") }
      actions.setProjectSort = { [self] in calls.append("project sort \($0)") }
      actions.setGroupSort = { [self] in calls.append("sort \($0.key) \($1)") }
      actions.reorderGroup = { [self] in
        calls.append("order \($0.key) \($1.joined(separator: ","))")
      }
      actions.signOut = { [self] in calls.append("sign out") }
      actions.loadMoreSessions = { [self] in calls.append("load more") }
      actions.loadProjectPage = { [self] in calls.append("load project \($0.id)") }
      actions.setFamilyCollapsed = { [self] key, collapsed in
        if collapsed {
          state.collapsedFamilies.insert(key)
        } else {
          state.collapsedFamilies.remove(key)
        }
      }
      return actions
    }
  }

  extension SidebarHarness {
    convenience init(
      spy: SidebarSpy, actions: SidebarActions? = nil, isPeek: Bool = false,
      in context: NativeViewContext = .init()
    ) {
      var context = context
      context.isSidebarPeek = isPeek
      let selection = NativeValue(get: { spy.selection }, set: { spy.selection = $0 })
      let search = NativeValue(get: { spy.search }, set: { spy.search = $0 })
      self.init(in: context) {
        SidebarView(
          state: spy.state, selection: selection, searchText: search,
          actions: actions ?? spy.actions)
      }
    }
  }

  /// Sessions most sidebar tests share. With every action set the rows are: 0 New session,
  /// 1 Inbox, 2 Canvas, 3 Running, 4 Needs you, then each section's header and rows.
  enum SidebarFixture {
    static let pinned = SessionSummary(id: "pinned", title: "Pinned one", isPinned: true)
    static let beta = SessionSummary(id: "beta", title: "Beta")
    static let gamma = SessionSummary(id: "gamma", title: "Gamma")

    /// Rows: 5 Pinned header, 6 pinned, 7 Projects header, 8 "No projects", 9 Sessions header,
    /// 10 beta, 11 gamma.
    static var state: SidebarViewState {
      SidebarViewState(list: SessionListViewState(sessions: [pinned, beta, gamma]))
    }
    static let pinnedRow = 6
    static let betaRow = 10
    static let gammaRow = 11
  }
#endif

/// A family of three sessions, Coordinator (its representative and source), Implementation and
/// Review, beside a session of its own, Solo. In the list's order (most recent first)
/// Implementation leads, so the family stands first.
enum FamilyFixture {
  static let familyID = "coord"
  static let family = SessionFamilyInfo(
    id: familyID, representativeID: "coord", representativeTitle: "Coordinator")

  /// A member of `family`, nested unless it is the representative, as the core reports it: a
  /// nested member can't be pinned on its own.
  static func member(
    _ id: String, _ title: String, updatedAt: Int64, family: SessionFamilyInfo = family,
    isPinned: Bool = false, attention: SessionAttentionState? = nil
  ) -> SessionSummary {
    let isNested = family.representativeID.map { $0 != id } ?? false
    return SessionSummary(
      id: id, title: title, updatedAt: updatedAt, isPinned: isPinned, canPin: !isNested,
      attention: attention, isNestedMember: isNested, family: family)
  }

  static var coordinator: SessionSummary { member("coord", "Coordinator", updatedAt: 500) }
  static var implementation: SessionSummary { member("impl", "Implementation", updatedAt: 900) }
  static var review: SessionSummary { member("review", "Review", updatedAt: 300) }
  static let solo = SessionSummary(id: "solo", title: "Solo", updatedAt: 700)

  /// Creation times: the representative first, then Implementation, then Review.
  static let created: [String: Int64] = ["coord": 100, "impl": 200, "review": 300, "solo": 50]

  /// The list's order: Implementation, Solo, Coordinator, Review.
  static var sessions: [SessionSummary] { [implementation, solo, coordinator, review] }

  /// A sidebar of `sessions` (the fixture's by default), each with its creation time.
  static func state(_ sessions: [SessionSummary] = sessions) -> SidebarViewState {
    var state = SidebarViewState(list: SessionListViewState(sessions: sessions))
    state.rowInfo = created.mapValues { SessionRowInfo(createdAt: $0) }
    return state
  }

  /// The family pinned by its representative's pin, as the server reports a family pin.
  static var pinnedState: SidebarViewState {
    let pinnedFamily = SessionFamilyInfo(
      id: familyID, representativeID: "coord", representativeTitle: "Coordinator",
      isPinned: true, pinnedAt: "1700000000000")
    return state([
      member("coord", "Coordinator", updatedAt: 500, family: pinnedFamily, isPinned: true),
      member("impl", "Implementation", updatedAt: 900, family: pinnedFamily),
      solo, member("review", "Review", updatedAt: 300, family: pinnedFamily),
    ])
  }

  static func ids(_ sessions: [SessionSummary]) -> [String] { sessions.map(\.id) }
}

/// A sidebar with nesting at every level: Pinned holds a family (Release Rollout over Release
/// Notes) among childless pins; the Gateway folder holds an expanded family (Spoke Tests over
/// Plan Review), a collapsed one (Monitor Job) and a childless session, with one more under Show
/// more; Shared holds one session and Sessions a family (Research Lead over two members) beside a
/// childless one. Every row has the same harness, so their marks draw alike.
enum SidebarNestingFixture {
  static let project = SessionProject(
    id: "gateway", name: "Gateway",
    sessionIds: ["spokes", "plan", "monitor", "monitor-run", "internals", "extra"])
  static let collapsedProject = SessionProject(id: "tools", name: "Tooling", sessionIds: ["tool"])

  private static let rolloutFamily = SessionFamilyInfo(
    id: "rollout", representativeID: "rollout", representativeTitle: "Release Rollout",
    isPinned: true, pinnedAt: "1700000000000")
  private static let spokesFamily = SessionFamilyInfo(
    id: "spokes", representativeID: "spokes", representativeTitle: "Spoke Tests")
  private static let monitorFamily = SessionFamilyInfo(
    id: "monitor", representativeID: "monitor", representativeTitle: "Monitor Job")
  private static let researchFamily = SessionFamilyInfo(
    id: "research", representativeID: "research", representativeTitle: "Research Lead")

  private static func member(
    _ id: String, _ title: String, _ family: SessionFamilyInfo, updatedAt: Int64,
    attention: SessionAttentionState? = nil
  ) -> SessionSummary {
    FamilyFixture.member(
      id, title, updatedAt: updatedAt, family: family,
      isPinned: family.isPinned && family.representativeID == id, attention: attention)
  }

  /// The sessions, most recent first.
  static var sessions: [SessionSummary] {
    [
      member("rollout", "Release Rollout", rolloutFamily, updatedAt: 990),
      member("notes", "Release Notes", rolloutFamily, updatedAt: 980),
      SessionSummary(id: "workers", title: "Provision Workers", updatedAt: 970, isPinned: true),
      SessionSummary(
        id: "deploy", title: "Deployment Check", updatedAt: 960, isPinned: true,
        attention: .needsYou),
      SessionSummary(id: "keys", title: "Key Rotation", updatedAt: 950, isPinned: true),
      member("spokes", "Spoke Tests", spokesFamily, updatedAt: 940),
      member("plan", "Plan Review", spokesFamily, updatedAt: 930, attention: .working),
      member("monitor", "Monitor Job", monitorFamily, updatedAt: 920),
      member("monitor-run", "Monitor Run", monitorFamily, updatedAt: 910),
      SessionSummary(id: "internals", title: "Build Internals", updatedAt: 900),
      SessionSummary(id: "extra", title: "Cache Warmup", updatedAt: 890, attention: .needsYou),
      SessionSummary(id: "tool", title: "Lint Rules", updatedAt: 880),
      SessionSummary(id: "shared", title: "Shared Review", updatedAt: 870),
      member("research", "Research Lead", researchFamily, updatedAt: 860),
      member("helper", "Research Helper", researchFamily, updatedAt: 850),
      member("summary", "Research Summary", researchFamily, updatedAt: 845),
      SessionSummary(id: "loose", title: "Loose Notes", updatedAt: 840),
    ]
  }

  /// The sidebar, a minute after the newest update, with the Monitor Job family collapsed.
  static var state: SidebarViewState {
    var state = SidebarViewState(
      list: SessionListViewState(
        sessions: sessions, attentionCounts: ["deploy": 3, "extra": 2],
        now: Date(timeIntervalSince1970: 1050)))
    state.projects = [project, collapsedProject]
    var info: [String: SessionRowInfo] = [:]
    for (index, session) in sessions.enumerated() {
      info[session.id] = SessionRowInfo(harness: "claude", createdAt: Int64(100 + index))
    }
    info["shared"]?.isShared = true
    info["helper"]?.hasDraft = true
    state.rowInfo = info
    state.collapsedFamilies = [SidebarFamilyScope.project(project.id).key(family: "monitor")]
    // Gateway has more on the server, so its Show more row draws.
    state.paging.projectsWithMore = [project.id]
    return state
  }

  /// The rows at each depth, each a parent and a childless sibling where the level has both.
  static let topLevel = ["rollout", "workers", "deploy", "keys", "shared", "research", "loose"]
  /// The rows directly in the Gateway folder.
  static let inProject = ["spokes", "monitor", "internals"]
  /// Rows nested in a family outside any folder.
  static let nested = ["notes", "helper", "summary"]
  /// A row nested in a family inside the folder.
  static let nestedInProject = ["plan"]
}

/// A sidebar shaped like a real one with several projects: two childless pins; Gateway with an
/// expanded family of two members and a family with one; Docs with one session; Tooling
/// collapsed; Infra with two childless sessions; then Shared and Sessions.
enum SidebarProjectsFixture {
  static let gateway = SessionProject(
    id: "gateway", name: "Gateway",
    sessionIds: ["spokes", "plan", "load", "monitor", "monitor-run"])
  static let docs = SessionProject(id: "docs", name: "Docs", sessionIds: ["guide"])
  static let tooling = SessionProject(id: "tools", name: "Tooling", sessionIds: ["lint"])
  static let infra = SessionProject(id: "infra", name: "Infra", sessionIds: ["rotate", "images"])
  /// The folders open in the fixture: all but Tooling.
  static let expanded = ["gateway", "docs", "infra"]

  private static let spokesFamily = SessionFamilyInfo(
    id: "spokes", representativeID: "spokes", representativeTitle: "Spoke Tests")
  private static let monitorFamily = SessionFamilyInfo(
    id: "monitor", representativeID: "monitor", representativeTitle: "Monitor Job")

  /// The sessions, most recent first.
  static var sessions: [SessionSummary] {
    let member = { (id: String, title: String, family: SessionFamilyInfo, updatedAt: Int64) in
      FamilyFixture.member(id, title, updatedAt: updatedAt, family: family)
    }
    return [
      SessionSummary(id: "rollout", title: "Rollout Plan", updatedAt: 990, isPinned: true),
      SessionSummary(id: "incident", title: "Incident Review", updatedAt: 980, isPinned: true),
      member("spokes", "Spoke Tests", spokesFamily, 970),
      member("plan", "Plan Review", spokesFamily, 960),
      member("load", "Load Check", spokesFamily, 955),
      member("monitor", "Monitor Job", monitorFamily, 950),
      member("monitor-run", "Monitor Run", monitorFamily, 940),
      SessionSummary(id: "guide", title: "Write Guide", updatedAt: 930),
      SessionSummary(id: "lint", title: "Lint Rules", updatedAt: 920),
      SessionSummary(id: "rotate", title: "Rotate Keys", updatedAt: 910),
      SessionSummary(id: "images", title: "Bump Images", updatedAt: 900),
      SessionSummary(id: "shared", title: "Shared Review", updatedAt: 890),
      SessionSummary(id: "loose", title: "Loose Notes", updatedAt: 880),
      SessionSummary(id: "scratch", title: "Scratch Pad", updatedAt: 870),
    ]
  }

  /// The sidebar, a minute after the newest update.
  static var state: SidebarViewState {
    var state = SidebarViewState(
      list: SessionListViewState(sessions: sessions, now: Date(timeIntervalSince1970: 1050)))
    state.projects = [gateway, docs, tooling, infra]
    var info: [String: SessionRowInfo] = [:]
    for (index, session) in sessions.enumerated() {
      info[session.id] = SessionRowInfo(harness: "claude", createdAt: Int64(100 + index))
    }
    info["shared"]?.isShared = true
    state.rowInfo = info
    return state
  }
}

#if os(macOS)
  /// A window as drawn, read a point at a time, in points from the top left of its host.
  @MainActor
  struct Snapshot {
    let bitmap: NSBitmapImageRep
    let scale: CGFloat

    init(_ screen: OffscreenWindow<NSView>) throws {
      let host = screen.host
      bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
      host.cacheDisplay(in: host.bounds, to: bitmap)
      scale = CGFloat(bitmap.pixelsWide) / host.bounds.width
    }

    /// Whether `point` draws in another color than `background`.
    func inks(_ point: CGPoint, against background: CGPoint) -> Bool {
      guard let ink = color(point), let blank = color(background) else { return false }
      return Self.differs(ink, blank)
    }

    /// The runs of columns from `start` to `end`, leading to trailing, where a pixel within the
    /// heights `bands` differs from the most common color there: the background, or a row's fill.
    /// Each run ends where the first blank column starts.
    func inkRuns(from start: CGFloat, to end: CGFloat, bands: [ClosedRange<CGFloat>])
      -> [ClosedRange<CGFloat>]
    {
      let pixel = 1 / scale
      let columns = Array(stride(from: (start * scale).rounded(.down) * pixel, to: end, by: pixel))
      let heights = bands.flatMap { band in
        Array(stride(from: band.lowerBound, through: band.upperBound, by: pixel))
      }
      let grid = columns.map { column in
        heights.compactMap { color(CGPoint(x: column, y: $0)) }
      }
      var counts: [UInt32: (count: Int, color: NSColor)] = [:]
      for color in grid.joined() {
        let key = Self.key(color)
        counts[key] = ((counts[key]?.count ?? 0) + 1, color)
      }
      guard let background = counts.values.max(by: { $0.count < $1.count })?.color else {
        return []
      }
      var runs: [ClosedRange<CGFloat>] = []
      var runStart: CGFloat?
      for (column, colors) in zip(columns, grid) {
        let inked = colors.contains { Self.differs($0, background) }
        if inked, runStart == nil { runStart = column }
        if !inked, let first = runStart {
          runs.append(first...column)
          runStart = nil
        }
      }
      if let first = runStart { runs.append(first...end) }
      return runs
    }

    private func color(_ point: CGPoint) -> NSColor? {
      bitmap.colorAt(x: Int(point.x * scale), y: Int(point.y * scale))?.usingColorSpace(.deviceRGB)
    }

    private static func differs(_ ink: NSColor, _ blank: NSColor) -> Bool {
      let difference = max(
        abs(ink.redComponent - blank.redComponent), abs(ink.greenComponent - blank.greenComponent),
        abs(ink.blueComponent - blank.blueComponent))
      return difference > 0.06
    }

    /// A color in 5 bits a channel, so near-equal colors count as one.
    private static func key(_ color: NSColor) -> UInt32 {
      let channel = { (value: CGFloat) in UInt32(min(max(value, 0), 1) * 31) }
      return channel(color.redComponent) << 10 | channel(color.greenComponent) << 5
        | channel(color.blueComponent)
    }
  }

  /// A sidebar row as drawn: where it is, and what draws across its icon's height.
  struct DrawnRow {
    /// The whole list row.
    let frame: CGRect
    /// The marks within 8 points of the row's middle, leading to trailing.
    let marks: [ClosedRange<CGFloat>]
    /// The same, leaving out the row's middle 4 points, where a nested row's connector turns
    /// toward its icon in a line as wide as an icon.
    /// An icon stays wide above and below the middle; the line does not.
    let solid: [ClosedRange<CGFloat>]

    /// The native folder symbol inks 12–13 points of its 16-point slot. A chevron is narrower,
    /// and a connector disappears outside the middle band.
    var icon: ClosedRange<CGFloat>? {
      marks.first { mark in
        mark.upperBound - mark.lowerBound >= 12
          && solid.contains { $0.upperBound - $0.lowerBound >= 8 && mark.contains($0.lowerBound) }
      }
    }

    /// Where the title starts: the first mark after the icon.
    var title: CGFloat? {
      guard let icon else { return nil }
      return marks.first { $0.lowerBound >= icon.upperBound + 2 }?.lowerBound
    }

    /// The marks before the icon: a chevron, or a connector.
    var lead: [ClosedRange<CGFloat>] {
      guard let icon else { return marks }
      return marks.filter { $0.upperBound <= icon.lowerBound }
    }
  }

  extension OffscreenWindow {
    /// The list rows holding the elements `identifiers` name, as `picture` draws them from
    /// `start` to `end`. A row whose content is its only element reports its whole cell as that
    /// element's frame, so the row's icon and title are found by their ink, not by frame.
    func drawnRows(
      _ identifiers: [String], in picture: Snapshot, from start: CGFloat = 14,
      to end: CGFloat = 160
    ) throws -> [String: DrawnRow] {
      let list = try #require(list)
      let frames = try withAccessibilityTree {
        try identifiers.map { ($0, try listElementFrame($0)) }
      }
      var rows: [String: DrawnRow] = [:]
      for (identifier, element) in frames {
        let index = list.row(
          at: list.convert(CGPoint(x: element.midX, y: element.midY), from: host))
        rows[identifier] = try drawnRow(
          try #require(index >= 0 ? index : nil), in: picture, from: start, to: end)
      }
      return rows
    }

    /// The list's row `index` as `picture` draws it from `start` to `end`, found without the
    /// accessibility tree, so a window's first drawing can be read before anything else runs.
    func drawnRow(
      _ index: Int, in picture: Snapshot, from start: CGFloat = 14, to end: CGFloat = 160
    ) throws -> DrawnRow {
      let list = try #require(list)
      let frame = list.convert(list.rect(ofRow: index), to: host)
      let marks = picture.inkRuns(
        from: start, to: end, bands: [(frame.midY - 8)...(frame.midY + 8)])
      let solid = picture.inkRuns(
        from: start, to: end,
        bands: [(frame.midY - 8)...(frame.midY - 2), (frame.midY + 2)...(frame.midY + 8)])
      return DrawnRow(frame: frame, marks: marks, solid: solid)
    }
  }
#endif
