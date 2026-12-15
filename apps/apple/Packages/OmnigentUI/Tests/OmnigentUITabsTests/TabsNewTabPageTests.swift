#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  extension OffscreenWindow {
    fileprivate func showsLauncherText(_ text: String) -> Bool {
      allViews.contains {
        guard let label = $0 as? NSTextField, !label.isHiddenOrHasHiddenAncestor else {
          return false
        }
        return label.stringValue.contains(text)
      }
    }

    fileprivate var launcherFrames: [CGRect] {
      controlFrames(including: { ($0 as? NSButton)?.isEnabled == true })
    }

    fileprivate func clickLauncher(at index: Int) throws {
      let frames = launcherFrames
      let frame = try #require(frames.indices.contains(index) ? frames[index] : nil)
      try pressLauncher(centerOf: frame)
    }
    /// AppKit tracks button releases and positions menus against the physical screen.
    fileprivate func pressLauncher(centerOf frame: CGRect) throws {
      let center = CGPoint(x: frame.midX, y: frame.midY)
      let hit = unsafe host.hitTest(host.convert(center, to: host.superview))
      let button = try #require(hit as? NSButton)
      button.performClick(nil)
      settle()
    }

    fileprivate func namedLauncher(_ id: String) throws -> NSButton {
      try withAccessibilityTree { try #require(try accessibilityElement(id) as? NSButton) }
    }
  }

  @Suite("Tabs: the new tab page", .serialized)
  @MainActor
  struct TabsNewTabPageTests {
    private func page(
      _ state: NewTabPageState, _ actions: NewTabPageActions, defaults: UserDefaults? = nil
    ) throws -> OffscreenWindow<NSView> {
      var context = NativeViewContext()
      context.settingsDefaults = try defaults ?? TabFixture.scratchDefaults()
      let view = NewTabPage(state: state, actions: actions).makeView(in: context)
      return OffscreenWindow(view, width: 800, height: 700)
    }

    @Test("Every launcher opens in the page's session")
    func launchers() throws {
      let spy = TabSpy()
      let state = NewTabPageState(sessionTitle: "Fix the build", canOpenBrowser: true)
      var actions = spy.newTabActions
      actions.openPullRequests = { spy.calls.append("pull requests") }
      let screen = try page(state, actions)
      defer { screen.close() }
      #expect(screen.showsLauncherText("New Tab"))
      #expect(screen.showsLauncherText("Opens in Fix the build"))
      #expect(!screen.showsLauncherText("New Session"))
      #expect(screen.launcherFrames.count == 5)
      for index in 0..<5 { try screen.clickLauncher(at: index) }
      #expect(
        spy.calls == ["side chat", "terminal -", "pull requests", "browser", "remote default"])
    }

    @Test("Browser shows only when the server has a web app")
    func browser() throws {
      let without = try page(NewTabPageState(), TabSpy().newTabActions)
      defer { without.close() }
      #expect(!without.showsLauncherText("Open this server's web app"))
      #expect(without.launcherFrames.count == 3)
    }

    @Test("Launchers without an action aren't offered, and an empty page says so")
    func nothingToOpen() throws {
      let screen = try page(NewTabPageState(canOpenBrowser: true), NewTabPageActions())
      defer { screen.close() }
      #expect(!screen.showsLauncherText("Side Chat"))
      #expect(!screen.showsLauncherText("Terminal"))
      #expect(!screen.showsLauncherText("Browser"))
      #expect(!screen.showsLauncherText("Opens in"))
      #expect(screen.showsLauncherText("Nothing in this session opens in a tab."))
      #expect(screen.launcherFrames.isEmpty)
    }

    @Test("A session declaring no terminals shows Terminal disabled")
    func noTerminals() throws {
      let spy = TabSpy()
      let screen = try page(NewTabPageState(terminals: .declared([])), spy.newTabActions)
      defer { screen.close() }
      #expect(screen.showsLauncherText("This session's agent declares no terminals"))
      // The disabled launcher isn't a control: Side Chat and Remote Browser are.
      #expect(screen.launcherFrames.count == 2)
      for index in 0..<2 { try screen.clickLauncher(at: index) }
      #expect(spy.calls == ["side chat", "remote default"])
    }

    @Test(
      "Remote Browser explains the capability state and offers recovery on the page",
      arguments: [RemoteBrowserLaunchIssue.unconfirmed, .serverDisabled, .offline])
    func recoverRemoteBrowser(issue: RemoteBrowserLaunchIssue) throws {
      var calls = 0
      var actions = NewTabPageActions()
      actions.recoverRemoteBrowser = { calls += 1 }
      let screen = try page(NewTabPageState(remoteBrowserIssue: issue), actions)
      defer { screen.close() }
      #expect(screen.showsLauncherText(issue.detail))
      try screen.namedLauncher("newtab-remote-browser").performClick(nil)
      #expect(calls == 1)
    }

    @Test("A session's one declared terminal starts directly")
    func oneTerminal() throws {
      let spy = TabSpy()
      let screen = try page(NewTabPageState(terminals: .declared(["build"])), spy.newTabActions)
      defer { screen.close() }
      #expect(screen.showsLauncherText("build"))
      try screen.clickLauncher(at: 1)
      #expect(spy.calls == ["terminal build"])
    }

    @Test("Of several terminals, one click opens the first; its name chooses another, kept")
    func terminalChoice() throws {
      let spy = TabSpy()
      let defaults = try TabFixture.scratchDefaults()
      let state = NewTabPageState(terminals: .declared(["zsh", "bash"]))
      let screen = try page(state, spy.newTabActions, defaults: defaults)
      defer { screen.close() }
      #expect(!screen.showsLauncherText("terminals"))
      let (name, card) = try terminalControls(screen)
      #expect(name.titleOfSelectedItem == "zsh")
      try screen.pressLauncher(centerOf: card)
      #expect(spy.calls == ["terminal zsh"])

      let menu = try #require(name.menu)
      #expect(menu.titles == ["zsh", "bash"])
      try screen.choose("bash", in: menu)
      #expect(spy.calls == ["terminal zsh"], "choosing opens nothing")
      #expect(defaults.string(forKey: PreferredTerminal.key) == "bash")
      #expect(name.titleOfSelectedItem == "bash")
      try screen.pressLauncher(centerOf: card)
      #expect(spy.calls == ["terminal zsh", "terminal bash"])

      let again = try page(state, spy.newTabActions, defaults: defaults)
      defer { again.close() }
      #expect(try terminalControls(again).name.titleOfSelectedItem == "bash", "remembered")
    }

    @Test("A remembered terminal the session doesn't declare leaves the first")
    func rememberedElsewhere() throws {
      let spy = TabSpy()
      let defaults = try TabFixture.scratchDefaults()
      defaults.set("fish", forKey: PreferredTerminal.key)
      let screen = try page(
        NewTabPageState(terminals: .declared(["zsh", "bash"])), spy.newTabActions,
        defaults: defaults)
      defer { screen.close() }
      let (name, card) = try terminalControls(screen)
      #expect(name.titleOfSelectedItem == "zsh")
      try screen.pressLauncher(centerOf: card)
      #expect(spy.calls == ["terminal zsh"])
      #expect(defaults.string(forKey: PreferredTerminal.key) == "fish", "kept for other sessions")
    }

    /// The Terminal launcher's name menu, and the launcher around it.
    private func terminalControls(_ screen: OffscreenWindow<NSView>) throws
      -> (name: NSPopUpButton, card: CGRect)
    {
      let name = try #require(screen.allViews.compactMap { $0 as? NSPopUpButton }.first)
      let frame = name.convert(name.bounds, to: screen.host)
      let center = CGPoint(x: frame.midX, y: frame.midY)
      let card = try #require(
        screen.launcherFrames.first { $0.contains(center) && $0.width > frame.width * 2 })
      return (name, card)
    }

    @Test("Remote Browser streams immediately and offers other host profiles separately")
    func remoteBrowser() throws {
      let spy = TabSpy()
      let single = try page(NewTabPageState(remoteBrowserProfiles: ["work"]), spy.newTabActions)
      defer { single.close() }
      try single.clickLauncher(at: 2)
      let several = try page(
        NewTabPageState(remoteBrowserProfiles: ["work", "default", "home"]), spy.newTabActions)
      defer { several.close() }
      #expect(several.showsLauncherText("Stream live video from this session’s host"))
      try several.namedLauncher("newtab-remote-browser").performClick(nil)
      let profile = try several.namedLauncher("newtab-remote-browser-profiles")
      let menu = try #require(profile.menu)
      #expect(menu.titles == ["work", "home"])
      try several.choose("home", in: menu)
      #expect(spy.calls == ["remote work", "remote default", "remote home"])
    }

    @Test("The focused launcher activates from the keyboard")
    func keyboard() throws {
      let spy = TabSpy()
      let screen = try page(NewTabPageState(), spy.newTabActions)
      defer { screen.close() }
      let terminal = try screen.namedLauncher("newtab-terminal")
      #expect(screen.window.makeFirstResponder(terminal))
      try screen.press(keyCode: 49, characters: " ")
      #expect(spy.calls == ["terminal -"])
    }

    @Test("A compact window pads less")
    func compact() throws {
      func picture(_ layout: LayoutWidth) throws -> Data {
        let rendered = try RenderSupport.render(
          width: 500, height: 300, scheme: .light, layout: layout
        ) { context in
          NewTabPage(state: NewTabPageState(), actions: NewTabPageActions()).makeView(in: context)
        }
        return try #require(rendered.image.tiffRepresentation)
      }
      #expect(try picture(.compact) != picture(.regular))
    }
  }
#else
  import UIKit
  import OmnigentPlatform
  import Testing
  @testable import OmnigentUIComponents

  @Suite("Tabs: the touch new tab page")
  @MainActor
  struct TouchNewTabPageTests {
    private func controls(_ grid: NewTabPageGrid) -> [UIButton] {
      grid.subviews.flatMap(\.subviews).compactMap { $0 as? UIButton }
    }

    @Test("Launchers retain controls and use the current session's routes")
    func routes() throws {
      let state = NewTabPageState(
        canOpenBrowser: true, terminals: .declared(["shell", "console"]),
        remoteBrowserProfiles: ["work", "default", "home"])
      var log: [String] = []
      let grid = NewTabPageGrid()
      func update(_ session: String, preferred: String) {
        var actions = NewTabPageActions(
          newTerminal: { log.append("\(session) \($0 ?? "-")") },
          openBrowser: { log.append("\(session) browser") },
          openRemoteBrowser: { log.append("\(session) \($0)") })
        actions.openPullRequests = { log.append("\(session) PRs") }
        let launchers = NewTabOptions(state: state, actions: actions).launchers(
          preferred: preferred)
        grid.show(
          NativeNewTabPage(title: session, launchers: launchers, actions: actions, compact: true) {
            log.append("remember \($0)")
          }, style: NewTabPageStyle(.init()))
        grid.fit(width: 390)
      }
      func control(_ id: String) throws -> UIButton {
        try #require(controls(grid).first { $0.accessibilityIdentifier == "newtab-\(id)" })
      }
      update("one", preferred: "shell")
      let terminal = try control("terminal")
      terminal.sendActions(for: .primaryActionTriggered)
      let picker = try control("terminal-choice")
      let other = try #require(picker.menu?.children.compactMap { $0 as? UIAction }.last)
      picker.sendAction(other)
      update("two", preferred: "console")
      #expect(try control("terminal") === terminal)
      #expect(try control("terminal-choice") === picker)
      #expect((picker.menu?.children.last as? UIAction)?.state == .on)
      terminal.sendActions(for: .primaryActionTriggered)
      try control("pull-requests").sendActions(for: .primaryActionTriggered)
      try control("browser").sendActions(for: .primaryActionTriggered)
      try control("remote-browser").sendActions(for: .primaryActionTriggered)
      let profiles = try control("remote-browser-profiles")
      #expect(profiles.menu?.children.map(\.title) == ["work", "home"])
      try profiles.sendAction(#require(profiles.menu?.children.last as? UIAction))
      #expect(
        log == [
          "one shell", "remember console", "two console", "two PRs", "two browser", "two default",
          "two home",
        ])
    }

    @Test("Compact, large-text and mirrored layouts keep controls in bounds")
    func adaptiveGrid() throws {
      let state = NewTabPageState(terminals: .declared([]), remoteBrowserIssue: .offline)
      let actions = NewTabPageActions(newSideChat: {}, newTerminal: { _ in })
      let launchers = NewTabOptions(state: state, actions: actions).launchers(preferred: nil)
      let grid = NewTabPageGrid()
      func layout(_ width: CGFloat, _ direction: InterfaceDirection, _ size: InterfaceTextSize)
        -> [CGRect]
      {
        var env = NativeViewContext()
        env.layoutDirection = direction
        env.dynamicTypeSize = size
        grid.show(
          NativeNewTabPage(
            title: nil, launchers: launchers, actions: actions, compact: width < 600,
            chooseTerminal: { _ in }), style: NewTabPageStyle(env))
        grid.fit(width: width)
        return controls(grid).map { $0.convert($0.bounds, to: grid) }
      }
      let wide = layout(800, .leftToRight, .large)
      let mirrored = layout(800, .rightToLeft, .large)
      #expect(wide.count == 3 && mirrored.count == 3)
      #expect(wide[0].minX == mirrored[2].minX && wide[1].midX == mirrored[1].midX)
      let narrow = layout(270, .leftToRight, .init(.accessibilityExtraExtraLarge))
      #expect(narrow[1].minY > narrow[0].maxY)
      let largest = UITraitCollection(preferredContentSizeCategory: .accessibilityExtraExtraLarge)
      let expected = UIFont.preferredFont(forTextStyle: .callout, compatibleWith: largest).pointSize
      let titles = grid.subviews.flatMap(\.subviews).compactMap { $0 as? UILabel }
      #expect(titles.first { $0.text == "Side Chat" }?.font.pointSize == expected)
      #expect(narrow.allSatisfy { grid.bounds.contains($0) })
      #expect(controls(grid).map(\.isEnabled) == [true, false, false])
    }
  }
#endif
