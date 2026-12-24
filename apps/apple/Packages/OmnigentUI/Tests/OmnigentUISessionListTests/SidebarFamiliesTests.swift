#if os(macOS)
  import AppKit
  import Foundation
  import Observation
  import OmnigentAuthUI
  import OmnigentCoreFFI
  import OmnigentPlatform
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  private typealias SessionSummary = OmnigentUIComponents.SessionSummary

  extension OffscreenWindow {
    fileprivate var sidebarBarButtons: [SidebarBarButton] {
      views(SidebarBarButton.self).filter { !$0.isHiddenOrHasHiddenAncestor }
    }
    fileprivate func sidebarBarButton(_ id: String) throws -> SidebarBarButton {
      try #require(sidebarBarButtons.first { $0.accessibilityIdentifier() == id })
    }
    fileprivate func clickSidebarBarButton(_ id: String) throws {
      try click(try sidebarBarButton(id))
    }
  }

  @MainActor private func withSidebar(
    _ spy: SidebarSpy, actions: SidebarActions? = nil, width: CGFloat = 320, height: CGFloat = 800,
    in ctx: NativeViewContext = .init(),
    _ body: (OffscreenWindow<NSView>) async throws -> Void
  ) async throws {
    try await withWindow(
      SidebarHarness(spy: spy, actions: actions, in: ctx), width: width, height: height, body)
  }

  @Suite("Sidebar UI: sort, families, nests & bars", .serialized)
  @MainActor
  struct SidebarSortFamiliesAndBarsTests {
    private typealias Fam = FamilyFixture
    private typealias Fix = SidebarFixture
    private static let work = SessionProject(
      id: "work", name: "Work", sessionIds: ["w1", "w2", "w3"])
    private static let home = SessionProject(id: "home", name: "Home", sessionIds: ["h1"])
    private static let team = SessionFamilyInfo(
      id: "team", representativeID: "lead", representativeTitle: "Team lead")
    private static var lead: SessionSummary {
      Fam.member("lead", "Team lead", updatedAt: 400, family: team)
    }
    private static var helper: SessionSummary {
      Fam.member("helper", "Helper", updatedAt: 800, family: team)
    }

    private func groupSortSpy(_ edit: (inout SidebarViewState) -> Void = { _ in }) -> SidebarSpy {
      let pins = [("p1", "Cherry"), ("p2", "Apple"), ("p3", "Banana")].map {
        SessionSummary(id: $0.0, title: $0.1, isPinned: true)
      }
      let rest = [("w1", "Walnut"), ("w2", "Almond"), ("w3", "Pecan"), ("h1", "Hazel")].map {
        SessionSummary(id: $0.0, title: $0.1)
      }
      var state = SidebarViewState(
        list: SessionListViewState(
          sessions: pins + rest + [SessionSummary(id: "loose", title: "Loose")]))
      state.projects = [Self.work, Self.home]
      edit(&state)
      UserDefaults.standard.set("work", forKey: SidebarNavigationOrder.expandedProjectsKey)
      return SidebarSpy(state)
    }

    @Test func groupSortUIAndDrag() async throws {
      let dropSpy = groupSortSpy()
      let handler = SidebarDropHandler(state: dropSpy.state, actions: dropSpy.actions)
      let workMove = try #require(handler.move(in: .project("work")))
      #expect(
        handler.drop(.session("p3"), on: .pinSlot("p1"))
          && handler.drop(.session("w3"), on: .projectSlot(Self.work, "w1"))
          && !handler.drop(.session("w1"), on: .projectSlot(Self.work, "w1"))
          && handler.drop(.session("loose"), on: .pinSlot("p2"))
          && handler.drop(.session("h1"), on: .projectSlot(Self.work, "w1"))
          && dropSpy.calls == [
            "order pinned p3,p1,p2", "order project:work w3,w1,w2",
            "drop loose pin(slotOf: Optional(\"p2\"))",
            "drop h1 \(SidebarDropAction.move(to: Self.work, unpin: false))",
          ] && workMove.rows().map(\.id) == ["w1", "w2", "w3"]
          && handler.move(in: .project("home")) == nil)
      let spy = groupSortSpy {
        $0.groupSorts = SessionGroupSorts(
          chosen: [
            SessionGroup.pinned.key: .custom, SessionGroup.project("work").key: .custom,
            SessionGroup.project("home").key: .name,
          ], customOrder: [SessionGroup.project("work").key: ["w3", "w1", "w2"]])
      }
      func asked() -> [String] { spy.take().filter { !$0.hasPrefix("load project") } }
      try await withSidebar(spy, height: 900) { screen in
        let titles = ["Cherry", "Apple", "Banana", "Walnut", "Almond", "Pecan"]
        let list = try #require(screen.list)
        @MainActor func shown() throws -> [String?] {
          try [6, 7, 8, 11, 12, 13].map { row in
            try screen.shownText(
              under: try #require(list.rowView(atRow: row, makeIfNecessary: false))
            ).first(where: titles.contains)
          }
        }
        #expect(try shown() == ["Cherry", "Apple", "Banana", "Pecan", "Walnut", "Almond"])
        let sortBtn = try #require(
          screen.views(MacSidebarHeadingButton.self).first {
            $0.accessibilityIdentifier() == "sidebar-sort-pinned" && list.row(for: $0) == 5
          })
        let pinHeaderMenu = try screen.openMenu(sortBtn)
        let checksOK = SessionGroupSort.allCases.allSatisfy {
          pinHeaderMenu.item(named: $0.title)?.state == ($0 == .custom ? .on : .off)
        }
        try screen.choose(SessionGroupSort.name.title, in: pinHeaderMenu)
        let sorts = try #require(try screen.rowMenu(10).item(named: "Sort sessions by")?.submenu)
        let sortAsked = asked()
        let customOn = sorts.item(named: SessionGroupSort.custom.title)?.state == .on
        try screen.choose(SessionGroupSort.recent.title, in: sorts)
        #expect(
          checksOK && sortAsked == ["sort pinned name"] && customOn
            && asked() == ["sort project:work recent"])
        let rowMenu = try screen.rowMenu(6)
        let reorder = try #require(rowMenu.item(named: "Reorder")?.submenu)
        rowMenu.update()
        reorder.update()
        #expect(reorder.item(named: ProjectMove.upOne.title)?.isEnabled == false)
        try screen.choose(ProjectMove.downOne.title, in: reorder)
        let looseMenu = try screen.rowMenu(16)
        #expect(asked() == ["order pinned p2,p1,p3"] && looseMenu.item(named: "Reorder") == nil)
        try await screen.drop(
          SidebarDragItem.session("p3").payload, at: try screen.center(ofRow: 6))
        try await screen.drop(
          SidebarDragItem.session("w2").payload, at: try screen.center(ofRow: 11))
        #expect(asked() == ["order pinned p3,p1,p2", "order project:work w2,w1,w3"])
        spy.state.groupSorts.chosen = [
          SessionGroup.pinned.key: .name, SessionGroup.project("work").key: .name,
        ]
        screen.settle()
        #expect(try shown() == ["Apple", "Banana", "Cherry", "Almond", "Pecan", "Walnut"])
        try screen.clickListElement("toggle-selection-mode")
        #expect(
          screen.views(MacSidebarHeadingButton.self).first {
            $0.accessibilityIdentifier() == "sidebar-sort-pinned"
          } == nil)
      }
    }

    @Test func nestsDragsAndMenus() async throws {
      let theirs = SessionSummary(
        id: "theirs", title: "Theirs", family: SessionFamilyInfo(id: "theirs"))
      var nestState = Fam.state([Self.lead, Self.helper, Fam.solo, theirs])
      nestState.rowInfo = ["theirs": SessionRowInfo(isShared: true)]
      let dragSpy = SidebarSpy(nestState)
      var dragActions = dragSpy.actions
      dragActions.sessions.moveToNest = {
        dragSpy.calls.append("nest \($0.id) \($1?.id ?? "none")")
      }
      dragActions.sessions.canJoinNests = true
      let handler = SidebarDropHandler(state: nestState, actions: dragActions)
      #expect(
        handler.rowDrag(Self.lead, movesWithFamily: false).joinsNest
          && handler.rowDrag(theirs, movesWithFamily: true).payload == nil
          && handler.drop(.session("solo"), on: .nest(Self.lead))
          && !handler.drop(.session("helper"), on: .nest(Self.lead))
          && handler.drop(.session("helper"), on: .leaveNest)
          && handler.rowDrop(.session("helper"), on: Fam.solo, zone: .row, target: .sessions)
          && handler.rowDrop(.session("solo"), on: Self.lead, zone: .nest, target: .sessions)
          && dragSpy.calls == [
            "nest solo lead", "nest helper none", "nest helper none", "nest solo lead",
          ])
      dragActions.sessions.canJoinNests = false
      #expect(
        !SidebarDropHandler(state: nestState, actions: dragActions).drop(
          .session("solo"), on: .nest(Self.lead)))
      try withSlot(width: 300, height: 700) { screen in
        for canJoin in [true, false] {
          let spy = SidebarSpy(
            Fam.state([Fam.coordinator, Fam.implementation, Self.lead, Self.helper, Fam.solo]))
          var acts = spy.actions
          acts.sessions.moveToNest = { spy.calls.append("nest \($0.id) \($1?.id ?? "none")") }
          acts.sessions.canJoinNests = canJoin
          acts.sessions.searchNests = { spy.calls.append("search \($0.id)") }
          screen.show(SidebarHarness(spy: spy, actions: acts))
          let list = try #require(screen.list)
          @MainActor func findNests(_ pred: (NSMenu) -> Bool) throws -> NSMenu {
            for row in 0..<list.numberOfRows {
              if let menu = try screen.menu(ofRow: row),
                let nests = menu.item(named: "Move session")?.submenu?.item(named: "Nests")?
                  .submenu, pred(nests)
              {
                return nests
              }
            }
            throw OffscreenWindowError.notFound("nests menu")
          }
          if canJoin {
            let soloMenu = try findNests { $0.item(named: "Remove from nest") == nil }
            try screen.choose("Team lead", in: soloMenu)
            try screen.choose("Search Nests\u{2026}", in: soloMenu)
            let nested = try findNests { $0.item(named: "Coordinator") != nil }
            #expect(nested.item(named: "Team lead") == nil)
            try screen.choose("Remove from nest", in: nested)
            #expect(
              spy.calls.prefix(2) == ["nest solo lead", "search solo"]
                && ["nest lead none", "nest helper none"].contains(spy.calls.last ?? ""))
          } else {
            let leave = try findNests { $0.item(named: "Remove from nest") != nil }
            #expect(
              leave.item(named: "Coordinator") == nil
                && leave.item(named: "Search Nests\u{2026}") == nil)
            try screen.choose("Remove from nest", in: leave)
            #expect(spy.calls.last?.hasSuffix(" none") == true)
          }
        }
      }
    }

    @Test func familyChevronsScopesAndAutomationFolder() async throws {
      var famState = Fam.state()
      famState.projects = [SessionProject(id: "home", name: "Home", sessionIds: [])]
      let famSpy = SidebarSpy(famState)
      famSpy.selection = .session("coord")
      try await withSlot(SidebarHarness(spy: famSpy), width: 320, height: 850) { screen in
        let table = try #require(screen.list as? MacSidebarListView)
        let expanded = table.numberOfRows
        try screen.clickListElement("session-family-toggle-coord")
        await screen.settleTasks()
        #expect(table.numberOfRows == expanded - 2 && famSpy.selection == .session("coord"))
        try screen.clickListElement("session-family-toggle-coord")
        await screen.settleTasks()
        #expect(table.numberOfRows == expanded)
        let (headFrame, memFrame, folder) = try screen.withAccessibilityTree {
          (
            try screen.listElementFrame("session-row-coord"),
            try screen.listElementFrame("session-row-impl"),
            try screen.listElementFrame("sidebar-project-home")
          )
        }
        let headMenu = try #require(try screen.contextMenu(at: headFrame.center))
        let memMenu = try #require(try screen.contextMenu(at: memFrame.center))
        #expect(
          headMenu.titles.contains("Pin") && headMenu.titles.contains("Add to project")
            && !memMenu.titles.contains("Pin") && !memMenu.titles.contains("Add to project"))
        try await screen.drop(SidebarDragItem.session("impl").payload, at: folder.center)
        #expect(famSpy.calls.isEmpty)
        try await screen.drop(SidebarDragItem.session("coord").payload, at: folder.center)
        #expect(
          famSpy.calls == [
            "drop coord \(SidebarDropAction.move(to: famState.projects[0], unpin: false))"
          ])
        var scopedState = Fam.state()
        scopedState.projects = [
          SessionProject(id: "work", name: "Work", sessionIds: ["impl", "coord", "review"])
        ]
        let scopedSpy = SidebarSpy(scopedState)
        UserDefaults.standard.set("work", forKey: SidebarNavigationOrder.expandedProjectsKey)
        screen.show(SidebarHarness(spy: scopedSpy))
        try screen.clickListElement("session-family-toggle-coord")
        await screen.settleTasks()
        #expect(
          scopedSpy.state.collapsedFamilies == [
            SidebarFamilyScope.project("work").key(family: "coord")
          ])
        try screen.expectShows("Coordinator", "Solo", hidden: ["Implementation"])
        let autoSpy = SidebarSpy(Fam.state())
        var autoFolder = SessionProject(
          id: "runs", name: "Omnigent Automation", sessionIds: ["solo"])
        autoFolder.isPlaceholder = true
        (autoSpy.state.projects, autoSpy.selection) = ([autoFolder], .session("coord"))
        let autoDefs = try makeScratchDefaults("sidebar-auto")
        await screen.showAsync(
          SidebarHarness(
            spy: autoSpy, in: NativeViewContext().setting(\.settingsDefaults, autoDefs)))
        let coord = try #require(
          (screen.list as? MacSidebarListView)?.delegate as? MacSidebarTable.Coordinator)
        autoSpy.state.list.sessions.append(SessionSummary(id: "new-run", title: "New run"))
        autoSpy.state.projects[0].sessionIds.append("new-run")
        await screen.settleTasks()
        #expect(!coord.outline.destinations.contains(.session("new-run")))
        try screen.clickButton(id: "sidebar-project-toggle-runs")
        await screen.settleTasks()
        #expect(
          coord.outline.destinations.contains(.session("new-run"))
            && autoSpy.selection == .session("coord"))
        let bulkSpy = SidebarSpy(famState)
        @MainActor func showBulk(_ items: [SessionSummary]) {
          screen.show(
            BulkActionBar(
              selected: items, state: bulkSpy.state, actions: bulkSpy.actions,
              exit: { bulkSpy.calls.append("exit") }, clear: {}, confirmDelete: { _ in }
            ).bar.makeView())
        }
        screen.window.setContentSize(NSSize(width: 320, height: 60))
        showBulk([Fam.implementation])
        let enabled = try screen.sidebarBarButton("bulk-move-to-project").isEnabled
        #expect(!enabled)
        showBulk([Fam.coordinator, Fam.implementation, Fam.solo])
        try screen.choose(
          "Home", in: try screen.openMenu(try screen.sidebarBarButton("bulk-move-to-project")))
        #expect(bulkSpy.calls == ["move many coord,impl,solo home", "exit"])
      }
    }

    @Test func bulkUndoAccountAndSearchBars() async throws {
      let (one, two) = (
        SessionSummary(id: "one", title: "One"), SessionSummary(id: "two", title: "Two")
      )
      let done = SessionSummary(id: "done", title: "Done", isArchived: true)
      var (mutedOne, mutedTwo) = (one, two)
      (mutedOne.isMuted, mutedTwo.isMuted) = (true, true)
      let spy = SidebarSpy(Fix.state)
      func bulkBar(_ items: [SessionSummary], _ target: SidebarSpy) -> NSView {
        BulkActionBar(
          selected: items, state: target.state, actions: target.actions,
          exit: { target.calls.append("exit") }, clear: { target.calls.append("clear") },
          confirmDelete: { target.calls.append("confirm \($0.map(\.id).joined(separator: ","))") }
        ).bar.makeView()
      }
      try withSlot(bulkBar([one, two], spy), width: 320, height: 90) { screen in
        #expect(screen.sidebarBarButtons.count == 4)
        try screen.expectShows("2 selected")
        try screen.clickSidebarBarButton("bulk-exit")
        try screen.clickSidebarBarButton("bulk-archive")
        #expect(spy.take() == ["exit", "archive many one,two true", "clear"])
        screen.show(bulkBar([done], spy))
        try screen.clickSidebarBarButton("bulk-unarchive")
        #expect(spy.take() == ["archive many done false", "clear"])
        var unreadState = Fix.state
        unreadState.list.unreadIds = ["one"]
        let unreadSpy = SidebarSpy(unreadState)
        screen.show(bulkBar([one, two], unreadSpy))
        try screen.clickSidebarBarButton("bulk-mark-read")
        #expect(unreadSpy.calls == ["unread one false", "exit"])
        let mutedSpy = SidebarSpy(Fix.state)
        screen.show(bulkBar([mutedOne, two], mutedSpy))
        try screen.clickSidebarBarButton("bulk-mark-unread")
        #expect(mutedSpy.calls == ["unread two true", "exit"])
        screen.show(bulkBar([mutedOne, mutedTwo], mutedSpy))
        let unreadEnabled = try screen.sidebarBarButton("bulk-mark-unread").isEnabled
        #expect(!unreadEnabled)
        var sharedState = Fix.state
        sharedState.rowInfo = ["two": SessionRowInfo(isShared: true)]
        sharedState.projects = [SessionProject(id: "p", name: "Work", sessionIds: [])]
        let sharedSpy = SidebarSpy(sharedState)
        screen.show(bulkBar([one, two], sharedSpy))
        let label = try screen.sidebarBarButton("bulk-delete").accessibilityLabel()
        try screen.clickSidebarBarButton("bulk-delete")
        try screen.choose(
          "Work", in: try screen.openMenu(try screen.sidebarBarButton("bulk-move-to-project")))
        #expect(
          label == "Delete 1" && sharedSpy.calls == ["confirm one", "move many one p", "exit"])
        screen.show(
          UndoBar(
            banner: UndoBanner(id: "u", kind: .archived(count: 1), note: "Keeps the worktree"),
            actions: spy.actions
          ).bar.makeView())
        try screen.expectShows("Keeps the worktree")
        for id in ["undo-view-archived", "undo-action", "undo-dismiss"] {
          try screen.clickSidebarBarButton(id)
        }
        #expect(spy.take() == ["view archived", "undo u", "dismiss undo"])
        try screen.press(keyCode: 6, characters: "z", modifiers: .command)
        screen.show(
          UndoBar(banner: UndoBanner(id: "u", kind: .pinned), actions: spy.actions).bar.makeView())
        #expect(spy.take() == ["undo u"] && screen.sidebarBarButtons.count == 2)
        let searchText = NativeValue.local("")
        screen.show(SidebarSearchBox(text: searchText).makeView())
        let box = try screen.firstSearch()
        try screen.click(box)
        try screen.type("zeta")
        #expect(box.placeholderString == "Search sessions" && searchText.value == "zeta")
        let cell = try #require(box.cell as? NSSearchFieldCell)
        try screen.click(
          box.convert(cell.cancelButtonRect(forBounds: box.bounds), to: screen.host).center)
        #expect(searchText.value.isEmpty && box.stringValue.isEmpty)
        let accSpy = SidebarSpy(Fix.state)
        accSpy.state.account = SignedInAccount(
          baseUrl: "https://omnigent.example.com", serverName: "Example Agents", userId: "ada",
          accountId: "a1", mode: .oidc)
        screen.window.setContentSize(NSSize(width: 300, height: 600))
        screen.show(SidebarHarness(spy: accSpy))
        try screen.expectShows("ada", "Example Agents")
        let menu = try screen.openMenu(try #require(screen.controlFrames.last).center)
        #expect(menu.items.map(\.title).contains("Signed in as ada"))
        try screen.choose("Sign Out", in: menu)
        #expect(accSpy.calls == ["sign out"])
      }
    }

    @Test func filterAutoloadScrollPagingAndDisclosureRestart() async throws {
      var emptyRun = SidebarViewState(list: SessionListViewState(sessions: []))
      (emptyRun.quickFilter, emptyRun.display.groupBy) = (.running, .harness)
      (emptyRun.paging.hasMore, emptyRun.paging.loadedCount) = (true, 50)
      let pageSpy = SidebarSpy(emptyRun)
      try await withSlot(SidebarHarness(spy: pageSpy), width: 360, height: 740) { screen in
        await screen.settleTasks()
        try screen.expectShows("No loaded sessions are running")
        #expect(pageSpy.calls == ["load more"])
        pageSpy.state.paging.isLoading = true
        await screen.settleTasks()
        (pageSpy.state.paging.isLoading, pageSpy.state.paging.loadedCount) = (false, 100)
        await screen.settleTasks()
        #expect(pageSpy.calls == ["load more", "load more"])
        let (sAllSpy, presenter) = (
          SidebarSpy(SidebarViewState(list: SessionListViewState(sessions: []))), PalettePresenter()
        )
        sAllSpy.search = "old message"
        var searched: [String] = []
        presenter.open = { searched.append($0) }
        screen.show(
          SidebarHarness(
            spy: sAllSpy,
            in: NativeViewContext().setting(
              \.openCommandPalette, OpenCommandPaletteAction(presenter: presenter))))
        try screen.clickListElement("sidebar-search-all")
        #expect(searched == ["old message"] && sAllSpy.selection == nil)
        let many = (0..<80).map {
          SessionSummary(id: "s\($0)", title: "Session \($0)", updatedAt: Int64(1_000 - $0))
        }
        var scrollState = SidebarViewState(list: SessionListViewState(sessions: many))
        (scrollState.paging.hasMore, scrollState.paging.loadedCount) = (true, many.count)
        let scrollSpy = SidebarSpy(scrollState)
        screen.window.setContentSize(NSSize(width: 300, height: 580))
        await screen.showAsync(SidebarHarness(spy: scrollSpy))
        let table = try #require(screen.list as? MacSidebarListView)
        let coord = try #require(table.delegate as? MacSidebarTable.Coordinator)
        let footer = try #require(coord.outline.ids.firstIndex(of: .paging))
        #expect(scrollSpy.calls.isEmpty)
        table.scrollRowToVisible(footer)
        #expect(await screen.waitUntil { scrollSpy.calls == ["load more"] })
        try screen.selectRow(
          try #require(coord.outline.destinations.firstIndex(of: .session("s77"))))
        let anchor = coord.outline.ids[table.rows(in: table.visibleRect).location]
        scrollSpy.state.list.sessions += (0..<20).map {
          SessionSummary(id: "older\($0)", title: "Older \($0)", updatedAt: Int64(100 - $0))
        }
        scrollSpy.state.paging.loadedCount += 20
        #expect(await screen.waitUntil { coord.outline.ids.lastIndex(of: .paging) == footer + 20 })
        #expect(
          coord.outline.ids[table.rows(in: table.visibleRect).location] == anchor
            && coord.outline.destinations[table.selectedRow] == .session("s77"))
        try await withScratchDefaults("disc") { defs in
          let account = "https://example.test\nviewer"
          var disc = Fix.state
          (disc.disclosureAccount, disc.grids) = (account, [.init(id: "grid", title: "Grid")])
          var autoProj = SessionProject(id: "runs", name: "Automation", sessionIds: ["beta"])
          autoProj.isPlaceholder = true
          disc.projects = [autoProj]
          let ctx = NativeViewContext().setting(\.settingsDefaults, defs)
          var emptyAcc = SidebarViewState(list: SessionListViewState(sessions: []))
          emptyAcc.disclosureAccount = account
          let restSpy = SidebarSpy(emptyAcc)
          screen.window.setContentSize(NSSize(width: 320, height: 850))
          screen.show(SidebarHarness(spy: SidebarSpy(disc), in: ctx))
          for id in [
            "sidebar-project-toggle-runs", "sidebar-disclosure-Pinned", "sidebar-disclosure-Grids",
          ] {
            try screen.button(id).performClick(nil)
            await screen.settleTasks()
          }
          screen.show(SidebarHarness(spy: restSpy, in: ctx))
          let restCoord = try #require(screen.list?.delegate as? MacSidebarTable.Coordinator)
          restSpy.state = disc
          await screen.settleTasks()
          #expect(
            restCoord.outline.destinations.contains(.session("beta"))
              && !restCoord.outline.destinations.contains(.session("pinned"))
              && !restCoord.outline.destinations.contains(.grid("grid")))
          restSpy.state.disclosureAccount = "https://example.test\nother"
          await screen.settleTasks()
          #expect(
            !restCoord.outline.destinations.contains(.session("beta"))
              && restCoord.outline.destinations.contains(.session("pinned")))
        }
      }
      try withScratchDefaults("disc-legacy") { legDefs in
        legDefs.set("Pinned\nProjects", forKey: SidebarNavigationOrder.collapsedSectionsKey)
        legDefs.set("one", forKey: SidebarNavigationOrder.expandedProjectsKey)
        ProjectShowAll.set("one", true, in: legDefs)
        for acc in ["a", "b", "a"] {
          SidebarNavigationOrder.adoptLegacyDisclosures(for: acc, defaults: legDefs)
        }
        var legState = Fix.state
        legState.disclosureAccount = "a"
        let legacyOK =
          SidebarNavigationOrder.expandedProjects(account: "a", defaults: legDefs) == ["one"]
          && ProjectShowAll.shows("one", account: "a", in: legDefs)
          && !ProjectShowAll.shows("one", account: "b", in: legDefs)
          && SidebarNavigationOrder.pinnedIDs(legState, defaults: legDefs).isEmpty
        legState.projects = [SessionProject(id: "two", name: "Work", sessionIds: ["beta"])]
        _ = SidebarNavigationOrder.reveal("beta", in: legState, defaults: legDefs)
        #expect(
          legacyOK
            && SidebarNavigationOrder.sessionIDs(legState, defaults: legDefs).contains("beta")
        )
      }
    }
  }

  @Suite("Sidebar UI: dialogs, menus & projects", .serialized)
  @MainActor
  struct SidebarDialogsMenusAndProjectsTests {
    private typealias Fix = SidebarFixture

    @Test func deleteArchiveDialogsAndRowMenus() async throws {
      let (beta, gamma, dSpy) = (Fix.beta, Fix.gamma, SidebarSpy(Fix.state))
      let delSlot = LiveSlot<([SessionSummary], [String: String])>(([beta], [:])) { pair, ctx in
        DeleteSessionsSheet(
          sessions: pair.0, branches: pair.1,
          delete: { dSpy.calls.append("delete \($0.sorted().joined(separator: ","))") },
          cancel: { dSpy.calls.append("cancel") }
        ).makeView(in: ctx)
      }
      try withWindow(delSlot, width: 480, height: 500) { screen in
        #expect(screen.controlFrames.count == 2)
        try screen.clickControl(at: 0)
        try screen.pressReturn()
        #expect(dSpy.take() == ["cancel", "delete "])
        delSlot.show(([beta, gamma], ["beta": "b", "gamma": "g"]), on: screen)
        try screen.clickControl(at: 0)
        try screen.pressReturn()
        #expect(dSpy.calls.last == "delete beta,gamma")
        try screen.clickControl(at: 1)
        try screen.pressReturn()
        #expect(dSpy.calls.last == "delete gamma")
        for _ in 0..<2 { try screen.clickControl(at: 0) }
        try screen.pressReturn()
        #expect(dSpy.calls.last == "delete ")
        let promptSpy = SidebarSpy(Fix.state)
        let req = ArchiveWorktreeRequest(sessionIDs: ["a"], worktreeSessionIDs: ["a"])
        for (ans, expected) in [
          (NSApplication.ModalResponse.alertFirstButtonReturn, [#"choose ["a"] true true"#]),
          (.alertThirdButtonReturn, []),
        ] {
          SystemSideEffects.answer(alert: ans, ticksSuppression: true)
          let ok = NativeViewContext(view: screen.host).archiveWorktreePrompt(.local(req)) {
            promptSpy.calls.append("choose \($0.sessionIDs) \($1) \($2)")
          }
          #expect(ok && promptSpy.take() == expected)
        }
        var forkActs = promptSpy.sessionActions
        forkActs.forkUnavailableReason = { _ in "Busy" }
        let forkItem = try #require(
          SessionRowMenu(
            session: beta, isUnread: false, isShared: false, pinLimitReached: false, projects: [],
            actions: forkActs, rename: {}, confirmDelete: {}, confirmLeave: {}, confirmStop: {}
          ).nativeMenu(in: .init()).item(named: "Fork"))
        #expect(!forkItem.isEnabled && forkItem.subtitle == "Busy")
      }
      var wtState = Fix.state
      wtState.rowInfo = ["beta": SessionRowInfo(branch: "feature/b")]
      let wtSpy = SidebarSpy(wtState)
      var wtActs = wtSpy.actions
      wtActs.sessions.deleteWithBranch = { wtSpy.calls.append("delete \($0.id) branch \($1)") }
      var menuState = Fix.state
      menuState.list.unreadIds = ["gamma"]
      let menuSpy = SidebarSpy(menuState)
      try withSlot(SidebarHarness(spy: wtSpy, actions: wtActs), width: 300, height: 800) {
        screen in
        let menu = try screen.rowMenu(Fix.betaRow)
        try screen.choose("Delete\u{2026}", in: menu)
        #expect(screen.window.attachedSheet != nil && wtSpy.calls.isEmpty)
        try screen.clickControl(at: 1)
        #expect(wtSpy.calls.isEmpty && screen.window.attachedSheet == nil)
        try screen.choose("Delete\u{2026}", in: menu)
        try screen.clickControl(at: 0)
        try screen.pressReturn()
        #expect(wtSpy.calls == ["delete beta branch true"])
        screen.show(SidebarHarness(spy: menuSpy))
        let betaMenu = try screen.rowMenu(Fix.betaRow)
        #expect(
          betaMenu.titles == [
            "Pin", "Share", "Fork", "Rename\u{2026}", "Mark as unread", "Add to project", "Archive",
            "Delete\u{2026}", "Open in New Window", "Open in Split View", "Copy Link",
            "Copy Session ID",
          ])
        for (title, row) in [
          ("Pin", Fix.betaRow), ("Unpin", Fix.pinnedRow), ("Archive", Fix.betaRow),
          ("Fork", Fix.betaRow), ("Share", Fix.betaRow), ("Mark as unread", Fix.betaRow),
          ("Mark as read", Fix.gammaRow), ("Open in New Window", Fix.betaRow),
          ("Open in Split View", Fix.betaRow),
        ] { try screen.choose(title, in: try screen.rowMenu(row)) }
        #expect(
          menuSpy.calls == [
            "pin beta true", "pin pinned false", "archive beta true", "fork beta", "share beta",
            "unread beta true", "unread gamma false", "window beta", "split beta",
          ])
        for (title, want) in [
          ("Copy Session ID", "beta"), ("Copy Link", "https://example.test/s/beta"),
        ] {
          try screen.choose(title, in: try screen.rowMenu(Fix.betaRow))
          #expect(copiedText() == want)
        }
      }
    }

    @Test func muteConfirmationsArchivedAndProjectFolders() async throws {
      var muteState = Fix.state
      muteState.list.sessions[1].isMuted = true
      muteState.list.sessions[2].isMutedByProject = true
      let muteSpy = SidebarSpy(muteState)
      (muteSpy.offersMute, muteSpy.mutedUnseen) = (true, ["beta"])
      var confState = Fix.state
      (confState.pinLimit, confState.list.sessions[1].canStop) = (1, true)
      confState.list.sessions[1].automationSourceID = "task_1"
      confState.rowInfo["gamma"] = SessionRowInfo(isShared: true)
      let confSpy = SidebarSpy(confState)
      confSpy.deletesSourceAutomations = true
      var archState = SidebarViewState(
        list: SessionListViewState(sessions: [
          SessionSummary(id: "old", title: "Old", isArchived: true)
        ]))
      archState.display.show = .archived
      let archSpy = SidebarSpy(archState)
      try await withSlot(SidebarHarness(spy: muteSpy), width: 300, height: 700) { screen in
        let bMenu = try screen.rowMenu(Fix.betaRow)
        try screen.choose("Mark as read", in: bMenu)
        try screen.choose("Unmute", in: bMenu)
        let gMenu = try screen.rowMenu(Fix.gammaRow)
        #expect(
          bMenu.item(named: "Unmute") != nil && bMenu.item(named: "Mark as unread") == nil
            && gMenu.item(named: "Muted with project")?.isEnabled == false
            && muteSpy.calls == ["unread beta false", "mute beta false"])
        SystemSideEffects.reset()
        screen.show(SidebarHarness(spy: confSpy))
        let betaRow = 12
        let (pinMenu, sharedMenu) = (try screen.rowMenu(betaRow), try screen.rowMenu(10))
        #expect(
          pinMenu.item(named: "Pin")?.isEnabled == false
            && sharedMenu.item(named: "Delete\u{2026}") == nil
            && sharedMenu.item(named: "Share") == nil
            && sharedMenu.item(named: "Add to project") == nil)
        let confirms = [
          ("Delete\u{2026}", betaRow), ("Rename\u{2026}", betaRow), ("Stop session", betaRow),
          ("Leave session\u{2026}", 10),
        ]
        SystemSideEffects.answer(alert: .alertSecondButtonReturn)
        for (title, row) in confirms { try screen.choose(title, in: try screen.rowMenu(row)) }
        #expect(
          SystemSideEffects.record.alertMessages == [
            "Delete session and automation?", "Rename Session", "Stop session?",
            "Leave this session?",
          ] && confSpy.calls.isEmpty)
        SystemSideEffects.answer(alert: .alertFirstButtonReturn)
        for (title, row) in confirms { try screen.choose(title, in: try screen.rowMenu(row)) }
        let cell = try #require(
          screen.list?.view(atColumn: 0, row: betaRow, makeIfNecessary: true)
            as? MacSidebarSessionCell)
        confSpy.state.pinLimit = 2
        let canPinNow = await screen.waitUntil {
          cell.face.accessibilityCustomActions()?.contains { $0.name == "Pin" } == true
        }
        screen.show(SidebarHarness(spy: archSpy))
        let archMenu = try screen.rowMenu(8)
        try screen.choose("Unarchive", in: archMenu)
        #expect(
          confSpy.calls == ["delete beta", "rename beta Beta", "stop beta", "leave gamma"]
            && canPinNow && archMenu.item(named: "Pin") == nil
            && archMenu.item(named: "Open in Split View") == nil
            && archSpy.calls == ["archive old false"])
      }
    }

    @Test func projectFolderMenusAndGrids() async throws {
      var projState = Fix.state
      projState.projects = [
        SessionProject(id: "p1", name: "Work", sessionIds: ["beta"], icon: "\u{1F680}"),
        SessionProject(id: "p2", name: "Home", sessionIds: []),
      ]
      (projState.projectSort, projState.projects[0].isMuted) = (.alphabetical, false)
      let pSpy = SidebarSpy(projState)
      var pActs = pSpy.actions
      pActs.setProjectMuted = { pSpy.calls.append("mute \($0.id) \($1)") }
      var gridDest = SidebarGrid(id: "first", title: "First grid")
      pActs.sessions.gridTargetsForMenu = { [weak pSpy] in
        pSpy?.calls.append("grid targets")
        return [gridDest]
      }
      pActs.sessions.openInGrid = { row, target, _ in pSpy.calls.append("open \(row) \(target)") }
      try await withSidebar(pSpy, actions: pActs, width: 350, height: 820) { screen in
        await screen.settleTasks()
        let fMenu = try screen.rowMenu(8)
        for item in ["Mute project", "New session", "Project settings\u{2026}"] {
          try screen.choose(item, in: fMenu)
        }
        let move = try #require(fMenu.item(named: "Move")?.submenu)
        fMenu.update()
        move.update()
        #expect(move.item(named: ProjectMove.upOne.title)?.isEnabled == false)
        try screen.choose(ProjectMove.downOne.title, in: move)
        SystemSideEffects.answer(alert: .alertFirstButtonReturn)
        try screen.choose("Delete project\u{2026}", in: fMenu)
        #expect(
          pSpy.calls == [
            "mute p1 true", "new in p1", "project settings p1", "reorder p2,p1",
            "delete project p1",
          ])
        let cell = try #require(
          screen.list?.view(atColumn: 0, row: 8, makeIfNecessary: false) as? MacSidebarProjectCell)
        cell.mouseEntered(with: NSEvent())
        screen.settle()
        try screen.click(
          try #require(
            cell.subviews.compactMap { $0 as? NSButton }.first {
              $0.accessibilityIdentifier() == "project-new-session"
            }))
        #expect(pSpy.calls.last == "new in p1")
        let coord = try #require(screen.list?.delegate as? MacSidebarTable.Coordinator)
        let gRow = try #require(coord.outline.ids.firstIndex(of: .session("gamma")))
        let gMenu = try screen.rowMenu(gRow)
        let firstGrid = try #require(gMenu.item(named: "First grid")?.submenu)
        gridDest = SidebarGrid(id: "second", title: "Second grid")
        let nextMenu = try screen.rowMenu(gRow)
        try screen.choose("Home", in: gMenu)
        firstGrid.performActionForItem(at: 0)
        #expect(
          nextMenu.item(named: "First grid") == nil && nextMenu.item(named: "Second grid") != nil
            && pSpy.calls.contains("move gamma p2") && pSpy.calls.contains("open gamma first"))
        let rowsBefore = try #require(screen.list).numberOfRows
        try screen.clickListElement("sidebar-project-toggle-p1")
        #expect(MainLoop.settle(until: { screen.list?.numberOfRows == rowsBefore + 1 }))
        try screen.clickListElement("sidebar-project-toggle-p1")
      }
    }

    @Test func projectShowAllAndSettingsSheet() async throws {
      let projOne = SessionProject(id: "p1", name: "Work", sessionIds: ["beta"], icon: "\u{1F680}")
      defer { ProjectShowAll.set("p1", false) }
      var (shownCalls, loads, paging): ([Int], Int, SidebarPaging) = ([], 0, SidebarPaging())
      paging.projectsWithMore = ["p1"]
      let pSessions = (0..<ProjectFolderPaging.pageSize + 2).map {
        SessionSummary(id: "s\($0)", title: "S\($0)")
      }
      ProjectFolderPages(
        project: projOne, sessions: pSessions, paging: paging, shown: nil, selection: nil,
        load: { _ in loads += 1 }, setShown: { shownCalls.append($0) }
      ).setShowsAll(true)
      let keptPages = ProjectFolderPages(
        project: projOne, sessions: pSessions, paging: paging, shown: nil, selection: nil,
        load: { _ in loads += 1 }, setShown: { shownCalls.append($0) })
      #expect(
        shownCalls == [ProjectFolderPaging.all] && loads == 1 && keptPages.showsAll
          && keptPages.visibleCount == pSessions.count)
      var loaded = ProjectSettingsViewState(projectName: "Work", phase: .loaded)
      loaded.hosts = [.init(id: "mac", title: "My Mac")]
      loaded.agents = [
        .init(id: "a", title: "Agent A"),
        .init(id: "b", title: "Agent B (Needs sign-in)", isDisabled: true),
      ]
      loaded.models = [.init(id: "m", title: "Model M")]
      loaded.efforts = [.init(id: "high", title: "High")]
      (loaded.showsModel, loaded.showsEffort, loaded.hostTakesFolder) = (true, true, true)
      var saving = loaded
      saving.isSaving = true
      let slot = ViewSlot(NSView())
      try await withWindow(NSView(), width: 700, height: 700) { screen in
        #expect(
          NativeViewContext(view: screen.host).presentSheet(
            "Project Settings", size: CGSize(width: 540, height: 620), showsDone: false
          ) { _ in slot } != nil)
        screen.settle()
        @MainActor func showSheet(
          _ state: ProjectSettingsViewState, draft: EditedValue<ProjectSettingsDraft>,
          calls: ActionLog
        ) {
          slot.show(
            ProjectSettingsSheet(
              state: state, draft: draft.binding,
              actions: ProjectSettingsActions(save: calls.tap("save"), cancel: calls.tap("cancel"))
            ).makeView(in: .init()), on: screen)
        }
        for sheetState in [
          ProjectSettingsViewState(projectName: "Work", phase: .loading),
          .init(projectName: "Work", phase: .failed("boom")), saving,
        ] {
          let log = ActionLog()
          showSheet(sheetState, draft: EditedValue(ProjectSettingsDraft()), calls: log)
          let enabled = try screen.button("project-settings-save", visibleOnly: true).isEnabled
          try screen.click(
            try #require(
              screen.views(NSButton.self).first {
                !$0.isHiddenOrHasHiddenAncestor && $0.title == "Cancel"
              }))
          #expect(!enabled && log.entries == ["cancel"])
        }
        let (draft, sLog) = (EditedValue(ProjectSettingsDraft()), ActionLog())
        var fullSettings = loaded
        fullSettings.saveError = "Couldn't save"
        showSheet(fullSettings, draft: draft, calls: sLog)
        try screen.expectShows("Couldn't save")
        let hostMenu = try screen.openMenu(screen.popUps[0])
        try screen.choose("My Mac", in: hostMenu)
        let agentMenu = try screen.openMenu(screen.popUps[1])
        try screen.choose("Agent A", in: agentMenu)
        try screen.choose("Model M", inPopUp: screen.popUps[2])
        try screen.choose("High", inPopUp: screen.popUps[3])
        try screen.typeIntoField("/repo")
        try screen.clickButton(id: "project-settings-worktree", visibleOnly: true)
        await screen.settleTasks()
        try screen.click(try #require(screen.fields.last))
        try screen.type("main")
        try screen.clickButton(id: "project-settings-save", visibleOnly: true)
        #expect(
          screen.popUps.count == 4 && hostMenu.titles == ["No default", "My Mac"]
            && agentMenu.item(named: "Agent B (Needs sign-in)")?.isEnabled == false
            && draft.value.hostID == "mac" && draft.value.agentID == "a" && draft.value.model == "m"
            && draft.value.effort == "high" && draft.value.workspace == "/repo"
            && draft.value.useWorktree && draft.value.baseBranch == "main"
            && sLog.entries == ["save"])
      }
    }
  }
#endif
