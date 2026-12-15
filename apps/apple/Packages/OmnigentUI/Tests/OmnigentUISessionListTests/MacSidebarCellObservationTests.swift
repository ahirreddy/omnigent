#if os(macOS)
  import AppKit
  import Observation
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents

  @Suite("Sidebar cell observation")
  @MainActor
  struct MacSidebarCellObservationTests {
    @Observable fileprivate final class Live {
      var badge: String? = "2"
      var title = "Active"
    }

    private final class Parent {
      var invalidations = 0

      func update(_ apply: () -> Void) {
        withObservationTracking(apply) {
          MainActor.assumeIsolated { self.invalidations += 1 }
        }
      }
    }

    private func inboxSource(_ badge: @escaping @MainActor () -> String?) throws
      -> SidebarNavigationSource
    {
      var actions = SidebarActions(sessions: SessionListActions())
      actions.live = SidebarLive(
        row: { _, _ in nil }, counts: { SidebarCounts() }, inboxBadge: badge)
      return try #require(
        SidebarNavigationSource(
          .inbox, state: SidebarViewState(list: SessionListViewState(sessions: [])), selection: nil,
          actions: actions))
    }

    @Test("Configuring the same Inbox cell twice leaves its parent idle and updates its live badge")
    func idleInbox() throws {
      let live = Live()
      let source = try inboxSource { live.badge }
      let cell = MacSidebarNavigationCell()
      let parent = Parent()
      func show() {
        cell.show(source, environment: .init(), fonts: .init(), select: {})
      }
      parent.update(show)
      show()
      #expect(parent.invalidations == 0)
      parent.update(show)
      live.badge = "3"
      #expect(parent.invalidations == 0)
      cell.viewWillDraw()
      #expect(cell.button.drawnText == "Inbox\t3")
    }

    private func row(_ id: String, title: String) -> SessionRow {
      row(SessionSummary(id: id, title: title))
    }

    private func row(
      _ session: SessionSummary, details: Set<SessionRowDetail> = [],
      actions: SessionListActions = SessionListActions()
    ) -> SessionRow {
      SessionRow(
        session: session, info: .init(), isUnread: false, attention: 0,
        details: details, now: Date(timeIntervalSince1970: 5),
        menu: SessionRowMenu(
          session: session, isUnread: false, isShared: false, pinLimitReached: false,
          projects: [], actions: actions, rename: {}, confirmDelete: {},
          confirmLeave: {}, confirmStop: {}))
    }

    @Test("Streaming previews and same-age timestamps keep the native face laid out")
    func streamingRowLayout() throws {
      let face = MacSidebarSessionFace(frame: CGRect(x: 0, y: 0, width: 308, height: 32))
      var session = SessionSummary(
        id: "active", title: "Working", updatedAt: -3595, attention: .working)
      func show() { face.show(row(session, details: [.updated]), in: .init()) }
      show()
      face.layoutSubtreeIfNeeded()
      session.preview = "Next output"
      show()
      #expect(!face.needsLayout)
      session.updatedAt = 4
      show()
      #expect(!face.needsLayout)
      #expect(face.toolTip?.contains("Updated now ago") == true)
      #expect(face.accessibilityLabel()?.contains("updated now ago") == true)
      session.attention = .idle
      show()
      let age = try #require(face.subviews.compactMap { $0 as? NSTextField }.first)
      #expect(!age.isHidden && age.stringValue == "now")
      face.layoutSubtreeIfNeeded()
      session.updatedAt = 3
      show()
      #expect(!face.needsLayout)
      session.updatedAt = -3595
      show()
      #expect(age.stringValue == "1h" && face.needsLayout)
      session.title = "Completed"
      show()
      #expect(face.labels.drawnText == "Completed")
    }

    private func sessionSource(_ id: String, read: @escaping @MainActor () -> SessionRow)
      -> SidebarSessionSource
    {
      SidebarSessionSource(
        selected: false, drag: .init(id: id, payload: nil, joinsNest: false),
        snapshot: SidebarRowContent(session: row(id, title: id).session),
        live: SidebarLive(
          row: { _, _ in SidebarRowContent(session: read().session) }, counts: { .init() }),
        row: { row(id, title: $0.session.title) }, drop: { _, _ in false })
    }

    @Test("Session row reads stay local and the first draw after reuse sees the latest title")
    func idleSession() {
      let live = Live()
      let cell = MacSidebarSessionCell()
      let parent = Parent()
      func show(_ id: String) {
        let source = sessionSource(id) { row(id, title: live.title) }
        cell.show(
          source, id: .session(id),
          environment: .init())
      }
      parent.update { show("first") }
      show("first")
      #expect(parent.invalidations == 0)
      cell.viewWillDraw()
      #expect(cell.face.accessibilityLabel()?.contains("Active") == true)
      parent.update { show("second") }
      live.title = "Retitled"
      cell.viewWillDraw()
      #expect(parent.invalidations == 0)
      #expect(cell.face.accessibilityLabel()?.contains("Retitled") == true)
    }

    @Test("A retained cell observes a replacement store and a replacement reader")
    func replaceRowStore() async {
      let cell = MacSidebarSessionCell()
      let old = Live()
      let current = Live()
      var source = sessionSource("session") { row("session", title: "Snapshot") }
      func bind(_ store: Live) -> SidebarLive {
        SidebarLive(
          rowSource: store,
          row: { _, _ in SidebarRowContent(session: row("session", title: store.title).session) },
          counts: { .init() })
      }
      func show() {
        cell.show(
          source, id: .session("session"),
          environment: .init())
        cell.viewWillDraw()
      }
      source.live = bind(old)
      show()
      current.title = "Current"
      source.live = bind(current)
      show()
      #expect(cell.face.labels.drawnText == "Current")
      old.title = "Stale"
      for _ in 0..<4 { await Task.yield() }
      #expect(cell.face.labels.drawnText == "Current")
      source.live?.row = { _, _ in nil }
      show()
      #expect(cell.face.labels.drawnText == "session")
    }

    @Test("Mounted sidebar cells update their live values without reconfiguring the table")
    func mountedLiveRows() async throws {
      let live = Live()
      var badgeReads = 0
      var rowReads = 0
      var configurations = 0
      let inbox = try inboxSource {
        badgeReads += 1
        return live.badge
      }
      let session = MacSidebarTable.Row(
        id: .session("first"), destination: .session("first"),
        session: {
          configurations += 1
          return sessionSource("first") {
            rowReads += 1
            return row("first", title: live.title)
          }
        })
      let screen = OffscreenWindow(
        MacSidebarTable(
          makeOutline: { _ in
            MacSidebarOutline([
              .init(id: .navigation(.inbox), destination: .inbox, navigation: inbox), session,
            ])
          }, selection: .constant(nil), rename: { _ in }, delete: {}, cancel: {}
        ).makeView(),
        width: 320, height: 180)
      defer { screen.close() }
      let table = try #require(screen.allViews.compactMap { $0 as? NSTableView }.first)
      let cell = try #require(
        table.view(atColumn: 0, row: 1, makeIfNecessary: false) as? MacSidebarSessionCell)
      let nav = try #require(
        table.view(atColumn: 0, row: 0, makeIfNecessary: false) as? MacSidebarNavigationCell)
      #expect(screen.window.contentView === screen.host)
      #expect(cell.isDescendant(of: screen.host) && nav.isDescendant(of: screen.host))
      await screen.settleTasks()
      #expect(nav.button.drawnText == "Inbox\t2" && cell.face.labels.drawnText == "Active")
      let initial = (configurations: configurations, rowReads: rowReads, badgeReads: badgeReads)
      #expect(initial.configurations > 0 && initial.rowReads > 0 && initial.badgeReads > 0)
      await screen.settleTasks()
      #expect((configurations, rowReads, badgeReads) == initial)

      live.title = "Renamed"
      live.badge = "3"
      await screen.settleTasks()
      #expect(nav.button.drawnText == "Inbox\t3" && cell.face.labels.drawnText == "Renamed")
      #expect(
        configurations == initial.configurations && rowReads == initial.rowReads + 1
          && badgeReads == initial.badgeReads + 1)
      #expect(table.view(atColumn: 0, row: 1, makeIfNecessary: false) === cell)
      #expect(table.view(atColumn: 0, row: 0, makeIfNecessary: false) === nav)
    }

    @Test("Only the current live reader delivers changes after reuse, and cancellation stops it")
    func liveAfterReuse() async {
      let old = Live()
      let current = Live()
      let observer = SidebarCellObservation()
      var values: [String?] = []
      observer.observe({ old.badge }, apply: { values.append($0) })
      observer.startIfNeeded()
      #expect(values == ["2"])
      old.badge = "old"
      observer.observe({ current.badge }, apply: { values.append($0) })
      current.badge = "new"
      observer.startIfNeeded()
      #expect(values == ["2", "new"])
      current.badge = nil
      for _ in 0..<120 where values.count < 3 { await Task.yield() }
      #expect(values == ["2", "new", nil])
      observer.cancel()
      old.badge = "unused"
      current.badge = "cancelled"
      await Task.yield()
      #expect(values.count == 3)
    }
  }

  extension MacSidebarCellObservationTests {
    @Test("A subscription keeps its latest value on rebind and skips unchanged live rows")
    func retainedLiveFeed() async {
      let live = Live()
      let feed = SidebarSessionFeed()
      var reads = 0
      var first: [String] = []
      var second: [String] = []
      let source = sessionSource("session") {
        reads += 1
        _ = live.badge
        return row("session", title: live.title)
      }
      feed.follow(source) { first.append($0.session.title) }
      feed.startIfNeeded()
      #expect(first == ["session", "Active"])
      feed.follow(source) { second.append($0.session.title) }
      feed.startIfNeeded()
      #expect(second == ["Active"] && reads == 1)

      live.badge = "another session changed"
      for _ in 0..<120 where reads < 2 { await Task.yield() }
      #expect(reads == 2 && second == ["Active"])
      live.title = "Renamed"
      for _ in 0..<120 where second.count < 2 { await Task.yield() }
      #expect(second == ["Active", "Renamed"])
      #expect(first == ["session", "Active"])

      var replacement = source
      replacement.account = "other"
      live.title = "New account"
      var switched: [String] = []
      feed.follow(replacement) { switched.append($0.session.title) }
      #expect(switched == ["session"])
      feed.startIfNeeded()
      #expect(switched == ["session", "New account"])
      feed.cancel()
    }

    private final class SessionBindings {
      var sessions = ["one", "two", "three"].map { SessionSummary(id: $0, title: $0) }
      var bindings: [String] = []
      var pinnedFrom: Int?
      var expandsFamilies = false
      var expandedFrom: Int?
    }

    private func list(_ fixture: SessionBindings, inbox: Int, selected: String?) -> MacSidebarTable
    {
      var state = SidebarViewState(list: SessionListViewState(sessions: fixture.sessions))
      state.inboxCount = inbox
      let selection = selected.map(SidebarDestination.session)
      var sidebarActions = SidebarActions(sessions: .init())
      if fixture.expandsFamilies {
        sidebarActions.setFamilyCollapsed = { _, _ in fixture.expandedFrom = inbox }
      }
      let expand = sidebarActions.setFamilyCollapsed
      let rows = fixture.sessions.map { session in
        MacSidebarTable.Row(
          id: .session(session.id), destination: .session(session.id),
          session: {
            fixture.bindings.append(session.id)
            let actions = SessionListActions(setPinned: { _, _ in fixture.pinnedFrom = inbox })
            return SidebarSessionSource(
              selected: session.id == selected,
              drag: .init(id: session.id, payload: nil, joinsNest: false),
              snapshot: .init(session: session), live: nil,
              row: {
                var face = row($0.session, actions: actions)
                if session.id == "one", let expand {
                  face.family = .head(isExpanded: false, toggle: { expand(session.id, false) })
                }
                return face
              }, drop: { _, _ in false })
          })
      }
      return MacSidebarTable(
        makeOutline: { _ in MacSidebarOutline(rows) }, selection: .constant(selection),
        rename: { _ in },
        delete: {}, cancel: {},
        sessionInputs: .init(
          state: state, selection: selection, actions: .init(sidebarActions),
          bulk: .init(), editingID: nil,
          harness: .hidden, search: ""))
    }

    @Test(
      "Inbox retains session bindings, selection refreshes its rows, and actions use the latest owner"
    )
    func retainedSessionBindings() async throws {
      let fixture = SessionBindings()
      let view = list(fixture, inbox: 0, selected: nil).makeView()
      let screen = OffscreenWindow(view, width: 320, height: 300)
      defer { screen.close() }
      await screen.settleTasks()
      let table = try #require(screen.allViews.compactMap { $0 as? MacSidebarListView }.first)
      let first = try #require(
        table.view(atColumn: 0, row: 0, makeIfNecessary: false) as? MacSidebarSessionCell)
      let pin = try #require(first.face.accessibilityCustomActions()?.first { $0.name == "Pin" })
      func update(inbox: Int, selected: String?) async -> Set<String> {
        fixture.bindings.removeAll()
        view.apply(list(fixture, inbox: inbox, selected: selected), in: .init())
        await screen.settleTasks()
        return Set(fixture.bindings)
      }
      #expect(await update(inbox: 0, selected: nil).isEmpty)
      #expect(await update(inbox: 1, selected: nil).isEmpty)
      #expect(await update(inbox: 1, selected: "two") == ["two"])
      #expect(await update(inbox: 2, selected: "three") == ["two", "three"])
      #expect(table.selectedRow == 2)
      fixture.bindings.removeAll()
      #expect(pin.handler?() == true && fixture.pinnedFrom == 2)
      #expect(fixture.bindings == ["one"])
      fixture.sessions[0].title = "Retitled"
      #expect(await update(inbox: 3, selected: "three").contains("one"))
      #expect(first.face.labels.drawnText == "Retitled")

      fixture.expandsFamilies = true
      #expect(await update(inbox: 4, selected: "three").contains("one"))
      let disclosure = try #require(first.face.family.disclosure)
      #expect(disclosure.accessibilityLabel() == "Expand session family")
      #expect(await update(inbox: 5, selected: "three").isEmpty)
      disclosure.performClick(nil)
      #expect(fixture.expandedFrom == 5 && fixture.bindings == ["one"])
      fixture.expandsFamilies = false
      #expect(await update(inbox: 6, selected: "three").contains("one"))
      #expect(first.face.family.disclosure == nil)
    }
  }
#endif
