#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import SwiftUI
  import Testing

  @testable import OmnigentUIComponents

  extension RenderSupport {
    /// The view's pixels, for telling two states apart.
    static func picture(_ view: some View, width: CGFloat, height: CGFloat) throws -> Data {
      let rendered = try render(
        view, width: width, height: height, scheme: .light, layout: .regular)
      return try #require(rendered.image.tiffRepresentation)
    }
  }

  extension OffscreenWindow {
    /// The strip combines native tab actions with the window's hosted toolbar controls.
    var tabControlFrames: [CGRect] {
      let hosted = controlFrames
      let native = drawnViews.compactMap { view -> CGRect? in
        guard let button = view as? NSButton, !button.isHiddenOrHasHiddenAncestor,
          !button.visibleRect.isEmpty
        else { return nil }
        let id = button.accessibilityIdentifier()
        guard id.hasPrefix("tab-close-") || id.hasPrefix("tab-view-mode-") else { return nil }
        return button.convert(button.visibleRect, to: host)
      }
      return (hosted + native).sorted { $0.midX < $1.midX }
    }

    func clickTabControl(at index: Int) throws {
      let frames = tabControlFrames
      guard frames.indices.contains(index) else {
        throw OffscreenWindowError.notFound("tab control \(index) of \(frames.count)")
      }
      try click(CGPoint(x: frames[index].midX, y: frames[index].midY))
    }

    /// The middle of the tab at this distance along an unpinned strip with equal tabs.
    func tabCenter(index: Int, width: CGFloat, leading: CGFloat = 4) -> CGPoint {
      CGPoint(x: leading + width * (CGFloat(index) + 0.5), y: host.bounds.midY)
    }
  }
#endif
