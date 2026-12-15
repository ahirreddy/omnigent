#if os(macOS)
  import AppKit
  import QuartzCore
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  extension OffscreenWindow {
    fileprivate func arrangementButton(_ id: String) -> NSButton? {
      drawnViews.compactMap { $0 as? NSButton }.first {
        $0.accessibilityIdentifier() == id && !$0.isHiddenOrHasHiddenAncestor
      }
    }
  }

  @Suite("Tabs: the strip's buttons", .serialized)
  @MainActor
  struct TabsStripTests {
    @Test(
      "The arranger swaps panes and closes a closable tab after dismissal",
      arguments: [false, true], [false, true])
    func arrangePanes(closable: Bool, split: Bool) async throws {
      var state = TabFixture.pair
      state.tabs[0].isClosable = closable
      state.paneLayout =
        split
        ? .split(axis: .columns, ratio: 0.5, first: .pane("one"), second: .pane("two"))
        : .pane("one")
      var actions = TabSpy().basicActions
      state.selectedID = "one"
      var applied: [String] = []
      var closed: String?
      actions.close = { closed = $0 }
      actions.arrangePanes = { layout, _ in applied = layout.keys }
      let screen = OffscreenWindow(
        TabStripControls(state: state, actions: actions).makeView(),
        width: 680, height: 520)
      defer { screen.close() }
      try screen.click(screen.tabButton("arrange-panes"))
      #expect(await screen.waitUntil { screen.window.attachedSheet != nil })
      let editor = try #require(screen.window.attachedSheet?.contentView)
      let text = try screen.shownText(under: editor)
      #expect(text.contains("Arrange Panes"))
      #expect((screen.arrangementButton("arrange-move")?.title == "Move or Swap…") == split)
      #expect((screen.arrangementButton("arrange-close-pane")?.title == "Close Tab") == closable)
      if split {
        try screen.click(try #require(screen.arrangementButton("arrange-move")))
        #expect(try screen.shows("Choose a destination pane"))
        let destination = try #require(
          screen.drawnViews.compactMap { $0 as? PanePreviewButton }.first { $0.key == "two" })
        try screen.click(destination)
        #expect(applied == ["two", "one"])
        #expect(screen.arrangementButton("arrange-move")?.title == "Move or Swap…")
      }
      if closable {
        try screen.click(try #require(screen.arrangementButton("arrange-close-pane")))
        #expect(await screen.waitUntil { closed == "one" && screen.window.attachedSheet == nil })
      }
    }

    private func strip(_ state: TabsState, _ actions: TabActions, width _: CGFloat = 700) -> NSView
    {
      TabStrip(state: state, actions: actions).makeView()
    }

    @Test("Clicking a tab selects it")
    func clickSelects() throws {
      let spy = TabSpy()
      let screen = OffscreenWindow(strip(TabFixture.pair, spy.actions), width: 700, height: 38)
      defer { screen.close() }
      try screen.click(screen.tabCenter(index: 1, width: 224))
      #expect(spy.calls == ["select two"])
    }

    @Test("A double click on the strip's empty space opens a tab")
    func doubleClickEmpty() throws {
      let spy = TabSpy()
      let screen = OffscreenWindow(strip(TabFixture.pair, spy.actions), width: 700, height: 38)
      defer { screen.close() }
      let empty = CGPoint(x: 560, y: 19)
      try screen.doubleClick(empty)
      #expect(spy.calls == ["new tab"])
    }

    @Test("New Tab opens a tab")
    func newTab() throws {
      let spy = TabSpy()
      let screen = OffscreenWindow(strip(TabFixture.pair, spy.actions), width: 700, height: 38)
      defer { screen.close() }
      // The selected tab's Close, New Tab, the overview menu.
      #expect(screen.tabControlFrames.count == 3)
      let newTab = try screen.tabButton("tab-new")
      let overview = try screen.tabButton("tab-overview")
      let addRect = newTab.alignmentRect(forFrame: newTab.frame)
      let menuRect = overview.alignmentRect(forFrame: overview.frame)
      #expect(addRect.size == CGSize(width: 28, height: 28))
      #expect(menuRect.size == addRect.size)
      #expect(menuRect.midY == addRect.midY)
      #expect(menuRect.minX - addRect.maxX == 4)
      try screen.clickTabControl(at: 1)
      #expect(spy.calls == ["new tab"])
    }

    @Test("The selected tab always has a Close button")
    func closeSelected() throws {
      let spy = TabSpy()
      let screen = OffscreenWindow(strip(TabFixture.pair, spy.actions), width: 700, height: 38)
      defer { screen.close() }
      try screen.clickTabControl(at: 0)
      #expect(spy.calls == ["close one"])
    }

    @Test("A tab that can't close has no Close button, selected or hovered")
    func notClosable() throws {
      let spy = TabSpy()
      let state = TabsState(
        tabs: [TabFixture.tab("one", isClosable: false), TabFixture.tab("two", isClosable: false)],
        selectedID: "one")
      let screen = OffscreenWindow(strip(state, spy.actions), width: 700, height: 38)
      defer { screen.close() }
      #expect(screen.tabControlFrames.count == 2)
      try screen.hoverTab("two")
      #expect(screen.tabControlFrames.count == 2)
    }

    @Test("A background tab shows Close only while hovered, and closes that tab")
    func hoverClose() throws {
      let spy = TabSpy()
      let screen = OffscreenWindow(strip(TabFixture.pair, spy.actions), width: 700, height: 38)
      defer { screen.close() }
      #expect(screen.tabControlFrames.count == 3)
      try screen.hoverTab("two")
      // Close on both tabs now, then New Tab and the menu.
      #expect(screen.tabControlFrames.count == 4)
      try screen.clickTabControl(at: 1)
      #expect(spy.calls == ["close two"])
    }

    @Test("Hovering a background tab swaps its status mark for Close")
    func hoverReplacesStatus() throws {
      let spy = TabSpy()
      var running = TabFixture.tab("two", status: .needsYou)
      running.isPlayingAudio = true
      let state = TabsState(tabs: [TabFixture.tab("one"), running], selectedID: "one")
      let screen = OffscreenWindow(strip(state, spy.actions), width: 700, height: 38)
      defer { screen.close() }
      #expect(screen.tabControlFrames.count == 3)
      try screen.hoverTab("two")
      #expect(screen.tabControlFrames.count == 4)
    }

    @Test("Each tab's title shows; an untitled tab shows its kind")
    func titles() throws {
      let untitled = TabItemState(id: "x", kind: .terminal, title: "")
      let state = TabsState(tabs: [TabFixture.tab("one"), untitled], selectedID: "one")
      let screen = OffscreenWindow(strip(state, TabSpy().actions), width: 700, height: 38)
      defer { screen.close() }
      #expect(try screen.shows("One"))
      #expect(try screen.shows("Terminal"))
    }

    @Test("A pinned tab shows no title and has no Close button")
    func pinned() throws {
      let state = TabsState(
        tabs: [TabFixture.tab("pinned", isPinned: true), TabFixture.tab("one")],
        selectedID: "pinned")
      let screen = OffscreenWindow(strip(state, TabSpy().actions), width: 700, height: 38)
      defer { screen.close() }
      #expect(try !screen.shows("Pinned"))
      #expect(try screen.shows("One"))
      // New Tab and the overview menu only: the selected tab is the pinned one.
      #expect(screen.tabControlFrames.count == 2)
    }

    @Test("A split strip lists each pane's tabs, and only the focused pane's has Close")
    func splitSections() throws {
      let split = TabSplitState(leadingID: "one", trailingID: "two", focused: .trailing)
      let state = TabsState(
        tabs: [TabFixture.tab("one", pane: .leading), TabFixture.tab("two", pane: .trailing)],
        selectedID: "two", split: split)
      let spy = TabSpy()
      let screen = OffscreenWindow(strip(state, spy.actions, width: 800), width: 800, height: 38)
      defer { screen.close() }
      #expect(try screen.shows("One"))
      #expect(try screen.shows("Two"))
      #expect(screen.tabControlFrames.count == 3)
      try screen.clickTabControl(at: 0)
      #expect(spy.calls == ["close two"])
    }

    @Test("Inside the titlebar the strip leaves its controls to the host")
    func withoutControls() throws {
      let view = TabStrip(
        state: TabFixture.pair, actions: TabSpy().actions, isInTitlebar: true,
        includesControls: false
      )
      .makeView()
      let screen = OffscreenWindow(view, width: 700, height: 30)
      defer { screen.close() }
      // Only the selected tab's Close.
      #expect(screen.tabControlFrames.count == 1)
    }

    @Test("Many tabs scroll: the far ones are not squeezed to nothing")
    func overflow() throws {
      let tabs = (0..<12).map { TabFixture.tab("tab\($0)") }
      let state = TabsState(tabs: tabs, selectedID: "tab11")
      let screen = OffscreenWindow(
        strip(state, TabSpy().actions, width: 500), width: 500, height: 38)
      defer { screen.close() }
      // The selected tab scrolled into view, and its Close sits inside the window.
      let close = try #require(screen.tabControlFrames.first)
      #expect(close.minX > 0)
      #expect(close.maxX < 500)
      #expect(try screen.shows("Tab11"))
    }

    @Test("Every status draws something different from a plain tab")
    func statuses() throws {
      func picture(_ status: TabStatus, audio: Bool = false, isSelected: Bool) throws -> Data {
        var tab = TabFixture.tab("two", status: status)
        tab.isPlayingAudio = audio
        let state = TabsState(
          tabs: [TabFixture.tab("one"), tab], selectedID: isSelected ? "two" : "one")
        return try RenderSupport.picture(
          TabStrip(state: state, actions: TabActions()).makeView(), width: 600, height: 38)
      }
      for isSelected in [true, false] {
        let plain = try picture(.none, isSelected: isSelected)
        for status in [
          TabStatus.needsYou, .failed, .running, .loading, .terminalActivity, .unread, .exited,
        ] {
          let marked = try picture(status, isSelected: isSelected)
          #expect(marked != plain, "\(status) selected \(isSelected)")
        }
        #expect(try picture(.none, audio: true, isSelected: isSelected) != plain)
      }
    }

    @Test("A pinned tab's dot follows its status, and a finished one has none")
    func pinnedDots() throws {
      func picture(_ status: TabStatus) throws -> Data {
        let state = TabsState(
          tabs: [TabFixture.tab("pinned", status: status, isPinned: true)], selectedID: nil)
        return try RenderSupport.picture(
          TabStrip(state: state, actions: TabActions()).makeView(), width: 400, height: 38)
      }
      let plain = try picture(.none)
      #expect(try picture(.exited) == plain)
      let dots: [TabStatus] = [.needsYou, .unread, .failed, .running, .loading, .terminalActivity]
      for status in dots {
        #expect(try picture(status) != plain, "\(status)")
      }
    }

    @Test("A tab's favicon and profile dot replace and mark its icon")
    func iconParts() throws {
      func picture(_ edit: (inout TabItemState) -> Void) throws -> Data {
        var tab = TabFixture.tab("one", .browser)
        edit(&tab)
        return try RenderSupport.picture(
          TabStrip(state: TabsState(tabs: [tab]), actions: TabActions()).makeView(), width: 400,
          height: 38)
      }
      let plain = try picture { _ in }
      let favicon = try #require(faviconData())
      #expect(try picture { $0.favicon = favicon } != plain)
      #expect(try picture { $0.favicon = Data("not an image".utf8) } == plain)
      #expect(try picture { $0.profileColor = .red } != plain)
    }

    private func faviconData() -> Data? {
      let image = NSImage(size: CGSize(width: 16, height: 16), flipped: false) { rect in
        NSColor.systemRed.setFill()
        rect.fill()
        return true
      }
      return image.tiffRepresentation
    }

  }

  extension TabsStripTests {
    @Test("The overflow fade only covers an end with tabs out of view")
    func overflowFade() throws {
      let spy = TabSpy()
      let state = TabsState(tabs: (0..<12).map { TabFixture.tab("tab\($0)") }, selectedID: "tab0")
      let screen = OffscreenWindow(strip(state, spy.actions), width: 500, height: 38)
      defer { screen.close() }
      let scroll = try #require(screen.drawnViews.compactMap { $0 as? NSScrollView }.first)
      let mask = try #require(scroll.layer?.mask as? CAGradientLayer)
      #expect((mask.colors as? [CGColor])?.first?.alpha == 1)
      #expect((mask.colors as? [CGColor])?.last?.alpha == 0)
      let document = try #require(scroll.documentView)
      document.scroll(NSPoint(x: document.bounds.width - scroll.bounds.width, y: 0))
      screen.settle()
      #expect((mask.colors as? [CGColor])?.first?.alpha == 0)
      #expect((mask.colors as? [CGColor])?.last?.alpha == 1)
    }

    @Test("The issue's warning shows beside the controls")
    func issue() throws {
      func picture(_ issue: String?) throws -> Data {
        try RenderSupport.picture(
          TabStripControls(state: TabsState(issue: issue), actions: TabActions()).makeView(),
          width: 200,
          height: 38)
      }
      #expect(try picture("Could not restore tabs") != picture(nil))
    }

    @Test("VoiceOver's press on a tab selects it")
    func accessibilityPress() throws {
      let spy = TabSpy()
      var state = TabFixture.pair
      state.tabs[1].paneNumber = 2
      let screen = OffscreenWindow(strip(state, spy.actions), width: 700, height: 38)
      defer { screen.close() }
      try screen.withAccessibilityTree {
        let tab = try screen.accessibilityElement("tab-chat-two")
        #expect(tab.value(forKey: "accessibilityLabel") as? String == "Pane 2, Two")
        let press = NSSelectorFromString("accessibilityPerformPress")
        try #require(tab.responds(to: press))
        _ = unsafe tab.perform(press)
      }
      screen.settle()
      #expect(spy.calls == ["select two"])
    }
  }
#endif
