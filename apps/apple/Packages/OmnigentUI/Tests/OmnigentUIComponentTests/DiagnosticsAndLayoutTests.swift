import CoreGraphics
import Foundation
import OmnigentPlatform
import OmnigentViewTesting
import Testing

@testable import OmnigentUIComponents
@testable import OmnigentUITestSupport

#if os(macOS)
  import AppKit
#elseif os(iOS)
  import UIKit
#endif

#if os(macOS)
  /// ``ScrollGestureRouter`` between an inner scroll view and the one around it: which takes each
  /// gesture, and that the rest of the gesture follows it.
  @Suite("Inner scroll views", .serialized)
  @MainActor
  struct InnerScrollViewTests {
    private final class OuterScroller: NSView, RoutedScroller {
      var taken: [NSEvent.Phase] = []
      var isOutermost: Bool { true }
      func accepts(_ event: NSEvent) -> Bool { true }
      func scroll(for event: NSEvent) { taken.append(event.phase) }
      override func scrollWheel(with event: NSEvent) {
        ScrollGestureRouter.deliver(event, to: self)
      }
    }

    private final class RecordingInnerScrollView: InnerScrollView {
      var taken: [NSEvent.Phase] = []
      override func scroll(for event: NSEvent) {
        taken.append(event.phase)
        super.scroll(for: event)
      }
    }

    private final class FlippedView: NSView {
      override var isFlipped: Bool { true }
    }

    private struct Nest {
      let window: NSWindow
      let outer = OuterScroller(frame: CGRect(x: 0, y: 0, width: 200, height: 300))
      let inner = RecordingInnerScrollView(frame: CGRect(x: 0, y: 100, width: 200, height: 100))

      init(content: CGSize) {
        inner.hasVerticalScroller = content.height > 100
        inner.hasHorizontalScroller = content.width > 200
        inner.documentView = FlippedView(frame: CGRect(origin: .zero, size: content))
        outer.addSubview(inner)
        window = NSWindow(
          contentRect: CGRect(x: -20_000, y: -20_000, width: 200, height: 300),
          styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = outer
      }

      func close() { window.contentView = nil }

      func send(
        _ phase: CGScrollPhase?, momentum: CGMomentumScrollPhase = .none, across: Int32 = 0,
        down: Int32 = 0
      ) throws {
        let event = try #require(
          CGEvent(
            scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: down,
            wheel2: across, wheel3: 0))
        event.setIntegerValueField(
          .scrollWheelEventScrollPhase, value: Int64(phase?.rawValue ?? 0))
        event.setIntegerValueField(
          .scrollWheelEventMomentumPhase, value: Int64(momentum.rawValue))
        inner.scrollWheel(with: try #require(NSEvent(cgEvent: event)))
      }
    }

    @Test("A vertical inner scroller at its edge hands a scroll that way out, and takes the other")
    func verticalEdge() throws {
      let nest = Nest(content: CGSize(width: 200, height: 500))
      defer { nest.close() }
      try nest.send(nil, down: 20)
      #expect(nest.outer.taken.count == 1)
      try nest.send(nil, down: -20)
      #expect(nest.outer.taken.count == 1)
      #expect(nest.inner.taken.count == 1)
      nest.inner.contentView.scroll(to: .zero)
      nest.outer.taken = []
      nest.inner.taken = []
      try nest.send(.began, down: 20)
      try nest.send(.changed, down: 20)
      try nest.send(.changed, down: -20)
      try nest.send(.ended)
      #expect(nest.outer.taken == [.began, .changed, .changed, .ended])
      #expect(nest.inner.taken.isEmpty)
      nest.outer.taken = []
      try nest.send(.began, down: -20)
      try nest.send(.changed, down: -20)
      try nest.send(.changed, down: 20)
      try nest.send(.ended)
      #expect(nest.outer.taken.isEmpty)
      #expect(nest.inner.taken == [.began, .changed, .changed, .ended])
    }

    @Test("A sideways inner scroller takes a sideways gesture and its momentum, and no other")
    func sideways() throws {
      let nest = Nest(content: CGSize(width: 600, height: 100))
      defer { nest.close() }
      try nest.send(.began, across: -20)
      try nest.send(.changed, across: -20, down: 30)
      try nest.send(.ended)
      try nest.send(nil, momentum: .begin, across: -10)
      try nest.send(nil, momentum: .continuous, down: 10)
      try nest.send(nil, momentum: .end)
      #expect(nest.inner.taken.count == 6)
      #expect(nest.outer.taken.isEmpty)
      nest.inner.taken = []
      try nest.send(.began, down: 20)
      try nest.send(.changed, across: -30)
      try nest.send(.ended)
      try nest.send(nil, momentum: .begin, down: 10)
      try nest.send(nil, momentum: .end)
      #expect(nest.inner.taken.isEmpty)
      #expect(nest.outer.taken.count == 5)
    }

    @Test("A gesture that began elsewhere, momentum too, goes out over an inner scroller")
    func beganElsewhere() throws {
      let nest = Nest(content: CGSize(width: 600, height: 100))
      defer { nest.close() }
      try nest.send(.began, across: -20)
      try nest.send(.ended)
      nest.inner.taken = []
      nest.outer.scrollWheel(with: try Self.event(.began, down: 20))
      try nest.send(.changed, across: -30)
      try nest.send(.ended)
      try nest.send(nil, momentum: .begin, across: -10)
      try nest.send(nil, momentum: .end)
      #expect(nest.inner.taken.isEmpty)
      #expect(nest.outer.taken.count == 5)
    }

    @Test("A gesture that begins without moving goes where its first move points, from its start")
    func beginsStill() throws {
      let nest = Nest(content: CGSize(width: 600, height: 100))
      defer { nest.close() }
      try nest.send(.began)
      #expect(nest.inner.taken.isEmpty && nest.outer.taken.isEmpty)
      try nest.send(.changed, across: -20)
      try nest.send(.ended)
      #expect(nest.inner.taken == [.began, .changed, .ended])
      nest.inner.taken = []
      try nest.send(.began)
      try nest.send(.changed, down: 20)
      try nest.send(.ended)
      #expect(nest.inner.taken.isEmpty)
      #expect(nest.outer.taken == [.began, .changed, .ended])
    }

    @Test("Fitting content stays inline and wider content scrolls in an inner scroll view")
    func sidewaysContent() throws {
      SystemSideEffects.reset()
      func screen(width: CGFloat) -> OffscreenWindow<NSView> {
        let block = SizedContent(NSView(), width: width, height: 40)
        let column = NativeStack(views: [SidewaysScrollView(content: block)])
        return OffscreenWindow(column, width: 300, height: 200)
      }
      let narrow = screen(width: 100)
      defer { narrow.close() }
      #expect(!narrow.allViews.contains { $0 is NSScrollView })
      let wide = screen(width: 600)
      defer { wide.close() }
      let scroll = try #require(wide.allViews.compactMap { $0 as? InnerScrollView }.first)
      let scroller =
        scroll.scrollerStyle == .legacy
        ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
      #expect(scroll.frame.size == CGSize(width: 300, height: 40 + scroller))
      #expect(scroll.documentView?.frame.width == 600)
    }

    private static func event(_ phase: CGScrollPhase, down: Int32) throws -> NSEvent {
      let event = try #require(
        CGEvent(
          scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: down, wheel2: 0,
          wheel3: 0))
      event.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase.rawValue))
      return try #require(NSEvent(cgEvent: event))
    }
  }
#endif

#if os(iOS)
  @Suite("Bounded iOS scroll views", .serialized)
  @MainActor
  struct TouchInnerScrollViewTests {
    @Test(
      "Initial fitting sizes the viewport and allows reaching the end of overflowing content",
      arguments: [30, 500])
    func boundedHeight(contentHeight: Int) async throws {
      let height = CGFloat(contentHeight)
      let content = boundedScrollView(SizedContent(UIView(), height: height), maxHeight: 100)
      let measured = content.contentSizeThatFits(width: 200).height
      #expect(measured == min(100, height))
      let window = try InProcessWindow(view: UIView(), width: 320, height: 640)
      defer { window.close() }
      window.controller.view.addSubview(content)
      content.frame = CGRect(x: 0, y: 100, width: 200, height: measured)
      await window.settle()
      let scroll = try #require(window.views(UIScrollView.self).first)
      #expect(scroll.bounds.height == min(100, height))
      #expect(scroll.contentSize.height == height)
      scroll.scrollRectToVisible(CGRect(x: 0, y: height - 1, width: 1, height: 1), animated: false)
      #expect(abs(scroll.bounds.maxY - height) < 1)
    }
  }
#endif

@Suite("Terminal split")
struct TerminalSplitTests {
  private func defaults() throws -> UserDefaults {
    let name = "terminal-split-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defaults.removePersistentDomain(forName: name)
    return defaults
  }

  @Test("Splitting puts the new shell right of or below the focused pane, and focuses it")
  func splitting() throws {
    let right = try #require(TerminalSplitState.splitting(nil, with: "zsh_1", axis: .columns))
    #expect(
      right.layout
        == .split(
          axis: .columns, ratio: 0.5, first: .pane(.agent), second: .pane(.shell("zsh_1"))))
    #expect(right.focused == .shell("zsh_1"))
    let down = try #require(TerminalSplitState.splitting(right, with: "bash_2", axis: .rows))
    #expect(down.layout.keys == [.agent, .shell("zsh_1"), .shell("bash_2")])
    guard case .split(_, _, let first, let second) = down.layout else {
      Issue.record("not a split")
      return
    }
    #expect(first == .pane(.agent))
    #expect(
      second
        == .split(
          axis: .rows, ratio: 0.5, first: .pane(.shell("zsh_1")), second: .pane(.shell("bash_2"))))
    #expect(TerminalSplitState.splitting(down, with: "zsh_1", axis: .rows) == down)
  }

  @Test("Closing a pane gives its space to its sibling; one pane left is the unsplit view")
  func removing() throws {
    var state = try #require(TerminalSplitState.splitting(nil, with: "a", axis: .columns))
    state = try #require(TerminalSplitState.splitting(state, with: "b", axis: .rows))
    let closed = try #require(state.removing(.shell("b")))
    #expect(closed.layout.keys == [.agent, .shell("a")])
    #expect(closed.focused == .agent)
    #expect(closed.removing(.shell("a")) == nil)
  }

  @Test("A divider keeps each side within a quarter and three quarters of its split")
  func resizing() throws {
    let state = try #require(TerminalSplitState.splitting(nil, with: "a", axis: .columns))
    #expect(state.resizing(at: [], to: 0.9).layout.ratio == 0.75)
    #expect(state.resizing(at: [], to: 0.1).layout.ratio == 0.25)
    #expect(state.resizing(at: [], to: 0.6).layout.ratio == 0.6)
    #expect(TerminalSplitLayout.clamped(.nan) == 0.5)
    let geometry = state.layout.geometry(in: CGRect(x: 0, y: 0, width: 400, height: 300))
    #expect(geometry.panes.map(\.frame.width) == [200, 200])
    let divider = try #require(geometry.dividers.first)
    #expect(divider.offset == 200)
    #expect(divider.ratio(at: CGPoint(x: 300, y: 10)) == 0.75)
    #expect(divider.ratio(at: CGPoint(x: 390, y: 10)) == 0.75)
  }

  @Test("Pane cycling wraps in reading order")
  func cycling() throws {
    var state = try #require(TerminalSplitState.splitting(nil, with: "a", axis: .columns))
    state = try #require(TerminalSplitState.splitting(state, with: "b", axis: .rows))
    #expect(state.focused == .shell("b"))
    #expect(state.cycling(by: 1).focused == .agent)
    #expect(state.cycling(by: -1).focused == .shell("a"))
    #expect(state.focusing(.shell("gone")) == state)
  }

  @Test("A saved split comes back for the session; a malformed one restores unsplit")
  func persistence() throws {
    let defaults = try defaults()
    let panes = TerminalSplitPanes(sessionID: "conv_a", defaults: defaults)
    #expect(panes.state == nil)
    panes.split(with: "a", axis: .rows)
    panes.resize(at: [], to: 0.3)
    let restored = TerminalSplitPanes(sessionID: "conv_a", defaults: defaults)
    #expect(restored.state == panes.state)
    #expect(TerminalSplitPanes(sessionID: "conv_b", defaults: defaults).state == nil)
    defaults.set(Data("{}".utf8), forKey: TerminalSplitPanes.keyPrefix + "conv_c")
    #expect(TerminalSplitPanes(sessionID: "conv_c", defaults: defaults).state == nil)
    panes.remove(.shell("a"))
    #expect(defaults.data(forKey: TerminalSplitPanes.keyPrefix + "conv_a") == nil)
  }

  @Test("A shell pane goes when its terminal leaves the list, not before it is ever listed")
  func followingTheList() throws {
    let panes = TerminalSplitPanes(sessionID: "conv_a", defaults: try defaults())
    panes.split(with: "a", axis: .columns)
    panes.split(with: "b", axis: .columns)
    let restored = TerminalSplitPanes(sessionID: "conv_a", defaults: try defaults())
    restored.split(with: "x", axis: .columns)
    restored.follow(listedTerminalIDs: ["agent"])
    #expect(restored.state?.layout.keys.contains(.shell("x")) == true)
    panes.follow(listedTerminalIDs: ["agent", "a", "b"])
    panes.follow(listedTerminalIDs: ["agent", "a"])
    #expect(panes.state?.layout.keys == [.agent, .shell("a")])
    panes.follow(listedTerminalIDs: [])
    panes.follow(listedTerminalIDs: ["agent"])
    #expect(panes.state?.layout.keys == [.agent, .shell("a")])
    panes.prune(keeping: ["agent"])
    #expect(panes.state == nil)
  }

  @Test("The menu lists the split items for the session, enabled while the Terminal view shows")
  func commands() throws {
    let panes = TerminalSplitPanes(sessionID: "conv_a", defaults: try defaults())
    var splits: [(TerminalSplitAxis, String)] = []
    var closed: [TerminalPaneKey] = []
    let controls = TerminalSplitControls(
      panes: panes, shells: ["zsh", "bash"], isBusy: false,
      split: { splits.append(($0, $1)) }, close: { closed.append($0) })
    var hidden = SessionCommandActions()
    controls.addCommands(to: &hidden, isShown: false)
    #expect(hidden.offersTerminalSplit && hidden.splitTerminalRight == nil)
    var shown = SessionCommandActions()
    controls.addCommands(to: &shown, isShown: true)
    shown.splitTerminalDown?()
    #expect(splits.map(\.0) == [.rows] && splits.map(\.1) == ["zsh"])
    #expect(shown.closeTerminalPane == nil && shown.nextTerminalPane == nil)
    panes.split(with: "a", axis: .columns)
    var split = SessionCommandActions()
    controls.addCommands(to: &split, isShown: true)
    split.closeTerminalPane?()
    #expect(closed == [.shell("a")])
    split.nextTerminalPane?()
    #expect(panes.state?.focused == .agent)
  }
}

extension TerminalSplitLayout {
  fileprivate var ratio: Double? {
    if case .split(_, let ratio, _, _) = self { return ratio }
    return nil
  }
}

@Suite("Canvas geometry")
struct CanvasGeometryTests {
  private func card(_ id: String, left: Int, top: Int) -> CanvasCard {
    CanvasCard(id: id, title: id, state: .idle, workspace: "/repo", left: left, top: top)
  }

  @Test("The content spans every card plus a margin, wherever the cards sit")
  func bounds() {
    let geometry = CanvasGeometry(cards: [
      card("a", left: -320, top: 0), card("b", left: 320, top: 160),
    ])
    #expect(geometry.origin == CGPoint(x: -384, y: -64))
    #expect(geometry.size == CGSize(width: 640 + 280 + 128, height: 160 + 132 + 128))
    #expect(geometry.offset(of: card("a", left: -320, top: 0)) == CGSize(width: 64, height: 64))
  }

  @Test("Fitting never zooms past 1 and stays within the zoom range")
  func fit() {
    let geometry = CanvasGeometry(cards: [
      card("a", left: 0, top: 0), card("b", left: 3_200, top: 0),
    ])
    #expect(geometry.fitZoom(CGSize(width: 10_000, height: 10_000)) == 1)
    let zoom = geometry.fitZoom(CGSize(width: geometry.size.width / 2, height: 10_000))
    #expect(abs(zoom - 0.5) < 0.0001)
    #expect(geometry.fitZoom(CGSize(width: 1, height: 1)) == CanvasGeometry.minZoom)
    #expect(geometry.fitZoom(.zero) == 1)
  }

  @Test("A dragged card is drawn where it would land: the core's grid point, halves up")
  func snapsWhileDragging() {
    #expect(CanvasGeometry.snapped(0, by: 47) == 32)
    #expect(CanvasGeometry.snapped(0, by: 48) == 64)
    #expect(CanvasGeometry.snapped(0, by: -16) == 0)
    #expect(CanvasGeometry.snapped(0, by: -17) == -32)
    #expect(CanvasGeometry.snapped(320, by: 15.4) == 320)
    #expect(CanvasGeometry.snapped(.max, by: 10) == CanvasGeometry.maxCoordinate)
    #expect(CanvasGeometry.snapped(.min, by: .nan) == -CanvasGeometry.maxCoordinate)
    #expect(
      CanvasGeometry.snappedOffset(left: 64, top: 0, by: CGSize(width: 50, height: -20))
        == CGSize(width: 64, height: -32))
  }

  @Test("A resize keeps the view's middle where it was")
  func recenters() {
    let origin = CGPoint(x: 500, y: 300)
    #expect(
      CanvasGeometry.recentered(
        origin, from: CGSize(width: 800, height: 600), to: CGSize(width: 1_000, height: 500))
        == CGPoint(x: 400, y: 350))
    #expect(
      CanvasGeometry.recentered(
        CGPoint(x: 20, y: 0), from: CGSize(width: 800, height: 600),
        to: CGSize(width: 1_200, height: 600)) == .zero)
  }

  @Test("Only a scroll the board's own layout didn't cause is the user's")
  func userScrolls() {
    let content = CGSize(width: 4_000, height: 3_000)
    let view = CGSize(width: 800, height: 600)
    func scroll(_ left: CGFloat, _ top: CGFloat, content: CGSize = content) -> CanvasScroll {
      CanvasScroll(
        offset: CGPoint(x: left, y: top), content: content, container: view,
        visible: CGRect(x: left, y: top, width: view.width, height: view.height))
    }
    #expect(CanvasGeometry.isUserScroll(from: scroll(0, 0), to: scroll(0, 120)))
    #expect(!CanvasGeometry.isUserScroll(from: scroll(0, 0), to: scroll(0, 0)))
    #expect(
      !CanvasGeometry.isUserScroll(
        from: scroll(0, 0), to: scroll(40, 0, content: CGSize(width: 5_000, height: 3_000))))
    let small = CGSize(width: 1_000, height: 700)
    #expect(
      !CanvasGeometry.isUserScroll(
        from: scroll(900, 600, content: small), to: scroll(200, 100, content: small)))
  }
}
