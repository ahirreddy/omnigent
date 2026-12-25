import CoreGraphics
import Foundation
import Observation
import OmnigentPlatform
import Testing

@testable import OmnigentUIComponents
@testable import OmnigentUITestSupport

#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
#elseif os(iOS)
  import UIKit
#endif
typealias Trk = TabDragTracker
typealias TabSt = TabItemState
typealias Lay = PaneLayout
typealias SplitS = TabSplitState
typealias SplitL = TabSplitLayout
func splitSt(_ lead: String, _ trail: String, _ focus: TabPane = .leading) -> SplitS {
  SplitS(leadingID: lead, trailingID: trail, focused: focus)
}
func mkTab(
  _ id: String, _ kind: TabKind = .chat, pin: Bool = false, close: Bool = true, pane: TabPane? = nil
) -> TabSt { TabFixture.tab(id, kind, isPinned: pin, isClosable: close, pane: pane) }
#if os(macOS)
  extension OffscreenWindow {
    func hasHiddenTab(_ name: String) -> Bool {
      views(NSTextField.self).contains { $0.stringValue == "\(name) hidden" && !$0.isVis }
    }
  }
  extension UIStep {
    static func tCtl(_ idxs: Int...) -> Self {
      Self { for idx in idxs { try $0.clickTabControl(at: idx) } }
    }
    static func hov(_ id: String) -> Self { Self { try $0.hoverTab(id) } }
  }
#endif
@Suite("Tabs logic, drag, layout, hit testing and arrangement preview") struct TabLogicAndDragTests
{
  @Test func splitLayoutDragRulesAndOverviewMoves() throws {
    let tree = Lay<String>.pane("left").splitting("left", with: "upper", axis: .columns).splitting(
      "upper", with: "lower", axis: .rows)
    let size = dim(800, 600)
    for (pt, edge) in [
      (pos(405, 450), TabPaneEdge.left), (pos(795, 450), .right), (pos(600, 305), .above),
      (pos(600, 595), .below),
    ] {
      let hit = try req(TabTileDrop.find(in: tree, size: size, at: pt))
      chk(hit.id == "lower", hit.edge == edge, hit.preview.contains(pt), !hit.isCenter)
    }
    let swap = try req(TabTileDrop.find(in: tree, size: size, at: pos(600, 450)))
    let chain4 = (1..<4).reduce(Lay<Int>.pane(0)) { $0.splitting($1 - 1, with: $1, axis: .rows) }
    let arrOK = PaneArrangement.allCases.allSatisfy { pre in
      let arr = chain4.arranged(pre)
      let frms = arr.geometry(in: box(0, 0, 600, 600)).panes
      return arr.isValid && arr.keys == [0, 1, 2, 3]
        && (pre != .grid || frms.allSatisfy { $0.frame.size == dim(300, 300) })
    }
    let (bnds, lay, trk) = (box(20, 10, 1_001, 600), SplitL(width: 1_001, fraction: 0.4), Trk())
    trk.contentFrame = box(100, 100, 1_000, 600)
    trk.update(id: "a", pane: nil, location: pos(150, 300))
    let leadHit = trk.target == .leading
    (trk.isSplit, trk.dividerX) = (true, 400)
    trk.update(id: "a", pane: .leading, location: pos(410, 300), section: nil)
    let trailHit = trk.target == .trailing
    trk.end()
    var (chat, shell, left) = (mkTab("chat"), mkTab("zsh", .terminal), mkTab("a"))
    var right = TabSt(id: "b", kind: .browser, title: "B", subtitle: "Docs")
    (chat.groupID, chat.leadsGroup, shell.groupID) = ("s1", true, "s1")
    (left.pane, left.paneNumber, right.pane, right.paneNumber) = (.leading, 1, .trailing, 2)
    let state = TabsState(
      tabs: [right, left], selectedID: "a",
      paneLayout: .split(axis: .rows, ratio: 0.5, first: .pane("a"), second: .pane("b")))
    let (wid, step) = (CGFloat(100), CGFloat(100) + TabMetrics.spacing)
    let group = ["a", "b", "c"].map { mkTab($0) }
    let tabs = ["a", "b", "c", "d"].map { mkTab($0) }
    func flw(
      _ drag: inout TabDrag, _ across: CGFloat, _ down: CGFloat = 0, tab: String = "b",
      in list: [TabSt] = [], trk: Trk? = nil, close: Bool = true
    ) -> String? {
      let shown = list.isEmpty ? group : list
      var dragged = shown.first { $0.id == tab } ?? mkTab(tab)
      dragged.isClosable = close
      return drag.follow(
        .init(translation: dim(across, down), location: pos(500 + across, 100 + down)),
        tab: dragged, group: shown, widthOf: { _ in wid },
        drops: .init(tracker: trk, canShowInPane: true, canTear: true))
    }
    var (fwd, back, tear, fixed) = (
      TabDrag(id: "b"), TabDrag(id: "b"), TabDrag(id: "b"), TabDrag(id: "b")
    )
    _ = flw(&fixed, 0, 200, close: false)
    chk(
      TabTileDrop.find(in: tree, size: size, at: pos(-1, 0)) == nil, swap.id == "lower",
      swap.isCenter, arrOK, tree.pane(at: pos(600, 450), in: box(0, 0, 800, 600))?.key == "lower",
      !SplitS.fits(width: 600), SplitS.fits(width: 641),
      lay.frame(of: .leading, in: bnds) == box(20, 10, 400, 600),
      lay.pane(at: 399.5) == .leading, lay.pane(at: 400.5) == nil, lay.pane(at: 401) == .trailing,
      SplitS.clamp(.nan) == 0.5, SplitL.fraction(at: 10, width: 1_000) == 0.32, leadHit, trailHit,
      trk.draggedID == nil, TabDropPayload.tabID(in: TabDropPayload.text(for: "a1")) == "a1",
      !TabStrip.canSwap(shell, with: chat, forward: false),
      TabStrip.canSwap(chat, with: shell, forward: true),
      state.numberedPanes.map(\.id) == ["a", "b"],
      TabOverviewSheet.detail(right) == "Pane 2 · Docs", flw(&fwd, step / 2 + 1) == "c",
      flw(&back, -(step / 2 + 1)) == "a",
      flw(&tear, 500, TabDrag.tearDistance + 1) == nil && tear.isTearing, !fixed.isTearing,
      TabDragRelease(
        target: .leading, isTearing: true, canShowInPane: true, isSplit: true, pane: .trailing,
        isOverOtherSection: true) == .show(.leading),
      TabDragRelease(
        target: nil, isTearing: true, canShowInPane: true, isSplit: true, pane: .leading,
        isOverOtherSection: false) == .newWindow,
      TabOverviewSheet.move(
        from: IndexSet(integer: 0), to: 2, visible: tabs.filter { ["b", "d"].contains($0.id) },
        in: tabs
      ).map { "\($0.id) \($0.index)" } == "b 3")
  }
  @MainActor @Test func paneArrangementPreviewRetainedTargets() throws {
    #if os(iOS)
      let tap = PaneTapRecognizer()
      chk(
        !tap.cancelsTouchesInView, tap.numberOfTapsRequired == 1,
        tap.delegate?.gestureRecognizer?(
          tap, shouldRecognizeSimultaneouslyWith: UIPanGestureRecognizer()) == true)
    #endif
    struct Move: Equatable { let (source, target, edge): (String, String, TabPaneEdge?) }
    let tree = Lay<String>.pane("a").splitting("a", with: "b", axis: .columns)
    let view = PanePreviewView(frame: box(0, 0, 400, 200))
    var (sel, moves) = ([] as [String], [] as [Move])
    func show(_ lay: Lay<String>, _ focus: String, _ rev: String) {
      view.show(
        PaneArrangementPreview(
          layout: lay, focused: focus, title: { "\($0) \(rev)" },
          select: { sel.append("\($0) \(rev)") },
          move: { moves.append(Move(source: $0, target: $1, edge: $2)) }), in: Ctx())
    }
    show(tree, "a", "old")
    let orig = try req(view.buttons["b"])
    show(tree.arranged(.rows), "b", "new")
    let kept1 = view.buttons["b"] === orig
    #if os(macOS)
      let pressOn = orig.axPress()
    #else
      view.activate("b")
      let pressOn = true
    #endif
    view.drag("a", to: pos(200, 150), commit: false)
    let previewOK =
      sel == ["b new"] && moves.isEmpty && view.highlightedRegion == box(0, 100, 400, 100)
    view.drag("a", to: pos(200, 150), commit: true)
    view.drag("a", to: pos(5, 150), commit: true)
    show(.pane("b"), "b", "single")
    chk(
      kept1, pressOn, previewOK, view.highlightedRegion == nil,
      moves == [
        Move(source: "a", target: "b", edge: nil), Move(source: "a", target: "b", edge: .left),
      ], view.buttons.count == 1, view.buttons["b"] === orig)
  }
}
#if os(macOS)
  @MainActor @Suite("Kept-alive tabs and split persistence", .serialized) struct KeptAliveTabsTests
  {
    private struct Tab: Identifiable { let id: String }
    private final class Probe {
      var views: [String: NSView] = [:]
      var (isActive, isHidden): ([String: Bool], [String: Bool]) = ([:], [:])
      var widths: [String: LayoutWidth] = [:]
      var (builds, renders): ([String: Int], [String: Int]) = ([:], [:])
      var frames: [String: CGRect] { views.compactMapValues { unsafe $0.superview?.frame } }
      var sizes: [String: CGSize] { views.compactMapValues { unsafe $0.superview?.frame.size } }
      func rec(_ tab: Tab, _ env: Ctx) {
        (isActive[tab.id], isHidden[tab.id], widths[tab.id], renders[tab.id]) = (
          env.isActiveTabPane, env.isTabContentHidden, env.layoutWidth,
          renders[tab.id, default: 0] + 1
        )
      }
      func make(_ tab: Tab, _ env: Ctx) -> NSView {
        rec(tab, env)
        builds[tab.id, default: 0] += 1
        let view = NSView()
        views[tab.id] = view
        return view
      }
    }
    @Observable fileprivate final class SwitchState {
      var (shown, label, split): (String, String, SplitS?) = ("a", "first", nil)
    }
    init() { Side.reset() }
    private func layOut(_ view: NSView, at size: CGSize) {
      view.frame = CGRect(origin: .zero, size: size)
      _ = (view.layoutSubtreeIfNeeded(), RunLoop.main.run(until: Date().addingTimeInterval(0.05)))
    }
    private func upd(
      _ model: KeptAliveTabs<Tab>, on view: NSView, at size: CGSize, in env: Ctx = .init()
    ) { _ = (model.update(view, in: env), layOut(view, at: size)) }
    private func placed(
      _ map: KeyValuePairs<String, KeptTabPlace>, frac: Double = 0.4, probe: Probe
    ) -> KeptAliveTabs<Tab> {
      let byID = Dictionary(uniqueKeysWithValues: map.map { ($0.key, $0.value) })
      return KeptAliveTabs(
        map.map { Tab(id: $0.key) }, fraction: frac, hinge: nil, place: { byID[$0.id] ?? .hidden },
        updateContent: { _, tab, env in probe.rec(tab, env) }, content: { probe.make($0, $1) })
    }
    @Test func standaloneSizingSplitPanesAndMixedAxes() throws {
      _ = NSApplication.shared
      let (col, res, narrow) = (dim(800, 600), dim(700, 500), dim(500, 600))
      var owners: [Bool] = []
      for winHosts in [false, true] {
        let view = KeptAliveTabs([Tab(id: "shown")], shownID: "shown") { _, env in
          also({ owners.append(env.hostsConversationToolbar) }, NSView())
        }.makeView(in: ctx(\.hostsSessionChrome, winHosts))
        layOut(view, at: col)
      }
      let (deferP, holdP, widP, cmpCtx) = (Probe(), Probe(), Probe(), ctx(\.layoutWidth, .compact))
      func mkT(_ ids: [String], _ shown: String, _ probe: Probe, rec: Bool = false)
        -> KeptAliveTabs<Tab>
      {
        KeptAliveTabs(
          ids.map(Tab.init(id:)), shownID: shown,
          updateContent: rec ? { _, tab, env in probe.rec(tab, env) } : { _, _, _ in },
          content: { probe.make($0, $1) })
      }
      let deferV = mkT(["hidden", "shown"], "shown", deferP).makeView()
      layOut(deferV, at: UnmeasuredMinimum.column)
      let deferred = deferP.sizes.isEmpty
      layOut(deferV, at: col)
      let holdV = mkT(["held", "other"], "held", holdP).makeView()
      let widV = mkT(["a", "b"], "a", widP, rec: true).makeView()
      layOut(holdV, at: col)
      upd(mkT(["held", "other"], "other", holdP), on: holdV, at: res)
      let heldSize = holdP.views["held"]?.frame.size
      upd(mkT(["held", "other"], "held", holdP), on: holdV, at: res)
      _ = (layOut(widV, at: col), upd(mkT(["a", "b"], "b", widP, rec: true), on: widV, at: col))
      widP.renders = [:]
      upd(mkT(["a", "b"], "b", widP, rec: true), on: widV, at: narrow, in: cmpCtx)
      let (midW, midR) = (widP.widths, widP.renders)
      upd(mkT(["a", "b"], "a", widP, rec: true), on: widV, at: narrow, in: cmpCtx)
      let (splitCol, probe) = (dim(1_001, 600), Probe())
      let (bnds, panes) = (
        CGRect(origin: .zero, size: splitCol), SplitL(width: splitCol.width, fraction: 0.4)
      )
      let view = placed(["one": .whole, "two": .hidden, "three": .hidden], probe: probe).makeView()
      func put(_ map: KeyValuePairs<String, KeptTabPlace>, frac: Double = 0.4) {
        upd(placed(map, frac: frac, probe: probe), on: view, at: splitCol)
      }
      layOut(view, at: splitCol)
      put([
        "one": .pane(.leading, isFocused: true), "two": .pane(.trailing, isFocused: false),
        "three": .hidden,
      ])
      let leadOK =
        probe.frames["one"] == panes.frame(of: .leading, in: bnds)
        && probe.frames["two"] == panes.frame(of: .trailing, in: bnds)
        && probe.isActive == ["one": true, "two": false, "three": false]
        && probe.isHidden == ["one": false, "two": false, "three": true]
      put(["one": .hidden, "two": .whole, "three": .hidden])
      let (mProbe, items, mSize) = (
        Probe(), ["left", "top", "bottom", "parked"].map(Tab.init(id:)), dim(1000, 600)
      )
      let tree = Lay<String>.pane("left").splitting("left", with: "top", axis: .columns).splitting(
        "top", with: "bottom", axis: .rows)
      func splitWs(_ lay: Lay<String>, _ focus: String) -> TabSplitView<Tab> {
        TabSplitView(
          items, shownID: focus, split: nil, layout: lay, actions: TabActions(),
          updateContent: { _, tab, env in mProbe.rec(tab, env) }, content: { mProbe.make($0, $1) })
      }
      let mView = splitWs(tree, "bottom").makeView()
      layOut(mView, at: mSize)
      let botOK =
        mProbe.frames["bottom"] == box(500, 300, 500, 300) && mProbe.isActive["bottom"] == true
        && mProbe.isHidden["parked"] == true
      splitWs(
        try req(tree.removing("left")).splitting("top", with: "left", axis: .rows, before: true),
        "left"
      ).update(mView, in: .init())
      layOut(mView, at: mSize)
      chk(
        owners == [true, false], deferred, deferP.sizes["shown"] == col, heldSize == col,
        holdP.views["held"]?.frame.size == res, midW == ["a": .regular, "b": .compact],
        midR == ["b": 1], widP.widths == ["a": .compact, "b": .compact], leadOK,
        probe.frames["two"] == bnds, probe.builds == ["one": 1, "two": 1, "three": 1], botOK,
        mProbe.frames["left"] == box(0, 0, 1000, 150),
        mProbe.builds == ["left": 1, "top": 1, "bottom": 1, "parked": 1])
    }
    @Test func switchingPauseAndSplitFallback() async throws {
      let (items, state, rState, hosted) = (
        ["a", "b"].map(Tab.init(id:)), SwitchState(), SwitchState(), ["a": NSView(), "b": NSView()]
      )
      let hostSlot = ObservedSlot { slot in
        let model = KeptAliveTabs(items, shownID: state.shown) { tab, _ in
          let stack = NativeStack(.vertical, views: [lbl("Tab \(tab.id)")])
          if let view = hosted[tab.id] { stack.append(view, share: 1) }
          return stack
        }
        slot.mount({ model.makeView(in: .init()) }, { model.update($0, in: .init()) })
      }
      var (cnts, lbls, pauses) = (
        [:] as [String: Int], [:] as [String: String], [:] as [String: Int]
      )
      let renderSlot = ObservedSlot { slot in
        let text = rState.label
        @MainActor func render(_ tab: Tab) -> String {
          (cnts[tab.id, default: 0], lbls[tab.id]) = (cnts[tab.id, default: 0] + 1, text)
          return text
        }
        let model = KeptAliveTabs(
          items, shownID: rState.shown,
          updateContent: { view, tab, env in
            guard !env.isTabContentHidden else {
              pauses[tab.id, default: 0] += 1
              return
            }
            (view as? NSTextField)?.stringValue = render(tab)
          }, content: { tab, _ in lbl(render(tab)) })
        slot.mount({ model.makeView(in: .init()) }, { model.update($0, in: .init()) })
      }
      func makeSplitSlot(_ st: SwitchState, _ builds: Val<[String: Int]>, trk: Trk = Trk())
        -> NSView
      {
        let env = ctx(\.tabDragTracker, trk)
        func report(_ tab: Tab, _ env: Ctx) -> String {
          "\(tab.id) \(env.isTabContentHidden ? "hidden" : env.isActiveTabPane ? "active" : "idle")"
        }
        return ObservedSlot { slot in
          let model = TabSplitView(
            ["one", "two", "three"].map(Tab.init(id:)), shownID: st.shown, split: st.split,
            actions: TabActions(),
            updateContent: { ($0 as? NSTextField)?.stringValue = report($1, $2) },
            content: { tab, env in
              builds.value[tab.id, default: 0] += 1
              return lbl(report(tab, env))
            })
          slot.mount({ model.makeView(in: env) }, { model.update($0, in: env) })
        }
      }
      let (spState, spBuilds, nState, nTrk) = (
        SwitchState(), Val<[String: Int]>([:]), SwitchState(), Trk()
      )
      (spState.shown, nState.shown, nState.split, nTrk.dividerX) = (
        "one", "two", splitSt("one", "two", .trailing), 300
      )
      try await withSlot(hostSlot, width: 900, height: 400) { win in
        await win.settleTasks()
        let beforeIDs = Set(win.allViews.map(ObjectIdentifier.init))
        try await win.drive(
          .run { state.shown = "b" }, .wait,
          .exp(Set(win.allViews.map(ObjectIdentifier.init)) == beforeIDs), .showA(renderSlot),
          .exp(cnts == ["a": 1, "b": 1]), .run { (rState.label, rState.shown) = ("second", "b") },
          .wait, .exp(cnts == ["a": 1, "b": 2] && lbls == ["a": "first", "b": "second"]),
          .run { (rState.label, rState.shown) = ("third", "a") }, .wait,
          .exp(cnts == ["a": 2, "b": 2] && pauses == ["a": 1, "b": 1] && lbls["a"] == "third"),
          .show(makeSplitSlot(spState, spBuilds)), .has("one active"),
          .exp(win.hasHiddenTab("two")),
          .run { (spState.split, spState.shown) = (splitSt("one", "two", .leading), "one") }, .wait,
          .has("one active", "two idle"), .exp(win.hasHiddenTab("three")),
          .run { (spState.split, spState.shown) = (nil, "three") }, .wait, .has("three active"),
          .resz(500, 400), .show(makeSplitSlot(nState, Val([:]), trk: nTrk)), .has("two active"),
          .exp(
            spBuilds.value == ["one": 1, "two": 1, "three": 1] && win.hasHiddenTab("one")
              && !nTrk.isSplit && nTrk.dividerX == nil))
      }
    }
  }
#endif
