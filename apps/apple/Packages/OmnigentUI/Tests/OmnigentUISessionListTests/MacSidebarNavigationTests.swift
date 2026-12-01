#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import SwiftUI
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @Suite("Native sidebar navigation")
  @MainActor
  struct MacSidebarNavigationTests {
    private let actions = SidebarActions(sessions: SessionListActions())
    private var state: SidebarViewState {
      SidebarViewState(list: SessionListViewState(sessions: []))
    }

    @Test("Top destinations share their label, identity and selection with the native table")
    func destinations() throws {
      let entry = SidebarExtensionEntry(
        id: "search", label: "Search here", icon: "search", extensionID: "tools", route: "/search")
      var state = state
      state.extensionEntries = [entry]
      let items = SidebarNavigationItem.rows(state, gadgets: true, filters: true)
      for item in items where item.destination != nil {
        let face = try #require(
          MacSidebarNavigationSource(
            item, state: state, selection: item.destination, actions: actions))
        #expect(face.selected && face.label.title == item.title)
        #expect(face.toggle == nil)
      }
      let page = try #require(items.first { $0.destination == entry.destination })
      #expect(page.labelInfo?.identifier == "sidebar-extension-search")
      #expect(page.labelInfo?.symbol == entry.systemImage)
      for item in [SidebarNavigationItem.gadgets, .pagesFailure] {
        #expect(
          MacSidebarNavigationSource(item, state: state, selection: nil, actions: actions) == nil)
      }
      state.projects = [SessionProject(id: "tools", name: "Tools", sessionIds: [])]
      state.composingFolderID = "tools"
      #expect(!SidebarNavigationItem.newSession.isSelected(in: state, selection: .newSession))
    }

    @Test("Quick filters toggle independently of the selected destination")
    func filterActions() throws {
      var state = state
      var actions = actions
      var received: [SessionFilter?] = []
      #expect(
        MacSidebarNavigationSource(
          .filter(.running), state: state, selection: .inbox, actions: actions) == nil)
      actions.setQuickFilter = { received.append($0) }
      let inactive = try #require(
        MacSidebarNavigationSource(
          .filter(.running), state: state, selection: .inbox, actions: actions))
      #expect(!inactive.selected && inactive.item.destination == nil)
      #expect(inactive.label.identifier == "quick-filter-running")
      inactive.toggle?()
      state.quickFilter = .running
      let active = try #require(
        MacSidebarNavigationSource(
          .filter(.running), state: state, selection: .inbox, actions: actions))
      #expect(active.selected && active.help == "Show all sessions")
      active.toggle?()
      #expect(received == [.running, nil])
    }

    @Test("Authoritative live badges can change and clear stale snapshot counts")
    func liveBadges() throws {
      var state = state
      state.inboxCount = 21
      state.list.filterCounts = [.running: 8]
      var actions = actions
      actions.setQuickFilter = { _ in }
      func face(_ item: SidebarNavigationItem) throws -> MacSidebarNavigationSource {
        try #require(
          MacSidebarNavigationSource(item, state: state, selection: nil, actions: actions))
      }
      #expect(try face(.inbox).snapshotBadge == "21")
      #expect(try face(.filter(.running)).snapshotBadge == "8")
      let source = SidebarLiveSource()
      source.counts = SidebarCounts(inbox: 3, inboxIsAtLeast: true)
      actions.live = source.live
      let inbox = try face(.inbox)
      let running = try face(.filter(.running))
      #expect(inbox.liveBadge?() == "3+" && running.liveBadge?() == nil)
      source.counts.inbox = 0
      source.counts.filters[.running] = 13
      #expect(inbox.liveBadge?() == "+" && running.liveBadge?() == "13")
      source.counts.inboxIsAtLeast = false
      source.counts.filters[.running] = 0
      #expect(inbox.liveBadge?() == nil && running.liveBadge?() == nil)
    }

    @Test("A reused navigation cell keeps its button and replaces both its action and badge")
    func reuse() throws {
      var state = state
      state.inboxCount = 9
      var actions = actions
      var opened = 0
      var filter: SessionFilter?
      actions.setQuickFilter = { filter = $0 }
      let cell = MacSidebarNavigationCell(frame: .zero)
      let button = cell.button
      func show(_ item: SidebarNavigationItem) throws {
        let source = try #require(
          MacSidebarNavigationSource(item, state: state, selection: .inbox, actions: actions))
        cell.show(source, environment: .init(), fonts: .init()) { opened += 1 }
      }
      try show(.inbox)
      #expect(!button.acceptsFirstResponder)
      #expect(button.accessibilityIdentifier() == "sidebar-inbox")
      #expect(button.drawnText == "Inbox\t9" && button.isAccessibilitySelected())
      button.performClick(nil)
      try show(.filter(.needsResponse))
      #expect(cell.button === button && button.drawnText == "Needs you\t")
      button.performClick(nil)
      #expect(opened == 1 && filter == .needsResponse)
    }
  }
  extension MacSidebarNavigationTests {
    @Test(
      "Native sidebar headings keep disclosure, live hidden markers, menus, drops and bulk actions")
    func nativeSectionHeadings() async throws {
      let spy = SidebarSpy(SidebarProjectsFixture.state)
      let live = SidebarLiveSource()
      var actions = spy.actions
      actions.live = live.live
      let screen = OffscreenWindow(
        SidebarHarness(spy: spy, actions: actions).environment(\.usesAppKitSidebarRows, true),
        width: 320, height: 820)
      defer { screen.close() }
      let table = try #require(screen.list as? MacSidebarListView)
      await screen.settleTasks()
      func button(_ id: String) throws -> MacSidebarHeadingButton {
        try screen.withAccessibilityTree {
          try #require(try screen.listElement(id) as? MacSidebarHeadingButton)
        }
      }
      let pinned = try button("sidebar-disclosure-Pinned")
      let heading = try #require(unsafe pinned.superview as? MacSidebarHeadingCell)
      #expect(heading.accessibilityLabel() == "Pinned")
      let title = try #require(heading.subviews.compactMap { $0 as? NSTextField }.first)
      #expect(title.stringValue == "Pinned" && !title.isHidden && title.frame.width > 0)
      for title in ["Projects", "Shared", "Sessions"] {
        #expect(
          try button("sidebar-disclosure-\(title)").accessibilityLabel() == "Collapse \(title)")
      }
      let count = table.numberOfRows
      #expect(table.validateProposedFirstResponder(pinned, for: nil))
      pinned.performClick(nil)
      #expect(await screen.waitUntil { table.numberOfRows == count - 2 })
      #expect(pinned.accessibilityLabel() == "Expand Pinned")
      var session = try #require(spy.state.list.sessions.first { $0.id == "rollout" })
      session.attention = .working
      live.rows[session.id] = SidebarRowContent(session: session)
      #expect(await screen.waitUntil { heading.accessibilityValue() as? String == "Running" })
      pinned.performClick(nil)
      #expect(await screen.waitUntil { table.numberOfRows == count })
      #expect(heading.accessibilityValue() == nil)
      let sort = try button("sidebar-sort-pinned")
      try checkMenus(
        sort, projects: button("project-list-actions"), display: button("sidebar-display-menu"),
        screen: screen, spy: spy)
      try button("sessions-new-session").performClick(nil)
      #expect(spy.calls.contains("new session"))
      #expect(heading.registeredDraggedTypes.contains(.string))
      try dropOnPinned(spy)
      try button("toggle-selection-mode").performClick(nil)
      #expect(await screen.waitUntil { unsafe sort.superview == nil })
      #expect(!heading.registeredDraggedTypes.contains(.string))
      #expect(try button("sidebar-display-menu").isEnabled)
    }

    @Test("A right-to-left Grids heading folds and restores its saved grid")
    func nativeGridsHeading() async throws {
      var state = state
      state.grids = [SidebarGrid(id: "review", title: "Review grid")]
      let spy = SidebarSpy(state)
      let screen = OffscreenWindow(
        SidebarHarness(spy: spy).environment(\.usesAppKitSidebarRows, true)
          .environment(\.layoutDirection, .rightToLeft), width: 320, height: 520)
      defer { screen.close() }
      let table = try #require(screen.list as? MacSidebarListView)
      await screen.settleTasks()
      let disclosure = try screen.withAccessibilityTree {
        try #require(try screen.listElement("sidebar-disclosure-Grids") as? MacSidebarHeadingButton)
      }
      let cell = try #require(unsafe disclosure.superview as? MacSidebarHeadingCell)
      #expect(disclosure.frame.midX < cell.bounds.midX)
      let count = table.numberOfRows
      disclosure.performClick(nil)
      #expect(await screen.waitUntil { table.numberOfRows == count - 1 })
      #expect(disclosure.accessibilityLabel() == "Expand Grids")
      disclosure.performClick(nil)
      #expect(await screen.waitUntil { table.numberOfRows == count })
    }

    private func checkMenus<Content: View>(
      _ sort: NSButton, projects: NSButton, display: NSButton,
      screen: OffscreenWindow<Content>, spy: SidebarSpy
    ) throws {
      let menu = try #require(sort.menu(for: NSEvent()))
      menu.update()
      try screen.choose(SessionGroupSort.name.title, in: menu)
      #expect(spy.calls.contains("sort pinned name"))
      let listActions = try #require(projects.menu(for: NSEvent()))
      listActions.update()
      #expect(listActions.item(named: "Expand all") != nil)
      #expect(display.menu(for: NSEvent()) != nil)
    }

    private func dropOnPinned(_ spy: SidebarSpy) throws {
      let view = SidebarView(
        state: spy.state, selection: .constant(nil), searchText: .constant(""), actions: spy.actions
      )
      let sections = SidebarSections.sections(spy.state)
      let pinned = try #require(sections.first { $0.isPinned })
      let source = view.heading(pinned, expanded: .constant(true))
      #expect(source.drop?(.session("loose")) == true)
      #expect(spy.calls.contains("drop loose pin(slotOf: nil)"))
    }
  }
#endif
