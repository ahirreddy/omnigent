#if os(macOS)
  import AppKit
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @MainActor
  @Suite("Scrolling Mac tab strip")
  struct MacScrollingTabStripTests {
    @Test("Reused tab icons add their optional marks on demand and update their visibility")
    func iconMarks() {
      let icon = MacTabFaceIcon(frame: NSRect(x: 0, y: 0, width: 16, height: 16))
      var tab = TabFixture.tab("tools", .terminal, isPinned: true)
      let environment = NativeViewContext()
      icon.show(tab, selected: true, environment: environment)
      #expect(icon.subviews.count == 1)
      tab.status = .needsYou
      tab.agentControl = .active
      tab.profileColor = .purple
      icon.show(tab, selected: false, environment: environment)
      let marks = Array(icon.subviews.dropFirst())
      #expect(marks.count == 3 && marks.allSatisfy { !$0.isHidden })
      tab.status = .none
      tab.agentControl = nil
      tab.profileColor = nil
      icon.show(tab, selected: false, environment: environment)
      let allHidden = marks.allSatisfy { $0.isHidden }
      #expect(allHidden)
      tab.profileColor = .green
      icon.show(tab, selected: false, environment: environment)
      #expect(icon.subviews.count == 4 && marks.filter { !$0.isHidden }.count == 1)
    }

    @Test("The tab menu dispatches numbered pane commands and respects unavailable actions")
    func paneCommands() throws {
      var chat = TabFixture.tab("chat", isClosable: false)
      chat.viewMode = .chat
      var target = TabFixture.tab("target")
      target.paneNumber = 2
      let spy = TabSpy()
      var actions = spy.actions
      actions.showTabInPane = { spy.calls.append("show \($0) in \($1)") }
      let rail = MacTabStripGroupView(frame: .zero)
      rail.update(
        MacTabStripGroup(
          tabs: [target, chat], activeID: chat.id, isFocused: true, isSplit: true,
          isInTitlebar: false, numberedPanes: [target], actions: actions, drag: nil, origin: .zero,
          dragChanged: { _, _, _, _ in }, dragEnded: { _, _ in }, pinned: false),
        environment: NativeViewContext())
      let menu = try #require(rail.buttons.last?.currentMenu())
      menu.update()
      #expect(menu.item(withTitle: "Close Tab")?.isEnabled == false)
      #expect(menu.item(withTitle: "Close Tabs to the Right")?.isEnabled == false)
      let mode = try #require(menu.item(withTitle: "Show Terminal"))
      #expect(mode.accessibilityIdentifier() == "tab-menu-view-mode")
      #expect(mode.image != nil)
      let panes = try #require(menu.item(withTitle: "Show in Pane")?.submenu)
      #expect(panes.items.map(\.title) == ["Pane 2 · Target"])
      panes.performActionForItem(at: 0)
      menu.performActionForItem(at: menu.index(of: mode))
      #expect(spy.calls == ["show chat in target", "view chat terminal"])
    }

    @Test("Reveal moves only far enough to show the tab and clamps both ends")
    func revealTab() {
      func origin(_ current: CGFloat, _ start: CGFloat?, width: CGFloat = 140) -> CGFloat {
        MacTabScrollViewport.revealOrigin(
          current: current, viewport: 300, content: 900,
          button: start.map { NSRect(x: $0, y: 0, width: width, height: 30) })
      }
      #expect(origin(160, 201) == 160)
      #expect(origin(160, 20) == 20)
      #expect(origin(0, 200) == 40)
      #expect(origin(0, 760) == 600)
      #expect(origin(12, -10) == 0)
      #expect(origin(800, nil) == 600)
      #expect(origin(0, 100, width: 400) == 100)
    }

    @Test(
      "A status-only update leaves both tab viewports idle while drag still repositions the tab")
    func statusDoesNotReflow() throws {
      let section = MacTabStripSectionView(frame: NSRect(x: 0, y: 0, width: 480, height: 36))
      let pinned = TabFixture.tab("pinned", isPinned: true)
      var chat = TabFixture.tab("chat")
      func show(_ drag: TabDrag? = nil) {
        section.update(
          TabStripSection(
            tabs: [pinned, chat], numberedPanes: [], activeID: pinned.id, isFocused: true,
            isSplit: false, isInTitlebar: false, actions: TabActions(), drag: drag,
            dragChanged: { _, _, _, _ in }, dragEnded: { _, _ in },
            moveDroppedTab: { _, _ in false }),
          origin: .zero, environment: .init())
      }
      show()
      section.layoutSubtreeIfNeeded()
      let viewports = section.subviews.compactMap { $0 as? MacTabScrollViewport }
      let scroll = try #require(
        viewports.flatMap(\.subviews).compactMap { $0 as? NSScrollView }.first)
      let rail = try #require(scroll.documentView as? MacTabStripGroupView)
      let button = try #require(rail.buttons.first)
      let start = button.frame
      #expect(viewports.count == 2 && start.width > 0)
      chat.status = .needsYou
      show()
      #expect(button.accessibilityHelp()?.contains("Needs you") == true)
      #expect(!section.needsLayout)
      #expect(viewports.allSatisfy { !$0.needsLayout })
      #expect(!rail.needsLayout)
      button.layoutSubtreeIfNeeded()
      let face = try #require(button.subviews.compactMap { $0 as? MacTabFaceView }.first)
      let mark = try #require(face.subviews.compactMap { $0 as? NSImageView }.first)
      let attention = try #require(mark.image)
      let slot = mark.frame
      chat.status = .unread
      show()
      button.layoutSubtreeIfNeeded()
      #expect(!mark.isHidden && mark.image != nil && mark.image !== attention)
      #expect(mark.frame == slot && !slot.isEmpty)
      show(TabDrag(id: chat.id, offset: 14))
      section.layoutSubtreeIfNeeded()
      #expect(button.frame.minX == start.minX + 14)
      show()
      section.layoutSubtreeIfNeeded()
      #expect(button.frame == start)
    }

    @Test("Switching other tabs keeps a native face in place and its actions current")
    func unchangedButtons() throws {
      let rail = MacTabStripGroupView(frame: .zero)
      var other = TabFixture.tab("other")
      other.viewMode = .chat
      let tabs = [TabFixture.tab("one"), other, TabFixture.tab("two")]
      var environment = NativeViewContext()
      let previous = TabSpy()
      let current = TabSpy()
      func update(_ id: String, actions: TabActions) {
        rail.update(
          MacTabStripGroup(
            tabs: tabs, activeID: id, isFocused: true, isSplit: false, isInTitlebar: false,
            numberedPanes: [], actions: actions, drag: nil, origin: .zero,
            dragChanged: { _, _, _, _ in }, dragEnded: { _, _ in }, pinned: false),
          environment: environment)
      }
      update("one", actions: previous.actions)
      let retained = rail.buttons[1]
      let mode = try #require(retained.subviews.compactMap { $0 as? MacTabModeButtons }.first)
      let terminal = try #require(
        mode.subviews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityIdentifier() == TabViewModeSwitch.identifier(.terminal)
        })
      // AppKit may re-layout every child when the strip changes width.
      // A native label override lets this test detect a reconfigured button directly.
      retained.setAccessibilityLabel("Retained label")
      update("two", actions: current.actions)
      #expect(retained.accessibilityLabel() == "Retained label")
      terminal.performClick(nil)
      #expect(current.calls == ["view other terminal"])
      #expect(previous.calls.isEmpty)
      environment.colorScheme = environment.colorScheme == .dark ? .light : .dark
      update("two", actions: current.actions)
      #expect(retained.accessibilityLabel() == "Other")
      var withoutMode = current.actions
      withoutMode.setViewMode = nil
      update("two", actions: withoutMode)
      #expect(!retained.subviews.contains(mode))
    }

    @Test(
      "Selecting a distant tab reveals its retained button and status changes preserve a manual scroll"
    )
    func retainsAndReveals() throws {
      var tabs = (0..<10).map { TabFixture.tab("tab\($0)") }
      let viewport = MacTabScrollViewport(pinned: false)
      viewport.frame = NSRect(x: 0, y: 0, width: 420, height: 30)
      func update(_ id: String) {
        let strip = MacTabStripGroup(
          tabs: tabs, activeID: id, isFocused: true, isSplit: false, isInTitlebar: false,
          numberedPanes: [], actions: TabActions(), drag: nil, origin: .zero,
          dragChanged: { _, _, _, _ in }, dragEnded: { _, _ in }, pinned: false)
        viewport.update(strip, environment: NativeViewContext())
        viewport.layoutSubtreeIfNeeded()
      }
      update("tab0")
      let scroll = try #require(viewport.subviews.compactMap { $0 as? NSScrollView }.first)
      let document = try #require(scroll.documentView as? MacTabStripGroupView)
      let last = try #require(document.buttons.last)
      update("tab9")
      #expect(document.buttons.last === last)
      #expect(scroll.contentView.bounds.contains(last.frame))
      scroll.contentView.scroll(to: .zero)
      tabs[9].status = .needsYou
      update("tab9")
      #expect(scroll.contentView.bounds.minX == 0)
      #expect(last.accessibilityHelp()?.contains("Needs you") == true)
    }
  }
#endif
