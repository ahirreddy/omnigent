#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import SwiftUI
  import Testing
  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  extension SessionListMenuTests {
    @Test("Native row menus bind to the clicked session and read available destinations at opening")
    func nativeSessionTargets() async throws {
      var state = SidebarFixture.state
      state.projects = [SessionProject(id: "work", name: "Work folder", sessionIds: [])]
      let spy = SidebarSpy(state)
      var actions = spy.actions
      var destination = SidebarGrid(id: "first", title: "First grid")
      actions.sessions.gridTargetsForMenu = { [weak spy] in
        spy?.calls.append("grid targets")
        return [destination]
      }
      actions.sessions.openInGrid = { row, target, _ in spy.calls.append("open \(row) \(target)") }
      actions.sessions.forkUnavailableReason = { _ in "Unavailable for this session" }
      let screen = OffscreenWindow(
        SidebarHarness(spy: spy, actions: actions).environment(\.usesAppKitSidebarRows, true),
        width: 350, height: 820)
      defer { screen.close() }
      await screen.settleTasks()
      let table = try #require(screen.list as? MacSidebarListView)
      let coordinator = try #require(table.delegate as? MacSidebarTable.Coordinator)
      func menu(for id: String) throws -> NSMenu {
        let row = try #require(coordinator.outline.ids.firstIndex(of: .session(id)))
        return try #require(try screen.menu(ofRow: row))
      }
      #expect(!spy.calls.contains("grid targets"))
      let beta = try menu(for: "beta")
      #expect(type(of: beta) == NSMenu.self)
      let fork = try #require(beta.item(named: "Fork"))
      #expect(
        !fork.isEnabled && fork.subtitle == "Unavailable for this session"
          && fork.toolTip == fork.subtitle)
      let first = try #require(beta.item(named: "First grid")?.submenu)
      #expect(first.items.map(\.title) == TabPaneEdge.allCases.map { "Split \($0.label)" })
      destination = SidebarGrid(id: "second", title: "Second grid")
      spy.selection = .session("gamma")
      await screen.settleTasks()
      let gamma = try menu(for: "gamma")
      #expect(gamma.item(named: "First grid") == nil && gamma.item(named: "Second grid") != nil)
      try screen.choose("Work folder", in: beta)
      first.performActionForItem(at: 0)
      try screen.choose("Copy Session ID", in: gamma)
      #expect(spy.calls.contains("move beta work") && spy.calls.contains("open beta first"))
      #expect(SystemSideEffects.pasteboard.string(forType: .string) == "gamma")
    }
  }
#endif
