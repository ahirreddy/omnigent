#if os(macOS)
  import AppKit
  import Testing

  @testable import OmnigentViewTesting

  @MainActor
  struct OffscreenControllerTests {
    @Test func windowRetainsTheControllerWhileMounted() throws {
      weak var mounted: NSViewController?
      let screen = autoreleasepool {
        let controller = NSViewController()
        controller.view = NSView()
        mounted = controller
        return OffscreenWindow(controller: controller, width: 420, height: 240)
      }
      defer { screen.close() }
      let view = try #require(mounted?.view)
      #expect(view.bounds.size == CGSize(width: 420, height: 240))
      #expect(unsafe view.window === screen.window)
    }
  }
#endif
