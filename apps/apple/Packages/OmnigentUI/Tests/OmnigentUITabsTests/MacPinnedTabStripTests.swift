#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @MainActor
  @Suite("Pinned tab strip")
  struct MacPinnedTabStripTests {
    @Test("The rail keeps fixed slots, mirrors visual order, and lifts only a torn tab")
    func slots() {
      let width = TabMetrics.pinnedGroupWidth(count: 3)
      let size = CGSize(width: width, height: TabMetrics.height + 4)
      let step = TabMetrics.pinnedWidth + TabMetrics.spacing
      #expect(TabMetrics.pinnedGroupWidth(count: 0) == 0)
      #expect(width == step * 2 + TabMetrics.pinnedWidth)
      let first = MacTabStripGroup.frame(
        leading: 0, width: TabMetrics.pinnedWidth, size: size, rtl: false, drag: nil)
      #expect(first.origin == CGPoint(x: 0, y: 2))
      #expect(
        MacTabStripGroup.frame(
          leading: 0, width: TabMetrics.pinnedWidth, size: size, rtl: true, drag: nil
        ).maxX == width)
      var drag = TabDrag(id: "second", offset: 9, lift: 60)
      let moved = MacTabStripGroup.frame(
        leading: step, width: TabMetrics.pinnedWidth, size: size, rtl: true, drag: drag)
      #expect(moved.origin == CGPoint(x: step - 9, y: 2))
      drag.isTearing = true
      #expect(
        MacTabStripGroup.frame(
          leading: step, width: TabMetrics.pinnedWidth, size: size, rtl: false, drag: drag
        ).origin
          == CGPoint(x: step + 9, y: 62))
    }

    @Test("Pinned tabs and a one-pixel divider mirror without reducing the available space")
    func railFrames() {
      let rect = CGRect(x: 6, y: 3, width: 360, height: 38)
      func frames(_ count: Int, rtl: Bool = false) -> TabStripSectionLayout.Frames {
        TabStripSectionLayout(
          pinnedCount: count, rightToLeft: rtl, dividerWidth: 0.5
        ).frames(in: rect)
      }
      let normal = frames(2)
      let mirrored = frames(2, rtl: true)
      #expect(normal.pinned.minX == rect.minX && mirrored.pinned.maxX == rect.maxX)
      #expect(normal.divider.width == 0.5 && normal.divider.minX > normal.pinned.maxX)
      #expect(mirrored.divider.maxX < mirrored.pinned.minX)
      #expect(mirrored.scrolling.width == normal.scrolling.width)
      #expect(frames(0).scrolling.minX == rect.minX)
      #expect(frames(16).scrolling.width == 0)
    }

    @Test("The window strip selects a pinned tab by clicking its native button")
    func selectPinnedTab() throws {
      let state = TabsState(
        tabs: [TabFixture.tab("pinned", isPinned: true), TabFixture.tab("ordinary")],
        selectedID: "ordinary")
      let spy = TabSpy()
      let strip = TabStrip(state: state, actions: spy.actions).makeView()
      let screen = OffscreenWindow(strip, width: 700, height: 38)
      defer { screen.close() }
      let button = try #require(screen.allViews.compactMap { $0 as? MacTabStripButton }.first)
      #expect(button.accessibilityLabel() == "Pinned")
      try screen.click(CGPoint(x: Theme.Spacing.small + TabMetrics.pinnedWidth / 2, y: 19))
      #expect(spy.calls == ["select pinned"])
    }

    @Test("Pinning and unpinning a tab keeps the scrolling section and its drag coordinates")
    func pinnedSectionChanges() throws {
      let view = MacTabStripSectionView(frame: NSRect(x: 0, y: 0, width: 360, height: 38))
      let tab = TabFixture.tab("main")
      var other = TabFixture.tab("notes")
      var values = NativeViewContext()
      let origin = CGPoint(x: 80, y: 12)
      func update() {
        view.update(
          TabStripSection(
            tabs: [tab, other], numberedPanes: [], activeID: tab.id, isFocused: true,
            isSplit: false, isInTitlebar: false, actions: TabActions(), drag: nil,
            dragChanged: { _, _, _, _ in }, dragEnded: { _, _ in },
            moveDroppedTab: { _, _ in false }), origin: origin, environment: values)
        view.layoutSubtreeIfNeeded()
      }
      update()
      let scrolling = try #require(view.subviews.compactMap { $0 as? MacTabScrollViewport }.first)
      let width = scrolling.frame.width
      other.isPinned = true
      update()
      let pinned = try #require(
        view.subviews.compactMap { $0 as? MacTabScrollViewport }.first { $0 !== scrolling })
      #expect(pinned.frame.width == TabMetrics.pinnedWidth)
      #expect(pinned.frame.maxX < scrolling.frame.minX)
      #expect(scrolling.frame.width < width)

      let screen = OffscreenWindow(NSView(), width: 500, height: 100)
      defer { screen.close() }
      view.frame.origin = CGPoint(x: 17, y: 9)
      screen.host.addSubview(view)
      let scroll = try #require(scrolling.subviews.compactMap { $0 as? NSScrollView }.first)
      let rail = try #require(scroll.documentView as? MacTabStripGroupView)
      let local = CGPoint(x: scrolling.frame.midX, y: scrolling.frame.midY)
      let event = try #require(
        NSEvent.mouseEvent(
          with: .leftMouseDragged, location: view.convert(local, to: nil), modifierFlags: [],
          timestamp: 0, windowNumber: screen.window.windowNumber, context: nil, eventNumber: 0,
          clickCount: 1, pressure: 1))
      #expect(rail.globalLocation(event) == CGPoint(x: origin.x + local.x, y: origin.y + local.y))

      values.layoutDirection = .rightToLeft
      update()
      #expect(scrolling.frame.maxX < pinned.frame.minX)
      other.isPinned = false
      update()
      #expect(!view.subviews.contains(pinned))
      #expect(view.subviews.contains(scrolling) && scrolling.frame.width == width)
    }

    @Test("Reordered buttons keep their identity and use the latest pane, labels and actions")
    func updateButtons() throws {
      var first = TabFixture.tab("a", isPinned: true)
      let second = TabFixture.tab("b", .terminal, isPinned: true)
      let rail = MacTabStripGroupView(frame: .zero)
      let old = TabSpy()
      let new = TabSpy()
      func update(_ tabs: [TabItemState], focused: String, spy: TabSpy) {
        rail.update(
          MacTabStripGroup(
            tabs: tabs, activeID: focused, isFocused: true, isSplit: true, isInTitlebar: false,
            numberedPanes: [], actions: spy.actions, drag: nil, origin: .zero,
            dragChanged: { _, _, _, _ in },
            dragEnded: { _, _ in }), environment: NativeViewContext())
      }
      update([first, second], focused: "b", spy: old)
      let original = try #require(rail.buttons.first)
      #expect(original.subviews.compactMap { $0 as? NSTextField }.isEmpty)
      first.paneNumber = 2
      first.title = "Build"
      first.status = .failed
      update([second, first], focused: "a", spy: new)
      let button = try #require(rail.buttons.last)
      #expect(button === original)
      let badge = try #require(button.subviews.compactMap { $0 as? NSTextField }.first)
      #expect(!badge.isHidden && badge.stringValue == "2")
      #expect(button.isAccessibilitySelected())
      #expect(button.accessibilityLabel() == "Pane 2, Build")
      #expect((button.accessibilityValue() as? String)?.contains("Failed") == true)
      #expect(button.accessibilityPerformPress())
      #expect(new.calls == ["select a"])
      #expect(old.calls.isEmpty)
      first.paneNumber = nil
      update([first, second], focused: "b", spy: new)
      #expect(badge.isHidden)
      update([second], focused: "b", spy: new)
      #expect(rail.buttons.map(\.tabID) == ["b"])
      #expect(!rail.subviews.contains(button))
    }
  }
#endif
