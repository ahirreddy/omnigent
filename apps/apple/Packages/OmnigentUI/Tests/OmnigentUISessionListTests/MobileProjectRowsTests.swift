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
        SessionSummary(id: "session-\\($0)", title: "Session \\($0)", updatedAt: Int64(100 - $0))
      }
      let projects = sessions.map {
        SessionProject(id: "project-\\($0.id)", name: $0.title, sessionIds: [$0.id])
      }
      let suite = "folders-\\(UUID().uuidString)"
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
      let scroll = try #require(
        screen.views(UIScrollView.self).first { $0.contentSize.height > 2000 })
      scroll.setContentOffset(CGPoint(x: 0, y: scroll.contentSize.height / 2), animated: false)
      await screen.settle()
      let offset = scroll.contentOffset
      let height = scroll.contentSize.height
      defaults.set(projects[50].id, forKey: SidebarNavigationOrder.expandedProjectsKey)
      host.rootView = sidebar
      await screen.settle()
      #expect(scroll.contentSize.height > height)
      #expect(abs(scroll.contentOffset.y - offset.y) < 1)
      defaults.removeObject(forKey: SidebarNavigationOrder.expandedProjectsKey)
      host.rootView = sidebar
      await screen.settle()
      #expect(abs(scroll.contentSize.height - height) < 1)
      #expect(abs(scroll.contentOffset.y - offset.y) < 1)
    }
  }
#endif
