#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import SwiftUI
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @Suite("Sidebar families: the rows, as clicked", .serialized)
  @MainActor
  struct SidebarFamilyViewTests {
    private let home = SessionProject(id: "home", name: "Home", sessionIds: [])

    private func sidebar(_ state: SidebarViewState = FamilyFixture.state()) -> (
      SidebarSpy, OffscreenWindow<SidebarHarness>
    ) {
      let spy = SidebarSpy(state)
      return (spy, OffscreenWindow(SidebarHarness(spy: spy), width: 320, height: 700))
    }

    private func attribute(_ name: String, of element: NSObject) -> String? {
      element.responds(to: NSSelectorFromString(name))
        ? element.value(forKey: name) as? String : nil
    }

    /// A session row's frame, from its accessibility element.
    private func rowFrame(_ id: String, _ screen: OffscreenWindow<SidebarHarness>) throws -> CGRect
    {
      try screen.withAccessibilityTree { try screen.listElementFrame("session-row-\(id)") }
    }

    private func center(_ frame: CGRect) -> CGPoint { CGPoint(x: frame.midX, y: frame.midY) }

    @Test("Collapsing a family in the grouped AppKit table keeps its head selected")
    func groupedAppKitFamily() throws {
      var state = FamilyFixture.state()
      state.display.groupBy = .harness
      let spy = SidebarSpy(state)
      spy.selection = .session("coord")
      let screen = OffscreenWindow(
        SidebarHarness(spy: spy).environment(\.usesAppKitSidebarRows, true), width: 320, height: 800
      )
      defer { screen.close() }
      let table = try #require(screen.list as? MacSidebarListView)
      let expandedCount = table.numberOfRows
      try screen.clickListElement("session-family-toggle-coord")
      #expect(MainLoop.settle(until: { table.numberOfRows == expandedCount - 2 }))
      #expect(spy.selection == .session("coord"))
      try screen.clickListElement("session-family-toggle-coord")
      #expect(MainLoop.settle(until: { table.numberOfRows == expandedCount }))
      #expect(spy.selection == .session("coord"))
    }

    @Test(
      "Clicking a family's chevron hides its members, and clicking again shows them",
      arguments: [false, true])
    func chevronCollapsesAndExpands(native: Bool) throws {
      let spy = SidebarSpy(FamilyFixture.state())
      let screen = OffscreenWindow(
        SidebarHarness(spy: spy).environment(\.usesAppKitSidebarRows, native), width: 320,
        height: 700)
      defer { screen.close() }
      #expect(try screen.shows("Implementation") && screen.shows("Review"))
      try screen.clickListElement("session-family-toggle-coord")
      #expect(
        MainLoop.settle(until: {
          spy.state.collapsedFamilies
            == [SidebarFamilyScope.section("Sessions").key(family: "coord")]
        }))
      #expect(try !screen.shows("Implementation") && !screen.shows("Review"))
      #expect(try screen.shows("Coordinator") && screen.shows("Solo"))
      #expect(spy.selection == nil, "the chevron is not the row")
      try screen.clickListElement("session-family-toggle-coord")
      #expect(MainLoop.settle(until: { spy.state.collapsedFamilies.isEmpty }))
      #expect(
        try MainLoop.settle(until: { try screen.shows("Implementation") && screen.shows("Review") })
      )
    }

    @Test(
      "The chevron reads as Collapse or Expand session family with its state; only a head has one")
    func chevronAccessibility() throws {
      let (spy, screen) = sidebar()
      defer { screen.close() }
      try screen.withAccessibilityTree {
        let chevron = try screen.listElement("session-family-toggle-coord")
        #expect(attribute("accessibilityLabel", of: chevron) == "Collapse session family")
        #expect(attribute("accessibilityValue", of: chevron) == "Expanded")
        #expect(throws: OffscreenWindowError.self) {
          try screen.listElement("session-family-toggle-impl")
        }
        #expect(throws: OffscreenWindowError.self) {
          try screen.listElement("session-family-toggle-solo")
        }
      }
      spy.state.collapsedFamilies = [SidebarFamilyScope.section("Sessions").key(family: "coord")]
      screen.settle(0.2)
      try screen.withAccessibilityTree {
        let chevron = try screen.listElement("session-family-toggle-coord")
        #expect(attribute("accessibilityLabel", of: chevron) == "Expand session family")
        #expect(attribute("accessibilityValue", of: chevron) == "Collapsed")
      }
    }

    @Test("A member's row menu has no Pin or Add to project; its representative's has both")
    func memberMenuLacksPinAndMove() throws {
      var state = FamilyFixture.state()
      state.projects = [home]
      let (_, screen) = sidebar(state)
      defer { screen.close() }
      let head = try #require(try screen.contextMenu(at: center(try rowFrame("coord", screen))))
      #expect(head.titles.contains("Pin") && head.titles.contains("Add to project"))
      let member = try #require(try screen.contextMenu(at: center(try rowFrame("impl", screen))))
      #expect(!member.titles.contains("Pin") && !member.titles.contains("Add to project"))
      for kept in ["Share", "Fork", "Rename\u{2026}", "Archive", "Delete\u{2026}"] {
        #expect(member.titles.contains(kept), "\(kept) stays")
      }
    }

    @Test("Hovering a member offers Archive but no Pin; hovering its representative offers Pin")
    func memberHoverLacksPin() throws {
      let spy = SidebarSpy(FamilyFixture.state())
      let row = { (session: SessionSummary) in
        SessionRow(
          session: session, info: SessionRowInfo(), isUnread: false, attention: 0, details: [],
          now: nil,
          menu: SessionRowMenu(
            session: session, isUnread: false, isShared: false, pinLimitReached: false,
            projects: [], actions: spy.sessionActions, rename: {}, confirmDelete: {},
            confirmLeave: {}, confirmStop: {})
        )
        .frame(width: 280, height: 32)
      }
      let middle = CGPoint(x: 140, y: 16)
      let member = OffscreenWindow(row(FamilyFixture.implementation), width: 280, height: 32)
      defer { member.close() }
      try member.hover(middle)
      #expect(member.plainButtons.count == 1)
      try member.click(try #require(member.plainButtons.first))
      let head = OffscreenWindow(row(FamilyFixture.coordinator), width: 280, height: 32)
      defer { head.close() }
      try head.hover(middle)
      #expect(head.plainButtons.count == 2)
      for button in head.plainButtons { try head.click(button) }
      #expect(spy.calls.first == "archive impl true")
      #expect(Set(spy.calls.dropFirst()) == ["archive coord true", "pin coord true"])
    }

    @Test("A member can't be dropped into a project; its representative moves the family")
    func memberIsNotFiled() async throws {
      var state = FamilyFixture.state()
      state.projects = [home]
      let (spy, screen) = sidebar(state)
      defer { screen.close() }
      let folder = try screen.withAccessibilityTree {
        try screen.listElementFrame("sidebar-project-home")
      }
      try await screen.drop(SidebarDragItem.session("impl").payload, at: center(folder))
      #expect(spy.calls.isEmpty)
      try await screen.drop(SidebarDragItem.session("coord").payload, at: center(folder))
      #expect(spy.calls == ["drop coord \(SidebarDropAction.move(to: home, unpin: false))"])
    }

    @Test("Bulk move waits for a member's representative, then moves the selection as one")
    func bulkMove() throws {
      var state = FamilyFixture.state()
      state.projects = [home]
      let spy = SidebarSpy(state)
      let bar = { (selected: [SessionSummary]) in
        BulkActionBar(
          selected: selected, state: spy.state, actions: spy.actions,
          exit: { spy.calls.append("exit") }, clear: {}, confirmDelete: { _ in }
        )
        .frame(width: 320, height: 60)
      }
      let partial = OffscreenWindow(bar([FamilyFixture.implementation]), width: 320, height: 60)
      defer { partial.close() }
      #expect(try #require(partial.popUps.first).isEnabled == false)
      let whole = OffscreenWindow(
        bar([FamilyFixture.coordinator, FamilyFixture.implementation, FamilyFixture.solo]),
        width: 320, height: 60)
      defer { whole.close() }
      try whole.choose("Home", in: try whole.openMenu(try #require(whole.popUps.first)))
      #expect(spy.calls == ["move many coord,impl,solo home", "exit"])
    }

    @Test(
      "An open folder nests its family and collapses it apart from the other sections",
      arguments: [false, true])
    func folderNestsItsFamily(native: Bool) throws {
      var state = FamilyFixture.state()
      state.projects = [
        SessionProject(id: "work", name: "Work", sessionIds: ["impl", "coord", "review"])
      ]
      let spy = SidebarSpy(state)
      UserDefaults.standard.set("work", forKey: SidebarNavigationOrder.expandedProjectsKey)
      let screen = OffscreenWindow(
        SidebarHarness(spy: spy).environment(\.usesAppKitSidebarRows, native), width: 320,
        height: 700)
      defer { screen.close() }
      // Where its rows sit is SidebarNestingLayoutTests'.
      try screen.clickListElement("session-family-toggle-coord")
      #expect(
        MainLoop.settle(until: {
          spy.state.collapsedFamilies == [SidebarFamilyScope.project("work").key(family: "coord")]
        }))
      #expect(
        try MainLoop.settle(until: {
          try !screen.shows("Implementation") && screen.shows("Coordinator")
        }))
      #expect(try screen.shows("Solo"), "the Sessions list keeps its own rows")
    }

    @Test("A nested session's search row reads its project, then the session it's under")
    func paletteBreadcrumb() throws {
      let nested = PaletteEntry(
        id: "found-impl", title: "Implementation", detail: "Ready", symbol: "bubble.left",
        target: .session("impl"),
        breadcrumb: PaletteBreadcrumb(project: "Work", parent: "Coordinator"))
      let lone = PaletteEntry(
        id: "found-solo", title: "Solo", detail: "Ready", symbol: "bubble.left",
        target: .session("solo"))
      let state = PaletteViewState(scope: "Studio", sessions: [nested, lone])
      let screen = OffscreenWindow(
        CommandPalette(state: state, commands: []) { _ in }, width: 640, height: 520)
      defer { screen.close() }
      #expect(try screen.shows("Work") && screen.shows("Coordinator"))
      try screen.withAccessibilityTree {
        let row = try screen.listElement("palette-result-found-impl")
        let label = attribute("accessibilityLabel", of: row) ?? ""
        #expect(label.contains("Project: Work") && label.contains("Nested under: Coordinator"))
        let other = attribute(
          "accessibilityLabel", of: try screen.listElement("palette-result-found-solo"))
        #expect(other?.contains("Nested under") == false)
      }
    }

    @Test("A row's mark anchor keeps the first mark it meets")
    func markAnchor() {
      var value: Anchor<CGRect>?
      SessionMarkAnchor.reduce(value: &value) { nil }
      #expect(value == nil)
    }
  }
#endif
