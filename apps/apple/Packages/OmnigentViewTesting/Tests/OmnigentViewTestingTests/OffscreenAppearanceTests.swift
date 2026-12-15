#if os(macOS)
  import AppKit
  import Testing

  @testable import OmnigentViewTesting

  /// Records the color scheme a view is given.
  @Suite("Offscreen window appearance", .serialized)
  @MainActor
  struct OffscreenAppearanceTests {
    @Test("a view is dark by default, whatever the system is set to")
    func defaultIsDark() {
      let probe = NSView()
      let screen = OffscreenWindow(probe)
      defer { screen.close() }
      #expect(probe.effectiveAppearance.name == .darkAqua)
      #expect(screen.window.effectiveAppearance.name == .darkAqua)
    }

    @Test("a test can ask for light")
    func lightOnRequest() {
      let probe = NSView()
      let screen = OffscreenWindow(probe, appearance: .aqua)
      defer { screen.close() }
      #expect(probe.effectiveAppearance.name == .aqua)
      #expect(screen.window.effectiveAppearance.name == .aqua)
    }
  }
#endif
