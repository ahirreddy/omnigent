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
  @Test func paletteSearchSwitcherAndRelays() throws {
    func entry(_ id: String, _ title: String) -> PaletteEntry {
      .init(id: id, title: title, detail: "", symbol: "bubble.left", target: .session(id))
    }
    let entries = [
      entry("go", "Go to Settings"), entry("exact", "settings"),
      entry("accent", "Caf\u{E9} Ol\u{E9}"), entry("scattered", "sxextxtxinxgs"),
    ]
    let ranked = PaletteSearch.results(entries, query: "settings").map(\.title)
    let marked = PaletteSearch.highlighted("Caf\u{E9} bar", query: " CAFE ")
    var row = PaletteEntry(
      id: "palette-row", title: "Fix the parser", symbol: "bubble", keywords: ["fix/lexer"],
      target: .session("0a1b2c3d"))
    row.pullRequest = .init(
      number: 42, url: "https://example.org/org/repo/pull/42", repository: "org/repo")
    var state = PalSt(scope: "Server", sessions: [row])
    state.quickPickAvailable = true
    let idleState = PalSt(
      scope: "S", sessions: (0..<8).map { entry("s\($0)", "Session \($0)") },
      servers: [entry("srv", "Server one")], hasNextRequest: false)
    let typed = PaletteResults.sections(
      scope: .all, query: "session", commands: [entry("cmd", "Do")], state: idleState,
      found: PalRes(titles: [entry("s1", "Session 1")], messages: [entry("note", "Note")]))
    var (called, sessionCmds): ([String], SessCmds) = ([], SessCmds())
    sessionCmds.rename = { called.append("rename") }
    FocusedPaletteCommand.perform("rename", in: sessionCmds)
    var switcher = try req(
      RecentSessionsSwitcherState(
        rows: ["a", "b", "c"].map { RecentSessionRow(id: $0, title: $0, agent: "Codex") },
        active: "a", offset: 1))
    switcher.step(by: 1)
    let stepped = switcher.selectedID
    switcher.keepAvailable(direction: 1) { $0 != "c" }
    let keyTexts =
      ((0..<9).map(Keys.selectTab) + [
        Keys.commandPalette, Keys.findSession, Keys.send, Keys.newTab,
      ])
      .map(Keys.text)
    let (sessRelay, tabRelay, srvRelay, log) = (
      FocusedActionsRelay<SessCmds>(), FocusedActionsRelay<TabCmds>(),
      FocusedActionsRelay<SrvCmds>(), ActionLog()
    )
    _ = sessRelay.publish(.init(send: log.tap("first")))
    try req(sessRelay.publish(.init(send: log.tap("second")))).send?()
    try req(
      tabRelay.publish(.init(newTab: {}, closeTab: {}, selectTab: log.tap("select"), count: 2))
    )
    .selectTab(3)
    try req(srvRelay.publish(.init(reconnect: log.tap("reconnect"), signOut: {}))).reconnect?()
    chk(
      ranked.first == "settings", ranked.last == "sxextxtxinxgs",
      PaletteSearch.results(entries, query: "cafe").map(\.id) == ["accent"],
      marked.runs.filter { $0.inlinePresentationIntent == .stronglyEmphasized }.map {
        String(marked[$0.range].characters)
      } == ["Caf\u{E9}"],
      ["Fix lexer", "#42", "https://EXAMPLE.org/org/REPO/pull/42/files"].allSatisfy {
        PaletteResults.sessionMatches(state, $0, .init(), titlesOnly: true).map(\.id) == [
          "palette-row"
        ]
      }, typed.map(\.title) == ["Sessions", "In messages", "Actions"], called == ["rename"],
      stepped == "c", switcher.selectedID == "a", Set(keyTexts).count == keyTexts.count,
      ShortcutGuide.groups(
        submitWithCommandReturn: true, isMac: true, nestedAgents: true, terminalSplit: false
      ).flatMap(\.rows).first { $0.title == "Send message" }?.keys == "⌘Return",
      sessRelay.publications == 1, sessRelay.publish(nil) == nil,
      log.entries == ["second", "select 3", "reconnect"],
      SidebarToggle.toggled(.all) == .detailOnly)
  }
}
#if os(macOS)
  @Suite("Palette, commands, focus & workflow UI", .serialized) @MainActor
  struct PaletteAndCommandsUITests {
    private func entry(_ id: String, _ title: String) -> PaletteEntry {
      .init(
        id: id, title: title, detail: "detail \(id)", symbol: "bubble.left", target: .session(id))
    }
    @Test func paletteSearchQuickPickAndShortcutsSheet() async throws {
      let baseState = PalSt(
        scope: "Studio", sessions: [entry("a", "Alpha"), entry("b", "Bravo")],
        servers: [
          .init(
            id: "home", title: "Home", detail: "Server", symbol: "server.rack",
            target: .server("home"))
        ], hasNextRequest: false)
      let (performed, srcID, store) = (Val<[PaletteTarget]>([]), UUID(), try isolatedDefaults())
      let cmds = PaletteCatalog.entries(state: baseState, commands: SessCmds())
      func palette(search: (@MainActor @Sendable (String, Int) async -> PalRes)? = nil) -> NSView {
        CommandPalette(state: baseState, commands: cmds, findsSessions: false, search: search) {
          performed.value.append($0)
        }
      }
      var (searches, failAnswer) = ([] as [String], PalRes(failure: "Offline"))
      var answer = PalRes(titles: [entry("far", "Remote Alpha")])
      answer.hasMore = true
      let gate = AsyncGate()
      defer { gate.open() }
      var qpState = PalSt(scope: "Server", sessions: [entry("a", "Alpha")])
      qpState.quickPickAvailable = true
      let isShown = Val(true)
      try await withSlot(palette(), width: 720, height: 620) { scr in
        try await scr.drive(
          .ret, .down, .ret, .type("inbox"), .ret,
          .exp(performed.value == [.session("a"), .session("b"), .inbox]),
          .run { performed.value = [] }, .show(palette()), .type("Switch server"), .ret, .ret,
          .exp(performed.value == [.server("home")]),
          .show(
            palette(search: { query, lim in
              _ = (searches.append("\(query) \(lim)"), await gate.wait())
              return answer
            })), .type(" al"), .sees("Searching\u{2026}"), .run { gate.open() },
          .sees("Remote Alpha"), .btnID("palette-show-more"), .til(searches == ["al 10", "al 20"]),
          .show(palette(search: { _, _ in failAnswer })), .type("zzq"), .sees("Offline"),
          .run { failAnswer = PalRes(titles: [self.entry("far", "zzq found")]) },
          .btnID("palette-search-retry"), .sees("zzq found"), .run { performed.value = [] },
          .show(
            CommandPalette(
              state: qpState, commands: [],
              sessionActions: { sess in
                [
                  .init(
                    id: "action-archive", title: "Archive", symbol: "pencil",
                    target: .sessionCommand(source: srcID, session: sess, id: "archive"))
                ]
              }
            ) { performed.value.append($0) }), .cmdRet, .has("Actions for “Alpha”"),
          .type("archive"), .ret,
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
    @Test func switcherArbitrationMenuBarAliasesAndWorkflowSheet() async throws {
      var swState = try req(
        RecentSessionsSwitcherState(
          rows: ["a", "b", "c"].map { .init(id: $0, title: $0, agent: "Codex") }, active: nil,
          offset: 1))
      var commits: [String] = []
      let swRoot = RecentSessionsSwitcherView(
        state: swState, select: { swState.selected = $0 },
        commit: { if let id = swState.selectedID { commits.append(id) } }
      ).makeView()
      try withSlot(swRoot, width: 500, height: 430) { host in
        let btn = try host.view(RecentSessionButton.self, id: "recent-session-b")
        _ = (try btn.hoveredByPointer(true), try host.click(btn))
        chk(btn.axPress(), commits == ["b", "b"])
      }
      let (responses, sent) = (ActionLog(), ActionLog())
      let card = DecisionCard(
        id: "one", carryingSessionId: "session", title: "Approval requested", detail: "Do one",
        kind: .approval)
      let model = ArbModel(.init(header: .init(id: "session", title: "Session"), decisions: [card]))
      try await withTranscript(width: 900, height: 600) { parent in
        var env = parent
        env.workspaceCommands = { [weak model] in model?.commands = $0?.sessionCommands }
        return ObservedSlot {
          ConversationScreen(
            state: model.state, composer: model.composer,
            draft: ComposerDraft(get: { model.draft }, set: { model.draft = $0 }),
            showsInspector: .constant(false), mode: .constant(.chat),
            actions: .init(respond: { responses.add("\($0.id):\($1.summary)") }),
            composerActions: .init(send: sent.tap("send"), extras: .init(queueDraft: {}))
          ) { _ in NSView() }
        } apply: { view, slot in
          slot.mount({ view.makeView(in: env) }, { view.update($0, in: env) })
        }
      } run: { win in
        try await letTasksRun(win, milliseconds: 200)
        _ = try win.pressShortcut(
          keyCode: ComposerKey.returnKey, characters: "\r", modifiers: .command)
        let approved = responses.entries == ["one:Approved"] && sent.entries.isEmpty
        model.draft = "A reply"
        try await letTasksRun(win)
        _ = try win.pressShortcut(
          keyCode: ComposerKey.returnKey, characters: "\r", modifiers: .command)
        chk(approved, sent.entries == ["send"])
      }
      let log = ActionLog()
      let session = SessCmds(send: log.tap("send"), interrupt: log.tap("stop"))
      var tabs = TabCmds(
        newTab: log.tap("new tab"), closeTab: log.tap("close"), selectTab: log.tap("select"),
        count: 2)
      (tabs.supportsSplit, tabs.isSplit, tabs.toggleSplit) = (true, true, log.tap("split"))
      let presenter = SettingsScreenPresenter()
      presenter.open = log.tap("settings")
      let view = NSView()
      try withWindow(view, width: 200, height: 40) { scr in
        @MainActor func check(
          _ groups: [OmnigentCommands.Group], _ env: Ctx, _ title: String, _ shortcut: AppShortcut?,
          _ expected: String
        ) throws {
          view.menu = OmnigentCommands(context: { env }).menu("Items", groups: groups)
          let menu = try req(scr.contextMenu(at: pos(90, 20)))
          let item = try req(menu.item(withTitle: title))
          chk(item.isEnabled, item.keyEquivalentModifierMask == (shortcut?.modifiers ?? []))
          try scr.choose(title, in: menu)
          chk(log.take() == [expected])
        }
        try check(
          [.conversation], ctx(\.sessionCommands, session), "Send Message", Keys.send, "send")
        try check(
          [.tabs, .split], ctx(\.tabCommands, tabs), "Hide Split View", Keys.toggleSplit, "split")
        try check(
          [.settings], ctx(\.openSettingsScreen, OpenSettingsScreenAction(presenter: presenter)),
          "Settings\u{2026}", Keys.settings, "settings")
        view.menu = OmnigentCommands(context: { Ctx() }, closeWindow: log.tap("window")).menu(
          "Items", groups: [.close])
        try scr.choose("Close Tab", in: req(scr.contextMenu(at: pos(90, 20))))
        chk(log.take() == ["window"])
      }
      final class AliasHost: NSView {
        let presentation = PalettePresentation()
        var env = Ctx()
        init(events: ActionLog) {
          super.init(frame: .zero)
          var aliasTabs = TabCmds()
          (aliasTabs.focusPane, aliasTabs.selectNextTab) = (
            events.tap("pane"), events.tap("next tab")
          )
          (env.tabCommands, env.presentationAnchor) = (aliasTabs, self)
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
      let (events, sentWf) = (ActionLog(), Val<[RunWorkflowRequest]>([]))
      let host = AliasHost(events: events)
      let wfSource = WorkflowRunSource(
        choices: { _ in
          var ch = RunWorkflowChoices()
          (ch.rows, ch.hasAny) = (
            [WorkflowRowState(id: "wf_triage", name: "Triage flaky tests", description: "Rerun.")],
            true
          )
          return ch
        }, run: { sentWf.value.append($0) })
      try await withSlot(host, width: 640, height: 560) { scr in
        try await scr.drive(
          .run { host.env.openCommandPalette?() }, .sht(), .ret,
          .exp(settled { events.entries == ["perform session(\"a\")"] } && scr.sheet == nil),
          .act { win in
            _ = events.take()
            for (chars, ignoring, flags): (String, String, Mod) in [
              ("\u{201C}", "[", [.command, .option]), ("}", "}", [.command, .shift]),
            ] {
              win.window.sendEvent(
                try req(
                  NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                    windowNumber: win.window.windowNumber, context: nil, characters: chars,
                    charactersIgnoringModifiers: ignoring, isARepeat: false, keyCode: 33)))
              win.settle(0.02)
            }
          }, events.got(["perform toggleSidebar", "next tab"]),
          .show(RunWorkflowSheet(source: wfSource, close: {}).makeView()),
          .hit("run-workflow-pick-wf_triage", "run-workflow-run"),
          .exp(
            sentWf.value == [
              .init(description: "", reviewPlanFirst: false, savedWorkflowID: "wf_triage")
            ]))
      }
    }
  }
#endif
