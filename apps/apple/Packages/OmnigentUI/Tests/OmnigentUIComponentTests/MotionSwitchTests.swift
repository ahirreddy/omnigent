import Testing

@testable import OmnigentUIComponents

@MainActor
@Suite("Animations under test")
struct MotionSwitchTests {
  // Only the Mac's test runner starts with motion off (OmnigentViewTesting's bootstrap).
  #if os(macOS)
    @Test("a test process's views don't animate, and a test can turn animation back on")
    func animationsAreOff() {
      #expect(!Theme.Motion.isEnabled)
      #expect(Theme.Motion.feedback == 0)
      #expect(Theme.Motion.disclosure == 0)
      Theme.Motion.isEnabled = true
      defer { Theme.Motion.isEnabled = false }
      #expect(Theme.Motion.disclosure == 0.2 && Theme.Motion.feedback == 0.16)
    }
  #endif

  @Test("the views' pauses are the app's own unless a test scales them for its duration")
  func pausesScale() {
    #expect(Theme.Timing.pause(.milliseconds(250)) == .milliseconds(250))
    Theme.Timing.scale = 0
    defer { Theme.Timing.scale = 1 }
    #expect(Theme.Timing.pause(.milliseconds(250)) == .zero)
    Theme.Timing.scale = 0.1
    #expect(Theme.Timing.pause(.seconds(1)) == .milliseconds(100))
  }
}
