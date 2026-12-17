#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentPlatform
  import Observation
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @MainActor
  func titledShell(_ view: NSView, width: CGFloat, height: CGFloat = 700) -> OffscreenWindow<NSView>
  {
    let screen = OffscreenWindow(view, width: width, height: height)
    let frame = screen.window.frame
    screen.window.contentView = nil
    screen.window.styleMask = [.titled, .resizable, .fullSizeContentView]
    screen.window.setFrame(frame, display: false)
    screen.window.contentView = screen.host
    screen.settle(0.5)
    return screen
  }

  extension OffscreenWindow where Content == NSView {
    var visibleToolbarControls: [NSView] {
      var pending = (window.toolbar?.visibleItems ?? []).compactMap(\.view)
      var controls = [NSView]()
      while let view = pending.popLast() {
        guard !view.isHiddenOrHasHiddenAncestor, !view.visibleRect.isEmpty else { continue }
        controls.append(view)
        pending.append(contentsOf: view.subviews)
      }
      return controls.sorted {
        $0.convert($0.bounds, to: host).minX < $1.convert($1.bounds, to: host).minX
      }
    }
  }

  /// The trailing items a detail reports, changed from the test, and how often the shell built
  /// its detail.
  @MainActor
  @Observable
  private final class ReportedItems {
    var count: Int?
    @ObservationIgnored var detailBuilds = 0
    let changes = NativeObservation()
  }

  @MainActor
  private struct ShellHarness {
    let spy: SidebarSpy
    var tabs: (state: TabsState, actions: TabActions)?
    var toggle: SidebarToggle?
    var width: LayoutWidth = .regular
    var trailingItems: Int?
    var items: ReportedItems?

    func makeView() -> NSView {
      var context = NativeViewContext()
      context.sidebarToggle = toggle
      context.layoutWidth = width
      let shell = AppShell(
        sidebar: spy.state,
        selection: NativeValue(get: { spy.selection }, set: { spy.selection = $0 }),
        searchText: NativeValue(get: { spy.search }, set: { spy.search = $0 }),
        actions: spy.actions,
        tabs: tabs, detail: detail)
      return shell.makeView(in: context)
    }

    private func detail(_ destination: SidebarDestination?, _ context: NativeViewContext) -> NSView
    {
      if let items {
        items.detailBuilds += 1
        let report = context.titlebarTrailingItems
        items.changes.bind { [weak items] in
          items?.count
        } update: {
          report?($0)
        }
      } else {
        context.titlebarTrailingItems?(trailingItems)
      }
      return NSTextField(labelWithString: "detail of \(destination.map { "\($0)" } ?? "nothing")")
    }
  }

  @Suite("Adaptive: the window's shell", .serialized)
  @MainActor
  struct AdaptiveShellTests {
    private func shell(_ harness: ShellHarness, width: CGFloat = 1_100) -> OffscreenWindow<NSView> {
      OffscreenWindow(harness.makeView(), width: width, height: 700)
    }

    private func item(_ screen: OffscreenWindow<NSView>) -> [NSSplitViewItem] {
      let split = screen.allViews.lazy.compactMap { $0 as? NSSplitView }.first
      return (split?.delegate as? NSSplitViewController)?.splitViewItems ?? []
    }

    @Test("The sidebar and the selected destination's detail show side by side")
    func twoColumns() throws {
      let spy = SidebarSpy(SidebarFixture.state)
      spy.selection = .session("beta")
      let screen = shell(ShellHarness(spy: spy))
      defer { screen.close() }
      #expect(try screen.shows("Beta"))
      #expect(try screen.shows("detail of session(\"beta\")"))
      #expect(item(screen).first?.isCollapsed == false)
    }

    @Test("The window's toggle hides the sidebar, and shows it again")
    func toggleHidesSidebar() throws {
      let spy = SidebarSpy(SidebarFixture.state)
      let toggle = SidebarToggle()
      let screen = shell(ShellHarness(spy: spy, toggle: toggle))
      defer { screen.close() }
      toggle()
      #expect(MainLoop.settle(until: { item(screen).first?.isCollapsed == true }))
      toggle()
      #expect(MainLoop.settle(until: { item(screen).first?.isCollapsed == false }))
    }

    @Test("The toolbar's sidebar button hides the sidebar, and shows it again")
    func toolbarButtonHidesSidebar() async throws {
      let screen = OffscreenWindow(
        ShellHarness(spy: SidebarSpy(SidebarFixture.state)).makeView(), width: 1_100, height: 700,
        styleMask: [.titled, .resizable, .fullSizeContentView])
      defer { screen.close() }
      let sidebar = try #require(item(screen).first)
      let button = {
        toolbarItems(screen).first { $0.itemIdentifier.rawValue == "workspace.sidebar" }
      }
      // The toolbar places its items in the first layout pass after the window has them.
      screen.window.setContentSize(CGSize(width: 1_100, height: 701))
      let isPlaced = await screen.waitUntil { button()?.isVisible == true }
      let view = try #require(
        isPlaced ? button()?.view : nil, "\(toolbarItems(screen).map(\.itemIdentifier.rawValue))")
      for isHidden in [true, false] {
        try screen.click(view)
        #expect(MainLoop.settle(until: { sidebar.isCollapsed == isHidden }, timeout: 1))
      }
    }

    @Test("Content fills its own column: nothing draws under the sidebar")
    func detailBesideSidebar() throws {
      let spy = SidebarSpy(SidebarFixture.state)
      let screen = shell(ShellHarness(spy: spy))
      defer { screen.close() }
      let detail = try #require(item(screen).last)
      #expect(!detail.automaticallyAdjustsSafeAreaInsets)
      let list = try #require(item(screen).first?.viewController.view)
      let page = detail.viewController.view
      let leading = list.convert(list.bounds, to: screen.host)
      let trailing = page.convert(page.bounds, to: screen.host)
      #expect(trailing.width > 0 && trailing.minX >= leading.maxX)
      let tracker = try #require(
        screen.allViews.compactMap { $0 as? LeadingEdgePointerTracker }.first)
      #expect(tracker.hitTest(.zero) == nil)
    }

    @Test("A toggle with no shell does nothing, and toggling flips between shown and hidden")
    func toggleAlone() {
      SidebarToggle()()
      #expect(SidebarToggle.toggled(.detailOnly) == .all)
      #expect(SidebarToggle.toggled(.all) == .detailOnly)
      #expect(SidebarToggle.toggled(.doubleColumn) == .detailOnly)
    }

    /// A window with a titlebar, so the shell's toolbar has somewhere to go.
    private func titled(_ harness: ShellHarness, width: CGFloat = 1_100) -> OffscreenWindow<NSView>
    {
      titled(harness.makeView(), width: width)
    }

    func titled(_ view: NSView, width: CGFloat = 1_100) -> OffscreenWindow<NSView> {
      titledShell(view, width: width)
    }

    private func tabs() -> (state: TabsState, actions: TabActions) {
      (TabsState(tabs: [TabFixture.tab("a")], selectedID: "a"), TabSpy().actions)
    }

    func toolbarItems(_ screen: OffscreenWindow<NSView>) -> [NSToolbarItem] {
      screen.window.toolbar?.items ?? []
    }

    @Test("With tabs, the strip and its New Tab controls sit in the titlebar")
    func tabsInTitlebar() throws {
      let spy = SidebarSpy(SidebarFixture.state)
      let screen = titled(ShellHarness(spy: spy, tabs: tabs(), trailingItems: 2))
      defer { screen.close() }
      let items = toolbarItems(screen)
      #expect(
        items.map(\.itemIdentifier.rawValue).filter { $0.hasPrefix("workspace.") }
          == ["workspace.sidebar", "workspace.separator", "workspace.tabs", "workspace.controls"])
      let strip = try #require(items.first { $0.itemIdentifier.rawValue == "workspace.tabs" }?.view)
      let tab = try #require(
        screen.visibleToolbarControls.compactMap { $0 as? MacTabStripButton }.first)
      let frame = tab.convert(tab.bounds, to: strip)
      #expect(frame.minX >= Theme.Spacing.extraSmall)
      #expect(frame.maxX <= strip.bounds.maxX - Theme.Spacing.extraSmall)
      let sidebar = try #require(screen.allViews.compactMap { $0 as? SidebarPane }.first)
      let header = try #require(screen.allViews.compactMap { $0 as? MacSidebarHeaderView }.first)
      let top = screen.window.contentLayoutRect.maxY
      #expect(sidebar.convert(sidebar.bounds, to: nil).maxY > top)
      #expect(header.convert(header.bounds, to: nil).maxY <= top)
      #expect(items.first { $0.itemIdentifier.rawValue == "workspace.controls" }?.view != nil)
      #expect(try screen.shows("detail of nothing"))
    }

    @Test("The strip takes the detail's width less what the screen says sits beside it")
    func stripWidth() async throws {
      func stripWidth(trailingItems: Int?, windowWidth: CGFloat = 1_100) async throws -> CGFloat {
        let spy = SidebarSpy(SidebarFixture.state)
        let screen = titled(
          ShellHarness(spy: spy, tabs: tabs(), trailingItems: trailingItems), width: windowWidth)
        defer { screen.close() }
        let view = try #require(
          toolbarItems(screen).first { $0.itemIdentifier.rawValue == "workspace.tabs" }?.view)
        await screen.settleTasks()
        return view.fittingSize.width
      }
      // A screen that doesn't report its items gets room for all of them.
      let reported = try await stripWidth(trailingItems: 2)
      let reserved = try await stripWidth(trailingItems: nil)
      #expect(
        reported - reserved == TitlebarMetrics.trailingReserve
          - TitlebarMetrics.trailingWidth(items: 2)
      )
      // In a tight window it stops shrinking, and the toolbar folds trailing items instead.
      let tight = try await stripWidth(trailingItems: nil, windowWidth: 600)
      let tighter = try await stripWidth(trailingItems: nil, windowWidth: 560)
      #expect(tight == tighter)
    }

    @Test("A tab with other trailing items resizes the strip without rendering the shell again")
    func trailingItemsResizeOnlyTheStrip() async throws {
      let items = ReportedItems()
      items.count = 2
      let screen = titled(
        ShellHarness(spy: SidebarSpy(SidebarFixture.state), tabs: tabs(), items: items))
      defer { screen.close() }
      // The detail column is measured again, at the window's new width.
      screen.window.setContentSize(CGSize(width: 1_200, height: 700))
      await screen.settleTasks()
      let strip = try #require(
        toolbarItems(screen).first { $0.itemIdentifier.rawValue == "workspace.tabs" }?.view)
      let reported = strip.fittingSize.width
      let builds = items.detailBuilds

      // What switching from a conversation to a terminal or a web page does.
      items.count = nil
      await screen.settleTasks()

      let itemsWidth = TitlebarMetrics.trailingWidth(items: 2)
      #expect(reported - strip.fittingSize.width == TitlebarMetrics.trailingReserve - itemsWidth)
      #expect(items.detailBuilds == builds, "the shell, sidebar and detail did not render again")
    }

    @Test("A compact window puts a Tabs button in the bar instead of the strip")
    func compactTabs() throws {
      let spy = SidebarSpy(SidebarFixture.state)
      let screen = titled(ShellHarness(spy: spy, tabs: tabs(), width: .compact), width: 500)
      defer { screen.close() }
      let ids = toolbarItems(screen).map(\.itemIdentifier.rawValue)
      #expect(ids.contains("workspace.controls"))
      #expect(!ids.contains("workspace.tabs"))
      #expect(try screen.shows("detail of nothing"))
    }

    @Test("Without tabs the bar keeps its sidebar toggle and omits tab controls")
    func noTabs() {
      let spy = SidebarSpy(SidebarFixture.state)
      let screen = titled(ShellHarness(spy: spy))
      defer { screen.close() }
      let ids = toolbarItems(screen).map(\.itemIdentifier.rawValue)
      #expect(ids.contains("workspace.sidebar"))
      #expect(!ids.contains("workspace.tabs") && !ids.contains("workspace.controls"))
    }

    @Test("A collapsed sidebar peeks when the pointer rests on the window's edge")
    func peeksWhenCollapsed() async throws {
      let spy = SidebarSpy(SidebarFixture.state)
      let toggle = SidebarToggle()
      let screen = shell(ShellHarness(spy: spy, toggle: toggle))
      defer { screen.close() }
      toggle()
      screen.settle(0.3)
      let tracker = try #require(
        screen.allViews.first { $0 is LeadingEdgePointerTracker })
      let edge = try #require(
        NSEvent.mouseEvent(
          with: .mouseMoved, location: CGPoint(x: 2, y: 100), modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: screen.window.windowNumber,
          context: nil, eventNumber: 1, clickCount: 0, pressure: 0))
      let sidebarRows = { try screen.shownText().filter { $0 == "Beta" }.count }
      let rowsBefore = try sidebarRows()
      tracker.mouseMoved(with: edge)
      // The panel draws the sidebar's rows once the pointer has rested, however late timers run.
      #expect(try await screen.waitUntil { try sidebarRows() > rowsBefore })
      screen.settle(0.3)
      let peekMarker = screen.allViews.contains {
        $0.accessibilityIdentifier() == "sidebar-peek" && !$0.isHidden
          && $0.frame.width == AppShellMetrics.sidebarIdealWidth
      }
      #expect(peekMarker)
    }

    @Test("Launch arguments choose how the sidebar starts")
    func launchState() throws {
      let defaults = try #require(UserDefaults(suiteName: "adaptive-launch-state"))
      defer { defaults.removePersistentDomain(forName: "adaptive-launch-state") }
      #expect(SidebarLaunchState.read(defaults) == nil)
      defaults.set("peek", forKey: SidebarLaunchState.defaultsKey)
      #expect(SidebarLaunchState.read(defaults) == .peek)
      defaults.set("collapsed", forKey: SidebarLaunchState.defaultsKey)
      #expect(SidebarLaunchState.read(defaults) == .collapsed)
      defaults.set("other", forKey: SidebarLaunchState.defaultsKey)
      #expect(SidebarLaunchState.read(defaults) == nil)
    }

    @Test("The strip leaves room for what's around it, and never gets too small")
    func titlebarRoom() {
      #expect(TitlebarMetrics.trailingWidth(items: 0) == 32)
      #expect(TitlebarMetrics.trailingWidth(items: 3) == 140)
      // The traffic lights and the sidebar toggle need room once the sidebar is hidden.
      let beside = TitlebarMetrics.stripWidth(
        detailWidth: 900, isSidebarHidden: false, trailingItems: 1)
      let hidden = TitlebarMetrics.stripWidth(
        detailWidth: 900, isSidebarHidden: true, trailingItems: 1)
      #expect(beside == 900 - 68 - TitlebarMetrics.newTabControls)
      #expect(beside - hidden == TitlebarMetrics.collapsedLeading)
      #expect(
        TitlebarMetrics.stripWidth(detailWidth: 100, isSidebarHidden: true, trailingItems: nil)
          == TitlebarMetrics.minimumStrip)
      #expect(
        TitlebarMetrics.stripWidth(detailWidth: 900.5, isSidebarHidden: false, trailingItems: nil)
          == 600)

      var reported: Int?
      TitlebarTrailingItems.reduce(value: &reported) { 2 }
      #expect(reported == 2)
      // A view that says nothing keeps what an earlier one reported.
      TitlebarTrailingItems.reduce(value: &reported) { nil }
      #expect(reported == 2)
    }
  }
#endif
