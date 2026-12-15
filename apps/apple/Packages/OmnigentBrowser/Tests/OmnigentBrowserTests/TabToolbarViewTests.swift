#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import Testing

  @testable import OmnigentBrowser

  @MainActor
  @Suite("Tab toolbar, off screen", .serialized)
  struct TabToolbarViewTests {
    private func toolbar(_ fixture: TabFixture) -> BrowserTabToolbar {
      BrowserTabToolbar(
        model: fixture.model, environment: fixture.environment, sheet: { _ in })
    }

    @Test("back and forward follow the page's history and reach the tab")
    func backAndForward() async throws {
      let fixture = try TabFixture()
      let tab = try fixture.tab
      let screen = OffscreenWindow(toolbar(fixture), width: 900, height: 60)
      defer { screen.close() }
      #expect(screen.buttons.count >= 3)
      #expect(!screen.buttons[0].isEnabled)
      #expect(!screen.buttons[1].isEnabled)
      tab.state.canGoBack = true
      tab.state.canGoForward = true
      await screen.catchUp()
      #expect(screen.buttons[0].isEnabled)
      #expect(screen.buttons[1].isEnabled)
      try screen.clickButton(at: 0)
      try screen.clickButton(at: 1)
      #expect(tab.commands == ["back", "forward"])
    }

    @Test("the reload button stops a load, and reloads otherwise")
    func reloadAndStop() async throws {
      let fixture = try TabFixture()
      let tab = try fixture.tab
      let screen = OffscreenWindow(toolbar(fixture), width: 900, height: 60)
      defer { screen.close() }
      let reload = try #require(
        screen.buttons.first { $0.accessibilityIdentifier() == "browser.reload" })
      try screen.clickButton(at: 2)
      #expect(tab.commands == ["reload"])
      let reloadFrame = reload.convert(reload.bounds, to: nil)
      #expect(screen.window.makeFirstResponder(reload))
      tab.state.isLoading = true
      await screen.catchUp()
      #expect(screen.window.firstResponder === reload)
      #expect(reload.convert(reload.bounds, to: nil) == reloadFrame)
      try screen.clickButton(at: 2)
      #expect(tab.commands == ["reload", "stop"])
      #expect(screen.buttons.first { $0.accessibilityIdentifier() == "browser.stop" } === reload)
      #expect(reload.accessibilityLabel() == "Stop")
      tab.state.isLoading = false
      await screen.catchUp()
      #expect(reload.accessibilityIdentifier() == "browser.reload")
      #expect(reload.accessibilityLabel() == "Reload")
      #expect(screen.nothingOnScreen)
    }

    @Test("the mute button shows only for audio, and toggles the tab")
    func mute() async throws {
      let fixture = try TabFixture()
      let tab = try fixture.tab
      let screen = OffscreenWindow(toolbar(fixture), width: 900, height: 60)
      defer { screen.close() }
      let quiet = screen.buttons.count
      tab.state.isAudible = true
      await screen.catchUp()
      #expect(screen.buttons.count == quiet + 1)
      // Back, forward, reload, the bookmark star and then mute.
      try screen.clickButton(at: 4)
      #expect(tab.state.isMuted)
      #expect(fixture.model.isMuted)
      tab.state.isAudible = false
      await screen.catchUp()
      #expect(screen.buttons.count == quiet + 1)
      try screen.clickButton(at: 4)
      #expect(!tab.state.isMuted)
      await screen.catchUp()
      #expect(screen.buttons.count == quiet)
    }

    @Test("the zoom badge shows away from 100%, and resets it")
    func zoomBadge() async throws {
      let fixture = try TabFixture()
      let tab = try fixture.tab
      let screen = OffscreenWindow(toolbar(fixture), width: 900, height: 60)
      defer { screen.close() }
      let plain = screen.buttons.count
      fixture.model.zoomIn()
      await screen.catchUp()
      #expect(screen.buttons.count == plain + 1)
      #expect(tab.state.zoomFactor > 1)
      try screen.clickButton(at: 4)
      #expect(tab.state.zoomFactor == 1)
      await screen.catchUp()
      #expect(screen.buttons.count == plain)
    }

    @Test("a page that can't be bookmarked has no star")
    func starFollowsThePage() async throws {
      let fixture = try TabFixture(url: "about:blank")
      let screen = OffscreenWindow(toolbar(fixture), width: 900, height: 60)
      defer { screen.close() }
      let blank = screen.buttons.count
      fixture.model.load(try testURL("https://b.example/"))
      await screen.catchUp()
      #expect(screen.buttons.count == blank + 1)
      try screen.clickButton(at: 3)
      #expect(fixture.model.isBookmarked)
      try screen.clickButton(at: 3)
      #expect(!fixture.model.isBookmarked)
    }

    @Test("the overflow menu runs its commands and opens its sheets")
    func overflowMenu() async throws {
      let fixture = try TabFixture()
      let tab = try fixture.tab
      let sheet = SheetRecorder()
      let screen = OffscreenWindow(
        BrowserPageMenu(
          model: fixture.model, environment: fixture.environment,
          sheet: { sheet.value = $0 }), width: 200, height: 60)
      defer { screen.close() }
      let menu = try screen.popupMenu()
      let expected: [(String, BrowserTabSheet)] = [
        ("History", .history), ("Bookmarks", .bookmarks), ("Downloads", .downloads),
        ("Site Permissions…", .siteSettings), ("Clear Browsing Data…", .clearData),
        ("Profiles…", .profiles),
      ]
      for (title, target) in expected {
        try screen.choose(title, in: menu)
        #expect(sheet.value == target, "\(title)")
      }
      try screen.choose("Bookmark This Page", in: menu)
      #expect(fixture.model.isBookmarked)
      try screen.choose("Find…", in: menu)
      #expect(fixture.model.find.isVisible)
      try screen.choose("Zoom In", in: menu)
      #expect(tab.state.zoomFactor > 1)
      try screen.choose("Zoom Out", in: menu)
      #expect(tab.state.zoomFactor == 1)
      try screen.choose("Zoom In", in: menu)
      try screen.choose("Actual Size", in: menu)
      #expect(tab.state.zoomFactor == 1)
      try screen.choose("Mute Tab", in: menu)
      #expect(tab.state.isMuted)
      try screen.choose("Reload Ignoring Cache", in: menu)
      try screen.choose("Print…", in: menu)
      try screen.choose("View Source", in: menu)
      try screen.choose("Developer Tools", in: menu)
      await screen.catchUp()
      #expect(Set(tab.commands) == ["hardReload", "devtools", "print", "viewSource"])
    }

    @Test("opened again, the overflow menu offers Remove Bookmark and Unmute Tab, which undo both")
    func overflowTitlesFollowTheTab() async throws {
      let fixture = try TabFixture()
      let tab = try fixture.tab
      let screen = OffscreenWindow(
        BrowserPageMenu(
          model: fixture.model, environment: fixture.environment, sheet: { _ in }),
        width: 200, height: 60)
      defer { screen.close() }
      let first = try screen.popupMenu()
      #expect(!first.items.map(\.title).contains("Remove Bookmark"))
      #expect(!first.items.map(\.title).contains("Unmute Tab"))
      try screen.choose("Bookmark This Page", in: first)
      try screen.choose("Mute Tab", in: first)
      await screen.catchUp()
      let second = try screen.popupMenu()
      let titles = second.items.map(\.title)
      #expect(titles.contains("Remove Bookmark"))
      #expect(!titles.contains("Bookmark This Page"))
      #expect(titles.contains("Unmute Tab"))
      #expect(!titles.contains("Mute Tab"))
      try screen.choose("Remove Bookmark", in: second)
      #expect(!fixture.model.isBookmarked)
      try screen.choose("Unmute Tab", in: second)
      #expect(!tab.state.isMuted)
    }

    @Test("Show Bookmarks Bar in the overflow menu is ticked while the bar shows, and toggles it")
    func overflowBookmarksBar() async throws {
      let fixture = try TabFixture()
      let settings = fixture.environment.settings
      let screen = OffscreenWindow(
        BrowserPageMenu(
          model: fixture.model, environment: fixture.environment, sheet: { _ in }),
        width: 200, height: 60)
      defer { screen.close() }
      try #require(settings.showsBookmarksBar, "the bar shows until it is turned off")
      let first = try screen.popupMenu()
      #expect(first.items.first { $0.title == "Show Bookmarks Bar" }?.state == .on)
      try screen.choose("Show Bookmarks Bar", in: first)
      #expect(!settings.showsBookmarksBar)
      await screen.catchUp()
      let second = try screen.popupMenu()
      #expect(second.items.first { $0.title == "Show Bookmarks Bar" }?.state == .off)
      try screen.choose("Show Bookmarks Bar", in: second)
      #expect(settings.showsBookmarksBar)
    }

    @Test("the engine submenu lists what this build offers, and switches")
    func engineMenu() throws {
      let fixture = try TabFixture()
      let screen = OffscreenWindow(
        BrowserPageMenu(
          model: fixture.model, environment: fixture.environment, sheet: { _ in }),
        width: 200, height: 60)
      defer { screen.close() }
      let menu = try screen.popupMenu()
      let engines = fixture.model.controller.offeredEngines
      #expect(engines == BrowserEngineKind.allCases)
      try screen.choose(BrowserEngineKind.chromium.displayName, in: menu)
      #expect(fixture.model.engineKind == .chromium)
      #expect(fixture.environment.preferences.engine == .chromium)
    }
  }

  /// Holds what a sheet binding was set to.
  @MainActor
  final class SheetRecorder {
    var value: BrowserTabSheet?
  }
#endif
