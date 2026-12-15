import OmnigentViewTesting
import Testing

@testable import OmnigentBrowser

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Renders native controls from the fake page fixtures without creating a web engine.
@MainActor
enum BrowserRender {
  static func png(_ view: BrowserPlatformView, size: CGSize, dark: Bool, pad: Bool = false) throws
    -> Data
  {
    #if os(macOS)
      let screen = OffscreenWindow(
        view, width: size.width, height: size.height, appearance: dark ? .darkAqua : .aqua)
      defer { screen.close() }
      let host = screen.host
      host.wantsLayer = true
      host.layer?.backgroundColor = (dark ? NSColor.black : NSColor.white).cgColor
      screen.settle()
      host.layoutSubtreeIfNeeded()
      let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
      host.cacheDisplay(in: host.bounds, to: bitmap)
      return try #require(bitmap.representation(using: .png, properties: [:]))
    #else
      let screen = try InProcessWindow(
        view: view, width: size.width, height: size.height,
        horizontalSizeClass: pad ? .regular : .compact)
      defer { screen.close() }
      let controller = screen.controller
      controller.overrideUserInterfaceStyle = dark ? .dark : .light
      let root = try #require(controller.view)
      root.backgroundColor = .systemBackground
      root.setNeedsLayout()
      root.layoutIfNeeded()
      let image = UIGraphicsImageRenderer(size: size).image { context in
        if !root.drawHierarchy(in: root.bounds, afterScreenUpdates: true) {
          root.layer.render(in: context.cgContext)
        }
      }
      return try #require(image.pngData())
    #endif
  }
}
