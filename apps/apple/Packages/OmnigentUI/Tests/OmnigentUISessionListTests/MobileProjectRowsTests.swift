#if os(iOS) && DEBUG
  import Foundation
  import OmnigentViewTesting
  import SwiftUI
  import Testing
  import UIKit

  @testable import OmnigentUIComponents

  extension MobileSessionRowTests {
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
      ).defaultAppStorage(defaults)
      let host = UIHostingController(rootView: sidebar)
      var result: Result<InProcessWindow, any Error>?
      let builds = RenderTally.recording {
        result = Result {
          try InProcessWindow(
            controller: host, width: CGFloat(width), height: 600,
            horizontalSizeClass: width == 393 ? .compact : .regular)
        }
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
