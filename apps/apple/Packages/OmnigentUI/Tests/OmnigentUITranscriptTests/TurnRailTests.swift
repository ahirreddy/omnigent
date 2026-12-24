import enum OmnigentCoreFFI.RowRole
import Foundation
import Testing

@testable import OmnigentUIComponents

#if os(macOS)
  import AppKit
  import Observation
  import OmnigentPlatform
  import OmnigentViewTesting

  @testable import OmnigentUITestSupport
#elseif os(iOS)
  import OmnigentPlatform
  import OmnigentViewTesting
  import UIKit
#endif

@Suite("Turn rail")
@MainActor
struct TurnRailTests {
  private func storage<Element>(_ array: [Element]) -> Int {
    array.withUnsafeBufferPointer { Int(bitPattern: $0.baseAddress) }
  }

  private func rail(_ ids: Range<Int>, active: Int, hovering: Bool = false) -> TurnRailContent {
    let turns = ids.map { TranscriptTurn(id: String($0), text: "Turn \($0)") }
    let model = TurnRailModel()
    model.setTurns(turns)
    return TurnRailContent(
      turns: model.turns, indices: model.indices, activeID: String(active),
      hoveredID: hovering ? "0" : nil, jump: { _ in }, offsetChanged: { _ in }, loadOlder: {})
  }

  @Test("turns follow user messages, keep identity during streaming, and resolve response previews")
  func turnsAndPreviews() {
    var rows = TranscriptBenchmarks.rows(turns: 30)
    rows[rows.count - 1].isStreaming = true
    let memo = TranscriptLayoutMemo()
    var state = TranscriptBenchmarks.conversation(rows, running: true)
    let first = memo.turns(for: state)
    #expect(first.count == 30)
    for word in ["more", "words", "here"] {
      state.rows[state.rows.count - 1].text += " \(word)"
      #expect(storage(memo.turns(for: state)) == storage(first))
    }
    state.rows.append(Row(id: "u31", role: .user, text: "Next"))
    #expect(memo.turns(for: state).last == TranscriptTurn(id: "u31", text: "Next"))

    let simple = TranscriptMemoTests.conversation(rows: TranscriptMemoTests.rows)
    let entries = memo.entries(for: simple)
    #expect(TurnRailModel.responsePreview(after: "u1", in: entries) == "Looking")
    #expect(TurnRailModel.responsePreview(after: "missing", in: entries).isEmpty)
  }

  @Test("active turn matches full walk across random visibility and prepended history")
  func activeTurnAndPlaces() {
    for round in 0..<100 {
      var order = (0..<Int.random(in: 0...40)).map { "r\($0)" }
      if round.isMultiple(of: 10), let repeated = order.randomElement() { order.append(repeated) }
      let turns = order.filter { _ in Bool.random() }.map { TranscriptTurn(id: $0, text: $0) }
      let visible = Set(order.filter { _ in Int.random(in: 0..<4) == 0 } + ["offscreen"])
      let places = TurnPlaces(order: order, turns: turns)
      let walk = TurnRailModel.activeTurn(
        order: order, turns: Set(turns.map(\.id)), visible: visible)
      #expect(places.activeTurn(visible: visible) == walk)
    }

    let model = TurnRailModel()
    model.setTurns([
      TranscriptTurn(id: "u0", text: "z"), TranscriptTurn(id: "u1", text: "a"),
      TranscriptTurn(id: "u2", text: "b"),
    ])
    model.setActive(order: ["u0", "a0", "u1", "a1", "u2", "a2"], visible: ["a0"])
    #expect(model.activeID == "u0")
  }

  @Test("following centers the active turn, clamps at ends, and preserves offset across paging")
  func nativeFollowAndPaging() {
    var follow = TurnRailFollow()
    let initial = rail(0..<100, active: 50)
    #expect(follow.target(for: initial, offset: 0, height: 0, scrolling: false) == nil)
    #expect(follow.target(for: initial, offset: 0, height: 288, scrolling: false) == 284)
    #expect(
      follow.target(for: rail(0..<100, active: 99), offset: 129, height: 288, scrolling: false)
        == 560)
    #expect(
      follow.target(for: rail(0..<100, active: 0), offset: 560, height: 288, scrolling: false) == 0)

    var pagedFollow = TurnRailFollow()
    _ = pagedFollow.target(for: rail(0..<150, active: 80), offset: 0, height: 288, scrolling: false)
    #expect(
      pagedFollow.target(for: rail(-40..<150, active: 80), offset: 22, height: 288, scrolling: false)
        == 342)
    #expect(
      pagedFollow.target(
        for: rail(-40..<150, active: 81), offset: 342, height: 288, scrolling: false) == 852)
  }

  @Test("following holds still while hovered or scrolling, yet shifts with prepended history")
  func followHoldsWhileHoveredOrScrolling() {
    var follow = TurnRailFollow()
    _ = follow.target(for: rail(0..<100, active: 10), offset: 0, height: 288, scrolling: false)
    #expect(
      follow.target(for: rail(0..<100, active: 60), offset: 40, height: 288, scrolling: false)
        == 364)
    #expect(
      follow.target(
        for: rail(0..<100, active: 80, hovering: true), offset: 364, height: 288, scrolling: false)
        == nil)
    #expect(
      follow.target(for: rail(0..<100, active: 90), offset: 364, height: 288, scrolling: true) == nil)
    #expect(
      follow.target(
        for: rail(-20..<100, active: 90, hovering: true), offset: 100, height: 288, scrolling: false)
        == 100 + 20 * TurnRail.pitch)
  }

  @Test("pointer hit tracks native viewport scrolling and clears when leaving the gutter")
  func pointerTracksViewportScroll() async throws {
    let pointer = TurnRailPointer()
    var notifications = 0
    pointer.changed = { notifications += 1 }
    let locationY = TurnRail.fade + 2.5 * TurnRail.pitch
    pointer.move(to: locationY)
    #expect(pointer.hit == TurnRailPointer.Hit(index: 2, centerY: locationY))
    #expect(notifications == 1)

    pointer.scrolled(to: 5 * TurnRail.pitch)
    pointer.scrolled(to: 10 * TurnRail.pitch)
    try await Task.sleep(for: .milliseconds(50))
    #expect(pointer.hit == TurnRailPointer.Hit(index: 12, centerY: locationY))
    #expect(notifications == 2)

    pointer.move(to: nil)
    #expect(pointer.hit == nil && notifications == 3)
  }

  #if os(iOS)
    @Test("An iPad rail leaves chat touches alone, disappears in compact, and preserves paging target")
    func mobileRailOverlayAndPaging() throws {
      let parent = UIView(frame: CGRect(x: 0, y: 0, width: 600, height: 400))
      let surface = TurnRailSurface(frame: .zero)
      let model = TurnRailModel()
      let source = TurnRail(model: model, jump: { _ in }, preview: { $0 }, loadOlder: {})
      var environment = NativeViewContext()
      environment.layoutWidth = .regular
      surface.mount(source, in: parent, environment: environment)
      model.setTurns(rail(0..<10, active: 0).turns)
      #expect(surface.point(inside: CGPoint(x: 8, y: 200), with: nil))
      #expect(!surface.point(inside: CGPoint(x: 80, y: 200), with: nil))
      environment.layoutWidth = .compact
      surface.mount(source, in: parent, environment: environment)
      #expect(surface.superview == nil && model.surface == nil)

      let view = TurnRailMobileScroll()
      let window = try InProcessWindow(view: view, width: TurnRail.width, height: 288)
      defer { window.close() }
      let document = try #require(window.views(TurnRailMobileTicks.self).first)
      var jumps: [String] = []
      func show(_ ids: Range<Int>) {
        let content = rail(ids, active: 750)
        view.show(
          TurnRailContent(
            turns: content.turns, indices: content.indices, activeID: content.activeID,
            hoveredID: nil, jump: { jumps.append($0) }, offsetChanged: { _ in }, loadOlder: {}),
          enabled: true, reduceMotion: true)
        view.layoutIfNeeded()
      }
      show(0..<1500)
      let distant = try #require(document.accessibilityElement(at: 1490) as? UIAccessibilityElement)
      show(-100..<1500)
      #expect(document.index(ofAccessibilityElement: distant) == 1590)
      #expect(window.views(UIButton.self).count < 50)
      #expect(distant.accessibilityActivate() && jumps == ["1490"])
    }

    @Test("Repeated turn IDs keep distinct mobile tick accessibility elements")
    func repeatedTurnAccessibility() throws {
      let view = TurnRailMobileScroll()
      let window = try InProcessWindow(view: view, width: TurnRail.width, height: 288)
      defer { window.close() }
      let document = try #require(window.views(TurnRailMobileTicks.self).first)
      let repeated = [
        TranscriptTurn(id: "dup", text: "First copy"),
        TranscriptTurn(id: "mid", text: "Middle"),
        TranscriptTurn(id: "dup", text: "Second copy"),
      ]
      let model = TurnRailModel()
      model.setTurns(repeated)
      view.show(
        TurnRailContent(
          turns: model.turns, indices: model.indices, activeID: "mid", hoveredID: nil,
          jump: { _ in }, offsetChanged: { _ in }, loadOlder: {}),
        enabled: true, reduceMotion: true)
      view.layoutIfNeeded()
      #expect(document.accessibilityElementCount() == 3)
      let first = try #require(document.accessibilityElement(at: 0) as? UIAccessibilityElement)
      let third = try #require(document.accessibilityElement(at: 2) as? UIAccessibilityElement)
      #expect(first !== third)
      #expect(document.index(ofAccessibilityElement: first) == 0)
      #expect(document.index(ofAccessibilityElement: third) == 2)
    }
  #endif
}

#if os(macOS)
  extension OffscreenWindow {
    func railShows(_ text: String) -> Bool {
      guard let surface = allViews.compactMap({ $0 as? TurnRailSurface }).first else {
        return false
      }
      return drawnViews.compactMap { $0 as? NSTextField }.contains {
        $0.isDescendant(of: surface) && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty
          && $0.stringValue.contains(text)
      }
    }

    func hoverRail(_ point: CGPoint?) throws {
      let surface = try #require(allViews.compactMap { $0 as? TurnRailSurface }.first)
      let location = point.map {
        let fromTop = CGPoint(x: $0.x, y: host.isFlipped ? $0.y : host.bounds.height - $0.y)
        return surface.convert(fromTop, from: host)
      }
      try surface.hoveredByPointer(location != nil, at: location)
      settle()
    }
  }

  @MainActor
  @Observable
  private final class RailJumpTarget {
    var name = "first"
    @ObservationIgnored var jumps: [String] = []
    @ObservationIgnored var olderLoads = 0
  }

  private final class RailHost: NativeLayoutView {
    private let observation = NativeObservation()
    private let surface = TurnRailSurface(frame: .zero)
    private var railHeight: CGFloat = 0

    init(target: RailJumpTarget, model: TurnRailModel) {
      super.init(frame: .zero)
      addSubview(surface)
      observation.start {
        target.name
      } deliver: { [weak self] name in
        guard let self else { return }
        let rail = TurnRail(
          model: model, jump: { target.jumps.append("\(name) \($0)") },
          preview: { "Reply to " + $0 }, loadOlder: { target.olderLoads += 1 })
        railHeight = rail.height
        surface.show(rail, environment: NativeViewContext(view: self))
        requestLayout()
      }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func arrange(in rect: CGRect) {
      surface.place(in: CGRect(x: 0, y: 0, width: rect.width, height: railHeight))
    }
  }

  @Suite("Turn rail: clicks and paging", .serialized)
  @MainActor
  struct TurnRailClickTests {
    private func tick(_ index: Int) -> CGPoint {
      CGPoint(
        x: Theme.Spacing.small + 8,
        y: TurnRail.fade + (CGFloat(index) + 0.5) * TurnRail.pitch)
    }

    @Test("a tick jumps with the transcript's latest jump, not the one it was built with")
    func tickUsesTheLatestJump() async throws {
      let target = RailJumpTarget()
      let model = TurnRailModel()
      model.setTurns([
        TranscriptTurn(id: "u1", text: "Fix the bug"),
        TranscriptTurn(id: "u2", text: "And add tests"),
        TranscriptTurn(id: "u3", text: "Ship it"),
      ])
      let screen = OffscreenWindow(RailHost(target: target, model: model), width: 400, height: 300)
      defer { screen.close() }

      try screen.click(tick(1))
      #expect(target.jumps == ["first u2"])
      target.name = "second"
      try await letTasksRun(screen)
      try screen.click(tick(2))
      #expect(target.jumps == ["first u2", "second u3"])
    }

    @Test("Paging retains a focused turn and creates buttons only near the viewport")
    func pagingKeepsKeyboardTarget() throws {
      let target = RailJumpTarget()
      let model = TurnRailModel()
      model.setTurns((0..<512).map { TranscriptTurn(id: "u\($0)", text: "Turn \($0)") })
      let screen = OffscreenWindow(RailHost(target: target, model: model), width: 400, height: 400)
      defer { screen.close() }
      model.setActive("u256")
      screen.settle()
      func buttons() -> [NSButton] {
        screen.allViews.compactMap { $0 as? NSButton }.filter {
          $0.accessibilityIdentifier().hasPrefix("turn-rail-tick-")
        }
      }
      let old = try #require(
        buttons().first { $0.accessibilityIdentifier() == "turn-rail-tick-u256" })
      #expect(screen.window.makeFirstResponder(old))
      let localFrame = old.frame
      model.setTurns(
        (-50..<0).map { TranscriptTurn(id: "u\($0)", text: "Turn \($0)") } + model.turns)
      screen.settle()
      #expect(buttons().count < 150 && old.frame == localFrame)
      try screen.press(keyCode: 49, characters: " ")
      #expect(target.jumps == ["first u256"])
    }

    @Test("scrolling the rail up to its top pages in older history; a layout's move does not")
    func scrollingToTheTopLoadsOlder() throws {
      let target = RailJumpTarget()
      let model = TurnRailModel()
      model.setTurns((0..<80).map { TranscriptTurn(id: "u\($0)", text: "Turn \($0)") })
      let screen = OffscreenWindow(RailHost(target: target, model: model), width: 400, height: 400)
      defer { screen.close() }
      let rail = try #require(screen.allViews.compactMap { $0 as? TurnRailMacScroll }.first)
      func scroll(to offset: CGFloat) {
        rail.contentView.scroll(to: NSPoint(x: 0, y: offset))
        rail.reflectScrolledClipView(rail.contentView)
        screen.settle()
      }
      scroll(to: 200)
      scroll(to: 0)
      #expect(target.olderLoads == 0)

      scroll(to: 200)
      screen.liveScroll(rail, began: true)
      scroll(to: 0)
      screen.liveScroll(rail, began: false)
      #expect(target.olderLoads > 0)
    }

    @Test("The rail releases hidden turns and leaves content outside the gutter interactive")
    func hideAndRestore() throws {
      let model = TurnRailModel()
      let turns = (0..<4).map { TranscriptTurn(id: "u\($0)", text: "Turn \($0)") }
      let navigation = MacTranscriptNavigation.Buttons(
        frame: CGRect(x: 0, y: 0, width: 540, height: 320))
      let surface = navigation.turns
      let rail = TurnRail(model: model, jump: { _ in }, preview: { $0 }, loadOlder: {})
      var environment = NativeViewContext()
      environment.layoutWidth = .regular
      surface.mount(rail, in: navigation, environment: environment)
      model.setTurns(turns)
      let scroll = try #require(surface.subviews.compactMap { $0 as? TurnRailMacScroll }.first)
      #expect(surface.hitTest(CGPoint(x: 200, y: scroll.frame.midY)) == nil)
      model.setTurns([turns[0]])
      #expect(surface.isHidden && surface.subviews.isEmpty)
      model.setTurns(turns)
      #expect(!surface.isHidden && surface.subviews.count == 1)
      environment.layoutWidth = .compact
      surface.mount(rail, in: navigation, environment: environment)
      #expect(model.surface == nil && surface.isHidden && surface.subviews.isEmpty)
    }

    @Test("Hovering reveals the turn preview, follows scroll under the pointer, and clears on exit")
    func hoverPreviewAndScrollingUnderPointer() async throws {
      let target = RailJumpTarget()
      let model = TurnRailModel()
      model.setTurns((0..<80).map { TranscriptTurn(id: "u\($0)", text: "Turn \($0)") })
      let screen = OffscreenWindow(RailHost(target: target, model: model), width: 400, height: 300)
      defer { screen.close() }
      let scroll = try #require(screen.allViews.compactMap { $0 as? TurnRailMacScroll }.first)

      try screen.hoverRail(tick(2))
      #expect(screen.railShows("Turn 2") && screen.railShows("Reply to u2"))

      scroll.contentView.scroll(to: NSPoint(x: 0, y: 10 * TurnRail.pitch))
      scroll.reflectScrolledClipView(scroll.contentView)
      try await letTasksRun(screen)
      #expect(screen.railShows("Turn 12") && !screen.railShows("Turn 2"))

      try screen.hoverRail(nil)
      #expect(!screen.railShows("Turn 12"))
    }
  }
#endif
