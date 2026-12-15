import OmnigentPlatform
import Testing

@testable import OmnigentUIComponents

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

@Suite("Native read-only composer")
@MainActor
struct NativeReadOnlyComposerTests {
  @Test("Wrapping grows the bar, and switching sessions updates the existing fork action")
  func update() throws {
    let bar = NativeReadOnlyComposerView(frame: .zero)
    let text = String(repeating: "The session is archived. ", count: 8)
    var events: [String] = []
    func show(_ fork: (@MainActor () -> Void)?) {
      bar.show(
        NativeReadOnlyComposer(reason: text, cliPoints: 16, fork: fork),
        environment: NativeViewContext())
    }
    show { events.append("first") }
    let button = try #require(bar.subviews.compactMap { $0 as? NativeReadOnlyForkButton }.first)
    let narrow = bar.size(fitting: 140)
    #expect(narrow.height > bar.size(fitting: 480).height)
    show { events.append("second") }
    #if os(macOS)
      #expect(button.accessibilityPerformPress())
    #else
      button.sendActions(for: .primaryActionTriggered)
    #endif
    #expect(events == ["second"])
    show(nil)
    #expect(button.isHidden)
    #expect(!button.isEnabled)
    #expect(bar.size(fitting: 140).height < narrow.height)
    #if os(macOS)
      #expect(bar.accessibilityLabel() == text)
    #else
      #expect(bar.isAccessibilityElement)
      #expect(bar.accessibilityLabel == text)
    #endif
  }
}
