#if os(iOS)
  import OmnigentViewTesting
  import SwiftUI
  import Testing
  import UIKit

  @testable import OmnigentBrowser

  @MainActor
  @Suite(.serialized) struct TouchNavigationButtonTests {
    @Test("The address pill retains the active control while its load changes")
    func reloadAndStop() async throws {
      let (environment, _) = try makeEnvironment(engine: .system)
      let model = environment.makeTab(url: try testURL("https://example.test"))
      model.activate()
      let tab = try #require(model.tab as? FakeTab)
      let screen = try InProcessWindow(
        BrowserTouchTopBar(
          model: model, environment: environment, sheet: .constant(nil), isCompact: true))
      defer { screen.close() }
      await screen.settle()
      let reload = try #require(
        screen.views(UIButton.self).first { $0.accessibilityIdentifier == "browser.reload" })
      reload.sendActions(for: .primaryActionTriggered)
      tab.state.isLoading = true
      await screen.settle()
      #expect(
        screen.views(UIButton.self).first { $0.accessibilityIdentifier == "browser.stop" }
          === reload)
      #expect(reload.accessibilityLabel == "Stop")
      reload.sendActions(for: .primaryActionTriggered)
      #expect(tab.commands == ["reload", "stop"])
    }

    @Test(
      "History buttons follow navigation state in the phone and tablet toolbars",
      arguments: [false, true])
    func navigate(compact: Bool) async throws {
      let (environment, _) = try makeEnvironment(engine: .system)
      let model = environment.makeTab(url: try testURL("https://example.test"))
      model.activate()
      let tab = try #require(model.tab as? FakeTab)
      let screen = try InProcessWindow(
        Group {
          if compact {
            BrowserTouchBottomBar(model: model, environment: environment, sheet: .constant(nil))
          } else {
            BrowserTouchTopBar(
              model: model, environment: environment, sheet: .constant(nil), isCompact: false)
          }
        }, width: compact ? 393 : 1024, horizontalSizeClass: compact ? .compact : .regular)
      defer { screen.close() }
      await screen.settle()
      let buttons = screen.views(UIButton.self)
      let back = try #require(buttons.first { $0.accessibilityIdentifier == "browser.back" })
      let forward = try #require(buttons.first { $0.accessibilityIdentifier == "browser.forward" })
      #expect(!back.isEnabled && !forward.isEnabled)
      tab.state.canGoBack = true
      tab.state.canGoForward = true
      await screen.settle()
      #expect(back.isEnabled && forward.isEnabled)
      #expect(back.bounds.width >= 44 && back.bounds.height >= 44)
      back.sendActions(for: .primaryActionTriggered)
      forward.sendActions(for: .primaryActionTriggered)
      #expect(tab.commands == ["back", "forward"])
    }
  }
#endif
