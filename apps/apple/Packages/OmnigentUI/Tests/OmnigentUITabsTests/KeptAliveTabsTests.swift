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

func pnt(_ xPos: CGFloat, _ yPos: CGFloat) -> CGPoint { CGPoint(x: xPos, y: yPos) }
func rect(_ xPos: CGFloat, _ yPos: CGFloat, _ wid: CGFloat, _ hgt: CGFloat) -> CGRect {
  CGRect(x: xPos, y: yPos, width: wid, height: hgt)
}
func splitSt(_ lead: String, _ trail: String, _ focus: TabPane = .leading) -> SplitS {
  SplitS(leadingID: lead, trailingID: trail, focused: focus)
}
func mkTab(
  _ id: String, _ kind: TabKind = .chat, pin: Bool = false, close: Bool = true, pane: TabPane? = nil
) -> TabSt { TabFixture.tab(id, kind, isPinned: pin, isClosable: close, pane: pane) }

#if os(macOS)
  typealias Win = OffscreenWindow<NSView>
  typealias VoidAct = @MainActor () throws -> Void

  extension OffscreenWindow {
    func hasHiddenTab(_ name: String) -> Bool {
      views(NSTextField.self).contains {
        $0.stringValue == "\(name) hidden" && $0.isHiddenOrHasHiddenAncestor
      }
    }
  }
  extension UIStep {
    static func run(_ act: @escaping VoidAct) -> Self { Self { _ in try act() } }
    static func tCtl(_ idxs: Int...) -> Self {
      Self { for idx in idxs { try $0.clickTabControl(at: idx) } }
    }
    static func hov(_ id: String) -> Self { Self { try $0.hoverTab(id) } }
  }
  extension TabSpy {
    func got(_ want: [String], loc: SourceLocation = #_sourceLocation) -> UIStep {
      .exp(self.take() == want, loc: loc)
    }
  }
#endif

@Suite("Tabs logic, drag, layout, hit testing and arrangement preview")
struct TabLogicAndDragTests {
  @Test func splitLayoutHitTestingAndTabStateRules() throws {
    let (tree, size) = (
      Lay<String>.pane("left").splitting("left", with: "upper", axis: .columns).splitting(
        "upper", with: "lower", axis: .rows), CGSize(width: 800, height: 600)
    )
    for (pos, edge) in [
      (pnt(405, 450), TabPaneEdge.left), (pnt(795, 450), .right), (pnt(600, 305), .above),
      (pnt(600, 595), .below),
    ] {
      let hit = try #require(TabTileDrop.find(in: tree, size: size, at: pos))
      #expect(hit.id == "lower" && hit.edge == edge && hit.preview.contains(pos) && !hit.isCenter)
    }
    let swap = try #require(TabTileDrop.find(in: tree, size: size, at: pnt(600, 450)))
    let arrOK = (1...10).allSatisfy { cnt in
      let chain = (1..<cnt).reduce(Lay<Int>.pane(0)) { $0.splitting($1 - 1, with: $1, axis: .rows) }
      return PaneArrangement.allCases.allSatisfy { pre in
        let arr = chain.arranged(pre)
        let frms = arr.geometry(in: rect(0, 0, 600, 600)).panes
        return arr.isValid && arr.keys == Array(0..<cnt)
          && (pre != .columns
            || frms.allSatisfy { abs($0.frame.width * CGFloat(cnt) - 600) < 0.001 })
          && (pre != .rows || frms.allSatisfy { abs($0.frame.height * CGFloat(cnt) - 600) < 0.001 })
          && (pre != .grid || cnt != 4
            || frms.allSatisfy { $0.frame.size == CGSize(width: 300, height: 300) })
      }
    }
    let (hitBnd, bnds) = (rect(17, 35, 809, 611), rect(20, 10, 1_001, 600))
    let (hitPanes, even, lay, trk) = (
      tree.geometry(in: hitBnd).panes, SplitL(width: 1_001, fraction: 0.5),
      SplitL(width: 1_001, fraction: 0.4), Trk()
    )
    trk.contentFrame = rect(100, 100, 1_000, 600)
    let unsplitOK = ([(150, .leading), (600, nil), (1_050, .trailing)] as [(CGFloat, TabPane?)])
      .allSatisfy {
        trk.update(id: "a", pane: nil, location: pnt($0.0, 300))
        return trk.target == $0.1
      }
    (trk.isSplit, trk.dividerX) = (true, 400)
    let splitOK =
      ([
        (.leading, 410, nil, .trailing), (.trailing, 410, nil, nil),
        (.trailing, 390, nil, .leading), (.trailing, nil, .leading, .leading),
      ] as [(TabPane, CGFloat?, TabPane?, TabPane?)]).allSatisfy {
        trk.update(id: "a", pane: $0.0, location: $0.1.map { pnt($0, 300) }, section: $0.2)
        return trk.target == $0.3
      }
    trk.end()
    var (chat, shell, left, right) = (
      mkTab("chat"), mkTab("zsh", .terminal), mkTab("a"),
      TabSt(id: "b", kind: .browser, title: "B", subtitle: "Docs")
    )
    (
      chat.groupID, chat.leadsGroup, shell.groupID, left.pane, left.paneNumber, right.pane,
      right.paneNumber
    ) = ("s1", true, "s1", .leading, 1, .trailing, 2)
    var state = TabsState(
      tabs: [right, left], selectedID: "a",
      paneLayout: .split(axis: .rows, ratio: 0.5, first: .pane("a"), second: .pane("b")))
    let numOK =
      state.numberedPanes.map(\.id) == ["a", "b"]
      && TabOverviewSheet.detail(right) == "Pane 2 · Docs"
    state.split = splitSt("a", "b")
    #expect(
      TabTileDrop.find(in: tree, size: size, at: pnt(-1, 0)) == nil && swap.id == "lower"
        && swap.isCenter && arrOK
        && hitPanes.allSatisfy { pane in
          [pane.frame.minX - 1, pane.frame.minX, pane.frame.midX, pane.frame.maxX].allSatisfy {
            xPos in
            [pane.frame.minY - 1, pane.frame.minY, pane.frame.midY, pane.frame.maxY].allSatisfy {
              yPos in
              tree.pane(at: pnt(xPos, yPos), in: hitBnd)
                == hitPanes.first { $0.frame.contains(pnt(xPos, yPos)) }
            }
          }
        } && tree.pane(at: .zero, in: .zero) == nil && even.leading == 500 && even.trailing == 500
        && even.gap == TabSplitMetrics.divider
        && SplitL(width: 1_001, fraction: 0.2).leading == SplitS.minimumPaneWidth
        && !SplitS.fits(width: 600) && SplitS.fits(width: 641)
        && lay.frame(of: .leading, in: bnds) == rect(20, 10, 400, 600)
        && lay.frame(of: .trailing, in: bnds) == rect(421, 10, 600, 600)
        && lay.pane(at: 399.5) == .leading && lay.pane(at: 400.5) == nil
        && lay.pane(at: 401) == .trailing && SplitS.clamp(.nan) == 0.5
        && SplitS(leadingID: "a", trailingID: "b", fraction: 2).fraction == 0.8
        && [500, 10, 990].map { SplitL.fraction(at: CGFloat($0), width: 1_000) } == [
          0.5, 0.32, 0.68,
        ] && unsplitOK && splitOK && trk.draggedID == nil && trk.target == nil
        && TabDropPayload.tabID(in: TabDropPayload.text(for: "a1")) == "a1"
        && TabDropPayload.tabID(in: "a1") == nil
        && !TabStrip.canSwap(shell, with: chat, forward: false)
        && TabStrip.canSwap(chat, with: shell, forward: true) && numOK
        && state.tabs(in: .leading).map(\.id) == ["a"]
        && state.tabs(in: .trailing).map(\.id) == ["b"] && state.numberedPanes.isEmpty)
  }

  @Test func dragRulesReleaseAndOverviewMoves() {
    let (wid, step, group, tabs) = (
      CGFloat(100), CGFloat(100) + TabMetrics.spacing, ["a", "b", "c"].map { mkTab($0) },
      ["a", "b", "c", "d"].map { mkTab($0) }
    )
    func flw(
      _ drag: inout TabDrag, _ across: CGFloat, _ down: CGFloat = 0, tab: String = "b",
      in list: [TabSt] = [], trk: Trk? = nil, canShow: Bool = true, close: Bool = true
    ) -> String? {
      let shown = list.isEmpty ? group : list
      var dragged = shown.first { $0.id == tab } ?? mkTab(tab)
      dragged.isClosable = close
      return drag.follow(
        .init(
          translation: CGSize(width: across, height: down), location: pnt(500 + across, 100 + down)),
        tab: dragged, group: shown, widthOf: { _ in wid },
        drops: .init(tracker: trk, canShowInPane: canShow, canTear: true))
    }
    var (fwd, back, first, last, grpDrag, tear, fixed, staying, preview) = (
      TabDrag(id: "b"), TabDrag(id: "b"), TabDrag(id: "a"), TabDrag(id: "c"), TabDrag(id: "member"),
      TabDrag(id: "b"), TabDrag(id: "b"), TabDrag(id: "b"), TabDrag(id: "b")
    )
    var (leader, member, bound) = (mkTab("lead"), mkTab("member"), mkTab("b"))
    (leader.groupID, leader.leadsGroup, member.groupID, bound.canMoveToNewWindow) = (
      "s", true, "s", false
    )
    _ = flw(&fixed, 0, 200, close: false)
    _ = flw(&staying, 0, 200, in: [bound])
    let trk = Trk()
    trk.contentFrame = rect(0, 200, 1_000, 500)
    _ = flw(&preview, 300, 200, trk: trk)
    let trailed = trk.target == .trailing && trk.draggedID == "b" && !preview.isTearing
    _ = flw(&preview, 0, 200, trk: trk)
    let tearing = trk.target == nil && preview.isTearing
    _ = flw(&preview, 300, 200, trk: trk, canShow: false)
    let blocked = preview.isTearing
    trk.end()
    let relOK =
      ([
        (.leading, true, true, true, .trailing, true, .show(.leading)),
        (nil, true, true, true, .trailing, true, .show(.leading)),
        (nil, false, true, true, .leading, false, .stay),
        (nil, true, true, true, .leading, false, .newWindow),
        (.leading, true, false, false, nil, true, .newWindow),
        (.leading, false, false, false, nil, true, .stay),
      ] as [(TabPane?, Bool, Bool, Bool, TabPane?, Bool, TabDragRelease)]).allSatisfy {
        TabDragRelease(
          target: $0.0, isTearing: $0.1, canShowInPane: $0.2, isSplit: $0.3, pane: $0.4,
          isOverOtherSection: $0.5) == $0.6
      }
    let moveOK = [
      (0, 2, ["a", "b", "c", "d"], "a 1" as String?), (0, 4, ["a", "b", "c", "d"], "a 3"),
      (3, 0, ["a", "b", "c", "d"], "d 0"), (1, 0, ["b", "d"], "d 1"), (0, 2, ["b", "d"], "b 3"),
      (0, 1, ["b"], "b 3"), (1, 1, ["a", "b"], nil), (9, 0, ["a", "b"], nil),
    ].allSatisfy { row in
      TabOverviewSheet.move(
        from: IndexSet(integer: row.0), to: row.1, visible: tabs.filter { row.2.contains($0.id) },
        in: tabs
      ).map { "\($0.id) \($0.index)" } == row.3
    }
    #expect(
      flw(&fwd, step / 2) == nil && flw(&fwd, step / 2 + 1) == "c" && fwd.shift == step
        && flw(&back, -(step / 2 + 1)) == "a" && back.shift == -step
        && flw(&first, -500, tab: "a") == nil && flw(&last, 500, tab: "c") == nil
        && flw(&grpDrag, -500, tab: "member", in: [leader, member]) == nil
        && flw(&tear, 0, TabDrag.tearDistance) == nil && !tear.isTearing
        && flw(&tear, 500, TabDrag.tearDistance + 1) == nil && tear.isTearing && !fixed.isTearing
        && !staying.isTearing && trailed && tearing && blocked && trk.draggedID == nil && relOK
        && moveOK)
  }

  @MainActor @Test func paneArrangementPreviewRetainedTargets() throws {
    #if os(iOS)
      let tap = PaneTapRecognizer()
      #expect(
        !tap.cancelsTouchesInView && !tap.delaysTouchesBegan && !tap.delaysTouchesEnded
          && tap.numberOfTouchesRequired == 1 && tap.numberOfTapsRequired == 1
          && ([UIPanGestureRecognizer(), UILongPressGestureRecognizer()] as [UIGestureRecognizer])
            .allSatisfy {
              tap.delegate?.gestureRecognizer?(tap, shouldRecognizeSimultaneouslyWith: $0) == true
            }
      )
    #endif
    struct Move: Equatable {
      let source: String
      let target: String
      let edge: TabPaneEdge?
    }
    let (tree, view) = (
      Lay<String>.pane("a").splitting("a", with: "b", axis: .columns),
      PanePreviewView(frame: rect(0, 0, 400, 200))
    )
    var (sel, moves) = ([] as [String], [] as [Move])
    func show(_ lay: Lay<String>, _ focus: String, _ rev: String) {
      view.show(
        PaneArrangementPreview(
          layout: lay, focused: focus, title: { "\($0) \(rev)" },
          select: { sel.append("\($0) \(rev)") },
          move: { moves.append(Move(source: $0, target: $1, edge: $2)) }), in: NativeViewContext())
    }
    show(tree, "a", "old")
    let orig = try #require(view.buttons["b"])
    show(tree.arranged(.rows), "b", "new")
    let kept1 = view.buttons["b"] === orig
    #if os(macOS)
      let pressOn = orig.accessibilityPerformPress()
      orig.isEnabled = false
      let pressOff = !orig.accessibilityPerformPress()
      orig.isEnabled = true
    #else
      view.activate("b")
      let (pressOn, pressOff) = (true, true)
    #endif
    view.drag("a", to: pnt(200, 150), commit: false)
    let previewOK =
      sel == ["b new"] && moves.isEmpty && view.highlightedRegion == rect(0, 100, 400, 100)
    view.drag("a", to: pnt(200, 150), commit: true)
    view.drag("a", to: pnt(5, 150), commit: true)
    let dragOK =
      view.highlightedRegion == nil
      && moves == [
        Move(source: "a", target: "b", edge: nil), Move(source: "a", target: "b", edge: .left),
      ]
    show(.pane("b"), "b", "single")
    #expect(
      kept1 && pressOn && pressOff && previewOK && dragOK && view.buttons.count == 1
        && view.buttons["b"] === orig)
  }
}

#if os(macOS)
  @MainActor @Suite("Kept-alive tabs and split persistence", .serialized)
  struct KeptAliveTabsTests {
    private struct Tab: Identifiable { let id: String }
    private final class Probe {
      var views: [String: NSView] = [:]
      var isActive: [String: Bool] = [:]
      var isHidden: [String: Bool] = [:]
      var widths: [String: LayoutWidth] = [:]
      var builds: [String: Int] = [:]
      var renders: [String: Int] = [:]
      var frames: [String: CGRect] { views.compactMapValues { unsafe $0.superview?.frame } }
      var sizes: [String: CGSize] { views.compactMapValues { unsafe $0.superview?.frame.size } }
      func rec(_ tab: Tab, _ ctx: NativeViewContext) {
        (isActive[tab.id], isHidden[tab.id], widths[tab.id], renders[tab.id]) = (
          ctx.isActiveTabPane, ctx.isTabContentHidden, ctx.layoutWidth,
          renders[tab.id, default: 0] + 1
        )
      }
      func make(_ tab: Tab, _ ctx: NativeViewContext) -> NSView {
        rec(tab, ctx)
        builds[tab.id, default: 0] += 1
        let view = NSView()
        views[tab.id] = view
        return view
      }
    }
    @Observable fileprivate final class SwitchState {
      var shown = "a"
      var label = "first"
      var split: SplitS?
    }
    private final class ConversationTabs: NativeLayoutView {
      private struct Entry: Identifiable {
        let id: String
        let rows: [Row]
        let draft = ComposerDraft(.local(""))
        let showsInspector = NativeValue.local(false)
        let mode = NativeValue.local(SessionViewMode.chat)
        let fork = NativeValue<ForkViewState?>.local(nil)
        func screen() -> ConversationScreen {
          ConversationScreen(
            state: ConversationViewState(header: TranscriptFixture.header, rows: rows),
            composer: ComposerViewState(), draft: draft, showsInspector: showsInspector, mode: mode,
            fork: fork, actions: .init(), composerActions: ComposerActions(send: {}),
            liveRows: LiveTranscriptRows { (rows: rows, revision: UInt64(rows.count)) },
            terminal: { _ in NSView() })
        }
      }
      private let entries: [Entry]
      private var surface: NSView?
      var shown = "a" { didSet { refresh() } }
      var width: CGFloat? { didSet { requestLayout() } }
      init(_ pairs: [(String, [Row])]) {
        entries = pairs.map { Entry(id: $0.0, rows: $0.1) }
        super.init(frame: .zero)
        refresh()
      }
      @available(*, unavailable) required init?(coder: NSCoder) { nil }
      override func arrange(in box: CGRect) {
        surface?.place(
          in: CGRect(x: box.minX, y: box.minY, width: width ?? box.width, height: box.height))
      }
      private func refresh() {
        let model = KeptAliveTabs(
          entries, shownID: shown, updateContent: { $1.screen().update($0, in: $2) },
          content: { $0.screen().makeView(in: $1) })
        if let surface {
          model.update(surface, in: .init())
        } else {
          let view = model.makeView()
          surface = view
          addSubview(view)
        }
      }
    }
    init() { SystemSideEffects.reset() }
    private func layOut(_ view: NSView, at size: CGSize) {
      view.frame = CGRect(origin: .zero, size: size)
      view.layoutSubtreeIfNeeded()
      RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    }
    private func upd(
      _ model: KeptAliveTabs<Tab>, on view: NSView, at size: CGSize,
      in ctx: NativeViewContext = .init()
    ) {
      model.update(view, in: ctx)
      layOut(view, at: size)
    }
    private func placed(
      _ map: KeyValuePairs<String, KeptTabPlace>, frac: Double = 0.4, probe: Probe
    ) -> KeptAliveTabs<Tab> {
      let byID = Dictionary(uniqueKeysWithValues: map.map { ($0.key, $0.value) })
      return KeptAliveTabs(
        map.map { Tab(id: $0.key) }, fraction: frac, hinge: nil, place: { byID[$0.id] ?? .hidden },
        updateContent: { _, tab, ctx in probe.rec(tab, ctx) }, content: { probe.make($0, $1) })
    }

    @Test func standaloneSizingAndWidthClasses() {
      _ = NSApplication.shared
      let (col, res, narrow) = (
        CGSize(width: 800, height: 600), CGSize(width: 700, height: 500),
        CGSize(width: 500, height: 600)
      )
      for winHosts in [false, true] {
        var owners: [Bool] = []
        let view = KeptAliveTabs([Tab(id: "shown")], shownID: "shown") { _, ctx in
          owners.append(ctx.hostsConversationToolbar)
          return NSView()
        }.makeView(in: NativeViewContext().setting(\.hostsSessionChrome, winHosts))
        layOut(view, at: col)
        #expect(owners.last == !winHosts)
      }
      for holder in [
        UnmeasuredMinimum.column, CGSize(width: 800, height: UnmeasuredMinimum.column.height),
      ] {
        let probe = Probe()
        let view = KeptAliveTabs(
          ["hidden", "shown"].map(Tab.init(id:)), shownID: "shown", content: { probe.make($0, $1) }
        ).makeView()
        layOut(view, at: holder)
        let deferred = probe.sizes.isEmpty
        layOut(view, at: col)
        #expect(deferred && probe.sizes["shown"] == col && probe.sizes["hidden"] == col)
      }
      let (holdP, widP, cmpCtx) = (
        Probe(), Probe(), NativeViewContext().setting(\.layoutWidth, .compact)
      )
      func mkT(_ ids: [String], _ shown: String, _ probe: Probe, rec: Bool = false)
        -> KeptAliveTabs<Tab>
      {
        KeptAliveTabs(
          ids.map(Tab.init(id:)), shownID: shown,
          updateContent: rec ? { _, tab, ctx in probe.rec(tab, ctx) } : { _, _, _ in },
          content: { probe.make($0, $1) })
      }
      let (holdV, widV) = (
        mkT(["held", "other"], "held", holdP).makeView(),
        mkT(["a", "b"], "a", widP, rec: true).makeView()
      )
      layOut(holdV, at: col)
      let size1 = holdP.views["held"]?.frame.size
      layOut(holdV, at: UnmeasuredMinimum.column)
      let size2 = holdP.views["held"]?.frame.size
      upd(mkT(["held", "other"], "other", holdP), on: holdV, at: res)
      let size3 = holdP.views["held"]?.frame.size
      upd(mkT(["held", "other"], "held", holdP), on: holdV, at: res)
      layOut(widV, at: col)
      upd(mkT(["a", "b"], "b", widP, rec: true), on: widV, at: col)
      let regW = widP.widths
      widP.renders = [:]
      upd(mkT(["a", "b"], "b", widP, rec: true), on: widV, at: narrow, in: cmpCtx)
      let (midW, midR) = (widP.widths, widP.renders)
      upd(mkT(["a", "b"], "a", widP, rec: true), on: widV, at: narrow, in: cmpCtx)
      #expect(
        size1 == col && size2 == UnmeasuredMinimum.column && size3 == col
          && holdP.views["held"]?.frame.size == res && regW == ["a": .regular, "b": .regular]
          && midW == ["a": .regular, "b": .compact] && midR == ["b": 1]
          && widP.widths == ["a": .compact, "b": .compact])
    }

    @Test func splitPanesAndMixedAxes() throws {
      _ = NSApplication.shared
      let col = CGSize(width: 1_001, height: 600)
      let (bnds, panes, probe) = (
        CGRect(origin: .zero, size: col), SplitL(width: col.width, fraction: 0.4), Probe()
      )
      let view = placed(["one": .whole, "two": .hidden, "three": .hidden], probe: probe).makeView()
      func put(_ map: KeyValuePairs<String, KeptTabPlace>, frac: Double = 0.4) {
        upd(placed(map, frac: frac, probe: probe), on: view, at: col)
      }
      layOut(view, at: col)
      let whole1 = probe.frames["one"] == bnds
      let splitLead: KeyValuePairs<String, KeptTabPlace> = [
        "one": .pane(.leading, isFocused: true), "two": .pane(.trailing, isFocused: false),
        "three": .hidden,
      ]
      put(splitLead)
      let leadOK =
        probe.frames["one"] == panes.frame(of: .leading, in: bnds)
        && probe.frames["two"] == panes.frame(of: .trailing, in: bnds)
        && probe.frames["three"] == bnds
        && probe.isActive == ["one": true, "two": false, "three": false]
        && probe.isHidden == ["one": false, "two": false, "three": true]
      let calls = LayoutTally.recording { put(splitLead, frac: 0.5) }
      let resizeOK =
        calls["kept tabs place", default: 0] >= 1 && probe.frames["one"]?.width == 500
        && probe.frames["three"] == bnds
      put([
        "one": .pane(.leading, isFocused: false), "two": .pane(.trailing, isFocused: true),
        "three": .hidden,
      ])
      let trailAct = probe.isActive == ["one": false, "two": true, "three": false]
      put(["one": .hidden, "two": .whole, "three": .hidden])
      let twoOK =
        probe.frames["two"] == bnds && probe.isHidden == ["one": true, "two": false, "three": true]
      put(["one": .hidden, "two": .hidden, "three": .whole])
      let (mProbe, items, size) = (
        Probe(), ["left", "top", "bottom", "parked"].map(Tab.init(id:)),
        CGSize(width: 1000, height: 600)
      )
      let tree = Lay<String>.pane("left").splitting("left", with: "top", axis: .columns).splitting(
        "top", with: "bottom", axis: .rows)
      func splitWs(_ lay: Lay<String>, _ focus: String) -> TabSplitView<Tab> {
        TabSplitView(
          items, shownID: focus, split: nil, layout: lay, actions: TabActions(),
          updateContent: { _, tab, ctx in mProbe.rec(tab, ctx) }, content: { mProbe.make($0, $1) })
      }
      let mView = splitWs(tree, "bottom").makeView()
      layOut(mView, at: size)
      let botOK =
        mProbe.frames["bottom"] == rect(500, 300, 500, 300) && mProbe.isActive["bottom"] == true
        && mProbe.isHidden["parked"] == true
      splitWs(
        try #require(tree.removing("left")).splitting(
          "top", with: "left", axis: .rows, before: true), "left"
      ).update(mView, in: .init())
      layOut(mView, at: size)
      #expect(
        whole1 && leadOK && resizeOK && trailAct && twoOK
          && probe.isActive == ["one": false, "two": false, "three": true]
          && probe.builds == ["one": 1, "two": 1, "three": 1] && botOK
          && mProbe.frames["left"] == rect(0, 0, 1000, 150) && mProbe.isActive["left"] == true
          && mProbe.isActive["bottom"] == false
          && mProbe.builds == ["left": 1, "top": 1, "bottom": 1, "parked": 1])
    }

    @Test func switchingAndDeferredResize() async throws {
      func ancestors(of view: NSView) -> [ObjectIdentifier] {
        var (found, cur) = ([] as [ObjectIdentifier], unsafe view.superview)
        while let parent = cur {
          found.append(ObjectIdentifier(parent))
          cur = unsafe parent.superview
        }
        return found
      }
      let (items, state, rState, hosted) = (
        ["a", "b"].map(Tab.init(id:)), SwitchState(), SwitchState(), ["a": NSView(), "b": NSView()]
      )
      let hostSlot = ObservedSlot { slot in
        let model = KeptAliveTabs(items, shownID: state.shown) { tab, _ in
          let stack = NativeStack(.vertical, views: [NSTextField(labelWithString: "Tab \(tab.id)")])
          if let view = hosted[tab.id] { stack.append(view, share: 1) }
          stack.append(NSTextField(string: ""))
          return stack
        }
        slot.mount(make: { model.makeView(in: .init()) }, update: { model.update($0, in: .init()) })
      }
      var (cnts, lbls, pauses) = (
        [:] as [String: Int], [:] as [String: String], [:] as [String: Int]
      )
      let renderSlot = ObservedSlot { slot in
        let lbl = rState.label
        @MainActor func render(_ tab: Tab) -> String {
          (cnts[tab.id, default: 0], lbls[tab.id]) = (cnts[tab.id, default: 0] + 1, lbl)
          return lbl
        }
        let model = KeptAliveTabs(
          items, shownID: rState.shown,
          updateContent: { view, tab, ctx in
            guard !ctx.isTabContentHidden else {
              pauses[tab.id, default: 0] += 1
              return
            }
            (view as? NSTextField)?.stringValue = render(tab)
          }, content: { tab, _ in NSTextField(labelWithString: render(tab)) })
        slot.mount(make: { model.makeView(in: .init()) }, update: { model.update($0, in: .init()) })
      }
      try await withSlot(hostSlot) { win in
        await win.settleTasks()
        let (before, placed) = (win.allViews, hosted.mapValues(ancestors(of:)))
        try await win.drive(
          .run { state.shown = "b" }, .wait,
          .exp(
            placed.values.allSatisfy { !$0.isEmpty }
              && Set(win.allViews.map(ObjectIdentifier.init))
                == Set(before.map(ObjectIdentifier.init))
              && hosted.mapValues(ancestors(of:)) == placed),
          .act { await $0.showAsync(renderSlot) }, .exp(cnts == ["a": 1, "b": 1]),
          .run { (rState.label, rState.shown) = ("second", "b") }, .wait,
          .exp(cnts == ["a": 1, "b": 2] && lbls == ["a": "first", "b": "second"]),
          .run { rState.label = "third" }, .wait, .exp(cnts == ["a": 1, "b": 3]),
          .run { rState.shown = "a" }, .wait,
          .exp(cnts == ["a": 2, "b": 3] && pauses == ["a": 1, "b": 1] && lbls["a"] == "third"))
        let convTabs = ConversationTabs([
          ("a", TranscriptFixture.turns(6)), ("b", TranscriptFixture.turns(40)),
        ])
        win.window.setContentSize(NSSize(width: 900, height: 600))
        win.show(convTabs)
        try await letTasksRun(win, milliseconds: 300)
        for shown in ["b", "a"] {
          convTabs.shown = shown
          try await letTasksRun(win, milliseconds: 300)
        }
        let hidden = win.allViews.filter {
          ($0 is NSScrollView || $0 is NSTextView) && $0.isHiddenOrHasHiddenAncestor
        }
        let transcript = try #require(
          hidden.compactMap { $0 as? NSScrollView }.max { $0.frame.height < $1.frame.height })
        let (sizes, initW) = (hidden.map(\.frame.size), transcript.frame.width)
        for wid in [860, 820] as [CGFloat] {
          convTabs.width = wid
          win.settle(0.1)
        }
        let heldSizes = hidden.map(\.frame.size) == sizes
        let rec = try CommittedFrames(win, transcript: transcript)
        let frms = rec.recording {
          convTabs.shown = "b"
          RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.5))
        }
        let lastFrm = try #require(frms.last)
        #expect(
          initW == 900 && heldSizes && frms.map(\.viewport.width) == [820]
            && transcript.frame.width == 820
            && lastFrm.lines.last?.text == rec.settled.lines.last?.text)
      }
    }

    @Test func splitViewOverKeptTabsAndNarrowFallback() async throws {
      func makeSlot(_ state: SwitchState, _ builds: EditedValue<[String: Int]>, trk: Trk = Trk())
        -> NSView
      {
        let ctx = NativeViewContext().setting(\.tabDragTracker, trk)
        func report(_ tab: Tab, _ ctx: NativeViewContext) -> String {
          "\(tab.id) \(ctx.isTabContentHidden ? "hidden" : ctx.isActiveTabPane ? "active" : "idle")"
        }
        return ObservedSlot { slot in
          let model = TabSplitView(
            ["one", "two", "three"].map(Tab.init(id:)), shownID: state.shown, split: state.split,
            actions: TabActions(),
            updateContent: { ($0 as? NSTextField)?.stringValue = report($1, $2) },
            content: { tab, ctx in
              builds.value[tab.id, default: 0] += 1
              return NSTextField(labelWithString: report(tab, ctx))
            })
          slot.mount(make: { model.makeView(in: ctx) }, update: { model.update($0, in: ctx) })
        }
      }
      let (state, builds) = (SwitchState(), EditedValue<[String: Int]>([:]))
      state.shown = "one"
      try await withSlot(makeSlot(state, builds), width: 900, height: 400, resetSideEffects: false)
      { win in
        try await win.drive(
          .has("one active"), .exp(win.hasHiddenTab("two") && win.hasHiddenTab("three")))
        for (split, shown, expected, hidden): (SplitS?, String, [String], [String]) in [
          (splitSt("one", "two", .leading), "one", ["one active", "two idle"], ["three"]),
          (splitSt("one", "two", .trailing), "two", ["one idle", "two active"], []),
          (nil, "two", ["two active"], ["one"]), (nil, "three", ["three active"], ["two"]),
        ] {
          try await win.drive(
            .run { (state.split, state.shown) = (split, shown) }, .wait,
            .act { try $0.expectShows(all: expected) }, .exp(hidden.allSatisfy(win.hasHiddenTab)))
        }
        let (nState, nTrk, nBuilds) = (SwitchState(), Trk(), EditedValue<[String: Int]>([:]))
        (nState.shown, nState.split, nTrk.dividerX) = ("two", splitSt("one", "two", .trailing), 300)
        try await win.drive(
          .act { $0.window.setContentSize(NSSize(width: 500, height: 400)) },
          .show(makeSlot(nState, nBuilds, trk: nTrk)), .has("two active"),
          .exp(
            builds.value == ["one": 1, "two": 1, "three": 1] && win.hasHiddenTab("one")
              && !nTrk.isSplit && nTrk.dividerX == nil
              && nBuilds.value == ["one": 1, "two": 1, "three": 1]))
      }
    }
  }
#endif
