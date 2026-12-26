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
    private func har(_ spy: SidebarSpy, _ acts: SActs? = nil, in env: Ctx = .init()) -> NSView {
      SidebarHarness(spy: spy, actions: acts, in: env)
    }
    private func bulkBar(_ items: [SessionSummary], _ spy: SidebarSpy) -> NSView {
      BulkActionBar(
        selected: items, state: spy.state, actions: spy.actions, exit: { spy.calls.append("exit") },
        clear: { spy.calls.append("clear") },
        confirmDelete: { spy.calls.append("confirm \($0.map(\.id).joined(separator: ","))") }
      ).bar.makeView()
    }
    @Test func groupSortNestsAndDrag() async throws {
      let (pinKey, workKey) = (SGrp.pinned.key, SGrp.project("work").key)
      var state = side(
        [
          ("p1", "Cherry", true), ("p2", "Apple", true), ("p3", "Banana", true),
          ("w1", "Walnut", false), ("w2", "Almond", false), ("w3", "Pecan", false),
        ].map { sum($0.0, $0.1, pinned: $0.2) })
      (state.projects, state.groupSorts) = (
        [Self.work, Self.home],
        SessionGroupSorts(
          chosen: [pinKey: .custom, workKey: .custom], customOrder: [workKey: ["w3", "w1", "w2"]])
      )
      stdDefs.set("work", forKey: Nav.expandedProjectsKey)
      let spy = SidebarSpy(state)
      func asked() -> [String] { spy.take().filter { !$0.hasPrefix("load project") } }
      try await withWindow(har(spy), width: 320, height: 900) { win in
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
        try await win.drive(
          .exp(try shown() == ["Cherry", "Apple", "Banana", "Pecan", "Walnut", "Almond"]),
          .chs(GSort.name.title, pinMenu), .exp(asked() == ["sort pinned name"]),
          .act {
            let sorts = try req($0.rowMenu(10).item(named: "Sort sessions by")?.submenu)
            try $0.choose(GSort.recent.title, in: sorts)
          }, .exp(asked() == ["sort project:work recent"]),
          .act {
            let rowMenu = try $0.rowMenu(6)
            let reorder = try req(rowMenu.item(named: "Reorder")?.submenu)
            _ = (rowMenu.update(), reorder.update())
            try $0.choose(PMod.downOne.title, in: reorder)
          }, .exp(asked() == ["order pinned p2,p1,p3"]),
          .act { try await $0.drop(Drag.session("p3").payload, at: $0.center(ofRow: 6)) },
          .exp(asked() == ["order pinned p3,p1,p2"]),
          .run { spy.state.groupSorts.chosen = [pinKey: .name, workKey: .name] }, .tick,
          .exp(try shown() == ["Apple", "Banana", "Cherry", "Almond", "Pecan", "Walnut"]),
          .list("toggle-selection-mode"),
          .exp(
            !win.views(MacSidebarHeadingButton.self).contains { $0.axID == "sidebar-sort-pinned" }))
      }
      let nestSt = Fam.state([
        Fam.coordinator, Fam.implementation, Self.lead, Self.helper, Fam.solo,
      ])
      let uiSpy = SidebarSpy(nestSt)
      var nestActs = uiSpy.actions
      nestActs.sessions.moveToNest = { uiSpy.calls.append("nest \($0.id) \($1?.id ?? "none")") }
      nestActs.sessions.canJoinNests = true
      nestActs.sessions.searchNests = { uiSpy.calls.append("search \($0.id)") }
      try withWindow(har(uiSpy, nestActs), width: 300, height: 700) { win in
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
        let soloMenu = try findNests { $0.item(named: "Remove from nest") == nil }
        try win.choose("Team lead", in: soloMenu)
        try win.choose("Search Nests…", in: soloMenu)
        try win.choose("Remove from nest", in: findNests { $0.item(named: "Coordinator") != nil })
        chk(
          uiSpy.calls.prefix(2) == ["nest solo lead", "search solo"],
          uiSpy.calls.last?.hasSuffix(" none") == true)
      }
    }
    @Test func familyChevronsBulkUndoAndSearchBars() async throws {
      var (famSt, sharedSt) = (Fam.state(), Fix.state)
      famSt.projects = [proj("home", "Home")]
      (sharedSt.rowInfo, sharedSt.projects) = (["two": RowInf(isShared: true)], [proj("p", "Work")])
      let (famSpy, spy, sharedSpy, accSpy) = (
        SidebarSpy(famSt), SidebarSpy(Fix.state), SidebarSpy(sharedSt), SidebarSpy(Fix.state)
      )
      famSpy.selection = .session("coord")
      accSpy.state.account = SignedInAccount(
        baseUrl: "https://omnigent.example.com", serverName: "Example Agents", userId: "ada",
        accountId: "a1", mode: .oidc)
      let (one, two, searchText) = (sum("one", "One"), sum("two", "Two"), nval(""))
      try await withSlot(har(famSpy), width: 320, height: 850) { win in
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
        chk(
          try req(win.contextMenu(at: headFrm.center)).titles.contains("Pin"),
          try !req(win.contextMenu(at: memFrm.center)).titles.contains("Pin"))
        try await win.drop(Drag.session("impl").payload, at: folder.center)
        let ignImpl = famSpy.calls.isEmpty
        try await win.drop(Drag.session("coord").payload, at: folder.center)
        try await win.drive(
          .exp(
            ignImpl
              && famSpy.calls == [
                "drop coord \(SidebarDropAction.move(to: famSt.projects[0], unpin: false))"
              ]), .resz(320, 90), .show(bulkBar([one, two], spy)), .has("2 selected"),
          .bar("bulk-exit", "bulk-archive"),
          spy.got(["exit", "archive many one,two true", "clear"]),
          .show(bulkBar([one, two], sharedSpy)), .bar("bulk-delete"),
          .act { try $0.choose("Work", in: $0.openMenu($0.barBtn("bulk-move-to-project"))) },
          sharedSpy.got(["confirm one", "move many one p", "exit"]),
          .show(
            UndoBar(
              banner: UndoBanner(id: "u", kind: .archived(count: 1), note: "Keeps the worktree"),
              actions: spy.actions
            ).bar.makeView()), .bar("undo-view-archived", "undo-action", "undo-dismiss"),
          spy.got(["view archived", "undo u", "dismiss undo"]), .key(6, "z", .command),
          spy.got(["undo u"]), .show(SidebarSearchBox(text: searchText).makeView()),
          .act {
            let box = try $0.firstSearch()
            _ = (try $0.click(box), try $0.type("zeta"))
            chk(searchText.value == "zeta")
            let cell = try req(box.cell as? NSSearchFieldCell)
            try $0.click(
              box.convert(cell.cancelButtonRect(forBounds: box.bounds), to: $0.host).center)
            chk(searchText.value.isEmpty)
          }, .resz(300, 600), .show(har(accSpy)), .has("ada", "Example Agents"),
          .act { try $0.choose("Sign Out", in: $0.openMenu(req($0.controlFrames.last).center)) },
          accSpy.got(["sign out"]))
      }
    }
    @Test func filterAutoloadPagingAndDisclosureRestart() async throws {
      var (emptyRun, scrollSt) = (
        side(), side((0..<60).map { sum("s\($0)", "Session \($0)", updatedAt: Int64(1_000 - $0)) })
      )
      (emptyRun.quickFilter, emptyRun.paging.hasMore, scrollSt.paging.hasMore) = (
        .running, true, true
      )
      scrollSt.paging.loadedCount = 60
      let (pageSpy, sAllSpy, scrollSpy, presenter) = (
        SidebarSpy(emptyRun), SidebarSpy(side()), SidebarSpy(scrollSt), PalettePresenter()
      )
      var searched: [String] = []
      (sAllSpy.search, presenter.open) = ("old message", { searched.append($0) })
      try await withSlot(har(pageSpy), width: 360, height: 740) { win in
        try await win.drive(
          .wait, .has("No loaded sessions are running"), .exp(pageSpy.calls == ["load more"]),
          .show(
            har(
              sAllSpy,
              in: ctx(\.openCommandPalette, OpenCommandPaletteAction(presenter: presenter)))),
          .list("sidebar-search-all"), .exp(searched == ["old message"]), .resz(300, 580),
          .showA(har(scrollSpy)))
        let tbl = try req(win.list as? MacSidebarListView)
        let coord = try req(tbl.delegate as? MacSidebarTable.Coordinator)
        let footer = try req(coord.outline.ids.firstIndex(of: .paging))
        _ = (chk(scrollSpy.calls.isEmpty), tbl.scrollRowToVisible(footer))
        chk(await win.waitUntil { scrollSpy.calls == ["load more"] })
        try await withDefaults("disc") { defs in
          let account = "https://example.test\nviewer"
          var (disc, autoProj, emptyAcc) = (Fix.state, proj("runs", "Automation", ["beta"]), side())
          autoProj.isPlaceholder = true
          (disc.disclosureAccount, disc.projects, emptyAcc.disclosureAccount) = (
            account, [autoProj], account
          )
          let (env, restSpy) = (ctx(\.settingsDefaults, defs), SidebarSpy(emptyAcc))
          try await win.drive(.resz(320, 850), .show(har(SidebarSpy(disc), in: env)))
          for id in ["sidebar-project-toggle-runs", "sidebar-disclosure-Pinned"] {
            try await win.drive(.act { try $0.button(id).performClick(nil) }, .wait)
          }
          win.show(har(restSpy, in: env))
          let rCoord = try req(win.list?.delegate as? MacSidebarTable.Coordinator)
          try await win.drive(
            .run { restSpy.state = disc }, .wait,
            .exp(
              rCoord.outline.destinations.contains(.session("beta"))
                && !rCoord.outline.destinations.contains(.session("pinned"))),
            .run { restSpy.state.disclosureAccount = "https://example.test\nother" }, .wait,
            .exp(rCoord.outline.destinations.contains(.session("pinned"))))
        }
      }
    }
    @Test func dialogsRowMenusMuteProjectsAndSettings() async throws {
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
          .ctl(0), .ret, dSpy.got(["cancel", "delete "]),
          .act { delSlot.show(([beta, gamma], ["beta": "b", "gamma": "g"]), on: $0) }, .ctl(0),
          .ret, .exp(dSpy.calls.last == "delete beta,gamma"))
        let promptSpy = SidebarSpy(Fix.state)
        Side.answer(alert: .alertFirstButtonReturn, ticksSuppression: true)
        chk(
          Ctx(view: win.host).archiveWorktreePrompt(
            .local(.init(sessionIDs: ["a"], worktreeSessionIDs: ["a"]))
          ) { promptSpy.calls.append("choose \($0.sessionIDs) \($1) \($2)") },
          promptSpy.take() == [#"choose ["a"] true true"#])
      }
      var (wtSt, muteSt, confSt, projSt) = (Fix.state, Fix.state, Fix.state, Fix.state)
      (wtSt.rowInfo, muteSt.list.sessions[1].isMuted, muteSt.list.sessions[2].isMutedByProject) = (
        ["beta": RowInf(branch: "feature/b")], true, true
      )
      (confSt.pinLimit, confSt.list.sessions[1].canStop, confSt.rowInfo["gamma"]) = (
        1, true, RowInf(isShared: true)
      )
      projSt.projects = [
        SessionProject(id: "p1", name: "Work", sessionIds: ["beta"], icon: "\u{1F680}"),
        proj("p2", "Home"),
      ]
      let (wtSpy, muteSpy, confSpy, pSpy) = (
        SidebarSpy(wtSt), SidebarSpy(muteSt), SidebarSpy(confSt), SidebarSpy(projSt)
      )
      (muteSpy.offersMute, muteSpy.mutedUnseen) = (true, ["beta"])
      var (wtActs, pActs) = (wtSpy.actions, pSpy.actions)
      wtActs.sessions.deleteWithBranch = { wtSpy.calls.append("delete \($0.id) branch \($1)") }
      pActs.setProjectMuted = { pSpy.calls.append("mute \($0.id) \($1)") }
      pActs.sessions.gridTargetsForMenu = { [SidebarGrid(id: "first", title: "First grid")] }
      pActs.sessions.openInGrid = { row, target, _ in pSpy.calls.append("open \(row) \(target)") }
      try await withSlot(har(wtSpy, wtActs), width: 350, height: 820) { win in
        let menu = try win.rowMenu(Fix.betaRow)
        try await win.drive(
          .chs("Delete…", menu), .exp(win.sheet != nil), .ctl(0), .ret,
          wtSpy.got(["delete beta branch true"]), .pickRow("Pin", Fix.betaRow),
          .pickRow("Open in Split View", Fix.betaRow), .pickRow("Copy Link", Fix.betaRow),
          wtSpy.got(["pin beta true", "split beta"]),
          .exp(copiedText() == "https://example.test/s/beta"), .show(har(muteSpy)))
        let (bMenu, gMenu) = (try win.rowMenu(Fix.betaRow), try win.rowMenu(Fix.gammaRow))
        _ = (try win.choose("Mark as read", in: bMenu), try win.choose("Unmute", in: bMenu))
        chk(
          gMenu.item(named: "Muted with project")?.isEnabled == false,
          muteSpy.calls == ["unread beta false", "mute beta false"])
        _ = (Side.reset(), win.show(har(confSpy)))
        Side.answer(alert: .alertFirstButtonReturn)
        for (title, row) in [("Delete…", 12), ("Stop session", 12), ("Leave session…", 10)] {
          try win.choose(title, in: win.rowMenu(row))
        }
        chk(confSpy.calls == ["delete beta", "stop beta", "leave gamma"])
        win.show(har(pSpy, pActs))
        await win.settleTasks()
        let fMenu = try win.rowMenu(8)
        for item in ["Mute project", "New session", "Project settings…"] {
          try win.choose(item, in: fMenu)
        }
        try await win.drive(
          .alr1, .chs("Delete project…", fMenu),
          .exp(
            pSpy.calls == ["mute p1 true", "new in p1", "project settings p1", "delete project p1"])
        )
        let coord = try req(win.list?.delegate as? MacSidebarTable.Coordinator)
        let gMenu2 = try win.rowMenu(try req(coord.outline.ids.firstIndex(of: .session("gamma"))))
        _ = (
          try win.choose("Home", in: gMenu2),
          try req(gMenu2.item(named: "First grid")?.submenu).performActionForItem(at: 0)
        )
        chk(pSpy.calls.contains("move gamma p2"), pSpy.calls.contains("open gamma first"))
      }
      var loaded = PSSt(projectName: "Work", phase: .loaded)
      (loaded.hosts, loaded.agents, loaded.models, loaded.efforts) = (
        [.init(id: "mac", title: "My Mac")], [.init(id: "a", title: "Agent A")],
        [.init(id: "m", title: "Model M")], [.init(id: "high", title: "High")]
      )
      (loaded.showsModel, loaded.showsEffort, loaded.hostTakesFolder) = (true, true, true)
      let (draft, sLog) = (Val(PSDraft()), ActionLog())
      try await withSlot(
        ProjectSettingsSheet(
          state: loaded, draft: draft.binding,
          actions: ProjectSettingsActions(save: sLog.tap("save"), cancel: sLog.tap("cancel"))
        ).makeView(in: .init()), width: 540, height: 620
      ) { win in
        try await win.drive(
          .act {
            try $0.choose("My Mac", inPopUp: $0.popUps[0])
            try $0.choose("Agent A", inPopUp: $0.popUps[1])
            try $0.choose("Model M", inPopUp: $0.popUps[2])
            try $0.choose("High", inPopUp: $0.popUps[3])
          }, .fldIn("/repo"), .vis("project-settings-worktree"), .wait,
          .act { try $0.click(req($0.fields.last)) }, .type("main"), .vis("project-settings-save"),
          .exp(
            draft.value.hostID == "mac" && draft.value.agentID == "a" && draft.value.model == "m"
              && draft.value.effort == "high" && draft.value.workspace == "/repo"
              && draft.value.useWorktree && draft.value.baseBranch == "main"
              && sLog.entries == ["save"]))
      }
    }
  }
#endif
