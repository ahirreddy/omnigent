#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  /// The create-agent sheet: the form as typed, its problems, and each way out.
  @Suite("New session: create agent", .serialized)
  @MainActor
  struct NewSessionCreateAgentTests {
    @MainActor
    private final class Log {
      var saved: [AgentForm] = []
      var imports = 0
      var cancels = 0
    }

    private let log = Log()
    private static let harnesses = [
      AgentHarnessOption(id: "claude", label: "Claude Code"),
      AgentHarnessOption(id: "codex", label: "Codex"),
    ]

    private func open(
      title: String = "Create Custom Agent", saveLabel: String = "Create", notice: String? = nil,
      isSaving: Bool = false, errorMessage: String? = nil, imports: Bool = true,
      problem: @escaping @MainActor (AgentForm) -> String? = { _ in nil }
    ) -> OffscreenWindow<NSView> {
      let log = log
      var importBundle: (@MainActor () -> Void)?
      if imports { importBundle = { log.imports += 1 } }
      let screen = OffscreenWindow(
        ComposerSheetHost { context in
          CreateAgentSheet(
            harnesses: Self.harnesses, title: title, saveLabel: saveLabel, notice: notice,
            isSaving: isSaving, errorMessage: errorMessage, problem: problem,
            save: { log.saved.append($0) }, importBundle: importBundle,
            cancel: { log.cancels += 1 }
          ).makeView(in: context)
        })
      _ = MainLoop.settle(until: { screen.window.attachedSheet != nil })
      return screen
    }

    @Test("What's typed is what's saved, on the harness picked")
    func save() throws {
      let screen = open()
      defer { screen.close() }
      #expect(try screen.shows("Create Custom Agent"))
      try screen.type("my-agent", intoField: 0)
      try screen.type("Helps out", intoField: 1)
      try screen.type("fast", intoField: 2)
      let instructions = try #require(
        screen.allViews.lazy.compactMap { $0 as? NSTextView }.first { !$0.isFieldEditor })
      _ = screen.activeWindow.makeFirstResponder(instructions)
      try screen.type("Be brief")
      let harness = try screen.menu(at: 0)
      #expect(harness.items.map(\.title) == ["Claude Code", "Codex"])
      try screen.choose("Codex", in: harness)
      try screen.tapButton(fromEnd: 0)
      let form = try #require(log.saved.first)
      #expect(form.name == "my-agent")
      #expect(form.description == "Helps out")
      #expect(form.model == "fast")
      #expect(form.harness == "codex")
      #expect(form.instructions == "Be brief")
      #expect(form.mcpServers.isEmpty)
    }

    @Test("The rule shows only once a name is typed, and always blocks saving")
    func problem() async throws {
      let screen = open(problem: { _ in "Names need letters" })
      defer { screen.close() }
      #expect(try !screen.shows("Names need letters"))
      try screen.type("!", intoField: 0)
      await screen.settleTasks()
      #expect(try screen.shows("Names need letters"))
      // The disabled save isn't listed, so the last button is Cancel.
      try screen.tapButton(fromEnd: 0)
      #expect(log.saved.isEmpty)
      #expect(log.cancels == 1)
    }

    @Test("A failed save says why, over the rule")
    func errorMessage() throws {
      let screen = open(errorMessage: "Name taken", problem: { _ in "Rule" })
      defer { screen.close() }
      #expect(try screen.shows("Name taken"))
      #expect(try !screen.shows("Rule"))
    }

    @Test("While saving only Cancel still works")
    func saving() throws {
      let screen = open(isSaving: true)
      defer { screen.close() }
      #expect(screen.allViews.contains { $0 is NSProgressIndicator })
      try screen.clickEveryButton()
      #expect(log.saved.isEmpty)
      #expect(log.imports == 0)
      #expect(log.cancels == 1)
    }

    @Test("A notice, title and save label can be the caller's")
    func customWords() throws {
      let screen = open(title: "Edit Agent", saveLabel: "Save", notice: "Changes apply next run")
      defer { screen.close() }
      #expect(try screen.shows("Edit Agent"))
      #expect(try screen.shows("Save"))
      #expect(try screen.shows("Changes apply next run"))
    }

    @Test("Import Bundle imports; without a handler it isn't there")
    func importBundle() throws {
      let screen = open()
      defer { screen.close() }
      let controls = screen.buttons.count
      #expect(try screen.shows("Import Bundle\u{2026}"))
      screen.scrollToEnd()
      try screen.clickElement("create-agent-import")
      #expect(log.imports == 1)

      let bare = open(imports: false)
      defer { bare.close() }
      #expect(bare.buttons.count == controls - 1)
    }

    private func typeDetails(_ value: String, in screen: OffscreenWindow<NSView>) throws {
      let editors = screen.allViews.compactMap { $0 as? NSTextView }.filter {
        !$0.isFieldEditor && $0.isEditable
      }
      #expect(editors.count == 2)
      let details = try #require(editors.last)
      _ = screen.activeWindow.makeFirstResponder(details)
      try screen.type(value)
    }

    @Test("An MCP server is added, filled in for its transport, and removed")
    func mcpServers() async throws {
      let screen = open()
      defer { screen.close() }
      #expect(try screen.shows("Add MCP Server"))
      #expect(!screen.fields.contains { $0.placeholderString == "Server name" })
      let before = screen.fields.count
      screen.scrollToEnd()
      try screen.clickElement("create-agent-add-mcp")
      await screen.settleTasks()
      screen.scrollToEnd()
      #expect(screen.fields.count == before + 3)
      #expect(screen.fields.contains { $0.placeholderString == "Server name" })
      #expect(try screen.shows("KEY=value, one per line"))
      try screen.type("files", intoField: before)
      try screen.type("npx", intoField: before + 1)
      try screen.type("-y server", intoField: before + 2)
      try typeDetails("A=1", in: screen)
      await screen.settleTasks()
      try screen.tapButton(fromEnd: 0)
      let stdio = try #require(log.saved.last?.mcpServers.first)
      #expect(stdio.name == "files")
      #expect(stdio.transport == .stdio)
      #expect(stdio.command == "npx")
      #expect(stdio.arguments == "-y server")
      #expect(stdio.environment == "A=1")

      // The harness picker comes first, then this row's transport.
      let transport = try screen.menu(at: 1)
      #expect(transport.items.map(\.title) == ["Local (stdio)", "HTTP"])
      try screen.choose("HTTP", in: transport)
      await screen.settleTasks()
      screen.scrollToEnd()
      #expect(screen.fields.contains { $0.placeholderString == "https://example.com/mcp" })
      try screen.type("https://a.test/mcp", intoField: before + 1)
      try typeDetails("Authorization: x", in: screen)
      await screen.settleTasks()
      try screen.tapButton(fromEnd: 0)
      let http = try #require(log.saved.last?.mcpServers.first)
      #expect(http.transport == .http)
      #expect(http.url == "https://a.test/mcp")
      #expect(http.headers == "Authorization: x")
    }

    @Test("Remove takes the server's row away")
    func mcpRemove() async throws {
      let screen = open()
      defer { screen.close() }
      let before = screen.fields.count
      screen.scrollToEnd()
      try screen.clickElement("create-agent-add-mcp")
      await screen.settleTasks()
      screen.scrollToEnd()
      try screen.clickElement("create-agent-remove-mcp")
      await screen.settleTasks()
      #expect(screen.fields.count == before)
      #expect(!screen.fields.contains { $0.placeholderString == "Server name" })
      try screen.tapButton(fromEnd: 0)
      #expect(log.saved.last?.mcpServers.isEmpty == true)
    }
  }
#endif
