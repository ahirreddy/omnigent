#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @Suite("Server settings window, clicked", .serialized)
  @MainActor
  struct SettingsServerViewTests {
    private let log = ActionLog()
    private let server = EditedValue<String?>("one")
    private let pane = EditedValue<ServerSettingsPane?>(nil)

    private var actions: ServerSettingsActions {
      var actions = ServerSettingsActions()
      let log = log
      actions.load = { log.record("load \($0.rawValue)") }
      actions.setHarnessEnabled = { log.record("harness \($0.id) \($1)") }
      return actions
    }

    private func state(
      panes: [ServerSettingsPane] = ServerSettingsPane.allCases
    ) -> ServerSettingsViewState {
      var state = ServerSettingsViewState(
        servers: [
          ServerChoice(id: "one", name: "One", url: "https://one.test"),
          ServerChoice(id: "two", name: "Two", url: "https://two.test"),
        ],
        panes: panes)
      state.harnesses = [
        ServerHarness(id: "codex", name: "Codex", harness: "codex", isEnabled: true, note: "Set up")
      ]
      return state
    }

    private func screen(
      _ state: ServerSettingsViewState, actions: ServerSettingsActions? = nil,
      hosted: @escaping @MainActor (ServerSettingsPane) -> NSView? = { _ in nil }
    ) -> OffscreenWindow<NSView> {
      SystemSideEffects.reset()
      let server = server
      let pane = pane
      return OffscreenWindow(
        ServerSettingsView(
          state: state, selectedServer: server.binding, selectedPane: pane.binding,
          actions: actions ?? self.actions, hostedPane: hosted
        ).makeView(), width: 900, height: 700)
    }

    @Test(
      "each pane shows when selected, and loads when shown",
      arguments: [
        (ServerSettingsPane.account, "Change password"),
        (.harnesses, "Codex"),
        (.customAgents, "Custom agents are not available here."),
        (.mcp, "No MCP services."),
        (.integrations, "No integrations."),
        (.sessions, "Title instructions"),
        (.git, "Worktrees"),
        (.importSessions, "No machine is online."),
        (.members, "No members."),
        (.policies, "No default policies."),
        (.archived, "No archived sessions."),
      ])
    func panes(pane selected: ServerSettingsPane, text: String) async throws {
      pane.value = selected
      let screen = screen(state())
      defer { screen.close() }
      try await screen.letTasksRun()
      #expect(try screen.shows(text))
      #expect(log.entries == ["load \(selected.rawValue)"])
    }

    @Test("the sidebar's sections keep Customize, Admin and Archived apart, each pane once")
    func sidebar() throws {
      let screen = screen(state())
      defer { screen.close() }
      let shown = try screen.shownText()
      #expect(shown.contains("Admin"))
      #expect(shown.contains("Customize"))
      for pane in ServerSettingsPane.allCases {
        #expect(shown.contains(pane.title), "\(pane)")
      }
    }

    @Test("a pane this server doesn't offer falls back to its first")
    func unavailablePane() async throws {
      pane.value = .members
      let screen = screen(state(panes: [.git, .mcp]))
      defer { screen.close() }
      try await screen.letTasksRun()
      #expect(log.entries == ["load git"])
      #expect(try !screen.shows("Admin"))
    }

    @Test("title instructions show the saved count and Clear, or the failure with Retry")
    func titleInstructions() async throws {
      pane.value = .sessions
      var state = state(panes: [.sessions])
      state.titleInstructions = .ready(saved: "Use French.", maxChars: 4000)
      var actions = actions
      actions.saveTitleInstructions = { _ in true }
      let ready = screen(state, actions: actions)
      try await ready.letTasksRun()
      #expect(try ready.shows("11 / 4000 characters"))
      #expect(try ready.shows("Clear"))
      ready.close()

      state.titleInstructions = .ready(saved: "Too long", maxChars: 3)
      let long = screen(state, actions: actions)
      try await long.letTasksRun()
      #expect(try long.shows("8 / 3 characters \u{2014} shorten to save"))
      long.close()

      state.titleInstructions = .failed
      let failed = screen(state)
      defer { failed.close() }
      try await failed.letTasksRun()
      #expect(try failed.shows("Couldn't load your title instructions."))
      #expect(try failed.shows("Retry"))
    }

    @Test("no panes at all asks to sign in, and loads nothing")
    func noPanes() async throws {
      let screen = screen(state(panes: []))
      defer { screen.close() }
      try await screen.letTasksRun()
      #expect(try screen.shows("Sign in to a server to see its settings."))
      #expect(log.entries.isEmpty)
    }

    @Test("an error shows over the pane, which stays usable")
    func errorOverPane() throws {
      var state = state(panes: [.git])
      state.errorMessage = "The server is unreachable"
      state.isLoading = true
      let screen = screen(state)
      defer { screen.close() }
      #expect(try screen.shows("The server is unreachable"))
      #expect(try screen.shows("Worktrees"))
    }

    @Test("a save in progress disables the pane's controls")
    func saving() throws {
      var state = state(panes: [.harnesses])
      state.isSaving = true
      let screen = screen(state)
      defer { screen.close() }
      let toggle = try #require(screen.switches.first)
      try screen.click(toggle)
      #expect(!log.entries.contains { $0.hasPrefix("harness") })
    }

    @Test("a harness switch sends that harness, and shows its note")
    func harnessToggle() throws {
      pane.value = .harnesses
      let screen = screen(state())
      defer { screen.close() }
      #expect(try screen.shows("Set up"))
      try screen.click(try #require(screen.switches.first))
      #expect(log.entries.contains("harness codex false"))
    }

    @Test("without the action, a harness switch can't change")
    func harnessWithoutAction() throws {
      pane.value = .harnesses
      let screen = screen(state(), actions: ServerSettingsActions())
      defer { screen.close() }
      #expect(screen.switches.first?.isEnabled == false)
    }

    @Test("a pane the host draws replaces the built-in one, and only that pane")
    func hostedPane() throws {
      pane.value = .git
      let screen = screen(state()) { pane in
        pane == .git ? NSTextField(labelWithString: "Host's own Git") : nil
      }
      defer { screen.close() }
      #expect(try screen.shows("Host's own Git"))
      #expect(try !screen.shows("Worktrees"))
    }

    @Test("the server picker chooses the server, and the pane reloads for it")
    func serverPicker() async throws {
      pane.value = .git
      let screen = screen(state())
      defer { screen.close() }
      try await screen.letTasksRun()
      #expect(log.entries == ["load git"])
      let picker = try #require(
        screen.allViews.compactMap { $0 as? NSPopUpButton }.first {
          $0.accessibilityIdentifier() == "server-settings-picker"
        })
      #expect(picker.title == "One")
      try screen.withAccessibilityTree {
        let element = try screen.accessibilityElement("server-settings-picker")
        #expect(element.value(forKey: "accessibilityRole") as? String == "AXPopUpButton")
      }
      try screen.choose("Two", inPopUp: picker)
      #expect(server.value == "two")
      try await screen.letTasksRun()
      #expect(log.entries == ["load git", "load git"], "the same pane, read from the new server")
    }

    /// The middle of the sidebar row that draws this title.
    private func rowPoint(
      titled title: String, in screen: OffscreenWindow<NSView>
    ) throws -> CGPoint {
      let list = try #require(screen.list)
      let row = try (0..<list.numberOfRows).first { row in
        guard let view = list.rowView(atRow: row, makeIfNecessary: false) else { return false }
        return try screen.shownText(under: view).contains(title)
      }
      return try screen.center(ofRow: try #require(row, "no row titled \(title)"))
    }

    @Test("clicking a pane's row in the sidebar shows and loads that pane")
    func paneRowClick() async throws {
      SystemSideEffects.reset()
      let server = server
      // The view keeps the pane itself, as a window's state does for the app.
      let screen = OffscreenWindow(
        ServerSettingsView(state: state(), selectedServer: server.binding, actions: actions)
          .makeView(),
        width: 900, height: 700)
      defer { screen.close() }
      try await screen.letTasksRun()
      #expect(log.entries == ["load account"])
      #expect(try !screen.shows("No MCP services."))
      try screen.click(try rowPoint(titled: ServerSettingsPane.mcp.title, in: screen))
      // The list reports its selection a moment after the click.
      for _ in 0..<40 where log.entries.count < 2 { try await screen.letTasksRun() }
      #expect(try screen.shows("No MCP services."))
      #expect(try !screen.shows("Change password"))
      #expect(log.entries == ["load account", "load mcp"])
    }

    @Test("the panes leave the window's toolbar and title to the Settings tabs")
    func leavesTheWindowsToolbarAlone() async throws {
      pane.value = .git
      let screen = screen(state())
      defer { screen.close() }
      try await screen.letTasksRun()
      #expect(screen.window.toolbar?.items.isEmpty ?? true)
      #expect(screen.window.title != ServerSettingsPane.git.title)
    }

    @Test("without a binding the view keeps its own pane")
    func localPane() async throws {
      SystemSideEffects.reset()
      let server = server
      let screen = OffscreenWindow(
        ServerSettingsView(state: state(), selectedServer: server.binding, actions: actions)
          .makeView(),
        width: 900, height: 700)
      defer { screen.close() }
      try await screen.letTasksRun()
      #expect(log.entries == ["load account"])
    }
  }

  extension SettingsServerViewTests {
    @Test("keyboard traversal skips headings and VoiceOver selects the pane it names")
    func paneNavigation() async throws {
      let screen = screen(state(panes: [.git, .harnesses, .customAgents, .members, .archived]))
      defer { screen.close() }
      try await screen.letTasksRun()
      let table = try #require(screen.list)
      #expect(screen.activeWindow.makeFirstResponder(table))
      try screen.press(keyCode: 125, characters: "\u{F701}")
      try await screen.letTasksRun()
      #expect(pane.value == .harnesses)
      #expect(screen.activeWindow.firstResponder === table)
      try screen.withAccessibilityTree {
        let row = try #require(
          try screen.accessibilityElement("server-settings-pane-members")
            as? any NSAccessibilityProtocol)
        #expect(row.accessibilityLabel() == ServerSettingsPane.members.title)
        #expect(row.accessibilityPerformPress())
      }
      try await screen.letTasksRun()
      #expect(pane.value == .members)
      #expect(log.entries == ["load git", "load harnesses", "load members"])
      pane.value = .archived
      try await screen.letTasksRun()
      #expect(try screen.shows("No archived sessions."))
      let selected = try #require(
        table.view(atColumn: 0, row: table.selectedRow, makeIfNecessary: false))
      #expect(selected.accessibilityIdentifier() == "server-settings-pane-archived")
    }

  }
#endif
