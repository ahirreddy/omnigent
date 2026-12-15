#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @Suite("Tabs: the + button's menu", .serialized)
  @MainActor
  struct TabsNewTabMenuTests {
    @Test("Workspace controls retain the buttons, switch targets and mirror their order")
    func updatedControls() throws {
      let first = TabSpy()
      let next = TabSpy()
      func controls(_ spy: TabSpy, direction: InterfaceDirection) -> TabStripControls {
        var state = TabFixture.pair
        if direction == .rightToLeft {
          state.split = TabSplitState(leadingID: "one", trailingID: "two")
          state.issue = "Could not open a tab"
        }
        var actions = spy.basicActions
        actions.toggleSplit = { spy.calls.append("split") }
        return TabStripControls(state: state, actions: actions)
      }
      let root = controls(first, direction: .leftToRight).makeView()
      let screen = OffscreenWindow(root, width: 200, height: 100)
      defer { screen.close() }
      let newTab = try screen.tabButton("tab-new")
      let split = try screen.tabButton("tab-toggle-split")
      let overview = try screen.tabButton("tab-overview")
      #expect(newTab.frame.midX < split.frame.midX && split.frame.midX < overview.frame.midX)
      #expect(split.accessibilityLabel() == "Show Split View")
      #expect(split.accessibilityPerformPress())
      var context = NativeViewContext()
      context.layoutDirection = .rightToLeft
      controls(next, direction: .rightToLeft).update(root, in: context)
      screen.settle()
      #expect(try screen.tabButton("tab-new") === newTab)
      #expect(try screen.tabButton("tab-toggle-split") === split)
      #expect(try screen.tabButton("tab-overview") === overview)
      #expect(newTab.frame.midX > split.frame.midX && split.frame.midX > overview.frame.midX)
      #expect(split.accessibilityLabel() == "Hide Split View")
      #expect(newTab.accessibilityPerformPress())
      #expect(split.accessibilityPerformPress())
      #expect(first.calls == ["split"] && next.calls == ["new tab", "split"])
      #expect(screen.drawnViews.contains { $0.accessibilityIdentifier() == "tab-issue" })
    }

    private func controls(
      _ state: NewTabPageState, _ page: NewTabPageActions, spy: TabSpy,
      defaults: UserDefaults? = nil
    ) throws -> OffscreenWindow<NSView> {
      var actions = spy.basicActions
      actions.newTabMenu = { NewTabOptions(state: state, actions: page) }
      var context = NativeViewContext()
      context.settingsDefaults = try defaults ?? TabFixture.scratchDefaults()
      let view = TabStripControls(state: TabFixture.pair, actions: actions).makeView(in: context)
      return OffscreenWindow(view, width: 300, height: 400)
    }

    @Test("It lists what the session opens, with icons; each opens in a new tab")
    func everyItem() throws {
      let spy = TabSpy()
      let screen = try controls(
        NewTabPageState(canOpenBrowser: true), spy.newTabActions, spy: spy)
      defer { screen.close() }
      let menu = try screen.openMenu(control: 0)
      #expect(menu.titles == ["", "Side Chat", "Terminal", "Browser", "Remote Browser"])
      // The first pull-down item supplies the plus image. The following items are the choices.
      #expect(menu.items.filter { !$0.isSeparatorItem }.allSatisfy { $0.image != nil })
      for title in menu.titles.dropFirst() {
        try screen.choose(title, in: try screen.openMenu(control: 0))
      }
      #expect(spy.calls == ["side chat", "terminal -", "browser", "remote default"])
    }

    @Test("What the session can't open is left out")
    func leftOut() throws {
      let spy = TabSpy()
      var page = spy.newTabActions
      page.newSideChat = nil
      page.openRemoteBrowser = nil
      let screen = try controls(NewTabPageState(canOpenBrowser: false), page, spy: spy)
      defer { screen.close() }
      #expect(try screen.openMenu(control: 0).titles == ["", "Terminal"])
      let unavailable = try controls(
        NewTabPageState(remoteBrowserUnavailable: true), page, spy: spy)
      defer { unavailable.close() }
      let item = try #require(
        unavailable.openMenu(control: 0).item(named: "Remote Browser (unavailable on this server)"))
      #expect(!item.isEnabled)
    }

    @Test("With nothing to open, + opens the New Tab page")
    func nothingToOpen() throws {
      let spy = TabSpy()
      let screen = try controls(
        NewTabPageState(canOpenBrowser: true), NewTabPageActions(), spy: spy)
      defer { screen.close() }
      try screen.click(screen.tabButton("tab-new"))
      #expect(spy.calls == ["new tab"])
    }

    @Test(
      "The remote entry can check availability or reconnect from the plus menu",
      arguments: [RemoteBrowserLaunchIssue.unconfirmed, .serverDisabled, .offline])
    func recoverRemoteBrowser(issue: RemoteBrowserLaunchIssue) throws {
      var calls = 0
      var actions = NewTabPageActions()
      actions.recoverRemoteBrowser = { calls += 1 }
      let screen = try controls(NewTabPageState(remoteBrowserIssue: issue), actions, spy: TabSpy())
      defer { screen.close() }
      let menu = try screen.openMenu(control: 0)
      try screen.choose(issue.menuTitle, in: menu)
      #expect(calls == 1)
    }

    @Test("The retained launcher menu reflects the active session's current remote browser actions")
    func refreshRemoteBrowser() throws {
      let first = TabSpy()
      let next = TabSpy()
      let defaults = try TabFixture.scratchDefaults()
      func view(_ state: NewTabPageState, _ page: NewTabPageActions) -> TabStripControls {
        var actions = first.basicActions
        actions.newTabMenu = { NewTabOptions(state: state, actions: page) }
        return TabStripControls(state: TabFixture.pair, actions: actions)
      }
      var context = NativeViewContext()
      context.settingsDefaults = defaults
      let root = view(
        NewTabPageState(remoteBrowserProfiles: ["old", "default"]), first.newTabActions
      ).makeView(in: context)
      let screen = OffscreenWindow(root, width: 300, height: 400)
      defer { screen.close() }
      let before = try screen.openMenu(control: 0)
      let button = try #require(screen.drawnViews.compactMap { $0 as? MacDeferredMenuButton }.first)
      #expect(before.item(named: "Other Browser Profiles")?.submenu?.titles == ["old"])
      view(
        NewTabPageState(remoteBrowserProfiles: ["default", "work"]),
        next.newTabActions
      ).update(root, in: context)
      screen.settle()
      let after = try screen.openMenu(control: 0)
      #expect(screen.drawnViews.contains(button))
      let profiles = try #require(after.item(named: "Other Browser Profiles"))
      #expect(profiles.accessibilityIdentifier() == "tab-new-remote-browser-profiles")
      #expect(profiles.submenu?.titles == ["work"])
      #expect(
        after.item(named: "Remote Browser")?.toolTip
          == NewTabLauncher.remote(profile: "default", others: []).detail)
      try screen.choose("work", in: after)
      #expect(first.calls.isEmpty && next.calls == ["remote work"])
    }

    @Test("Terminal is there but disabled when the agent declares none")
    func noTerminals() throws {
      let spy = TabSpy()
      let screen = try controls(
        NewTabPageState(terminals: .declared([])), spy.newTabActions, spy: spy)
      defer { screen.close() }
      let menu = try screen.openMenu(control: 0)
      #expect(try #require(menu.item(named: "Terminal")).isEnabled == false)
    }

    @Test("A session's one terminal opens by name")
    func oneTerminal() throws {
      let spy = TabSpy()
      let screen = try controls(
        NewTabPageState(terminals: .declared(["build"])), spy.newTabActions, spy: spy)
      defer { screen.close() }
      try screen.choose("Terminal", in: try screen.openMenu(control: 0))
      #expect(spy.calls == ["terminal build"])
    }

    @Test("Of several terminals it names the one it opens; another picked is remembered")
    func severalTerminals() throws {
      let spy = TabSpy()
      let defaults = try TabFixture.scratchDefaults()
      let state = NewTabPageState(terminals: .declared(["zsh", "bash", "fish"]))
      let screen = try controls(state, spy.newTabActions, spy: spy, defaults: defaults)
      defer { screen.close() }
      let menu = try screen.openMenu(control: 0)
      #expect(
        menu.titles == ["", "Side Chat", "Terminal (zsh)", "Other Terminals", "Remote Browser"])
      #expect(menu.item(named: "Other Terminals")?.submenu?.titles == ["bash", "fish"])
      try screen.choose("Terminal (zsh)", in: menu)
      try screen.choose("fish", in: try screen.openMenu(control: 0))
      #expect(spy.calls == ["terminal zsh", "terminal fish"])
      #expect(defaults.string(forKey: PreferredTerminal.key) == "fish")

      let again = try screen.openMenu(control: 0)
      #expect(again.item(named: "Terminal (fish)") != nil)
      #expect(again.item(named: "Other Terminals")?.submenu?.titles == ["zsh", "bash"])
    }

    @Test("A remembered terminal this session doesn't declare leaves its first")
    func rememberedElsewhere() throws {
      let defaults = try TabFixture.scratchDefaults()
      defaults.set("nu", forKey: PreferredTerminal.key)
      let spy = TabSpy()
      let screen = try controls(
        NewTabPageState(terminals: .declared(["zsh", "bash"])), spy.newTabActions, spy: spy,
        defaults: defaults)
      defer { screen.close() }
      try screen.choose("Terminal (zsh)", in: try screen.openMenu(control: 0))
      #expect(spy.calls == ["terminal zsh"])
    }

    @Test("Remote Browser offers each of the machine's profiles")
    func remoteProfiles() throws {
      let spy = TabSpy()
      let screen = try controls(
        NewTabPageState(remoteBrowserProfiles: ["work", "default", "home"]), spy.newTabActions,
        spy: spy)
      defer { screen.close() }
      let menu = try screen.openMenu(control: 0)
      #expect(menu.item(named: "Remote Browser")?.submenu == nil)
      #expect(menu.item(named: "Other Browser Profiles")?.submenu?.titles == ["work", "home"])
      try screen.choose("Remote Browser", in: menu)
      try screen.choose("home", in: menu)
      #expect(spy.calls == ["remote default", "remote home"])
    }

    @Test("The remembered terminal counts only while the session declares it")
    func preferredTerminal() throws {
      #expect(PreferredTerminal.resolve(["zsh", "bash"], preferred: nil) == "zsh")
      #expect(PreferredTerminal.resolve(["zsh", "bash"], preferred: "bash") == "bash")
      #expect(PreferredTerminal.resolve(["zsh", "bash"], preferred: "fish") == "zsh")
      #expect(PreferredTerminal.resolve([], preferred: "bash") == nil)
      let defaults = try TabFixture.scratchDefaults()
      #expect(PreferredTerminal.stored(in: defaults) == nil)
      defaults.set("fish", forKey: PreferredTerminal.key)
      #expect(PreferredTerminal.stored(in: defaults) == "fish")
    }
  }
#endif
