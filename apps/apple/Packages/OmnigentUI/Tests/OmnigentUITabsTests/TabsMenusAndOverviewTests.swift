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

  private typealias Fix = TabFixture
  private typealias NTState = NewTabPageState

  extension OffscreenWindow {
    fileprivate func arrBtn(_ id: String) -> NSButton? {
      drawnViews.compactMap { $0 as? NSButton }.first {
        $0.accessibilityIdentifier() == id && !$0.isHiddenOrHasHiddenAncestor
      }
    }
    fileprivate func showsText(_ txt: String) -> Bool {
      views(NSTextField.self).contains {
        !$0.isHiddenOrHasHiddenAncestor && $0.stringValue.contains(txt)
      }
    }
    fileprivate var launchFrms: [CGRect] {
      controlFrames(including: { ($0 as? NSButton)?.isEnabled == true })
    }
    fileprivate func pressLaunch(_ frm: CGRect) throws {
      let hit = unsafe host.hitTest(host.convert(frm.center, to: host.superview))
      try #require(hit as? NSButton).performClick(nil)
      settle()
    }
    fileprivate func namedBtn(_ id: String) throws -> NSButton {
      try withAccessibilityTree { try #require(try accessibilityElement(id) as? NSButton) }
    }
  }

  @MainActor @Suite("Tabs strip, overview, new tab, split & side chat", .serialized)
  struct TabsStripAndDragTests {
    private static let stripY: CGFloat = 19
    private let spy = TabSpy()
    private func drag(
      _ state: TabsState, _ acts: TabActions, trk: Trk = Trk(), from start: CGPoint,
      through pts: [CGPoint], releases: Bool = true, check: (Win) throws -> Void = { _ in }
    ) throws {
      let (ctx, view) = (NativeViewContext().setting(\.tabDragTracker, trk), NativeStack(.vertical))
      view.append(TabStrip(state: state, actions: acts).makeView(in: ctx))
      view.append(
        TabSplitView(split: state.split, actions: acts) { _, _ in NSView() }.makeView(in: ctx),
        share: 1)
      try withWindow(view, width: 900, height: 300, resetSideEffects: false) { win in
        win.window.makeKey()
        try win.sendMouse(.leftMouseDown, start)
        for point in pts { try win.sendMouse(.leftMouseDragged, point) }
        if releases { try win.sendMouse(.leftMouseUp, pts.last ?? start) }
        try check(win)
      }
    }
    private func tabPt(_ idx: Int) -> CGPoint { pnt(4 + 224 * (CGFloat(idx) + 0.5), Self.stripY) }
    private func overviewHost(_ state: TabsState, _ target: TabSpy) -> TabOverviewPresentation {
      let vis = NativeValue<Bool>.local(true)
      return TabOverviewPresentation(
        isPresented: NativeValue(
          get: { vis.value },
          set: { show in
            if !show && vis.value { target.calls.append("dismissed") }
            vis.value = show
          }), state: state, actions: target.actions)
    }
    private func ovRow(_ id: String, in win: Win) throws -> NSView {
      try #require(
        win.allViews.first {
          $0.accessibilityIdentifier() == id && !$0.isHiddenOrHasHiddenAncestor
            && !$0.visibleRect.isEmpty
        })
    }

    @Test func arrangePanesAndStripDrags() async throws {
      for (closable, split) in [(false, false), (false, true), (true, false), (true, true)] {
        var (state, acts, applied, closed) = (
          Fix.pair, TabSpy().basicActions, [] as [String], nil as String?
        )
        (state.tabs[0].isClosable, state.selectedID) = (closable, "one")
        state.paneLayout =
          split
          ? .split(axis: .columns, ratio: 0.5, first: .pane("one"), second: .pane("two"))
          : .pane("one")
        (acts.close, acts.arrangePanes) = ({ closed = $0 }, { layout, _ in applied = layout.keys })
        try await withWindow(
          TabStripControls(state: state, actions: acts).makeView(), width: 680, height: 520
        ) { win in
          try win.click(win.tabButton("arrange-panes"))
          let opened = await win.waitUntil { win.window.attachedSheet != nil }
          let shown = try win.shownText(under: try #require(win.window.attachedSheet?.contentView))
          #expect(
            opened && shown.contains("Arrange Panes")
              && (win.arrBtn("arrange-move")?.title == "Move or Swap…") == split
              && (win.arrBtn("arrange-close-pane")?.title == "Close Tab") == closable)
          if split {
            try win.click(try #require(win.arrBtn("arrange-move")))
            try win.click(
              try #require(
                win.drawnViews.compactMap { $0 as? PanePreviewButton }.first { $0.key == "two" }))
            #expect(applied == ["two", "one"])
          }
          if closable {
            try win.click(try #require(win.arrBtn("arrange-close-pane")))
            #expect(await win.waitUntil { closed == "one" && win.window.attachedSheet == nil })
          }
        }
      }
      let (three, first, second) = (
        TabsState(tabs: ["one", "two", "three"].map { mkTab($0) }, selectedID: "one"), tabPt(0),
        tabPt(1)
      )
      try drag(
        three, spy.actions, from: first,
        through: [pnt(first.x + 10, first.y), pnt(first.x + 240, first.y)])
      let moved = spy.take()
      #expect(
        moved.contains("move one 1")
          && !moved.contains { $0.hasPrefix("new window") || $0.hasPrefix("show") })
      var bound = mkTab("two")
      bound.canMoveToNewWindow = false
      for (state, want) in [
        (three, ["new window two"]),
        (TabsState(tabs: [mkTab("one"), bound, mkTab("three")], selectedID: "one"), []),
      ] {
        try drag(
          state, spy.actions, from: second,
          through: [pnt(second.x, second.y + 10), pnt(450, second.y + 150)])
        #expect(spy.take() == want)
      }
      let (edgeTrk, dropPt) = (Trk(), pnt(850, second.y + 150))
      try drag(
        three, spy.actions, trk: edgeTrk, from: second,
        through: [pnt(second.x, second.y + 10), dropPt], releases: false
      ) {
        #expect(edgeTrk.draggedID == "two" && edgeTrk.target == .trailing)
        try $0.sendMouse(.leftMouseUp, dropPt)
      }
      #expect(spy.take() == ["show two trailing"] && edgeTrk.draggedID == nil)
      let side = TabsState(
        tabs: [mkTab("one", pane: .leading), mkTab("two", pane: .trailing)], selectedID: "one",
        split: splitSt("one", "two"))
      for pinned in [false, true] {
        var (trk, state) = (Trk(), side)
        state.tabs[0].isPinned = pinned
        let start = pnt(pinned ? Theme.Spacing.small + TabMetrics.pinnedWidth / 2 : 60, Self.stripY)
        try drag(
          state, spy.actions, trk: trk, from: start,
          through: [pnt(start.x + 10, Self.stripY), pnt(600, Self.stripY)], releases: false
        ) {
          #expect(trk.target == .trailing)
          try $0.sendMouse(.leftMouseUp, pnt(600, Self.stripY))
        }
        #expect(spy.take() == ["show one trailing"] && trk.target == nil)
      }
      var splitActs = spy.actions
      splitActs.moveToNewWindow = nil
      for (start, drop, want) in [
        (pnt(60, Self.stripY), pnt(480, 200), "show one trailing"),
        (pnt(520, Self.stripY), pnt(420, 200), "show two leading"),
        (pnt(60, Self.stripY), pnt(300, 200), ""),
      ] {
        let trk = Trk()
        try drag(
          side, splitActs, trk: trk, from: start, through: [pnt(start.x, start.y + 10), drop],
          releases: want.isEmpty
        ) {
          if !want.isEmpty {
            #expect(trk.target != nil)
            try $0.sendMouse(.leftMouseUp, drop)
          }
        }
        #expect(spy.take() == (want.isEmpty ? [] : [want]))
      }
    }

    @Test func stripButtonsSectionsAndContextMenus() async throws {
      let splitSpy = TabSpy()
      func strip(_ tabs: [TabSt], _ sel: String, split: SplitS? = nil, acts: TabActions? = nil)
        -> NSView
      {
        TabStrip(
          state: TabsState(tabs: tabs, selectedID: sel, split: split), actions: acts ?? spy.actions
        ).makeView()
      }
      try await withSlot(
        TabStrip(state: Fix.pair, actions: spy.actions).makeView(), width: 800, height: 38
      ) { win in
        try await win.drive(
          .act {
            try $0.click(pnt(4 + 224 * 1.5, $0.host.bounds.midY))
            try $0.doubleClick(pnt(560, 19))
          }, .tCtl(1), spy.got(["select two", "new tab", "new tab"]),
          .exp(win.tabControlFrames.count == 3), .tCtl(0), .hov("two"),
          .exp(win.tabControlFrames.count == 4), .tCtl(1), spy.got(["close one", "close two"]),
          .show(strip([mkTab("one", close: false), mkTab("two", close: false)], "one")),
          .exp(win.tabControlFrames.count == 2), .hov("two"), .exp(win.tabControlFrames.count == 2),
          .show(strip([mkTab("pinned", pin: true), mkTab("one")], "pinned")), .not("Pinned"),
          .exp(win.tabControlFrames.count == 2),
          .show(
            strip(
              [mkTab("one", pane: .leading), mkTab("two", pane: .trailing)], "two",
              split: splitSt("one", "two", .trailing), acts: splitSpy.actions)), .has("One", "Two"),
          .exp(win.tabControlFrames.count == 3), .tCtl(0), splitSpy.got(["close two"]),
          .act { $0.window.setContentSize(NSSize(width: 320, height: 40)) })
        @MainActor func showMenu(
          _ item: TabSt, acts: TabActions? = nil, right: Bool = true, split: Bool = false,
          panes: [TabSt] = []
        ) throws -> NSMenu {
          win.show(
            TabStripSection(
              tabs: right ? [item, mkTab("neighbor")] : [item], numberedPanes: panes,
              activeID: item.id, isFocused: true, isSplit: split, isInTitlebar: false,
              actions: acts ?? spy.actions, drag: nil, dragChanged: { _, _, _, _ in },
              dragEnded: { _, _ in }, moveDroppedTab: { _, _ in false }
            ).makeView())
          return try #require(try win.contextMenu(at: pnt(item.isPinned ? 20 : 60, 20)))
        }
        var tab = mkTab("one")
        (tab.canRenameSession, tab.link) = (true, URL(string: "https://example.test/one"))
        let menu = try showMenu(tab)
        for (title, call) in [
          ("Pin Tab", "pin one true"), ("Duplicate Tab", "duplicate one"),
          ("Rename Session\u{2026}", "rename one"), ("Move Tab to New Window", "new window one"),
          ("Open in Split View", "show one trailing"), ("Close Tab", "close one"),
          ("Close Other Tabs", "close others one"), ("Close Tabs to the Right", "close right one"),
        ] {
          try win.choose(title, in: menu)
          #expect(spy.take() == [call], "\(title)")
        }
        try win.choose("Copy Link", in: menu)
        let copied = copiedText()
        let numbered: [TabSt] = ["chat", "shell", "docs"].enumerated().map { idx, id in
          var item = mkTab(id)
          item.paneNumber = idx + 1
          return item
        }
        for (src, act) in [(numbered[1], "Swap with Pane"), (mkTab("background"), "Show in Pane")] {
          var (acts, dest) = (TabSpy().actions, [] as [String])
          acts.showTabInPane = { dest = [$0, $1] }
          let root = try showMenu(src, acts: acts, panes: numbered)
          let tgts = try #require(root.item(named: act)?.submenu)
          try win.choose("Pane 3 · Docs", in: tgts)
          #expect(
            root.item(named: "Open in Split View") == nil
              && tgts.item(named: "Pane 1 · Chat") != nil
              && (tgts.item(named: "Pane 2 · Shell") == nil) == (src.id == "shell")
              && dest == [src.id, "docs"])
        }
        try win.choose("Unpin Tab", in: try showMenu(mkTab("one", pin: true)))
        try win.choose(
          "Move to Right Pane", in: try showMenu(mkTab("one", pane: .leading), split: true))
        let disMenu = try showMenu(mkTab("one", close: false), right: false)
        #expect(
          copied == "https://example.test/one"
            && spy.take() == ["pin one false", "show one trailing"]
            && disMenu.item(named: "Close Tab")?.isEnabled == false
            && disMenu.item(named: "Close Tabs to the Right")?.isEnabled == false
            && disMenu.item(named: "Close Other Tabs")?.isEnabled == true)
      }
    }

    @Test func overviewActionsKeysSearchAndLiveUpdate() async throws {
      let slot = ViewSlot(NSView())
      try await withWindow(slot, width: 600, height: 600) { win in
        for (state, rowID, want): (TabsState, String, [String]) in [
          (Fix.pair, "tab-overview-row-two", ["select two", "dismissed"]),
          (TabsState(tabs: []), "tab-overview-new", ["new tab", "dismissed"]),
          (
            TabsState(tabs: [mkTab("one")], selectedID: "one", recentlyClosed: [mkTab("gone")]),
            "tab-overview-reopen", ["reopen", "dismissed"]
          ), (Fix.pair, "tab-overview-done", ["dismissed"]),
        ] {
          slot.show(overviewHost(state, spy).makeView(), on: win)
          if state.tabs.isEmpty { try win.expectShows("No Tabs") }
          try win.click(ovRow(rowID, in: win))
          #expect(spy.take() == want)
        }
        slot.show(TabOverviewSheet(state: Fix.pair, actions: spy.actions) {}.makeView(), on: win)
        try win.choose(
          "Close Other Tabs",
          in: try #require(try win.contextMenu(of: ovRow("tab-overview-row-one", in: win))))
        #expect(spy.take() == ["close others one"])
        for (code, chars): (UInt16, String) in [(36, "\r"), (53, "\u{1B}")] {
          slot.show(overviewHost(Fix.pair, spy).makeView(), on: win)
          try await win.drive(
            .evn { $0.window.attachedSheet != nil },
            .act { try $0.press(keyCode: code, characters: chars) }, .slp(0.2),
            spy.got(["dismissed"]), .exp(win.window.attachedSheet == nil))
        }
        var (sub, old, newTab) = (mkTab("two"), mkTab("one"), mkTab("two"))
        (sub.subtitle, old.subtitle, newTab.subtitle) = ("main branch", "needle", "needle")
        slot.show(
          overviewHost(TabsState(tabs: [mkTab("one"), sub, mkTab("three")]), spy).makeView(),
          on: win)
        let (field, col) = (try win.firstSearch(), try win.first(NSCollectionView.self))
        let visRows = { Set(col.visibleItems().compactMap { ($0 as? MacOverviewItem)?.rowID }) }
        try win.click(field)
        try win.type("TWO")
        let twoRes = visRows()
        for _ in 0..<3 { try win.press(keyCode: 51, characters: "\u{7F}") }
        try win.type("BRANCH")
        let branchRes = visRows()
        let next = TabSpy()
        slot.show(overviewHost(TabsState(tabs: [old]), spy).makeView(), on: win)
        let live = try win.firstSearch()
        try win.click(live)
        try win.type("needle")
        old.subtitle = "updated"
        overviewHost(TabsState(tabs: [old, newTab]), next).update(
          try #require(slot.content), in: .init())
        win.settle()
        try win.click(ovRow("tab-overview-row-two", in: win))
        #expect(
          twoRes == [.tab("two"), .newTab] && branchRes == [.tab("two"), .newTab]
            && live.stringValue == "needle" && next.calls.contains("select two")
            && spy.calls.isEmpty)
      }
    }

    @Test func newTabPageFlow() throws {
      let (spy, defs) = (TabSpy(), try makeScratchDefaults("tabs"))
      func makePage(_ state: NTState, _ acts: NewTabPageActions) -> NSView {
        NewTabPage(state: state, actions: acts).makeView(
          in: NativeViewContext().setting(\.settingsDefaults, defs))
      }
      func termCtrls(_ win: Win) throws -> (name: NSPopUpButton, card: CGRect) {
        let name = try win.firstPopUp()
        let frm = name.convert(name.bounds, to: win.host)
        return (
          name,
          try #require(win.launchFrms.first { $0.contains(frm.center) && $0.width > frm.width * 2 })
        )
      }
      var acts = spy.newTabActions
      acts.openPullRequests = { spy.calls.append("pull requests") }
      try withSlot(
        makePage(NTState(sessionTitle: "Fix the build", canOpenBrowser: true), acts), width: 800,
        height: 700
      ) { win in
        let hdrOK = win.showsText("Opens in Fix the build") && win.launchFrms.count == 5
        for frm in win.launchFrms { try win.pressLaunch(frm) }
        let allCalls = spy.take()
        let focused = win.window.makeFirstResponder(try win.namedBtn("newtab-terminal"))
        try win.press(keyCode: 49, characters: " ")
        let keyCall = spy.take()
        for (state, pageActs, txt, cnt) in [
          (
            NTState(canOpenBrowser: true), NewTabPageActions(),
            "Nothing in this session opens in a tab.", 0
          ),
          (
            NTState(terminals: .declared([])), spy.newTabActions,
            "This session's agent declares no terminals", 2
          ),
        ] {
          win.show(makePage(state, pageActs))
          #expect(win.showsText(txt) && win.launchFrms.count == cnt)
        }
        let declared = NTState(terminals: .declared(["zsh", "bash"]))
        win.show(makePage(declared, spy.newTabActions))
        let (name, card) = try termCtrls(win)
        let initTerm = name.titleOfSelectedItem
        try win.pressLaunch(card)
        try win.choose("bash", in: try #require(name.menu))
        try win.pressLaunch(card)
        let termCalls = spy.take()
        win.show(makePage(declared, spy.newTabActions))
        let keptTerm = try termCtrls(win).name.titleOfSelectedItem
        win.show(
          makePage(NTState(remoteBrowserProfiles: ["work", "default", "home"]), spy.newTabActions))
        try win.namedBtn("newtab-remote-browser").performClick(nil)
        let pMenu = try #require(try win.namedBtn("newtab-remote-browser-profiles").menu)
        try win.choose("home", in: pMenu)
        var (rec, recActs) = (0, NewTabPageActions())
        recActs.recoverRemoteBrowser = { rec += 1 }
        win.show(makePage(NTState(remoteBrowserIssue: .offline), recActs))
        let offOK = win.showsText(RemoteBrowserLaunchIssue.offline.detail)
        try win.namedBtn("newtab-remote-browser").performClick(nil)
        #expect(
          hdrOK
            && allCalls == [
              "side chat", "terminal -", "pull requests", "browser", "remote default",
            ] && focused && keyCall == ["terminal -"] && initTerm == "zsh"
            && defs.string(forKey: PreferredTerminal.key) == "bash"
            && termCalls == ["terminal zsh", "terminal bash"] && keptTerm == "bash"
            && pMenu.titles == ["work", "home"] && spy.take() == ["remote default", "remote home"]
            && offOK && rec == 1)
      }
    }

    @Test func splitViewVisibilityFocusAndDrops() async throws {
      func splitView(_ state: SplitS?, _ acts: TabActions, trk: Trk) -> NSView {
        TabSplitView(split: state, actions: acts) { pane, ctx in
          NSTextField(
            labelWithString:
              "\(pane.label) \(ctx.isTabContentHidden ? "hidden" : ctx.isActiveTabPane ? "active" : "idle")"
          )
        }.makeView(in: NativeViewContext().setting(\.tabDragTracker, trk))
      }
      func clickApp(_ win: Win, at point: CGPoint, right: Bool = false) throws {
        let loc = win.host.convert(point, to: nil)
        for type: NSEvent.EventType in right
          ? [.rightMouseDown, .rightMouseUp] : [.leftMouseDown, .leftMouseUp]
        {
          let event = try win.mouseEvent(type, location: loc)
          if event.window == nil && win.window.windowNumber <= 0 {
            if type == .leftMouseDown || type == .rightMouseDown {
              for mon in win.views(PaneClickMonitor.self) {
                mon.handleMouseDown(at: loc, in: win.window)
              }
            }
          } else {
            NSApp.sendEvent(event)
          }
        }
        win.settle(0.02)
      }
      let (unsplitTrk, spy, trk) = (Trk(), TabSpy(), Trk())
      try await withSlot(splitView(nil, spy.actions, trk: unsplitTrk), width: 900, height: 400) {
        win in
        try await win.drive(.see(["Left active"], hidden: ["Right"]))
        let frm = unsplitTrk.contentFrame
        for (xPos, lbl) in [(frm.minX + 20, "Left Pane"), (frm.maxX - 20, "Right Pane")] {
          try await win.drive(
            .run { unsplitTrk.update(id: "one", pane: nil, location: pnt(xPos, frm.midY)) },
            .slp(0.02), .has(lbl))
        }
        try await win.drive(
          .show(splitView(splitSt("one", "two"), spy.actions, trk: trk)),
          .has("Left active", "Right idle"))
        let div = try #require(trk.dividerX)
        for (xPos, right) in [(200.0, false), (200.0, true), (450.5, false)] {
          try clickApp(win, at: pnt(xPos, 200), right: right)
        }
        let noFocus = spy.calls.isEmpty
        for right in [false, true] { try clickApp(win, at: pnt(700, 200), right: right) }
        let sFrm = trk.contentFrame
        for (delta, shown) in [(-10.0, false), (10.0, true)] {
          try await win.drive(
            .run { trk.update(id: "one", pane: .leading, location: pnt(div + delta, sFrm.midY)) },
            .slp(0.02), shown ? .has("Right Pane") : .not("Right Pane"))
        }
        #expect(
          trk.isSplit && abs(div - 450) < 2 && noFocus
            && spy.take() == ["focus trailing", "focus trailing"])
      }
    }

    @Test func sideChatPagesAndPending() async throws {
      var opened = 0
      func pendingView(
        starting: Bool = false, fail: String? = nil, asked: String? = nil, late: Bool = false,
        calls: @escaping @MainActor (String) -> Void = { _ in }
      ) -> NSView {
        let draft = NativeValue<String>.local("")
        return PendingSideChatView(
          draft: draft, parent: CreatingSession(id: "p", title: "Parent"), isStarting: starting,
          failure: fail, asked: asked, isLate: late, send: { calls("send \(draft.value)") },
          dismissFailure: { calls("dismiss") }, openParent: { calls("open \($0)") }
        ).makeView()
      }
      try await withSlot(width: 600, height: 500) { win in
        for (phase, expected, clicks) in [
          (.loading, ["Loading the side chat\u{2026}"], false),
          (.unavailable, ["Side Chat Unavailable"], true),
          (
            .loaded(question: "Why?", answer: "Because."), ["From Parent", "Why?", "Because."], true
          ), (.loaded(question: "Why?", answer: nil), ["No answer yet."], false),
        ] as [(SideChatTabState.Phase, [String], Bool)] {
          try await win.drive(
            .show(
              SideChatTabView(
                state: SideChatTabState(phase: phase, sessionTitle: "Parent"),
                openConversation: { opened += 1 }
              ).makeView()), .act { try $0.expectShows(all: expected) },
            clicks ? .ctl(0) : .act { _ in })
        }
        #expect(opened == 2)
        for (starting, asked, txt, clicksPar, want): (Bool, String?, String, Bool, [String]) in [
          (false, nil, "hello", true, ["open p", "send hello"]),
          (true, "Why is it slow?", "again", false, []),
        ] {
          var calls: [String] = []
          try await win.drive(
            .show(pendingView(starting: starting, asked: asked) { calls.append($0) }),
            .has(starting ? "Starting the side chat\u{2026}" : SideChatCopy.title),
            .act { if let asked { try $0.expectShows(asked) } },
            clicksPar ? .hit("sidechat-open-parent") : .act { _ in },
            .act { try $0.click(try #require($0.textView)) }, .type(txt), .ret, .exp(calls == want))
        }
        try await win.drive(
          .show(pendingView(starting: true, asked: "Why?", late: true)),
          .has(SideChatCopy.stillStarting), .show(pendingView(fail: "No server")), .has("No server")
        )
      }
    }
  }
#endif
