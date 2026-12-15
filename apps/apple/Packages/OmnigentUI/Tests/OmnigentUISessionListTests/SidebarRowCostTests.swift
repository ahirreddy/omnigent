#if os(macOS)
  import AppKit
  import Observation
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  /// What drawing a long sidebar costs: its first frame builds the rows it shows, once each,
  /// and no row's menu.
  @Suite("Sidebar: the cost of its rows", .serialized)
  @MainActor
  struct SidebarRowCostTests {
    private func sessions(_ count: Int) -> [SessionSummary] {
      (0..<count).map { index in
        SessionSummary(
          id: "s\(index)", title: "Session \(index)", updatedAt: Int64(10_000 - index))
      }
    }

    private func checkFirstFrame(_ spy: SidebarSpy) async throws {
      var reads: [String] = []
      var menus = 0
      var actions = spy.actions
      actions.live = SidebarLive(
        row: { id, _ in
          reads.append(id)
          return nil
        }, counts: { .init() })
      actions.sessions.gridTargetsForMenu = {
        menus += 1
        return []
      }
      let screen = OffscreenWindow(
        SidebarHarness(spy: spy, actions: actions), width: 320, height: 800)
      defer { screen.close() }
      await screen.settleTasks()
      let rows = screen.allViews.compactMap { $0 as? MacSidebarSessionCell }
      let first = try #require(rows.first)
      #expect(rows.count < 60)
      #expect(rows.allSatisfy { $0.subviews.first === $0.face && $0.face.controls == nil })
      #expect(!reads.isEmpty && reads.count < 60)
      #expect(reads.count == Set(reads).count)
      #expect(menus == 0)
      #expect(first.menu(for: NSEvent()) != nil)
      #expect(menus == 1)
    }

    @Test("A long list's first frame builds the rows on screen, and no row's menu")
    func firstFrameBuildsTheRowsOnScreen() async throws {
      let spy = SidebarSpy(SidebarViewState(list: SessionListViewState(sessions: sessions(200))))
      try await checkFirstFrame(spy)
    }

    @Test("A nested row and a folder's rows still count as one row each")
    func familyAndFolderRowsStayLazy() async throws {
      var state = SidebarProjectsFixture.state
      state.list.sessions += sessions(150)
      let spy = SidebarSpy(state)
      UserDefaults.standard.set(
        SidebarProjectsFixture.expanded.joined(separator: "\n"),
        forKey: SidebarNavigationOrder.expandedProjectsKey)
      try await checkFirstFrame(spy)
    }
  }

  extension SidebarRowCostTests {
    @Observable final class LiveSession {
      var row: SidebarRowContent
      init(_ session: SessionSummary) { row = SidebarRowContent(session: session) }
    }

    private struct Position: Equatable {
      let id: String
      let offset: CGFloat
    }

    private func position(in table: NSTableView) throws -> Position {
      let index = table.rows(in: table.visibleRect).location
      let cell = try sessionCell(at: index, in: table)
      return Position(
        id: cell.face.accessibilityIdentifier(),
        offset: table.visibleRect.minY - table.rect(ofRow: index).minY)
    }

    private func sessionCell(at index: Int, in table: NSTableView) throws -> MacSidebarSessionCell {
      try #require(
        table.view(atColumn: 0, row: index, makeIfNecessary: true) as? MacSidebarSessionCell)
    }

    private func scroll(to row: Int, offset: CGFloat, in table: NSTableView) throws {
      let scroll = try #require(table.enclosingScrollView)
      let point = CGPoint(x: 0, y: table.rect(ofRow: row).minY + offset)
      scroll.contentView.scroll(to: point)
      scroll.reflectScrolledClipView(scroll.contentView)
    }

    private func updateVisibleSession(
      _ screen: OffscreenWindow<NSView>, table: NSTableView, feeds: [String: LiveSession]
    ) async throws -> String {
      let index = table.rows(in: table.visibleRect).location + 3
      let cell = try sessionCell(at: index, in: table)
      #expect(
        cell.bindBeforeInteraction != nil, "folding a different family retained this live binding")
      let id = String(cell.face.accessibilityIdentifier().dropFirst("session-row-".count))
      let feed = try #require(feeds[id])
      for update in 1...24 {
        let title = "Update \(update)"
        feed.row.session.title = title
        #expect(await screen.waitUntil { cell.face.labels.drawnText == title })
      }
      #expect(try sessionCell(at: index, in: table) === cell)
      return id
    }

    @Test("Inbox updates leave session readers idle and selection rereads only the two draft marks")
    func nativeRowSubscriptions() async throws {
      var state = SidebarFixture.state
      state.rowInfo = ["beta": .init(hasDraft: true), "gamma": .init(hasDraft: true)]
      let spy = SidebarSpy(state)
      var reads: [String: Bool] = [:]
      var actions = spy.actions
      actions.live = SidebarLive(
        row: { id, showsDraft in
          reads[id] = showsDraft
          return nil
        }, counts: { .init() })
      let screen = OffscreenWindow(
        SidebarHarness(spy: spy, actions: actions),
        width: 320, height: 640)
      defer { screen.close() }
      let table = try #require(screen.list as? MacSidebarListView)
      await screen.settleTasks()
      let beta = try sessionCell(at: SidebarFixture.betaRow, in: table)
      let gamma = try sessionCell(at: SidebarFixture.gammaRow, in: table)
      func showsAge(_ cell: MacSidebarSessionCell) -> Bool {
        cell.face.subviews.contains { $0 is NSTextField && !$0.isHidden }
      }
      spy.selection = .session("beta")
      #expect(await screen.waitUntil { showsAge(beta) && !showsAge(gamma) })
      #expect(reads["beta"] == false)
      reads.removeAll()
      spy.state.inboxCount += 1
      await screen.settleTasks()
      #expect(reads.isEmpty)
      spy.selection = .session("gamma")
      #expect(await screen.waitUntil { table.selectedRow == SidebarFixture.gammaRow })
      await screen.settleTasks()
      #expect(reads == ["beta": true, "gamma": false])
      #expect(!showsAge(beta) && showsAge(gamma))
    }

    @Test("A closed project tracks changed hidden members and Show more pages their native rows")
    func nativeHiddenSessions() async throws {
      let head = FamilyFixture.coordinator
      let children = (0..<32).map {
        FamilyFixture.member("c\($0)", "Child \($0)", updatedAt: Int64(50_000 - $0))
      }
      let family = [head] + children
      var state = FamilyFixture.state(family + sessions(40))
      state.projects = [SessionProject(id: "p", name: "Project", sessionIds: family.map(\.id))]
      let spy = SidebarSpy(state)
      let feeds = Dictionary(uniqueKeysWithValues: family.map { ($0.id, LiveSession($0)) })
      var reads: [String: Int] = [:]
      var actions = spy.actions
      actions.live = SidebarLive(
        row: { id, _ in
          reads[id, default: 0] += 1
          return feeds[id]?.row
        }, counts: { .init() })
      let screen = OffscreenWindow(
        SidebarHarness(spy: spy, actions: actions),
        width: 340, height: 850)
      defer { screen.close() }
      let header = try #require(screen.allViews.compactMap { $0 as? MacSidebarProjectCell }.first)
      let overflow = SidebarSections.sessions(of: state.projects[0], in: state).dropFirst(
        ProjectFolderPaging.pageSize)
      let id = try #require(overflow.last?.id)
      let feed = try #require(feeds[id])
      await screen.settleTasks()
      reads.removeAll()
      feed.row.session.attention = .needsYou
      feed.row.requests = 5
      #expect(await screen.waitUntil { header.activity?.marker == .needsYou(requests: 5) })
      #expect(reads == [id: 1])
      spy.state.inboxCount += 1
      await screen.settleTasks()
      #expect(reads == [id: 1])
      let secondID = try #require(overflow.first?.id)
      let second = try #require(feeds[secondID])
      second.row.session.attention = .needsYou
      second.row.requests = 2
      #expect(await screen.waitUntil { header.activity?.marker == .needsYou(requests: 7) })
      second.row.session.attention = .working
      #expect(await screen.waitUntil { header.activity?.marker == .needsYou(requests: 5) })

      try await pageHiddenSessions(in: screen, header: header)
    }

    private func pageHiddenSessions(
      in screen: OffscreenWindow<NSView>, header: MacSidebarProjectCell
    ) async throws {
      let toggle = try #require(
        screen.allViews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityIdentifier() == "sidebar-project-toggle-p"
        })
      toggle.performClick(nil)
      #expect(await screen.waitUntil { screen.allViews.contains { $0 is MacSidebarMoreCell } })
      let more = try #require(screen.allViews.compactMap { $0 as? MacSidebarMoreCell }.first)
      #expect(
        await screen.waitUntil { more.button.accessibilityLabel()?.contains("5 requests") == true })
      let table = try #require(screen.list)
      let count = table.numberOfRows
      more.button.performClick(nil)
      #expect(await screen.waitUntil { table.numberOfRows == count + ProjectFolderPaging.pageSize })
      toggle.performClick(nil)
      #expect(await screen.waitUntil { header.activity?.marker == .needsYou(requests: 5) })
    }

    @Test("Live titles and large family folds preserve the session at the top of the viewport")
    func largeNativeFamily() async throws {
      let head = FamilyFixture.coordinator
      let members = (0..<240).map {
        FamilyFixture.member("child\($0)", "Child \($0)", updatedAt: Int64(50_000 - $0))
      }
      let all = [head] + members + sessions(360)
      let spy = SidebarSpy(FamilyFixture.state(all))
      let feeds = Dictionary(uniqueKeysWithValues: all.map { ($0.id, LiveSession($0)) })
      var reads: [String: Int] = [:]
      var actions = spy.actions
      actions.live = SidebarLive(
        row: { id, _ in
          reads[id, default: 0] += 1
          return feeds[id]?.row
        }, counts: { .init() })
      let screen = OffscreenWindow(
        SidebarHarness(spy: spy, actions: actions),
        width: 320, height: 640)
      defer { screen.close() }
      let table = try #require(screen.list as? MacSidebarListView)
      await screen.settleTasks()
      let count = table.numberOfRows
      let coordinator = try #require(table.delegate as? MacSidebarTable.Coordinator)
      let nearEnd = coordinator.rows.suffix(28)
      let destinations = Set(nearEnd.compactMap(\.destination))
      try scroll(to: nearEnd.startIndex, offset: 9, in: table)
      await screen.settleTasks()
      let anchor = try position(in: table)
      #expect(anchor.offset == 9)
      let key = SidebarFamilyScope.section("Sessions").key(family: head.id)
      reads.removeAll()
      spy.state.collapsedFamilies.insert(key)
      #expect(await screen.waitUntil { table.numberOfRows == count - members.count })
      #expect(try position(in: table) == anchor)
      await screen.settleTasks()
      #expect(reads.isEmpty)
      let id = try await updateVisibleSession(screen, table: table, feeds: feeds)
      #expect(reads == [id: 24])
      #expect(try position(in: table) == anchor)
      reads.removeAll()
      spy.state.collapsedFamilies.remove(key)
      #expect(await screen.waitUntil { table.numberOfRows == count })
      #expect(try position(in: table) == anchor)
      await screen.settleTasks()
      // AppKit can measure the last rows when reopening a section near the document's end.
      #expect(reads.keys.allSatisfy { destinations.contains(.session($0)) })

      try scroll(to: 80, offset: 9, in: table)
      await screen.settleTasks()
      spy.state.collapsedFamilies.insert(key)
      #expect(await screen.waitUntil { table.numberOfRows == count - members.count })
      #expect(try position(in: table) == Position(id: "session-row-coord", offset: 0))
    }
  }

  extension SidebarRowCostTests {
    @Test("The native outline keeps offscreen selection and order without constructing row actions")
    func outlineBuildsOnlyRequestedRows() {
      var requested: [String] = []
      let sessions = sessions(3)
      var state = SidebarViewState(list: SessionListViewState(sessions: sessions))
      state.nestedDrafts[sessions[1].id] = sessions[0].id
      var outline = MacSidebarOutline([
        .init(id: .heading("Sessions"))
      ])
      outline.append(
        sessions, id: { .session($0.id) }, destination: state.destination(of:),
        row: { session in
          requested.append(session.id)
          return .init(
            id: .session(session.id), destination: state.destination(of: session),
            title: session.title)
        })
      #expect(
        outline.ids == [.heading("Sessions"), .session("s0"), .session("s1"), .session("s2")])
      #expect(
        outline.destinations == [
          nil, .session("s0"), .nestedSession(sourceID: "s0"), .session("s2"),
        ])
      #expect(requested.isEmpty)
      #expect(outline.rows[2].title == "Session 1")
      #expect(requested == ["s1"])
    }

    @Test("A right-to-left accessibility layout uses the native session and preserves selection")
    func accessibleSessionLayout() async throws {
      let spy = SidebarSpy(SidebarFixture.state)
      let session = SidebarFixture.beta
      var context = NativeViewContext()
      context.isRightToLeft = true
      context.colorSchemeContrast = .increased
      let screen = OffscreenWindow(
        SidebarHarness(spy: spy, in: context), width: 350, height: 700)
      defer { screen.close() }
      await screen.settleTasks()
      let table = try #require(screen.list)
      let coordinator = try #require(table.delegate as? MacSidebarTable.Coordinator)
      let index = try #require(coordinator.outline.ids.firstIndex(of: .session(session.id)))
      table.scrollRowToVisible(index)
      await screen.settleTasks()
      let cell = try #require(
        table.view(atColumn: 0, row: index, makeIfNecessary: false) as? MacSidebarSessionCell)
      #expect(cell.subviews.first === cell.face)
      #expect(cell.face.labels.userInterfaceLayoutDirection == .rightToLeft)
      #expect(cell.face.labels.drawnText.contains(session.title))
      #expect(cell.face.accessibilityLabel()?.contains(session.title) == true)
      #expect(cell.face.labels.frame.maxX < cell.face.bounds.maxX - SidebarBoxMetrics.contentInset)
      #expect(try screen.shows(session.title))
      #expect(cell.face.accessibilityPerformPress())
      #expect(await screen.waitUntil { spy.selection == .session(session.id) })
    }

    @Test("A retained family section uses the current collapse action and follows a changed group")
    func retainedFamilyActions() throws {
      let cache = SidebarSectionLayouts()
      let head = FamilyFixture.coordinator
      let section = SidebarSections.Section(
        title: "Sessions", sessions: [head, FamilyFixture.review])
      var state = FamilyFixture.state(section.sessions)
      var events: [String] = []
      cache.update(state) { _, _ in events.append("first") }
      let first = cache.layout(section, state: state)
      guard case .head(_, let toggle) = first.family(of: head) else {
        Issue.record("Missing family disclosure")
        return
      }
      cache.update(state) { _, _ in events.append("second") }
      toggle()
      #expect(events == ["second"])
      state.collapsedFamilies.insert(SidebarFamilyScope.section("Sessions").key(family: head.id))
      cache.update(state, setCollapsed: nil)
      let closed = cache.layout(section, state: state)
      #expect(closed.visible.map(\.id) == [head.id])
      if case .head = closed.family(of: head) { Issue.record("Unexpected editable disclosure") }
      let replaced = SidebarSections.Section(title: "Sessions", sessions: [FamilyFixture.solo])
      #expect(cache.layout(replaced, state: state).visible.map(\.id) == [FamilyFixture.solo.id])
    }
  }
#endif
