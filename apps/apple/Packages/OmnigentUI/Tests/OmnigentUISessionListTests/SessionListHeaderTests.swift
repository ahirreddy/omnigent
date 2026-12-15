#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  extension OffscreenWindow {
    fileprivate var headerActions: [NSButton] {
      allViews.compactMap { $0 as? NSButton }.filter {
        !$0.isHiddenOrHasHiddenAncestor && !$0.accessibilityIdentifier().isEmpty
      }
    }

    func headerAction(_ identifier: String) throws -> NSButton {
      try #require(headerActions.first { $0.accessibilityIdentifier() == identifier })
    }

    fileprivate var sessionActions: Set<String> {
      Set(headerActions.map { $0.accessibilityIdentifier() })
        .intersection(["sessions-new-session", "toggle-selection-mode"])
    }
  }

  @Suite("Sidebar: header, display menu and selection", .serialized)
  @MainActor
  struct SessionListHeaderTests {
    private func spyWithServers() -> SidebarSpy {
      var state = SidebarFixture.state
      state.servers = [
        ServerChoice(id: "org", name: "Corp", url: "https://corp.test", isOrganization: true),
        ServerChoice(id: "home", name: "Home", url: "https://home.test"),
      ]
      state.currentServerID = "home"
      return SidebarSpy(state)
    }

    @Test("the server menu switches, connects, opens settings and signs out")
    func serverMenu() throws {
      let spy = spyWithServers()
      let screen = OffscreenWindow(
        SidebarHeader(state: spy.state, actions: spy.actions).makeView(), width: 300, height: 60)
      defer { screen.close() }
      let menu = try screen.openMenu(try screen.headerAction("server-switcher"))
      for title in ["Corp", "Home", "Connect to New Server\u{2026}", "Server Settings\u{2026}"] {
        #expect(menu.item(named: title) != nil, "\(title)")
      }
      try screen.choose("Corp", in: menu)
      try screen.choose("Connect to New Server\u{2026}", in: menu)
      try screen.choose("Server Settings\u{2026}", in: menu)
      try screen.choose("Sign Out of Home", in: menu)
      #expect(spy.calls == ["server org", "add server", "server settings", "sign out"])
    }

    @Test(
      "the Omnigent wordmark starts a new session; Search opens the palette; the gear opens Settings"
    )
    func headerButtons() throws {
      let spy = spyWithServers()
      var opened: [String] = []
      let presenter = PalettePresenter()
      presenter.open = { query in opened.append("palette" + query) }
      let settings = SettingsScreenPresenter()
      settings.open = { opened.append("settings") }
      var context = NativeViewContext()
      context.openCommandPalette = OpenCommandPaletteAction(presenter: presenter)
      context.openSettingsPage = OpenSettingsScreenAction(presenter: settings)
      let screen = OffscreenWindow(
        SidebarHeader(state: spy.state, actions: spy.actions).makeView(in: context),
        width: 300, height: 60)
      defer { screen.close() }
      #expect(screen.headerActions.count == 4)
      try screen.click(try screen.headerAction("sidebar-brand"))
      #expect(spy.calls == ["new session"])
      try screen.click(try screen.headerAction("sidebar-search"))
      #expect(opened == ["palette"])
      try screen.click(try screen.headerAction("sidebar-settings"))
      #expect(opened == ["palette", "settings"])
    }

    @Test("without actions the header is just its wordmark and Settings, where a window has it")
    func bareHeader() throws {
      let spy = SidebarSpy(SidebarFixture.state)
      let actions = SidebarActions(sessions: SessionListActions())
      var context = NativeViewContext()
      context.openSettingsPage = OpenSettingsScreenAction(presenter: SettingsScreenPresenter())
      let screen = OffscreenWindow(
        SidebarHeader(state: spy.state, actions: actions).makeView(in: context),
        width: 300, height: 60)
      defer { screen.close() }
      #expect(screen.headerActions.map { $0.accessibilityIdentifier() } == ["sidebar-settings"])

      // No Settings page to open (a preview, the gallery): no gear.
      let plain = OffscreenWindow(
        SidebarHeader(state: spy.state, actions: actions).makeView(), width: 300, height: 60)
      defer { plain.close() }
      #expect(plain.headerActions.isEmpty)
    }

    @Test("the display menu's pickers and row details each write their one option")
    func displayMenu() throws {
      var written: [SessionDisplayOptions] = []
      let spy = SidebarSpy(SidebarFixture.state)
      spy.state.showsSharedScope = false
      let options = spy.state.display
      var actions = spy.actions
      actions.setDisplay = { written.append($0) }
      let screen = OffscreenWindow(
        SidebarHarness(spy: spy, actions: actions), width: 340, height: 800)
      defer { screen.close() }
      let menu = try screen.openMenu(try screen.headerAction("sidebar-display-menu"))
      let display = try #require(menu.item(named: "Display")?.submenu)
      #expect(display.item(named: SessionShowScope.shared.title) == nil)
      try screen.choose(SessionShowScope.archived.title, in: display)
      #expect(written.last?.show == .archived)
      let grouping = try #require(SessionGrouping.allCases.first { $0 != options.groupBy })
      try screen.choose(grouping.title, in: try #require(menu.item(named: "Grouping")?.submenu))
      #expect(written.last?.groupBy == grouping)
      #expect(written.last?.show == options.show)
      let sort = try #require(SessionSort.allCases.first { $0 != options.sortBy })
      try screen.choose(sort.title, in: try #require(menu.item(named: "Ordering")?.submenu))
      #expect(written.last?.sortBy == sort)
      let detail = try #require(SessionRowDetail.allCases.first)
      try screen.choose(detail.title, in: try #require(menu.item(named: "Show")?.submenu))
      #expect(written.last?.details.contains(detail) != options.details.contains(detail))
    }

    @Test("Select sessions turns clicks into checks, and the bar acts on them")
    func selectionFlow() throws {
      let spy = SidebarSpy(SidebarFixture.state)
      let screen = OffscreenWindow(
        SidebarHarness(spy: spy), width: 340, height: 800)
      defer { screen.close() }
      try screen.clickListElement("sessions-new-session")
      #expect(spy.calls == ["new session"])
      try screen.clickListElement("toggle-selection-mode")
      let selectedBefore = spy.selection
      try screen.clickRow(SidebarFixture.betaRow)
      try screen.clickRow(SidebarFixture.gammaRow)
      #expect(spy.selection == selectedBefore)
      try screen.clickSidebarBarButton("bulk-archive")
      #expect(spy.calls.last == "archive many beta,gamma true")

      // A navigation row leaves selection, and opens as usual.
      try screen.clickRow(1)
      #expect(spy.selection == .inbox)
      #expect(screen.sessionActions.count == 2)
    }

    @Test("Escape leaves selection, and changing Display does too")
    func leavingSelection() throws {
      let spy = SidebarSpy(SidebarFixture.state)
      let screen = OffscreenWindow(
        SidebarHarness(spy: spy), width: 340, height: 800)
      defer { screen.close() }
      try screen.clickListElement("toggle-selection-mode")
      try screen.clickRow(SidebarFixture.betaRow)
      #expect(screen.sessionActions.isEmpty)
      #expect(spy.selection == nil, "the click checked the row")
      try screen.press(keyCode: 53, characters: "\u{1B}")
      #expect(screen.sessionActions.count == 2)
      // Out of selection a click opens the row again.
      try screen.clickRow(SidebarFixture.gammaRow)
      #expect(spy.selection == .session("gamma"))

      try screen.clickListElement("toggle-selection-mode")
      #expect(screen.sessionActions.isEmpty)
      spy.state.display.show = .archived
      screen.settle()
      #expect(screen.sessionActions.count == 2)
    }

    @Test("Down and Up move the open session through the rows")
    func arrowKeys() throws {
      let spy = SidebarSpy(SidebarFixture.state)
      let screen = OffscreenWindow(
        SidebarHarness(spy: spy), width: 340, height: 800)
      defer { screen.close() }
      try screen.clickRow(SidebarFixture.betaRow)
      #expect(spy.selection == .session("beta"))
      let arrowKeys: NSEvent.ModifierFlags = [.function, .numericPad]
      try screen.press(keyCode: 125, characters: "\u{F701}", modifiers: arrowKeys)
      #expect(spy.selection == .session("gamma"))
      try screen.press(keyCode: 126, characters: "\u{F700}", modifiers: arrowKeys)
      #expect(spy.selection == .session("beta"))
    }

    @Test("bulk delete confirms, then clears what was checked")
    func bulkDelete() throws {
      let spy = SidebarSpy(SidebarFixture.state)
      let screen = OffscreenWindow(
        SidebarHarness(spy: spy), width: 340, height: 800)
      defer { screen.close() }
      try screen.clickListElement("toggle-selection-mode")
      try screen.clickRow(SidebarFixture.betaRow)
      SystemSideEffects.answer(alert: .alertFirstButtonReturn)
      try screen.clickSidebarBarButton("bulk-delete")
      #expect(spy.calls == ["delete beta"])
    }

    @Test("Delete archives the open session")
    func deleteKey() throws {
      let spy = SidebarSpy(SidebarFixture.state)
      spy.selection = .session("beta")
      let screen = OffscreenWindow(
        SidebarHarness(spy: spy), width: 340, height: 800)
      defer { screen.close() }
      let table = try #require(screen.list as? MacSidebarListView)
      #expect(screen.window.makeFirstResponder(table))
      try screen.press(keyCode: 51, characters: "\u{7F}")
      #expect(spy.calls == ["archive beta true"])
    }

    @Test("a search collapses sections only for itself")
    func searchCollapse() throws {
      let spy = SidebarSpy(SidebarFixture.state)
      let screen = OffscreenWindow(
        SidebarHarness(spy: spy), width: 340, height: 800)
      defer { screen.close() }
      spy.search = "be"
      screen.settle()
      let before = try #require(screen.list).numberOfRows
      try screen.clickListElement("sidebar-disclosure-Sessions")
      #expect(MainLoop.settle(until: { (screen.list?.numberOfRows ?? before) < before }))
      #expect(
        UserDefaults.standard.string(forKey: SidebarNavigationOrder.collapsedSectionsKey) == nil)
      try screen.clickListElement("sidebar-disclosure-Sessions")
      #expect(MainLoop.settle(until: { screen.list?.numberOfRows == before }))
    }
  }
#endif
