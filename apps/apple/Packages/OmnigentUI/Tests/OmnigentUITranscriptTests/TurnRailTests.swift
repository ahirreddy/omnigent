import Foundation
import Testing

@testable import OmnigentUIComponents

#if os(iOS)
  import OmnigentViewTesting
  import OmnigentPlatform
  import UIKit
#endif

@Suite("Turn rail")
@MainActor
struct TurnRailTests {
  /// The address of the array's buffer, to tell a kept array from an equal copy.
  private func storage<Element>(_ array: [Element]) -> Int {
    array.withUnsafeBufferPointer { Int(bitPattern: $0.baseAddress) }
  }

  @Test("one turn per user message, in order, with its text")
  func turnsFollowUserMessages() {
    let memo = TranscriptLayoutMemo()
    let state = TranscriptMemoTests.conversation(rows: TranscriptMemoTests.rows)
    #expect(
      memo.turns(for: state) == [
        TranscriptTurn(id: "u1", text: "Fix the bug"),
        TranscriptTurn(id: "u2", text: "And add tests"),
      ])
  }

  @Test("a streamed delta keeps the same turns array; a new message replaces it")
  func streamingKeepsTurns() {
    var rows = TranscriptBenchmarks.rows(turns: 30)
    rows[rows.count - 1].isStreaming = true
    let memo = TranscriptLayoutMemo()
    var state = TranscriptBenchmarks.conversation(rows, running: true)
    let first = memo.turns(for: state)
    #expect(first.count == 30)
    for word in ["more", "words", "here"] {
      state.rows[state.rows.count - 1].text += " \(word)"
      let streamed = memo.turns(for: state)
      #expect(storage(streamed) == storage(first))
    }
    #expect(memo.prefixReuses == 3)

    state.rows.append(Row(id: "u31", role: .user, text: "Next"))
    let grown = memo.turns(for: state)
    #expect(grown.count == 31)
    #expect(grown.last == TranscriptTurn(id: "u31", text: "Next"))
  }

  @Test("the active turn owns the middle of the visible rows")
  func activeTurn() {
    let order = ["u1", "a1", "u2", "a2", "w2", "u3", "a3"]
    let turns: Set = ["u1", "u2", "u3"]
    let active = { (order: [String], visible: Set<String>) in
      TurnRailModel.activeTurn(order: order, turns: turns, visible: visible)
    }
    #expect(active(order, ["a2", "w2", "u3"]) == "u2")
    #expect(active(order, ["u3", "a3"]) == "u3")
    // Rows above the first turn belong to it.
    #expect(active(["top"] + order, ["top"]) == "u1")
    #expect(active(order, []) == nil)
  }

  @Test("the kept places find the active turn the walk over every row finds")
  func placesMatchTheWalk() {
    for round in 0..<300 {
      var order = (0..<Int.random(in: 0...40)).map { "r\($0)" }
      // A repeated id takes the walk; the places are only for unique ids.
      if round.isMultiple(of: 10), let repeated = order.randomElement() { order.append(repeated) }
      let turns = order.filter { _ in Bool.random() }.map { TranscriptTurn(id: $0, text: $0) }
      let visible = Set(order.filter { _ in Int.random(in: 0..<4) == 0 } + ["offscreen"])
      let places = TurnPlaces(order: order, turns: turns)
      let walk = TurnRailModel.activeTurn(
        order: order, turns: Set(turns.map(\.id)), visible: visible)
      #expect(places.activeTurn(visible: visible) == walk, "\(order) \(turns) \(visible)")
    }
  }

  @Test("the model finds the active turn again when the rows or the turns change")
  func activeTurnFollowsNewOrder() {
    let model = TurnRailModel()
    model.setTurns([TranscriptTurn(id: "u1", text: "a"), TranscriptTurn(id: "u2", text: "b")])
    model.setActive(order: ["u1", "a1", "u2", "a2"], visible: ["a1"])
    #expect(model.activeID == "u1")
    model.setActive(order: ["u1", "a1", "u2", "a2"], visible: ["a2"])
    #expect(model.activeID == "u2")
    // Older rows above: the same visible row now sits under another turn.
    model.setTurns([
      TranscriptTurn(id: "u0", text: "z"), TranscriptTurn(id: "u1", text: "a"),
      TranscriptTurn(id: "u2", text: "b"),
    ])
    model.setActive(order: ["u0", "a0", "u1", "a1", "u2", "a2"], visible: ["a0"])
    #expect(model.activeID == "u0")
  }

  @Test("the rows' ids are the same array until the layout or the style changes")
  func rowIDsAreKept() {
    let memo = TranscriptLayoutMemo()
    var state = TranscriptMemoTests.conversation(rows: TranscriptMemoTests.rows)
    let ids = memo.rowIDs(for: state, isCLI: false)
    #expect(ids == memo.entries(for: state).map(\.id))
    #expect(storage(memo.rowIDs(for: state, isCLI: false)) == storage(ids))
    #expect(memo.rowIDs(for: state, isCLI: true) == memo.blocks(for: state).map(\.id))

    state.rows.append(Row(id: "u3", role: .user, text: "One more"))
    #expect(memo.rowIDs(for: state, isCLI: false) == memo.entries(for: state).map(\.id))
  }

  @Test("the preview is the first answer after the turn, never the next turn's")
  func responsePreview() {
    let memo = TranscriptLayoutMemo()
    var rows = TranscriptMemoTests.rows
    rows.insert(Row(id: "u0", role: .user, text: "Hello"), at: 0)
    let state = TranscriptMemoTests.conversation(rows: rows)
    let entries = memo.entries(for: state)
    for isCLI in [false, true] {
      var model = TranscriptTableModel()
      _ = model.replaceRows(memo.tableRows(for: state, isCLI: isCLI, offersOlder: false))
      for (id, expected) in [("u1", "Looking"), ("u0", ""), ("missing", "")] {
        #expect(TurnRailModel.responsePreview(after: id, in: entries) == expected)
        #expect(model.responsePreview(after: id) == expected)
      }
    }
  }

  @Test("publishing equal turns or the same active turn changes nothing")
  func modelGuards() {
    let model = TurnRailModel()
    let turns = [TranscriptTurn(id: "u1", text: "a"), TranscriptTurn(id: "u2", text: "b")]
    model.setTurns(turns)
    model.setActive("u1")
    #expect(model.turns == turns)
    #expect(model.activeID == "u1")
  }
}

extension TurnRailTests {
  private func rail(_ ids: Range<Int>, active: Int, hovering: Bool = false) -> TurnRailContent {
    let turns = ids.map { TranscriptTurn(id: String($0), text: "Turn \($0)") }
    let model = TurnRailModel()
    model.setTurns(turns)
    return TurnRailContent(
      turns: model.turns, indices: model.indices, activeID: String(active),
      hoveredID: hovering ? "0" : nil, jump: { _ in }, offsetChanged: { _ in }, loadOlder: {})
  }

  @Test("Following waits for layout, centers the active turn and clamps at either end")
  func nativeFollow() {
    var follow = TurnRailFollow()
    let initial = rail(0..<100, active: 50)
    #expect(follow.target(for: initial, offset: 0, height: 0, scrolling: false) == nil)
    #expect(follow.target(for: initial, offset: 0, height: 288, scrolling: false) == 284)
    #expect(follow.target(for: initial, offset: 129, height: 288, scrolling: false) == nil)
    #expect(
      follow.target(for: rail(0..<100, active: 99), offset: 129, height: 288, scrolling: false)
        == 560)
    #expect(
      follow.target(for: rail(0..<100, active: 0), offset: 560, height: 288, scrolling: false) == 0)
  }

  @Test(
    "A page arriving after a gesture preserves the reader's offset until the active turn changes")
  func pageAfterScrolling() {
    var follow = TurnRailFollow()
    let initial = rail(0..<150, active: 80)
    _ = follow.target(for: initial, offset: 0, height: 288, scrolling: false)
    let paged = rail(-40..<150, active: 80)
    #expect(follow.target(for: paged, offset: 22, height: 288, scrolling: false) == 342)
    #expect(follow.target(for: paged, offset: 342, height: 288, scrolling: false) == nil)
    let jumped = rail(-40..<150, active: 81)
    #expect(follow.target(for: jumped, offset: 342, height: 288, scrolling: false) == 852)
  }

  @Test("Scroll callbacks between pointer events use the latest native offset")
  @MainActor func pointerTracksNativeViewport() async {
    let pointer = TurnRailPointer()
    pointer.scrolled(to: TurnRail.pitch)
    #expect(pointer.hit == nil)
    pointer.move(to: TurnRail.fade + TurnRail.pitch / 2)
    #expect(pointer.hit?.index == 1)
    pointer.scrolled(to: 2 * TurnRail.pitch)
    pointer.scrolled(to: 3 * TurnRail.pitch)
    await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
    #expect(pointer.hit == .init(index: 3, centerY: TurnRail.fade + TurnRail.pitch / 2))
    pointer.scrolled(to: 4 * TurnRail.pitch)
    pointer.move(to: nil)
    await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
    #expect(pointer.hit == nil)
  }

  @Test("Paging holds the visible turns while the reader scrolls or previews another turn")
  func nativePageAnchor() {
    var follow = TurnRailFollow()
    let initial = rail(0..<160, active: 0)
    #expect(follow.target(for: initial, offset: 0, height: 288, scrolling: false) == nil)
    let scrolled = rail(-40..<160, active: 75)
    #expect(follow.target(for: scrolled, offset: 22, height: 288, scrolling: true) == 342)
    #expect(follow.target(for: scrolled, offset: 342, height: 288, scrolling: false) == nil)
    let hovered = rail(-60..<160, active: 110, hovering: true)
    #expect(follow.target(for: hovered, offset: 342, height: 288, scrolling: false) == 502)
    #expect(hovered.markedID == nil)
    #expect(scrolled.markedID == "75")
    #expect(
      follow.target(for: rail(-60..<162, active: 110), offset: 502, height: 288, scrolling: false)
        == nil)
  }

  #if os(iOS)
    @Test("An iPad rail leaves chat touches alone and disappears in a compact pane")
    func nativeOverlay() throws {
      let parent = UIView(frame: CGRect(x: 0, y: 0, width: 600, height: 400))
      let surface = TurnRailSurface(frame: .zero)
      let model = TurnRailModel()
      let source = TurnRail(model: model, jump: { _ in }, preview: { $0 }, loadOlder: {})
      var environment = NativeViewContext()
      environment.layoutWidth = .regular
      surface.mount(source, in: parent, environment: environment)
      #expect(surface.isHidden)
      model.setTurns(rail(0..<10, active: 0).turns)
      let scroll = try #require(surface.subviews.compactMap { $0 as? TurnRailMobileScroll }.first)
      #expect(scroll.frame.midY == parent.bounds.midY)
      #expect(surface.point(inside: CGPoint(x: 8, y: 200), with: nil))
      #expect(!surface.point(inside: CGPoint(x: 80, y: 200), with: nil))
      environment.layoutDirection = .rightToLeft
      surface.mount(source, in: parent, environment: environment)
      #expect(scroll.frame.maxX == parent.bounds.maxX)
      #expect(surface.point(inside: CGPoint(x: 592, y: 200), with: nil))
      #expect(!surface.point(inside: CGPoint(x: 8, y: 200), with: nil))
      environment.layoutWidth = .compact
      surface.mount(source, in: parent, environment: environment)
      #expect(surface.superview == nil && model.surface == nil)
    }

    @Test("Short iPad histories can be pulled for earlier turns")
    func nativeShortHistory() throws {
      let view = TurnRailMobileScroll()
      let content = rail(0..<2, active: 0)
      let window = try InProcessWindow(
        view: view, width: TurnRail.width, height: content.documentHeight)
      defer { window.close() }
      view.show(content, enabled: true, reduceMotion: true)
      view.layoutIfNeeded()
      let scroll = try #require(window.views(UIScrollView.self).first)
      let document = try #require(window.views(TurnRailMobileTicks.self).first)
      #expect(document.accessibilityElementCount() == 2)
      #expect(
        scroll.alwaysBounceVertical && !scroll.scrollsToTop && !scroll.showsVerticalScrollIndicator)
    }

    @Test("Paging preserves the active tick and the VoiceOver target throughout a long history")
    func nativeTouchTarget() throws {
      let view = TurnRailMobileScroll()
      let window = try InProcessWindow(view: view, width: TurnRail.width, height: 288)
      defer { window.close() }
      let document = try #require(window.views(TurnRailMobileTicks.self).first)
      let scroll = try #require(window.views(UIScrollView.self).first)
      var jumps: [String] = []
      func show(_ ids: Range<Int>, enabled: Bool) {
        let model = rail(ids, active: 750)
        let content = TurnRailContent(
          turns: model.turns, indices: model.indices, activeID: model.activeID,
          hoveredID: nil, jump: { jumps.append($0) }, offsetChanged: { _ in }, loadOlder: {})
        view.show(content, enabled: enabled, reduceMotion: true)
        view.layoutIfNeeded()
      }
      show(0..<1500, enabled: true)
      let active = try #require(document.accessibilityElement(at: 750) as? UIAccessibilityElement)
      let distant = try #require(document.accessibilityElement(at: 1490) as? UIAccessibilityElement)
      let button = try #require(
        window.views(UIButton.self).first {
          $0.accessibilityIdentifier == TurnRailContent.identifier("750")
        })
      let previousY = button.convert(button.bounds, to: scroll.superview).midY
      #expect(active.accessibilityTraits.contains(.selected))
      #expect(distant.accessibilityLabel == TurnRailContent.label("Turn 1490"))
      button.sendActions(for: .primaryActionTriggered)
      show(-100..<1500, enabled: true)
      #expect(document.accessibilityElementCount() == 1600)
      #expect(document.index(ofAccessibilityElement: distant) == 1590)
      #expect(document.accessibilityElement(at: 1590) as? UIAccessibilityElement === distant)
      #expect(document.accessibilityElement(at: 850) as? UIAccessibilityElement === active)
      #expect(abs(button.convert(button.bounds, to: scroll.superview).midY - previousY) < 1)
      #expect(window.views(UIButton.self).count < 50)
      #expect(distant.accessibilityActivate())
      show(-100..<1500, enabled: false)
      #expect(distant.accessibilityTraits.contains(.notEnabled))
      #expect(!distant.accessibilityActivate())
      distant.accessibilityElementDidBecomeFocused()
      #expect(scroll.bounds.contains(distant.accessibilityFrameInContainerSpace))
      let nowVisible = try #require(
        window.views(UIButton.self).first {
          $0.accessibilityIdentifier == TurnRailContent.identifier("1490")
        })
      nowVisible.sendActions(for: .primaryActionTriggered)
      #expect(jumps == ["750", "1490"])
      show(0..<3, enabled: true)
      #expect(abs(scroll.contentOffset.y) < 1)
      #expect(window.views(UIButton.self).count == 3)
      #expect(document.index(ofAccessibilityElement: distant) == NSNotFound)
      #expect(!distant.accessibilityActivate())
    }

    @Test("Repeated turn IDs keep distinct accessible rows and follow the current action")
    func repeatedTurnAccessibility() throws {
      let view = TurnRailMobileScroll()
      let window = try InProcessWindow(view: view, width: TurnRail.width, height: 288)
      defer { window.close() }
      let document = try #require(window.views(TurnRailMobileTicks.self).first)
      let turns = ["First", "Second"].map { TranscriptTurn(id: "repeat", text: $0) }
      let model = TurnRailModel()
      model.setTurns(turns)
      var jumps = [String]()
      func show(prefix: String) {
        view.show(
          TurnRailContent(
            turns: turns, indices: model.indices, activeID: nil, hoveredID: nil,
            jump: { jumps.append(prefix + $0) }, offsetChanged: { _ in }, loadOlder: {}),
          enabled: true, reduceMotion: true)
        view.layoutIfNeeded()
      }
      show(prefix: "old-")
      let first = try #require(document.accessibilityElement(at: 0) as? UIAccessibilityElement)
      let second = try #require(document.accessibilityElement(at: 1) as? UIAccessibilityElement)
      #expect(first !== second)
      #expect(second.accessibilityLabel == TurnRailContent.label("Second"))
      #expect(document.index(ofAccessibilityElement: second) == 1)
      document.semanticContentAttribute = .forceRightToLeft
      show(prefix: "latest-")
      #expect(second.accessibilityFrameInContainerSpace.minX == 0)
      #expect(second.accessibilityActivate())
      #expect(jumps == ["latest-repeat"])
    }
  #endif
}
