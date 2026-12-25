import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import Testing

@testable import OmnigentUIComponents
@testable import OmnigentUITestSupport

private typealias DecisionCard = OmnigentUIComponents.DecisionCard
private typealias PalSt = PaletteViewState
private typealias PalRes = PaletteSearchResults
private typealias SessCmds = SessionCommandActions
private typealias TabCmds = TabCommandActions
private typealias SrvCmds = ServerCommandActions
private typealias Keys = AppShortcuts
#if os(macOS)
  import AppKit
  import Observation
  import OmnigentViewTesting
  import OmnigentViewTextReading
#endif
@Suite("Palette & commands rules") @MainActor struct PagesCrossPlatformRulesTests {
  @Test func paletteSearchAndSwitcherRules() throws {
    func entry(_ id: String, _ title: String, keywords: [String] = []) -> PaletteEntry {
      .init(
        id: id, title: title, detail: "", symbol: "bubble.left", keywords: keywords,
        target: .session(id))
    }
    let entries = [
      entry("go", "Go to Settings"), entry("exact", "settings"),
      entry("accent", "Caf\u{E9} Ol\u{E9}"), entry("scattered", "sxextxtxinxgs"),
    ]
    let ranked = PaletteSearch.results(entries, query: "settings").map(\.title)
    let marked = PaletteSearch.highlighted("Caf\u{E9} bar", query: " CAFE ")
    let boldRuns = marked.runs.filter { $0.inlinePresentationIntent == .stronglyEmphasized }.map {
      String(marked[$0.range].characters)
    }
    var row = PaletteEntry(
      id: "palette-row", title: "Fix the parser", symbol: "bubble",
      keywords: ["fix/lexer", "Agent Delta"], target: .session("0a1b2c3d"))
    row.pullRequest = .init(
      number: 42, url: "https://example.org/org/repo/pull/42", repository: "org/repo")
    var state = PalSt(scope: "Server", sessions: [row])
    state.quickPickAvailable = true
    for query in ["Fix lexer", "1b2", "#42", "https://EXAMPLE.org/org/REPO/pull/42/files"] {
      chk(
        PaletteResults.sessionMatches(state, query, .init(), titlesOnly: true).map(\.id) == [
          "palette-row"
        ])
    }
    let idleState = PalSt(
      scope: "S", sessions: (0..<8).map { entry("s\($0)", "Session \($0)") },
      servers: [entry("srv", "Server one")], hasNextRequest: false)
    let cmds = [entry("cmd", "Do session thing")]
    let idle = PaletteResults.sections(
      scope: .all, query: "", commands: cmds, state: idleState, found: .init())
    let found = PalRes(
      titles: [entry("s1", "Session 1"), entry("far", "Far")],
      messages: [entry("far", "Far"), entry("note", "Note")])
    let typed = PaletteResults.sections(
      scope: .all, query: "session", commands: cmds, state: idleState, found: found)
    var bareState = PalSt(scope: "S", sessions: [], servers: [], hasNextRequest: false)
    let bare = PaletteCatalog.entries(state: bareState, commands: SessCmds())
    var (called, sessionCmds): ([String], SessCmds) = ([], SessCmds())
    (sessionCmds.rename, bareState.quickPickAvailable) = ({ called.append("rename") }, true)
    let focusedTargets = PaletteCatalog.entries(state: bareState, commands: sessionCmds).compactMap
    { if case .focusedCommand = $0.target { $0.target } else { nil } }
    FocusedPaletteCommand.perform("rename", in: sessionCmds)
    var switcher = try req(
      RecentSessionsSwitcherState(
        rows: ["a", "b", "c"].map { RecentSessionRow(id: $0, title: $0, agent: "Codex") },
        active: "a", offset: 1))
    var stepped = [switcher.selectedID]
    for _ in 0..<2 { _ = (switcher.step(by: 1), stepped.append(switcher.selectedID)) }
    switcher.keepAvailable(direction: 1) { $0 != "a" }
    chk(
      ranked.first == "settings", ranked.last == "sxextxtxinxgs",
      PaletteSearch.results(entries, query: "cafe").map(\.id) == ["accent"],
      boldRuns == ["Caf\u{E9}"], PaletteResults.sessionMatches(state, "abcd", .init()).isEmpty,
      idle.map(\.title) == ["Sessions", "Actions"],
      idle[0].entries.count == PaletteResults.idleSessionLimit,
      typed.map(\.title) == ["Sessions", "In messages", "Actions"],
      typed[1].entries.map(\.title) == ["Note"],
      !bare.contains { $0.target == .automations || $0.target == .usage },
      Set(bare.filter { !$0.isEnabled }.map(\.id)) == [
        "inspector", "next", "changes", "composer", "terminal",
      ], focusedTargets == [.focusedCommand("rename")], called == ["rename"],
      stepped == ["b", "c", "a"], switcher.selectedID == "b")
  }
  @Test func shortcutsAndCommandRelays() throws {
    let all: [AppShortcut] = [
      Keys.commandPalette, Keys.findSession, Keys.keyboardShortcuts, Keys.goBack, Keys.goForward,
      Keys.previousSession, Keys.nextSession, Keys.send, Keys.sendAlternative, Keys.stopAgent,
      Keys.renameSession, Keys.toggleUnread, Keys.addNestedAgent, Keys.focusComposer,
      Keys.jumpToLatest, Keys.previousMessage, Keys.nextMessage, Keys.dictate, Keys.expandEditor,
      Keys.chooseModel, Keys.cycleModel, Keys.cycleEffort, Keys.toggleViewMode,
      Keys.splitTerminalRight, Keys.splitTerminalDown, Keys.toggleInspector, Keys.rightPanel,
      Keys.toggleSidebar, Keys.toggleSidebarAlias, Keys.searchWorkspace, Keys.newTab, Keys.closeTab,
      Keys.reopenClosedTab, Keys.nextTab, Keys.previousTab, Keys.recentSessions,
      Keys.recentSessionsBack, Keys.showAllTabs, Keys.showTerminal, Keys.newShell, Keys.openBrowser,
      Keys.toggleSplit, Keys.focusLeftPane, Keys.focusRightPane, Keys.previousPane, Keys.nextPane,
      Keys.newSession, Keys.newWindow, Keys.closeWindow, Keys.settings, Keys.reconnect, Keys.find,
      Keys.findNext, Keys.findPrevious, Keys.useSelectionForFind, Keys.undo,
    ]
    let texts =
      (all + (0..<9).map(Keys.selectTab) + (0..<InspectorTab.allCases.count).map(Keys.rightPanelTab)
      + (0..<10).map(Keys.sidebarSession)).map(Keys.text)
    func guide(
      _ title: String, cmdRet: Bool = false, mac: Bool = true, nested: Bool = false,
      split: Bool = false
    ) -> String? {
      ShortcutGuide.groups(
        submitWithCommandReturn: cmdRet, isMac: mac, nestedAgents: nested, terminalSplit: split
      ).flatMap(\.rows).first { $0.title == title }?.keys
    }
    let (sessRelay, tabRelay) = (FocusedActionsRelay<SessCmds>(), FocusedActionsRelay<TabCmds>())
    let (srvRelay, log) = (FocusedActionsRelay<SrvCmds>(), ActionLog())
    _ = sessRelay.publish(.init(send: log.tap("first")))
    try req(sessRelay.publish(.init(send: log.tap("second")))).send?()
    var owned = SessCmds(send: {})
    owned.approveOwnsCommandReturn = true
    _ = sessRelay.publish(owned)
    func tabActs(_ count: Int, back: Bool = true) -> TabCmds {
      var acts = TabCmds(newTab: {}, closeTab: {}, selectTab: log.tap("select"), count: count)
      if back { acts.goBack = log.tap("back") }
      return acts
    }
    _ = tabRelay.publish(tabActs(2))
    let tabPub = try req(tabRelay.publish(tabActs(2)))
    _ = (tabPub.selectTab(3), tabPub.goBack?())
    for cnt in [2, 3] { _ = tabRelay.publish(tabActs(cnt, back: false)) }
    _ = srvRelay.publish(.init(reconnect: log.tap("old")))
    let srvPub = try req(srvRelay.publish(.init(reconnect: log.tap("reconnect"), signOut: {})))
    srvPub.reconnect?()
    let toggle = SidebarToggle()
    var toggled = 0
    (toggle.toggle, _) = ({ toggled += 1 }, toggle())
    chk(Set(texts).count == texts.count, guide("Send message") == "Return")
    chk(guide("Send message", cmdRet: true) == "⌘Return")
    chk(guide("Send message", mac: false) == "⌘Return")
    chk(guide("Add a nested agent to the current session", nested: true) == "⌥⌘A")
    chk(guide("Add a nested agent to the current session") == nil)
    chk(guide("Split terminal right", split: true) == "⌥⇧⌘\\", sessRelay.publications == 2)
    chk(sessRelay.publish(nil) == nil, tabRelay.publications == 3, srvRelay.publications == 2)
    chk(srvPub.signOut != nil, log.entries == ["second", "select 3", "back", "reconnect"])
    chk(SidebarToggle.toggled(.all) == .detailOnly, SidebarToggle.toggled(.detailOnly) == .all)
    chk(toggled == 1)
  }
}
#if os(macOS)
  @Suite("Palette, commands & focus UI", .serialized) @MainActor struct PaletteAndCommandsUITests {
    private func entry(_ id: String, _ title: String) -> PaletteEntry {
      .init(
        id: id, title: title, detail: "detail \(id)", symbol: "bubble.left", target: .session(id))
    }
    @Test func paletteSearchAndNavigation() async throws {
      let baseState = PalSt(
        scope: "Studio", sessions: [entry("a", "Alpha"), entry("b", "Bravo")],
        servers: [
          .init(
            id: "home", title: "Home", detail: "Server", symbol: "server.rack",
            target: .server("home"))
        ], hasNextRequest: false)
      let performed = Val<[PaletteTarget]>([])
      let cmds = PaletteCatalog.entries(state: baseState, commands: SessCmds())
      func palette(
        initialQuery: String = "",
        search: (@MainActor @Sendable (String, Int) async -> PalRes)? = nil
      ) -> NSView {
        CommandPalette(
          state: baseState, commands: cmds, findsSessions: false, initialQuery: initialQuery,
          search: search
        ) { performed.value.append($0) }
      }
      var (searches, prefilledQueries): ([String], [String]) = ([], [])
      var answer = PalRes(titles: [entry("far", "Remote Alpha")])
      answer.hasMore = true
      let gate = AsyncGate()
      defer { gate.open() }
      var failAnswer = PalRes(failure: "Offline")
      let prefRes = PalRes(titles: [], messages: [entry("older", "Archived conversation")])
      try await withSlot(palette(), width: 640, height: 520) { scr in
        try await scr.drive(
          .ret, .down, .ret, .type("inbox"), .ret,
          .exp(performed.value == [.session("a"), .session("b"), .inbox]),
          .run { performed.value = [] }, .show(palette()), .type("Switch server"), .ret,
          .exp(scr.firstTextField?.placeholderString == "Find a server"), .ret,
          .exp(performed.value == [.server("home")]),
          .show(
            palette(search: { query, lim in
              _ = (searches.append("\(query) \(lim)"), await gate.wait())
              return answer
            })), .type(" al"), .sees("Searching\u{2026}"), .run { gate.open() },
          .sees("Remote Alpha"), .exp(searches == ["al 10"]), .btnID("palette-show-more"),
          .til(searches == ["al 10", "al 20"]), .show(palette(search: { _, _ in failAnswer })),
          .type("zzq"), .sees("Offline"),
          .run { failAnswer = PalRes(titles: [self.entry("far", "zzq found")]) },
          .btnID("palette-search-retry"), .sees("zzq found"),
          .show(
            palette(
              initialQuery: "quiet launch",
              search: { q, s in also({ prefilledQueries.append("\(q) \(s)") }, prefRes) })),
          .sees("Archived conversation"), .exp(prefilledQueries == ["quiet launch 10"]))
      }
    }
    @Test func quickPickAndShortcutsSheet() async throws {
      let (performed, srcID, store) = (Val<[PaletteTarget]>([]), UUID(), try makeDefs())
      let isShown = Val(true)
      let choices: @MainActor (String) -> [PaletteEntry] = { sess in
        ["rename", "archive"].map {
          .init(
            id: "action-\($0)", title: $0.capitalized, symbol: "pencil",
            target: .sessionCommand(source: srcID, session: sess, id: $0))
        }
      }
      var archived = entry("b", "Archived work")
      archived.archivedSession = true
      var qpState = PalSt(scope: "Server", sessions: [entry("a", "Alpha"), archived])
      qpState.quickPickAvailable = true
      func makeQP() -> NSView {
        CommandPalette(state: qpState, commands: [], sessionActions: choices) {
          performed.value.append($0)
        }
      }
      try await withSlot(makeQP(), width: 720, height: 620) { scr in
        try await scr.drive(
          .cmdRet, .has("Actions for “Alpha”"), .type("archive"), .ret,
          .exp(performed.value == [.sessionCommand(source: srcID, session: "a", id: "archive")]),
          .run { performed.value = [] }, .show(makeQP()), .type("archive a session"), .ret,
          .see(["Archive which session?"], hidden: ["Archived work"]), .ret,
          .exp(performed.value.isEmpty), .ret,
          .exp(performed.value == [.sessionCommand(source: srcID, session: "a", id: "archive")]),
          .act { win in
            store.set(false, forKey: ComposerPreferences.submitWithCommandReturnKey)
            KeyboardShortcutsSheet(nestedAgents: true, terminalSplit: true, defaults: store)
              .present(in: Ctx(view: win.host)) { isShown.value = false }
          }, .sht(), .has("⇧Return or ⌥Return"),
          .run { store.set(true, forKey: ComposerPreferences.submitWithCommandReturnKey) },
          .exp(try settled { try !scr.shows("⇧Return or ⌥Return") }), .esc, .sht(false),
          .exp(!isShown.value))
      }
    }
    @Observable fileprivate final class ArbModel {
      var state: ConversationViewState
      var composer = ComposerViewState()
      var draft = ""
      @ObservationIgnored var commands: SessCmds?
      init(_ state: ConversationViewState) { self.state = state }
    }
    @Test func recentSessionsSwitcherAndCommandReturnArbitration() async throws {
      var longState = try req(
        RecentSessionsSwitcherState(
          rows: (0..<60).map { .init(id: "row-\($0)", title: "Session \($0)", agent: "Codex") },
          active: nil, offset: -1))
      let longRoot = RecentSessionsSwitcherView(state: longState, select: { _ in }, commit: {})
        .makeView()
      try withSlot(longRoot, width: 500, height: 430) { host in
        let (table, responder) = (try req(host.list), try req(host.responder))
        longState.step(by: 1)
        _ = (
          RecentSessionsSwitcherView(state: longState, select: { _ in }, commit: {}).update(
            longRoot, in: .init()), host.settle()
        )
        let firstBtn = try req(
          table.view(atColumn: 0, row: 0, makeIfNecessary: false) as? RecentSessionButton)
        let listOK =
          table.numberOfRows == 60 && host.responder === responder
          && firstBtn.isAccessibilitySelected() && firstBtn.axLbl == "Session 0, Codex"
        var swState = try req(
          RecentSessionsSwitcherState(
            rows: ["a", "b", "c"].map { .init(id: $0, title: $0, agent: "Codex") }, active: nil,
            offset: 1))
        var (sels, commits): ([String], [String]) = ([], [])
        @MainActor func swView() -> RecentSessionsSwitcherView {
          .init(
            state: swState,
            select: {
              swState.selected = $0
              sels.append(swState.rows[$0].id)
            }, commit: { if let id = swState.selectedID { commits.append(id) } })
        }
        let swRoot = swView().makeView()
        host.show(swRoot)
        let btn = try host.view(RecentSessionButton.self, id: "recent-session-b")
        try btn.hoveredByPointer(true)
        let hoveredOK = sels.last == "b" && commits.isEmpty
        _ = (try host.click(btn), swState.keepAvailable(direction: 1) { $0 != "a" })
        _ = (swView().update(swRoot, in: .init()), host.settle())
        let retained = try host.view(RecentSessionButton.self, id: "recent-session-b")
        chk(listOK, hoveredOK, retained.isAccessibilitySelected(), retained.axPress())
        chk(commits == ["b", "b"])
      }
      let (responses, sent) = (ActionLog(), ActionLog())
      let card = DecisionCard(
        id: "one", carryingSessionId: "session", title: "Approval requested", detail: "Do one",
        kind: .approval)
      let model = ArbModel(.init(header: .init(id: "session", title: "Session"), decisions: [card]))
      let arbActs = ConversationActions(respond: { responses.add("\($0.id):\($1.summary)") })
      let compActs = ComposerActions(send: sent.tap("send"), extras: .init(queueDraft: {}))
      try await withTranscript(width: 900, height: 600) { parent in
        var env = parent
        env.workspaceCommands = { [weak model] in model?.commands = $0?.sessionCommands }
        return ObservedSlot {
          ConversationScreen(
            state: model.state, composer: model.composer,
            draft: ComposerDraft(get: { model.draft }, set: { model.draft = $0 }),
            showsInspector: .constant(false), mode: .constant(.chat), actions: arbActs,
            composerActions: compActs
          ) { _ in NSView() }
        } apply: { view, slot in
          slot.mount({ view.makeView(in: env) }, { view.update($0, in: env) })
        }
      } run: { win in
        try await letTasksRun(win, milliseconds: 200)
        let initApprove =
          model.commands?.approveOwnsCommandReturn == true && model.commands?.send == nil
        _ = try win.pressShortcut(
          keyCode: ComposerKey.returnKey, characters: "\r", modifiers: .command)
        let approved = responses.entries == ["one:Approved"] && sent.entries.isEmpty
        model.draft = "A reply"
        try await letTasksRun(win)
        let draftSend =
          model.commands?.approveOwnsCommandReturn == false && model.commands?.send != nil
        _ = try win.pressShortcut(
          keyCode: ComposerKey.returnKey, characters: "\r", modifiers: .command)
        chk(initApprove, approved, draftSend, sent.entries == ["send"])
        chk(responses.entries == ["one:Approved"])
        for (mutate, wantApprove, wantSend): ((ArbModel) -> Void, Bool, Bool) in [
          ({ $0.composer.delivery = .sending }, false, true),
          ({ $0.composer.delivery = .uncertain(message: "Unclear") }, false, false),
          ({ ($0.composer.delivery, $0.draft) = (.idle, "  ") }, true, false),
          ({ $0.state.decisions = [] }, false, false),
        ] {
          _ = (mutate(model), try await letTasksRun(win))
          chk(model.commands?.approveOwnsCommandReturn == wantApprove)
          chk((model.commands?.send != nil) == wantSend)
        }
      }
    }
    @Test func menuBarCommandGroups() throws {
      let log = ActionLog()
      var session = SessCmds(
        send: log.tap("send"), interrupt: log.tap("stop"), jumpToLatest: log.tap("latest"),
        focusComposer: log.tap("composer"), toggleInspector: log.tap("inspector"),
        previousSession: log.tap("previous"), nextSession: log.tap("next"),
        toggleViewMode: log.tap("view mode"), openChanges: log.tap("changes"))
      (session.rename, session.archive) = (log.tap("rename"), log.tap("archive"))
      var approving = session
      approving.approveOwnsCommandReturn = true
      let palette = PaletteCommandActions(
        openPalette: log.tap("palette"), openShortcuts: log.tap("shortcuts"),
        findSession: log.tap("find"))
      var tabs = TabCmds(
        newTab: log.tap("new tab"), closeTab: log.tap("close"), reopenClosedTab: log.tap("reopen"),
        selectTab: log.tap("select"), selectNextTab: log.tap("next"),
        selectPreviousTab: log.tap("previous"), count: 2)
      (tabs.supportsSplit, tabs.isSplit, tabs.hasNumberedLayout) = (true, true, true)
      (tabs.toggleSplit, tabs.focusPane) = (log.tap("split"), { log.add("focus \($0.rawValue)") })
      let presenter = SettingsScreenPresenter()
      presenter.open = log.tap("settings")
      var srv = SrvCmds(
        reconnect: log.tap("reconnect"), changeServer: log.tap("change"),
        signOut: log.tap("sign out"))
      (srv.newSession, srv.newWindow) = (log.tap("new session"), log.tap("new window"))
      let view = NSView()
      try withWindow(view, width: 200, height: 40) { scr in
        @discardableResult @MainActor func check(
          _ groups: [OmnigentCommands.Group], _ env: Ctx,
          _ checks: [(String, AppShortcut?, String)] = []
        ) throws -> NSMenu {
          view.menu = OmnigentCommands(context: { env }).menu("Items", groups: groups)
          let menu = try req(scr.contextMenu(at: pos(90, 20)))
          for (title, shortcut, expected) in checks {
            let item = try req(menu.item(withTitle: title), "\(title)")
            let key = (shortcut.map { String($0.key.character) } ?? "").lowercased()
            chk(item.isEnabled, item.keyEquivalent.lowercased() == key)
            chk(item.keyEquivalentModifierMask == (shortcut?.modifiers ?? []))
            try scr.choose(title, in: menu)
            #expect(log.take() == [expected], "\(title)")
          }
          return menu
        }
        try check(
          [.conversation], ctx(\.sessionCommands, session),
          [
            ("Send Message", Keys.send, "send"), ("Stop Agent", Keys.stopAgent, "stop"),
            ("Archive Session", Keys.archiveSession, "archive"),
          ])
        try check(
          [.conversation], ctx(\.sessionCommands, approving), [("Send Message", nil, "send")])
        try check(
          [.navigate],
          ctx(\.paletteCommands, palette).setting(\.pageBack, PageBackAction(log.tap("page"))),
          [
            ("Back", Keys.goBack, "page"),
            ("Command Palette\u{2026}", Keys.commandPalette, "palette"),
          ])
        let tabMenu = try check(
          [.tabs, .split], ctx(\.tabCommands, tabs),
          [
            ("Select Tab 2", Keys.selectTab(1), "select 1"),
            ("Select Last Tab", Keys.selectTab(8), "select 8"),
            ("Hide Split View", Keys.toggleSplit, "split"),
          ])
        chk(tabMenu.item(withTitle: "Select Tab 3")?.isEnabled == false)
        try check(
          [.newSession, .reconnect, .server, .settings],
          ctx(\.serverCommands, srv).setting(
            \.openSettingsScreen, OpenSettingsScreenAction(presenter: presenter)),
          [
            ("New Session", Keys.newSession, "new session"),
            ("New Window", Keys.newWindow, "new window"),
            ("Reconnect", Keys.reconnect, "reconnect"), ("Change Server\u{2026}", nil, "change"),
            ("Sign Out of Server", nil, "sign out"),
            ("Settings\u{2026}", Keys.settings, "settings"),
          ])
        let emptyMenu = try check(
          [.newSession, .reconnect, .server, .settings], ctx(\.serverCommands, SrvCmds()))
        chk(emptyMenu.item(withTitle: "Sign Out of Server") != nil)
        chk(emptyMenu.items.filter(\.isEnabled).isEmpty)
        let liveTabs = Val(TabCmds())
        view.menu = OmnigentCommands(
          context: { ctx(\.tabCommands, liveTabs.value) }, closeWindow: log.tap("window")
        ).menu("Items", groups: [.close])
        let closeMenu = try req(scr.contextMenu(at: pos(90, 20)))
        for (nextTabs, want) in [(TabCmds(), "window"), (tabs, "close")] {
          liveTabs.value = nextTabs
          _ = (try scr.choose("Close Tab", in: closeMenu), chk(log.take() == [want]))
        }
      }
    }
    @Test func palettePresentationAndAliases() async throws {
      final class AliasHost: NSView {
        let presentation = PalettePresentation()
        var env = Ctx()
        init(events: ActionLog, tabs: TabCmds, hasSession: Bool) {
          super.init(frame: .zero)
          if hasSession {
            var cmds = SessCmds()
            cmds.toggleInspector = events.tap("toggle inspector")
            env.sessionCommands = cmds
          }
          (env.tabCommands, env.presentationAnchor) = (tabs, self)
          presentation.update(
            context: &env,
            state: {
              PalSt(
                scope: "Studio",
                sessions: [
                  .init(
                    id: "a", title: "Alpha", detail: "", symbol: "bubble.left",
                    target: .session("a"))
                ], servers: [], hasNextRequest: false)
            }, actions: PaletteActions { events.add("perform \($0)") })
        }
        @available(*, unavailable) required init?(coder: NSCoder) { nil }
        override func performKeyEquivalent(with event: NSEvent) -> Bool {
          OmnigentCommands(context: { [weak self] in self?.env }).menu(
            "Tab", groups: [.tabs, .aliases]
          ).performKeyEquivalent(with: event) || super.performKeyEquivalent(with: event)
        }
      }
      func pressAlias(_ scr: Win, _ chars: String, _ ignoring: String, _ flags: Mod) throws {
        scr.window.sendEvent(
          try req(
            NSEvent.keyEvent(
              with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
              windowNumber: scr.window.windowNumber, context: nil, characters: chars,
              charactersIgnoringModifiers: ignoring, isARepeat: false, keyCode: 33)))
        scr.settle(0.02)
      }
      let events = ActionLog()
      var aliasTabs = TabCmds()
      (aliasTabs.focusPane, aliasTabs.selectNextTab, aliasTabs.selectPreviousTab) = (
        events.tap("pane"), events.tap("next tab"), events.tap("previous tab")
      )
      let host = AliasHost(events: events, tabs: aliasTabs, hasSession: true)
      try await withSlot(host, width: 640, height: 560) { scr in
        try await scr.drive(
          .run { host.env.openCommandPalette?() }, .sht(), .ret,
          .exp(settled { events.entries == ["perform session(\"a\")"] } && scr.sheet == nil),
          .run { host.env.openCommandPalette?() }, .sht(), .type("Toggle inspector"), .ret,
          .exp(settled { events.last == "toggle inspector" }),
          .run { host.env.paletteCommands?.findSession() }, .sht(), .esc, .sht(false),
          .run { host.env.paletteCommands?.openShortcuts() },
          .exp(try settled { try scr.shows("Keyboard shortcuts") }), .lastCtl, .sht(false),
          .act { win in
            _ = events.take()
            for (chars, ignoring, flags) in [
              ("\u{201C}", "[", [.command, .option]),
              ("\u{201D}", "{", [.command, .option, .shift]),
              ("\u{2019}", "}", [.command, .option, .shift]), ("}", "}", [.command, .shift]),
              ("{", "{", [.command, .shift]),
            ] as [(String, String, Mod)] { try pressAlias(win, chars, ignoring, flags) }
          },
          events.got([
            "perform toggleSidebar", "pane leading", "pane trailing", "next tab", "previous tab",
          ]), .show(AliasHost(events: events, tabs: TabCmds(), hasSession: false)),
          .act {
            try pressAlias($0, "\u{201D}", "{", [.command, .option, .shift])
            try pressAlias($0, "}", "}", [.command, .shift])
          }, events.none(), .act { try pressAlias($0, "\u{201C}", "[", [.command, .option]) },
          events.got(["perform toggleSidebar"]))
      }
    }
  }
  @Suite("Run workflow sheet UI", .serialized) @MainActor
  struct RunWorkflowSheetUITests {
    @Test func runWorkflowSheetFlow() async throws {
      let sent = Val<[RunWorkflowRequest]>([])
      let source = WorkflowRunSource(
        choices: { _ in
          var choices = RunWorkflowChoices()
          choices.rows = [
            WorkflowRowState(id: "wf_triage", name: "Triage flaky tests", description: "Rerun."),
            WorkflowRowState(id: "wf_review", name: "Review a pull request", description: "Read."),
          ]
          choices.hasAny = true
          return choices
        }, run: { sent.value.append($0) })
      try await withSlot(
        RunWorkflowSheet(source: source, close: {}).makeView(), width: 640, height: 520
      ) { scr in
        try await scr.drive(
          .hit("run-workflow-pick-wf_triage", "run-workflow-run"),
          .exp(
            sent.value == [
              .init(description: "", reviewPlanFirst: false, savedWorkflowID: "wf_triage")
            ]))
      }
    }
  }
#endif
