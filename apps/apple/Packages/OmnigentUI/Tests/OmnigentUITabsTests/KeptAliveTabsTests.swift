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

@Suite("Tabs logic, drag, layout, hit testing and arrangement preview")
struct TabLogicAndDragTests {
  @Test func splitLayoutHitTestingAndTabStateRules() throws {
    let tree = PaneLayout<String>.pane("left").splitting("left", with: "upper", axis: .columns)
      .splitting("upper", with: "lower", axis: .rows)
    let size = CGSize(width: 800, height: 600)
    for (pt, edge) in [
      (CGPoint(x: 405, y: 450), TabPaneEdge.left), (CGPoint(x: 795, y: 450), .right),
      (CGPoint(x: 600, y: 305), .above), (CGPoint(x: 600, y: 595), .below),
    ] {
      let hit = try #require(TabTileDrop.find(in: tree, size: size, at: pt))
      #expect(hit.id == "lower" && hit.edge == edge && hit.preview.contains(pt) && !hit.isCenter)
    }
    let swap = try #require(TabTileDrop.find(in: tree, size: size, at: CGPoint(x: 600, y: 450)))
    #expect(
      TabTileDrop.find(in: tree, size: size, at: CGPoint(x: -1, y: 0)) == nil && swap.id == "lower"
        && swap.isCenter)
    for count in 1...10 {
      let chain = (1..<count).reduce(PaneLayout<Int>.pane(0)) {
        $0.splitting($1 - 1, with: $1, axis: .rows)
      }
      for preset in PaneArrangement.allCases {
        let arranged = chain.arranged(preset)
        let frames = arranged.geometry(in: CGRect(x: 0, y: 0, width: 600, height: 600)).panes
        let ok =
          arranged.isValid && arranged.keys == Array(0..<count)
          && (preset != .columns
            || frames.allSatisfy { abs($0.frame.width * CGFloat(count) - 600) < 0.001 })
          && (preset != .rows
            || frames.allSatisfy { abs($0.frame.height * CGFloat(count) - 600) < 0.001 })
          && (preset != .grid || count != 4
            || frames.allSatisfy { $0.frame.size == CGSize(width: 300, height: 300) })
        #expect(ok)
      }
    }
    let hitBounds = CGRect(x: 17, y: 35, width: 809, height: 611)
    let hitPanes = tree.geometry(in: hitBounds).panes
    let (even, layout, bounds) = (
      TabSplitLayout(width: 1_001, fraction: 0.5), TabSplitLayout(width: 1_001, fraction: 0.4),
      CGRect(x: 20, y: 10, width: 1_001, height: 600)
    )
    let tracker = TabDragTracker()
    tracker.contentFrame = CGRect(x: 100, y: 100, width: 1_000, height: 600)
    let unsplitOK = ([(150, .leading), (600, nil), (1_050, .trailing)] as [(CGFloat, TabPane?)])
      .allSatisfy {
        tracker.update(id: "a", pane: nil, location: CGPoint(x: $0.0, y: 300))
        return tracker.target == $0.1
      }
    (tracker.isSplit, tracker.dividerX) = (true, 400)
    let splitTrackOK =
      ([
        (.leading, 410, nil, .trailing), (.trailing, 410, nil, nil),
        (.trailing, 390, nil, .leading), (.trailing, nil, .leading, .leading),
      ] as [(TabPane, CGFloat?, TabPane?, TabPane?)]).allSatisfy {
        tracker.update(
          id: "a", pane: $0.0, location: $0.1.map { CGPoint(x: $0, y: 300) }, section: $0.2)
        return tracker.target == $0.3
      }
    tracker.end()
    var (chat, shell) = (
      TabItemState(id: "chat", kind: .chat, title: "Session"),
      TabItemState(id: "zsh", kind: .terminal, title: "zsh")
    )
    (chat.groupID, chat.leadsGroup, shell.groupID) = ("s1", true, "s1")
    var (left, right) = (
      TabItemState(id: "a", kind: .chat, title: "A"),
      TabItemState(id: "b", kind: .browser, title: "B", subtitle: "Docs")
    )
    (left.pane, left.paneNumber, right.pane, right.paneNumber) = (.leading, 1, .trailing, 2)
    var state = TabsState(
      tabs: [right, left], selectedID: "a",
      paneLayout: .split(axis: .rows, ratio: 0.5, first: .pane("a"), second: .pane("b")))
    #expect(
      hitPanes.allSatisfy { pane in
        [pane.frame.minX - 1, pane.frame.minX, pane.frame.midX, pane.frame.maxX].allSatisfy {
          xPos in
          [pane.frame.minY - 1, pane.frame.minY, pane.frame.midY, pane.frame.maxY].allSatisfy {
            yPos in
            let pt = CGPoint(x: xPos, y: yPos)
            return tree.pane(at: pt, in: hitBounds) == hitPanes.first { $0.frame.contains(pt) }
          }
        }
      } && tree.pane(at: .zero, in: .zero) == nil && even.leading == 500 && even.trailing == 500
        && even.gap == TabSplitMetrics.divider
        && TabSplitLayout(width: 1_001, fraction: 0.2).leading == TabSplitState.minimumPaneWidth
        && !TabSplitState.fits(width: 600) && TabSplitState.fits(width: 641)
        && layout.frame(of: .leading, in: bounds) == CGRect(x: 20, y: 10, width: 400, height: 600)
        && layout.frame(of: .trailing, in: bounds) == CGRect(x: 421, y: 10, width: 600, height: 600)
        && layout.pane(at: 399.5) == .leading && layout.pane(at: 400.5) == nil
        && layout.pane(at: 401) == .trailing && TabSplitState.clamp(.nan) == 0.5
        && TabSplitState(leadingID: "a", trailingID: "b", fraction: 2).fraction == 0.8
        && [500, 10, 990].map { TabSplitLayout.fraction(at: CGFloat($0), width: 1_000) }
          == [0.5, 0.32, 0.68]
        && unsplitOK && splitTrackOK && tracker.draggedID == nil
        && tracker.target == nil
        && TabDropPayload.tabID(in: TabDropPayload.text(for: "a1")) == "a1"
        && TabDropPayload.tabID(in: "a1") == nil
        && !TabStrip.canSwap(shell, with: chat, forward: false)
        && TabStrip.canSwap(chat, with: shell, forward: true)
        && state.numberedPanes.map(\.id) == ["a", "b"]
        && TabOverviewSheet.detail(right) == "Pane 2 · Docs")
    state.split = TabSplitState(leadingID: "a", trailingID: "b")
    #expect(
      state.tabs(in: .leading).map(\.id) == ["a"] && state.tabs(in: .trailing).map(\.id) == ["b"]
        && state.numberedPanes.isEmpty)
  }

  @Test func dragRulesReleaseAndOverviewMoves() {
    let (width, step) = (CGFloat(100), CGFloat(100) + TabMetrics.spacing)
    let group = ["a", "b", "c"].map { TabFixture.tab($0) }
    func follow(
      _ drag: inout TabDrag, across: CGFloat, down: CGFloat = 0, tab: String = "b",
      in tabs: [TabItemState] = [], tracker: TabDragTracker? = nil, canShow: Bool = true,
      closable: Bool = true
    ) -> String? {
      let shown = tabs.isEmpty ? group : tabs
      var dragged = shown.first { $0.id == tab } ?? TabFixture.tab(tab)
      dragged.isClosable = closable
      return drag.follow(
        .init(
          translation: CGSize(width: across, height: down),
          location: CGPoint(x: 500 + across, y: 100 + down)),
        tab: dragged, group: shown, widthOf: { _ in width },
        drops: .init(tracker: tracker, canShowInPane: canShow, canTear: true))
    }
    var (fwd, back, first, last) = (
      TabDrag(id: "b"), TabDrag(id: "b"), TabDrag(id: "a"), TabDrag(id: "c")
    )
    #expect(
      follow(&fwd, across: step / 2) == nil && follow(&fwd, across: step / 2 + 1) == "c"
        && fwd.shift == step && follow(&back, across: -(step / 2 + 1)) == "a"
        && back.shift == -step && follow(&first, across: -500, tab: "a") == nil
        && follow(&last, across: 500, tab: "c") == nil)
    var (leader, member, groupDrag) = (
      TabFixture.tab("lead"), TabFixture.tab("member"), TabDrag(id: "member")
    )
    (leader.groupID, leader.leadsGroup, member.groupID) = ("s", true, "s")
    var (tear, fixed, bound, staying) = (
      TabDrag(id: "b"), TabDrag(id: "b"), TabFixture.tab("b"), TabDrag(id: "b")
    )
    bound.canMoveToNewWindow = false
    _ = follow(&fixed, across: 0, down: 200, closable: false)
    _ = follow(&staying, across: 0, down: 200, in: [bound])
    #expect(
      follow(&groupDrag, across: -500, tab: "member", in: [leader, member]) == nil
        && follow(&tear, across: 0, down: TabDrag.tearDistance) == nil && !tear.isTearing
        && follow(&tear, across: 500, down: TabDrag.tearDistance + 1) == nil && tear.isTearing
        && !fixed.isTearing && !staying.isTearing)
    let tracker = TabDragTracker()
    tracker.contentFrame = CGRect(x: 0, y: 200, width: 1_000, height: 500)
    var preview = TabDrag(id: "b")
    _ = follow(&preview, across: 300, down: 200, tracker: tracker)
    let trailed = tracker.target == .trailing && tracker.draggedID == "b" && !preview.isTearing
    _ = follow(&preview, across: 0, down: 200, tracker: tracker)
    let tearing = tracker.target == nil && preview.isTearing
    _ = follow(&preview, across: 300, down: 200, tracker: tracker, canShow: false)
    let blocked = preview.isTearing
    tracker.end()
    #expect(trailed && tearing && blocked && tracker.draggedID == nil)
    for (target, tearFlag, canShow, isSplit, pane, overOther, want):
      (TabPane?, Bool, Bool, Bool, TabPane?, Bool, TabDragRelease) in [
        (.leading, true, true, true, .trailing, true, .show(.leading)),
        (nil, true, true, true, .trailing, true, .show(.leading)),
        (nil, false, true, true, .leading, false, .stay),
        (nil, true, true, true, .leading, false, .newWindow),
        (.leading, true, false, false, nil, true, .newWindow),
        (.leading, false, false, false, nil, true, .stay),
      ]
    {
      #expect(
        TabDragRelease(
          target: target, isTearing: tearFlag, canShowInPane: canShow, isSplit: isSplit, pane: pane,
          isOverOtherSection: overOther) == want)
    }
    let tabs = ["a", "b", "c", "d"].map { TabFixture.tab($0) }
    for (src, dst, vis, want) in [
      (0, 2, ["a", "b", "c", "d"], "a 1" as String?), (0, 4, ["a", "b", "c", "d"], "a 3"),
      (3, 0, ["a", "b", "c", "d"], "d 0"), (1, 0, ["b", "d"], "d 1"),
      (0, 2, ["b", "d"], "b 3"), (0, 1, ["b"], "b 3"), (1, 1, ["a", "b"], nil),
      (9, 0, ["a", "b"], nil),
    ] {
      let moved = TabOverviewSheet.move(
        from: IndexSet(integer: src), to: dst, visible: tabs.filter { vis.contains($0.id) },
        in: tabs)
      #expect(moved.map { "\($0.id) \($0.index)" } == want)
    }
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
      let source, target: String
      let edge: TabPaneEdge?
    }
    let tree = PaneLayout<String>.pane("a").splitting("a", with: "b", axis: .columns)
    let view = PanePreviewView(frame: CGRect(x: 0, y: 0, width: 400, height: 200))
    var (selected, moves): ([String], [Move]) = ([], [])
    func show(_ layout: PaneLayout<String>, focus: String, rev: String) {
      view.show(
        PaneArrangementPreview(
          layout: layout, focused: focus, title: { "\($0) \(rev)" },
          select: { selected.append("\($0) \(rev)") },
          move: { moves.append(Move(source: $0, target: $1, edge: $2)) }),
        in: NativeViewContext())
    }
    show(tree, focus: "a", rev: "old")
    let original = try #require(view.buttons["b"])
    show(tree.arranged(.rows), focus: "b", rev: "new")
    #expect(view.buttons["b"] === original)
    #if os(macOS)
      #expect(original.accessibilityPerformPress() == true)
      original.isEnabled = false
      #expect(original.accessibilityPerformPress() == false)
      original.isEnabled = true
    #else
      view.activate("b")
    #endif
    view.drag("a", to: CGPoint(x: 200, y: 150), commit: false)
    #expect(
      selected == ["b new"] && moves.isEmpty
        && view.highlightedRegion == CGRect(x: 0, y: 100, width: 400, height: 100))
    view.drag("a", to: CGPoint(x: 200, y: 150), commit: true)
    view.drag("a", to: CGPoint(x: 5, y: 150), commit: true)
    #expect(
      view.highlightedRegion == nil
        && moves == [
          Move(source: "a", target: "b", edge: nil), Move(source: "a", target: "b", edge: .left),
        ])
    show(.pane("b"), focus: "b", rev: "single")
    #expect(view.buttons.count == 1 && view.buttons["b"] === original)
  }
}

#if os(macOS)
  extension OffscreenWindow {
    func hasHiddenTab(_ name: String) -> Bool {
      views(NSTextField.self).contains {
        $0.stringValue == "\(name) hidden" && $0.isHiddenOrHasHiddenAncestor
      }
    }
  }

  @MainActor @Suite("Kept-alive tabs and split persistence", .serialized)
  struct KeptAliveTabsTests {
    private struct Tab: Identifiable { let id: String }
    private final class Probe {
      var (views, isActive, isHidden): ([String: NSView], [String: Bool], [String: Bool]) =
        ([:], [:], [:])
      var (widthClasses, builds, renders): ([String: LayoutWidth], [String: Int], [String: Int]) = (
        [:], [:], [:]
      )
      var frames: [String: CGRect] { views.compactMapValues { unsafe $0.superview?.frame } }
      var sizes: [String: CGSize] { views.compactMapValues { unsafe $0.superview?.frame.size } }
      func record(_ tab: Tab, _ ctx: NativeViewContext) {
        (isActive[tab.id], isHidden[tab.id], widthClasses[tab.id]) = (
          ctx.isActiveTabPane, ctx.isTabContentHidden, ctx.layoutWidth
        )
        renders[tab.id, default: 0] += 1
      }
      func make(_ tab: Tab, _ ctx: NativeViewContext) -> NSView {
        record(tab, ctx)
        builds[tab.id, default: 0] += 1
        let view = NSView()
        views[tab.id] = view
        return view
      }
    }
    @Observable fileprivate final class SwitchState {
      var shown = "a"
      var label = "first"
      var split: TabSplitState?
    }
    private final class ConversationTabs: NativeLayoutView {
      private struct Entry: Identifiable {
        let id: String
        let rows: [Row]
        let showsInspector = NativeValue.local(false)
        let mode = NativeValue.local(SessionViewMode.chat)
        let fork = NativeValue<ForkViewState?>.local(nil)
        let draft = ComposerDraft(.local(""))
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
      override func arrange(in rect: CGRect) {
        surface?.place(
          in: CGRect(x: rect.minX, y: rect.minY, width: width ?? rect.width, height: rect.height))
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
    private func update(
      _ model: KeptAliveTabs<Tab>, on view: NSView, at size: CGSize,
      in ctx: NativeViewContext = .init()
    ) {
      model.update(view, in: ctx)
      layOut(view, at: size)
    }
    private func placedTabs(
      _ places: KeyValuePairs<String, KeptTabPlace>, fraction: Double = 0.4, probe: Probe
    ) -> KeptAliveTabs<Tab> {
      let byID = Dictionary(uniqueKeysWithValues: places.map { ($0.key, $0.value) })
      return KeptAliveTabs(
        places.map { Tab(id: $0.key) }, fraction: fraction, hinge: nil,
        place: { byID[$0.id] ?? .hidden },
        updateContent: { _, tab, ctx in probe.record(tab, ctx) }, content: { probe.make($0, $1) })
    }

    @Test func standaloneSizingAndWidthClasses() {
      _ = NSApplication.shared
      for windowHostsChrome in [false, true] {
        var owners: [Bool] = []
        let tabs = KeptAliveTabs([Tab(id: "shown")], shownID: "shown") { _, ctx in
          owners.append(ctx.hostsConversationToolbar)
          return NSView()
        }
        layOut(
          tabs.makeView(in: NativeViewContext().setting(\.hostsSessionChrome, windowHostsChrome)),
          at: CGSize(width: 800, height: 600))
        #expect(owners.last == !windowHostsChrome)
      }
      let column = CGSize(width: 800, height: 600)
      for placeholder in [
        UnmeasuredMinimum.column, CGSize(width: 800, height: UnmeasuredMinimum.column.height),
      ] {
        let probe = Probe()
        let view = KeptAliveTabs(
          ["hidden", "shown"].map(Tab.init(id:)), shownID: "shown", content: { probe.make($0, $1) }
        ).makeView()
        layOut(view, at: placeholder)
        #expect(probe.sizes.isEmpty)
        layOut(view, at: column)
        #expect(probe.sizes["shown"] == column && probe.sizes["hidden"] == column)
      }
      let (holdProbe, widthProbe) = (Probe(), Probe())
      func makeTabs(_ ids: [String], shown: String, probe: Probe, updates: Bool = false)
        -> KeptAliveTabs<Tab>
      {
        KeptAliveTabs(
          ids.map(Tab.init(id:)), shownID: shown,
          updateContent: updates ? { _, tab, ctx in probe.record(tab, ctx) } : { _, _, _ in },
          content: { probe.make($0, $1) })
      }
      let (resized, holdView) = (
        CGSize(width: 700, height: 500),
        makeTabs(["held", "other"], shown: "held", probe: holdProbe).makeView()
      )
      layOut(holdView, at: column)
      let size1 = holdProbe.views["held"]?.frame.size
      layOut(holdView, at: UnmeasuredMinimum.column)
      let size2 = holdProbe.views["held"]?.frame.size
      update(
        makeTabs(["held", "other"], shown: "other", probe: holdProbe), on: holdView, at: resized)
      let size3 = holdProbe.views["held"]?.frame.size
      update(
        makeTabs(["held", "other"], shown: "held", probe: holdProbe), on: holdView, at: resized)
      let widthView = makeTabs(["a", "b"], shown: "a", probe: widthProbe, updates: true).makeView()
      layOut(widthView, at: column)
      update(
        makeTabs(["a", "b"], shown: "b", probe: widthProbe, updates: true), on: widthView,
        at: column)
      let regularWidths = widthProbe.widthClasses
      widthProbe.renders = [:]
      let (compactCtx, narrow) = (
        NativeViewContext().setting(\.layoutWidth, .compact), CGSize(width: 500, height: 600)
      )
      update(
        makeTabs(["a", "b"], shown: "b", probe: widthProbe, updates: true), on: widthView,
        at: narrow, in: compactCtx)
      let (midWidths, midRenders) = (widthProbe.widthClasses, widthProbe.renders)
      update(
        makeTabs(["a", "b"], shown: "a", probe: widthProbe, updates: true), on: widthView,
        at: narrow, in: compactCtx)
      #expect(
        size1 == column && size2 == UnmeasuredMinimum.column && size3 == column
          && holdProbe.views["held"]?.frame.size == resized
          && regularWidths == ["a": .regular, "b": .regular]
          && midWidths == ["a": .regular, "b": .compact] && midRenders == ["b": 1]
          && widthProbe.widthClasses == ["a": .compact, "b": .compact])
    }

    @Test func splitPanesAndMixedAxes() throws {
      _ = NSApplication.shared
      let column = CGSize(width: 1_001, height: 600)
      let bounds = CGRect(origin: .zero, size: column)
      let (panes, probe) = (TabSplitLayout(width: column.width, fraction: 0.4), Probe())
      let view = placedTabs(["one": .whole, "two": .hidden, "three": .hidden], probe: probe)
        .makeView()
      layOut(view, at: column)
      #expect(probe.frames["one"] == bounds)
      let splitLead: KeyValuePairs<String, KeptTabPlace> = [
        "one": .pane(.leading, isFocused: true), "two": .pane(.trailing, isFocused: false),
        "three": .hidden,
      ]
      update(placedTabs(splitLead, probe: probe), on: view, at: column)
      #expect(
        probe.frames["one"] == panes.frame(of: .leading, in: bounds)
          && probe.frames["two"] == panes.frame(of: .trailing, in: bounds)
          && probe.frames["three"] == bounds
          && probe.isActive == ["one": true, "two": false, "three": false]
          && probe.isHidden == ["one": false, "two": false, "three": true])
      let calls = LayoutTally.recording {
        update(placedTabs(splitLead, fraction: 0.5, probe: probe), on: view, at: column)
      }
      #expect(
        calls["kept tabs place", default: 0] >= 1 && probe.frames["one"]?.width == 500
          && probe.frames["three"] == bounds)
      update(
        placedTabs(
          [
            "one": .pane(.leading, isFocused: false), "two": .pane(.trailing, isFocused: true),
            "three": .hidden,
          ], probe: probe), on: view, at: column)
      #expect(probe.isActive == ["one": false, "two": true, "three": false])
      update(
        placedTabs(["one": .hidden, "two": .whole, "three": .hidden], probe: probe), on: view,
        at: column)
      #expect(
        probe.frames["two"] == bounds
          && probe.isHidden == ["one": true, "two": false, "three": true])
      update(
        placedTabs(["one": .hidden, "two": .hidden, "three": .whole], probe: probe), on: view,
        at: column)
      #expect(
        probe.isActive == ["one": false, "two": false, "three": true]
          && probe.builds == ["one": 1, "two": 1, "three": 1])
      let (mixedProbe, items) = (Probe(), ["left", "top", "bottom", "parked"].map(Tab.init(id:)))
      let tree = PaneLayout<String>.pane("left").splitting("left", with: "top", axis: .columns)
        .splitting("top", with: "bottom", axis: .rows)
      func workspace(_ layout: PaneLayout<String>, focus: String) -> TabSplitView<Tab> {
        TabSplitView(
          items, shownID: focus, split: nil, layout: layout, actions: TabActions(),
          updateContent: { _, tab, ctx in mixedProbe.record(tab, ctx) },
          content: { mixedProbe.make($0, $1) })
      }
      let size = CGSize(width: 1000, height: 600)
      let mixedView = workspace(tree, focus: "bottom").makeView()
      layOut(mixedView, at: size)
      #expect(
        mixedProbe.frames["bottom"] == CGRect(x: 500, y: 300, width: 500, height: 300)
          && mixedProbe.isActive["bottom"] == true && mixedProbe.isHidden["parked"] == true)
      let moved = try #require(tree.removing("left")).splitting(
        "top", with: "left", axis: .rows, before: true)
      workspace(moved, focus: "left").update(mixedView, in: .init())
      layOut(mixedView, at: size)
      #expect(
        mixedProbe.frames["left"] == CGRect(x: 0, y: 0, width: 1000, height: 150)
          && mixedProbe.isActive["left"] == true && mixedProbe.isActive["bottom"] == false
          && mixedProbe.builds == ["left": 1, "top": 1, "bottom": 1, "parked": 1])
    }

    @Test func switchingAndDeferredResize() async throws {
      func ancestors(of view: NSView) -> [ObjectIdentifier] {
        var found: [ObjectIdentifier] = []
        var current = unsafe view.superview
        while let parent = current {
          found.append(ObjectIdentifier(parent))
          current = unsafe parent.superview
        }
        return found
      }
      let (items, state, hostedViews) = (
        ["a", "b"].map(Tab.init(id:)), SwitchState(), ["a": NSView(), "b": NSView()]
      )
      let hostSlot = ObservedSlot(observe: { slot in
        let model = KeptAliveTabs(items, shownID: state.shown) { tab, _ in
          let stack = NativeStack(.vertical, views: [NSTextField(labelWithString: "Tab \(tab.id)")])
          if let view = hostedViews[tab.id] { stack.append(view, share: 1) }
          stack.append(NSTextField(string: ""))
          return stack
        }
        slot.mount(make: { model.makeView(in: .init()) }, update: { model.update($0, in: .init()) })
      })
      let renderState = SwitchState()
      var (counts, labels, pauses): ([String: Int], [String: String], [String: Int]) = (
        [:], [:], [:]
      )
      let renderSlot = ObservedSlot(observe: { slot in
        let label = renderState.label
        @MainActor func render(_ tab: Tab) -> String {
          counts[tab.id, default: 0] += 1
          labels[tab.id] = label
          return label
        }
        let model = KeptAliveTabs(
          items, shownID: renderState.shown,
          updateContent: { view, tab, ctx in
            guard !ctx.isTabContentHidden else {
              pauses[tab.id, default: 0] += 1
              return
            }
            (view as? NSTextField)?.stringValue = render(tab)
          }, content: { tab, _ in NSTextField(labelWithString: render(tab)) })
        slot.mount(make: { model.makeView(in: .init()) }, update: { model.update($0, in: .init()) })
      })
      try await withSlot(hostSlot) { win in
        await win.settleTasks()
        let (before, placed) = (win.allViews, hostedViews.mapValues(ancestors(of:)))
        #expect(placed.values.allSatisfy { !$0.isEmpty })
        state.shown = "b"
        await win.settleTasks()
        #expect(
          Set(win.allViews.map(ObjectIdentifier.init)) == Set(before.map(ObjectIdentifier.init))
            && hostedViews.mapValues(ancestors(of:)) == placed)
        win.show(renderSlot)
        await win.settleTasks()
        #expect(counts == ["a": 1, "b": 1])
        (renderState.label, renderState.shown) = ("second", "b")
        await win.settleTasks()
        #expect(counts == ["a": 1, "b": 2] && labels == ["a": "first", "b": "second"])
        renderState.label = "third"
        await win.settleTasks()
        #expect(counts == ["a": 1, "b": 3])
        renderState.shown = "a"
        await win.settleTasks()
        #expect(
          counts == ["a": 2, "b": 3] && pauses == ["a": 1, "b": 1] && labels["a"] == "third")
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
        let sizes = hidden.map(\.frame.size)
        #expect(transcript.frame.width == 900)
        for narrower in [860, 820] as [CGFloat] {
          convTabs.width = narrower
          win.settle(0.1)
        }
        #expect(hidden.map(\.frame.size) == sizes)
        let recorder = try CommittedFrames(win, transcript: transcript)
        let frames = recorder.recording {
          convTabs.shown = "b"
          RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.5))
        }
        let lastFrame = try #require(frames.last)
        #expect(
          frames.map(\.viewport.width) == [820] && transcript.frame.width == 820
            && lastFrame.lines.last?.text == recorder.settled.lines.last?.text)
      }
    }

    @Test func splitViewOverKeptTabsAndNarrowFallback() async throws {
      func makeSlot(
        _ state: SwitchState, builds: EditedValue<[String: Int]>,
        tracker: TabDragTracker = TabDragTracker()
      ) -> NSView {
        let ctx = NativeViewContext().setting(\.tabDragTracker, tracker)
        func report(_ tab: Tab, _ ctx: NativeViewContext) -> String {
          "\(tab.id) \(ctx.isTabContentHidden ? "hidden" : ctx.isActiveTabPane ? "active" : "idle")"
        }
        return ObservedSlot(observe: { slot in
          let model = TabSplitView(
            ["one", "two", "three"].map(Tab.init(id:)), shownID: state.shown, split: state.split,
            actions: TabActions(),
            updateContent: { ($0 as? NSTextField)?.stringValue = report($1, $2) },
            content: { tab, ctx in
              builds.value[tab.id, default: 0] += 1
              return NSTextField(labelWithString: report(tab, ctx))
            })
          slot.mount(make: { model.makeView(in: ctx) }, update: { model.update($0, in: ctx) })
        })
      }
      let (state, builds) = (SwitchState(), EditedValue<[String: Int]>([:]))
      state.shown = "one"
      try await withSlot(
        makeSlot(state, builds: builds), width: 900, height: 400, resetSideEffects: false
      ) { screen in
        try screen.expectShows("one active")
        #expect(screen.hasHiddenTab("two") && screen.hasHiddenTab("three"))
        for (split, shown, expected, hidden): (TabSplitState?, String, [String], [String]) in [
          (
            TabSplitState(leadingID: "one", trailingID: "two", focused: .leading), "one",
            ["one active", "two idle"], ["three"]
          ),
          (
            TabSplitState(leadingID: "one", trailingID: "two", focused: .trailing), "two",
            ["one idle", "two active"], []
          ),
          (nil, "two", ["two active"], ["one"]), (nil, "three", ["three active"], ["two"]),
        ] {
          (state.split, state.shown) = (split, shown)
          await screen.settleTasks()
          for text in expected { try screen.expectShows(text) }
          for name in hidden { #expect(screen.hasHiddenTab(name)) }
        }
        #expect(builds.value == ["one": 1, "two": 1, "three": 1])
        let (narrowState, narrowTracker, narrowBuilds) = (
          SwitchState(), TabDragTracker(), EditedValue<[String: Int]>([:])
        )
        (narrowState.shown, narrowState.split, narrowTracker.dividerX) = (
          "two", TabSplitState(leadingID: "one", trailingID: "two", focused: .trailing), 300
        )
        screen.window.setContentSize(NSSize(width: 500, height: 400))
        screen.show(makeSlot(narrowState, builds: narrowBuilds, tracker: narrowTracker))
        try screen.expectShows("two active")
        #expect(
          screen.hasHiddenTab("one") && !narrowTracker.isSplit && narrowTracker.dividerX == nil
            && narrowBuilds.value == ["one": 1, "two": 1, "three": 1])
      }
    }
  }
#endif
