import CoreGraphics
import Foundation
import ImageIO
import OmnigentCoreFFI

/// Keep a decoded picture and its input coordinate space together across resizes.
nonisolated struct ChromePicture: Sendable {
  let image: CGImage
  let viewport: RemoteViewport

  enum DecodeError: Error { case invalidImage, excessiveDimensions }

  /// Decode off the main actor. Chrome can briefly send an old image under a new page size.
  @concurrent
  static func decode(_ frame: ChromeBrowserFrame) async throws -> Self? {
    let data = frame.jpeg as CFData
    guard frame.width > 0, frame.height > 0,
      let source = CGImageSourceCreateWithData(data, nil),
      CGImageSourceGetType(source) as String? == "public.jpeg",
      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let width = properties[kCGImagePropertyPixelWidth] as? Int,
      let height = properties[kCGImagePropertyPixelHeight] as? Int, width > 0, height > 0
    else { throw DecodeError.invalidImage }
    guard width <= 8192, height <= 8192, width * height <= 16_777_216 else {
      throw DecodeError.excessiveDimensions
    }
    let ratio = Double(frame.width) / Double(frame.height)
    guard abs(Double(width) / Double(height) - ratio) <= ratio * 0.02 else { return nil }
    let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
    guard let image = CGImageSourceCreateImageAtIndex(source, 0, options),
      CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete
    else { throw DecodeError.invalidImage }
    return Self(
      image: image, viewport: RemoteViewport(width: frame.width, height: frame.height, dpr: 1))
  }
}
