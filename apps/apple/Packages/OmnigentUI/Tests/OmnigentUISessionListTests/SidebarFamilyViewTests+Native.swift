#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import SwiftUI
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  extension SidebarFamilyViewTests {
    private func actions(for spy: SidebarSpy) -> SidebarActions {
      var actions = spy.actions
      actions.sessions.canJoinNests = true
      actions.sessions.moveToNest = { session, nest in
        spy.calls.append("nest \(session.id) \(nest?.id ?? "none")")
      }
      return actions
    }

    private func checkDrops(
      child: MacSidebarSessionCell, head: MacSidebarSessionCell, solo: MacSidebarSessionCell,
      spy: SidebarSpy
    ) {
      #expect(
        child.dragWriter()?.string(forType: .string) == SidebarDragItem.session("impl").payload)
      #expect(head.drop(.session("solo"), at: Theme.Control.sidebarRow / 2))
      #expect(solo.drop(.session("impl"), at: 1))
      #expect(spy.calls.suffix(2) == ["nest solo coord", "nest impl none"])
    }

    private func checkGutters(
      _ head: MacSidebarSessionCell, _ child: MacSidebarSessionCell, _ last: MacSidebarSessionCell,
      solo: MacSidebarSessionCell, inProject: Bool
    ) {
      #expect((head.face.projectBox != nil) == inProject)
      #expect(
        child.face.family.branch?.continues == true && last.face.family.branch?.continues == false)
      #expect(child.face.family.disclosure == nil && solo.face.family.branch == nil)
      #expect(
        child.face.labels.frame.minX == head.face.labels.frame.minX + SessionFamilyMetrics.step)
      for face in [head.face, child.face] {
        let content = face.bounds.insetBy(dx: SidebarBoxMetrics.contentInset, dy: 0)
        for view in face.subviews where !view.isHidden && !view.frame.isEmpty {
          #expect(view.frame.minX >= content.minX && view.frame.maxX <= content.maxX)
        }
      }
    }

    @Test("A collapsed automation folder keeps new runs hidden until opened")
    func collapsedAutomationRuns() async throws {
      let spy = SidebarSpy(FamilyFixture.state())
      var folder = SessionProject(id: "runs", name: "Omnigent Automation", sessionIds: ["solo"])
      folder.isPlaceholder = true
      spy.state.projects = [folder]
      spy.selection = .session("coord")
      let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
      let screen = OffscreenWindow(
        SidebarHarness(spy: spy).defaultAppStorage(defaults).environment(
          \.usesAppKitSidebarRows, true),
        width: 320, height: 850)
      defer { screen.close() }
      await screen.settleTasks()
      let table = try #require(screen.list as? MacSidebarListView)
      let coordinator = try #require(table.delegate as? MacSidebarTable.Coordinator)
      #expect(screen.window.makeFirstResponder(table))
      spy.state.list.sessions.append(SessionSummary(id: "new-run", title: "New run"))
      spy.state.projects[0].sessionIds.append("new-run")
      await screen.settleTasks()
      #expect(!coordinator.outline.destinations.contains(.session("solo")))
      #expect(!coordinator.outline.destinations.contains(.session("new-run")))
      #expect(screen.window.firstResponder === table)
      let button = try #require(
        screen.allViews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityIdentifier() == "sidebar-project-toggle-runs"
        })
      try screen.click(button)
      await screen.settleTasks()
      #expect(coordinator.outline.destinations.contains(.session("solo")))
      #expect(coordinator.outline.destinations.contains(.session("new-run")))
      #expect(spy.selection == .session("coord"))
    }

    @Test("Native family rows select members and disclose their scope", arguments: [false, true])
    func nativeFamilyRows(inProject: Bool) async throws {
      let spy = SidebarSpy(FamilyFixture.state())
      let key = SidebarNavigationOrder.expandedProjectsKey
      let previous = UserDefaults.standard.string(forKey: key)
      defer { if inProject { UserDefaults.standard.set(previous, forKey: key) } }
      if inProject {
        spy.state.projects = [
          SessionProject(id: "work", name: "Work", sessionIds: ["impl", "review", "coord"])
        ]
        UserDefaults.standard.set("work", forKey: key)
      }
      let screen = OffscreenWindow(
        SidebarHarness(spy: spy, actions: actions(for: spy)).environment(
          \.usesAppKitSidebarRows, true),
        width: 320, height: 850)
      defer { screen.close() }
      let table = try #require(screen.list as? MacSidebarListView)
      func cell(_ id: String) -> MacSidebarSessionCell? {
        screen.allViews.compactMap { $0 as? MacSidebarSessionCell }.first {
          $0.hosted == nil && $0.face.accessibilityIdentifier() == "session-row-\(id)"
        }
      }
      await screen.settleTasks()
      let head = try #require(cell("coord"))
      let child = try #require(cell("impl"))
      let last = try #require(cell("review"))
      let solo = try #require(cell("solo"))
      checkGutters(head, child, last, solo: solo, inProject: inProject)
      let button = try #require(head.face.family.disclosure)
      let element = try screen.withAccessibilityTree {
        try screen.listElement("session-family-toggle-coord")
      }
      #expect(element === button)
      checkDrops(child: child, head: head, solo: solo, spy: spy)
      try screen.clickRow(table.row(for: child))
      #expect(spy.selection == .session("impl"))
      try screen.clickRow(table.row(for: head))
      #expect(spy.selection == .session("coord"))
      #expect(table.validateProposedFirstResponder(button, for: nil))
      #expect(button.accessibilityLabel() == "Collapse session family")
      button.performClick(nil)
      #expect(await screen.waitUntil { cell("impl") == nil && cell("review") == nil })
      let collapsed = try #require(cell("coord")?.face.family.disclosure)
      #expect(collapsed.accessibilityValue() as? String == "Collapsed")
      #expect(spy.selection == .session("coord"))
      collapsed.performClick(nil)
      #expect(await screen.waitUntil { cell("impl") != nil && cell("review") != nil })
      #expect(spy.selection == .session("coord"))
      spy.selection = .session("solo")
      #expect(await screen.waitUntil { table.selectedRow == table.row(for: solo) })
    }
  }
#endif
