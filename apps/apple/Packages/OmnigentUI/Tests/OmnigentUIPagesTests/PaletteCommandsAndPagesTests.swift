import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import Testing

@testable import OmnigentUIComponents
@testable import OmnigentUITestSupport

private typealias DecisionCard = OmnigentUIComponents.DecisionCard

#if os(macOS)
  import AppKit
  import Observation
  import OmnigentViewTesting
  import OmnigentViewTextReading
#endif

@Suite("Palette, commands, board & usage rules")
@MainActor struct PagesCrossPlatformRulesTests {
  @Test func paletteSearchAndSwitcherRules() throws {
    func entry(_ id: String, _ title: String, keywords: [String] = []) -> PaletteEntry {
      PaletteEntry(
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
    row.pullRequest = PalettePullRequest(
      number: 42, url: "https://example.org/org/repo/pull/42", repository: "org/repo")
    var state = PaletteViewState(scope: "Server", sessions: [row])
    state.quickPickAvailable = true
    for query in ["Fix lexer", "1b2", "#42", "https://EXAMPLE.org/org/REPO/pull/42/files"] {
      #expect(
        PaletteResults.sessionMatches(state, query, .init(), titlesOnly: true).map(\.id)
          == ["palette-row"])
    }
    let idleState = PaletteViewState(
      scope: "S", sessions: (0..<8).map { entry("s\($0)", "Session \($0)") },
      servers: [entry("srv", "Server one")], hasNextRequest: false)
    let cmds = [entry("cmd", "Do session thing")]
    let idle = PaletteResults.sections(
      scope: .all, query: "", commands: cmds, state: idleState, found: .init())
    let found = PaletteSearchResults(
      titles: [entry("s1", "Session 1"), entry("far", "Far")],
      messages: [entry("far", "Far"), entry("note", "Note")])
    let typed = PaletteResults.sections(
      scope: .all, query: "session", commands: cmds, state: idleState, found: found)
    var bareState = PaletteViewState(scope: "S", sessions: [], servers: [], hasNextRequest: false)
    let bare = PaletteCatalog.entries(state: bareState, commands: SessionCommandActions())
    var (called, sessionCmds): ([String], SessionCommandActions) = ([], SessionCommandActions())
    sessionCmds.rename = { called.append("rename") }
    bareState.quickPickAvailable = true
    let focusedTargets = PaletteCatalog.entries(state: bareState, commands: sessionCmds)
      .compactMap { if case .focusedCommand = $0.target { $0.target } else { nil } }
    FocusedPaletteCommand.perform("rename", in: sessionCmds)
    var switcher = try #require(
      RecentSessionsSwitcherState(
        rows: ["a", "b", "c"].map { RecentSessionRow(id: $0, title: $0, agent: "Codex") },
        active: "a", offset: 1))
    var stepped = [switcher.selectedID]
    for _ in 0..<2 {
      switcher.step(by: 1)
      stepped.append(switcher.selectedID)
    }
    switcher.keepAvailable(direction: 1) { $0 != "a" }
    #expect(
      ranked.first == "settings" && ranked.last == "sxextxtxinxgs"
        && PaletteSearch.results(entries, query: "cafe").map(\.id) == ["accent"]
        && boldRuns == ["Caf\u{E9}"]
        && PaletteResults.sessionMatches(state, "abcd", .init()).isEmpty
        && idle.map(\.title) == ["Sessions", "Actions"]
        && idle[0].entries.count == PaletteResults.idleSessionLimit
        && typed.map(\.title) == ["Sessions", "In messages", "Actions"]
        && typed[1].entries.map(\.title) == ["Note"]
        && !bare.contains { $0.target == .automations || $0.target == .usage }
        && Set(bare.filter { !$0.isEnabled }.map(\.id)) == [
          "inspector", "next", "changes", "composer", "terminal",
        ] && focusedTargets == [.focusedCommand("rename")] && called == ["rename"]
        && stepped == ["b", "c", "a"] && switcher.selectedID == "b")
  }

  @Test func shortcutsAndCommandRelays() throws {
    let all: [AppShortcut] = [
      AppShortcuts.commandPalette, AppShortcuts.findSession, AppShortcuts.keyboardShortcuts,
      AppShortcuts.goBack, AppShortcuts.goForward, AppShortcuts.previousSession,
      AppShortcuts.nextSession, AppShortcuts.send, AppShortcuts.sendAlternative,
      AppShortcuts.stopAgent, AppShortcuts.renameSession, AppShortcuts.toggleUnread,
      AppShortcuts.addNestedAgent, AppShortcuts.focusComposer, AppShortcuts.jumpToLatest,
      AppShortcuts.previousMessage, AppShortcuts.nextMessage, AppShortcuts.dictate,
      AppShortcuts.expandEditor, AppShortcuts.chooseModel, AppShortcuts.cycleModel,
      AppShortcuts.cycleEffort, AppShortcuts.toggleViewMode, AppShortcuts.splitTerminalRight,
      AppShortcuts.splitTerminalDown, AppShortcuts.toggleInspector, AppShortcuts.rightPanel,
      AppShortcuts.toggleSidebar, AppShortcuts.toggleSidebarAlias, AppShortcuts.searchWorkspace,
      AppShortcuts.newTab, AppShortcuts.closeTab, AppShortcuts.reopenClosedTab,
      AppShortcuts.nextTab, AppShortcuts.previousTab, AppShortcuts.recentSessions,
      AppShortcuts.recentSessionsBack, AppShortcuts.showAllTabs, AppShortcuts.showTerminal,
      AppShortcuts.newShell, AppShortcuts.openBrowser, AppShortcuts.toggleSplit,
      AppShortcuts.focusLeftPane, AppShortcuts.focusRightPane, AppShortcuts.previousPane,
      AppShortcuts.nextPane, AppShortcuts.newSession, AppShortcuts.newWindow,
      AppShortcuts.closeWindow, AppShortcuts.settings, AppShortcuts.reconnect, AppShortcuts.find,
      AppShortcuts.findNext, AppShortcuts.findPrevious, AppShortcuts.useSelectionForFind,
      AppShortcuts.undo,
    ]
    let texts =
      (all + (0..<9).map(AppShortcuts.selectTab)
      + (0..<InspectorTab.allCases.count).map(AppShortcuts.rightPanelTab)
      + (0..<10).map(AppShortcuts.sidebarSession)).map(AppShortcuts.text)
    func guide(
      _ title: String, cmdRet: Bool = false, mac: Bool = true, nested: Bool = false,
      split: Bool = false
    ) -> String? {
      ShortcutGuide.groups(
        submitWithCommandReturn: cmdRet, isMac: mac, nestedAgents: nested, terminalSplit: split
      ).flatMap(\.rows).first { $0.title == title }?.keys
    }
    let (sessionRelay, tabRelay, srvRelay, log) = (
      FocusedActionsRelay<SessionCommandActions>(), FocusedActionsRelay<TabCommandActions>(),
      FocusedActionsRelay<ServerCommandActions>(), ActionLog()
    )
    _ = sessionRelay.publish(SessionCommandActions(send: log.tap("first")))
    try #require(sessionRelay.publish(SessionCommandActions(send: log.tap("second")))).send?()
    var owned = SessionCommandActions(send: {})
    owned.approveOwnsCommandReturn = true
    _ = sessionRelay.publish(owned)
    func tabActs(_ count: Int, back: Bool = true) -> TabCommandActions {
      var acts = TabCommandActions(
        newTab: {}, closeTab: {}, selectTab: log.tap("select"), count: count)
      if back { acts.goBack = log.tap("back") }
      return acts
    }
    _ = tabRelay.publish(tabActs(2))
    let tabPub = try #require(tabRelay.publish(tabActs(2)))
    tabPub.selectTab(3)
    tabPub.goBack?()
    _ = tabRelay.publish(tabActs(2, back: false))
    _ = tabRelay.publish(tabActs(3, back: false))
    _ = srvRelay.publish(ServerCommandActions(reconnect: log.tap("old")))
    let srvPub = try #require(
      srvRelay.publish(ServerCommandActions(reconnect: log.tap("reconnect"), signOut: {})))
    srvPub.reconnect?()
    let toggle = SidebarToggle()
    var toggled = 0
    toggle.toggle = { toggled += 1 }
    toggle()
    #expect(
      Set(texts).count == texts.count && guide("Send message") == "Return"
        && guide("Send message", cmdRet: true) == "⌘Return"
        && guide("Send message", mac: false) == "⌘Return"
        && guide("Add a nested agent to the current session", nested: true) == "⌥⌘A"
        && guide("Add a nested agent to the current session") == nil
        && guide("Split terminal right", split: true) == "⌥⇧⌘\\"
        && sessionRelay.publications == 2 && sessionRelay.publish(nil) == nil
        && tabRelay.publications == 3 && srvRelay.publications == 2 && srvPub.signOut != nil
        && log.entries == ["second", "select 3", "back", "reconnect"]
        && SidebarToggle.toggled(.all) == .detailOnly && SidebarToggle.toggled(.detailOnly) == .all
        && toggled == 1)
  }

  @Test func boardAndUsageRules() throws {
    var empty = ProjectBoardViewState(project: PreviewData.boardState.project)
    let emptyLane = empty.openingLane
    empty.columns[3].cards = PreviewData.boardState.columns[3].cards
    var (drops, boardActions): ([String], ProjectBoardActions) = ([], ProjectBoardActions { _ in })
    boardActions.accepts = { ($0 == .unread && $1 == .done) || ($0 == .done && $1 == .unread) }
    boardActions.drop = { drops.append("\($0.id) \($1.rawValue)") }
    var (dragID, targetLane): (String?, ProjectBoardLane?) = ("board_unread", .done)
    func laneDrop(_ lane: ProjectBoardLane) -> ProjectBoardLaneDrop {
      .init(
        lane: lane, state: PreviewData.boardState, actions: boardActions,
        dragging: NativeValue(get: { dragID }, set: { dragID = $0 }),
        targeted: NativeValue(get: { targetLane }, set: { targetLane = $0 }))
    }
    var cols = PreviewData.boardState.columns
    let focusBefore = (
      ProjectBoardFocus.next(from: nil, .below, in: cols),
      ProjectBoardFocus.next(from: "board_approval", .below, in: cols)
    )
    cols[2].cards = []
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
    let timeline = UsageTimeline(
      [
        .init(day: "2026-03-09", costUsd: 7), .init(day: "2026-03-07", costUsd: 1.25),
        .init(day: "2026-03-07", costUsd: 2), .init(day: "2026-03-08", costUsd: .nan),
        .init(day: "not-a-day", costUsd: 10),
      ], calendar: cal)
    func day(_ raw: String) -> String? {
      DailyCost(day: raw, costUsd: 1).day(in: cal).map {
        let parts = cal.dateComponents([.year, .month, .day, .hour], from: $0)
        return "\(parts.year ?? -1)/\(parts.month ?? -1)/\(parts.day ?? -1) \(parts.hour ?? -1)"
      }
    }
    #expect(
      ProjectBoardLane.allCases.map(\.title) == [
        "Draft", "Needs attention", "Working", "Unread", "Done",
      ] && emptyLane == .draft && empty.openingLane == .unread
        && ProjectBoardDrag.cardID(ProjectBoardDrag.payload("s1")) == "s1"
        && ProjectBoardDrag.cardID("https://example.test") == nil
        && laneDrop(.working).card("board_unread") == nil && laneDrop(.done).drop("board_unread")
        && drops == ["board_unread done"] && dragID == nil && targetLane == nil
        && focusBefore == ("board_draft", "board_failed")
        && ProjectBoardFocus.next(from: "board_approval", .right, in: cols) == "board_unread"
        && timeline.days == 3 && timeline.points.map(\.offset) == [0, 2]
        && timeline.value(at: 0)?.cost == 3.25 && timeline.value(at: 0.5) == nil
        && timeline.value(at: 0.99)?.cost == 7 && timeline.value(at: .nan) == nil
        && day("2026-11-04") == "2026/11/4 0" && day("2024-02-29") == "2024/2/29 0"
        && day("2026-02-29") == nil
        && UsageSessionSort([KeyPathComparator(\UsageSessionRow.costUSD, order: .reverse)]) == .cost
        && UsageSessionSort([KeyPathComparator(\UsageSessionRow.updatedAt, order: .reverse)])
          == .recent
    )
  }
}

#if os(macOS)
  @Suite("Palette, commands & focus UI", .serialized)
  @MainActor struct PaletteAndCommandsUITests {
    private func entry(_ id: String, _ title: String) -> PaletteEntry {
      PaletteEntry(
        id: id, title: title, detail: "detail \(id)", symbol: "bubble.left", target: .session(id))
    }

    @Test func paletteSearchAndNavigation() async throws {
      let baseState = PaletteViewState(
        scope: "Studio", sessions: [entry("a", "Alpha"), entry("b", "Bravo")],
        servers: [
          PaletteEntry(
            id: "home", title: "Home", detail: "Server", symbol: "server.rack",
            target: .server("home"))
        ], hasNextRequest: false)
      let performed = EditedValue<[PaletteTarget]>([])
      let cmds = PaletteCatalog.entries(state: baseState, commands: SessionCommandActions())
      func palette(
        initialQuery: String = "",
        search: (@MainActor @Sendable (String, Int) async -> PaletteSearchResults)? = nil
      ) -> NSView {
        CommandPalette(
          state: baseState, commands: cmds, findsSessions: false, initialQuery: initialQuery,
          search: search
        ) { performed.value.append($0) }
      }
      var (searches, prefilledQueries): ([String], [String]) = ([], [])
      var answer = PaletteSearchResults(titles: [entry("far", "Remote Alpha")])
      answer.hasMore = true
      let gate = AsyncGate()
      defer { gate.open() }
      var failAnswer = PaletteSearchResults(failure: "Offline")
      let prefRes = PaletteSearchResults(
        titles: [], messages: [entry("older", "Archived conversation")])
      try await withSlot(palette(), width: 640, height: 520) { screen in
        try screen.pressReturn()
        try screen.pressDown()
        try screen.pressReturn()
        try screen.type("inbox")
        try screen.pressReturn()
        #expect(performed.value == [.session("a"), .session("b"), .inbox])
        performed.value = []
        screen.show(palette())
        try screen.type("Switch server")
        try screen.pressReturn()
        #expect(screen.firstTextField?.placeholderString == "Find a server")
        try screen.pressReturn()
        #expect(performed.value == [.server("home")])
        screen.show(
          palette(search: { query, lim in
            searches.append("\(query) \(lim)")
            await gate.wait()
            return answer
          }))
        try screen.type(" al")
        #expect(try await screen.eventually { try screen.shows("Searching\u{2026}") })
        gate.open()
        let foundAlpha = try await screen.eventually { try screen.shows("Remote Alpha") }
        #expect(foundAlpha && searches == ["al 10"])
        try screen.clickButton(id: "palette-show-more")
        #expect(try await screen.eventually { searches == ["al 10", "al 20"] })
        screen.show(palette(search: { _, _ in failAnswer }))
        try screen.type("zzq")
        #expect(try await screen.eventually { try screen.shows("Offline") })
        failAnswer = PaletteSearchResults(titles: [self.entry("far", "zzq found")])
        try screen.clickButton(id: "palette-search-retry")
        #expect(try await screen.eventually { try screen.shows("zzq found") })
        screen.show(
          palette(
            initialQuery: "quiet launch",
            search: { query, limit in
              prefilledQueries.append("\(query) \(limit)")
              return prefRes
            }))
        let showedArch = try await screen.eventually { try screen.shows("Archived conversation") }
        #expect(showedArch && prefilledQueries == ["quiet launch 10"])
      }
    }

    @Test func quickPickInboxAndShortcutsSheet() async throws {
      let (performed, srcID, store, pageLog, sources) = (
        EditedValue<[PaletteTarget]>([]), UUID(), try makeScratchDefaults(), ActionLog(),
        PagePaletteSources()
      )
      let choices: @MainActor (String) -> [PaletteEntry] = { sess in
        ["rename", "archive"].map {
          PaletteEntry(
            id: "action-\($0)", title: $0.capitalized, symbol: "pencil",
            target: .sessionCommand(source: srcID, session: sess, id: $0))
        }
      }
      var archived = entry("b", "Archived work")
      archived.archivedSession = true
      var qpState = PaletteViewState(scope: "Server", sessions: [entry("a", "Alpha"), archived])
      qpState.quickPickAvailable = true
      let inboxActions = InboxActions(
        open: { _ in }, markRead: { pageLog.record("read \($0.id)") }, reply: { _, _ in },
        respond: { _, _ in })
      let inboxItem = InboxItem(
        id: "item", kind: .unread, sessionId: "s", sessionTitle: "Roadmap", preview: "Done",
        date: .now)
      try await withSlot(
        CommandPalette(state: qpState, commands: [], sessionActions: choices) {
          performed.value.append($0)
        }, width: 720, height: 620
      ) { screen in
        try screen.pressReturn(.command)
        try screen.expectShows("Actions for “Alpha”")
        try screen.type("archive")
        try screen.pressReturn()
        #expect(performed.value == [.sessionCommand(source: srcID, session: "a", id: "archive")])
        performed.value = []
        screen.show(
          CommandPalette(state: qpState, commands: [], sessionActions: choices) {
            performed.value.append($0)
          })
        try screen.type("archive a session")
        try screen.pressReturn()
        try screen.expectShows("Archive which session?", hidden: ["Archived work"])
        try screen.pressReturn()
        #expect(performed.value.isEmpty)
        try screen.pressReturn()
        #expect(performed.value == [.sessionCommand(source: srcID, session: "a", id: "archive")])
        screen.show(
          InboxView(state: InboxViewState(items: [inboxItem]), actions: inboxActions, store: store)
            .makeView(in: NativeViewContext().setting(\.pagePaletteSources, sources)))
        try #require(await screen.waitUntil { !sources.visible.isEmpty })
        let markRead = try #require(
          sources.entries(for: qpState).first { $0.title == "Mark “Roadmap” as read" })
        guard case .pageCommand(let pageSrc, let cmdID) = markRead.target else {
          Issue.record("missing page cmd")
          return
        }
        sources.perform(source: pageSrc, id: cmdID, state: qpState)
        #expect(pageLog.entries == ["read item"])
        store.set(false, forKey: ComposerPreferences.submitWithCommandReturnKey)
        let isShown = EditedValue(true)
        KeyboardShortcutsSheet(nestedAgents: true, terminalSplit: true, defaults: store).present(
          in: NativeViewContext(view: screen.host)
        ) { isShown.value = false }
        try #require(screen.waitSheet())
        try screen.expectShows("⇧Return or ⌥Return")
        store.set(true, forKey: ComposerPreferences.submitWithCommandReturnKey)
        #expect(try MainLoop.settle(until: { try !screen.shows("⇧Return or ⌥Return") }))
        try screen.pressEscape()
        #expect(screen.waitSheet(false) && !isShown.value)
      }
    }

    @Observable fileprivate final class ArbModel {
      var state: ConversationViewState
      var composer = ComposerViewState()
      var draft = ""
      @ObservationIgnored var commands: SessionCommandActions?
      init(_ state: ConversationViewState) { self.state = state }
    }

    @Test func recentSessionsSwitcherAndCommandReturnArbitration() async throws {
      var longState = try #require(
        RecentSessionsSwitcherState(
          rows: (0..<60).map {
            RecentSessionRow(id: "row-\($0)", title: "Session \($0)", agent: "Codex")
          }, active: nil, offset: -1))
      let longRoot = RecentSessionsSwitcherView(state: longState, select: { _ in }, commit: {})
        .makeView()
      try withSlot(longRoot, width: 500, height: 430) { host in
        let (table, responder) = (try #require(host.list), try #require(host.window.firstResponder))
        longState.step(by: 1)
        RecentSessionsSwitcherView(state: longState, select: { _ in }, commit: {}).update(
          longRoot, in: .init())
        host.settle()
        let firstBtn = try #require(
          table.view(atColumn: 0, row: 0, makeIfNecessary: false) as? RecentSessionButton)
        let listOK =
          table.numberOfRows == 60 && host.window.firstResponder === responder
          && firstBtn.isAccessibilitySelected()
          && firstBtn.accessibilityLabel() == "Session 0, Codex"
        var swState = try #require(
          RecentSessionsSwitcherState(
            rows: ["a", "b", "c"].map { RecentSessionRow(id: $0, title: $0, agent: "Codex") },
            active: nil, offset: 1))
        var (sels, commits): ([String], [String]) = ([], [])
        @MainActor func swView() -> RecentSessionsSwitcherView {
          RecentSessionsSwitcherView(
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
        try host.click(btn)
        swState.keepAvailable(direction: 1) { $0 != "a" }
        swView().update(swRoot, in: .init())
        host.settle()
        let retained = try host.view(RecentSessionButton.self, id: "recent-session-b")
        #expect(
          listOK && hoveredOK && retained.isAccessibilitySelected()
            && retained.accessibilityPerformPress() == true && commits == ["b", "b"])
      }
      let (responses, sent) = (ActionLog(), ActionLog())
      let card = DecisionCard(
        id: "one", carryingSessionId: "session", title: "Approval requested", detail: "Do one",
        kind: .approval)
      let model = ArbModel(
        ConversationViewState(
          header: SessionHeader(id: "session", title: "Session"), decisions: [card]))
      let arbActions = ConversationActions(respond: {
        responses.record("\($0.id):\($1.summary)")
      })
      let compActions = ComposerActions(send: sent.tap("send"), extras: .init(queueDraft: {}))
      try await withTranscript(width: 900, height: 600) { parent in
        var ctx = parent
        ctx.workspaceCommands = { [weak model] in model?.commands = $0?.sessionCommands }
        return ObservedSlot {
          ConversationScreen(
            state: model.state, composer: model.composer,
            draft: ComposerDraft(get: { model.draft }, set: { model.draft = $0 }),
            showsInspector: .constant(false), mode: .constant(.chat), actions: arbActions,
            composerActions: compActions
          ) { _ in NSView() }
        } apply: { view, slot in
          slot.mount(make: { view.makeView(in: ctx) }, update: { view.update($0, in: ctx) })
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
        let arbOK =
          initApprove && approved && draftSend && sent.entries == ["send"]
          && responses.entries == ["one:Approved"]
        #expect(arbOK)
        for (mutate, wantApprove, wantSend): ((ArbModel) -> Void, Bool, Bool) in [
          ({ $0.composer.delivery = .sending }, false, true),
          ({ $0.composer.delivery = .uncertain(message: "Unclear") }, false, false),
          ({ ($0.composer.delivery, $0.draft) = (.idle, "  ") }, true, false),
          ({ $0.state.decisions = [] }, false, false),
        ] {
          mutate(model)
          try await letTasksRun(win)
          #expect(
            model.commands?.approveOwnsCommandReturn == wantApprove
              && (model.commands?.send != nil) == wantSend)
        }
      }
    }

    @Test func menuBarCommandGroups() throws {
      let log = ActionLog()
      var session = SessionCommandActions(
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
      var tabs = TabCommandActions(
        newTab: log.tap("new tab"), closeTab: log.tap("close"), reopenClosedTab: log.tap("reopen"),
        selectTab: log.tap("select"), selectNextTab: log.tap("next"),
        selectPreviousTab: log.tap("previous"), count: 2)
      (tabs.supportsSplit, tabs.isSplit, tabs.hasNumberedLayout, tabs.toggleSplit) = (
        true, true, true, log.tap("split")
      )
      tabs.focusPane = { log.record("focus \($0.rawValue)") }
      let presenter = SettingsScreenPresenter()
      presenter.open = log.tap("settings")
      var srv = ServerCommandActions(
        reconnect: log.tap("reconnect"), changeServer: log.tap("change"),
        signOut: log.tap("sign out"))
      (srv.newSession, srv.newWindow) = (log.tap("new session"), log.tap("new window"))
      let view = NSView()
      try withWindow(view, width: 200, height: 40) { screen in
        @discardableResult
        @MainActor func check(
          _ groups: [OmnigentCommands.Group], _ ctx: NativeViewContext,
          _ checks: [(String, AppShortcut?, String)] = []
        ) throws -> NSMenu {
          view.menu = OmnigentCommands(context: { ctx }).menu("Items", groups: groups)
          let menu = try #require(try screen.contextMenu(at: CGPoint(x: 90, y: 20)))
          for (title, shortcut, expected) in checks {
            let item = try #require(menu.item(withTitle: title), "\(title)")
            let key = (shortcut.map { String($0.key.character) } ?? "").lowercased()
            #expect(
              item.isEnabled && item.keyEquivalent.lowercased() == key
                && item.keyEquivalentModifierMask == (shortcut?.modifiers ?? []))
            try screen.choose(title, in: menu)
            #expect(log.take() == [expected], "\(title)")
          }
          return menu
        }
        try check(
          [.conversation], NativeViewContext().setting(\.sessionCommands, session),
          [
            ("Send Message", AppShortcuts.send, "send"),
            ("Stop Agent", AppShortcuts.stopAgent, "stop"),
            ("Archive Session", AppShortcuts.archiveSession, "archive"),
          ])
        try check(
          [.conversation], NativeViewContext().setting(\.sessionCommands, approving),
          [("Send Message", nil, "send")])
        try check(
          [.navigate],
          NativeViewContext().setting(\.paletteCommands, palette)
            .setting(\.pageBack, PageBackAction(log.tap("page"))),
          [
            ("Back", AppShortcuts.goBack, "page"),
            ("Command Palette\u{2026}", AppShortcuts.commandPalette, "palette"),
          ])
        let tabMenu = try check(
          [.tabs, .split], NativeViewContext().setting(\.tabCommands, tabs),
          [
            ("Select Tab 2", AppShortcuts.selectTab(1), "select 1"),
            ("Select Last Tab", AppShortcuts.selectTab(8), "select 8"),
            ("Hide Split View", AppShortcuts.toggleSplit, "split"),
          ])
        #expect(tabMenu.item(withTitle: "Select Tab 3")?.isEnabled == false)
        try check(
          [.newSession, .reconnect, .server, .settings],
          NativeViewContext().setting(\.serverCommands, srv)
            .setting(\.openSettingsScreen, OpenSettingsScreenAction(presenter: presenter)),
          [
            ("New Session", AppShortcuts.newSession, "new session"),
            ("New Window", AppShortcuts.newWindow, "new window"),
            ("Reconnect", AppShortcuts.reconnect, "reconnect"),
            ("Change Server\u{2026}", nil, "change"),
            ("Sign Out of Server", nil, "sign out"),
            ("Settings\u{2026}", AppShortcuts.settings, "settings"),
          ])
        let emptyMenu = try check(
          [.newSession, .reconnect, .server, .settings],
          NativeViewContext().setting(\.serverCommands, ServerCommandActions()))
        #expect(
          emptyMenu.item(withTitle: "Sign Out of Server") != nil
            && emptyMenu.items.filter(\.isEnabled).isEmpty)
        let liveTabs = EditedValue(TabCommandActions())
        view.menu = OmnigentCommands(
          context: { NativeViewContext().setting(\.tabCommands, liveTabs.value) },
          closeWindow: log.tap("window")
        ).menu("Items", groups: [.close])
        let closeMenu = try #require(try screen.contextMenu(at: CGPoint(x: 90, y: 20)))
        for (nextTabs, want) in [(TabCommandActions(), "window"), (tabs, "close")] {
          liveTabs.value = nextTabs
          try screen.choose("Close Tab", in: closeMenu)
          #expect(log.take() == [want])
        }
      }
    }

    @Test func palettePresentationAndAliases() throws {
      final class AliasHost: NSView {
        let presentation = PalettePresentation()
        var ctx = NativeViewContext()
        init(events: ActionLog, tabs: TabCommandActions, hasSession: Bool) {
          super.init(frame: .zero)
          if hasSession {
            var cmds = SessionCommandActions()
            cmds.toggleInspector = events.tap("toggle inspector")
            ctx.sessionCommands = cmds
          }
          (ctx.tabCommands, ctx.presentationAnchor) = (tabs, self)
          presentation.update(
            context: &ctx,
            state: {
              PaletteViewState(
                scope: "Studio",
                sessions: [
                  PaletteEntry(
                    id: "a", title: "Alpha", detail: "", symbol: "bubble.left",
                    target: .session("a"))
                ], servers: [], hasNextRequest: false)
            }, actions: PaletteActions { events.record("perform \($0)") })
        }
        @available(*, unavailable) required init?(coder: NSCoder) { nil }
        override func performKeyEquivalent(with event: NSEvent) -> Bool {
          OmnigentCommands(context: { [weak self] in self?.ctx })
            .menu("Tab", groups: [.tabs, .aliases]).performKeyEquivalent(with: event)
            || super.performKeyEquivalent(with: event)
        }
      }
      func pressAlias(
        _ screen: OffscreenWindow<NSView>, _ chars: String, _ ignoring: String,
        _ flags: NSEvent.ModifierFlags
      ) throws {
        screen.window.sendEvent(
          try #require(
            NSEvent.keyEvent(
              with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
              windowNumber: screen.window.windowNumber, context: nil, characters: chars,
              charactersIgnoringModifiers: ignoring, isARepeat: false, keyCode: 33)))
        screen.settle(0.02)
      }
      let events = ActionLog()
      var aliasTabs = TabCommandActions()
      (aliasTabs.focusPane, aliasTabs.selectNextTab, aliasTabs.selectPreviousTab) = (
        events.tap("pane"), events.tap("next tab"), events.tap("previous tab")
      )
      let host = AliasHost(events: events, tabs: aliasTabs, hasSession: true)
      try withSlot(host, width: 640, height: 560) { screen in
        host.ctx.openCommandPalette?()
        #expect(screen.waitSheet())
        try screen.pressReturn()
        #expect(
          MainLoop.settle(until: { events.entries == ["perform session(\"a\")"] })
            && screen.window.attachedSheet == nil)
        host.ctx.openCommandPalette?()
        #expect(screen.waitSheet())
        try screen.type("Toggle inspector")
        try screen.pressReturn()
        #expect(MainLoop.settle(until: { events.entries.last == "toggle inspector" }))
        host.ctx.paletteCommands?.findSession()
        #expect(screen.waitSheet())
        try screen.pressEscape()
        #expect(screen.waitSheet(false))
        host.ctx.paletteCommands?.openShortcuts()
        #expect(try MainLoop.settle(until: { try screen.shows("Keyboard shortcuts") }))
        try screen.clickLastControl()
        #expect(screen.waitSheet(false))
        _ = events.take()
        for (chars, ignoring, flags) in [
          ("\u{201C}", "[", [.command, .option]), ("\u{201D}", "{", [.command, .option, .shift]),
          ("\u{2019}", "}", [.command, .option, .shift]), ("}", "}", [.command, .shift]),
          ("{", "{", [.command, .shift]),
        ] as [(String, String, NSEvent.ModifierFlags)] {
          try pressAlias(screen, chars, ignoring, flags)
        }
        #expect(
          events.take() == [
            "perform toggleSidebar", "pane leading", "pane trailing", "next tab", "previous tab",
          ])
        screen.show(AliasHost(events: events, tabs: TabCommandActions(), hasSession: false))
        try pressAlias(screen, "\u{201D}", "{", [.command, .option, .shift])
        try pressAlias(screen, "}", "}", [.command, .shift])
        #expect(events.entries.isEmpty)
        try pressAlias(screen, "\u{201C}", "[", [.command, .option])
        #expect(events.entries == ["perform toggleSidebar"])
      }
    }
  }

  @Suite("Project board, workflows & usage UI", .serialized)
  @MainActor struct BoardWorkflowsAndUsageUITests {
    @Test func projectBoardFlows() async throws {
      let (log, sources) = (ActionLog(), PagePaletteSources())
      var actions = ProjectBoardActions(open: log.tap("open"))
      actions.quickView = { log.record("quick \($0 ?? "none")") }
      actions.setUnread = { log.record("unread \($0.id) \($1)") }
      (actions.loadMore, actions.retry, actions.toggleComposer) = (
        log.tap("more"), log.tap("retry"), log.tap("composer")
      )
      actions.sessions = SessionListActions(fork: { log.record("fork \($0.id)") })
      var projActions = SidebarActions(sessions: SessionListActions())
      projActions.openProjectSettings = { log.record("settings \($0.id)") }
      let (boardState, ctx) = (
        EditedValue(PreviewData.boardState),
        NativeViewContext().setting(\.pagePaletteSources, sources)
      )
      let slot = ObservedSlot {
        ProjectBoardView(
          state: boardState.value, actions: actions, projectActions: projActions,
          composer: { NSTextField(labelWithString: "Floating composer") },
          quickView: { NSTextField(labelWithString: "Chat of \($0)") })
      } apply: { view, container in
        container.mount(make: { view.makeView(in: ctx) }, update: { view.update($0, in: ctx) })
      }
      try await withWindow(slot, width: 1_440, height: 820, appearance: .aqua) { shown in
        try shown.expectShows("Fix flaky SSE reconnect test", "2\u{00A0}nested")
        try shown.clickElement("project-board-card-board_unread")
        let cardFrame = try shown.withAccessibilityTree {
          try shown.accessibilityFrame("project-board-card-board_unread")
        }
        try shown.hover(cardFrame.center)
        try shown.clickElement("project-board-peek-board_unread")
        try shown.choose(
          "Mark as read", in: try #require(try shown.contextMenu(at: cardFrame.center)))
        try shown.clickElement("project-board-new-session")
        try shown.clickElement("project-board-settings")
        #expect(
          log.take() == [
            "open board_unread", "quick board_unread", "unread board_unread false", "composer",
            "settings proj_docs",
          ])
        try #require(await shown.waitUntil { !sources.visible.isEmpty })
        var paletteState = PaletteViewState(scope: "Server", sessions: [])
        paletteState.quickPickAvailable = true
        let id = PreviewData.boardState.project.id
        let entry = try #require(
          sources.entries(for: paletteState).first { $0.id.hasSuffix("-settings-\(id)") })
        if case .pageCommand(let pageSrc, let cmdID) = entry.target {
          sources.perform(source: pageSrc, id: cmdID, state: paletteState)
        }
        #expect(log.take() == ["settings \(id)"])
        (boardState.value.quickViewID, boardState.value.isComposerShown, boardState.value.hasMore) =
          ("board_unread", true, true)
        await shown.settleTasks()
        try shown.expectShows("Chat of board_unread", "Floating composer")
        for btn in [
          "project-board-quick-view-open", "project-board-quick-view-close",
          "project-board-load-more",
        ] { try shown.clickElement(btn) }
        #expect(log.take() == ["open board_unread", "quick none", "more"])
        boardState.value.phase = .failed(message: "Server unreachable")
        await shown.settleTasks()
        try shown.clickElement("project-board-retry")
        #expect(log.entries == ["retry"])
      }
    }

    @Test func workflowsFlows() throws {
      let log = ActionLog()
      var (wfActions, detailActions) = (WorkflowsActions(), WorkflowDetailActions())
      (wfActions.search, wfActions.open, wfActions.run, wfActions.clone) = (
        { log.record("search [\($0)]") }, log.tap("open"), log.tap("run"), log.tap("clone")
      )
      (detailActions.run, detailActions.clone, detailActions.editPlan, detailActions.savePlan) = (
        log.tap("run"), log.tap("clone"), log.tap("edit plan"), log.tap("save plan")
      )
      (
        detailActions.chooseProposedDescription, detailActions.openSession,
        detailActions.loadMoreRuns
      ) = (log.tap("proposed"), log.tap("session"), log.tap("more runs"))
      detailActions.runControl = { log.record("control \($0) \($1)") }
      let sent = EditedValue<[RunWorkflowRequest]>([])
      let source = WorkflowRunSource(
        choices: { _ in
          var choices = RunWorkflowChoices()
          choices.rows = PreviewData.workflows.yours.rows.filter { !$0.isDraft }
          choices.hasAny = true
          return choices
        }, run: { sent.value.append($0) })
      try withSlot(
        WorkflowsView(state: PreviewData.workflows, actions: wfActions).makeView(), width: 1_000,
        height: 1_600
      ) { screen in
        try screen.clickElement("workflow-wf_review")
        try screen.replaceText(in: try screen.firstSearch(), with: "tr")
        try screen.choose("Run", inPopUp: try screen.firstPopUp())
        try screen.choose("Clone", inPopUp: try #require(screen.popUps.dropFirst().first))
        let lastTitles = try screen.titles(inPopUp: try #require(screen.popUps.last))
          .filter { !$0.isEmpty }
        let wfHits = log.take()
        #expect(
          lastTitles == ["Run", "Clone"] && wfHits.contains("open wf_review")
            && wfHits.contains("run wf_triage") && wfHits.contains("clone wf_release")
            && WorkflowDeletePrompt.ready(
              id: "wf", name: "Triage", automations: ["Nightly", "Weekly"]
            ).automationsTitle == "This workflow is used by 2 automations")
        screen.show(RunWorkflowSheet(source: source, close: {}).makeView())
        try screen.clickElement("run-workflow-pick-wf_triage")
        try screen.clickElement("run-workflow-run")
        #expect(
          sent.value == [
            RunWorkflowRequest(
              description: "", reviewPlanFirst: false, savedWorkflowID: "wf_triage")
          ])
        @MainActor func showDetail(_ state: WorkflowDetailState) {
          screen.show(
            WorkflowDetailView(state: state, actions: detailActions, planner: nil).makeView(
              in: .init()))
        }
        showDetail(PreviewData.workflowDetail)
        for id in [
          "workflow-detail-run", "workflow-detail-clone", "workflow-run-stop-run_1",
          "workflow-runs-more", "workflow-run-open-run_3",
        ] { try screen.clickElement(id) }
        #expect(
          log.take() == ["run", "clone", "control run_1 stop", "more runs", "session s_done"])
        var prop = PreviewData.workflowDetail
        (prop.proposedDescription, prop.hasUnsavedPlan, prop.canRun) = (
          "Rerun it twice.", true, false
        )
        showDetail(prop)
        for id in [
          "workflow-detail-use-proposed-description", "workflow-save-plan", "workflow-detail-run",
        ] { try screen.clickElement(id) }
        #expect(log.take() == ["proposed true", "save plan"])
        var sharedWF = PreviewData.workflowDetail
        sharedWF.sharedBy = "Ada Lovelace"
        showDetail(sharedWF)
        try screen.clickElement("workflow-detail-edit")
        #expect(log.entries.isEmpty)
        var draftWF = WorkflowDetailState(id: "wf", name: "Release notes", description: "Draft.")
        draftWF.isDraft = true
        showDetail(draftWF)
        try screen.clickElement("workflow-create-plan")
        #expect(log.entries == ["edit plan"])
      }
    }

    @Test func usageFlows() throws {
      func row(_ id: String, cost: Double, age: TimeInterval = 60) -> UsageSessionRow {
        UsageSessionRow(
          id: id, title: "Session \(id)", model: "Opus", harness: "Claude", updatedAt: .now - age,
          costUSD: cost)
      }
      let (log, dates) = (ActionLog(), EditedValue<[Date]>([]))
      var acts = UsageActions(formatCost: { String(describing: $0) })
      acts.setRange = {
        log.record("range \($0.rawValue)")
        dates.value = [$1, $2]
      }
      (acts.openSession, acts.retry) = (log.tap("open"), log.tap("retry"))
      let initial = UsageViewState(
        totalText: "$15.00",
        sessions: [
          row("a", cost: 9, age: 500), row("b", cost: 1, age: 900), row("c", cost: 5, age: 60),
        ])
      let slot = ViewSlot(NSView())
      try withWindow(slot, width: 900, height: 1_100) { screen in
        let usageCtx = NativeViewContext(view: slot).setting(\.locale, Locale(identifier: "en_US"))
        @MainActor func showUsage(_ state: UsageViewState) {
          slot.show(UsageView(state: state, actions: acts).makeView(in: usageCtx), on: screen)
        }
        showUsage(initial)
        let seg = try screen.first(NSSegmentedControl.self)
        for idx in [0, 4] { try screen.click(segment: idx, of: seg) }
        #expect(log.take() == ["range week", "range custom"])
        let pickers = screen.views(NSDatePicker.self).sorted {
          $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX
        }
        try #require(pickers.count == 2)
        try screen.step(pickers[0], element: 2, upward: true)
        #expect(dates.value[0] <= dates.value[1])
        let (table, header) = (try #require(screen.list), try #require(screen.list?.headerView))
        @MainActor func openTop() throws {
          let rect = table.frameOfCell(atColumn: 0, row: 0)
          try screen.click(table.convert(CGPoint(x: rect.minX + 20, y: rect.midY), to: screen.host))
        }
        let costRect = header.headerRect(ofColumn: 4)
        try openTop()
        for _ in 0..<2 {
          try screen.click(header.convert(costRect.center, to: screen.host))
          try openTop()
        }
        let opens = log.take()
        #expect(opens.first == "open c" && Set(opens.dropFirst()) == ["open a", "open b"])
        showUsage(UsageViewState(loadError: "Server down"))
        try screen.clickLastControl()
        #expect(log.take() == ["retry"])
        showUsage(
          UsageViewState(
            totalText: "$1.00",
            daily: [
              .init(day: "2026-11-01", costUsd: .nan), .init(day: "2026-11-02", costUsd: .infinity),
            ], sessions: [row("x", cost: .nan)]))
        try screen.expectShows("Daily cost")
        showUsage(UsageViewState(isLoading: true))
        try screen.expectShows(hidden: ["Total cost"])
        showUsage(UsageViewState())
        try screen.expectShows("0 sessions", "No sessions in this range")
        let (phoneLog, order) = (
          ActionLog(), EditedValue([KeyPathComparator(\UsageSessionRow.updatedAt, order: .reverse)])
        )
        screen.window.setContentSize(NSSize(width: 400, height: 300))
        slot.show(
          UsageDailyChart(
            daily: [
              .init(day: "2026-11-01", costUsd: 3.5), .init(day: "2026-11-02", costUsd: 7.25),
            ], formatCost: { "cost \($0)" }
          ).makeView(in: .init()), on: screen)
        try screen.hover(CGPoint(x: 240, y: 150))
        try screen.expectShows("cost 7.25")
        for canOpen in [true, false] {
          slot.show(
            UsageSessionList(
              sessions: canOpen ? [row("a", cost: 1), row("b", cost: 9)] : [row("a", cost: 1)],
              sortOrder: order.binding, openSession: canOpen ? phoneLog.tap("open") : nil
            ).makeView(), on: screen)
          if canOpen {
            try screen.choose("Cost", inPopUp: try screen.firstPopUp())
            try screen.clickControl(at: 2)
            #expect(UsageSessionSort(order.value) == .cost && phoneLog.entries == ["open b"])
          } else {
            #expect(screen.controlFrames.count == 1)
          }
        }
      }
    }
  }
#endif
