#if os(iOS)
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing
  import UIKit

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  extension SidebarNestMoveTests {
    @Test(
      "The search sheet joins the displayed nest and keeps its navigation actions",
      arguments: [393, 1024])
    func touchDestinations(width: Int) async throws {
      var calls: [String] = []
      let actions = NestPickerActions(
        join: { calls.append($0.id) }, leave: { calls.append("leave") },
        more: { calls.append("more") }, dismiss: { calls.append("cancel") })
      let sheet = NestPickerSheet(
        session: FamilyFixture.solo,
        local: [FamilyFixture.implementation, FamilyFixture.coordinator],
        isShared: { _ in false }, results: .init(hasMore: true), query: .constant(""),
        actions: actions)
      let window = try InProcessWindow(
        view: sheet.makeView(), width: CGFloat(width),
        horizontalSizeClass: width < 500 ? .compact : .regular)
      defer { window.close() }
      await window.settle()
      let table = try #require(
        window.views(UITableView.self).first { $0.delegate is MobileNestPickerController })
      #expect(table.numberOfRows(inSection: 0) == 2)
      let cell = try #require(table.cellForRow(at: IndexPath(row: 0, section: 0)))
      #expect(cell.accessibilityTraits.contains(.button))
      #expect(cell.accessibilityLabel == "Coordinator")
      try await window.activate("nest-destination-coord")
      try await window.activate("nest-search-more")
      try await window.activate("Remove from Nest")
      try await window.activate("Cancel")
      #expect(calls == ["coord", "more", "leave", "cancel"])
      let originalHeight = cell.bounds.height
      window.window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraLarge
      table.performBatchUpdates(nil)
      await window.settle()
      #expect(cell.bounds.height > originalHeight)
    }

    @Test("A loaded representative updates its original cell and activation uses the latest result")
    func nestRepresentativeRefresh() async throws {
      var joined: [String] = []
      var more = 0
      let controller = MobileNestPickerController(style: .plain)
      let window = try InProcessWindow(controller: controller)
      defer { window.close() }
      func update(_ rows: [SessionSummary], results: NestSearchResults, query: String = "") {
        let actions = NestPickerActions(
          join: { joined.append($0.id) }, leave: nil, more: { more += 1 }, dismiss: {})
        let sheet = NestPickerSheet(
          session: FamilyFixture.solo, local: rows, isShared: { _ in false },
          results: results, query: .constant(query), actions: actions)
        controller.update(entries: sheet.entries, actions: actions)
      }
      update([FamilyFixture.implementation], results: .init(isSearching: true))
      await window.settle()
      let table = try #require(controller.tableView)
      let first = IndexPath(row: 0, section: 0)
      let second = IndexPath(row: 1, section: 0)
      let cell = try #require(table.cellForRow(at: first))
      #expect(cell.accessibilityIdentifier == "nest-destination-\(FamilyFixture.implementation.id)")
      #expect(!controller.tableView(table, canPerformPrimaryActionForRowAt: second))
      #expect(!controller.tableView(table, canFocusRowAt: second))
      let searching = window.views(UIActivityIndicatorView.self).contains(where: \.isAnimating)
      #expect(searching)
      update(
        [FamilyFixture.implementation],
        results: .init(found: [FamilyFixture.coordinator], failed: true))
      await window.settle()
      #expect(table.cellForRow(at: first) === cell)
      #expect(cell.accessibilityIdentifier == "nest-destination-coord")
      #expect(controller.tableView(table, canFocusRowAt: first))
      controller.tableView(table, performPrimaryActionForRowAt: first)
      let page = try #require(table.cellForRow(at: second))
      #expect(page.accessibilityLabel == "Retry")
      #expect(page.accessibilityActivate())
      update([FamilyFixture.coordinator], results: .init(hasMore: true))
      await window.settle()
      #expect(table.cellForRow(at: second) === page)
      #expect(page.accessibilityLabel == "Show More")
      controller.tableView(table, performPrimaryActionForRowAt: second)
      #expect(joined == ["coord"] && more == 2)
      update([], results: .init(query: "old"), query: "new")
      await window.settle()
      #expect(table.numberOfRows(inSection: 0) == 0)
      #expect(!cell.accessibilityActivate())
      update([], results: .init(query: "new"), query: "new")
      await window.settle()
      #expect(table.numberOfRows(inSection: 0) == 1)
      #expect(table.cellForRow(at: first)?.accessibilityLabel == "No other nests")
      #expect(!controller.tableView(table, shouldHighlightRowAt: first))
    }
  }
#endif
