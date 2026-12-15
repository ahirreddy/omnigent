#if os(iOS)
  import Observation
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing
  import UIKit

  @testable import OmnigentUIComponents

  extension MobileSidebarHomeTests {
    @Test("All Sessions retains the chat across disclosure, page changes and live updates")
    func allSessions() async throws {
      let workspace = Workspace()
      workspace.section = .allSessions
      workspace.state.list.sessions = [SessionSummary(id: "chat", title: "Discussion")]
      let suite = "all-sessions-\(UUID().uuidString)"
      let defaults = try #require(UserDefaults(suiteName: suite))
      defer { defaults.removePersistentDomain(forName: suite) }
      let window = try InProcessWindow(
        view: home(workspace, defaults: defaults), width: 393, height: 1000)
      defer { window.close() }
      await window.settle()
      let table = try #require(
        window.views(UITableView.self).first { $0.delegate is MobileAllSessionsController })
      try await window.activate("session-row-chat")
      #expect(workspace.selection == .session("chat"))
      workspace.state.list.sessions[0].title = "Updated discussion"
      await window.settle()
      let cell = try #require(
        table.visibleCells.compactMap { $0 as? MobileRecentSessionCell }.first)
      #expect(cell.accessibilityLabel?.contains("Updated discussion") == true)
      let disclosure = "sidebar-disclosure-Sessions"
      try await window.activate(disclosure)
      #expect(!window.shows("session-row-chat"))
      #expect(workspace.selection == .session("chat"))
      try await window.activate("phone-sidebar-back")
      try await window.activate("phone-sidebar-all-sessions")
      #expect(try window.value(of: disclosure) == "Collapsed")
      try await window.activate(disclosure)
      #expect(window.shows("session-row-chat"))
      #expect(workspace.selection == .session("chat"))
      try await window.activate("sidebar-inbox")
      #expect(workspace.selection == .inbox)
    }

    @Test("A session prefetched before a model update receives the current title on display")
    func prefetchedRow() async throws {
      let workspace = Workspace()
      workspace.section = .allSessions
      workspace.state.list.sessions = [SessionSummary(id: "chat", title: "First title")]
      let window = try InProcessWindow(view: home(workspace), width: 393, height: 1000)
      defer { window.close() }
      await window.settle()
      let table = try #require(
        window.views(UITableView.self).first { $0.delegate is MobileAllSessionsController })
      let controller = try #require(table.delegate as? MobileAllSessionsController)
      let visible = try #require(table.visibleCells.first { $0 is MobileRecentSessionCell })
      let path = try #require(table.indexPath(for: visible))
      let prepared = MobileRecentSessionCell(style: .default, reuseIdentifier: nil)
      controller.refresh(prepared, at: path)
      #expect(prepared.accessibilityLabel?.contains("First title") == true)
      workspace.state.list.sessions[0].title = "Second title"
      await window.settle()
      controller.tableView(table, willDisplay: prepared, forRowAt: path)
      #expect(prepared.accessibilityLabel?.contains("Second title") == true)
    }

    @Test("Project search keeps the expanded rows and selection when matches change")
    func projectDirectory() async throws {
      let workspace = Workspace()
      workspace.section = .projects
      workspace.state.list.sessions = [SessionSummary(id: "chat", title: "Discussion")]
      workspace.state.projects = [
        SessionProject(id: "design", name: "Design", sessionIds: ["chat"]),
        SessionProject(id: "review", name: "Review", sessionIds: []),
      ]
      let suite = "directory-\(UUID().uuidString)"
      let defaults = try #require(UserDefaults(suiteName: suite))
      defer { defaults.removePersistentDomain(forName: suite) }
      let window = try InProcessWindow(
        view: home(workspace, defaults: defaults), width: 393, height: 852)
      defer { window.close() }
      await window.settle()
      let table = try #require(
        window.views(UITableView.self).first {
          $0.delegate is MobileProjectDirectoryController
        })
      let field = try #require(
        window.views(UISearchTextField.self).first {
          $0.accessibilityIdentifier == "phone-project-search"
        })
      func filter(_ query: String) async {
        field.text = query
        field.sendActions(for: .editingChanged)
        await window.settle()
      }
      #expect(table.numberOfRows(inSection: 0) == 2)
      try await window.activate("sidebar-project-toggle-design")
      await window.settle()
      #expect(table.numberOfRows(inSection: 0) == 3)
      await filter("  DES  ")
      #expect(table.numberOfRows(inSection: 0) == 2)
      try await window.activate("session-row-chat")
      #expect(workspace.selection == .session("chat"))
      await filter("No results")
      #expect(window.labels.contains("No matching projects"))
      await filter("")
      #expect(table.numberOfRows(inSection: 0) == 3)
      #expect(try window.value(of: "sidebar-project-toggle-design") == "Expanded")
      try await window.activate("sidebar-project-toggle-design")
      #expect(workspace.selection == .session("chat"))
    }

  }
#endif
