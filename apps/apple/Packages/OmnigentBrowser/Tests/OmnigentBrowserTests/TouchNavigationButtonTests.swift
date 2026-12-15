#if os(iOS)
  import OmnigentViewTesting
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
        view: BrowserTouchTopBar(
          model: model, environment: environment, sheet: { _ in }))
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
      let bar: UIView
      if compact {
        bar = BrowserTouchBottomBar(model: model, environment: environment, sheet: { _ in })
      } else {
        bar = BrowserTouchTopBar(model: model, environment: environment, sheet: { _ in })
      }
      let screen = try InProcessWindow(
        view: bar, width: compact ? 393 : 1024, height: 56,
        horizontalSizeClass: compact ? .compact : .regular)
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

    @Test("Share follows the page's eligibility")
    func shareButton() async throws {
      let (environment, _) = try makeEnvironment(engine: .system)
      let model = environment.makeTab()
      model.activate()
      let screen = try InProcessWindow(
        view: BrowserShareButton(model: model), width: 80, height: 44)
      defer { screen.close() }
      await screen.settle()
      let button = try #require(screen.views(UIButton.self).first)
      #expect(!button.isEnabled)
      model.load(try testURL("https://a.example/"))
      await screen.settle()
      #expect(button.isEnabled)
    }

    @Test("The address pill displays a search prompt when empty")
    func domainLabel() {
      let config = BrowserAddressDisplay(url: nil).buttonConfiguration()
      #expect(config.title == "Search or enter website")
      #expect(config.image != nil)
    }

    @Test("Clear keeps editing, Cancel restores the displayed page")
    func pillEditing() async throws {
      let (environment, _) = try makeEnvironment(engine: .system)
      let url = try testURL("https://a.example/page")
      let model = environment.makeTab(url: url)
      model.activate()
      let screen = try InProcessWindow(
        controller: BrowserTabController(model: model, environment: environment))
      defer { screen.close() }
      await screen.settle()
      let field = try #require(
        screen.views(UITextField.self).first { $0.accessibilityIdentifier == "browser.omnibox" })
      let buttons = screen.views(UIButton.self)
      let clear = try #require(
        buttons.first { $0.accessibilityIdentifier == "browser.omnibox.clear" })
      let cancel = try #require(
        buttons.first { $0.accessibilityIdentifier == "browser.omnibox.cancel" })
      #expect(clear.isHidden && cancel.isHidden)
      model.focusOmnibox()
      await screen.settle()
      #expect(field.isFirstResponder)
      field.text = "https://typed.example"
      field.sendActions(for: .editingChanged)
      await screen.settle()
      #expect(!clear.isHidden && !cancel.isHidden)
      clear.sendActions(for: .primaryActionTriggered)
      await screen.settle()
      #expect(field.text?.isEmpty == true && field.isFirstResponder && clear.isHidden)
      let tab = try #require(model.tab as? FakeTab)
      tab.state.estimatedProgress = 0.4
      tab.state.isLoading = true
      cancel.sendActions(for: .primaryActionTriggered)
      await screen.settle()
      #expect(!field.isFirstResponder && cancel.isHidden)
      #expect(field.text == url.absoluteString)
      let progress = try #require(screen.views(BrowserLoadingProgress.self).first)
      #expect(!progress.isHidden && progress.progress == 0.4)
    }
  }
#endif
