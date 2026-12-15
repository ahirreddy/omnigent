import AppKit
import OmnigentPlatform
import Testing

@Suite("Window minimum size")
struct WindowMinimumSizeTests {
  let minimum = CGSize(width: 720, height: 600)

  @Test("The zero and unspecified proposals the window asks for read as the minimum")
  func smallProposals() {
    #expect(MinimumSizeLayout.size(for: .init(.zero), minimum: minimum) == minimum)
    #expect(MinimumSizeLayout.size(for: .init(), minimum: minimum) == minimum)
    #expect(
      MinimumSizeLayout.size(for: ControlSizeLimit(width: 300, height: nil), minimum: minimum)
        == minimum)
  }

  @Test("Larger proposals are taken as they are, so the window resizes freely")
  func largerProposals() {
    let size = MinimumSizeLayout.size(
      for: ControlSizeLimit(width: 1280, height: 860), minimum: minimum)
    #expect(size == CGSize(width: 1280, height: 860))
    let unbounded = MinimumSizeLayout.size(
      for: .init(width: .infinity, height: .infinity), minimum: minimum)
    #expect(unbounded.width.isInfinite && unbounded.height.isInfinite)
  }
}
