import Foundation
import SwiftUI
import Testing

@testable import OmnigentUIComponents

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

@MainActor
@Suite("Cached harness marks")
struct HarnessMarkBitmapTests {
  @Test(
    "The sidebar cache preserves the harness artwork and point size at each display scale",
    arguments: [CGFloat(1), 2, 3])
  func sidebarImages(scale: CGFloat) throws {
    let harnesses = HarnessMark.marks.keys.sorted() + ["claude-sdk", "openai-agents", "zeta"]
    for identifier in harnesses {
      for style in [HarnessIconStyle.color, .monochrome] {
        for scheme in [ColorScheme.light, .dark] {
          let key = AgentHarnessImageKey(
            identifier: identifier, style: style, scheme: scheme, scale: scale)
          let image = try #require(key.image())
          #expect(key.image() === image)
          #expect(image.size == CGSize(width: 16, height: 16))
          #if os(macOS)
            let pixels = unsafe image.cgImage(forProposedRect: nil, context: nil, hints: nil)
          #else
            #expect(image.scale == scale)
            let pixels = image.cgImage
          #endif
          let actual = try #require(pixels)
          let renderer = ImageRenderer(
            content: HarnessIcon(harness: identifier, style: style)
              .environment(\.colorScheme, scheme))
          renderer.scale = scale
          let reference = try #require(renderer.cgImage)
          let width = Int(16 * scale)
          try #require(actual.width == width && actual.height == width)
          try #require(reference.width == width && reference.height == width)
          let drawn = try rgba(actual)
          let expected = try rgba(reference)
          let difference = zip(drawn, expected).reduce(0) { sum, channels in
            sum + abs(Int(channels.0) - Int(channels.1))
          }
          #expect(
            Double(difference) / Double(255 * drawn.count) < 0.012,
            "\(identifier) \(style) \(scheme) at \(scale)x")
        }
      }
    }
  }

  private func rgba(_ image: CGImage) throws -> Data {
    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    let bitmap = try #require(
      unsafe CGContext(
        data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
        bytesPerRow: image.width * 4, space: space,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    bitmap.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    let pixels = try #require(bitmap.makeImage()?.dataProvider?.data)
    return pixels as Data
  }
}
