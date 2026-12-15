#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  /// One row outside the list, where hover and its buttons can be driven directly.
  @MainActor
  struct SessionRowTestHost {
    let spy: SidebarSpy
    let session: SessionSummary
    var info = SessionRowInfo()
    var isUnread = false
    var attention = 0
    var details: Set<SessionRowDetail> = [.updated]
    var pinLimitReached = false
    var isSelecting = false
    var isChecked = false
    var rename: InlineRename?
    var standaloneSelection = false

    func makeView(in context: NativeViewContext = .init()) -> NSView {
      SessionRow(
        session: session, info: info, isUnread: isUnread, attention: attention, details: details,
        now: Date(timeIntervalSince1970: 3_600),
        menu: SessionRowMenu(
          session: session, isUnread: isUnread, isShared: info.isShared,
          pinLimitReached: pinLimitReached, projects: [], actions: spy.sessionActions,
          rename: { spy.calls.append("rename prompt") },
          confirmDelete: { spy.calls.append("delete prompt") },
          confirmLeave: { spy.calls.append("leave prompt") },
          confirmStop: { spy.calls.append("stop prompt") }),
        isSelecting: isSelecting, isChecked: isChecked, inlineRename: rename,
        standaloneSelection: standaloneSelection
      )
      .makeView(in: context)
    }
  }

  extension OffscreenWindow {
    func hoverSessionControls() throws -> MacSidebarSessionControls {
      let cell = try #require(allViews.compactMap { $0 as? MacSidebarSessionCell }.first)
      cell.mouseEntered(with: NSEvent())
      cell.layoutSubtreeIfNeeded()
      let controls = try #require(cell.face.controls)
      #expect(!controls.isHiddenOrHasHiddenAncestor)
      return controls
    }
  }

  extension SidebarLiveTests {
    @Test("Hover controls keep their views and act on the session currently shown")
    func nativeHoverActions() {
      _ = NSApplication.shared
      let spy = SidebarSpy(SidebarFixture.state)
      let controls = MacSidebarSessionControls(frame: .zero)
      func show(_ session: SessionSummary, quickActions: Bool = true, limit: Bool = false) {
        let menu = SessionRowMenu(
          session: session, isUnread: false, isShared: false, pinLimitReached: limit,
          projects: [], actions: spy.sessionActions, rename: {}, confirmDelete: {},
          confirmLeave: {}, confirmStop: {})
        controls.show(menu, quickActions: quickActions, in: NativeViewContext())
      }
      let first = SessionSummary(id: "first", title: "First")
      show(first, limit: true)
      #expect(!controls.pin.isEnabled && !controls.pin.isHidden)
      let pin = controls.pin
      let archive = controls.archive
      show(first, quickActions: false)
      #expect(pin.isHidden && archive.isHidden)
      let second = SessionSummary(id: "second", title: "Second", isPinned: true)
      show(second, limit: true)
      #expect(controls.pin === pin && controls.archive === archive)
      #expect(pin.isEnabled && !archive.isHidden)
      pin.performClick(nil)
      archive.performClick(nil)
      #expect(spy.calls == ["pin second false", "archive second true"])
    }

    func checkActivities(
      _ cell: MacSidebarSessionCell, source: SidebarLiveSource, sessionID: String,
      settle: () async -> Void
    ) async throws {
      source.rows[sessionID]?.session.attention = .working
      await settle()
      let mark = try #require(cell.face.activity)
      #expect(cell.subviews.first === cell.face && mark.marker == .working)
      #expect(cell.face.accessibilityLabel()?.contains("Running") == true)
      source.rows[sessionID]?.info.backgroundOnly = true
      await settle()
      #expect(mark.marker == .background)
      source.rows[sessionID]?.isUnread = true
      await settle()
      #expect(mark.marker == .unread)
      source.rows[sessionID]?.session.attention = .needsYou
      source.rows[sessionID]?.requests = 1
      await settle()
      #expect(cell.subviews.first === cell.face && cell.face.activity === mark)
      let one = mark.idealSize
      source.rows[sessionID]?.requests = 3
      await settle()
      #expect(mark.marker == .needsYou(requests: 3) && mark.idealSize.width > one.width)
      #expect(cell.face.accessibilityLabel()?.contains("Needs you, 3 requests") == true)
      #expect(cell.face.labels.drawnText.contains("Finish the index"))
      source.rows[sessionID]?.session.attention = .failed
      await settle()
      #expect(cell.face.activity === mark && mark.marker == .failed)
      source.rows[sessionID]?.isUnread = false
    }

    @Test("A shared row keeps its native face, permissions and selection through live updates")
    func nativeSharedSession() async throws {
      let session = SessionSummary(
        id: "shared", title: "Shared run", canRename: false, canArchive: false)
      var state = SidebarViewState(list: .init(sessions: [session]))
      state.rowInfo[session.id] = SessionRowInfo(isShared: true)
      let spy = SidebarSpy(state)
      let source = SidebarLiveSource()
      source.rows[session.id] = state.rowContent(session)
      var actions = spy.actions
      actions.live = source.live
      let screen = OffscreenWindow(
        SidebarHarness(spy: spy, actions: actions),
        width: 320, height: 600)
      defer { screen.close() }
      await screen.settleTasks()
      let table = try #require(screen.list)
      let cell = try #require(screen.allViews.compactMap { $0 as? MacSidebarSessionCell }.first)
      let index = table.row(for: cell)
      table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
      #expect(await screen.waitUntil { spy.selection == .session(session.id) })
      let badge = try #require(cell.face.sharingMark)
      #expect(cell.subviews.first === cell.face && badge.image != nil && !badge.isHidden)
      let menu = try #require(cell.menu(for: NSEvent()))
      menu.update()
      #expect(menu.item(named: "Leave session…") != nil)
      #expect(menu.item(named: "Share") == nil && menu.item(named: "Archive") == nil)
      source.rows[session.id]?.session.title = "Progress"
      source.rows[session.id]?.session.attention = .working
      #expect(await screen.waitUntil { cell.face.labels.drawnText.contains("Progress") })
      #expect(cell.face.activity?.marker == .working && cell.face.sharingMark === badge)
      #expect(cell.face.accessibilityLabel()?.contains("Shared") == true)
      #expect(
        table.selectedRow == index
          && table.view(atColumn: 0, row: index, makeIfNecessary: false) === cell)
      cell.mouseEntered(with: NSEvent())
      let controls = try #require(cell.face.controls)
      #expect(badge.isHidden && !controls.pin.isHidden && controls.archive.isHidden)
      controls.pin.performClick(nil)
      #expect(spy.calls.contains("pin shared true"))
      cell.mouseExited(with: NSEvent())
      #expect(!badge.isHidden && cell.subviews.first === cell.face)
    }

    @Test("A native creator tooltip follows the current row and cancels when hover ends")
    func nativeCreatorTooltip() async throws {
      let session = SessionSummary(id: "shared", title: "Shared")
      var info = SessionRowInfo(isShared: true)
      info.creatorSessionID = "first"
      var state = SidebarViewState(list: .init(sessions: [session]))
      state.rowInfo[session.id] = info
      let spy = SidebarSpy(state)
      let source = SidebarLiveSource()
      source.rows[session.id] = state.rowContent(session)
      var reads: [String] = []
      var actions = spy.actions
      actions.live = source.live
      actions.creatorLookup = SessionCreatorLookup(owner: spy) { id in
        reads.append(id)
        return "Creator " + id
      }
      let screen = OffscreenWindow(
        SidebarHarness(spy: spy, actions: actions),
        width: 320, height: 600)
      defer { screen.close() }
      await screen.settleTasks()
      let cell = try #require(screen.allViews.compactMap { $0 as? MacSidebarSessionCell }.first)
      #expect(reads.isEmpty && cell.face.toolTip?.contains("Another session") == true)
      cell.mouseEntered(with: NSEvent())
      #expect(cell.face.toolTip?.contains("Created by: …") == true)
      cell.mouseExited(with: NSEvent())
      source.rows[session.id]?.info.creatorSessionID = "second"
      await screen.settleTasks()
      cell.mouseEntered(with: NSEvent())
      #expect(
        await screen.waitUntil { cell.face.toolTip?.contains("Created by: Creator second") == true }
      )
      #expect(reads == ["second"])
      cell.mouseExited(with: NSEvent())
      #expect(cell.face.toolTip?.contains("Another session") == true)
    }

    @Test("A mounted session’s native hover control pins its row on click")
    func nativeHoverClick() throws {
      let state = SidebarViewState(
        list: SessionListViewState(sessions: [SessionSummary(id: "beta", title: "Beta")]))
      let spy = SidebarSpy(state)
      let screen = OffscreenWindow(
        SidebarHarness(spy: spy, actions: spy.actions),
        width: 340, height: 800)
      defer { screen.close() }
      let cell = try #require(screen.allViews.compactMap { $0 as? MacSidebarSessionCell }.first)
      let table = try #require(screen.list)
      let point = try screen.center(ofRow: table.row(for: cell))
      let area = try #require(
        cell.trackingAreas.first { $0.options.contains(.mouseEnteredAndExited) })
      #expect(area.owner === cell)
      let event = unsafe NSEvent.enterExitEvent(
        with: .mouseEntered, location: screen.host.convert(point, to: nil), modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: screen.window.windowNumber,
        context: nil, eventNumber: 1, trackingNumber: 0, userData: nil)
      cell.mouseEntered(with: try #require(event))
      screen.settle()
      let hovered = try #require(cell.face.controls)
      try screen.click(hovered.pin)
      #expect(spy.calls == ["pin beta true"])
      #expect(cell.subviews.first === cell.face)
    }
  }
#endif
