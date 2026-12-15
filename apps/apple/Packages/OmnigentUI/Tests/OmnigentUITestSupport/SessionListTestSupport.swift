import OmnigentPlatform

@testable import OmnigentUIComponents

#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import Observation
  import Testing
#else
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
