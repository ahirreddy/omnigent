#if os(macOS) && DEBUG
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import Observation
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  /// The sidebar's rows and the tabs a host holds, changed from the test.
  @MainActor
  @Observable
  private final class HostContent {
    var sidebar = SidebarFixture.state
    var tabs = TabsState(tabs: [TabFixture.tab("a")], selectedID: "a")
    var search = ""
    var showsTabs = true
    var selection: SidebarDestination?

    var selectionBinding: NativeValue<SidebarDestination?> {
      NativeValue(get: { self.selection }, set: { self.selection = $0 })
    }

    func readingShell() -> NSView {
      let spy = SidebarSpy(SidebarFixture.state)
      return AppShell(
        sidebar: { self.sidebar }, selection: selectionBinding,
        searchText: { NativeValue(get: { self.search }, set: { self.search = $0 }) },
        actions: spy.actions,
        tabs: ShellTabs(isShown: { self.showsTabs }, content: { (self.tabs, TabActions()) }),
        detail: { context in
          NSTextField(labelWithString: context.tabsInTitlebar ? "under a strip" : "no strip")
            .countsRenders("probe")
        }
      ).makeView()
    }
  }

  extension AdaptiveShellTests {
    private func tabItems(_ screen: OffscreenWindow<NSView>) -> [NSToolbarItem] {
      toolbarItems(screen).filter {
        ["workspace.tabs", "workspace.controls"].contains($0.itemIdentifier.rawValue)
      }
    }
  }

  extension AdaptiveShellTests {
    private func toolbarTitles(_ screen: OffscreenWindow<NSView>) throws -> [String] {
      // An offscreen window doesn't lay out its titlebar with the content view.
      for item in toolbarItems(screen) { item.view?.layoutSubtreeIfNeeded() }
      return try screen.toolbarText()
    }

    @Test("A session's row renders the sidebar and a tab's title the strip, not the shell")
    func hostStateRendersWhereItShows() async throws {
      let content = HostContent()
      let screen = titled(content.readingShell())
      defer { screen.close() }
      await screen.settleTasks()
      let forRow = await RenderTally.recordingAsync {
        content.sidebar = SidebarViewState(
          list: SessionListViewState(sessions: [SidebarFixture.beta]))
        await screen.settleTasks()
      }
      #expect(forRow == ["sidebar": 1, "session row": 1], "\(forRow)")
      #expect(try screen.shows("Beta"))
      #expect(try !screen.shows("Gamma"))
      #expect(try toolbarTitles(screen).contains("A"))
      let forTitle = await RenderTally.recordingAsync {
        content.tabs = TabsState(tabs: [TabFixture.tab("b")], selectedID: "b")
        await screen.settleTasks()
      }
      #expect(forTitle == ["strip": 1, "tab controls": 1], "\(forTitle)")
      #expect(try toolbarTitles(screen).contains("B"), "the strip shows the new tab")
      #expect(try !toolbarTitles(screen).contains("A"), "and not the one it replaced")
    }

    @Test("The selection renders the detail, which shows it, and not the shell")
    func selectionRendersTheDetail() async throws {
      let content = HostContent()
      let actions = SidebarSpy(SidebarFixture.state).actions
      let shell = AppShell(
        sidebar: content.sidebar, selection: content.selectionBinding, searchText: .constant(""),
        actions: actions
      ) { destination, _ in
        NSTextField(labelWithString: "detail of \(destination.map { "\($0)" } ?? "nothing")")
      }
      let screen = OffscreenWindow(shell.makeView(), width: 1100, height: 700)
      defer { screen.close() }
      await screen.settleTasks()
      #expect(try screen.shows("detail of nothing"))
      let forSelection = await RenderTally.recordingAsync {
        content.selection = .session("beta")
        await screen.settleTasks()
      }
      #expect(forSelection["shell"] == nil, "\(forSelection)")
      #expect(forSelection["sidebar"] == nil, "\(forSelection)")
      #expect(try screen.shows("detail of session(\"beta\")"))
    }

    @Test("A page takes the strip away without rendering it or the detail under it")
    func pageHidesTheStrip() async throws {
      let content = HostContent()
      let screen = titled(content.readingShell())
      defer { screen.close() }
      await screen.settleTasks()
      #expect(tabItems(screen).compactMap(\.view).count == 2)
      let forPage = await RenderTally.recordingAsync {
        content.showsTabs = false
        await screen.settleTasks()
      }
      #expect(forPage.isEmpty, "\(forPage)")
      #expect(tabItems(screen).compactMap(\.view).isEmpty, "the strip and its controls left")
      #expect(try screen.shows("under a strip"), "what sits under the page is told nothing new")
      let forBack = await RenderTally.recordingAsync {
        content.showsTabs = true
        await screen.settleTasks()
      }
      #expect(forBack == ["strip": 1, "tab controls": 1], "\(forBack)")
      #expect(tabItems(screen).compactMap(\.view).count == 2)
      #expect(try toolbarTitles(screen).contains("A"), "the strip is back with its tab")
    }

    @Test("A collapse the split view makes renders the strip, not the shell, sidebar or detail")
    func splitViewToggleRendersTheStrip() async throws {
      let content = HostContent()
      let screen = titled(content.readingShell())
      defer { screen.close() }
      await screen.settleTasks()
      let split = try #require(screen.allViews.lazy.compactMap { $0 as? NSSplitView }.first)
      let controller = try #require(split.delegate as? NSSplitViewController)
      let sidebar = try #require(controller.splitViewItems.first)
      for isHidden in [true, false] {
        let forToggle = await RenderTally.recordingAsync {
          // As View > Hide Sidebar, Control-Command-S and the toolbar's button send it.
          controller.toggleSidebar(nil)
          await screen.settleTasks()
        }
        #expect(sidebar.isCollapsed == isHidden)
        let others = forToggle.filter { $0.key != "strip" }
        #expect(others.isEmpty, "\(others)")
        #expect(forToggle["strip", default: 0] <= 2)
      }
    }

    @Test("The search text renders the sidebar, which shows it, and not the shell")
    func searchTextRendersTheSidebar() async throws {
      let content = HostContent()
      let screen = titled(content.readingShell())
      defer { screen.close() }
      await screen.settleTasks()
      let previous = try #require(screen.allViews.compactMap { $0 as? NSSearchField }.first)
      let forSearch = await RenderTally.recordingAsync {
        content.search = "zeta"
        await screen.settleTasks()
      }
      #expect(forSearch == ["session row": 3], "\(forSearch)")
      let fields = screen.allViews.compactMap { $0 as? NSSearchField }
      #expect(fields.first === previous)
      #expect(fields.map(\.stringValue) == ["zeta"], "the search field shows the host's text")
    }
  }
#endif
