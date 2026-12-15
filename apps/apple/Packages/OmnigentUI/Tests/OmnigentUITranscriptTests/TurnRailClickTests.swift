#if os(macOS)
  import AppKit
  import Observation
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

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

  /// What the rail's host captures in the jump it hands the rail, and the jumps it heard.
  @MainActor
  @Observable
  private final class RailJumpTarget {
    var name = "first"
    @ObservationIgnored var jumps: [String] = []
    @ObservationIgnored var olderLoads = 0
  }

  /// A transcript's stand-in: it gives the rail a new jump whenever `name` changes, and nothing
  /// else about the ticks changes with it.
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

  @Suite("Turn rail: clicks", .serialized)
  @MainActor
  struct TurnRailClickTests {
    /// The middle of a tick, from the rail's top left.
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

      // Only the jump is new: the ticks' turns, hover and active turn are as they were.
      target.name = "second"
      try await letTasksRun(screen)
      try screen.click(tick(1))
      try screen.click(tick(2))
      #expect(target.jumps == ["first u2", "second u2", "second u3"])
    }

    @Test(
      "following a distant turn centers its real button and keeps the neighboring turns clickable")
    func followDistantTurn() throws {
      let target = RailJumpTarget()
      let model = TurnRailModel()
      model.setTurns((0..<164).map { TranscriptTurn(id: "u\($0)", text: "Turn \($0)") })
      let screen = OffscreenWindow(RailHost(target: target, model: model), width: 400, height: 400)
      defer { screen.close() }
      model.setActive("u99")
      screen.settle()
      let point = CGPoint(x: tick(0).x, y: TurnRail.maxHeight / 2)
      try screen.click(point)
      try screen.click(CGPoint(x: point.x, y: point.y + TurnRail.pitch))
      #expect(target.jumps == ["first u99", "first u100"])
      let older = (-50..<0).map { TranscriptTurn(id: "u\($0)", text: "Turn \($0)") }
      model.setTurns(older + model.turns)
      model.setActive("u119")
      screen.settle()
      try screen.click(point)
      #expect(target.jumps.last == "first u119")
    }

    @Test(
      "Older and newly appended turns are named, selected, and operable by keyboard or accessibility"
    )
    func turnButtonsThroughPaging() async throws {
      let target = RailJumpTarget()
      let model = TurnRailModel()
      model.setTurns((0..<80).map { TranscriptTurn(id: "u\($0)", text: "Turn \($0)") })
      let screen = OffscreenWindow(RailHost(target: target, model: model), width: 400, height: 400)
      defer { screen.close() }

      func button(_ id: String) throws -> NSButton {
        try #require(
          screen.allViews.compactMap { $0 as? NSButton }.first {
            $0.accessibilityIdentifier() == "turn-rail-tick-\(id)"
              && $0.visibleRect.intersects($0.bounds)
          })
      }
      let older = (-40..<0).map { TranscriptTurn(id: "u\($0)", text: "Turn \($0)") }
      model.setTurns(older + model.turns)
      model.setActive("u-23")
      screen.settle()
      try screen.withAccessibilityTree {
        let earlier = try #require(
          screen.accessibilityElement("turn-rail-tick-u-23") as? any NSAccessibilityProtocol)
        #expect(earlier.accessibilityRole() == .button)
        #expect(earlier.accessibilityLabel() == "Jump to: Turn -23")
        #expect(earlier.isAccessibilitySelected())
        #expect(earlier.accessibilityPerformPress())
      }
      #expect(target.jumps == ["first u-23"])

      model.setTurns(model.turns + [TranscriptTurn(id: "newest", text: "New turn")])
      model.setActive("newest")
      target.name = "updated"
      try await letTasksRun(screen)
      let newest = try button("newest")
      #expect(newest.accessibilityLabel() == "Jump to: New turn")
      #expect(newest.isAccessibilitySelected())
      #expect(screen.window.makeFirstResponder(newest))
      try screen.press(keyCode: 49, characters: " ")
      #expect(target.jumps == ["first u-23", "updated newest"])
    }

  }

  extension TurnRailClickTests {
    @Test("Paging retains a focused turn and creates buttons near the viewport")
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
      #expect(buttons().count < 150)
      #expect(old.frame == localFrame)
      try screen.withAccessibilityTree {
        let target = try #require(
          screen.accessibilityElement("turn-rail-tick-u256") as? any NSAccessibilityProtocol)
        let tickFrame = screen.window.convertToScreen(old.convert(old.bounds, to: nil))
        #expect(target.accessibilityFrame() == tickFrame)
      }
      try screen.press(keyCode: 49, characters: " ")
      #expect(target.jumps == ["first u256"])
      model.setActive("u411")
      screen.settle()
      #expect(screen.window.firstResponder === old)
      try screen.press(keyCode: 49, characters: " ")
      #expect(target.jumps.last == "first u256")
      let visible = try #require(
        buttons().first { $0.accessibilityIdentifier() == "turn-rail-tick-u411" })
      #expect(screen.window.makeFirstResponder(visible))
      for _ in 0..<30 {
        try screen.press(keyCode: 48, characters: "\t")
        screen.settle()
      }
      #expect(
        (screen.window.firstResponder as? NSButton)?.accessibilityIdentifier()
          == "turn-rail-tick-u441")
      try screen.press(keyCode: 48, characters: "\u{19}", modifiers: .shift)
      #expect(
        (screen.window.firstResponder as? NSButton)?.accessibilityIdentifier()
          == "turn-rail-tick-u440")
    }

    @Test("Accessibility keeps a turn's identity through reuse and releases removed turns")
    func accessibilityRetainsTurnTarget() throws {
      let target = RailJumpTarget()
      let model = TurnRailModel()
      model.setTurns((0..<128).map { TranscriptTurn(id: "u\($0)", text: "Turn \($0)") })
      let screen = OffscreenWindow(RailHost(target: target, model: model), width: 400, height: 400)
      defer { screen.close() }
      model.setActive("u100")
      screen.settle()
      try screen.withAccessibilityTree {
        let earlier = try #require(
          screen.accessibilityElement("turn-rail-tick-u10") as? any NSAccessibilityProtocol)
        #expect(earlier.accessibilityRole() == .button)
        #expect(earlier.accessibilityLabel() == "Jump to: Turn 10")
        model.setActive("u10")
        screen.settle()
        let visible = try screen.accessibilityElement("turn-rail-tick-u10")
        #expect(earlier as AnyObject === visible as AnyObject)
        earlier.setAccessibilityFocused(true)
        #expect(earlier.isAccessibilityFocused())
        #expect(earlier.accessibilityPerformPress())
        model.setTurns(model.turns.filter { $0.id != "u10" })
        screen.settle()
        #expect(!earlier.accessibilityPerformPress())
      }
      #expect(target.jumps == ["first u10"])
    }

    @Test("the rail is as wide as the rows' gutter, so a click on a row's start is not a tick's")
    func railStaysInTheGutter() throws {
      let target = RailJumpTarget()
      let model = TurnRailModel()
      model.setTurns([
        TranscriptTurn(id: "u1", text: "Fix the bug"),
        TranscriptTurn(id: "u2", text: "And add tests"),
      ])
      let screen = OffscreenWindow(RailHost(target: target, model: model), width: 400, height: 300)
      defer { screen.close() }

      // Where a row's text starts in a pane no wider than its column.
      try screen.click(CGPoint(x: Theme.Spacing.gutter + 1, y: tick(1).y))
      #expect(target.jumps.isEmpty)
      try screen.click(CGPoint(x: Theme.Spacing.gutter - 1, y: tick(1).y))
      #expect(target.jumps == ["first u2"])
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
      #expect(target.olderLoads == 0, "nobody is scrolling the rail")

      scroll(to: 200)
      screen.liveScroll(rail, began: true)
      scroll(to: 0)
      screen.liveScroll(rail, began: false)
      #expect(target.olderLoads > 0)
    }

    /// The top and bottom, in points, of what draws right of the ticks.
    private func drawnRows(in screen: OffscreenWindow<NSView>) throws -> ClosedRange<CGFloat> {
      let rendered = try RenderSupport.capture(screen.host)
      let pixels = try #require(RenderSupport.Pixels(rendered.image))
      let scale = CGFloat(pixels.width) / screen.host.bounds.width
      let blank = pixels.color(pixels.width - 2, pixels.height - 2)
      let columns = stride(from: Int(60 * scale), to: Int(300 * scale), by: 2)
      let drawn = (0..<pixels.height).filter { row in
        columns.contains { column in
          let ink = pixels.color(column, row)
          return max(
            abs(ink.red - blank.red), abs(ink.green - blank.green), abs(ink.blue - blank.blue))
            > 0.06
        }
      }
      let top = try #require(drawn.first, "nothing drawn beside the rail")
      return CGFloat(top) / scale...CGFloat(drawn.last ?? top) / scale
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
      environment.layoutDirection = .rightToLeft
      surface.mount(rail, in: navigation, environment: environment)
      #expect(surface.isHidden)
      model.setTurns(turns)
      let scroll = try #require(surface.subviews.compactMap { $0 as? TurnRailMacScroll }.first)
      #expect(scroll.frame.maxX == navigation.bounds.maxX)
      #expect(scroll.frame.midY == navigation.bounds.midY)
      #expect(surface.hitTest(CGPoint(x: 200, y: scroll.frame.midY)) == nil)
      model.setTurns([turns[0]])
      #expect(surface.isHidden && surface.subviews.isEmpty)
      model.setTurns(turns)
      #expect(!surface.isHidden && surface.subviews.count == 1)
      environment.layoutWidth = .compact
      surface.mount(rail, in: navigation, environment: environment)
      #expect(model.surface == nil)
      #expect(surface.isHidden && surface.subviews.isEmpty)
    }

    @Test("Scrolling the native rail updates the answer beneath a stationary pointer")
    func scrollingUnderPointer() async throws {
      let model = TurnRailModel()
      model.setTurns((0..<100).map { TranscriptTurn(id: "u\($0)", text: "Turn \($0)") })
      let screen = OffscreenWindow(
        RailHost(target: RailJumpTarget(), model: model), width: 400, height: 320)
      defer { screen.close() }
      let rail = try #require(screen.allViews.compactMap { $0 as? TurnRailMacScroll }.first)
      try screen.hoverRail(tick(5))
      #expect(screen.railShows("Reply to u5"))
      rail.contentView.scroll(to: CGPoint(x: 0, y: 10 * TurnRail.pitch))
      rail.reflectScrolledClipView(rail.contentView)
      #expect(rail.contentView.bounds.minY == 10 * TurnRail.pitch)
      #expect(await screen.waitUntil { screen.railShows("Reply to u15") })
      #expect(!screen.railShows("Reply to u5"))
      try screen.hoverRail(nil)
      rail.contentView.scroll(to: .zero)
      screen.settle()
      #expect(!screen.railShows("Reply to u5"))
    }

    @Test("a tick's preview is centered on the tick, beside the rail, and follows the pointer")
    func previewSitsBesideTheHoveredTick() throws {
      let target = RailJumpTarget()
      let model = TurnRailModel()
      model.setTurns((0..<30).map { TranscriptTurn(id: "u\($0)", text: "Turn \($0)") })
      let screen = OffscreenWindow(RailHost(target: target, model: model), width: 400, height: 320)
      defer { screen.close() }

      for index in [20, 5] {
        try screen.hoverRail(tick(index))
        let rows = try drawnRows(in: screen)
        let middle = (rows.lowerBound + rows.upperBound) / 2
        #expect(abs(middle - tick(index).y) < 12, "tick \(index) at \(tick(index).y): \(rows)")
      }
      try screen.hoverRail(nil)
    }
  }
#endif
