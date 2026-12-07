#if os(iOS)
  import Observation
  import OmnigentViewTesting
  import SwiftUI
  import Testing
  import UIKit

  @testable import OmnigentUIComponents

  @MainActor
  @Suite("Foldable phone Home navigation", .serialized)
  struct MobileSidebarHomeTests {
    @Observable final class Workspace {
      var inbox = SidebarCounts()
      var state = SidebarSamples.empty
      var selection: SidebarDestination?
      var section = PhoneSidebarSection.home
    }

    private struct Screen: View {
      @Bindable var workspace: Workspace

      var body: some View {
        var actions = SidebarActions(sessions: SessionListActions())
        actions.live = SidebarLive(
          rowSource: workspace, row: { _, _ in nil }, counts: { workspace.inbox })
        return SidebarView(
          state: workspace.state, selection: $workspace.selection,
          searchText: .constant(""), actions: actions
        )
        .phoneNavigation($workspace.section)
        .environment(\.hingePosture, .fullyOpen)
      }
    }

    @Test("Home opens projects, returns to live recents, and opens sessions and tools")
    func navigation() async throws {
      let workspace = Workspace()
      let pinned = SessionSummary(id: "pinned", title: "Pinned chat", updatedAt: 10, isPinned: true)
      var nested = SessionSummary(id: "nested", title: "Nested", updatedAt: 50)
      nested.isNestedMember = true
      workspace.state.list.sessions = [pinned, nested]
      workspace.state.projects = [
        SessionProject(id: "project", name: "Roadmap", sessionIds: [pinned.id])
      ]
      let window = try InProcessWindow(Screen(workspace: workspace), width: 393, height: 852)
      defer { window.close() }
      window.window.windowScene = try #require(
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
      window.window.makeKeyAndVisible()
      await window.settle()

      func home() throws -> MobileSidebarHomeController {
        try #require(
          window.views(UITableView.self).compactMap { $0.delegate as? MobileSidebarHomeController }
            .first)
      }
      try await window.activate("phone-sidebar-projects")
      await window.settle()
      #expect(workspace.section == .projects)
      #expect(window.labels.contains("Roadmap"))
      try await window.activate("phone-sidebar-back")
      await window.settle()
      let list = try home()
      #expect(list.tableView.numberOfRows(inSection: 1) == 2)
      let recent = SessionSummary(id: "recent", title: "Newest", updatedAt: 30)
      workspace.state.list.sessions.append(recent)
      await window.settle()
      #expect(try home() === list)
      #expect(list.tableView.numberOfRows(inSection: 1) == 3)
      try await window.activate("session-row-recent")
      #expect(workspace.selection == .session(recent.id))
      workspace.state.list.sessions[2].title = "Updated title"
      await window.settle()
      #expect(
        window.views(MobileSessionFaceView.self).contains { $0.title.text == "Updated title" })
      let inbox = try #require(
        list.tableView.visibleCells.first { $0.accessibilityIdentifier == "sidebar-inbox" })
      workspace.inbox = .init(inbox: 4, inboxIsAtLeast: true)
      await window.settle()
      #expect((inbox.contentConfiguration as? UIListContentConfiguration)?.secondaryText == "4+")
      try await window.activate("sidebar-inbox")
      #expect(workspace.selection == .inbox)
      try await window.activate("phone-sidebar-all-sessions")
      await window.settle()
      #expect(workspace.section == .allSessions)
      #expect(workspace.selection == .inbox)
    }
  }
#endif
