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
    fileprivate var launchFrms: [CGRect] {
      controlFrames(including: { ($0 as? NSButton)?.isEnabled == true })
    }
    fileprivate func pressLaunch(_ frm: CGRect) throws {
      let hit = unsafe host.hitTest(host.convert(frm.center, to: host.superview))
      _ = (try req(hit as? NSButton).performClick(nil), settle())
    }
    fileprivate func namedBtn(_ id: String) throws -> NSButton {
      try withAccessibilityTree { try req(accessibilityElement(id) as? NSButton) }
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
      let (env, view) = (ctx(\.tabDragTracker, trk), NativeStack(.vertical))
      view.append(TabStrip(state: state, actions: acts).makeView(in: env))
      view.append(
        TabSplitView(split: state.split, actions: acts) { _, _ in NSView() }.makeView(in: env),
        share: 1)
      try withWindow(view, width: 900, height: 300, resetSideEffects: false) { win in
        _ = (win.window.makeKey(), try win.sendMouse(.leftMouseDown, start))
        for point in pts { try win.sendMouse(.leftMouseDragged, point) }
        if releases { try win.sendMouse(.leftMouseUp, pts.last ?? start) }
        try check(win)
      }
    }
    private func tabPt(_ idx: Int) -> CGPoint { pos(4 + 224 * (CGFloat(idx) + 0.5), Self.stripY) }
    private func overviewHost(_ state: TabsState, _ target: TabSpy) -> TabOverviewPresentation {
      let vis = nval(true)
      return TabOverviewPresentation(
        isPresented: NativeValue(
          get: { vis.value },
          set: { show in
            if !show && vis.value { target.calls.append("dismissed") }
            vis.value = show
          }), state: state, actions: target.actions)
    }
    private func ovRow(_ id: String, in win: Win) throws -> NSView {
      try req(win.allViews.first { $0.axID == id && $0.isVis && !$0.visibleRect.isEmpty })
    }
    @Test func arrangePanesAndStripDrags() async throws {
      for (closable, split) in [(false, false), (true, true)] {
        var (state, acts) = (Fix.pair, TabSpy().basicActions)
        var (applied, closed) = ([] as [String], nil as String?)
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
          let opened = await win.waitUntil { win.sheet != nil }
          chk(
            opened, ((try? win.tabButton("arrange-move"))?.title == "Move or Swap…") == split,
            ((try? win.tabButton("arrange-close-pane"))?.title == "Close Tab") == closable)
          if split {
            try win.click(win.tabButton("arrange-move"))
            try win.click(
              req(win.drawnViews.compactMap { $0 as? PanePreviewButton }.first { $0.key == "two" }))
            chk(applied == ["two", "one"])
          }
          if closable {
            try win.click(win.tabButton("arrange-close-pane"))
            chk(await win.waitUntil { closed == "one" && win.sheet == nil })
          }
        }
      }
      let three = TabsState(tabs: ["one", "two", "three"].map { mkTab($0) }, selectedID: "one")
      let (first, second) = (tabPt(0), tabPt(1))
      try drag(
        three, spy.actions, from: first,
        through: [pos(first.x + 10, first.y), pos(first.x + 240, first.y)])
      let moved = spy.take()
      var bound = mkTab("two")
      bound.canMoveToNewWindow = false
      for (state, want) in [
        (three, ["new window two"]),
        (TabsState(tabs: [mkTab("one"), bound, mkTab("three")], selectedID: "one"), []),
      ] {
        try drag(
          state, spy.actions, from: second,
          through: [pos(second.x, second.y + 10), pos(450, second.y + 150)])
        chk(spy.take() == want)
      }
      let (edgeTrk, dropPt) = (Trk(), pos(850, second.y + 150))
      try drag(
        three, spy.actions, trk: edgeTrk, from: second,
        through: [pos(second.x, second.y + 10), dropPt], releases: false
      ) {
        chk(edgeTrk.draggedID == "two", edgeTrk.target == .trailing)
        try $0.sendMouse(.leftMouseUp, dropPt)
      }
      let edgeCalls = spy.take()
      let side = TabsState(
        tabs: [mkTab("one", pane: .leading), mkTab("two", pane: .trailing)], selectedID: "one",
        split: splitSt("one", "two"))
      let crossTrk = Trk()
      try drag(
        side, spy.actions, trk: crossTrk, from: pos(60, Self.stripY),
        through: [pos(70, Self.stripY), pos(600, Self.stripY)], releases: false
      ) {
        chk(crossTrk.target == .trailing)
        try $0.sendMouse(.leftMouseUp, pos(600, Self.stripY))
      }
      chk(
        moved.contains("move one 1"), edgeCalls == ["show two trailing"], edgeTrk.draggedID == nil,
        spy.take() == ["show one trailing"])
    }
    @Test func stripButtonsSectionsContextMenusAndOverview() async throws {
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
            try $0.click(pos(4 + 224 * 1.5, $0.host.bounds.midY))
            try $0.doubleClick(pos(560, 19))
          }, .tCtl(1), spy.got(["select two", "new tab", "new tab"]), .tCtl(0), .hov("two"),
          .tCtl(1), spy.got(["close one", "close two"]),
          .show(strip([mkTab("pinned", pin: true), mkTab("one")], "pinned")), .not("Pinned"),
          .show(
            strip(
              [mkTab("one", pane: .leading), mkTab("two", pane: .trailing)], "two",
              split: splitSt("one", "two", .trailing), acts: splitSpy.actions)), .has("One", "Two"),
          .tCtl(0), splitSpy.got(["close two"]))
        @MainActor func showMenu(
          _ item: TabSt, acts: TabActions? = nil, right: Bool = true, panes: [TabSt] = []
        ) throws -> NSMenu {
          win.show(
            TabStripSection(
              tabs: right ? [item, mkTab("neighbor")] : [item], numberedPanes: panes,
              activeID: item.id, isFocused: true, isSplit: false, isInTitlebar: false,
              actions: acts ?? spy.actions, drag: nil, dragChanged: { _, _, _, _ in },
              dragEnded: { _, _ in }, moveDroppedTab: { _, _ in false }
            ).makeView())
          return try req(win.contextMenu(at: pos(item.isPinned ? 20 : 60, 20)))
        }
        var tab = mkTab("one")
        (tab.canRenameSession, tab.link) = (true, URL(string: "https://example.test/one"))
        let menu = try showMenu(tab)
        for (title, call) in [
          ("Pin Tab", "pin one true"), ("Rename Session…", "rename one"),
          ("Open in Split View", "show one trailing"), ("Close Other Tabs", "close others one"),
        ] {
          try win.choose(title, in: menu)
          chk(spy.take() == [call])
        }
        try win.choose("Copy Link", in: menu)
        let copied = copiedText()
        let numbered: [TabSt] = ["chat", "shell", "docs"].enumerated().map { idx, id in
          var item = mkTab(id)
          item.paneNumber = idx + 1
          return item
        }
        var (pActs, dest) = (TabSpy().actions, [] as [String])
        pActs.showTabInPane = { dest = [$0, $1] }
        let root = try showMenu(numbered[1], acts: pActs, panes: numbered)
        try win.choose("Pane 3 · Docs", in: req(root.item(named: "Swap with Pane")?.submenu))
        let disMenu = try showMenu(mkTab("one", close: false), right: false)
        chk(
          copied == "https://example.test/one", dest == ["shell", "docs"],
          disMenu.item(named: "Close Tab")?.isEnabled == false,
          disMenu.item(named: "Close Tabs to the Right")?.isEnabled == false)
      }
      let slot = ViewSlot(NSView())
      try await withWindow(slot, width: 600, height: 600) { win in
        for (state, rowID, want): (TabsState, String, [String]) in [
          (Fix.pair, "tab-overview-row-two", ["select two", "dismissed"]),
          (TabsState(tabs: []), "tab-overview-new", ["new tab", "dismissed"]),
          (
            TabsState(tabs: [mkTab("one")], selectedID: "one", recentlyClosed: [mkTab("gone")]),
            "tab-overview-reopen", ["reopen", "dismissed"]
          ),
        ] {
          slot.show(overviewHost(state, spy).makeView(), on: win)
          try win.click(ovRow(rowID, in: win))
          chk(spy.take() == want)
        }
        slot.show(TabOverviewSheet(state: Fix.pair, actions: spy.actions) {}.makeView(), on: win)
        try win.choose(
          "Close Other Tabs", in: req(win.contextMenu(of: ovRow("tab-overview-row-one", in: win))))
        let ctxCalls = spy.take()
        slot.show(overviewHost(Fix.pair, spy).makeView(), on: win)
        try await win.drive(.evn { $0.sheet != nil }, .esc, .slp(0.2), spy.got(["dismissed"]))
        var (old, newTab) = (mkTab("one"), mkTab("two"))
        (old.subtitle, newTab.subtitle) = ("needle", "needle")
        let next = TabSpy()
        slot.show(overviewHost(TabsState(tabs: [old]), spy).makeView(), on: win)
        let live = try win.firstSearch()
        (_, old.subtitle) = ((try win.click(live), try win.type("needle")), "updated")
        overviewHost(TabsState(tabs: [old, newTab]), next).update(try req(slot.content), in: Ctx())
        _ = (win.settle(), try win.click(ovRow("tab-overview-row-two", in: win)))
        chk(
          ctxCalls == ["close others one"], live.stringValue == "needle",
          next.calls.contains("select two"))
      }
    }
    @Test func newTabSplitFocusAndSideChatPages() async throws {
      let (spy, defs) = (TabSpy(), try isolatedDefaults("tabs"))
      func makePage(_ state: NTState, _ acts: NewTabPageActions) -> NSView {
        NewTabPage(state: state, actions: acts).makeView(in: ctx(\.settingsDefaults, defs))
      }
      func termCtrls(_ win: Win) throws -> (name: NSPopUpButton, card: CGRect) {
        let name = try win.firstPopUp()
        let frm = name.frameIn(win.host)
        return (
          name,
          try req(win.launchFrms.first { $0.contains(frm.center) && $0.width > frm.width * 2 })
        )
      }
      var acts = spy.newTabActions
      acts.openPullRequests = { spy.calls.append("pull requests") }
      func splitView(_ state: SplitS?, _ acts: TabActions, trk: Trk) -> NSView {
        TabSplitView(split: state, actions: acts) { pane, env in
          lbl(
            "\(pane.label) \(env.isTabContentHidden ? "hidden" : env.isActiveTabPane ? "active" : "idle")"
          )
        }.makeView(in: ctx(\.tabDragTracker, trk))
      }
      let (unsplitTrk, trk) = (Trk(), Trk())
      try await withSlot(
        makePage(NTState(sessionTitle: "Fix the build", canOpenBrowser: true), acts), width: 900,
        height: 700
      ) { win in
        let hdrOK = win.hasText("Opens in Fix the build") && win.launchFrms.count == 5
        for frm in win.launchFrms { try win.pressLaunch(frm) }
        let allCalls = spy.take()
        let declared = NTState(terminals: .declared(["zsh", "bash"]))
        win.show(makePage(declared, spy.newTabActions))
        let (name, card) = try termCtrls(win)
        _ = (try win.choose("bash", in: req(name.menu)), try win.pressLaunch(card))
        let termCalls = spy.take()
        win.show(
          makePage(NTState(remoteBrowserProfiles: ["work", "default", "home"]), spy.newTabActions))
        try win.namedBtn("newtab-remote-browser").performClick(nil)
        try win.choose("home", in: req(win.namedBtn("newtab-remote-browser-profiles").menu))
        let profCalls = spy.take()
        var (rec, recActs) = (0, NewTabPageActions())
        recActs.recoverRemoteBrowser = { rec += 1 }
        win.show(makePage(NTState(remoteBrowserIssue: .offline), recActs))
        try win.namedBtn("newtab-remote-browser").performClick(nil)
        try await win.drive(
          .show(splitView(nil, spy.actions, trk: unsplitTrk)),
          .see(["Left active"], hidden: ["Right"]),
          .run {
            let frm = unsplitTrk.contentFrame
            unsplitTrk.update(id: "one", pane: nil, location: pos(frm.maxX - 20, frm.midY))
          }, .slp(0.02), .has("Right Pane"),
          .show(splitView(splitSt("one", "two"), spy.actions, trk: trk)),
          .has("Left active", "Right idle"))
        let loc = win.host.convert(pos(700, 200), to: nil)
        for type: NSEvent.EventType in [.leftMouseDown, .leftMouseUp] {
          let event = try win.mouseEvent(type, location: loc)
          if event.window == nil && win.window.windowNumber <= 0 {
            if type == .leftMouseDown {
              for mon in win.views(PaneClickMonitor.self) {
                mon.handleMouseDown(at: loc, in: win.window)
              }
            }
          } else {
            NSApp.sendEvent(event)
          }
        }
        win.settle(0.02)
        var (opened, calls) = (0, [] as [String])
        let draft = nval("")
        try await win.drive(
          .show(
            SideChatTabView(
              state: .init(
                phase: .loaded(question: "Why?", answer: "Because."), sessionTitle: "Parent"),
              openConversation: { opened += 1 }
            ).makeView()), .has("From Parent", "Why?", "Because."), .ctl(0),
          .show(
            PendingSideChatView(
              draft: draft, parent: CreatingSession(id: "p", title: "Parent"), isStarting: false,
              failure: nil, asked: nil, isLate: false,
              send: { calls.append("send \(draft.value)") },
              dismissFailure: {}, openParent: { calls.append("open \($0)") }
            ).makeView()), .hit("sidechat-open-parent"), .act { try $0.click(req($0.textView)) },
          .type("hello"), .ret,
          .show(
            PendingSideChatView(
              draft: nval(""), parent: CreatingSession(id: "p", title: "Parent"), isStarting: true,
              failure: "No server", asked: "Why?", isLate: true, send: {}, dismissFailure: {},
              openParent: { _ in }
            ).makeView()), .has(SideChatCopy.stillStarting, "No server"),
          .exp(
            hdrOK
              && allCalls == [
                "side chat", "terminal -", "pull requests", "browser", "remote default",
              ]
              && defs.string(forKey: PreferredTerminal.key) == "bash"
              && termCalls == ["terminal bash"] && profCalls == ["remote default", "remote home"]
              && rec == 1 && spy.take() == ["focus trailing"] && opened == 1
              && calls == ["open p", "send hello"]))
      }
    }
  }
#endif
