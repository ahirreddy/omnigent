#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @Suite("Native sidebar messages", .serialized)
  @MainActor
  struct MacSidebarPlaceholderTests {
    private func message(_ id: MacSidebarTable.RowID, in table: MacSidebarListView) throws
      -> MacSidebarPlaceholderCell
    {
      let coordinator = try #require(table.delegate as? MacSidebarTable.Coordinator)
      let index = try #require(coordinator.outline.ids.firstIndex(of: id))
      #expect(!coordinator.tableView(table, shouldSelectRow: index))
      return try #require(
        table.view(atColumn: 0, row: index, makeIfNecessary: false) as? MacSidebarPlaceholderCell)
    }

    @Test("Pages failure keeps the help, Retry and keyboard selection", arguments: [false, true])
    func retry(rightToLeft: Bool) async throws {
      let spy = SidebarSpy(SidebarFixture.state)
      spy.state.pagesFailure = "Unavailable"
      spy.selection = .newSession
      var actions = spy.actions
      actions.retryPages = { spy.calls.append("retry pages") }
      var context = NativeViewContext()
      context.isRightToLeft = rightToLeft
      let screen = OffscreenWindow(
        SidebarHarness(spy: spy, actions: actions, in: context),
        width: 260, height: 600)
      defer { screen.close() }
      await screen.settleTasks()
      let table = try #require(screen.list as? MacSidebarListView)
      let cell = try message(.navigation(.pagesFailure), in: table)
      let retry = try #require(cell.accessibilityChildren()?.last as? NSButton)
      let label = try #require(cell.accessibilityChildren()?.first as? NSTextField)
      _ = try screen.withAccessibilityTree { try screen.listElement("sidebar-pages-failure") }
      _ = try screen.withAccessibilityTree { try screen.listElement("sidebar-pages-retry") }
      #expect(cell.toolTip == "Unavailable" && cell.accessibilityHelp() == "Unavailable")
      #expect(retry.accessibilityIdentifier() == "sidebar-pages-retry")
      #expect(
        label.stringValue == SidebarNavigationItem.pagesFailureText
          && label.maximumNumberOfLines == 2)
      #expect(!label.frame.intersects(retry.frame) && cell.bounds.contains(retry.frame))
      #expect((retry.frame.midX < label.frame.midX) == rightToLeft)
      #expect(table.validateProposedFirstResponder(retry, for: nil))
      try screen.click(retry)
      #expect(spy.calls == ["retry pages"] && spy.selection == .newSession)
      spy.state.pagesFailure = "Offline"
      #expect(await screen.waitUntil { cell.toolTip == "Offline" })
      #expect(screen.window.makeFirstResponder(retry))
      try screen.press(keyCode: 49, characters: " ")
      #expect(spy.calls == ["retry pages", "retry pages"])
      #expect(screen.window.makeFirstResponder(table))
      try screen.press(keyCode: 125)
      #expect(spy.selection == .inbox)
    }

    @Test(
      "Loading, search, quick filters and empty results share one row", arguments: [false, true])
    func empty(rightToLeft: Bool) async throws {
      let spy = SidebarSpy(
        SidebarViewState(list: SessionListViewState(sessions: [], phase: .loading)))
      var context = NativeViewContext()
      context.isRightToLeft = rightToLeft
      let screen = OffscreenWindow(
        SidebarHarness(spy: spy, in: context),
        width: 280, height: 700)
      defer { screen.close() }
      await screen.settleTasks()
      let table = try #require(screen.list as? MacSidebarListView)
      let cell = try message(.empty, in: table)
      let spinner = try #require(cell.accessibilityChildren()?.first as? NSProgressIndicator)
      #expect(spinner.accessibilityLabel() == "Loading sessions…")
      #expect((spinner.frame.midX > cell.bounds.midX) == rightToLeft)
      #expect(cell.bounds.height > Theme.Control.sidebarRow && cell.bounds.height < 60)
      spy.state.list.phase = .loaded
      spy.search = "résumé"
      #expect(try await screen.waitUntil { try screen.shows("No Results for “résumé”") })
      #expect(try screen.shows("Check the spelling or try a new search."))
      #expect(spinner.isHidden && cell.bounds.height >= 150)
      spy.search = ""
      spy.state.quickFilter = .needsResponse
      #expect(await screen.waitUntil { cell.bounds.height < 60 })
      let clear = try #require(cell.accessibilityChildren()?.last as? NSButton)
      let label = try #require(cell.accessibilityChildren()?.first as? NSTextField)
      #expect(label.stringValue == "Nothing needs you")
      _ = try screen.withAccessibilityTree { try screen.listElement("sidebar-clear-filter") }
      #expect(clear.frame.minY >= label.frame.maxY && cell.bounds.contains(clear.frame))
      #expect((clear.frame.midX > cell.bounds.midX) == rightToLeft)
      try screen.click(clear)
      #expect(spy.calls == ["filter none"])
      spy.state.quickFilter = nil
      spy.state.display.show = .archived
      #expect(await screen.waitUntil { label.stringValue == "No archived sessions" })
      #expect(clear.isHidden && cell.accessibilityChildren()?.count == 1)
      #expect(try message(.empty, in: table) === cell)
    }

    @Test("Reconfiguring an identical row replaces actions and respects disabled or absent actions")
    func liveActions() throws {
      let cell = MacSidebarPlaceholderCell()
      var environment = NativeViewContext()
      var calls: [String] = []
      for value in ["old", "new"] {
        cell.show(
          .init(failure: "Offline", retry: { calls.append(value) }), environment: environment)
      }
      let retry = try #require(cell.accessibilityChildren()?.last as? NSButton)
      retry.performClick(nil)
      #expect(calls == ["new"])
      environment.isEnabled = false
      cell.show(.init(failure: "Offline", retry: {}), environment: environment)
      #expect(!retry.isEnabled && !retry.isHidden)
      cell.show(.init(failure: "Offline", retry: nil), environment: environment)
      #expect(retry.isHidden && cell.accessibilityChildren()?.count == 1)
      let message = try #require(MacSidebarPlaceholder(.filteredOut("Empty"), setQuickFilter: nil))
      cell.show(message, environment: NativeViewContext())
      #expect(retry.isHidden && cell.toolTip == nil)
      #expect(MacSidebarPlaceholder(.nothing, setQuickFilter: nil) == nil)
    }
  }
#endif
