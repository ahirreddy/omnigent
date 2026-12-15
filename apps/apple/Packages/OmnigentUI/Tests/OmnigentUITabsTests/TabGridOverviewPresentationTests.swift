#if os(iOS)
  import Observation
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing
  import UIKit

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  extension TabGridOverviewTests {
    @MainActor @Observable final class Workspace {
      var showsOverview = false
      var tabs = TabFixture.pair
      let spy = TabSpy()
    }

    @Test("The workspace presents and dismisses a live UIKit overview in its own window")
    func workspacePresentation() async throws {
      let workspace = Workspace()
      let anchor = ObservedTabControl {
        TabOverviewPresentation(
          isPresented: NativeValue(
            get: { workspace.showsOverview }, set: { workspace.showsOverview = $0 }),
          state: workspace.tabs, actions: workspace.spy.actions)
      }
      let screen = try InProcessWindow(view: anchor)
      defer { screen.close() }
      screen.window.windowScene = try #require(
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
      screen.window.makeKeyAndVisible()
      await screen.settle()
      workspace.showsOverview = true
      await screen.settle(.milliseconds(500))
      let overview = try #require(
        screen.controller.presentedViewController as? MobileTabOverviewController)
      #expect(
        overview.modalPresentationStyle == .overFullScreen && overview.view.accessibilityViewIsModal
      )
      let grid = try #require(overview.children.compactMap { $0 as? MobileTabGridController }.first)
      #expect(grid.source.snapshot().itemIdentifiers == ["one", "two"])
      workspace.tabs.tabs.append(TabFixture.tab("three"))
      await screen.settle()
      #expect(screen.controller.presentedViewController === overview)
      #expect(grid.source.snapshot().itemIdentifiers == ["one", "two", "three"])
      grid.collectionView(
        grid.collectionView, performPrimaryActionForItemAt: IndexPath(item: 2, section: 0))
      await screen.settle(.milliseconds(550))
      #expect(workspace.spy.calls == ["select three"])
      #expect(!workspace.showsOverview && screen.controller.presentedViewController == nil)

      workspace.showsOverview = true
      await screen.settle(.milliseconds(500))
      let reopened = try #require(
        screen.controller.presentedViewController as? MobileTabOverviewController)
      #expect(reopened.accessibilityPerformEscape())
      await screen.settle(.milliseconds(550))
      #expect(!workspace.showsOverview && screen.controller.presentedViewController == nil)

      workspace.showsOverview = true
      await screen.settle(.milliseconds(500))
      #expect(screen.controller.presentedViewController is MobileTabOverviewController)
      workspace.showsOverview = false
      await screen.settle()
      #expect(screen.controller.presentedViewController == nil)
    }
  }
#endif
