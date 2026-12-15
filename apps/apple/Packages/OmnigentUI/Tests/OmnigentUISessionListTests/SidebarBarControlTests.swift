import OmnigentPlatform
import Testing

@testable import OmnigentUIComponents

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

@MainActor
@Suite("Native sidebar bar layout and updates")
struct SidebarBarControlTests {
  @Test(
    "The compact selection bar keeps every action reachable in both directions",
    arguments: [false, true])
  func wraps(rightToLeft: Bool) throws {
    var environment = NativeViewContext()
    environment.layoutDirection = rightToLeft ? .rightToLeft : .leftToRight
    #if os(iOS)
      environment.dynamicTypeSize = .init(.accessibilityLarge)
    #endif
    let source = SidebarNativeBar(
      .bulk, message: "8 selected",
      controls: [
        .init(id: "bulk-exit", title: "Exit selection", symbol: "xmark"),
        .init(id: "bulk-mark-read", title: "Mark as read", symbol: "envelope.open"),
        .init(id: "bulk-archive", title: "Archive", symbol: "archivebox"),
        .init(id: "bulk-move-to-project", title: "Move to project", symbol: "folder"),
        .init(id: "bulk-delete", title: "Delete", symbol: "trash"),
      ])
    let view = SidebarBarFace(frame: .zero)
    view.show(source, environment: environment)
    let compact = view.size(width: 164)
    #expect(compact.height > view.size(width: 800).height)
    view.frame.size = compact
    #if os(macOS)
      view.layoutSubtreeIfNeeded()
    #else
      view.layoutIfNeeded()
    #endif
    let buttons = view.subviews.compactMap { $0 as? SidebarBarButton }
    #expect(buttons.count == 5)
    let exit = try #require(buttons.first)
    #expect((exit.frame.midX > view.bounds.midX) == rightToLeft)
    for button in buttons {
      #expect(view.bounds.contains(button.frame))
      #expect(button.frame.width >= Theme.Control.target)
      #expect(buttons.allSatisfy { $0 === button || !$0.frame.intersects(button.frame) })
    }
  }

  @Test("Retry follows the latest callback, disabled state and removal during refresh")
  func rebind() throws {
    let view = SidebarBarFace(frame: .zero)
    var called: [String] = []
    var environment = NativeViewContext()
    func show(_ value: String) {
      let bar = SidebarNativeBar(.offline, message: "Offline", retry: { called.append(value) })
      view.show(bar, environment: environment)
    }
    show("first")
    let button = try #require(view.subviews.compactMap { $0 as? SidebarBarButton }.first)
    func press() {
      #if os(macOS)
        _ = button.accessibilityPerformPress()
      #else
        button.sendActions(for: .primaryActionTriggered)
      #endif
    }
    show("current")
    press()
    environment.isEnabled = false
    show("disabled")
    press()
    environment.isEnabled = true
    show("retired")
    view.show(.init(.refreshing, message: "Updating"), environment: environment)
    press()
    #expect(called == ["current"])
    #expect(!view.subviews.contains { $0 is SidebarBarButton })
  }
}
