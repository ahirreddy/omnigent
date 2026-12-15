#if os(macOS)
  import OmnigentUIComponents
  import OmnigentViewTesting
  import AppKit
  import OmnigentPlatform
  import Testing

  @testable import OmnigentAppBrowser
  @testable import OmnigentBrowser

  @MainActor
  struct BrowserPaneCommandTests {
    @Test(
      "Browser commands and sheets follow the visible selected pane while both pages stay mounted")
    func followsPane() async throws {
      let fixture = try BrowserTabHostTests.Fixture()
      defer { fixture.removeDefaults() }
      let host = fixture.host
      let pages = [host.makePage(url: nil), host.makePage(url: nil)]
      let first = try #require(host.models[pages[0].id])
      let second = try #require(host.models[pages[1].id])
      var commands = NativeViewContext()
      let row = NativeStack(.horizontal)
      let views = pages.map { page in
        host.content(for: page.id, restoring: page.state, navigation: nil) {}
      }
      for view in views { row.append(view, share: 1) }
      let screen = OffscreenWindow(row, width: 1000, height: 450)
      defer { screen.close() }
      func select(_ pane: Int, hidden: Int? = nil) {
        for index in views.indices {
          var context = NativeViewContext()
          context.isActiveTabPane = pane == index
          context.isTabContentHidden = hidden == index
          context.workspaceCommands = { if let active = $0 { commands = active } }
          host.update(views[index], in: context)
        }
      }
      select(0)
      #expect(await screen.waitUntil { commands.activeBrowserTab?.model === first })
      let firstPage = try #require(first.tab)
      let secondPage = try #require(second.tab)
      select(1)
      let active = try #require(commands.activeBrowserTab)
      #expect(active.model === second)
      active.model.toggleMute()
      #expect(second.isMuted)
      #expect(!first.isMuted)
      select(2)
      #expect(commands.activeBrowserTab == nil)
      select(0, hidden: 0)
      #expect(commands.activeBrowserTab == nil)
      select(0)
      #expect(commands.activeBrowserTab?.model === first)
      #expect(first.tab === firstPage)
      #expect(second.tab === secondPage)
    }
  }
#endif
