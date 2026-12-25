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

  private typealias Fam = FamilyFixture
  private typealias Fix = SidebarFixture
  private typealias Nav = SidebarNavigationOrder
  private typealias DropH = SidebarDropHandler
  private typealias Drag = SidebarDragItem
  private typealias GSort = SessionGroupSort
  private typealias PMod = ProjectMove
  private typealias SGrp = SessionGroup
  private typealias SSt = SidebarViewState
  private typealias SActs = SidebarActions
  private typealias RowInf = SessionRowInfo
  private typealias PSSt = ProjectSettingsViewState
  private typealias PSDraft = ProjectSettingsDraft
  extension OffscreenWindow where Content == NSView {
    fileprivate var barBtns: [SidebarBarButton] { views(SidebarBarButton.self).filter { $0.isVis } }
    fileprivate func barBtn(_ id: String) throws -> SidebarBarButton {
      try req(barBtns.first { $0.axID == id })
    }
  }
  extension UIStep {
    fileprivate static func bar(_ ids: String...) -> Self {
      Self { for id in ids { try $0.click($0.barBtn(id)) } }
    }
    fileprivate static func list(_ id: String) -> Self { Self { try $0.clickListElement(id) } }
    fileprivate static func pickRow(_ title: String, _ row: Int) -> Self {
      Self { try $0.choose(title, in: $0.rowMenu(row)) }
    }
  }
  @Suite("Sidebar UI: sort, families, dialogs, menus & projects", .serialized) @MainActor
  struct SidebarFamiliesAndMenusTests {
    private static let work = proj("work", "Work", ["w1", "w2", "w3"])
    private static let home = proj("home", "Home", ["h1"])
    private static let team = SessionFamilyInfo(
      id: "team", representativeID: "lead", representativeTitle: "Team lead")
    private static var lead: SessionSummary {
      Fam.member("lead", "Team lead", updatedAt: 400, family: team)
    }
    private static var helper: SessionSummary {
      Fam.member("helper", "Helper", updatedAt: 800, family: team)
    }
    private func withSidebar(
      _ spy: SidebarSpy, actions: SActs? = nil, width: CGFloat = 320, height: CGFloat = 800,
      in env: Ctx = .init(), _ body: (Win) async throws -> Void
    ) async throws {
      try await withWindow(
        SidebarHarness(spy: spy, actions: actions, in: env), width: width, height: height, body)
    }
    private func bulkBar(_ items: [SessionSummary], _ spy: SidebarSpy) -> NSView {
      BulkActionBar(
        selected: items, state: spy.state, actions: spy.actions, exit: { spy.calls.append("exit") },
        clear: { spy.calls.append("clear") },
        confirmDelete: { spy.calls.append("confirm \($0.map(\.id).joined(separator: ","))") }
      ).bar.makeView()
    }
    private func groupSortSpy(_ edit: (inout SSt) -> Void = { _ in }) -> SidebarSpy {
      var state = side(
        [
          ("p1", "Cherry", true), ("p2", "Apple", true), ("p3", "Banana", true),
          ("w1", "Walnut", false), ("w2", "Almond", false), ("w3", "Pecan", false),
          ("h1", "Hazel", false), ("loose", "Loose", false),
        ].map { sum($0.0, $0.1, pinned: $0.2) })
      state.projects = [Self.work, Self.home]
      _ = (edit(&state), stdDefs.set("work", forKey: Nav.expandedProjectsKey))
      return SidebarSpy(state)
    }
    @Test func groupSortUIAndDrag() async throws {
      let dropSpy = groupSortSpy()
      let handler = DropH(state: dropSpy.state, actions: dropSpy.actions)
      let workMove = try req(handler.move(in: .project("work")))
      chk(
        handler.drop(.session("p3"), on: .pinSlot("p1")),
        handler.drop(.session("w3"), on: .projectSlot(Self.work, "w1")),
        !handler.drop(.session("w1"), on: .projectSlot(Self.work, "w1")),
        handler.drop(.session("loose"), on: .pinSlot("p2")),
        handler.drop(.session("h1"), on: .projectSlot(Self.work, "w1")),
        dropSpy.calls == [
          "order pinned p3,p1,p2", "order project:work w3,w1,w2",
          "drop loose pin(slotOf: Optional(\"p2\"))",
          "drop h1 \(SidebarDropAction.move(to: Self.work, unpin: false))",
        ], workMove.rows().map(\.id) == ["w1", "w2", "w3"],
        handler.move(in: .project("home")) == nil)
      let pinKey = SGrp.pinned.key
      let (workKey, homeKey) = (SGrp.project("work").key, SGrp.project("home").key)
      let spy = groupSortSpy {
        $0.groupSorts = SessionGroupSorts(
          chosen: [pinKey: .custom, workKey: .custom, homeKey: .name],
          customOrder: [workKey: ["w3", "w1", "w2"]])
      }
      func asked() -> [String] { spy.take().filter { !$0.hasPrefix("load project") } }
      try await withSidebar(spy, height: 900) { win in
        let titles = ["Cherry", "Apple", "Banana", "Walnut", "Almond", "Pecan"]
        let list = try req(win.list)
        @MainActor func shown() throws -> [String?] {
          try [6, 7, 8, 11, 12, 13].map {
            try win.shownText(under: req(list.rowView(atRow: $0, makeIfNecessary: false))).first(
              where: titles.contains)
          }
        }
        let pinMenu = try win.openMenu(
          req(
            win.views(MacSidebarHeadingButton.self).first {
              $0.axID == "sidebar-sort-pinned" && list.row(for: $0) == 5
            }))
        let checksOK = GSort.allCases.allSatisfy {
          pinMenu.item(named: $0.title)?.state == ($0 == .custom ? .on : .off)
        }
        try await win.drive(
          .exp(try shown() == ["Cherry", "Apple", "Banana", "Pecan", "Walnut", "Almond"]),
          .chs(GSort.name.title, pinMenu), .exp(checksOK && asked() == ["sort pinned name"]),
          .act {
            let sorts = try req($0.rowMenu(10).item(named: "Sort sessions by")?.submenu)
            chk(sorts.item(named: GSort.custom.title)?.state == .on)
            try $0.choose(GSort.recent.title, in: sorts)
          }, .exp(asked() == ["sort project:work recent"]),
          .act {
            let rowMenu = try $0.rowMenu(6)
            let reorder = try req(rowMenu.item(named: "Reorder")?.submenu)
            _ = (rowMenu.update(), reorder.update())
            chk(reorder.item(named: PMod.upOne.title)?.isEnabled == false)
            try $0.choose(PMod.downOne.title, in: reorder)
          }, .exp(asked() == ["order pinned p2,p1,p3"]),
          .exp(try win.rowMenu(16).item(named: "Reorder") == nil),
          .act {
            for (sid, row) in [("p3", 6), ("w2", 11)] {
              try await $0.drop(Drag.session(sid).payload, at: $0.center(ofRow: row))
            }
          }, .exp(asked() == ["order pinned p3,p1,p2", "order project:work w2,w1,w3"]),
          .run { spy.state.groupSorts.chosen = [pinKey: .name, workKey: .name] }, .tick,
          .exp(try shown() == ["Apple", "Banana", "Cherry", "Almond", "Pecan", "Walnut"]),
          .list("toggle-selection-mode"),
          .exp(
            !win.views(MacSidebarHeadingButton.self).contains { $0.axID == "sidebar-sort-pinned" }))
      }
    }
    @Test func nestsDragsAndMenus() throws {
      func nestActs(_ spy: SidebarSpy, canJoin: Bool, search: Bool = false) -> SActs {
        var acts = spy.actions
        acts.sessions.moveToNest = { spy.calls.append("nest \($0.id) \($1?.id ?? "none")") }
        acts.sessions.canJoinNests = canJoin
        if search { acts.sessions.searchNests = { spy.calls.append("search \($0.id)") } }
        return acts
      }
      let theirs = sum("theirs", "Theirs", family: SessionFamilyInfo(id: "theirs"))
      var nestSt = Fam.state([Self.lead, Self.helper, Fam.solo, theirs])
      nestSt.rowInfo = ["theirs": RowInf(isShared: true)]
      let dragSpy = SidebarSpy(nestSt)
      let handler = DropH(state: nestSt, actions: nestActs(dragSpy, canJoin: true))
      chk(
        handler.rowDrag(Self.lead, movesWithFamily: false).joinsNest,
        handler.rowDrag(theirs, movesWithFamily: true).payload == nil,
        handler.drop(.session("solo"), on: .nest(Self.lead)),
        !handler.drop(.session("helper"), on: .nest(Self.lead)),
        handler.drop(.session("helper"), on: .leaveNest),
        handler.rowDrop(.session("helper"), on: Fam.solo, zone: .row, target: .sessions),
        handler.rowDrop(.session("solo"), on: Self.lead, zone: .nest, target: .sessions),
        dragSpy.calls == [
          "nest solo lead", "nest helper none", "nest helper none", "nest solo lead",
        ],
        !DropH(state: nestSt, actions: nestActs(dragSpy, canJoin: false)).drop(
          .session("solo"), on: .nest(Self.lead)))
      try withSlot(width: 300, height: 700) { win in
        for canJoin in [true, false] {
          let spy = SidebarSpy(
            Fam.state([Fam.coordinator, Fam.implementation, Self.lead, Self.helper, Fam.solo]))
          win.show(SidebarHarness(spy: spy, actions: nestActs(spy, canJoin: canJoin, search: true)))
          let list = try req(win.list)
          @MainActor func findNests(_ pred: (NSMenu) -> Bool) throws -> NSMenu {
            for row in 0..<list.numberOfRows {
              if let nests = try win.menu(ofRow: row)?.item(named: "Move session")?.submenu?.item(
                named: "Nests")?.submenu, pred(nests)
              {
                return nests
              }
            }
            throw OffscreenWindowError.notFound("nests menu")
          }
          if canJoin {
            let soloMenu = try findNests { $0.item(named: "Remove from nest") == nil }
            try win.choose("Team lead", in: soloMenu)
            try win.choose("Search Nests…", in: soloMenu)
            let nested = try findNests { $0.item(named: "Coordinator") != nil }
            try win.choose("Remove from nest", in: nested)
            chk(nested.item(named: "Team lead") == nil)
            chk(spy.calls.prefix(2) == ["nest solo lead", "search solo"])
            chk(["nest lead none", "nest helper none"].contains(spy.calls.last ?? ""))
          } else {
            let leave = try findNests { $0.item(named: "Remove from nest") != nil }
            try win.choose("Remove from nest", in: leave)
            chk(
              leave.item(named: "Coordinator") == nil, leave.item(named: "Search Nests…") == nil,
              spy.calls.last?.hasSuffix(" none") == true)
          }
        }
      }
    }
    @Test func familyChevronsScopesAndAutomationFolder() async throws {
      var (famSt, scopedSt) = (Fam.state(), Fam.state())
      var autoFolder = proj("runs", "Omnigent Automation", ["solo"])
      famSt.projects = [proj("home", "Home")]
      scopedSt.projects = [proj("work", "Work", ["impl", "coord", "review"])]
      autoFolder.isPlaceholder = true
      let (famSpy, scopedSpy) = (SidebarSpy(famSt), SidebarSpy(scopedSt))
      let (autoSpy, bulkSpy) = (SidebarSpy(Fam.state()), SidebarSpy(famSt))
      (famSpy.selection, autoSpy.state.projects, autoSpy.selection) = (
        .session("coord"), [autoFolder], .session("coord")
      )
      let autoDefs = try makeDefs("sidebar-auto")
      try await withSlot(SidebarHarness(spy: famSpy), width: 320, height: 850) { win in
        let tbl = try req(win.list as? MacSidebarListView)
        let expanded = tbl.numberOfRows
        try await win.drive(
          .list("session-family-toggle-coord"), .wait,
          .exp(tbl.numberOfRows == expanded - 2 && famSpy.selection == .session("coord")),
          .list("session-family-toggle-coord"), .wait, .exp(tbl.numberOfRows == expanded))
        let (headFrm, memFrm, folder) = try win.withAccessibilityTree {
          (
            try win.listElementFrame("session-row-coord"),
            try win.listElementFrame("session-row-impl"),
            try win.listElementFrame("sidebar-project-home")
          )
        }
        let headMenu = try req(win.contextMenu(at: headFrm.center))
        let memMenu = try req(win.contextMenu(at: memFrm.center))
        chk(headMenu.titles.contains("Pin"), headMenu.titles.contains("Add to project"))
        chk(!memMenu.titles.contains("Pin"), !memMenu.titles.contains("Add to project"))
        try await win.drop(Drag.session("impl").payload, at: folder.center)
        let ignImpl = famSpy.calls.isEmpty
        try await win.drop(Drag.session("coord").payload, at: folder.center)
        try await win.drive(
          .exp(
            ignImpl
              && famSpy.calls == [
                "drop coord \(SidebarDropAction.move(to: famSt.projects[0], unpin: false))"
              ]), .run { stdDefs.set("work", forKey: Nav.expandedProjectsKey) },
          .show(SidebarHarness(spy: scopedSpy)), .list("session-family-toggle-coord"), .wait,
          .exp(
            scopedSpy.state.collapsedFamilies == [
              SidebarFamilyScope.project("work").key(family: "coord")
            ]), .see(["Coordinator", "Solo"], hidden: ["Implementation"]),
          .showA(SidebarHarness(spy: autoSpy, in: ctx(\.settingsDefaults, autoDefs))))
        let coord = try req(
          (win.list as? MacSidebarListView)?.delegate as? MacSidebarTable.Coordinator)
        try await win.drive(
          .run {
            autoSpy.state.list.sessions.append(sum("new-run", "New run"))
            autoSpy.state.projects[0].sessionIds.append("new-run")
          }, .wait, .exp(!coord.outline.destinations.contains(.session("new-run"))),
          .btnID("sidebar-project-toggle-runs"), .wait,
          .exp(
            coord.outline.destinations.contains(.session("new-run"))
              && autoSpy.selection == .session("coord")), .resz(320, 60),
          .show(bulkBar([Fam.implementation], bulkSpy)),
          .exp(try !win.barBtn("bulk-move-to-project").isEnabled),
          .show(bulkBar([Fam.coordinator, Fam.implementation, Fam.solo], bulkSpy)),
          .act { try $0.choose("Home", in: $0.openMenu($0.barBtn("bulk-move-to-project"))) },
          bulkSpy.got(["move many coord,impl,solo home", "exit"]))
      }
    }
    @Test func bulkUndoAccountAndSearchBars() async throws {
      let (one, two) = (sum("one", "One"), sum("two", "Two"))
      let done = sum("done", "Done", archived: true)
      var (mutedOne, mutedTwo, unreadSt, sharedSt) = (one, two, Fix.state, Fix.state)
      (mutedOne.isMuted, mutedTwo.isMuted, unreadSt.list.unreadIds) = (true, true, ["one"])
      sharedSt.rowInfo = ["two": RowInf(isShared: true)]
      sharedSt.projects = [proj("p", "Work")]
      let (spy, unreadSpy, mutedSpy) = (
        SidebarSpy(Fix.state), SidebarSpy(unreadSt), SidebarSpy(Fix.state)
      )
      let (sharedSpy, accSpy) = (SidebarSpy(sharedSt), SidebarSpy(Fix.state))
      accSpy.state.account = SignedInAccount(
        baseUrl: "https://omnigent.example.com", serverName: "Example Agents", userId: "ada",
        accountId: "a1", mode: .oidc)
      let searchText = nval("")
      func undoBar(_ bnr: UndoBanner) -> NSView {
        UndoBar(banner: bnr, actions: spy.actions).bar.makeView()
      }
      try await withSlot(bulkBar([one, two], spy), width: 320, height: 90) { win in
        try await win.drive(
          .exp(win.barBtns.count == 4), .has("2 selected"), .bar("bulk-exit", "bulk-archive"),
          spy.got(["exit", "archive many one,two true", "clear"]), .show(bulkBar([done], spy)),
          .bar("bulk-unarchive"), spy.got(["archive many done false", "clear"]),
          .show(bulkBar([one, two], unreadSpy)), .bar("bulk-mark-read"),
          unreadSpy.got(["unread one false", "exit"]), .show(bulkBar([mutedOne, two], mutedSpy)),
          .bar("bulk-mark-unread"), mutedSpy.got(["unread two true", "exit"]),
          .show(bulkBar([mutedOne, mutedTwo], mutedSpy)),
          .exp(try !win.barBtn("bulk-mark-unread").isEnabled),
          .show(bulkBar([one, two], sharedSpy)),
          .exp(try win.barBtn("bulk-delete").axLbl == "Delete 1"), .bar("bulk-delete"),
          .act { try $0.choose("Work", in: $0.openMenu($0.barBtn("bulk-move-to-project"))) },
          sharedSpy.got(["confirm one", "move many one p", "exit"]),
          .show(
            undoBar(UndoBanner(id: "u", kind: .archived(count: 1), note: "Keeps the worktree"))),
          .has("Keeps the worktree"), .bar("undo-view-archived", "undo-action", "undo-dismiss"),
          spy.got(["view archived", "undo u", "dismiss undo"]), .key(6, "z", .command),
          .show(undoBar(UndoBanner(id: "u", kind: .pinned))), spy.got(["undo u"]),
          .exp(win.barBtns.count == 2), .show(SidebarSearchBox(text: searchText).makeView()),
          .act {
            let box = try $0.firstSearch()
            _ = (try $0.click(box), try $0.type("zeta"))
            chk(box.placeholderString == "Search sessions", searchText.value == "zeta")
            let cell = try req(box.cell as? NSSearchFieldCell)
            try $0.click(
              box.convert(cell.cancelButtonRect(forBounds: box.bounds), to: $0.host).center)
            chk(searchText.value.isEmpty, box.stringValue.isEmpty)
          }, .resz(300, 600), .show(SidebarHarness(spy: accSpy)), .has("ada", "Example Agents"),
          .act {
            let menu = try $0.openMenu(req($0.controlFrames.last).center)
            chk(menu.items.map(\.title).contains("Signed in as ada"))
            try $0.choose("Sign Out", in: menu)
          }, accSpy.got(["sign out"]))
      }
    }
    @Test func filterAutoloadScrollPagingAndDisclosureRestart() async throws {
      var emptyRun = side()
      var scrollSt = side(
        (0..<80).map { sum("s\($0)", "Session \($0)", updatedAt: Int64(1_000 - $0)) })
      (emptyRun.quickFilter, emptyRun.display.groupBy) = (.running, .harness)
      (emptyRun.paging.hasMore, emptyRun.paging.loadedCount) = (true, 50)
      (scrollSt.paging.hasMore, scrollSt.paging.loadedCount) = (true, 80)
      let (pageSpy, sAllSpy) = (SidebarSpy(emptyRun), SidebarSpy(side()))
      let (scrollSpy, presenter) = (SidebarSpy(scrollSt), PalettePresenter())
      var searched: [String] = []
      (sAllSpy.search, presenter.open) = ("old message", { searched.append($0) })
      try await withSlot(SidebarHarness(spy: pageSpy), width: 360, height: 740) { win in
        try await win.drive(
          .wait, .has("No loaded sessions are running"), .exp(pageSpy.calls == ["load more"]),
          .run { pageSpy.state.paging.isLoading = true }, .wait,
          .run {
            (pageSpy.state.paging.isLoading, pageSpy.state.paging.loadedCount) = (false, 100)
          }, .wait, .exp(pageSpy.calls == ["load more", "load more"]),
          .show(
            SidebarHarness(
              spy: sAllSpy,
              in: ctx(\.openCommandPalette, OpenCommandPaletteAction(presenter: presenter)))),
          .list("sidebar-search-all"),
          .exp(searched == ["old message"] && sAllSpy.selection == nil), .resz(300, 580),
          .showA(SidebarHarness(spy: scrollSpy)))
        let tbl = try req(win.list as? MacSidebarListView)
        let coord = try req(tbl.delegate as? MacSidebarTable.Coordinator)
        let footer = try req(coord.outline.ids.firstIndex(of: .paging))
        _ = (chk(scrollSpy.calls.isEmpty), tbl.scrollRowToVisible(footer))
        chk(await win.waitUntil { scrollSpy.calls == ["load more"] })
        try win.selectRow(req(coord.outline.destinations.firstIndex(of: .session("s77"))))
        let anchor = coord.outline.ids[tbl.rows(in: tbl.visibleRect).location]
        scrollSpy.state.list.sessions += (0..<20).map {
          sum("older\($0)", "Older \($0)", updatedAt: Int64(100 - $0))
        }
        scrollSpy.state.paging.loadedCount += 20
        let shifted = await win.waitUntil {
          coord.outline.ids.lastIndex(of: .paging) == footer + 20
        }
        chk(shifted, coord.outline.ids[tbl.rows(in: tbl.visibleRect).location] == anchor)
        chk(coord.outline.destinations[tbl.selectedRow] == .session("s77"))
        try await withDefs("disc") { defs in
          let account = "https://example.test\nviewer"
          var (disc, autoProj, emptyAcc) = (Fix.state, proj("runs", "Automation", ["beta"]), side())
          autoProj.isPlaceholder = true
          (disc.disclosureAccount, disc.grids, disc.projects, emptyAcc.disclosureAccount) = (
            account, [.init(id: "grid", title: "Grid")], [autoProj], account
          )
          let (env, restSpy) = (ctx(\.settingsDefaults, defs), SidebarSpy(emptyAcc))
          try await win.drive(
            .resz(320, 850), .show(SidebarHarness(spy: SidebarSpy(disc), in: env)))
          for id in [
            "sidebar-project-toggle-runs", "sidebar-disclosure-Pinned", "sidebar-disclosure-Grids",
          ] { try await win.drive(.act { try $0.button(id).performClick(nil) }, .wait) }
          win.show(SidebarHarness(spy: restSpy, in: env))
          let rCoord = try req(win.list?.delegate as? MacSidebarTable.Coordinator)
          try await win.drive(
            .run { restSpy.state = disc }, .wait,
            .exp(
              rCoord.outline.destinations.contains(.session("beta"))
                && !rCoord.outline.destinations.contains(.session("pinned"))
                && !rCoord.outline.destinations.contains(.grid("grid"))),
            .run { restSpy.state.disclosureAccount = "https://example.test\nother" }, .wait,
            .exp(
              !rCoord.outline.destinations.contains(.session("beta"))
                && rCoord.outline.destinations.contains(.session("pinned"))))
        }
      }
      try withDefs("disc-legacy") { defs in
        defs.set("Pinned\nProjects", forKey: Nav.collapsedSectionsKey)
        defs.set("one", forKey: Nav.expandedProjectsKey)
        ProjectShowAll.set("one", true, in: defs)
        for acc in ["a", "b", "a"] { Nav.adoptLegacyDisclosures(for: acc, defaults: defs) }
        var legSt = Fix.state
        legSt.disclosureAccount = "a"
        let legOK =
          Nav.expandedProjects(account: "a", defaults: defs) == ["one"]
          && ProjectShowAll.shows("one", account: "a", in: defs)
          && !ProjectShowAll.shows("one", account: "b", in: defs)
          && Nav.pinnedIDs(legSt, defaults: defs).isEmpty
        legSt.projects = [proj("two", "Work", ["beta"])]
        _ = Nav.reveal("beta", in: legSt, defaults: defs)
        chk(legOK, Nav.sessionIDs(legSt, defaults: defs).contains("beta"))
      }
    }
    @Test func deleteArchiveDialogsAndRowMenus() async throws {
      let (beta, gamma, dSpy) = (Fix.beta, Fix.gamma, SidebarSpy(Fix.state))
      let delSlot = LiveSlot<([SessionSummary], [String: String])>(([beta], [:])) { pair, env in
        DeleteSessionsSheet(
          sessions: pair.0, branches: pair.1,
          delete: { dSpy.calls.append("delete \($0.sorted().joined(separator: ","))") },
          cancel: { dSpy.calls.append("cancel") }
        ).makeView(in: env)
      }
      try await withWindow(delSlot, width: 480, height: 500) { win in
        try await win.drive(
          .exp(win.controlFrames.count == 2), .ctl(0), .ret, dSpy.got(["cancel", "delete "]),
          .act { delSlot.show(([beta, gamma], ["beta": "b", "gamma": "g"]), on: $0) }, .ctl(0),
          .ret, .exp(dSpy.calls.last == "delete beta,gamma"), .ctl(1), .ret,
          .exp(dSpy.calls.last == "delete gamma"), .ctl(0, 0), .ret,
          .exp(dSpy.calls.last == "delete "))
        let promptSpy = SidebarSpy(Fix.state)
        let archReq = ArchiveWorktreeRequest(sessionIDs: ["a"], worktreeSessionIDs: ["a"])
        for (ans, want) in [
          (ModalResp.alertFirstButtonReturn, [#"choose ["a"] true true"#]),
          (.alertThirdButtonReturn, []),
        ] {
          Side.answer(alert: ans, ticksSuppression: true)
          chk(
            Ctx(view: win.host).archiveWorktreePrompt(.local(archReq)) {
              promptSpy.calls.append("choose \($0.sessionIDs) \($1) \($2)")
            }, promptSpy.take() == want)
        }
        var forkActs = promptSpy.sessionActions
        forkActs.forkUnavailableReason = { _ in "Busy" }
        let forkItem = try req(
          SessionRowMenu(
            session: beta, isUnread: false, isShared: false, pinLimitReached: false, projects: [],
            actions: forkActs, rename: {}, confirmDelete: {}, confirmLeave: {}, confirmStop: {}
          ).nativeMenu(in: .init()).item(named: "Fork"))
        chk(!forkItem.isEnabled, forkItem.subtitle == "Busy")
      }
      var (wtSt, menuSt) = (Fix.state, Fix.state)
      (wtSt.rowInfo, menuSt.list.unreadIds) = (["beta": RowInf(branch: "feature/b")], ["gamma"])
      let (wtSpy, menuSpy) = (SidebarSpy(wtSt), SidebarSpy(menuSt))
      var wtActs = wtSpy.actions
      wtActs.sessions.deleteWithBranch = { wtSpy.calls.append("delete \($0.id) branch \($1)") }
      try await withSlot(SidebarHarness(spy: wtSpy, actions: wtActs), width: 300, height: 800) {
        win in
        let menu = try win.rowMenu(Fix.betaRow)
        try await win.drive(
          .chs("Delete…", menu), .exp(win.sheet != nil), wtSpy.none(), .ctl(1), wtSpy.none(),
          .exp(win.sheet == nil), .chs("Delete…", menu), .ctl(0), .ret,
          wtSpy.got(["delete beta branch true"]), .show(SidebarHarness(spy: menuSpy)),
          .exp(
            try win.rowMenu(Fix.betaRow).titles == [
              "Pin", "Share", "Fork", "Rename…", "Mark as unread", "Add to project", "Archive",
              "Delete…", "Open in New Window", "Open in Split View", "Copy Link", "Copy Session ID",
            ]))
        for (title, row) in [
          ("Pin", Fix.betaRow), ("Unpin", Fix.pinnedRow), ("Archive", Fix.betaRow),
          ("Fork", Fix.betaRow), ("Share", Fix.betaRow), ("Mark as unread", Fix.betaRow),
          ("Mark as read", Fix.gammaRow), ("Open in New Window", Fix.betaRow),
          ("Open in Split View", Fix.betaRow),
        ] { try win.choose(title, in: win.rowMenu(row)) }
        try await win.drive(
          menuSpy.got([
            "pin beta true", "pin pinned false", "archive beta true", "fork beta", "share beta",
            "unread beta true", "unread gamma false", "window beta", "split beta",
          ]), .pickRow("Copy Session ID", Fix.betaRow), .exp(copiedText() == "beta"),
          .pickRow("Copy Link", Fix.betaRow), .exp(copiedText() == "https://example.test/s/beta"))
      }
    }
    @Test func muteConfirmationsArchivedAndProjectFolders() async throws {
      var (muteSt, confSt) = (Fix.state, Fix.state)
      var archSt = side([sum("old", "Old", archived: true)])
      (muteSt.list.sessions[1].isMuted, muteSt.list.sessions[2].isMutedByProject) = (true, true)
      (confSt.pinLimit, confSt.list.sessions[1].canStop) = (1, true)
      confSt.list.sessions[1].automationSourceId = "task_1"
      confSt.rowInfo["gamma"] = RowInf(isShared: true)
      archSt.display.show = .archived
      let (muteSpy, confSpy, archSpy) = (SidebarSpy(muteSt), SidebarSpy(confSt), SidebarSpy(archSt))
      (muteSpy.offersMute, muteSpy.mutedUnseen, confSpy.deletesSourceAutomations) = (
        true, ["beta"], true
      )
      try await withSlot(SidebarHarness(spy: muteSpy), width: 300, height: 700) { win in
        let (bMenu, gMenu) = (try win.rowMenu(Fix.betaRow), try win.rowMenu(Fix.gammaRow))
        _ = (try win.choose("Mark as read", in: bMenu), try win.choose("Unmute", in: bMenu))
        chk(bMenu.item(named: "Unmute") != nil, bMenu.item(named: "Mark as unread") == nil)
        chk(gMenu.item(named: "Muted with project")?.isEnabled == false)
        chk(muteSpy.calls == ["unread beta false", "mute beta false"])
        _ = (Side.reset(), win.show(SidebarHarness(spy: confSpy)))
        let (betaRow, pinMenu, sharedMenu) = (12, try win.rowMenu(12), try win.rowMenu(10))
        chk(
          pinMenu.item(named: "Pin")?.isEnabled == false,
          ["Delete…", "Share", "Add to project"].allSatisfy { sharedMenu.item(named: $0) == nil })
        let confirms = [
          ("Delete…", betaRow), ("Rename…", betaRow), ("Stop session", betaRow),
          ("Leave session…", 10),
        ]
        for (ans, want) in [
          (ModalResp.alertSecondButtonReturn, [] as [String]),
          (
            .alertFirstButtonReturn,
            ["delete beta", "rename beta Beta", "stop beta", "leave gamma"]
          ),
        ] {
          Side.answer(alert: ans)
          for (title, row) in confirms { try win.choose(title, in: win.rowMenu(row)) }
          if want.isEmpty {
            chk(
              Side.record.alertMessages == [
                "Delete session and automation?", "Rename Session", "Stop session?",
                "Leave this session?",
              ])
          }
          chk(confSpy.calls == want)
        }
        let cell = try req(
          win.list?.view(atColumn: 0, row: betaRow, makeIfNecessary: true) as? MacSidebarSessionCell
        )
        confSpy.state.pinLimit = 2
        let canPin = await win.waitUntil {
          cell.face.accessibilityCustomActions()?.contains { $0.name == "Pin" } == true
        }
        win.show(SidebarHarness(spy: archSpy))
        let archMenu = try win.rowMenu(8)
        try win.choose("Unarchive", in: archMenu)
        chk(
          canPin, archMenu.item(named: "Pin") == nil,
          archMenu.item(named: "Open in Split View") == nil, archSpy.calls == ["archive old false"])
      }
    }
    @Test func projectFolderMenusAndGrids() async throws {
      var projSt = Fix.state
      projSt.projects = [
        SessionProject(id: "p1", name: "Work", sessionIds: ["beta"], icon: "\u{1F680}"),
        proj("p2", "Home"),
      ]
      (projSt.projectSort, projSt.projects[0].isMuted) = (.alphabetical, false)
      let pSpy = SidebarSpy(projSt)
      var (pActs, gridDest) = (pSpy.actions, SidebarGrid(id: "first", title: "First grid"))
      pActs.setProjectMuted = { pSpy.calls.append("mute \($0.id) \($1)") }
      pActs.sessions.gridTargetsForMenu = { [weak pSpy] in
        pSpy?.calls.append("grid targets")
        return [gridDest]
      }
      pActs.sessions.openInGrid = { row, target, _ in pSpy.calls.append("open \(row) \(target)") }
      try await withSidebar(pSpy, actions: pActs, width: 350, height: 820) { win in
        await win.settleTasks()
        let fMenu = try win.rowMenu(8)
        for item in ["Mute project", "New session", "Project settings…"] {
          try win.choose(item, in: fMenu)
        }
        let move = try req(fMenu.item(named: "Move")?.submenu)
        _ = (fMenu.update(), move.update())
        try await win.drive(
          .alr1, .exp(move.item(named: PMod.upOne.title)?.isEnabled == false),
          .chs(PMod.downOne.title, move), .chs("Delete project…", fMenu),
          .exp(
            pSpy.calls == [
              "mute p1 true", "new in p1", "project settings p1", "reorder p2,p1",
              "delete project p1",
            ]))
        let cell = try req(
          win.list?.view(atColumn: 0, row: 8, makeIfNecessary: false) as? MacSidebarProjectCell)
        _ = (cell.mouseEntered(with: NSEvent()), win.settle())
        try win.click(
          req(cell.subviewsOf(NSButton.self).first { $0.axID == "project-new-session" }))
        let hoverHit = pSpy.calls.last == "new in p1"
        let coord = try req(win.list?.delegate as? MacSidebarTable.Coordinator)
        let gRow = try req(coord.outline.ids.firstIndex(of: .session("gamma")))
        let gMenu = try win.rowMenu(gRow)
        let firstGrid = try req(gMenu.item(named: "First grid")?.submenu)
        gridDest = SidebarGrid(id: "second", title: "Second grid")
        let nextMenu = try win.rowMenu(gRow)
        _ = (try win.choose("Home", in: gMenu), firstGrid.performActionForItem(at: 0))
        let rowsBefore = try req(win.list).numberOfRows
        try await win.drive(
          .exp(
            hoverHit && nextMenu.item(named: "First grid") == nil
              && nextMenu.item(named: "Second grid") != nil && pSpy.calls.contains("move gamma p2")
              && pSpy.calls.contains("open gamma first")), .list("sidebar-project-toggle-p1"),
          .exp(settled { win.list?.numberOfRows == rowsBefore + 1 }),
          .list("sidebar-project-toggle-p1"))
      }
    }
    @Test func projectShowAllAndSettingsSheet() async throws {
      let projOne = SessionProject(id: "p1", name: "Work", sessionIds: ["beta"], icon: "\u{1F680}")
      defer { ProjectShowAll.set("p1", false) }
      var (shownCalls, loads, paging) = ([] as [Int], 0, SidebarPaging())
      paging.projectsWithMore = ["p1"]
      let pSessions = (0..<ProjectFolderPaging.pageSize + 2).map { sum("s\($0)", "S\($0)") }
      func makePages() -> ProjectFolderPages {
        ProjectFolderPages(
          project: projOne, sessions: pSessions, paging: paging, shown: nil, selection: nil,
          load: { _ in loads += 1 }, setShown: { shownCalls.append($0) })
      }
      makePages().setShowsAll(true)
      let kept = makePages()
      chk(shownCalls == [ProjectFolderPaging.all], loads == 1, kept.showsAll)
      chk(kept.visibleCount == pSessions.count)
      var loaded = PSSt(projectName: "Work", phase: .loaded)
      loaded.hosts = [.init(id: "mac", title: "My Mac")]
      loaded.agents = [
        .init(id: "a", title: "Agent A"),
        .init(id: "b", title: "Agent B (Needs sign-in)", isDisabled: true),
      ]
      loaded.models = [.init(id: "m", title: "Model M")]
      loaded.efforts = [.init(id: "high", title: "High")]
      (loaded.showsModel, loaded.showsEffort, loaded.hostTakesFolder) = (true, true, true)
      var (saving, full, slot) = (loaded, loaded, ViewSlot(NSView()))
      (saving.isSaving, full.saveError) = (true, "Couldn't save")
      try await withWindow(NSView(), width: 700, height: 700) { win in
        chk(
          Ctx(view: win.host).presentSheet(
            "Project Settings", size: dim(540, 620), showsDone: false
          ) { _ in slot } != nil)
        win.settle()
        @MainActor func showSheet(_ state: PSSt, _ draft: Val<PSDraft>, _ calls: ActionLog) {
          slot.show(
            ProjectSettingsSheet(
              state: state, draft: draft.binding,
              actions: ProjectSettingsActions(save: calls.tap("save"), cancel: calls.tap("cancel"))
            ).makeView(in: .init()), on: win)
        }
        for sheetSt in [
          PSSt(projectName: "Work", phase: .loading),
          .init(projectName: "Work", phase: .failed("boom")), saving,
        ] {
          let log = ActionLog()
          showSheet(sheetSt, Val(PSDraft()), log)
          let enabled = try win.button("project-settings-save", visibleOnly: true).isEnabled
          try win.click(req(win.views(NSButton.self).first { $0.isVis && $0.title == "Cancel" }))
          chk(!enabled, log.entries == ["cancel"])
        }
        let (draft, sLog) = (Val(PSDraft()), ActionLog())
        showSheet(full, draft, sLog)
        let hostMenu = try win.openMenu(win.popUps[0])
        let agentMenu = try win.openMenu(win.popUps[1])
        try await win.drive(
          .has("Couldn't save"), .chs("My Mac", hostMenu), .chs("Agent A", agentMenu),
          .act {
            try $0.choose("Model M", inPopUp: $0.popUps[2])
            try $0.choose("High", inPopUp: $0.popUps[3])
          }, .fldIn("/repo"), .vis("project-settings-worktree"), .wait,
          .act { try $0.click(req($0.fields.last)) }, .type("main"), .vis("project-settings-save"),
          .exp(
            win.popUps.count == 4 && hostMenu.titles == ["No default", "My Mac"]
              && agentMenu.item(named: "Agent B (Needs sign-in)")?.isEnabled == false
              && draft.value.hostID == "mac" && draft.value.agentID == "a"
              && draft.value.model == "m" && draft.value.effort == "high"
              && draft.value.workspace == "/repo" && draft.value.useWorktree
              && draft.value.baseBranch == "main" && sLog.entries == ["save"]))
      }
    }
  }
#endif
