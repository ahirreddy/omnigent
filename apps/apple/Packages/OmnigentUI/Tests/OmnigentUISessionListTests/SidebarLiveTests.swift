import Testing

@testable import OmnigentUIComponents
@testable import OmnigentUITestSupport

@Suite("Sidebar arrangement")
struct SidebarArrangementTests {
  @Test("An arrangement is the sections and their rows' order, not what the rows say")
  func arrangement() {
    let sessions = [
      SessionSummary(id: "a", title: "A", updatedAt: 2),
      SessionSummary(id: "b", title: "B", updatedAt: 1),
    ]
    let state = SidebarViewState(list: SessionListViewState(sessions: sessions))
    var talks = state
    talks.list.sessions[0].preview = "A new message"
    talks.list.unreadIds = ["b"]
    #expect(SidebarArrangement(talks) == SidebarArrangement(state))
    var pinned = state
    pinned.list.sessions[1].isPinned = true
    #expect(SidebarArrangement(pinned) != SidebarArrangement(state), "a row changed section")
    var grouped = state
    grouped.display.groupBy = .status
    var regrouped = grouped
    regrouped.list.unreadIds = ["b"]
    #expect(SidebarArrangement(regrouped) != SidebarArrangement(grouped), "a new section")
  }
}

#if os(macOS)
  import AppKit
  import Observation
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentPlatform

  /// Rows and counts a host keeps beside the sidebar's state, as the app's session list does.
  @MainActor
  @Observable
  final class SidebarLiveSource {
    var rows: [String: SidebarRowContent] = [:]
    var counts = SidebarCounts()
    var usesIndividualCounts = false
    /// Whether each session's row was last read with its draft.
    @ObservationIgnored var draftReads: [String: Bool] = [:]
    /// How many times the counts were read.
    @ObservationIgnored var countReads = 0

    var live: SidebarLive {
      SidebarLive(
        row: { [self] sessionID, showsDraft in
          draftReads[sessionID] = showsDraft
          return rows[sessionID]
        },
        counts: { [self] in
          countReads += 1
          return counts
        },
        inboxBadge: usesIndividualCounts ? { @MainActor in self.counts.inboxBadge } : nil,
        filterCount: usesIndividualCounts ? { @MainActor in self.counts.filters[$0] } : nil)
    }
  }

  /// The sidebar drawing sessions as they are now: a row, a count or a collapsed header's marker
  /// shows a change the sidebar's own state does not have.
  @Suite("Sidebar live rows", .serialized)
  @MainActor
  struct SidebarLiveTests {
    private static let now: Int64 = 100_000

    /// Beta was updated three minutes ago and Gamma five.
    private static var state: SidebarViewState {
      var state = SidebarViewState(
        list: SessionListViewState(sessions: [
          SessionSummary(id: "beta", title: "Beta", updatedAt: now - 180),
          SessionSummary(id: "gamma", title: "Gamma", updatedAt: now - 300),
        ]))
      state.list.now = Date(timeIntervalSince1970: TimeInterval(now))
      return state
    }

    private func sidebar(_ spy: SidebarSpy, _ source: SidebarLiveSource?) -> OffscreenWindow<NSView>
    {
      var actions = spy.actions
      actions.live = source?.live
      return OffscreenWindow(
        SidebarHarness(spy: spy, actions: actions), width: 340, height: 800)
    }

    private func needsYouMarkers(_ screen: OffscreenWindow<NSView>) -> [MacSidebarSessionActivity] {
      screen.allViews.compactMap { $0 as? MacSidebarSessionActivity }.filter {
        if case .needsYou = $0.marker { return !$0.isHidden }
        return false
      }
    }

    @Test("Sidebar goals follow the reporting session and disappear on an explicit clear")
    func goalBySession() async throws {
      var state = Self.state
      state.display.details.insert(.repo)
      let spy = SidebarSpy(state)
      let source = SidebarLiveSource()
      let beta = try #require(Self.state.list.sessions.first)
      source.rows[beta.id] = SidebarRowContent(session: beta)
      source.rows[beta.id]?.info.repo = "Example"
      let screen = sidebar(spy, source)
      defer { screen.close() }
      await screen.settleTasks()
      let cell = try #require(
        screen.allViews.compactMap { $0 as? MacSidebarSessionCell }.first {
          $0.face.accessibilityIdentifier() == "session-row-\(beta.id)"
        })
      let originalHeight = cell.bounds.height
      let objective = "Rebuild the index"
      let active = ComposerGoal(objective: objective, status: "active")
      source.rows[beta.id]?.info.goal = active
      await screen.settleTasks()
      #expect(try screen.shownText().contains("Active · Rebuild the index"))
      #expect(cell.face.frame == cell.bounds)
      #expect(cell.bounds.height > originalHeight)
      #expect(cell.face.labels.frame.height <= cell.bounds.height)
      let info = try #require(source.rows[beta.id]?.info)
      #expect(SessionRowTooltip.text(beta, info: info, now: .now).contains(active.detail))

      source.rows[beta.id]?.info.goal?.status = "complete"
      await screen.settleTasks()
      #expect(try screen.shownText().contains("Complete · Rebuild the index"))
      source.rows[beta.id]?.info.goal = nil
      await screen.settleTasks()
      #expect(cell.bounds.height == originalHeight)
      #expect(cell.face.frame == cell.bounds)
      #expect(try !screen.shownText().contains { $0.contains(objective) })
      #expect(try screen.shownText().contains("Gamma"))
    }

    @Test("A row draws its session as it is now, and the state's where the host has none")
    func rowDrawsTheLiveSession() async throws {
      let spy = SidebarSpy(Self.state)
      let source = SidebarLiveSource()
      source.rows["beta"] = SidebarRowContent(
        session: SessionSummary(id: "beta", title: "Renamed", updatedAt: Self.now - 7_200))
      let screen = sidebar(spy, source)
      defer { screen.close() }
      var shown = try screen.shownText()
      #expect(shown.contains("Renamed") && !shown.contains("Beta"))
      #expect(shown.contains("2h") && !shown.contains("3m"))
      #expect(shown.contains("Gamma") && shown.contains("5m"), "the state's row")
      let labels = needsYouMarkers(screen).count

      source.rows["beta"]?.session.title = "Renamed again"
      source.rows["beta"]?.session.attention = .needsYou
      await screen.settleTasks()
      shown = try screen.shownText()
      #expect(shown.contains("Renamed again") && !shown.contains("Renamed"))
      #expect(needsYouMarkers(screen).count == labels + 1, "the row's, beside the filter's title")
      #expect(spy.state == Self.state, "the list's state did not change")
    }

    @Test(
      "The open session's row keeps its time; another row's draft takes the time's place",
      arguments: [true, false])
    func openRowHidesItsDraft(isLive: Bool) throws {
      var state = Self.state
      let drafted = SessionRowInfo(hasDraft: true)
      state.rowInfo = ["beta": drafted, "gamma": drafted]
      let spy = SidebarSpy(state)
      spy.selection = .session("beta")
      let source = SidebarLiveSource()
      for session in state.list.sessions {
        source.rows[session.id] = SidebarRowContent(session: session, info: drafted)
      }
      let screen = sidebar(spy, isLive ? source : nil)
      defer { screen.close() }
      var shown = try screen.shownText()
      #expect(shown.contains("3m") && !shown.contains("5m"))
      if isLive { #expect(source.draftReads == ["beta": false, "gamma": true]) }

      spy.selection = .session("gamma")
      screen.settle()
      shown = try screen.shownText()
      #expect(!shown.contains("3m") && shown.contains("5m"))
      if isLive { #expect(source.draftReads == ["beta": true, "gamma": false]) }
    }

    @Test("The quick filters count what the host counts now", arguments: [false, true])
    func countsAreLive(individual: Bool) async throws {
      var state = Self.state
      state.list.filterCounts = [.running: 21]
      let spy = SidebarSpy(state)
      let stated = sidebar(spy, nil)
      defer { stated.close() }
      #expect(try stated.shownText().contains("21"), "the state's count")

      let source = SidebarLiveSource()
      source.usesIndividualCounts = individual
      source.counts = SidebarCounts(inbox: 34, filters: [.running: 55, .needsResponse: 89])
      let screen = sidebar(spy, source)
      defer { screen.close() }
      var shown = try screen.shownText()
      #expect(shown.contains("55") && shown.contains("89") && !shown.contains("21"))
      #expect(shown.contains("34"), "the Inbox badge: \(shown)")
      let reads = source.countReads
      source.counts.filters[.running] = 144
      await screen.settleTasks()
      shown = try screen.shownText()
      #expect(shown.contains("144") && !shown.contains("55"))
      #expect(source.countReads == (individual ? 0 : reads + 3))
    }

    @Test("A collapsed section's header marks a hidden session that needs the user now")
    func collapsedSectionMarker() async throws {
      let spy = SidebarSpy(SidebarFixture.state)
      let source = SidebarLiveSource()
      let screen = sidebar(spy, source)
      defer { screen.close() }
      try screen.clickListElement("sidebar-disclosure-Sessions")
      #expect(try await screen.waitUntil { try !screen.shows("Gamma") })
      let labels = needsYouMarkers(screen).count

      var gamma = SidebarFixture.gamma
      gamma.attention = .needsYou
      source.rows["gamma"] = SidebarRowContent(session: gamma, requests: 3)
      await screen.settleTasks()
      #expect(
        needsYouMarkers(screen).count == labels + 1, "the header's, beside the filter's title")
      #expect(needsYouMarkers(screen).contains { $0.marker == .needsYou(requests: 3) })
    }

    @Test(
      "A collapsed folder's header marks a session inside it that needs the user now")
    func collapsedFolderMarker() async throws {
      var state = SidebarFixture.state
      state.projects = [SessionProject(id: "p", name: "Work", sessionIds: ["beta"])]
      let spy = SidebarSpy(state)
      let source = SidebarLiveSource()
      var actions = spy.actions
      actions.live = source.live
      let screen = OffscreenWindow(
        SidebarHarness(spy: spy, actions: actions),
        width: 340, height: 800)
      defer { screen.close() }
      let projectCell = screen.allViews.compactMap { $0 as? MacSidebarProjectCell }.first
      do {
        let cell = try #require(projectCell)
        #expect(cell.accessibilityLabel() == "Work")
        #expect(
          !screen.allViews.compactMap { $0 as? MacSidebarSessionCell }.contains {
            $0.face.accessibilityIdentifier() == "session-row-beta"
          })
      }

      var beta = SidebarFixture.beta
      beta.attention = .needsYou
      source.rows["beta"] = SidebarRowContent(session: beta)
      screen.settle()
      do {
        let cell = try #require(projectCell)
        #expect(
          await screen.waitUntil {
            cell.activity?.marker == .needsYou(requests: 1) && cell.activity?.isHidden == false
          })
        #expect(cell.accessibilityValue() as? String == "Needs you")
        source.rows["beta"] = SidebarRowContent(session: SidebarFixture.beta)
        #expect(await screen.waitUntil { cell.accessibilityValue() as? String != "Needs you" })
      }
    }

    @Test("Delete archives the open session only if it can be archived now")
    func deleteReadsTheLiveSession() async throws {
      let spy = SidebarSpy(SidebarFixture.state)
      let source = SidebarLiveSource()
      var beta = SidebarFixture.beta
      beta.canArchive = false
      source.rows["beta"] = SidebarRowContent(session: beta)
      let screen = sidebar(spy, source)
      defer { screen.close() }
      let list = try #require(screen.list as? MacSidebarListView)
      spy.selection = .session("beta")
      #expect(await screen.waitUntil { list.selectedRow == SidebarFixture.betaRow })
      #expect(screen.window.makeFirstResponder(list))
      try screen.press(keyCode: 51, characters: "\u{7F}")
      #expect(spy.calls.isEmpty)

      source.rows["beta"]?.session.canArchive = true
      await screen.settleTasks()
      try screen.press(keyCode: 51, characters: "\u{7F}")
      #expect(spy.calls == ["archive beta true"])
    }

    @Test("A double click renames from the title the session has now")
    func doubleClickReadsTheLiveSession() throws {
      let spy = SidebarSpy(SidebarFixture.state)
      let source = SidebarLiveSource()
      var beta = SidebarFixture.beta
      beta.title = "Renamed"
      source.rows["beta"] = SidebarRowContent(session: beta)
      let screen = sidebar(spy, source)
      defer { screen.close() }
      let point = try screen.center(ofRow: SidebarFixture.betaRow)
      try screen.click(point, clickCount: 1)
      try screen.click(point, clickCount: 2)
      screen.settle(0.2)
      #expect(try #require(screen.firstTextField).stringValue == "Renamed")
    }

    @Test("The selection bar reads and deletes by what the selected sessions are now")
    func bulkBarReadsLiveRows() throws {
      let one = SessionSummary(id: "one", title: "One")
      let two = SessionSummary(id: "two", title: "Two")
      let spy = SidebarSpy(SidebarFixture.state)
      let source = SidebarLiveSource()
      source.rows["one"] = SidebarRowContent(session: one, isUnread: true)
      source.rows["two"] = SidebarRowContent(session: two, info: SessionRowInfo(isShared: true))
      var actions = spy.actions
      actions.live = source.live
      let bar = BulkActionBar(
        selected: [one, two], state: spy.state, actions: actions,
        exit: { spy.calls.append("exit") }, clear: { spy.calls.append("clear") },
        confirmDelete: { spy.calls.append("confirm \($0.map(\.id).joined(separator: ","))") }
      )
      .bar.makeView()
      let screen = OffscreenWindow(bar, width: 320, height: 60)
      defer { screen.close() }
      // Exit, Mark as read, Archive, Delete 1.
      try screen.clickSidebarBarButton("bulk-mark-read")
      #expect(spy.calls == ["unread one false", "exit"])
      try screen.clickSidebarBarButton("bulk-delete")
      #expect(spy.calls.last == "confirm one")
    }
  }

  extension SidebarLiveTests {
    @Test("The AppKit table reuses its drawn cell across live goal, status and selection changes")
    func nativeSessionCellUpdates() async throws {
      let spy = SidebarSpy(Self.state)
      let source = SidebarLiveSource()
      let beta = try #require(spy.state.list.sessions.first)
      source.rows[beta.id] = SidebarRowContent(session: beta)
      let screen = sidebar(spy, source)
      defer { screen.close() }
      let cell = try #require(
        screen.allViews.compactMap { $0 as? MacSidebarSessionCell }.first {
          $0.face.accessibilityIdentifier() == "session-row-beta"
        })
      let labels = cell.face.labels
      #expect(cell.subviews.first === cell.face && labels.drawnText == "Beta")
      let initialHeight = cell.face.intrinsicContentSize.height
      #expect(
        cell.dragWriter()?.string(forType: .string) == SidebarDragItem.session(beta.id).payload)
      let pin = try #require(cell.face.accessibilityCustomActions()?.first { $0.name == "Pin" })
      #expect(pin.handler?() == true)
      #expect(spy.calls == ["pin beta true"])

      source.rows[beta.id]?.info.goal = ComposerGoal(
        objective: "Finish the index", status: "active")
      await screen.settleTasks()
      #expect(labels.drawnText.contains("Active · Finish the index"))
      #expect(
        cell.subviews.first === cell.face && cell.face.intrinsicContentSize.height >= initialHeight)
      #expect(cell.face.accessibilityLabel()?.contains("Finish the index") == true)
      try await checkActivities(cell, source: source, sessionID: beta.id) {
        await screen.settleTasks()
      }
      source.rows[beta.id]?.session.attention = .idle
      source.rows[beta.id]?.info.goal = nil
      await screen.settleTasks()
      #expect(
        cell.subviews.first === cell.face && cell.face.labels === labels
          && labels.drawnText == "Beta")

      spy.selection = .session(beta.id)
      await screen.settleTasks()
      #expect(cell.subviews.first === cell.face && cell.face.labels === labels)
      #expect(cell.face.isAccessibilitySelected())
      cell.mouseEntered(with: NSEvent())
      let controls = try #require(cell.face.controls)
      #expect(
        cell.subviews.first === cell.face && !controls.isHidden && cell.face.labels === labels)
      cell.mouseExited(with: NSEvent())
      #expect(controls.isHidden && cell.face.isAccessibilitySelected())
      spy.selection = .session("gamma")
      await screen.settleTasks()
      #expect(cell.subviews.first === cell.face && cell.face.labels === labels)
    }

  }
#endif
