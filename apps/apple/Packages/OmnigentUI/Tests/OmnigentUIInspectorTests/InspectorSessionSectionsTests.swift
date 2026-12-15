#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @Suite("Inspector: the session panel's lists", .serialized)
  @MainActor
  struct InspectorSessionSectionsTests {
    private let files = EventSection(
      id: "files-a", title: "Files", summary: "4 files in repo",
      details: [
        DetailSection(id: "1", title: "src/new.swift", text: "added"),
        DetailSection(id: "2", title: "src/gone.swift", text: "deleted"),
        DetailSection(id: "3", title: "src/moved.swift", text: "renamed"),
        DetailSection(id: "4", title: "src/edit.swift", text: "modified"),
      ])

    @Test("Changed files show name, letter, folder and the section's summary")
    func changedFiles() throws {
      let screen = inspectorPanel([files])
      defer { screen.close() }
      #expect(try screen.shows("Changed Files"))
      let table = try #require(screen.allViews.compactMap { $0 as? MacSessionFileTable }.first)
      let cells = (0..<table.numberOfRows).compactMap {
        table.view(atColumn: 0, row: $0, makeIfNecessary: false) as? MacSessionFileCell
      }
      let labels = cells.map { $0.subviews.compactMap { ($0 as? NSTextField)?.stringValue } }
      #expect(
        labels == [
          ["A", "new.swift", "src"], ["D", "gone.swift", "src"],
          ["R", "moved.swift", "src"], ["M", "edit.swift", "src"],
        ])
      #expect(try screen.shows("4 files in repo"))
    }

    @Test("A long file section scrolls with the rest of Info and reuses visible rows")
    func longFileSection() async throws {
      let count = 180
      let details = (0..<count).map {
        DetailSection(id: "file-\($0)", title: "Sources/Part\($0).swift", text: "modified")
      }
      let section = EventSection(
        id: "files-many", title: "Files", summary: "A large change", details: details)
      let screen = inspectorPanel([section])
      defer { screen.close() }
      await screen.settleTasks()
      let table = try #require(screen.allViews.compactMap { $0 as? MacSessionFileTable }.first)
      #expect(table.numberOfRows == count)
      #expect(table.bounds.height >= table.rowHeight * CGFloat(count))
      let first = try #require(
        table.view(atColumn: 0, row: 0, makeIfNecessary: false) as? MacSessionFileCell)
      #expect(first.accessibilityLabel() == "Sources/Part0.swift, modified")
      #expect(screen.allViews.compactMap { $0 as? MacSessionFileCell }.count < count / 2)
      table.scrollToVisible(table.rect(ofRow: count - 1))
      await screen.settleTasks()
      let end = try #require(
        table.view(atColumn: 0, row: count - 1, makeIfNecessary: false) as? MacSessionFileCell)
      #expect(end.toolTip == "Sources/Part179.swift")
      #expect(end.accessibilityCustomActions()?.map(\.name) == ["Copy Path"])
      let point = NSPoint(x: 24, y: end.bounds.midY)
      let menu = try #require(try screen.contextMenu(at: end.convert(point, to: screen.host)))
      #expect(menu.item(named: "Copy Path")?.representedObject as? String == end.toolTip)

      var update = SectionReading.changedFiles(section)
      update[count - 1] = .init(path: "Sources/Renamed.swift", status: "renamed")
      table.show(update)
      await screen.settleTasks()
      let renamed = try #require(
        table.view(atColumn: 0, row: count - 1, makeIfNecessary: false) as? MacSessionFileCell)
      #expect(renamed.accessibilityLabel() == "Sources/Renamed.swift, renamed")
      #expect(
        menu.item(named: "Copy Path")?.representedObject as? String == "Sources/Part179.swift")
    }

    @Test("A changed files section with no list shows its summary alone")
    func changedFilesSummaryOnly() throws {
      let screen = inspectorPanel([EventSection(id: "files-a", title: "", summary: "Nothing yet")])
      defer { screen.close() }
      #expect(try screen.shows("Nothing yet"))
    }

    @Test("A changed file's menu copies its path")
    func copyPath() throws {
      let screen = inspectorPanel([files])
      defer { screen.close() }
      let cell = try #require(
        screen.allViews.compactMap { $0 as? MacSessionFileCell }.first {
          $0.toolTip == "src/new.swift"
        })
      let menu = try #require(try screen.contextMenu(of: cell))
      try screen.choose("Copy Path", in: menu)
      #expect(SystemSideEffects.pasteboard.string(forType: .string) == "src/new.swift")
    }

    @Test("A subagent's row opens its session")
    func subagent() throws {
      var opened: [String] = []
      var actions = ConversationActions()
      actions.openSession = { opened.append($0) }
      let screen = inspectorPanel(
        [EventSection(id: "child-a", title: "Tester", summary: "Running", sessionId: "child-1")],
        actions: actions)
      defer { screen.close() }
      #expect(try screen.shows("Subagents"))
      let button = try #require(
        screen.allViews.compactMap { $0 as? MacInspectorResourceButton }.first)
      #expect(button.accessibilityLabel() == "Tester, Running")
      #expect(button.accessibilityHelp() == "Opens the subagent session")
      try screen.click(button)
      #expect(opened == ["child-1"])
    }

    @Test("A subagent with no session opens nothing")
    func subagentWithoutSession() throws {
      var opened: [String] = []
      var actions = ConversationActions()
      actions.openSession = { opened.append($0) }
      let screen = inspectorPanel(
        [EventSection(id: "child-a", title: "Tester", summary: "Starting")], actions: actions)
      defer { screen.close() }
      let button = try #require(
        screen.allViews.compactMap { $0 as? MacInspectorResourceButton }.first)
      #expect(button.accessibilityLabel() == "Tester, Starting")
      try screen.click(button)
      #expect(opened.isEmpty)
    }

    @Test("Without a way to open sessions the subagent button is disabled")
    func subagentDisabled() throws {
      let screen = inspectorPanel([
        EventSection(id: "child-a", title: "Tester", summary: "Running", sessionId: "child-1")
      ])
      defer { screen.close() }
      let button = try #require(
        screen.allViews.compactMap { $0 as? MacInspectorResourceButton }.first)
      #expect(button.accessibilityLabel() == "Tester, Running")
      #expect(!button.isEnabled)
      #expect(!button.accessibilityPerformPress())
    }

    @Test("A refreshed subagent keeps keyboard focus and opens its current session")
    func subagentRefresh() async throws {
      let model = EditedValue(
        ConversationViewState(
          header: SessionHeader(id: "parent", title: "Parent"), rows: [],
          sections: [EventSection(id: "child-a", title: "Tester", summary: "Starting")]))
      let opened = EditedValue<[String]>([])
      func inspector() -> SessionInspectorView {
        var actions = ConversationActions()
        actions.openSession = { opened.value.append($0) }
        return SessionInspectorView(state: model.value, actions: actions)
      }
      let view = inspector().makeView()
      let screen = OffscreenWindow(view, width: 360, height: 420)
      defer { screen.close() }
      await screen.settleTasks()
      func button() -> MacInspectorResourceButton? {
        screen.allViews.compactMap { $0 as? MacInspectorResourceButton }.first {
          $0.accessibilityIdentifier() == "inspector-section-child-a"
        }
      }
      let original = try #require(button())
      #expect(screen.window.makeFirstResponder(original))
      model.value.sections[0].summary = "Ready"
      model.value.sections[0].sessionId = "session-a"
      inspector().update(view, in: .init())
      await screen.settleTasks()
      #expect(button() === original)
      #expect(screen.window.firstResponder === original)
      #expect(original.accessibilityLabel() == "Tester, Ready")
      try screen.press(keyCode: 124, characters: "\u{F703}")
      #expect(opened.value.isEmpty)
      #expect(original.accessibilityPerformPress())
      #expect(opened.value == ["session-a"])
    }

    @Test("Environment sections list sandbox, MCP, terminals and resources")
    func environment() throws {
      let screen = inspectorPanel([
        EventSection(id: "sandbox", title: "Sandbox", summary: "Read only"),
        EventSection(id: "mcp", title: "MCP", summary: "2 servers"),
        EventSection(id: "terminal-pending", title: "Terminal", summary: "Waiting"),
        EventSection(id: "resource-1", title: "Data", summary: "1 file"),
      ])
      defer { screen.close() }
      #expect(try screen.shows("Environment"))
      let cells = screen.allViews.compactMap { $0 as? MacInspectorResourceCell }
      #expect(
        Set(cells.compactMap { $0.accessibilityLabel() }) == [
          "Sandbox, Read only", "MCP, 2 servers", "Terminal, Waiting", "Data, 1 file",
        ])
      #expect(try !screen.shows("Other"))
    }

    @Test("Unknown sections go under Other, and a section with details expands to show them")
    func other() throws {
      let screen = inspectorPanel([
        EventSection(id: "custom", title: "Custom", summary: "Value"),
        EventSection(
          id: "details", title: "Detailed", summary: "More",
          details: [DetailSection(id: "d", title: "Inner", text: "Inner text")]),
      ])
      defer { screen.close() }
      #expect(try screen.shows("Other"))
      let cells = screen.allViews.compactMap { $0 as? MacInspectorResourceCell }
      #expect(cells.contains { $0.accessibilityLabel() == "Custom, Value" })
      let button = try #require(
        cells.map(\.button).first { $0.accessibilityLabel() == "Detailed, More" })
      #expect(try !screen.shows("Inner text"))
      try screen.click(button)
      screen.settle(0.1)
      #expect(try screen.shows("Inner text"))
    }

    @Test("Lifecycle history counts its rows and opens to show them")
    func lifecycle() throws {
      let screen = inspectorPanel(rows: [
        Row(
          id: "a", role: .tool, activity: Activity(kind: .command, title: "Started"),
          isActivityOnly: true),
        Row(
          id: "b", role: .tool,
          activity: Activity(
            kind: .clientTask, title: "Stopped", status: "completed",
            details: [DetailSection(id: "d", title: "Log", text: "Task finished")]),
          isActivityOnly: true),
        Row(id: "c", role: .user, text: "Hi"),
      ])
      defer { screen.close() }
      let history = try #require(
        screen.allViews.compactMap { $0 as? MacPressButton }.first {
          $0.accessibilityIdentifier() == "inspector-lifecycle"
        })
      #expect(history.title == "Lifecycle history (2)")
      #expect(try !screen.shows("Started"))
      try screen.click(history)
      screen.settle(0.1)
      let cells = screen.allViews.compactMap { $0 as? MacInspectorResourceCell }
      #expect(cells.map { $0.accessibilityIdentifier() } == ["activity-b", "activity-a"])
      #expect(cells.last?.accessibilityLabel() == "Started")
      let button = try #require(cells.first?.button)
      #expect(button.accessibilityIdentifier() == "activity-toggle-b")
      #expect(button.accessibilityLabel() == "Stopped, Completed")
      try screen.click(button)
      screen.settle(0.1)
      #expect(button.accessibilityLabel()?.contains("Nothing runs on this device.") == true)
      #expect(try screen.shows("Task finished"))
      try screen.click(button)
      screen.settle(0.1)
      #expect(try !screen.shows("Task finished"))
    }
  }
#endif
