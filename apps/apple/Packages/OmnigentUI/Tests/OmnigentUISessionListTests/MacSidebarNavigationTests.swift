#if os(macOS)
  import AppKit
  import SwiftUI
  import Testing

  @testable import OmnigentUIComponents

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
#endif
