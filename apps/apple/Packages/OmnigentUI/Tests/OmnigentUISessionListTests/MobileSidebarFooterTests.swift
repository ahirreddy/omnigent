#if os(iOS)
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing
  import UIKit

  @testable import OmnigentUIComponents

  @MainActor
  @Suite("Mobile session list footers", .serialized)
  struct MobileSidebarFooterTests {
    @Test("Prefetching does not spend the read budget, and pending work follows visibility")
    func appearance() async throws {
      let controller = UIViewController()
      let screen = try InProcessWindow(controller: controller)
      defer { screen.close() }
      let cell = MobileSidebarPagingCell(style: .default, reuseIdentifier: nil)
      cell.frame = CGRect(x: 0, y: 80, width: 320, height: 120)
      controller.view.addSubview(cell)
      let budget = SidebarAutoLoads()
      var calls: [String] = []
      func show(_ value: String, scope: String = "all") {
        let page = SidebarNextPage(
          isLoading: false, loaded: 40, autoLoads: budget, scope: scope, quickFilter: nil,
          hasMatches: true, load: { calls.append("load " + value) })
        let commands = SidebarPagingCommands(
          search: { calls.append("search " + value) }, nextPage: page)
        cell.show(commands, environment: .init())
      }
      show("prefetch")
      await screen.settle()
      #expect(calls.isEmpty)
      cell.willDisplay()
      cell.didEndDisplaying()
      await screen.settle()
      #expect(calls.isEmpty)
      cell.willDisplay()
      show("visible")
      #expect(calls.isEmpty)
      await screen.settle()
      #expect(calls == ["load visible"])
      show("current")
      try await screen.activate("sidebar-search-all")
      #expect(calls == ["load visible", "search current"])
      show("other", scope: "other")
      let more = try #require(screen.element("sidebar-load-more") as? UIButton)
      more.sendActions(for: .primaryActionTriggered)
      await screen.settle()
      #expect(calls == ["load visible", "search current", "load other"])
      show("retired", scope: "retired")
      cell.prepareForReuse()
      more.sendActions(for: .primaryActionTriggered)
      await screen.settle()
      #expect(calls.count == 3)
    }

    @Test(
      "A filtered list continues only while making progress and leaves the manual action available")
    func filteredPaging() async throws {
      let controller = UIViewController()
      let screen = try InProcessWindow(controller: controller)
      defer { screen.close() }
      let cell = MobileSidebarPagingCell(style: .default, reuseIdentifier: nil)
      cell.frame = CGRect(x: 0, y: 80, width: 320, height: 100)
      controller.view.addSubview(cell)
      let budget = SidebarAutoLoads()
      var reads: [Int] = []
      func show(_ count: Int, loading: Bool = false, matches: Bool = false) {
        let page = SidebarNextPage(
          isLoading: loading, loaded: count, autoLoads: budget, scope: "running",
          quickFilter: .running, hasMatches: matches, load: { reads.append(count) })
        cell.show(.init(nextPage: page), environment: .init())
      }
      show(50)
      cell.willDisplay()
      await screen.settle()
      let more = try #require(screen.element("sidebar-load-more") as? UIButton)
      #expect(more.accessibilityLabel == "Find older running sessions")
      #expect(more.accessibilityValue == "50 sessions loaded")
      show(50, loading: true)
      #expect(!more.isEnabled && more.accessibilityLabel == "Loading more sessions")
      more.sendActions(for: .primaryActionTriggered)
      show(50)
      await screen.settle()
      #expect(reads == [50])
      for count in [100, 150, 200, 250] {
        show(count - 50, loading: true)
        show(count, matches: count == 100)
        await screen.settle()
      }
      #expect(reads == [50, 150, 200])
      #expect(more.accessibilityValue == "250 sessions loaded")
      try await screen.activate("sidebar-load-more")
      #expect(reads == [50, 150, 200, 250])
    }

    @Test(
      "A reused placeholder clears only the current filter, and displays search and loading states")
    func placeholder() async throws {
      let controller = UIViewController()
      let screen = try InProcessWindow(controller: controller)
      defer { screen.close() }
      let cell = MobileSidebarEmptyCell(style: .default, reuseIdentifier: nil)
      cell.frame = CGRect(x: 0, y: 80, width: 320, height: 216)
      controller.view.addSubview(cell)
      var environment = NativeViewContext()
      environment.layoutDirection = .rightToLeft
      var clears = 0
      let filtered = SidebarEmptyState.Content.filteredOut("Nothing is running")
      cell.show(filtered, setQuickFilter: { _ in clears += 10 }, environment: environment)
      await screen.settle()
      let button = try #require(screen.element("sidebar-clear-filter") as? UIButton)
      cell.show(
        filtered, setQuickFilter: { if $0 == nil { clears += 1 } }, environment: environment)
      try await screen.activate("sidebar-clear-filter")
      #expect(clears == 1)
      cell.show(filtered, setQuickFilter: nil, environment: environment)
      #expect(button.isHidden && button.accessibilityIdentifier == nil)
      let view = try #require(screen.views(UIContentUnavailableView.self).first)
      var title: String? { (view.configuration as? UIContentUnavailableConfiguration)?.text }
      cell.show(
        .noMatches("notes"), setQuickFilter: { _ in clears += 10 }, environment: environment)
      #expect(!view.isHidden && title?.contains("notes") == true)
      cell.show(.empty("No archived sessions"), setQuickFilter: nil, environment: environment)
      #expect(title == "No archived sessions")
      cell.show(.loading, setQuickFilter: nil, environment: environment)
      #expect(title == "Loading sessions…")
      cell.show(.nothing, setQuickFilter: nil, environment: environment)
      #expect(view.isHidden)
      button.sendActions(for: .primaryActionTriggered)
      #expect(clears == 1)
    }
  }
#endif
