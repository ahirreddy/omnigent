#if os(macOS)
  import AppKit
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  extension SessionListClickTests {
    @Test(
      "Navigation controls survive a collapsed sidebar in both layout directions",
      arguments: [InterfaceDirection.leftToRight, .rightToLeft])
    func collapsedNavigationButton(direction: InterfaceDirection) throws {
      let state = SidebarFixture.state
      let spy = SidebarSpy(state)
      let source = try #require(
        SidebarNavigationSource(
          .filter(.needsResponse), state: state, selection: nil, actions: spy.actions))
      var environment = NativeViewContext()
      environment.layoutDirection = direction
      let button = MacSidebarNavigationButton(frame: .zero)
      button.show(source, environment: environment, fonts: .init(), press: {})
      button.showBadge("12")

      let normal = CGSize(width: 260, height: 30)
      let inset = Theme.Spacing.medium
      func frames(at size: CGSize) -> [CGRect] {
        button.setFrameSize(size)
        button.layout()
        return button.subviews.map(\.frame)
      }
      let original = frames(at: normal)
      let glyph = try #require(button.subviews.first { $0 is NSImageView })
      let badge = try #require(
        button.subviews.compactMap { $0 as? NSTextField }.first { $0.stringValue == "12" })
      #expect(
        direction == .leftToRight
          ? glyph.frame.maxX < badge.frame.minX : badge.frame.maxX < glyph.frame.minX)
      for size in [
        CGSize.zero, CGSize(width: 1, height: 30), CGSize(width: 2 * inset, height: 30),
        CGSize(width: 2 * inset + 1, height: 30), CGSize(width: 260, height: 1),
      ] {
        let childFrames = frames(at: size)
        for frame in childFrames + [button.focusRingMaskBounds] {
          #expect(frame.origin.x.isFinite && frame.origin.y.isFinite)
          #expect(frame.width.isFinite && frame.height.isFinite)
        }
        if size.width <= 2 * inset {
          let allEmpty = childFrames.allSatisfy(\.isEmpty)
          #expect(allEmpty)
        }
      }
      #expect(frames(at: normal) == original)
      #expect(button.focusRingMaskBounds == button.bounds.insetBy(dx: inset, dy: 1))
      #expect(button.accessibilityValue() as? String == "12")
    }
  }
#endif
