#if os(macOS)
  import AppKit
  import CoreGraphics
  import Foundation
  import OmnigentPlatform
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  extension OffscreenWindow {
    fileprivate func arrangementButton(_ id: String) -> NSButton? {
      drawnViews.compactMap { $0 as? NSButton }.first {
        $0.accessibilityIdentifier() == id && !$0.isHiddenOrHasHiddenAncestor
      }
    }
    fileprivate func showsLauncherText(_ text: String) -> Bool {
      views(NSTextField.self).contains {
        !$0.isHiddenOrHasHiddenAncestor && $0.stringValue.contains(text)
      }
    }
    fileprivate var launcherFrames: [CGRect] {
      controlFrames(including: { ($0 as? NSButton)?.isEnabled == true })
    }
    fileprivate func pressLauncher(centerOf frame: CGRect) throws {
      let hit = unsafe host.hitTest(host.convert(frame.center, to: host.superview))
      try #require(hit as? NSButton).performClick(nil)
      settle()
    }
    fileprivate func namedLauncher(_ id: String) throws -> NSButton {
      try withAccessibilityTree { try #require(try accessibilityElement(id) as? NSButton) }
    }
  }

  @MainActor @Suite("Tabs strip buttons and drag gestures", .serialized)
  struct TabsStripAndDragTests {
    private typealias Fix = TabFixture
    private static let stripY: CGFloat = 19
    private func drag(
      _ state: TabsState, actions: TabActions, tracker: TabDragTracker = TabDragTracker(),
      from start: CGPoint, through points: [CGPoint], releases: Bool = true,
      check: (OffscreenWindow<NSView>) throws -> Void = { _ in }
    ) throws {
      let ctx = NativeViewContext().setting(\.tabDragTracker, tracker)
      let view = NativeStack(.vertical)
      view.append(TabStrip(state: state, actions: actions).makeView(in: ctx))
      view.append(
        TabSplitView(split: state.split, actions: actions) { _, _ in NSView() }.makeView(in: ctx),
        share: 1)
      try withWindow(view, width: 900, height: 300, resetSideEffects: false) { win in
        win.window.makeKey()
        try win.sendMouse(.leftMouseDown, start)
        for point in points { try win.sendMouse(.leftMouseDragged, point) }
        if releases { try win.sendMouse(.leftMouseUp, points.last ?? start) }
        try check(win)
      }
    }
    private func tabPoint(_ index: Int) -> CGPoint {
      CGPoint(x: 4 + 224 * (CGFloat(index) + 0.5), y: Self.stripY)
    }

    @Test func arrangePanesAndStripDrags() async throws {
      for closable in [false, true] {
        for split in [false, true] {
          var (state, actions, applied, closed): (TabsState, TabActions, [String], String?) = (
            Fix.pair, TabSpy().basicActions, [], nil
          )
          (state.tabs[0].isClosable, state.selectedID) = (closable, "one")
          state.paneLayout =
            split
            ? .split(axis: .columns, ratio: 0.5, first: .pane("one"), second: .pane("two"))
            : .pane("one")
          (actions.close, actions.arrangePanes) = (
            { closed = $0 }, { layout, _ in applied = layout.keys }
          )
          try await withWindow(
            TabStripControls(state: state, actions: actions).makeView(), width: 680, height: 520
          ) { screen in
            try screen.click(screen.tabButton("arrange-panes"))
            let opened = await screen.waitUntil { screen.window.attachedSheet != nil }
            let shown = try screen.shownText(
              under: try #require(screen.window.attachedSheet?.contentView))
            #expect(
              opened && shown.contains("Arrange Panes")
                && (screen.arrangementButton("arrange-move")?.title == "Move or Swap…") == split
                && (screen.arrangementButton("arrange-close-pane")?.title == "Close Tab")
                  == closable
            )
            if split {
              try screen.click(try #require(screen.arrangementButton("arrange-move")))
              try screen.click(
                try #require(
                  screen.drawnViews.compactMap { $0 as? PanePreviewButton }.first {
                    $0.key == "two"
                  }))
              #expect(applied == ["two", "one"])
            }
            if closable {
              try screen.click(try #require(screen.arrangementButton("arrange-close-pane")))
              #expect(
                await screen.waitUntil { closed == "one" && screen.window.attachedSheet == nil })
            }
          }
        }
      }
      let three = TabsState(tabs: ["one", "two", "three"].map { Fix.tab($0) }, selectedID: "one")
      let (first, second, spy) = (tabPoint(0), tabPoint(1), TabSpy())
      try drag(
        three, actions: spy.actions, from: first,
        through: [CGPoint(x: first.x + 10, y: first.y), CGPoint(x: first.x + 240, y: first.y)])
      let moved = spy.take()
      #expect(
        moved.contains("move one 1")
          && !moved.contains { $0.hasPrefix("new window") || $0.hasPrefix("show") })
      var bound = Fix.tab("two")
      bound.canMoveToNewWindow = false
      for (state, want) in [
        (three, ["new window two"]),
        (TabsState(tabs: [Fix.tab("one"), bound, Fix.tab("three")], selectedID: "one"), []),
      ] {
        try drag(
          state, actions: spy.actions, from: second,
          through: [CGPoint(x: second.x, y: second.y + 10), CGPoint(x: 450, y: second.y + 150)])
        #expect(spy.take() == want)
      }
      let (edgeTracker, dropPt) = (TabDragTracker(), CGPoint(x: 850, y: second.y + 150))
      try drag(
        three, actions: spy.actions, tracker: edgeTracker, from: second,
        through: [CGPoint(x: second.x, y: second.y + 10), dropPt], releases: false
      ) {
        #expect(edgeTracker.draggedID == "two" && edgeTracker.target == .trailing)
        try $0.sendMouse(.leftMouseUp, dropPt)
      }
      #expect(spy.take() == ["show two trailing"] && edgeTracker.draggedID == nil)
      let sideBySide = TabsState(
        tabs: [Fix.tab("one", pane: .leading), Fix.tab("two", pane: .trailing)], selectedID: "one",
        split: TabSplitState(leadingID: "one", trailingID: "two", focused: .leading))
      for pinned in [false, true] {
        let tracker = TabDragTracker()
        var state = sideBySide
        state.tabs[0].isPinned = pinned
        let start = CGPoint(
          x: pinned ? Theme.Spacing.small + TabMetrics.pinnedWidth / 2 : 60, y: Self.stripY)
        try drag(
          state, actions: spy.actions, tracker: tracker, from: start,
          through: [CGPoint(x: start.x + 10, y: Self.stripY), CGPoint(x: 600, y: Self.stripY)],
          releases: false
        ) {
          #expect(tracker.target == .trailing)
          try $0.sendMouse(.leftMouseUp, CGPoint(x: 600, y: Self.stripY))
        }
        #expect(spy.take() == ["show one trailing"] && tracker.target == nil)
      }
      var splitActs = spy.actions
      splitActs.moveToNewWindow = nil
      for (start, drop, want) in [
        (CGPoint(x: 60, y: Self.stripY), CGPoint(x: 480, y: 200), "show one trailing"),
        (CGPoint(x: 520, y: Self.stripY), CGPoint(x: 420, y: 200), "show two leading"),
        (CGPoint(x: 60, y: Self.stripY), CGPoint(x: 300, y: 200), ""),
      ] {
        let tracker = TabDragTracker()
        try drag(
          sideBySide, actions: splitActs, tracker: tracker, from: start,
          through: [CGPoint(x: start.x, y: start.y + 10), drop], releases: want.isEmpty
        ) {
          if !want.isEmpty {
            #expect(tracker.target != nil)
            try $0.sendMouse(.leftMouseUp, drop)
          }
        }
        #expect(spy.take() == (want.isEmpty ? [] : [want]))
      }
    }

    @Test func stripButtonsSectionsAndContextMenus() throws {
      let (spy, splitSpy) = (TabSpy(), TabSpy())
      try withSlot(
        TabStrip(state: Fix.pair, actions: spy.actions).makeView(), width: 800, height: 38
      ) { screen in
        try screen.click(CGPoint(x: 4 + 224 * 1.5, y: screen.host.bounds.midY))
        try screen.doubleClick(CGPoint(x: 560, y: 19))
        try screen.clickTabControl(at: 1)
        #expect(
          spy.take() == ["select two", "new tab", "new tab"] && screen.tabControlFrames.count == 3)
        try screen.clickTabControl(at: 0)
        try screen.hoverTab("two")
        #expect(screen.tabControlFrames.count == 4)
        try screen.clickTabControl(at: 1)
        #expect(spy.take() == ["close one", "close two"])
        screen.show(
          TabStrip(
            state: TabsState(
              tabs: [Fix.tab("one", isClosable: false), Fix.tab("two", isClosable: false)],
              selectedID: "one"), actions: spy.actions
          ).makeView())
        let unclosableBefore = screen.tabControlFrames.count == 2
        try screen.hoverTab("two")
        #expect(unclosableBefore && screen.tabControlFrames.count == 2)
        screen.show(
          TabStrip(
            state: TabsState(
              tabs: [Fix.tab("pinned", isPinned: true), Fix.tab("one")], selectedID: "pinned"),
            actions: spy.actions
          ).makeView())
        try screen.expectShows(hidden: ["Pinned"])
        #expect(screen.tabControlFrames.count == 2)
        screen.show(
          TabStrip(
            state: TabsState(
              tabs: [Fix.tab("one", pane: .leading), Fix.tab("two", pane: .trailing)],
              selectedID: "two",
              split: TabSplitState(leadingID: "one", trailingID: "two", focused: .trailing)),
            actions: splitSpy.actions
          ).makeView())
        try screen.expectShows("One", "Two")
        #expect(screen.tabControlFrames.count == 3)
        try screen.clickTabControl(at: 0)
        #expect(splitSpy.calls == ["close two"])
        screen.window.setContentSize(NSSize(width: 320, height: 40))
        @MainActor func showMenu(
          _ item: TabItemState, actions: TabActions = spy.actions, right: Bool = true,
          split: Bool = false, panes: [TabItemState] = []
        ) throws -> NSMenu {
          screen.show(
            TabStripSection(
              tabs: right ? [item, Fix.tab("neighbor")] : [item], numberedPanes: panes,
              activeID: item.id, isFocused: true, isSplit: split, isInTitlebar: false,
              actions: actions, drag: nil, dragChanged: { _, _, _, _ in }, dragEnded: { _, _ in },
              moveDroppedTab: { _, _ in false }
            ).makeView())
          return try #require(
            try screen.contextMenu(at: CGPoint(x: item.isPinned ? 20 : 60, y: 20)))
        }
        var tab = Fix.tab("one")
        (tab.canRenameSession, tab.link) = (true, URL(string: "https://example.test/one"))
        let menu = try showMenu(tab)
        for (title, call) in [
          ("Pin Tab", "pin one true"), ("Duplicate Tab", "duplicate one"),
          ("Rename Session\u{2026}", "rename one"), ("Move Tab to New Window", "new window one"),
          ("Open in Split View", "show one trailing"), ("Close Tab", "close one"),
          ("Close Other Tabs", "close others one"), ("Close Tabs to the Right", "close right one"),
        ] {
          try screen.choose(title, in: menu)
          #expect(spy.take() == [call], "\(title)")
        }
        try screen.choose("Copy Link", in: menu)
        #expect(copiedText() == "https://example.test/one")
        let numbered: [TabItemState] = ["chat", "shell", "docs"].enumerated().map { idx, id in
          var item = Fix.tab(id)
          item.paneNumber = idx + 1
          return item
        }
        for (source, action) in [
          (numbered[1], "Swap with Pane"), (Fix.tab("background"), "Show in Pane"),
        ] {
          var (acts, dest): (TabActions, [String]) = (TabSpy().actions, [])
          acts.showTabInPane = { dest = [$0, $1] }
          let root = try showMenu(source, actions: acts, panes: numbered)
          let targets = try #require(root.item(named: action)?.submenu)
          #expect(
            root.item(named: "Open in Split View") == nil
              && targets.item(named: "Pane 1 · Chat") != nil
              && (targets.item(named: "Pane 2 · Shell") == nil) == (source.id == "shell"))
          try screen.choose("Pane 3 · Docs", in: targets)
          #expect(dest == [source.id, "docs"])
        }
        try screen.choose("Unpin Tab", in: try showMenu(Fix.tab("one", isPinned: true)))
        #expect(spy.take() == ["pin one false"])
        try screen.choose(
          "Move to Right Pane", in: try showMenu(Fix.tab("one", pane: .leading), split: true))
        #expect(spy.take() == ["show one trailing"])
        let disMenu = try showMenu(Fix.tab("one", isClosable: false), right: false)
        #expect(
          disMenu.item(named: "Close Tab")?.isEnabled == false
            && disMenu.item(named: "Close Tabs to the Right")?.isEnabled == false
            && disMenu.item(named: "Close Other Tabs")?.isEnabled == true)
      }
    }
    private func overviewHost(state: TabsState, actions: TabActions, spy: TabSpy)
      -> TabOverviewPresentation
    {
      let visible = NativeValue<Bool>.local(true)
      return TabOverviewPresentation(
        isPresented: NativeValue(
          get: { visible.value },
          set: { show in
            if !show && visible.value { spy.calls.append("dismissed") }
            visible.value = show
          }), state: state, actions: actions)
    }
    private func overviewRow(_ id: String, in screen: OffscreenWindow<NSView>) throws -> NSView {
      try #require(
        screen.allViews.first {
          $0.accessibilityIdentifier() == id && !$0.isHiddenOrHasHiddenAncestor
            && !$0.visibleRect.isEmpty
        })
    }

    @Test func overviewActionsKeysSearchAndLiveUpdate() async throws {
      let (spy, slot) = (TabSpy(), ViewSlot(NSView()))
      try await withWindow(slot, width: 600, height: 600) { screen in
        for (state, rowID, want): (TabsState, String, [String]) in [
          (Fix.pair, "tab-overview-row-two", ["select two", "dismissed"]),
          (TabsState(tabs: []), "tab-overview-new", ["new tab", "dismissed"]),
          (
            TabsState(tabs: [Fix.tab("one")], selectedID: "one", recentlyClosed: [Fix.tab("gone")]),
            "tab-overview-reopen", ["reopen", "dismissed"]
          ), (Fix.pair, "tab-overview-done", ["dismissed"]),
        ] {
          slot.show(
            overviewHost(state: state, actions: spy.actions, spy: spy).makeView(), on: screen)
          if state.tabs.isEmpty { try screen.expectShows("No Tabs") }
          try screen.click(overviewRow(rowID, in: screen))
          #expect(spy.take() == want)
        }
        slot.show(TabOverviewSheet(state: Fix.pair, actions: spy.actions) {}.makeView(), on: screen)
        let menu = try #require(
          try screen.contextMenu(of: overviewRow("tab-overview-row-one", in: screen)))
        try screen.choose("Close Other Tabs", in: menu)
        #expect(spy.take() == ["close others one"])
        for (code, chars): (UInt16, String) in [(36, "\r"), (53, "\u{1B}")] {
          slot.show(
            overviewHost(state: Fix.pair, actions: spy.actions, spy: spy).makeView(), on: screen)
          #expect(await screen.waitUntil { screen.window.attachedSheet != nil })
          try screen.press(keyCode: code, characters: chars)
          screen.settle(0.2)
          #expect(spy.take() == ["dismissed"] && screen.window.attachedSheet == nil)
        }
        var subtitled = Fix.tab("two")
        subtitled.subtitle = "main branch"
        slot.show(
          overviewHost(
            state: TabsState(tabs: [Fix.tab("one"), subtitled, Fix.tab("three")]),
            actions: spy.actions, spy: spy
          ).makeView(), on: screen)
        let field = try screen.firstSearch()
        let collection = try screen.first(NSCollectionView.self)
        let visibleRows = {
          Set(collection.visibleItems().compactMap { ($0 as? MacOverviewItem)?.rowID })
        }
        try screen.click(field)
        try screen.type("TWO")
        #expect(visibleRows() == [.tab("two"), .newTab])
        for _ in 0..<3 { try screen.press(keyCode: 51, characters: "\u{7F}") }
        try screen.type("BRANCH")
        #expect(visibleRows() == [.tab("two"), .newTab])
        let next = TabSpy()
        var old = Fix.tab("one")
        old.subtitle = "needle"
        slot.show(
          overviewHost(state: TabsState(tabs: [old]), actions: spy.actions, spy: spy).makeView(),
          on: screen)
        let liveField = try screen.firstSearch()
        try screen.click(liveField)
        try screen.type("needle")
        old.subtitle = "updated"
        var new = Fix.tab("two")
        new.subtitle = "needle"
        overviewHost(state: TabsState(tabs: [old, new]), actions: next.actions, spy: next).update(
          try #require(slot.content), in: .init())
        screen.settle()
        #expect(liveField.stringValue == "needle")
        try screen.click(overviewRow("tab-overview-row-two", in: screen))
        #expect(next.calls.contains("select two") && spy.calls.isEmpty)
      }
    }
  }

  @MainActor @Suite("Tabs new tab page, split view and side chat", .serialized)
  struct TabsNewTabSplitAndSideChatTests {
    @Test func newTabPageFlow() throws {
      let (spy, defaults) = (TabSpy(), try makeScratchDefaults("tabs"))
      func makePage(_ state: NewTabPageState, _ actions: NewTabPageActions) -> NSView {
        NewTabPage(state: state, actions: actions).makeView(
          in: NativeViewContext().setting(\.settingsDefaults, defaults))
      }
      func terminalControls(_ screen: OffscreenWindow<NSView>) throws -> (
        name: NSPopUpButton, card: CGRect
      ) {
        let name = try screen.firstPopUp()
        let frame = name.convert(name.bounds, to: screen.host)
        return (
          name,
          try #require(
            screen.launcherFrames.first { $0.contains(frame.center) && $0.width > frame.width * 2 })
        )
      }
      var actions = spy.newTabActions
      actions.openPullRequests = { spy.calls.append("pull requests") }
      try withSlot(
        makePage(NewTabPageState(sessionTitle: "Fix the build", canOpenBrowser: true), actions),
        width: 800, height: 700
      ) { screen in
        #expect(
          screen.showsLauncherText("Opens in Fix the build") && screen.launcherFrames.count == 5)
        for frame in screen.launcherFrames { try screen.pressLauncher(centerOf: frame) }
        #expect(
          spy.take() == ["side chat", "terminal -", "pull requests", "browser", "remote default"])
        let terminal = try screen.namedLauncher("newtab-terminal")
        #expect(screen.window.makeFirstResponder(terminal) == true)
        try screen.press(keyCode: 49, characters: " ")
        #expect(spy.take() == ["terminal -"])
        for (state, acts, text, count) in [
          (
            NewTabPageState(canOpenBrowser: true), NewTabPageActions(),
            "Nothing in this session opens in a tab.", 0
          ),
          (
            NewTabPageState(terminals: .declared([])), spy.newTabActions,
            "This session's agent declares no terminals", 2
          ),
        ] {
          screen.show(makePage(state, acts))
          #expect(screen.showsLauncherText(text) && screen.launcherFrames.count == count)
        }
        let declared = NewTabPageState(terminals: .declared(["zsh", "bash"]))
        screen.show(makePage(declared, spy.newTabActions))
        let (name, card) = try terminalControls(screen)
        #expect(name.titleOfSelectedItem == "zsh")
        try screen.pressLauncher(centerOf: card)
        try screen.choose("bash", in: try #require(name.menu))
        #expect(defaults.string(forKey: PreferredTerminal.key) == "bash")
        try screen.pressLauncher(centerOf: card)
        #expect(spy.take() == ["terminal zsh", "terminal bash"])
        screen.show(makePage(declared, spy.newTabActions))
        #expect(try terminalControls(screen).name.titleOfSelectedItem == "bash")
        screen.show(
          makePage(
            NewTabPageState(remoteBrowserProfiles: ["work", "default", "home"]), spy.newTabActions))
        try screen.namedLauncher("newtab-remote-browser").performClick(nil)
        let profileMenu = try #require(
          try screen.namedLauncher("newtab-remote-browser-profiles").menu)
        #expect(profileMenu.titles == ["work", "home"])
        try screen.choose("home", in: profileMenu)
        #expect(spy.take() == ["remote default", "remote home"])
        var (recovered, recoverActions) = (0, NewTabPageActions())
        recoverActions.recoverRemoteBrowser = { recovered += 1 }
        screen.show(makePage(NewTabPageState(remoteBrowserIssue: .offline), recoverActions))
        #expect(screen.showsLauncherText(RemoteBrowserLaunchIssue.offline.detail))
        try screen.namedLauncher("newtab-remote-browser").performClick(nil)
        #expect(recovered == 1)
      }
    }

    @Test func splitViewVisibilityFocusAndDrops() throws {
      func splitView(
        _ state: TabSplitState?, _ actions: TabActions, tracker: TabDragTracker
      ) -> NSView {
        TabSplitView(split: state, actions: actions) { pane, ctx in
          let status = ctx.isTabContentHidden ? "hidden" : ctx.isActiveTabPane ? "active" : "idle"
          return NSTextField(labelWithString: "\(pane.label) \(status)")
        }.makeView(in: NativeViewContext().setting(\.tabDragTracker, tracker))
      }
      func clickThroughApp(
        _ screen: OffscreenWindow<NSView>, at point: CGPoint, isRight: Bool = false
      ) throws {
        let loc = screen.host.convert(point, to: nil)
        for type: NSEvent.EventType in isRight
          ? [.rightMouseDown, .rightMouseUp] : [.leftMouseDown, .leftMouseUp]
        {
          let event = try screen.mouseEvent(type, location: loc)
          if event.window == nil && screen.window.windowNumber <= 0 {
            if type == .leftMouseDown || type == .rightMouseDown {
              for monitor in screen.views(PaneClickMonitor.self) {
                monitor.handleMouseDown(at: loc, in: screen.window)
              }
            }
          } else {
            NSApp.sendEvent(event)
          }
        }
        screen.settle(0.02)
      }
      let (unsplitTracker, spy, tracker) = (TabDragTracker(), TabSpy(), TabDragTracker())
      try withSlot(splitView(nil, spy.actions, tracker: unsplitTracker), width: 900, height: 400) {
        screen in
        try screen.expectShows("Left active", hidden: ["Right"])
        let frame = unsplitTracker.contentFrame
        for (xPos, label) in [(frame.minX + 20, "Left Pane"), (frame.maxX - 20, "Right Pane")] {
          unsplitTracker.update(id: "one", pane: nil, location: CGPoint(x: xPos, y: frame.midY))
          screen.settle(0.02)
          try screen.expectShows(label)
        }
        screen.show(
          splitView(
            TabSplitState(leadingID: "one", trailingID: "two", focused: .leading), spy.actions,
            tracker: tracker))
        try screen.expectShows("Left active", "Right idle")
        let divider = try #require(tracker.dividerX)
        #expect(tracker.isSplit && abs(divider - 450) < 2)
        for (xPos, right) in [(200.0, false), (200.0, true), (450.5, false)] {
          try clickThroughApp(screen, at: CGPoint(x: xPos, y: 200), isRight: right)
        }
        #expect(spy.calls.isEmpty)
        for right in [false, true] {
          try clickThroughApp(screen, at: CGPoint(x: 700, y: 200), isRight: right)
        }
        #expect(spy.take() == ["focus trailing", "focus trailing"])
        let splitFrame = tracker.contentFrame
        for (delta, shown) in [(-10.0, false), (10.0, true)] {
          tracker.update(
            id: "one", pane: .leading, location: CGPoint(x: divider + delta, y: splitFrame.midY))
          screen.settle(0.02)
          if shown {
            try screen.expectShows("Right Pane")
          } else {
            try screen.expectShows(hidden: ["Right Pane"])
          }
        }
      }
    }

    @Test func sideChatPagesAndPending() throws {
      var opened = 0
      func pendingView(
        starting: Bool = false, failure: String? = nil, asked: String? = nil, late: Bool = false,
        calls: @escaping @MainActor (String) -> Void = { _ in }
      ) -> NSView {
        let draft = NativeValue<String>.local("")
        return PendingSideChatView(
          draft: draft, parent: CreatingSession(id: "p", title: "Parent"), isStarting: starting,
          failure: failure, asked: asked, isLate: late, send: { calls("send \(draft.value)") },
          dismissFailure: { calls("dismiss") }, openParent: { calls("open \($0)") }
        ).makeView()
      }
      try withSlot(width: 600, height: 500) { screen in
        for (phase, expected, clicks) in [
          (.loading, ["Loading the side chat\u{2026}"], false),
          (.unavailable, ["Side Chat Unavailable"], true),
          (
            .loaded(question: "Why?", answer: "Because."), ["From Parent", "Why?", "Because."], true
          ), (.loaded(question: "Why?", answer: nil), ["No answer yet."], false),
        ] as [(SideChatTabState.Phase, [String], Bool)] {
          screen.show(
            SideChatTabView(
              state: SideChatTabState(phase: phase, sessionTitle: "Parent"),
              openConversation: { opened += 1 }
            ).makeView())
          for text in expected { try screen.expectShows(text) }
          if clicks { try screen.clickControl(at: 0) }
        }
        #expect(opened == 2)
        for (starting, asked, text, clicksParent, want): (Bool, String?, String, Bool, [String])
          in [
            (false, nil, "hello", true, ["open p", "send hello"]),
            (true, "Why is it slow?", "again", false, []),
          ]
        {
          var calls: [String] = []
          screen.show(pendingView(starting: starting, asked: asked) { calls.append($0) })
          try screen.expectShows(starting ? "Starting the side chat\u{2026}" : SideChatCopy.title)
          if let asked { try screen.expectShows(asked) }
          if clicksParent { try screen.clickElement("sidechat-open-parent") }
          try screen.click(try #require(screen.textView))
          try screen.type(text)
          try screen.pressReturn()
          #expect(calls == want)
        }
        for (view, expected) in [
          (pendingView(starting: true, asked: "Why?", late: true), SideChatCopy.stillStarting),
          (pendingView(failure: "No server"), "No server"),
        ] {
          screen.show(view)
          try screen.expectShows(expected)
        }
      }
    }
  }
#endif
