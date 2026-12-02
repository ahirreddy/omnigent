#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import SwiftUI
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  /// The Chat / Terminal switch a session's chat tab carries in the strip.
  @Suite("Tabs: the chat tab's Chat / Terminal switch", .serialized)
  @MainActor
  struct TabViewModeSwitchTests {
    /// A session's chat tab, which cannot close, showing `mode`.
    private func chat(_ mode: SessionViewMode?, isPinned: Bool = false) -> TabItemState {
      var tab = TabFixture.tab("chat", isPinned: isPinned, isClosable: false)
      tab.viewMode = mode
      return tab
    }

    private func strip(_ state: TabsState, _ actions: TabActions) -> OffscreenWindow<some View> {
      OffscreenWindow(
        TabStrip(state: state, actions: actions).frame(width: 700, height: 38), width: 700,
        height: 38)
    }

    @Test("Each side shows that view of the chat, and the click neither selects nor closes a tab")
    func sidesChoose() throws {
      let spy = TabSpy()
      let state = TabsState(tabs: [chat(.chat), TabFixture.tab("two")], selectedID: "two")
      let screen = strip(state, spy.actions)
      defer { screen.close() }
      // The switch's two sides lead the chat's tab; then Close on the selected tab, New Tab
      // and the overview menu.
      let controls = screen.tabControlFrames
      try #require(controls.count == 5, "\(controls)")
      #expect(controls[0].maxX <= controls[1].minX, "the two hit targets are distinct")
      #expect(controls[1].minX - controls[0].maxX < 4, "the two sides sit together")
      #expect(controls[1].maxX < 80, "at the tab's leading end, in place of its icon")

      try screen.clickTabControl(at: 1)
      #expect(spy.calls == ["view chat terminal"])
      try screen.clickTabControl(at: 0)
      #expect(spy.calls == ["view chat terminal", "view chat chat"], "the shown side answers too")

      // The rest of the tab is still the tab: a click on its title selects it.
      try screen.click(CGPoint(x: controls[1].maxX + 60, y: 19))
      #expect(spy.calls.last == "select chat")
    }

    @Test("The native switch preserves both hit targets and mirrors them for right-to-left text")
    func segmentFrames() {
      let bounds = CGRect(x: 4, y: 6, width: 46, height: 22)
      let left = CGRect(x: 5, y: 7, width: 22, height: 20)
      let right = left.offsetBy(dx: 22, dy: 0)
      #expect(MacTabModeButtons.frame(for: .chat, in: bounds, rightToLeft: false) == left)
      #expect(MacTabModeButtons.frame(for: .terminal, in: bounds, rightToLeft: false) == right)
      #expect(MacTabModeButtons.frame(for: .chat, in: bounds, rightToLeft: true) == right)
      #expect(MacTabModeButtons.frame(for: .terminal, in: bounds, rightToLeft: true) == left)
    }

    @Test("State changes retain native actions and dispatch through the latest tab and handlers")
    func retainsActions() throws {
      var tab = TabFixture.tab("one")
      tab.viewMode = .chat
      let first = TabSpy()
      let second = TabSpy()
      let owner = NSView()
      let rail = MacTabStripGroupView(frame: .zero)
      let controls = MacTabInlineControls(strip: rail)
      func show(_ actions: TabActions) {
        let strip = MacTabStripGroup(
          tabs: [], activeID: nil, isFocused: true, isSplit: false, isInTitlebar: false,
          numberedPanes: [], actions: actions, drag: nil, origin: .zero,
          dragChanged: { _, _, _, _ in }, dragEnded: { _, _ in })
        rail.update(strip, environment: EnvironmentValues())
        controls.update(tab: tab, environment: EnvironmentValues(), in: owner)
      }
      show(first.actions)
      controls.showClose(true, in: owner)
      let close = try #require(controls.close)
      let group = try #require(controls.mode)
      let buttons = try #require(group.accessibilityChildren() as? [NSButton])
      try #require(buttons.count == 2)
      #expect(buttons[0].accessibilityValue() as? String == "Shown")
      #expect(buttons[1].accessibilityLabel() == "Terminal")
      tab = TabFixture.tab("two")
      tab.viewMode = .terminal
      show(second.actions)
      #expect(controls.mode === group)
      #expect(controls.close === close)
      #expect(close.accessibilityLabel() == "Close Two")
      #expect(close.accessibilityIdentifier() == "tab-close-two")
      #expect((buttons[0].accessibilityValue() as? String)?.isEmpty == true)
      #expect(buttons[1].accessibilityValue() as? String == "Shown")
      close.frame = CGRect(x: 37, y: 6, width: TabMetrics.closeSize, height: TabMetrics.closeSize)
      #expect(close.hitTest(CGPoint(x: close.frame.midX, y: close.frame.midY)) === close)
      #expect(close.hitTest(CGPoint(x: close.frame.minX + 1, y: close.frame.minY + 1)) == nil)
      buttons[0].performClick(nil)
      buttons[1].performClick(nil)
      close.performClick(nil)
      #expect(first.calls.isEmpty)
      #expect(second.calls == ["view two chat", "view two terminal", "close two"])
      controls.showClose(false, in: owner)
      #expect(!owner.subviews.contains(close))
      controls.showClose(true, in: owner)
      #expect(controls.close === close)
      tab.isPinned = true
      show(second.actions)
      #expect(controls.mode == nil)
    }

    @Test("The shown view's side is the lit one")
    func shownSideIsLit() throws {
      func picture(_ mode: SessionViewMode) throws -> Data {
        let state = TabsState(tabs: [self.chat(mode)], selectedID: "chat")
        return try RenderSupport.picture(
          TabStrip(state: state, actions: TabSpy().actions), width: 320, height: 38)
      }
      let chat = try picture(.chat)
      #expect(chat != (try picture(.terminal)))
      #expect(chat == (try picture(.chat)), "the same view draws the same")
    }

    @Test(
      "A tab with no terminal view, a pinned chat tab and a window without the action keep the icon"
    )
    func noSwitch() throws {
      let spy = TabSpy()
      let plain = strip(TabsState(tabs: [chat(nil)], selectedID: "chat"), spy.actions)
      defer { plain.close() }
      #expect(plain.tabControlFrames.count == 2, "New Tab and the overview menu")

      let pinned = strip(
        TabsState(tabs: [chat(.chat, isPinned: true)], selectedID: "chat"), spy.actions)
      defer { pinned.close() }
      #expect(pinned.tabControlFrames.count == 2)

      let noAction = strip(TabsState(tabs: [chat(.chat)], selectedID: "chat"), spy.basicActions)
      defer { noAction.close() }
      #expect(noAction.tabControlFrames.count == 2)
    }

    @Test("The tab's menu shows the other view, pinned or not")
    func menuItem() throws {
      for (mode, title, call) in [
        (SessionViewMode.chat, "Show Terminal", "view chat terminal"),
        (.terminal, "Show Chat", "view chat chat"),
      ] {
        let spy = TabSpy()
        let view = TabItemView(
          tab: chat(mode, isPinned: mode == .terminal), isSelected: true, width: 224,
          actions: spy.actions, canCloseToRight: false
        )
        .frame(width: 300, height: 40)
        let screen = OffscreenWindow(AnyView(view), width: 300, height: 40)
        defer { screen.close() }
        let menu = try #require(try screen.contextMenu(at: CGPoint(x: 150, y: 20)))
        try screen.choose(title, in: menu)
        #expect(spy.calls == [call], "\(title)")
      }
      let spy = TabSpy()
      let view = TabItemView(
        tab: chat(nil), isSelected: true, width: 224, actions: spy.actions, canCloseToRight: false
      )
      .frame(width: 300, height: 40)
      let screen = OffscreenWindow(AnyView(view), width: 300, height: 40)
      defer { screen.close() }
      let menu = try #require(try screen.contextMenu(at: CGPoint(x: 150, y: 20)))
      #expect(menu.item(named: "Show Terminal") == nil && menu.item(named: "Show Chat") == nil)
    }
  }
#endif
