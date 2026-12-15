#if os(macOS)
  import AppKit
  import OmnigentPlatform
  import OmnigentViewTesting
  import Testing

  @testable import OmnigentUIComponents

  @Suite("A window that keeps its active look", .serialized)
  @MainActor
  struct ActiveLookTests {
    @Test("Active styling leaves the real key-window state available to animations")
    func behindAnotherWindow() {
      let root = NSView()
      let screen = OffscreenWindow(root, width: 320, height: 120)
      defer { screen.close() }
      let plain = NativeViewContext(view: root).setting(\.appearsActive, false)
      let kept = plain.keepingActiveLook()
      #expect(kept.appearsActive)
      #expect(kept.windowIsActive == screen.window.isKeyWindow)
      #expect(!plain.appearsActive)
    }

    @Test("In front it looks active and says so")
    func inFront() {
      let kept = NativeViewContext().setting(\.windowIsActive, true).keepingActiveLook()
      #expect(kept.appearsActive)
      #expect(kept.windowIsActive)
    }
  }
#endif
