#if os(iOS) && DEBUG
  import Foundation
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing
  import UIKit

  @testable import OmnigentUIComponents

  extension MobileSessionRowTests {
    private func projectWindow(
      _ sidebar: SidebarView, defaults: UserDefaults, width: Int
    ) throws -> InProcessWindow {
      var context = NativeViewContext()
      context.settingsDefaults = defaults
      return try InProcessWindow(
        view: sidebar.makeView(in: context), width: CGFloat(width), height: 600,
        horizontalSizeClass: width == 393 ? .compact : .regular)
    }

    @Test(
      "Offscreen project headers defer their folder model at phone and tablet widths",
      arguments: [393, 1024])
    func projectListViewport(width: Int) async throws {
      let sessions = (0..<100).map {
        SessionSummary(id: "session-\($0)", title: "Session \($0)", updatedAt: Int64(100 - $0))
      }
      let projects = sessions.map {
        SessionProject(id: "project-\($0.id)", name: $0.title, sessionIds: [$0.id])
      }
      let suite = "folders-\(UUID().uuidString)"
      let defaults = try #require(UserDefaults(suiteName: suite))
      defer { defaults.removePersistentDomain(forName: suite) }
      let sidebar = SidebarView(
        state: .init(list: .init(sessions: sessions), projects: projects),
        selection: .constant(nil), searchText: .constant(""), actions: .init(sessions: .init())
      )
      var result: Result<InProcessWindow, any Error>?
      let builds = RenderTally.recording {
        result = Result { try projectWindow(sidebar, defaults: defaults, width: width) }
      }
      let screen = try #require(result).get()
      defer { screen.close() }
      let folders = try #require(builds["project folder model"])
      #expect(folders < projects.count)
      await screen.settle()
      let row = 45
      let viewport = try #require(ProjectViewport(in: screen, projects: projects.count, row: row))
      await screen.settle()
      let anchor = viewport.position()
      let toggle = "sidebar-project-toggle-\(projects[row].id)"
      try await screen.activate(toggle)
      #expect(viewport.count() == projects.count + 1)
      #expect(try screen.value(of: toggle) == "Expanded")
      #expect(abs(viewport.position() - anchor) < 1)
      try await screen.activate(toggle)
      #expect(viewport.count() == projects.count)
      #expect(try screen.value(of: toggle) == "Collapsed")
      #expect(abs(viewport.position() - anchor) < 1)
    }

    @Test(
      "A hidden project member updates its folder badge without rereading its siblings",
      arguments: [393, 1024])
    func hiddenProjectActivity(width: Int) async throws {
      let sessions = (0..<120).map {
        SessionSummary(id: "member-\($0)", title: "Member \($0)", updatedAt: Int64(200 - $0))
      }
      let project = SessionProject(id: "project", name: "Work", sessionIds: sessions.map(\.id))
      var changing = try #require(sessions.last)
      let live = LiveRow()
      changing.attention = .needsYou
      live.row = SidebarRowContent(session: changing, requests: 2)
      var reads: [String] = []
      var actions = SidebarActions(sessions: .init())
      actions.live = SidebarLive(
        row: { id, _ in
          reads.append(id)
          return id == changing.id ? live.row : nil
        }, counts: { .init() })
      let suite = "activity-\(UUID().uuidString)"
      let defaults = try #require(UserDefaults(suiteName: suite))
      defer { defaults.removePersistentDomain(forName: suite) }
      let sidebar = SidebarView(
        state: .init(list: .init(sessions: sessions), projects: [project]),
        selection: NativeValue(get: { live.selection }, set: { live.selection = $0 }),
        searchText: .constant(""), actions: actions
      )
      let screen = try projectWindow(sidebar, defaults: defaults, width: width)
      defer { screen.close() }
      await screen.settle()
      func checkUpdate(_ count: Int) async {
        reads.removeAll()
        live.row?.requests = count
        await screen.settle()
        let expected = "Needs you, \(count) requests"
        #expect(screen.labels.contains { $0.contains(expected) })
        #expect(Set(reads) == [changing.id])
      }
      await checkUpdate(3)
      try await screen.activate("sidebar-project-toggle-project")
      live.selection = .session("member-2")
      let viewport = try #require(ProjectViewport(in: screen, projects: 12, row: 11))
      await screen.settle()
      let anchor = viewport.position()
      await checkUpdate(4)
      #expect(abs(viewport.position() - anchor) < 1)
      let more = try screen.element("project-show-more-project")
      #expect(more.accessibilityLabel == "Show more, Needs you, 4 requests")
      #expect(more.accessibilityTraits.contains(.button))
      try await screen.activate("project-show-more-project")
      #expect(viewport.count() == 22)
      #expect(live.selection == .session("member-2"))
    }

    /// The displayed header's position in the list viewport, independent of offscreen estimates.
    private struct ProjectViewport {
      let count: () -> Int
      let position: () -> CGFloat

      init?(in screen: InProcessWindow, projects: Int, row: Int) {
        if let table = screen.views(UITableView.self).first,
          let section = (0..<table.numberOfSections).first(where: {
            table.numberOfRows(inSection: $0) == projects
          })
        {
          let path = IndexPath(row: row, section: section)
          table.scrollToRow(at: path, at: .middle, animated: false)
          count = { table.numberOfRows(inSection: section) }
          position = { table.rectForRow(at: path).minY - table.contentOffset.y }
        } else if let list = screen.views(UICollectionView.self).first,
          let section = (0..<list.numberOfSections).first(where: {
            list.numberOfItems(inSection: $0) == projects
          })
        {
          let path = IndexPath(item: row, section: section)
          list.scrollToItem(at: path, at: .centeredVertically, animated: false)
          count = { list.numberOfItems(inSection: section) }
          position = {
            (list.layoutAttributesForItem(at: path)?.frame.minY ?? .infinity) - list.contentOffset.y
          }
        } else {
          return nil
        }
      }
    }
  }
#endif
