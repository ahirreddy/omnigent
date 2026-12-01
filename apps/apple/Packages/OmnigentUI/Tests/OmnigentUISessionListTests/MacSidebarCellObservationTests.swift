#if os(macOS)
  import AppKit
  import Observation
  import SwiftUI
  import Testing

  @testable import OmnigentUIComponents

  @Suite("Sidebar cell observation")
  @MainActor
  struct MacSidebarCellObservationTests {
    @Observable fileprivate final class Live {
      var badge: String? = "2"
      var title = "Active"
    }

    private final class Parent {
      var invalidations = 0

      func update(_ apply: () -> Void) {
        withObservationTracking(apply) {
          MainActor.assumeIsolated { self.invalidations += 1 }
        }
      }
    }

    @Test("Configuring the same Inbox cell twice leaves its parent idle and updates its live badge")
    func idleInbox() throws {
      let live = Live()
      var actions = SidebarActions(sessions: SessionListActions())
      actions.live = SidebarLive(
        row: { _, _ in nil }, counts: { SidebarCounts() }, inboxBadge: { live.badge })
      let source = try #require(
        MacSidebarNavigationSource(
          .inbox,
          state: SidebarViewState(list: SessionListViewState(sessions: [])), selection: nil,
          actions: actions))
      let cell = MacSidebarNavigationCell()
      let parent = Parent()
      func show() {
        cell.show(source, environment: .init(), fonts: .init(), select: {})
      }
      parent.update(show)
      show()
      #expect(parent.invalidations == 0)
      parent.update(show)
      live.badge = "3"
      #expect(parent.invalidations == 0)
      cell.viewWillDraw()
      #expect(cell.button.drawnText == "Inbox\t3")
    }

    @Test("Session row reads stay local and the first draw after reuse sees the latest title")
    func idleSession() {
      let live = Live()
      let cell = MacSidebarSessionCell()
      let parent = Parent()
      func row(_ id: String, title: String) -> SessionRow {
        let session = SessionSummary(id: id, title: title, updatedAt: 0)
        return SessionRow(
          session: session, info: .init(), isUnread: false, attention: 0,
          details: [], now: Date(timeIntervalSince1970: 5),
          menu: SessionRowMenu(
            session: session, isUnread: false, isShared: false, pinLimitReached: false,
            projects: [], actions: SessionListActions(), rename: {}, confirmDelete: {},
            confirmLeave: {}, confirmStop: {}))
      }
      func show(_ id: String) {
        let source = MacSidebarSessionSource(
          selected: false,
          drag: .init(id: id, payload: nil, joinsNest: false), snapshot: { row(id, title: id) },
          read: { row(id, title: live.title) }, drop: { _ in false })
        cell.show(
          source, rich: .init(id: .session(id), content: { AnyView(EmptyView()) }),
          environment: .init())
      }
      parent.update { show("first") }
      show("first")
      #expect(parent.invalidations == 0)
      cell.viewWillDraw()
      #expect(cell.face.accessibilityLabel()?.contains("Active") == true)
      parent.update { show("second") }
      live.title = "Retitled"
      cell.viewWillDraw()
      #expect(parent.invalidations == 0)
      #expect(cell.face.accessibilityLabel()?.contains("Retitled") == true)
    }

    @Test("Only the current live reader delivers changes after reuse, and cancellation stops it")
    func liveAfterReuse() async {
      let old = Live()
      let current = Live()
      let observer = MacSidebarCellObservation()
      var values: [String?] = []
      observer.observe({ old.badge }, apply: { values.append($0) })
      observer.startIfNeeded()
      #expect(values == ["2"])
      old.badge = "old"
      observer.observe({ current.badge }, apply: { values.append($0) })
      current.badge = "new"
      observer.startIfNeeded()
      #expect(values == ["2", "new"])
      current.badge = nil
      for _ in 0..<120 where values.count < 3 { await Task.yield() }
      #expect(values == ["2", "new", nil])
      observer.cancel()
      old.badge = "unused"
      current.badge = "cancelled"
      await Task.yield()
      #expect(values.count == 3)
    }
  }
#endif
