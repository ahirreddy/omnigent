#if os(iOS)
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing
  import UIKit

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @Suite("The mobile New Tab launcher", .serialized)
  @MainActor
  struct MobileNewTabMenuTests {
    private func controls(
      state: NewTabPageState, actions: NewTabPageActions, spy: TabSpy, defaults: UserDefaults
    ) -> UIView {
      var tabs = spy.basicActions
      tabs.newTabMenu = { NewTabOptions(state: state, actions: actions) }
      var context = NativeViewContext()
      context.settingsDefaults = defaults
      return TabStripControls(state: TabFixture.pair, actions: tabs).makeView(in: context)
    }

    @Test("VoiceOver opens the native launcher and choosing a terminal is remembered")
    func chooseTerminal() async throws {
      let spy = TabSpy()
      let defaults = try TabFixture.scratchDefaults()
      let screen = try InProcessWindow(
        view: controls(
          state: .init(terminals: .declared(["shell", "alternate"])), actions: spy.newTabActions,
          spy: spy, defaults: defaults))
      defer { screen.close() }
      await screen.settle()
      let button = try #require(screen.views(MobileNewTabMenu.Button.self).first)
      #expect(button.showsMenuAsPrimaryAction && button.isPointerInteractionEnabled)
      #expect(button.menu?.children.first is UIDeferredMenuElement)
      #expect(button.bounds.size == CGSize(width: 44, height: 44))
      let edge = button.convert(
        CGPoint(x: button.bounds.midX, y: button.bounds.maxY - 2), to: screen.window)
      #expect(screen.window.hitTest(edge, with: nil)?.isDescendant(of: button) == true)
      try await screen.activate("tab-new")
      await screen.settle(.milliseconds(300))
      #expect(screen.shows("Terminal (shell)"))
      #expect(screen.shows("tab-new-other-terminals"))
      button.contextMenuInteraction?.dismissMenu()
      let terminals = try #require(
        button.menuElements().compactMap { $0 as? UIMenu }.first {
          $0.accessibilityIdentifier == "tab-new-other-terminals"
        })
      let alternate = try #require(terminals.children.first as? UIAction)
      #expect(alternate.accessibilityIdentifier == "tab-new-terminal-alternate")
      button.sendAction(alternate)
      await screen.settle(.milliseconds(350))
      #expect(spy.calls == ["terminal alternate"])
      #expect(defaults.string(forKey: PreferredTerminal.key) == "alternate")
      #expect(button.menuElements().contains { $0.title == "Terminal (alternate)" })
    }

    @Test("The primary action shows the default and alternative browser profiles")
    func profiles() async throws {
      let spy = TabSpy()
      let screen = try InProcessWindow(
        view: controls(
          state: .init(remoteBrowserProfiles: ["personal", "default"]), actions: spy.newTabActions,
          spy: spy, defaults: TabFixture.scratchDefaults()), width: 930, height: 780,
        horizontalSizeClass: .regular)
      defer { screen.close() }
      screen.window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraLarge
      await screen.settle()
      let button = try #require(screen.views(MobileNewTabMenu.Button.self).first)
      button.performPrimaryAction()
      await screen.settle(.milliseconds(350))
      #expect(screen.shows("tab-new-remote-browser-profiles"))
      let entries = button.menuElements()
      let profiles = try #require(
        entries.compactMap { $0 as? UIMenu }.first {
          $0.accessibilityIdentifier == "tab-new-remote-browser-profiles"
        })
      let profile = try #require(profiles.children.first as? UIAction)
      #expect(profile.accessibilityIdentifier == "tab-new-remote-browser-personal")
      button.contextMenuInteraction?.dismissMenu()
      button.sendAction(profile)
      await screen.settle(.milliseconds(350))
      #expect(spy.calls == ["remote personal"])
      let primary = try #require(
        entries.compactMap { $0 as? UIAction }.first {
          $0.accessibilityIdentifier == "tab-new-remote-browser"
        })
      button.sendAction(primary)
      #expect(spy.calls == ["remote personal", "remote default"])
    }

    @Test("An unavailable browser stays disabled and no launchers opens the New Tab page")
    func availability() async throws {
      let spy = TabSpy()
      let defaults = try TabFixture.scratchDefaults()
      let screen = try InProcessWindow(
        view: controls(
          state: .init(remoteBrowserIssue: .serverDisabled), actions: .init(), spy: spy,
          defaults: defaults))
      defer { screen.close() }
      await screen.settle()
      let button = try #require(screen.views(MobileNewTabMenu.Button.self).first)
      let item = try #require(button.menuElements().first as? UIAction)
      #expect(item.attributes.contains(.disabled))
      #expect(item.accessibilityHint == RemoteBrowserLaunchIssue.serverDisabled.detail)
      let fallback = try InProcessWindow(
        view: controls(
          state: .init(), actions: .init(), spy: spy, defaults: defaults))
      defer { fallback.close() }
      await fallback.settle()
      #expect(fallback.views(MobileNewTabMenu.Button.self).isEmpty)
      try await fallback.activate("tab-new")
      #expect(spy.calls == ["new tab"])
    }
  }
#endif
