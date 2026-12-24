import Foundation
import OmnigentPlatform
import Testing

@testable import OmnigentUIComponents
@testable import OmnigentUITestSupport

#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
#endif

@Suite("Palette, QuickPick, switcher and shortcut guide cross-platform rules")
@MainActor
struct PaletteAndShortcutsLogicTests {
  private func entry(_ id: String, _ title: String, keywords: [String] = []) -> PaletteEntry {
    PaletteEntry(
      id: id, title: title, detail: "", symbol: "bubble.left", keywords: keywords,
      target: .session(id))
  }

  @Test("Palette search ranks prefixes, folds accents, highlights matches, matches PRs/aliases, and groups sections")
  func rankingAliasesAndSections() {
    let entries = [
      entry("go", "Go to Settings"), entry("exact", "settings"),
      entry("accent", "Caf\u{E9} Ol\u{E9}"), entry("scattered", "sxextxtxinxgs"),
    ]
    let ranked = PaletteSearch.results(entries, query: "settings").map(\.title)
    #expect(ranked.first == "settings" && ranked.last == "sxextxtxinxgs")
    #expect(PaletteSearch.results(entries, query: "cafe").map(\.id) == ["accent"])

    let marked = PaletteSearch.highlighted("Caf\u{E9} bar", query: " CAFE ")
    let bold = marked.runs.filter { $0.inlinePresentationIntent == .stronglyEmphasized }
      .map { String(marked[$0.range].characters) }
    #expect(bold == ["Caf\u{E9}"])

    var sessionRow = PaletteEntry(
      id: "palette-row", title: "Fix the parser", symbol: "bubble",
      keywords: ["fix/lexer", "Agent Delta"], target: .session("0a1b2c3d"))
    sessionRow.pullRequest = PalettePullRequest(
      number: 42, url: "https://example.org/org/repo/pull/42", repository: "org/repo")
    var state = PaletteViewState(scope: "Server", sessions: [sessionRow])
    state.quickPickAvailable = true
    for query in ["Fix lexer", "1b2", "#42", "https://EXAMPLE.org/org/REPO/pull/42/files"] {
      #expect(PaletteResults.sessionMatches(state, query, .init(), titlesOnly: true).map(\.id) == ["palette-row"])
    }
    #expect(PaletteResults.sessionMatches(state, "abcd", .init()).isEmpty)

    let idleState = PaletteViewState(
      scope: "S", sessions: (0..<8).map { entry("s\($0)", "Session \($0)") },
      servers: [entry("srv", "Server one")], hasNextRequest: false)
    let commands = [entry("cmd", "Do session thing")]
    let idle = PaletteResults.sections(
      scope: .all, query: "", commands: commands, state: idleState, found: .init())
    #expect(idle.map(\.title) == ["Sessions", "Actions"])
    #expect(idle[0].entries.count == PaletteResults.idleSessionLimit)

    let found = PaletteSearchResults(
      titles: [entry("s1", "Session 1"), entry("far", "Far")],
      messages: [entry("far", "Far"), entry("note", "Note")])
    let typed = PaletteResults.sections(
      scope: .all, query: "session", commands: commands, state: idleState, found: found)
    #expect(typed.map(\.title) == ["Sessions", "In messages", "Actions"])
    #expect(typed[1].entries.map(\.title) == ["Note"], "no duplicate of title match")
  }

  @Test("Catalog gates session/page/QuickPick commands and switcher wraps and skips archived sessions")
  func catalogAndRecentSwitcher() throws {
    var state = PaletteViewState(scope: "S", sessions: [], servers: [], hasNextRequest: false)
    let bare = PaletteCatalog.entries(state: state, commands: SessionCommandActions())
    #expect(!bare.contains { $0.target == .automations || $0.target == .usage })
    #expect(Set(bare.filter { !$0.isEnabled }.map(\.id)) == ["inspector", "next", "changes", "composer", "terminal"])

    var called: [String] = []
    var cmds = SessionCommandActions()
    cmds.rename = { called.append("rename") }
    state.quickPickAvailable = true
    let focused = PaletteCatalog.entries(state: state, commands: cmds).filter {
      if case .focusedCommand = $0.target { return true }
      return false
    }
    #expect(focused.map(\.target) == [.focusedCommand("rename")])
    FocusedPaletteCommand.perform("rename", in: cmds)
    #expect(called == ["rename"])

    let rows = ["a", "b", "c"].map { RecentSessionRow(id: $0, title: $0, agent: "Codex") }
    var switcher = try #require(RecentSessionsSwitcherState(rows: rows, active: "a", offset: 1))
    #expect(switcher.selectedID == "b")
    switcher.step(by: 1)
    #expect(switcher.selectedID == "c")
    switcher.step(by: 1)
    #expect(switcher.selectedID == "a")
    switcher.keepAvailable(direction: 1) { $0 != "a" }
    #expect(switcher.selectedID == "b")
  }

  @Test("Shortcuts have unique keys and ShortcutGuide reflects capabilities and send preference")
  func shortcutGuideRules() {
    let all = [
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
    let numbered =
      (0..<9).map(AppShortcuts.selectTab)
      + (0..<InspectorTab.allCases.count).map(AppShortcuts.rightPanelTab)
      + (0..<10).map(AppShortcuts.sidebarSession)
    let texts = (all + numbered).map(AppShortcuts.text)
    #expect(Set(texts).count == texts.count)

    func keys(
      _ title: String, commandReturn: Bool = false, isMac: Bool = true, nested: Bool = false,
      terminalSplit: Bool = false
    ) -> String? {
      ShortcutGuide.groups(
        submitWithCommandReturn: commandReturn, isMac: isMac, nestedAgents: nested,
        terminalSplit: terminalSplit
      ).flatMap(\.rows).first { $0.title == title }?.keys
    }
    #expect(keys("Send message", commandReturn: false) == "Return")
    #expect(keys("Send message", commandReturn: true) == "⌘Return")
    #expect(keys("Send message", commandReturn: false, isMac: false) == "⌘Return")
    #expect(keys("Add a nested agent to the current session", nested: true) == "⌥⌘A")
    #expect(keys("Add a nested agent to the current session", nested: false) == nil)
    #expect(keys("Split terminal right", terminalSplit: true) == "⌥⇧⌘\\")
  }
}

#if os(macOS)
  @Suite("Command palette, QuickPick actions and shortcuts sheet", .serialized)
  @MainActor
  struct PaletteAndShortcutsUITests {
    @MainActor
    private final class Spy {
      var performed: [PaletteTarget] = []
      var searches: [String] = []
      var answer = PaletteSearchResults()
      var answerGate: AsyncGate?
    }

    private func entry(_ id: String, _ title: String) -> PaletteEntry {
      PaletteEntry(id: id, title: title, detail: "detail \(id)", symbol: "bubble.left", target: .session(id))
    }

    private var state: PaletteViewState {
      PaletteViewState(
        scope: "Studio", sessions: [entry("a", "Alpha"), entry("b", "Bravo")],
        servers: [
          PaletteEntry(
            id: "home", title: "Home", detail: "Server", symbol: "server.rack",
            target: .server("home"))
        ], hasNextRequest: false)
    }

    private func palette(
      _ spy: Spy, searches: Bool = false, initialQuery: String = ""
    ) -> OffscreenWindow<NSView> {
      var search: (@MainActor @Sendable (String, Int) async -> PaletteSearchResults)?
      if searches {
        search = { query, limit in
          spy.searches.append("\(query) \(limit)")
          if let gate = spy.answerGate { await gate.wait() }
          return spy.answer
        }
      }
      return OffscreenWindow(
        CommandPalette(
          state: state,
          commands: PaletteCatalog.entries(state: state, commands: SessionCommandActions()),
          findsSessions: false, initialQuery: initialQuery, search: search
        ) { spy.performed.append($0) }, width: 640, height: 520)
    }

    private func field(_ screen: OffscreenWindow<NSView>) throws -> NSTextField {
      let found = screen.allViews.compactMap { $0 as? NSTextField }.first(where: \.isEditable)
      return try #require(found)
    }

    private func eventually(_ screen: OffscreenWindow<NSView>, _ condition: () throws -> Bool)
      async throws -> Bool
    {
      let deadline = ContinuousClock.now + .seconds(5)
      while try !condition(), ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(20))
        screen.settle(0.02)
      }
      return try condition()
    }

    @Test("Palette runs Return/arrow/click selections, skips disabled items, and switches scopes")
    func navigationAndScopes() throws {
      let spy = Spy()
      let screen = palette(spy)
      defer { screen.close() }
      screen.settle()
      try screen.press(keyCode: 36, characters: "\r")
      #expect(spy.performed == [.session("a")])

      try screen.press(keyCode: 125, characters: "\u{F701}")  // Down to Bravo
      try screen.press(keyCode: 36, characters: "\r")
      #expect(spy.performed.last == .session("b"))

      try screen.type("inbox")
      try screen.press(keyCode: 36, characters: "\r")
      #expect(spy.performed.last == .inbox)

      let scopeSpy = Spy()
      let scoped = palette(scopeSpy)
      defer { scoped.close() }
      scoped.settle()
      try scoped.type("Switch server")
      try scoped.press(keyCode: 36, characters: "\r")
      #expect(try field(scoped).placeholderString == "Find a server")
      try scoped.press(keyCode: 36, characters: "\r")
      #expect(scopeSpy.performed == [.server("home")])
    }

    @Test("Palette performs debounced server search, retries failures, pages Show more, and accepts sidebar query")
    func serverSearchAndPaging() async throws {
      let spy = Spy()
      let gate = AsyncGate()
      spy.answerGate = gate
      defer { gate.open() }
      spy.answer = PaletteSearchResults(titles: [entry("far", "Remote Alpha")])
      spy.answer.hasMore = true

      let screen = palette(spy, searches: true)
      defer { screen.close() }
      screen.settle()
      try screen.type(" al")
      #expect(try await eventually(screen) { try screen.shows("Searching\u{2026}") })
      gate.open()
      #expect(try await eventually(screen) { try screen.shows("Remote Alpha") })
      #expect(spy.searches == ["al 10"])

      let more = try #require(
        screen.allViews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityIdentifier() == "palette-show-more"
        })
      try screen.click(more)
      #expect(try await eventually(screen) { spy.searches == ["al 10", "al 20"] })

      let failSpy = Spy()
      failSpy.answer = PaletteSearchResults(failure: "Offline")
      let failed = palette(failSpy, searches: true)
      defer { failed.close() }
      failed.settle()
      try failed.type("zzq")
      #expect(try await eventually(failed) { try failed.shows("Offline") })
      failSpy.answer = PaletteSearchResults(titles: [entry("far", "zzq found")])
      let retry = try #require(
        failed.allViews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityIdentifier() == "palette-search-retry"
        })
      try failed.click(retry)
      #expect(try await eventually(failed) { try failed.shows("zzq found") })

      let prefilledSpy = Spy()
      prefilledSpy.answer = PaletteSearchResults(
        titles: [], messages: [entry("older", "Archived conversation")])
      let prefilled = palette(prefilledSpy, searches: true, initialQuery: "quiet launch")
      defer { prefilled.close() }
      #expect(try await eventually(prefilled) { try prefilled.shows("Archived conversation") })
      #expect(prefilledSpy.searches == ["quiet launch 10"])
    }

    @Test("QuickPick runs session actions via Command-Return, verb-first confirmation, and live page commands")
    func quickPickSessionAndPageActions() async throws {
      let source = UUID()
      let choices: @MainActor (String) -> [PaletteEntry] = { session in
        ["rename", "archive"].map { id in
          PaletteEntry(
            id: "action-\(id)", title: id.capitalized, symbol: "pencil",
            target: .sessionCommand(source: source, session: session, id: id))
        }
      }
      var archived = entry("b", "Archived work")
      archived.archivedSession = true
      var qpState = PaletteViewState(scope: "Server", sessions: [entry("a", "Alpha"), archived])
      qpState.quickPickAvailable = true

      let performed = EditedValue([PaletteTarget]())
      let screen = OffscreenWindow(
        CommandPalette(state: qpState, commands: [], sessionActions: choices) {
          performed.value.append($0)
        }, width: 640, height: 520)
      defer { screen.close() }
      screen.settle()
      try screen.press(keyCode: 36, characters: "\r", modifiers: .command)
      #expect(try screen.shows("Actions for “Alpha”"))
      try screen.type("archive")
      try screen.press(keyCode: 36, characters: "\r")
      #expect(performed.value == [.sessionCommand(source: source, session: "a", id: "archive")])

      let verbPerformed = EditedValue([PaletteTarget]())
      let verbScreen = OffscreenWindow(
        CommandPalette(state: qpState, commands: [], sessionActions: choices) {
          verbPerformed.value.append($0)
        }, width: 640, height: 520)
      defer { verbScreen.close() }
      verbScreen.settle()
      try verbScreen.type("archive a session")
      try verbScreen.press(keyCode: 36, characters: "\r")
      #expect(try verbScreen.shows("Archive which session?") && !verbScreen.shows("Archived work"))
      try verbScreen.press(keyCode: 36, characters: "\r")
      #expect(verbPerformed.value.isEmpty, "requires confirmation")
      try verbScreen.press(keyCode: 36, characters: "\r")
      #expect(verbPerformed.value == [.sessionCommand(source: source, session: "a", id: "archive")])

      // Page-contributed commands from Inbox and stale permission rejection.
      let store = try #require(UserDefaults(suiteName: "palette-inbox-\(UUID())"))
      let log = ActionLog()
      let inboxActions = InboxActions(
        open: { _ in }, markRead: { log.record("read \($0.id)") }, reply: { _, _ in },
        respond: { _, _ in })
      let sources = PagePaletteSources()
      let item = InboxItem(
        id: "item", kind: .unread, sessionId: "s", sessionTitle: "Roadmap", preview: "Done",
        date: .now)
      let inboxScreen = OffscreenWindow(
        InboxView(state: InboxViewState(items: [item]), actions: inboxActions, store: store)
          .makeView(in: NativeViewContext().setting(\.pagePaletteSources, sources)),
        width: 720, height: 620)
      defer { inboxScreen.close() }
      try #require(await inboxScreen.waitUntil { !sources.visible.isEmpty })
      let markRead = try #require(
        sources.entries(for: qpState).first { $0.title == "Mark “Roadmap” as read" })
      guard case .pageCommand(let pageSource, let commandID) = markRead.target else {
        Issue.record("Missing page command")
        return
      }
      sources.perform(source: pageSource, id: commandID, state: qpState)
      #expect(log.entries == ["read item"])
    }

    @Test("Keyboard shortcuts sheet updates send preference live and closes with Escape")
    func shortcutsSheet() throws {
      let store = try #require(UserDefaults(suiteName: "shortcuts-\(UUID())"))
      store.set(false, forKey: ComposerPreferences.submitWithCommandReturnKey)
      let isShown = EditedValue(true)
      let anchor = NSView()
      let screen = OffscreenWindow(anchor, width: 800, height: 800)
      defer { screen.close() }
      KeyboardShortcutsSheet(nestedAgents: true, terminalSplit: true, defaults: store)
        .present(in: NativeViewContext(view: anchor)) { isShown.value = false }
      try #require(MainLoop.settle(until: { screen.window.attachedSheet != nil }))
      #expect(try screen.shows("⇧Return or ⌥Return"))
      store.set(true, forKey: ComposerPreferences.submitWithCommandReturnKey)
      #expect(try MainLoop.settle(until: { try !screen.shows("⇧Return or ⌥Return") }))
      try screen.press(keyCode: 53, characters: "\u{1b}")
      #expect(MainLoop.settle(until: { screen.window.attachedSheet == nil }))
      #expect(!isShown.value)
    }

    @Test("Recent sessions switcher cycles long lists with focus intact, handles hover/click, and survives archive")
    func recentSessionsSwitcherUI() throws {
      var longState = try #require(
        RecentSessionsSwitcherState(
          rows: (0..<60).map { RecentSessionRow(id: "row-\($0)", title: "Session \($0)", agent: "Codex") },
          active: nil, offset: -1))
      let longRoot = RecentSessionsSwitcherView(state: longState, select: { _ in }, commit: {}).makeView()
      let longHost = OffscreenWindow(longRoot, width: 500, height: 430)
      defer { longHost.close() }
      let table = try #require(longHost.allViews.compactMap { $0 as? NSTableView }.first)
      #expect(table.numberOfRows == 60)
      let responder = try #require(longHost.window.firstResponder)
      longState.step(by: 1)
      RecentSessionsSwitcherView(state: longState, select: { _ in }, commit: {}).update(
        longRoot, in: .init())
      longHost.settle()
      #expect(longHost.window.firstResponder === responder)
      let firstBtn = try #require(
        table.view(atColumn: 0, row: 0, makeIfNecessary: false) as? RecentSessionButton)
      #expect(firstBtn.isAccessibilitySelected() && firstBtn.accessibilityLabel() == "Session 0, Codex")

      let rows = ["a", "b", "c"].map { RecentSessionRow(id: $0, title: $0, agent: "Codex") }
      var state = try #require(RecentSessionsSwitcherState(rows: rows, active: nil, offset: 1))
      let selections = EditedValue([String]())
      let commits = EditedValue([String]())
      func view() -> RecentSessionsSwitcherView {
        RecentSessionsSwitcherView(
          state: state,
          select: { index in
            state.selected = index
            selections.value.append(state.rows[index].id)
          },
          commit: { if let id = state.selectedID { commits.value.append(id) } })
      }
      let root = view().makeView()
      let host = OffscreenWindow(root, width: 420, height: 350)
      defer { host.close() }
      let button = try #require(
        host.allViews.compactMap { $0 as? RecentSessionButton }.first {
          $0.accessibilityIdentifier() == "recent-session-b"
        })
      let enter = unsafe NSEvent.enterExitEvent(
        with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: host.window.windowNumber, context: nil, eventNumber: 1, trackingNumber: 0,
        userData: nil)
      button.mouseEntered(with: try #require(enter))
      #expect(selections.value.last == "b" && commits.value.isEmpty)
      try host.click(button)
      #expect(commits.value == ["b"])
      state.keepAvailable(direction: 1) { $0 != "a" }
      view().update(root, in: .init())
      host.settle()
      let retained = try #require(
        host.allViews.compactMap { $0 as? RecentSessionButton }.first {
          $0.accessibilityIdentifier() == "recent-session-b"
        })
      #expect(retained.isAccessibilitySelected() && retained.accessibilityPerformPress())
      #expect(commits.value == ["b", "b"])
    }
  }
#endif
