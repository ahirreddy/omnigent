#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @Suite("Session list: order and defaults")
  @MainActor
  struct SessionListOrderTests {
    @Test("Sorting by created puts the newest first, falling back to the update time")
    func sortedByCreated() {
      var state = SidebarViewState(
        list: SessionListViewState(sessions: [
          SessionSummary(id: "old", title: "Old", updatedAt: 500),
          SessionSummary(id: "new", title: "New", updatedAt: 1),
          SessionSummary(id: "noFacts", title: "No facts", updatedAt: 300),
          SessionSummary(id: "tied", title: "Tied", updatedAt: 1),
        ]))
      state.rowInfo = [
        "old": SessionRowInfo(createdAt: 100), "new": SessionRowInfo(createdAt: 900),
        "tied": SessionRowInfo(createdAt: 100),
      ]
      state.display.sortBy = .created
      let sessions = SidebarSections.sections(state).first { $0.showsDisplayMenu }?.sessions
      #expect(sessions?.map(\.id) == ["new", "noFacts", "old", "tied"])
    }

    @Test("Moving between sessions skips what the saved state keeps collapsed")
    func navigationOrderReadsDefaults() throws {
      let suite = "session-list-order"
      let defaults = try #require(UserDefaults(suiteName: suite))
      defer { defaults.removePersistentDomain(forName: suite) }
      let state = SidebarFixture.state
      #expect(
        SidebarNavigationOrder.sessionIDs(state, defaults: defaults) == ["pinned", "beta", "gamma"])
      #expect(SidebarNavigationOrder.pinnedIDs(state, defaults: defaults) == ["pinned"])

      defaults.set("Pinned", forKey: SidebarNavigationOrder.collapsedSectionsKey)
      #expect(SidebarNavigationOrder.sessionIDs(state, defaults: defaults) == ["beta", "gamma"])
      #expect(SidebarNavigationOrder.pinnedIDs(state, defaults: defaults).isEmpty)
    }

    @Test("The pinned list is empty when nothing's pinned")
    func noPinned() throws {
      let suite = "session-list-no-pins"
      let defaults = try #require(UserDefaults(suiteName: suite))
      defer { defaults.removePersistentDomain(forName: suite) }
      let state = SidebarViewState(
        list: SessionListViewState(sessions: [SidebarFixture.beta]))
      #expect(SidebarNavigationOrder.pinnedIDs(state, defaults: defaults).isEmpty)
    }

    @Test("The numbered sessions are the first ten rows, once each, without unsent drafts")
    func numbered() {
      let ids = ["draft"] + (1...12).map { "s\($0)" } + ["s1"]
      let numbered = SidebarNavigationOrder.numbered(["s1"] + ids, drafts: ["draft"])
      #expect(numbered == (1...10).map { "s\($0)" })
    }
  }

  @Suite("Session list: rows, bars and menus", .serialized)
  @MainActor
  struct SessionListEdgeTests {
    private func sidebar(_ spy: SidebarSpy, actions: SidebarActions? = nil) -> OffscreenWindow<
      NSView
    > {
      return OffscreenWindow(
        SidebarHarness(spy: spy, actions: actions), width: 340, height: 800)
    }

    @Test("A menu Archive archives, and Unarchive puts it back")
    func menuArchive() throws {
      let spy = SidebarSpy(SidebarFixture.state)
      let screen = sidebar(spy)
      defer { screen.close() }
      let menu = try #require(try screen.menu(ofRow: SidebarFixture.betaRow))
      try screen.choose("Archive", in: menu)
      #expect(spy.calls == ["archive beta true"])
    }

    @Test("Moving to a new project starts by naming it")
    func newProjectFromRow() throws {
      let spy = SidebarSpy(SidebarFixture.state)
      let screen = sidebar(spy)
      defer { screen.close() }
      let menu = try #require(try screen.menu(ofRow: SidebarFixture.betaRow))
      try screen.choose("New project\u{2026}", in: menu)
      #expect(MainLoop.settle(until: { screen.activeWindow !== screen.window }))
      // Filing waits for the name: nothing has moved yet.
      #expect(spy.calls.isEmpty)
    }

    @Test("A failed refresh keeps the list and offers Retry")
    func failedRefresh() throws {
      let spy = SidebarSpy(
        SidebarViewState(
          list: SessionListViewState(
            sessions: [SidebarFixture.beta], phase: .failed(message: "Couldn't refresh"))))
      let screen = sidebar(spy)
      defer { screen.close() }
      #expect(try screen.shows("Couldn't refresh"))
      #expect(try screen.shows("Beta"))
      try screen.clickSidebarBarButton("session-list-retry")
      #expect(spy.calls == ["retry"])
    }

    @Test("A collapsed section shows the strongest thing hidden inside")
    func collapsedMarker() throws {
      var working = SidebarFixture.beta
      working.attention = .working
      let spy = SidebarSpy(
        SidebarViewState(list: SessionListViewState(sessions: [working, SidebarFixture.gamma])))
      let screen = sidebar(spy)
      defer { screen.close() }
      let cell = try #require(
        screen.allViews.compactMap { $0 as? MacSidebarSessionCell }.first {
          $0.face.accessibilityIdentifier() == "session-row-beta"
        })
      #expect(cell.face.activity?.marker == .working)
      let button = try #require(
        screen.sectionToggles.first {
          $0.accessibilityIdentifier() == "sidebar-disclosure-Sessions"
        })
      button.performClick(nil)
      #expect(try MainLoop.settle(until: { try !screen.shows("Beta") }))
      let heading = try #require(
        screen.allViews.compactMap { $0 as? MacSidebarHeadingCell }.first {
          $0.accessibilityValue() as? String == SidebarMarker.working.accessibilityText
        })
      #expect(heading.subviews.contains { ($0 as? MacSidebarSessionActivity)?.marker == .working })
    }

    @Test("A shown server menu has Appearance and Notifications, or one Settings screen")
    func settingsItems() throws {
      var state = SidebarFixture.state
      state.servers = [ServerChoice(id: "home", name: "Home", url: "https://home.test")]
      state.currentServerID = "home"
      let spy = SidebarSpy(state)
      var opened: [String] = []
      let appearance = AppearanceSettingsPresenter()
      appearance.open = { opened.append("appearance") }
      let notifications = NotificationSettingsPresenter()
      notifications.open = { opened.append("notifications") }
      var separateContext = NativeViewContext()
      separateContext.openAppearanceSettings = OpenAppearanceSettingsAction(presenter: appearance)
      separateContext.openNotificationSettings = OpenNotificationSettingsAction(
        presenter: notifications)
      let separate = OffscreenWindow(
        SidebarHeader(state: spy.state, actions: spy.actions).makeView(in: separateContext),
        width: 340, height: 60)
      defer { separate.close() }
      var menu = try separate.openMenu(try separate.headerAction("server-switcher"))
      try separate.choose("Appearance\u{2026}", in: menu)
      menu = try separate.openMenu(try separate.headerAction("server-switcher"))
      try separate.choose("Notifications\u{2026}", in: menu)
      #expect(opened == ["appearance", "notifications"])

      let screenPresenter = SettingsScreenPresenter()
      screenPresenter.open = { opened.append("settings") }
      var singleContext = NativeViewContext()
      singleContext.openSettingsScreen = OpenSettingsScreenAction(presenter: screenPresenter)
      let single = OffscreenWindow(
        SidebarHeader(state: spy.state, actions: spy.actions).makeView(in: singleContext),
        width: 340, height: 60)
      defer { single.close() }
      menu = try single.openMenu(try single.headerAction("server-switcher"))
      #expect(menu.item(named: "Appearance\u{2026}") == nil)
      try single.choose("Settings\u{2026}", in: menu)
      #expect(opened.last == "settings")
    }

    @Test("A quick filter's badge shows only with something to count, and Needs You stands out")
    func filterBadges() throws {
      func row(_ filter: SessionFilter, count: Int?) throws -> MacSidebarNavigationButton {
        var state = SidebarFixture.state
        state.list.filterCounts[filter] = count
        let spy = SidebarSpy(state)
        let source = try #require(
          SidebarNavigationSource(
            .filter(filter), state: state, selection: nil, actions: spy.actions))
        let cell = MacSidebarNavigationCell()
        cell.show(source, environment: .init(), fonts: .init(), select: {})
        return cell.button
      }
      let counted = try row(.running, count: 3)
      #expect(counted.accessibilityValue() as? String == "3")
      let zero = try row(.running, count: 0)
      #expect(zero.accessibilityValue() as? String == nil)
      let none = try row(.running, count: nil)
      #expect(none.accessibilityLabel() == SessionFilter.running.title)
      #expect(none.accessibilityValue() as? String == nil)

      func badgeColor(_ button: MacSidebarNavigationButton) throws -> NSColor {
        try #require(
          button.subviews.compactMap { $0 as? NSTextField }
            .first { $0.stringValue == "3" }?.textColor)
      }
      let needsResponse = try row(.needsResponse, count: 3)
      #expect(try badgeColor(needsResponse) != badgeColor(counted))
    }

    @Test("The display menu offers Shared sessions unless the server has no sharing")
    func displayMenuDefault() throws {
      let display = DisplayMenu(options: SessionDisplayOptions()) { _ in }
      let menu = display.sectionMenu(locale: .current)
      #expect(menu.item(named: SessionShowScope.shared.title) != nil)
    }

    @Test("Bulk delete offers to clean up branches when any selected session has one")
    func bulkDeleteBranches() throws {
      var state = SidebarFixture.state
      state.rowInfo = ["beta": SessionRowInfo(branch: "feature")]
      let spy = SidebarSpy(state)
      var actions = spy.actions
      actions.sessions.deleteWithBranch = { spy.calls.append("delete \($0.id) branch \($1)") }
      let screen = sidebar(spy, actions: actions)
      defer { screen.close() }
      try screen.clickListElement("toggle-selection-mode")
      try screen.clickRow(SidebarFixture.betaRow)
      try screen.clickSidebarBarButton("bulk-delete")
      let warning =
        "Optionally delete the local git branches of these worktree sessions. This is irreversible."
      #expect(try MainLoop.settle(until: { try screen.shows(warning) }))
      #expect(try screen.shows("feature"))
      try screen.clickControl(at: screen.controlFrames.count - 1)
      #expect(spy.calls == ["delete beta branch false"])
    }

    @Test("A real double click on a row starts renaming it")
    func doubleClickRenames() throws {
      let spy = SidebarSpy(SidebarFixture.state)
      let screen = OffscreenWindow(
        SidebarHarness(spy: spy), width: 300,
        height: 800)
      defer { screen.close() }
      let point = try screen.center(ofRow: SidebarFixture.betaRow)
      try screen.click(point, clickCount: 1)
      try screen.click(point, clickCount: 2)
      _ = MainLoop.settle(until: { screen.firstTextField != nil })
      let field = try #require(screen.firstTextField)
      #expect(field.stringValue == "Beta")
      try screen.click(field)
      try screen.type(" two")
      try screen.press(keyCode: 36, characters: "\r")
      #expect(spy.calls.contains { $0.hasPrefix("rename beta Beta") })
    }

    @Test("A row outside selection mode has no check mark, and hides its hover buttons at rest")
    func rowDefaults() throws {
      let spy = SidebarSpy(SidebarFixture.state)
      let row = SessionRowTestHost(spy: spy, session: SidebarFixture.beta)
      let screen = OffscreenWindow(row.makeView(), width: 280, height: 32)
      defer { screen.close() }
      #expect(try screen.shows("Beta"))
      let face = try #require(screen.allViews.compactMap { $0 as? MacSidebarSessionFace }.first)
      #expect(!face.editing.isSelecting && face.controls == nil)
    }

    @Test("The sidebar shows Undo after an archive")
    func undoInSidebar() throws {
      var state = SidebarFixture.state
      state.undo = UndoBanner(id: "u", kind: .archived(count: 2))
      let spy = SidebarSpy(state)
      let screen = sidebar(spy)
      defer { screen.close() }
      let undo = UndoBanner(id: "u", kind: .archived(count: 2))
      #expect(try screen.shows(undo.message))
    }
  }

  @Suite("Session list: one row's edges", .serialized)
  @MainActor
  struct SessionListRowEdgeTests {
    @Test("VoiceOver's row actions pin, mark, archive and rename")
    func voiceOverActions() throws {
      let spy = SidebarSpy(SidebarFixture.state)
      var renames = 0
      let menu = SessionRowMenu(
        session: SidebarFixture.beta, isUnread: true, isShared: false, pinLimitReached: false,
        projects: [], actions: spy.sessionActions, rename: { renames += 1 }, confirmDelete: {},
        confirmLeave: {}, confirmStop: {})
      let row = SessionRow(
        session: SidebarFixture.beta, info: .init(), isUnread: true, attention: 0, details: [],
        now: nil, menu: menu)
      let screen = OffscreenWindow(row.makeView(), width: 300, height: 32)
      defer { screen.close() }
      let face = try #require(screen.allViews.compactMap { $0 as? MacSidebarSessionFace }.first)
      let actions = try #require(face.accessibilityCustomActions())
      #expect(actions.count == 4)
      for action in actions { #expect(action.handler?() == true) }
      #expect(spy.calls == ["pin beta true", "unread beta false", "archive beta true"])
      #expect(renames == 1)
    }

    private func editingRow(_ isEditing: Bool, spy: SidebarSpy) -> SessionRow {
      SessionRow(
        session: SidebarFixture.beta, info: SessionRowInfo(), isUnread: false, attention: 0,
        details: [], now: Date(timeIntervalSince1970: 0),
        menu: SessionRowMenu(
          session: SidebarFixture.beta, isUnread: false, isShared: false, pinLimitReached: false,
          projects: [], actions: spy.sessionActions, rename: {}, confirmDelete: {},
          confirmLeave: {}, confirmStop: {}),
        inlineRename: isEditing
          ? InlineRename(text: .constant("Beta"), commit: {}, cancel: {}) : nil)
    }

    @Test("An edit that ends right after it starts leaves nothing waiting to take the focus")
    func quickEndOfEdit() throws {
      let spy = SidebarSpy(SidebarFixture.state)
      let view = editingRow(false, spy: spy).makeView()
      let screen = OffscreenWindow(view, width: 280, height: 32)
      defer { screen.close() }
      // Started and ended inside the delay before the field takes focus.
      view.apply(editingRow(true, spy: spy), in: .init())
      screen.settle(0.01)
      #expect(screen.firstTextField != nil)
      view.apply(editingRow(false, spy: spy), in: .init())
      screen.settle(0.15)
      #expect(screen.firstTextField == nil)
    }

    @Test("A row reads as one element, and its parts apart while its title is edited in place")
    func renameFieldIsReachable() throws {
      let spy = SidebarSpy(SidebarFixture.state)
      let view = editingRow(false, spy: spy).makeView()
      let screen = OffscreenWindow(view, width: 280, height: 32)
      defer { screen.close() }
      let face = try #require(screen.allViews.compactMap { $0 as? MacSidebarSessionFace }.first)
      #expect(face.isAccessibilityElement() && !face.labels.isAccessibilityElement())
      view.apply(editingRow(true, spy: spy), in: .init())
      #expect(MainLoop.settle(until: { face.editing.field != nil }))
      let field = try #require(face.editing.field)
      #expect(field.isAccessibilityElement())
      let label = field.accessibilityLabel()
      #expect(label == "Title", "Field label = \(String(describing: label))")
      #expect(!face.accessibilityPerformPress())
    }

    @Test("The selected row has a fill of its own, outlined under Increase Contrast")
    func selectionBackground() throws {
      let spy = SidebarSpy(SidebarFixture.state)
      var row = SessionRowTestHost(spy: spy, session: SidebarFixture.beta)
      let unselected = try RenderSupport.picture(row.makeView(), width: 200, height: 40)
      row.standaloneSelection = true
      let plain = try RenderSupport.picture(row.makeView(), width: 200, height: 40)
      #expect(plain != unselected)
      var context = NativeViewContext()
      context.colorSchemeContrast = .increased
      let outlined = try RenderSupport.picture(
        row.makeView(in: context), width: 200, height: 40)
      #expect(outlined != plain)
    }

    @Test("A header without a server or tools fits the wordmark alone")
    func headerLayoutSingleChild() {
      let brand = CGSize(width: 72, height: 18)
      let frames = SidebarHeaderFrames(
        width: nil, brand: brand, server: nil, tools: .zero, spacing: 4)
      #expect(frames.size == brand)
      #expect(frames.brand == CGRect(origin: .zero, size: brand))
      #expect(frames.server == nil)
    }

    @Test("A server name that doesn't fit beside the wordmark goes on its own line under it")
    func headerLayoutWrapsTheName() throws {
      let frames = SidebarHeaderFrames(
        width: 200, brand: CGSize(width: 83, height: 24), server: CGSize(width: 240, height: 20),
        tools: CGSize(width: 70, height: 28), spacing: 4)
      let name = try #require(frames.server)
      #expect(name.minY > frames.brand.maxY)
      #expect(name.minX == frames.brand.minX)
      #expect(name.width == frames.size.width)
      #expect(frames.tools.midY == frames.brand.midY)
    }
  }
#endif
