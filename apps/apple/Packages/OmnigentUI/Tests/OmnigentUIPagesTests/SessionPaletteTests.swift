#if os(macOS)
  import AppKit
  import OmnigentPlatform
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import Testing
  @testable import OmnigentUIComponents

  @MainActor
  @Suite("QuickPick session actions", .serialized)
  struct SessionPaletteTests {
    private let source = UUID()
    private func session(_ id: String, _ title: String) -> PaletteEntry {
      PaletteEntry(id: id, title: title, symbol: "bubble.left", target: .session(id))
    }

    private func choices(_ session: String) -> [PaletteEntry] {
      ["rename", "archive"].map { id in
        PaletteEntry(
          id: "action-\(id)", title: id.capitalized, symbol: "pencil",
          target: .sessionCommand(source: source, session: session, id: id))
      }
    }

    @Test("The palette hands the held Control-bracket chord to its window")
    func recentChord() throws {
      var state = PaletteViewState(scope: "Server", sessions: [session("a", "Alpha")])
      state.quickPickAvailable = true
      var performed: [PaletteTarget] = []
      let screen = OffscreenWindow(
        CommandPalette(
          state: state, commands: [],
          context: NativeViewContext().setting(
            \.paletteRecentSessions, RecentSessionsAction { _ in })
        ) { performed.append($0) }, width: 640,
        height: 520)
      defer { screen.close() }
      screen.settle()
      try screen.press(keyCode: 30, characters: "]", modifiers: .control)
      try screen.press(keyCode: 33, characters: "[", modifiers: .control)
      #expect(
        performed == [.recentSessions(holdingDirection: 1), .recentSessions(holdingDirection: -1)])
    }

    @Test("Command-Return shows the selected session’s actions and Back restores the search")
    func actionKeys() throws {
      let state = PaletteViewState(
        scope: "Server", sessions: [session("a", "Alpha"), session("b", "Beta")])
      var performed: [PaletteTarget] = []
      let view = CommandPalette(state: state, commands: [], sessionActions: choices) {
        performed.append($0)
      }
      let screen = OffscreenWindow(view, width: 640, height: 520)
      defer { screen.close() }
      screen.settle()
      try screen.type("Beta")
      try screen.press(keyCode: 36, characters: "\r", modifiers: .command)
      #expect(try screen.shows("Actions for “Beta”"))
      #expect(performed.isEmpty)
      try screen.press(keyCode: 53, characters: "\u{1b}")
      #expect(
        screen.allViews.compactMap { $0 as? NSTextField }.contains {
          $0.isEditable && $0.stringValue == "Beta"
        })
      let actions = try #require(
        screen.allViews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityIdentifier() == "palette-show-actions"
        })
      try screen.click(actions)
      #expect(try screen.shows("Actions for “Beta”"))
      let back = try #require(
        screen.allViews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityIdentifier() == "palette-back"
        })
      try screen.click(back)
      #expect(try screen.shows("Beta"))
      try screen.press(keyCode: 36, characters: "\r", modifiers: .command)
      try screen.type("archive")
      try screen.press(keyCode: 36, characters: "\r")
      #expect(performed == [.sessionCommand(source: source, session: "b", id: "archive")])
    }

    @Test("Arrow keys reuse the displayed actions, and a new query searches again")
    func navigateDisplayedActions() throws {
      var searches = 0
      var performed: [PaletteTarget] = []
      let state = PaletteViewState(scope: "Server", sessions: [session("a", "Alpha")])
      let screen = OffscreenWindow(
        CommandPalette(
          state: state, commands: [],
          sessionActions: { session in
            searches += 1
            return choices(session)
          }, perform: { performed.append($0) }), width: 640, height: 520)
      defer { screen.close() }
      screen.settle()
      try screen.press(keyCode: 36, characters: "\r", modifiers: .command)
      #expect(try screen.shows("Actions for “Alpha”"))
      let initial = searches
      try screen.press(keyCode: 125, characters: "\u{F701}")
      try screen.press(keyCode: 126, characters: "\u{F700}")
      try screen.press(keyCode: 125, characters: "\u{F701}")
      try screen.press(keyCode: 36, characters: "\r")
      #expect(performed == [.sessionCommand(source: source, session: "a", id: "archive")])
      #expect(searches == initial)
      try screen.type("rename")
      try screen.press(keyCode: 36, characters: "\r")
      #expect(performed.last == .sessionCommand(source: source, session: "a", id: "rename"))
      #expect(searches == initial + "rename".count)
    }

    @Test("A verb-first search remembers the verb and requires confirming the chosen action")
    func chooseVerbFirst() throws {
      var old = session("b", "Archived work")
      old.archivedSession = true
      let state = PaletteViewState(scope: "Server", sessions: [session("a", "Alpha"), old])
      var performed: [PaletteTarget] = []
      let screen = OffscreenWindow(
        CommandPalette(state: state, commands: [], sessionActions: choices) {
          performed.append($0)
        }, width: 640, height: 520)
      defer { screen.close() }
      screen.settle()
      try screen.type("archive a session")
      try screen.press(keyCode: 36, characters: "\r")
      #expect(try screen.shows("Archive which session?"))
      #expect(try !screen.shows("Archived work"))
      try screen.press(keyCode: 36, characters: "\r")
      #expect(try screen.shows("Actions for “Alpha”"))
      #expect(performed.isEmpty)
      try screen.press(keyCode: 36, characters: "\r")
      #expect(performed == [.sessionCommand(source: source, session: "a", id: "archive")])
    }

    @Test(
      "Shared and unknown owners cannot rename, archive or delete; Leave requires known sharing")
    func ownerActions() {
      let actions = SessionListActions(
        setArchived: { _, _ in }, rename: { _, _ in }, setUnread: { _, _ in },
        delete: { _ in }, leave: { _ in })
      let menu = SessionRowMenu(
        session: SessionSummary(id: "s", title: "Session"), isUnread: false,
        isShared: true, pinLimitReached: false, projects: [], actions: actions, rename: {},
        confirmDelete: {}, confirmLeave: {}, confirmStop: {})
      let shared = menu.paletteActions(ownerIsUnknown: false)
      #expect(shared.first { $0.id == "rename" }?.isEnabled == false)
      #expect(shared.first { $0.id == "archive" }?.isEnabled == false)
      #expect(!shared.contains { $0.id == "delete" })
      #expect(shared.first { $0.id == "leave" }?.isEnabled == true)
      let unknown = menu.paletteActions(ownerIsUnknown: true)
      #expect(unknown.first { $0.id == "delete" }?.isEnabled == false)
      #expect(unknown.first { $0.id == "leave" }?.isEnabled == false)
      #expect(unknown.first { $0.id == "mark-unread" }?.isEnabled == true)
    }

    @Test("PR searches match exact linked numbers and repository URLs, including subpages")
    func pullRequestReferences() {
      var alpha = session("a", "Notes")
      var beta = session("b", "#42 in the title")
      alpha.pullRequest = PalettePullRequest(
        number: 42, url: "https://example.org/org/repo/pull/42")
      beta.pullRequest = PalettePullRequest(
        number: 420, url: "https://example.org/org/repo/pull/420")
      var state = PaletteViewState(scope: "Server", sessions: [alpha, beta])
      state.quickPickAvailable = true
      for query in ["#42", "https://EXAMPLE.org/org/REPO/pull/42/files?diff=1#file"] {
        #expect(PaletteResults.sessionMatches(state, query, .init(titles: [beta])) == [alpha])
      }
      #expect(
        PaletteResults.sessionMatches(state, "https://example.org/other/repo/pull/42", .init())
          .isEmpty)
    }
  }
#endif
