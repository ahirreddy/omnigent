#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import SwiftUI
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @Suite("Mac workspace pane overlay", .serialized)
  @MainActor
  struct MacWorkspacePaneTests {
    @Test("Multiple tile drop zones use one surface and leave the retained tab contents in place")
    func movesHighlight() throws {
      let tracker = TabDragTracker()
      let tree = PaneLayout<String>.pane("left").splitting("left", with: "top", axis: .columns)
        .splitting("top", with: "bottom", axis: .rows)
      let items = (tree.keys + ["background"]).map { TabFixture.tab($0) }
      let screen = OffscreenWindow(
        TabSplitView(items, shownID: "top", split: nil, layout: tree, actions: TabActions()) {
          Text($0.id)
        }.environment(tracker), width: 960, height: 480)
      defer { screen.close() }
      let surface = try #require(screen.allViews.compactMap { $0 as? MacWorkspacePaneView }.first)
      let grips = surface.subviews.compactMap { $0 as? WorkspaceDividerOverlay }.flatMap(\.subviews)
      #expect(grips.count == 2)
      let frame = tracker.contentFrame
      for point in [CGPoint(x: 515, y: 120), CGPoint(x: 730, y: 110), CGPoint(x: 730, y: 370)] {
        tracker.update(
          id: "left", pane: nil, location: CGPoint(x: frame.minX + point.x, y: frame.minY + point.y)
        )
        screen.settle(0.01)
        let expected = try #require(TabTileDrop.find(in: tree, size: frame.size, at: point))
        #expect(surface.highlight == expected.highlight)
        #expect(
          surface.subviews.compactMap { $0 as? WorkspaceDividerOverlay }.flatMap(\.subviews)
            == grips)
      }
      tracker.end()
      screen.settle(0.01)
      #expect(surface.highlight == nil)
    }

    @Test("Classic pane markers retain their identity and track focus and divider position")
    func paneMarkers() throws {
      func content(focus: TabPane, fraction: Double) -> some View {
        let split = TabSplitState(
          leadingID: "one", trailingID: "two", focused: focus, fraction: fraction)
        return TabSplitView(split: split, actions: TabActions()) { pane in Text(pane.label) }
      }
      let screen = OffscreenWindow(content(focus: .leading, fraction: 0.5), width: 900, height: 400)
      defer { screen.close() }
      func marker(_ pane: TabPane) throws -> NSView {
        try #require(
          screen.allViews.first { $0.accessibilityIdentifier() == "tab-pane-\(pane.rawValue)" })
      }
      let left = try marker(.leading)
      let right = try marker(.trailing)
      let bounds = CGRect(x: 0, y: 0, width: 900, height: 400)
      let original = TabSplitLayout(width: bounds.width, fraction: 0.5)
      #expect(left.frame == original.frame(of: .leading, in: bounds))
      #expect(right.accessibilityLabel() == "Right pane")
      let accessibleFrame = try screen.withAccessibilityTree {
        try screen.accessibilityFrame("tab-pane-leading")
      }
      #expect(abs(accessibleFrame.width - left.frame.width) < 1)
      screen.host.rootView = content(focus: .trailing, fraction: 0.6)
      screen.settle()
      let resized = TabSplitLayout(width: bounds.width, fraction: 0.6)
      #expect(try marker(.leading) === left && marker(.trailing) === right)
      #expect(left.frame == resized.frame(of: .leading, in: bounds))
      #expect(right.frame == resized.frame(of: .trailing, in: bounds))
      #expect(left.accessibilityLabel() == "Left pane")
      #expect(right.accessibilityLabel() == "Right pane, focused")
    }
  }
#endif
