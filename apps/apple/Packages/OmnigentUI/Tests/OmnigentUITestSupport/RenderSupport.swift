#if os(macOS)
  import AppKit
  import Foundation
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents

  extension Tag {
    /// A test that renders a whole catalog of images: CPU-bound minutes, so the edit loop skips
    /// it and the full and coverage runs keep it.
    @Tag static var slowLane: Self
  }

  extension Trait where Self == ConditionTrait {
    /// Skips a ``Tag/slowLane`` test where `OMNIGENT_SKIP_SLOW_TESTS=1`, as the edit loop sets.
    static var slowLane: Self {
      .disabled(
        if: ProcessInfo.processInfo.environment["OMNIGENT_SKIP_SLOW_TESTS"] == "1",
        "slow lane: renders the whole catalog; runs in the full and coverage runs")
    }
  }

  /// Renders the component in a borderless window so native controls draw with the supplied appearance.
  enum RenderSupport {
    struct Rendered {
      let image: NSBitmapImageRep
      var size: CGSize { CGSize(width: image.pixelsWide, height: image.pixelsHigh) }
    }

    enum RenderError: Error, CustomStringConvertible {
      case bitmapUnavailable
      case encodingFailed

      var description: String {
        switch self {
        case .bitmapUnavailable: "The content view could not provide a bitmap."
        case .encodingFailed: "The bitmap could not be encoded as PNG."
        }
      }
    }

    /// The directory PNGs are written to, from `OMNIGENT_UI_RENDER_DIR`; `nil` renders in memory.
    static var outputDirectory: URL? {
      ProcessInfo.processInfo.environment["OMNIGENT_UI_RENDER_DIR"].map {
        URL(filePath: $0, directoryHint: .isDirectory)
      }
    }

    static func render(
      _ view: NSView, width: CGFloat, height: CGFloat? = nil, scheme: InterfaceScheme,
      layout: LayoutWidth, increasedContrast: Bool = false
    ) throws -> Rendered {
      try render(
        width: width, height: height, scheme: scheme, layout: layout,
        increasedContrast: increasedContrast
      ) { _ in view }
    }

    static func render(
      width: CGFloat, height: CGFloat? = nil, scheme: InterfaceScheme,
      layout: LayoutWidth, increasedContrast: Bool = false,
      content: @MainActor (NativeViewContext) -> NSView
    ) throws -> Rendered {
      _ = NSApplication.shared
      let host = NativeSlot(frame: CGRect(x: 0, y: 0, width: width, height: height ?? 40))
      let appearance: NSAppearance.Name =
        increasedContrast
        ? (scheme == .dark ? .accessibilityHighContrastDarkAqua : .accessibilityHighContrastAqua)
        : (scheme == .dark ? .darkAqua : .aqua)
      host.appearance = NSAppearance(named: appearance)
      host.wantsLayer = true
      host.layer?.backgroundColor = NSColor(white: scheme == .dark ? 0.12 : 0.985, alpha: 1).cgColor
      var context = NativeViewContext(view: host)
      context.layoutWidth = layout
      context.isDark = scheme == .dark
      context.colorSchemeContrast = increasedContrast ? .increased : .standard
      context.appearsActive = true
      context.flattensGlass = true
      host.content = content(context)
      let size = CGSize(
        width: width, height: height ?? max(host.contentSizeThatFits(width: width).height, 40))
      let window = NSWindow(
        contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless],
        backing: .buffered, defer: false)
      defer { window.orderOut(nil) }
      window.appearance = host.appearance
      window.contentView = host
      host.frame = CGRect(origin: .zero, size: size)
      host.layoutSubtreeIfNeeded()
      MainLoop.settle(limit: 0.15, windows: [window])
      if height == nil {
        let finalHeight = max(host.contentSizeThatFits(width: width).height, 40)
        if finalHeight != size.height {
          window.setContentSize(CGSize(width: width, height: finalHeight))
        }
      }
      host.layoutSubtreeIfNeeded()
      guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
        throw RenderError.bitmapUnavailable
      }
      host.cacheDisplay(in: host.bounds, to: bitmap)
      return Rendered(image: bitmap)
    }

    /// Writes `rendered` as `<name>.png` when an output directory is configured.
    static func write(_ rendered: Rendered, name: String) throws {
      guard let directory = outputDirectory else { return }
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      guard let data = rendered.image.representation(using: .png, properties: [:]) else {
        throw RenderError.encodingFailed
      }
      try data.write(to: directory.appending(path: "\(name).png"))
    }

    /// Mean luminance (0 to 1) over a sample grid.
    static func averageLuminance(_ rendered: Rendered) -> Double {
      guard let pixels = Pixels(rendered.image) else { return 0 }
      var total = 0.0
      var samples = 0
      for row in stride(from: 0, to: pixels.height, by: 8) {
        for column in stride(from: 0, to: pixels.width, by: 8) {
          let color = pixels.color(column, row)
          total += 0.2126 * color.red + 0.7152 * color.green + 0.0722 * color.blue
          samples += 1
        }
      }
      return samples == 0 ? 0 : total / Double(samples)
    }

    /// Whether any pixel is strongly colored in `hex`'s hue. Hues survive the display's color
    /// matching, which shifts exact values.
    static func shows(_ hex: UInt32, in rendered: Rendered) -> Bool {
      guard let pixels = Pixels(rendered.image) else { return false }
      let wanted = NSColor(hex: hex).usingColorSpace(.deviceRGB)?.hueComponent ?? 0
      for row in 0..<pixels.height {
        for column in 0..<pixels.width {
          let color = Pixels.hsb(pixels.color(column, row))
          guard color.saturation > 0.4, color.brightness > 0.4 else { continue }
          let distance = abs(color.hue - wanted)
          if min(distance, 1 - distance) < 0.05 { return true }
        }
      }
      return false
    }

    /// What an offscreen window's view draws now.
    static func capture(_ host: NSView) throws -> Rendered {
      guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
        throw RenderError.bitmapUnavailable
      }
      host.cacheDisplay(in: host.bounds, to: bitmap)
      return Rendered(image: bitmap)
    }

    /// The fraction of pixels that differ from the most common color: a cheap "something
    /// rendered" check that catches blank or placeholder output.
    static func inkCoverage(_ rendered: Rendered) -> Double {
      guard let pixels = Pixels(rendered.image) else { return 0 }
      var counts: [UInt32: Int] = [:]
      let step = 4
      var samples = 0
      for row in stride(from: 0, to: pixels.height, by: step) {
        for column in stride(from: 0, to: pixels.width, by: step) {
          counts[pixels.key(column, row), default: 0] += 1
          samples += 1
        }
      }
      guard samples > 0, let background = counts.values.max() else { return 0 }
      return Double(samples - background) / Double(samples)
    }

    /// How wide, in points, the drawing spans: from the first column with a pixel off the most
    /// common color to the last. Unlike ``inkCoverage(_:)``'s sparse grid, it sees a mark of a
    /// few pixels at any backing scale, wherever the text beside it lands on the pixel grid.
    static func inkedWidth(_ rendered: Rendered) -> CGFloat {
      let image = rendered.image
      guard let pixels = Pixels(image) else { return 0 }
      var counts: [UInt32: Int] = [:]
      for row in stride(from: 0, to: pixels.height, by: 2) {
        for column in stride(from: 0, to: pixels.width, by: 2) {
          counts[pixels.key(column, row), default: 0] += 1
        }
      }
      guard let background = counts.max(by: { $0.value < $1.value })?.key else { return 0 }
      let inked = { (column: Int) in
        (0..<pixels.height).contains { row in pixels.key(column, row) != background }
      }
      let columns = 0..<pixels.width
      guard let first = columns.first(where: inked), let last = columns.last(where: inked) else {
        return 0
      }
      let pointsPerPixel = image.size.width / CGFloat(image.pixelsWide)
      return CGFloat(last - first + 1) * pointsPerPixel
    }

    /// A color's channels from 0 to 1.
    struct RGB {
      let red: Double
      let green: Double
      let blue: Double
    }

    /// A color's hue, saturation and brightness from 0 to 1.
    struct HSB {
      let hue: Double
      let saturation: Double
      let brightness: Double
    }

    /// An image's pixels in 8-bit device RGB, converted once: reading an `NSColor` for each pixel
    /// took most of a render test's time.
    struct Pixels {
      let width: Int
      let height: Int
      /// Premultiplied RGBA, the top row first.
      private let bytes: [UInt8]

      init?(_ image: NSBitmapImageRep) {
        guard let picture = image.cgImage else { return nil }
        width = picture.width
        height = picture.height
        var buffer = [UInt8](repeating: 0, count: width * height * 4)
        let drew = buffer.withUnsafeMutableBytes { raw -> Bool in
          let info = CGImageAlphaInfo.premultipliedLast.rawValue
          guard
            let context = unsafe CGContext(
              data: raw.baseAddress, width: picture.width, height: picture.height,
              bitsPerComponent: 8, bytesPerRow: picture.width * 4,
              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info)
          else { return false }
          context.draw(
            picture, in: CGRect(x: 0, y: 0, width: picture.width, height: picture.height))
          return true
        }
        guard drew else { return nil }
        bytes = buffer
      }

      /// A pixel's color, from the top left, with its alpha taken out.
      func color(_ column: Int, _ row: Int) -> RGB {
        let index = (row * width + column) * 4
        let alpha = Double(bytes[index + 3])
        guard alpha > 0 else { return RGB(red: 0, green: 0, blue: 0) }
        return RGB(
          red: Double(bytes[index]) / alpha, green: Double(bytes[index + 1]) / alpha,
          blue: Double(bytes[index + 2]) / alpha)
      }

      /// Hue, saturation and brightness, as `NSColor` gives them.
      static func hsb(_ color: RGB) -> HSB {
        let highest = max(color.red, color.green, color.blue)
        let spread = highest - min(color.red, color.green, color.blue)
        guard highest > 0, spread > 0 else {
          return HSB(hue: 0, saturation: 0, brightness: highest)
        }
        let sector: Double =
          if highest == color.red {
            (color.green - color.blue) / spread
          } else if highest == color.green {
            2 + (color.blue - color.red) / spread
          } else {
            4 + (color.red - color.green) / spread
          }
        let hue = (sector / 6).truncatingRemainder(dividingBy: 1)
        return HSB(hue: hue < 0 ? hue + 1 : hue, saturation: spread / highest, brightness: highest)
      }

      /// A pixel's color in 5 bits a channel, so near-equal colors count as one.
      func key(_ column: Int, _ row: Int) -> UInt32 {
        let pixel = color(column, row)
        return UInt32(min(pixel.red, 1) * 31) << 10 | UInt32(min(pixel.green, 1) * 31) << 5
          | UInt32(min(pixel.blue, 1) * 31)
      }
    }
  }
#endif
