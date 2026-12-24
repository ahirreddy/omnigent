import CoreGraphics
import Foundation
import OmnigentPlatform
import Testing

@testable import OmnigentUIComponents
@testable import OmnigentUITestSupport

#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
#endif

@Suite("Tabs: dragging a tab")
struct TabsReorderTests {
  private let width: CGFloat = 100
  private var step: CGFloat { width + TabMetrics.spacing }
  private var group: [TabItemState] {
    [TabFixture.tab("a"), TabFixture.tab("b"), TabFixture.tab("c")]
  }

  private func follow(
    _ drag: inout TabDrag, across: CGFloat, down: CGFloat = 0, tab: String,
    in tabs: [TabItemState] = [], tracker: TabDragTracker? = nil, canShowInPane: Bool = true,
    canTear: Bool = true, closable: Bool = true
  ) -> String? {
    let shown = tabs.isEmpty ? group : tabs
    var dragged = shown.first { $0.id == tab } ?? TabFixture.tab(tab)
    dragged.isClosable = closable
    return drag.follow(
      TabDrag.Pointer(
        translation: CGSize(width: across, height: down),
        location: CGPoint(x: 500 + across, y: 100 + down)),
      tab: dragged, group: shown,
      widthOf: { _ in width },
      drops: TabDrag.Drops(tracker: tracker, canShowInPane: canShowInPane, canTear: canTear))
  }

  @Test("Past half a neighbour's width swaps forward or backward; exact half and ends do not")
  func swaps() {
    var forward = TabDrag(id: "b")
    #expect(follow(&forward, across: step / 2, tab: "b") == nil)
    #expect(follow(&forward, across: step / 2 + 1, tab: "b") == "c")
    #expect(forward.shift == step)

    var backward = TabDrag(id: "b")
    #expect(follow(&backward, across: -(step / 2 + 1), tab: "b") == "a")
    #expect(backward.shift == -step)

    var first = TabDrag(id: "a")
    #expect(follow(&first, across: -500, tab: "a") == nil)
    var last = TabDrag(id: "c")
    #expect(follow(&last, across: 500, tab: "c") == nil)
  }

  @Test("A session's tab stops at the chat that leads the group")
  func stopsAtLeader() {
    var leader = TabFixture.tab("lead")
    leader.groupID = "s"
    leader.leadsGroup = true
    var member = TabFixture.tab("member")
    member.groupID = "s"
    var drag = TabDrag(id: "member")
    #expect(follow(&drag, across: -500, tab: "member", in: [leader, member]) == nil)
  }

  @Test("Far below the strip it tears off when closable and movable; bound tabs stay")
  func tearing() {
    var drag = TabDrag(id: "b")
    #expect(follow(&drag, across: 0, down: TabDrag.tearDistance, tab: "b") == nil)
    #expect(!drag.isTearing)
    #expect(follow(&drag, across: 500, down: TabDrag.tearDistance + 1, tab: "b") == nil)
    #expect(drag.isTearing)

    var fixed = TabDrag(id: "b")
    _ = follow(&fixed, across: 0, down: 200, tab: "b", closable: false)
    #expect(!fixed.isTearing)
    var bound = TabFixture.tab("b")
    bound.canMoveToNewWindow = false
    var staying = TabDrag(id: "b")
    _ = follow(&staying, across: 0, down: 200, tab: "b", in: [bound])
    #expect(!staying.isTearing)
  }

  @Test("Over a content edge the tab previews a pane instead of tearing")
  func previewsPane() {
    let tracker = TabDragTracker()
    tracker.contentFrame = CGRect(x: 0, y: 200, width: 1_000, height: 500)
    var drag = TabDrag(id: "b")
    _ = follow(&drag, across: 300, down: 200, tab: "b", tracker: tracker)
    #expect(tracker.target == .trailing)
    #expect(tracker.draggedID == "b")
    #expect(!drag.isTearing)
    _ = follow(&drag, across: 0, down: 200, tab: "b", tracker: tracker)
    #expect(tracker.target == nil)
    #expect(drag.isTearing)
    _ = follow(&drag, across: 300, down: 200, tab: "b", tracker: tracker, canShowInPane: false)
    #expect(drag.isTearing)
    tracker.end()
    #expect(tracker.draggedID == nil)
  }

  fileprivate struct Release: Sendable {
    var target: TabPane?
    var isTearing = false
    var canShow = true
    var isSplit = true
    var pane: TabPane?
    var overOther = false
    var expected: TabDragRelease
  }

  @Test(
    "A release does what its place says",
    arguments: [
      Release(
        target: .leading, isTearing: true, pane: .trailing, overOther: true,
        expected: .show(.leading)),
      Release(isTearing: true, pane: .trailing, overOther: true, expected: .show(.leading)),
      Release(pane: .leading, expected: .stay),
      Release(isTearing: true, pane: .leading, expected: .newWindow),
      Release(
        target: .leading, isTearing: true, canShow: false, isSplit: false, overOther: true,
        expected: .newWindow),
      Release(target: .leading, canShow: false, isSplit: false, overOther: true, expected: .stay),
    ])
  fileprivate func release(_ release: Release) {
    let outcome = TabDragRelease(
      target: release.target, isTearing: release.isTearing, canShowInPane: release.canShow,
      isSplit: release.isSplit, pane: release.pane, isOverOtherSection: release.overOther)
    #expect(outcome == release.expected)
  }
}

@Suite("Tabs: reordering in the overview")
struct TabsOverviewMoveTests {
  private let tabs = ["a", "b", "c", "d"].map { TabFixture.tab($0) }

  private func move(_ source: Int, to destination: Int, visible: [String]) -> String? {
    let shown = tabs.filter { visible.contains($0.id) }
    let result = TabOverviewSheet.move(
      from: IndexSet(integer: source), to: destination, visible: shown, in: tabs)
    return result.map { "\($0.id) \($0.index)" }
  }

  @Test("Dragging down, up and in filtered lists resolves to the full strip index")
  func reordering() {
    #expect(move(0, to: 2, visible: ["a", "b", "c", "d"]) == "a 1")
    #expect(move(0, to: 4, visible: ["a", "b", "c", "d"]) == "a 3")
    #expect(move(3, to: 0, visible: ["a", "b", "c", "d"]) == "d 0")
    #expect(move(1, to: 0, visible: ["b", "d"]) == "d 1")
    #expect(move(0, to: 2, visible: ["b", "d"]) == "b 3")
    #expect(move(0, to: 1, visible: ["b"]) == "b 3")
    #expect(move(1, to: 1, visible: ["a", "b"]) == nil)
    #expect(move(9, to: 0, visible: ["a", "b"]) == nil)
  }
}

#if os(macOS)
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
    private func strip(_ state: TabsState, _ actions: TabActions) -> NSView {
      TabStrip(state: state, actions: actions).makeView()
    }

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
        let destination = try #require(
          screen.drawnViews.compactMap { $0 as? PanePreviewButton }.first { $0.key == "two" })
        try screen.click(destination)
        #expect(applied == ["two", "one"])
      }
      if closable {
        try screen.click(try #require(screen.arrangementButton("arrange-close-pane")))
        #expect(await screen.waitUntil { closed == "one" && screen.window.attachedSheet == nil })
      }
    }

    @Test("Clicking a tab selects it, double-clicking empty space and New Tab open a tab")
    func selectAndOpen() throws {
      let spy = TabSpy()
      let screen = OffscreenWindow(strip(TabFixture.pair, spy.actions), width: 700, height: 38)
      defer { screen.close() }
      try screen.click(screen.tabCenter(index: 1, width: 224))
      try screen.doubleClick(CGPoint(x: 560, y: 19))
      try screen.clickTabControl(at: 1)
      #expect(spy.calls == ["select two", "new tab", "new tab"])
    }

    @Test("Selected and hovered tabs close on click; non-closable and pinned tabs omit Close")
    func closing() throws {
      let spy = TabSpy()
      let screen = OffscreenWindow(strip(TabFixture.pair, spy.actions), width: 700, height: 38)
      defer { screen.close() }
      #expect(screen.tabControlFrames.count == 3)
      try screen.clickTabControl(at: 0)
      try screen.hoverTab("two")
      #expect(screen.tabControlFrames.count == 4)
      try screen.clickTabControl(at: 1)
      #expect(spy.calls == ["close one", "close two"])

      let fixed = TabsState(
        tabs: [TabFixture.tab("one", isClosable: false), TabFixture.tab("two", isClosable: false)],
        selectedID: "one")
      let fixedScreen = OffscreenWindow(strip(fixed, spy.actions), width: 700, height: 38)
      defer { fixedScreen.close() }
      #expect(fixedScreen.tabControlFrames.count == 2)
      try fixedScreen.hoverTab("two")
      #expect(fixedScreen.tabControlFrames.count == 2)

      let pinned = TabsState(
        tabs: [TabFixture.tab("pinned", isPinned: true), TabFixture.tab("one")],
        selectedID: "pinned")
      let pinnedScreen = OffscreenWindow(strip(pinned, spy.actions), width: 700, height: 38)
      defer { pinnedScreen.close() }
      #expect(try !pinnedScreen.shows("Pinned"))
      #expect(pinnedScreen.tabControlFrames.count == 2)
    }

    @Test("A split strip lists each pane's tabs, and only the focused pane's has Close")
    func splitSections() throws {
      let split = TabSplitState(leadingID: "one", trailingID: "two", focused: .trailing)
      let state = TabsState(
        tabs: [TabFixture.tab("one", pane: .leading), TabFixture.tab("two", pane: .trailing)],
        selectedID: "two", split: split)
      let spy = TabSpy()
      let screen = OffscreenWindow(strip(state, spy.actions), width: 800, height: 38)
      defer { screen.close() }
      #expect(try screen.shows("One"))
      #expect(try screen.shows("Two"))
      #expect(screen.tabControlFrames.count == 3)
      try screen.clickTabControl(at: 0)
      #expect(spy.calls == ["close two"])
    }
  }

  @Suite("Tabs: dragging on the strip", .serialized)
  @MainActor
  struct TabsGapsStripDragTests {
    private static let width: CGFloat = 900
    private static let height: CGFloat = 300
    private static let stripY: CGFloat = 19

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

    private func tab(_ index: Int) -> CGPoint {
      CGPoint(x: 4 + 224 * (CGFloat(index) + 0.5), y: Self.stripY)
    }

    private var three: TabsState {
      TabsState(
        tabs: [TabFixture.tab("one"), TabFixture.tab("two"), TabFixture.tab("three")],
        selectedID: "one")
    }

    private var sideBySide: TabsState {
      TabsState(
        tabs: [
          TabFixture.tab("one", pane: .leading), TabFixture.tab("two", pane: .trailing),
        ],
        selectedID: "one",
        split: TabSplitState(leadingID: "one", trailingID: "two", focused: .leading))
    }

    private func paneActions(_ spy: TabSpy) -> TabActions {
      var actions = spy.actions
      actions.moveToNewWindow = nil
      return actions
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

    @Test("Released below the strip in the middle tears to a new window; bound tabs stay")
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

      var bound = TabFixture.tab("two")
      bound.canMoveToNewWindow = false
      let boundSpy = TabSpy()
      let boundScreen = self.screen(
        TabsState(
          tabs: [TabFixture.tab("one"), bound, TabFixture.tab("three")], selectedID: "one"),
        boundSpy.actions)
      defer { boundScreen.close() }
      try boundScreen.dragGesture(
        from: start,
        through: [
          CGPoint(x: start.x, y: start.y + 10), CGPoint(x: 450, y: start.y + 150),
        ])
      #expect(boundSpy.calls.isEmpty)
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
      #expect(tracker.target == .trailing)
      try screen.sendMouse(.leftMouseUp, CGPoint(x: 600, y: Self.stripY))
      #expect(spy.calls == ["show one trailing"])
      #expect(tracker.target == nil)
    }

    @Test("In a split window, dropping on the other pane moves there; own pane stays")
    func splitDrops() throws {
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

      let spy = TabSpy()
      let screen = screen(sideBySide, paneActions(spy))
      defer { screen.close() }
      let start = CGPoint(x: 60, y: Self.stripY)
      try screen.dragGesture(
        from: start, through: [CGPoint(x: start.x, y: start.y + 10), CGPoint(x: 300, y: 200)])
      #expect(spy.calls.isEmpty)
    }
  }

  @Suite("Tabs: a tab's context menu", .serialized)
  @MainActor
  struct TabsContextMenuTests {
    private func menu(
      _ tab: TabItemState, spy: TabSpy, actions: TabActions? = nil, canCloseToRight: Bool = true,
      isSplit: Bool = false, numberedPanes: [TabItemState] = []
    ) throws -> (screen: OffscreenWindow<NSView>, menu: NSMenu?) {
      let tabs = canCloseToRight ? [tab, TabFixture.tab("neighbor")] : [tab]
      let section = TabStripSection(
        tabs: tabs, numberedPanes: numberedPanes, activeID: tab.id, isFocused: true,
        isSplit: isSplit, isInTitlebar: false, actions: actions ?? spy.actions, drag: nil,
        dragChanged: { _, _, _, _ in }, dragEnded: { _, _ in }, moveDroppedTab: { _, _ in false })
      let screen = OffscreenWindow(section.makeView(), width: 320, height: 40)
      return (screen, try screen.contextMenu(at: CGPoint(x: tab.isPinned ? 20 : 60, y: 20)))
    }

    private func enabled(_ title: String, in menu: NSMenu) throws -> Bool {
      try #require(menu.item(named: title)).isEnabled
    }

    @Test("Every item runs on this tab")
    func allItems() throws {
      var tab = TabFixture.tab("one")
      tab.canRenameSession = true
      tab.link = URL(string: "https://example.test/one")
      let expected: [(String, String)] = [
        ("Pin Tab", "pin one true"), ("Duplicate Tab", "duplicate one"),
        ("Rename Session\u{2026}", "rename one"), ("Move Tab to New Window", "new window one"),
        ("Open in Split View", "show one trailing"), ("Close Tab", "close one"),
        ("Close Other Tabs", "close others one"), ("Close Tabs to the Right", "close right one"),
      ]
      for (title, call) in expected {
        let spy = TabSpy()
        let (screen, menu) = try menu(tab, spy: spy)
        defer { screen.close() }
        try screen.choose(title, in: try #require(menu))
        #expect(spy.calls == [call], "\(title)")
      }
    }

    @Test("A tiled tab menu names the pane, shows its tab, and acts on that destination")
    func numberedPaneMenu() throws {
      var chat = TabFixture.tab("chat")
      chat.paneNumber = 1
      var shell = TabFixture.tab("shell")
      shell.paneNumber = 2
      var docs = TabFixture.tab("docs")
      docs.paneNumber = 3
      for (source, action) in [
        (shell, "Swap with Pane"), (TabFixture.tab("background"), "Show in Pane"),
      ] {
        let spy = TabSpy()
        var actions = spy.actions
        var destination: [String] = []
        actions.showTabInPane = { destination = [$0, $1] }
        let (screen, items) = try menu(
          source, spy: spy, actions: actions, numberedPanes: [chat, shell, docs])
        defer { screen.close() }
        let root = try #require(items)
        #expect(root.item(named: "Open in Split View") == nil)
        let targets = try #require(root.item(named: action)?.submenu)
        #expect(targets.item(named: "Pane 1 · Chat") != nil)
        #expect((targets.item(named: "Pane 2 · Shell") == nil) == (source.id == shell.id))
        try screen.choose("Pane 3 · Docs", in: targets)
        #expect(destination == [source.id, docs.id])
      }
    }

    @Test("Unpin, Copy Link, split-pane move and disabled close items follow tab state")
    func stateSpecificItems() throws {
      var tab = TabFixture.tab("one")
      tab.link = URL(string: "https://example.test/one")
      let (copyScreen, copyMenu) = try menu(tab, spy: TabSpy())
      defer { copyScreen.close() }
      try copyScreen.choose("Copy Link", in: try #require(copyMenu))
      #expect(SystemSideEffects.pasteboard.string(forType: .string) == "https://example.test/one")

      let unpinSpy = TabSpy()
      let (unpinScreen, unpinMenu) = try menu(
        TabFixture.tab("one", isPinned: true), spy: unpinSpy)
      defer { unpinScreen.close() }
      try unpinScreen.choose("Unpin Tab", in: try #require(unpinMenu))
      #expect(unpinSpy.calls == ["pin one false"])

      let splitSpy = TabSpy()
      let (splitScreen, splitMenu) = try menu(
        TabFixture.tab("one", pane: .leading), spy: splitSpy, isSplit: true)
      defer { splitScreen.close() }
      try splitScreen.choose("Move to Right Pane", in: try #require(splitMenu))
      #expect(splitSpy.calls == ["show one trailing"])

      let (disabledScreen, disabledMenu) = try menu(
        TabFixture.tab("one", isClosable: false), spy: TabSpy(), canCloseToRight: false)
      defer { disabledScreen.close() }
      let items = try #require(disabledMenu)
      #expect(try !enabled("Close Tab", in: items))
      #expect(try !enabled("Close Tabs to the Right", in: items))
      #expect(try enabled("Close Other Tabs", in: items))
    }
  }

  private func overviewHost(state: TabsState, actions: TabActions, spy: TabSpy)
    -> TabOverviewPresentation
  {
    let visible = NativeValue<Bool>.local(true)
    let presented = NativeValue(
      get: { visible.value },
      set: { show in
        if !show && visible.value { spy.calls.append("dismissed") }
        visible.value = show
      })
    return TabOverviewPresentation(isPresented: presented, state: state, actions: actions)
  }

  @Suite("Tabs: the overview sheet", .serialized)
  @MainActor
  struct TabsOverviewSheetTests {
    private func overviewRow(_ id: String, in screen: OffscreenWindow<NSView>) throws -> NSView {
      try #require(
        screen.allViews.first {
          $0.accessibilityIdentifier() == id && !$0.isHiddenOrHasHiddenAncestor
            && !$0.visibleRect.isEmpty
        })
    }

    private func sheet(_ state: TabsState, spy: TabSpy, actions: TabActions? = nil)
      -> OffscreenWindow<NSView>
    {
      OffscreenWindow(
        overviewHost(state: state, actions: actions ?? spy.actions, spy: spy).makeView(),
        width: 600, height: 600)
    }

    private func rootSheet(_ state: TabsState, spy: TabSpy) -> OffscreenWindow<NSView> {
      let view = TabOverviewSheet(state: state, actions: spy.actions) {}
      return OffscreenWindow(view.makeView(), width: 600, height: 600)
    }

    @Test("A row selects its tab and closes the sheet; context menu acts on the row")
    func selectAndMenu() throws {
      let spy = TabSpy()
      let screen = sheet(TabFixture.pair, spy: spy)
      defer { screen.close() }
      try screen.click(overviewRow("tab-overview-row-two", in: screen))
      #expect(spy.calls == ["select two", "dismissed"])

      let menuSpy = TabSpy()
      let root = rootSheet(TabFixture.pair, spy: menuSpy)
      defer { root.close() }
      let menu = try #require(
        try root.contextMenu(of: overviewRow("tab-overview-row-one", in: root)))
      try root.choose("Close Other Tabs", in: menu)
      #expect(menuSpy.calls == ["close others one"])
    }

    @Test("Return and Escape each close the sheet, selecting nothing")
    func keysClose() async throws {
      let keys: [(code: UInt16, characters: String)] = [(36, "\r"), (53, "\u{1B}")]
      for key in keys {
        let spy = TabSpy()
        let screen = sheet(TabFixture.pair, spy: spy)
        defer { screen.close() }
        #expect(await screen.waitUntil { screen.window.attachedSheet != nil })
        try screen.press(keyCode: key.code, characters: key.characters)
        screen.settle(0.2)
        #expect(spy.calls == ["dismissed"], "key \(key.code)")
        #expect(screen.window.attachedSheet == nil, "key \(key.code)")
      }
    }

    @Test("Empty overview, New Tab, Done and Reopen dispatch and dismiss")
    func emptyAndReopen() throws {
      let emptySpy = TabSpy()
      let emptyScreen = sheet(TabsState(tabs: []), spy: emptySpy)
      defer { emptyScreen.close() }
      #expect(try emptyScreen.shows("No Tabs"))
      try emptyScreen.click(overviewRow("tab-overview-new", in: emptyScreen))
      #expect(emptySpy.calls == ["new tab", "dismissed"])

      let reopenSpy = TabSpy()
      let reopenScreen = sheet(
        TabsState(
          tabs: [TabFixture.tab("one")], selectedID: "one", recentlyClosed: [TabFixture.tab("gone")]
        ),
        spy: reopenSpy)
      defer { reopenScreen.close() }
      try reopenScreen.click(overviewRow("tab-overview-reopen", in: reopenScreen))
      #expect(reopenSpy.calls == ["reopen", "dismissed"])

      let doneSpy = TabSpy()
      let doneScreen = sheet(TabFixture.pair, spy: doneSpy)
      defer { doneScreen.close() }
      try doneScreen.click(overviewRow("tab-overview-done", in: doneScreen))
      #expect(doneSpy.calls == ["dismissed"])
    }

    @Test("Searching filters by title or subtitle and keeps the filter across live updates")
    func searchAndLiveUpdate() throws {
      var subtitled = TabFixture.tab("two")
      subtitled.subtitle = "main branch"
      let state = TabsState(tabs: [TabFixture.tab("one"), subtitled, TabFixture.tab("three")])
      let screen = sheet(state, spy: TabSpy())
      defer { screen.close() }
      let field = try #require(screen.allViews.compactMap { $0 as? NSSearchField }.first)
      try screen.click(field)
      try screen.type("TWO")
      let collection = try #require(screen.allViews.compactMap { $0 as? NSCollectionView }.first)
      func visibleRows() -> Set<MacTabOverviewRow.ID> {
        Set(collection.visibleItems().compactMap { ($0 as? MacOverviewItem)?.rowID })
      }
      #expect(visibleRows() == [.tab("two"), .newTab])
      for _ in 0..<3 { try screen.press(keyCode: 51, characters: "\u{7F}") }
      try screen.type("BRANCH")
      #expect(visibleRows() == [.tab("two"), .newTab])

      let first = TabSpy()
      let next = TabSpy()
      var old = TabFixture.tab("one")
      old.subtitle = "needle"
      let live = sheet(TabsState(tabs: [old]), spy: first)
      defer { live.close() }
      let liveField = try #require(live.allViews.compactMap { $0 as? NSSearchField }.first)
      try live.click(liveField)
      try live.type("needle")
      old.subtitle = "updated"
      var new = TabFixture.tab("two")
      new.subtitle = "needle"
      let root = try #require(live.host.subviews.first)
      overviewHost(state: TabsState(tabs: [old, new]), actions: next.actions, spy: next).update(
        root, in: .init())
      live.settle()
      #expect(liveField.stringValue == "needle")
      try live.click(overviewRow("tab-overview-row-two", in: live))
      #expect(next.calls.contains("select two"))
      #expect(first.calls.isEmpty)
    }
  }
#endif
