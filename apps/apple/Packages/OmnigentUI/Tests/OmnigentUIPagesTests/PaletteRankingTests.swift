#if os(macOS)
  import Foundation
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @Suite("Command palette: ranking and catalog")
  struct PaletteRankingTests {
    private func entry(_ title: String, keywords: [String] = []) -> PaletteEntry {
      PaletteEntry(
        id: title, title: title, detail: "", symbol: "x", keywords: keywords,
        target: .session(title))
    }

    @Test("Only advertised servers offer feature overrides or the QuickPick bootstrap command")
    func deviceFeatureCommands() {
      var state = PaletteViewState(scope: "Server", sessions: [])
      let commands = SessionCommandActions()
      #expect(
        !PaletteCatalog.entries(state: state, commands: commands).contains {
          $0.target == .featureOverrides || $0.target == .enableQuickPick
        })
      state.quickPickAvailable = true
      state.usesFuzzySearch = false
      #expect(
        PaletteCatalog.entries(state: state, commands: commands).contains {
          $0.target == .enableQuickPick
        })
      state.usesFuzzySearch = true
      let entries = PaletteCatalog.entries(state: state, commands: commands)
      #expect(entries.contains { $0.target == .featureOverrides })
      let flags = entries.filter { $0.target == .featureOverrides }
      #expect(!PaletteSearch.results(flags, query: "vrdflg", fuzzy: true).isEmpty)
      #expect(PaletteSearch.results(flags, query: "vrdflg", fuzzy: false).isEmpty)
    }

    @Test("exact and prefix matches lead, then contains, then scattered letters")
    func ranking() {
      let entries = [
        entry("Go to Settings"), entry("settings"), entry("My settings page"),
        entry("sxextxtxinxgs"),
      ]
      let results = PaletteSearch.results(entries, query: "settings").map(\.title)
      #expect(results.first == "settings")
      #expect(results.last == "sxextxtxinxgs")
    }

    @Test("case and accents don't matter; spaces inside a query don't stop it")
    func folding() {
      let entries = [entry("Caf\u{E9} Ol\u{E9}")]
      #expect(!PaletteSearch.results(entries, query: "cafe").isEmpty)
      #expect(!PaletteSearch.results(entries, query: "CAF\u{C9}").isEmpty)
      #expect(!PaletteSearch.results(entries, query: "c o").isEmpty)
      #expect(PaletteSearch.results(entries, query: "zebra").isEmpty)
    }

    @Test("a blank query lists everything; titles-only skips keywords")
    func blankAndTitles() {
      let entries = [entry("One", keywords: ["needle"])]
      #expect(PaletteSearch.results(entries, query: "  \n").count == 1)
      #expect(PaletteSearch.results(entries, query: "needle").count == 1)
      #expect(PaletteSearch.results(entries, query: "needle", titlesOnly: true).isEmpty)
    }

    @Test("QuickPick matches words in independent fields and ranks whole phrases first")
    func quickPickFields() {
      var alias = entry("Inspect", keywords: ["theme", "new"])
      let exact = entry("New theme…")
      let reordered = entry("Theme is new")
      let mixed = entry("New settings", keywords: ["theme"])
      alias.detail = "Theme"
      let rows = [alias, mixed, reordered, exact]
      let search = QuickPickMatch("new theme...", source: .command)
      #expect(
        search.results(rows).map(\.title) == [
          exact.title, reordered.title, alias.title, mixed.title,
        ])
      let detail = search.highlighted(alias).detail
      #expect(detail.runs.first?.inlinePresentationIntent == .stronglyEmphasized)
      #expect(QuickPickMatch("theme new", source: .command).results([mixed]).count == 1)
      #expect(QuickPickMatch("new absent", source: .command).results(rows).isEmpty)
      #expect(
        QuickPickMatch("wn", source: .command).results([entry("New", keywords: ["next"])]).isEmpty)
    }

    @Test("An open picker follows updated aliases on an existing result")
    func updatedAliases() {
      let index = QuickPickIndex()
      var row = entry("Build cache", keywords: ["feature/compiler"])
      let before = QuickPickMatch("compiler", source: .session, index: index)
      let after = QuickPickMatch("parser", source: .session, index: index)
      #expect(before.results([row]).count == 1)
      row.keywords = ["feature/parser"]
      #expect(before.results([row]).isEmpty)
      #expect(after.results([row]).count == 1)
    }

    @Test("Session identifiers match contiguous text and a branch can match a separate query word")
    func sessionAliases() {
      var row = PaletteEntry(
        id: "palette-row", title: "Fix the parser", symbol: "bubble",
        keywords: ["fix/lexer", "Agent Delta"],
        target: .session("0a1b2c3d"))
      row.pullRequest = PalettePullRequest(
        number: 123, url: "https://example.com/org/app/pull/123", repository: "org/app")
      let state = PaletteViewState(scope: "Server", sessions: [row])
      var enabled = state
      enabled.quickPickAvailable = true
      for query in ["Fix lexer", "lexer parser", "parse delta", "1b2", "org/app#123"] {
        #expect(
          PaletteResults.sessionMatches(enabled, query, .init(), titlesOnly: true).map(\.id) == [
            row.id
          ])
      }
      #expect(PaletteResults.sessionMatches(enabled, "abcd", .init()).isEmpty)
      #expect(
        PaletteResults.sessionMatches(state, "lexer parser", .init(), titlesOnly: true).isEmpty)
      let title = QuickPickMatch("fxprs", source: .session).highlighted(row).title
      #expect(
        title.runs.filter { $0.inlinePresentationIntent == .stronglyEmphasized }.map {
          String(title[$0.range].characters)
        }.joined() == "Fxprs")
    }

    @Test("Command abbreviations start at words and accents highlight their source characters")
    func quickPickAbbreviations() {
      let search = QuickPickMatch("gostng", source: .command)
      #expect(search.results([entry("Go to Settings")]).count == 1)
      #expect(
        QuickPickMatch("theme", source: .command).results([entry("Show the comments column")])
          .isEmpty)
      let label = entry("Crème brûlée…")
      let title = QuickPickMatch("brulee creme", source: .command).highlighted(label).title
      #expect(
        title.runs.filter { $0.inlinePresentationIntent == .stronglyEmphasized }.map {
          String(title[$0.range].characters)
        } == ["Crème", "brûlée"])
    }

    @Test("hostile queries don't crash")
    func hostile() {
      let entries = [
        entry("\u{1F680} rocket"), entry(""), entry(String(repeating: "x", count: 5_000)),
      ]
      for query in [
        "\u{0}", "\u{1F680}\u{200D}\u{1F680}", "[.*", String(repeating: "x", count: 6_000),
      ] {
        _ = PaletteSearch.results(entries, query: query)
        _ = PaletteSearch.highlighted("\u{1F680} rocket", query: query)
      }
    }

    @Test("the title's first match is bold, ignoring case and accents")
    func highlighted() {
      let text = PaletteSearch.highlighted("Caf\u{E9} bar", query: " CAFE ")
      let bold = text.runs.filter { $0.inlinePresentationIntent == .stronglyEmphasized }
      #expect(bold.count == 1)
      let boldText = bold.map { String(text[$0.range].characters) }
      #expect(boldText == ["Caf\u{E9}"])
      let none = PaletteSearch.highlighted("Bar", query: "zebra")
      let noneBold = none.runs.filter { $0.inlinePresentationIntent != nil }
      #expect(noneBold.isEmpty)
      #expect(PaletteSearch.highlighted("Bar", query: "").runs.count == 1)
    }

    @MainActor
    @Test("the catalog enables session actions only with a session, and pages with the server")
    func catalog() {
      var state = PaletteViewState(scope: "S", sessions: [], servers: [], hasNextRequest: false)
      func ids(_ entries: [PaletteEntry]) -> [String] { entries.map(\.id) }
      let bare = PaletteCatalog.entries(state: state, commands: SessionCommandActions())
      #expect(!ids(bare).contains("automations") && !ids(bare).contains("usage"))
      let off = bare.filter { !$0.isEnabled }.map(\.id)
      #expect(Set(off) == ["inspector", "next", "changes", "composer", "terminal"])

      state.showsAutomations = true
      state.showsUsage = true
      state.hasNextRequest = true
      var commands = SessionCommandActions()
      commands.toggleInspector = {}
      commands.openChanges = {}
      commands.focusComposer = {}
      commands.toggleViewMode = {}
      let full = PaletteCatalog.entries(state: state, commands: commands)
      let fullOff = full.filter { !$0.isEnabled }
      #expect(fullOff.isEmpty)
      #expect(ids(full).prefix(4) == ["new", "inbox", "automations", "usage"])
    }

    @MainActor
    @Test("QuickPick runs the captured conversation commands and omits unavailable actions")
    func focusedActions() throws {
      var calls: [String] = []
      var commands = SessionCommandActions()
      commands.rename = { calls.append("rename") }
      commands.splitTerminalDown = { calls.append("split") }
      var state = PaletteViewState(
        scope: "Server", sessions: [], servers: [], hasNextRequest: false)
      func contextualRows() -> [PaletteEntry] {
        PaletteCatalog.entries(state: state, commands: commands).filter {
          if case .focusedCommand = $0.target { return true }
          return false
        }
      }
      #expect(contextualRows().isEmpty)
      state.quickPickAvailable = true
      #expect(
        contextualRows().map(\.target) == [
          .focusedCommand("rename"), .focusedCommand("splitTerminalDown"),
        ])
      for row in contextualRows() {
        guard case .focusedCommand(let id) = row.target else { continue }
        FocusedPaletteCommand.perform(id, in: commands)
      }
      FocusedPaletteCommand.perform("archive", in: commands)
      #expect(calls == ["rename", "split"])
      state.usesFuzzySearch = false
      #expect(contextualRows().isEmpty)
    }

    @Test("results group as the web's, without repeats")
    func sections() {
      let state = PaletteViewState(
        scope: "S", sessions: (0..<8).map { entry("Session \($0)") },
        servers: [entry("Server one")], hasNextRequest: false)
      let commands = [entry("Do session thing")]
      let idle = PaletteResults.sections(
        scope: .all, query: "", commands: commands, state: state, found: .init())
      #expect(idle.map(\.title) == ["Sessions", "Actions"])
      #expect(idle[0].entries.count == PaletteResults.idleSessionLimit)
      let found = PaletteSearchResults(
        titles: [entry("Session 1"), entry("Far")], messages: [entry("Far"), entry("Note")])
      let typed = PaletteResults.sections(
        scope: .all, query: "session", commands: commands, state: state, found: found)
      #expect(typed.map(\.title) == ["Sessions", "In messages", "Actions"])
      let sessionOne = typed[0].entries.filter { $0.title == "Session 1" }
      #expect(sessionOne.count == 1)
      #expect(typed[1].entries.map(\.title) == ["Note"])
      let servers = PaletteResults.sections(
        scope: .servers, query: "", commands: commands, state: state, found: found)
      #expect(servers.map(\.title) == ["Servers"])
      let sessionsOnly = PaletteResults.sections(
        scope: .sessions, query: "Far", commands: commands, state: state, found: found)
      #expect(sessionsOnly.first?.entries.map(\.title) == ["Session 1", "Far"])
      let none = PaletteResults.sections(
        scope: .servers, query: "zzz", commands: commands, state: state, found: found)
      #expect(none.isEmpty)
    }
  }
#endif
