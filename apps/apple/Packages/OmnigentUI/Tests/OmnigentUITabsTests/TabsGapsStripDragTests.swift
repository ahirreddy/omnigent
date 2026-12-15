#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  /// Dragging a tab with the mouse: the strip's gesture, its reorder calls and where a release lands.
  /// Mouse events go to the offscreen window without starting a system drag.
  @Suite("Tabs: dragging on the strip", .serialized)
  @MainActor
  struct TabsGapsStripDragTests {
    private static let width: CGFloat = 900
    private static let height: CGFloat = 300

    /// A strip above a content area, as the shell lays them out, sharing the tracker.
    private func screen(
      _ state: TabsState, _ actions: TabActions, tracker: TabDragTracker? = nil
    ) -> OffscreenWindow<NSView> {
      let tracker = tracker ?? TabDragTracker()
      var context = NativeViewContext()
      context.tabDragTracker = tracker
      let view = NativeStack(.vertical)
      view.append(TabStrip(state: state, actions: actions).makeView(in: context))
      let workspace = TabSplitView(split: state.split, actions: actions) { _, _ in NSView() }
      view.append(workspace.makeView(in: context), share: 1)
      return OffscreenWindow(view, width: Self.width, height: Self.height)
    }

    private static let stripY: CGFloat = 19

    private func tab(_ index: Int) -> CGPoint {
      CGPoint(x: 4 + 224 * (CGFloat(index) + 0.5), y: Self.stripY)
    }

    private var three: TabsState {
      TabsState(
        tabs: [TabFixture.tab("one"), TabFixture.tab("two"), TabFixture.tab("three")],
        selectedID: "one")
    }

    @Test("Dragging a tab past its neighbour moves it there, and the release keeps it")
    func reorders() throws {
      let spy = TabSpy()
      let screen = screen(three, spy.actions)
      defer { screen.close() }
      let start = tab(0)
      try screen.dragGesture(
        from: start,
        through: [
          CGPoint(x: start.x + 10, y: start.y), CGPoint(x: start.x + 240, y: start.y),
        ])
      #expect(spy.calls.contains("move one 1"))
      #expect(!spy.calls.contains { $0.hasPrefix("new window") || $0.hasPrefix("show") })
    }

    @Test("Released well below the strip in the content's middle, the tab moves to a new window")
    func tearsOff() throws {
      let spy = TabSpy()
      let screen = screen(three, spy.actions)
      defer { screen.close() }
      let start = tab(1)
      try screen.dragGesture(
        from: start,
        through: [
          CGPoint(x: start.x, y: start.y + 10), CGPoint(x: 450, y: start.y + 150),
        ])
      #expect(spy.calls == ["new window two"])
    }

    @Test("A tab only its own window can show stays in the strip when released below it")
    func boundTabStays() throws {
      var bound = TabFixture.tab("two")
      bound.canMoveToNewWindow = false
      let spy = TabSpy()
      let tabs = TabsState(
        tabs: [TabFixture.tab("one"), bound, TabFixture.tab("three")], selectedID: "one")
      let screen = screen(tabs, spy.actions)
      defer { screen.close() }
      let start = tab(1)
      try screen.dragGesture(
        from: start,
        through: [
          CGPoint(x: start.x, y: start.y + 10), CGPoint(x: 450, y: start.y + 150),
        ])
      #expect(spy.calls.isEmpty)
    }

    @Test("A release on a content edge shows the tab in that pane; the tracker ends")
    func dropsOnEdge() throws {
      let spy = TabSpy()
      let tracker = TabDragTracker()
      let screen = screen(three, spy.actions, tracker: tracker)
      defer { screen.close() }
      let start = tab(1)
      try screen.dragGesture(
        from: start,
        through: [CGPoint(x: start.x, y: start.y + 10), CGPoint(x: 850, y: start.y + 150)],
        releases: false)
      #expect(tracker.draggedID == "two")
      #expect(tracker.target == .trailing)
      try screen.sendMouse(.leftMouseUp, CGPoint(x: 850, y: start.y + 150))
      #expect(spy.calls == ["show two trailing"])
      #expect(tracker.draggedID == nil)
    }

    @Test("Without a pane or a new window to go to, a release leaves the tab")
    func staysWithoutDrops() throws {
      let spy = TabSpy()
      let screen = screen(three, spy.basicActions)
      defer { screen.close() }
      let start = tab(1)
      try screen.dragGesture(
        from: start,
        through: [CGPoint(x: start.x, y: start.y + 10), CGPoint(x: 850, y: start.y + 150)])
      #expect(spy.calls.isEmpty)
    }

    /// "one" shown on the left with focus, "two" on the right.
    private var sideBySide: TabsState {
      TabsState(
        tabs: [
          TabFixture.tab("one", pane: .leading), TabFixture.tab("two", pane: .trailing),
        ],
        selectedID: "one",
        split: TabSplitState(leadingID: "one", trailingID: "two", focused: .leading))
    }

    /// What the app's windows offer: panes to show a tab in, no new window for it.
    private func paneActions(_ spy: TabSpy) -> TabActions {
      var actions = spy.actions
      actions.moveToNewWindow = nil
      return actions
    }

    @Test(
      "Releasing a pinned or unpinned tab on the other section moves it there",
      arguments: [false, true])
    func movesToOtherSection(pinned: Bool) throws {
      let spy = TabSpy()
      let tracker = TabDragTracker()
      var state = sideBySide
      state.tabs[0].isPinned = pinned
      let screen = screen(state, spy.actions, tracker: tracker)
      defer { screen.close() }
      let start = CGPoint(
        x: pinned ? Theme.Spacing.small + TabMetrics.pinnedWidth / 2 : 60, y: Self.stripY)
      try screen.dragGesture(
        from: start,
        through: [CGPoint(x: start.x + 10, y: Self.stripY), CGPoint(x: 600, y: Self.stripY)],
        releases: false)
      #expect(tracker.target == .trailing, "the right pane previews the drop")
      try screen.sendMouse(.leftMouseUp, CGPoint(x: 600, y: Self.stripY))
      #expect(spy.calls == ["show one trailing"])
      #expect(tracker.target == nil)
    }

    @Test("Without a tracker, a release on the other pane's section still moves the tab")
    func movesToOtherSectionAlone() throws {
      let spy = TabSpy()
      let strip = TabStrip(state: sideBySide, actions: spy.actions)
        .makeView()
      let screen = OffscreenWindow(strip, width: Self.width, height: 38)
      defer { screen.close() }
      try screen.dragGesture(
        from: CGPoint(x: 60, y: Self.stripY),
        through: [CGPoint(x: 70, y: Self.stripY), CGPoint(x: 600, y: Self.stripY)])
      #expect(spy.calls == ["show one trailing"])
    }

    @Test("In a split window, a tab dropped anywhere on the other pane moves there")
    func dropsOnOtherPane() throws {
      // Just right of the divider, and the right pane's tab just left of it: neither is an edge.
      for (start, drop, call) in [
        (CGPoint(x: 60, y: Self.stripY), CGPoint(x: 480, y: 200), "show one trailing"),
        (CGPoint(x: 520, y: Self.stripY), CGPoint(x: 420, y: 200), "show two leading"),
      ] {
        let spy = TabSpy()
        let tracker = TabDragTracker()
        let screen = screen(sideBySide, paneActions(spy), tracker: tracker)
        defer { screen.close() }
        try screen.dragGesture(
          from: start, through: [CGPoint(x: start.x, y: start.y + 10), drop], releases: false)
        #expect(tracker.target != nil, "\(call)")
        try screen.sendMouse(.leftMouseUp, drop)
        #expect(spy.calls == [call])
      }
    }

    @Test("In a split window, a tab dropped on its own pane stays")
    func dropsOnOwnPane() throws {
      let spy = TabSpy()
      let screen = screen(sideBySide, paneActions(spy))
      defer { screen.close() }
      let start = CGPoint(x: 60, y: Self.stripY)
      try screen.dragGesture(
        from: start, through: [CGPoint(x: start.x, y: start.y + 10), CGPoint(x: 300, y: 200)])
      #expect(spy.calls.isEmpty)
    }

    @Test("In a split window a tab swaps only with the tabs of its own pane")
    func swapsInsideItsPane() throws {
      let spy = TabSpy()
      let state = TabsState(
        tabs: [
          TabFixture.tab("one", pane: .leading), TabFixture.tab("two", pane: .leading),
          TabFixture.tab("three", pane: .trailing),
        ],
        selectedID: "one",
        split: TabSplitState(leadingID: "one", trailingID: "three", focused: .leading))
      let screen = screen(state, spy.actions)
      defer { screen.close() }
      try screen.dragGesture(
        from: CGPoint(x: 60, y: 19), through: [CGPoint(x: 70, y: 19), CGPoint(x: 300, y: 19)])
      #expect(spy.calls.contains("move one 1"))
    }
  }

  @Suite("Tabs: the strip in the titlebar", .serialized)
  @MainActor
  struct TabsGapsTitlebarTests {
    @Test("A double-click on the titlebar's empty space follows the system setting, not New Tab")
    func doubleClickFollowsTheSetting() throws {
      // "None" keeps the offscreen window where it is; TabsEdgeTests checks each setting's effect.
      let defaults = UserDefaults.standard
      defaults.set("None", forKey: "AppleActionOnDoubleClick")
      defer { defaults.removeObject(forKey: "AppleActionOnDoubleClick") }
      let spy = TabSpy()
      let strip = TabStrip(state: TabFixture.pair, actions: spy.actions, isInTitlebar: true)
        .makeView()
      let screen = OffscreenWindow(strip, width: 700, height: 38)
      defer { screen.close() }
      let frame = screen.window.frame
      let empty = CGPoint(x: 560, y: 19)
      try screen.click(empty, clickCount: 1)
      try screen.click(empty, clickCount: 2)
      #expect(spy.calls.isEmpty)
      #expect(screen.window.frame == frame)
    }
  }
#endif
