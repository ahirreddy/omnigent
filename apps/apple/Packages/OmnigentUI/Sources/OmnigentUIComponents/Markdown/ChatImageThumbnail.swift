import Foundation
import ImageIO

/// Decodes only the pixels the inline preview needs. Enlargement and export use the original.
nonisolated struct ChatImageThumbnail: Sendable {
  let pixels: CGImage
  let natural: CGSize

  @concurrent static func decode(_ data: Data, displayScale: CGFloat = 2) async -> Self? {
    guard let source = Source(data) else { return nil }
    return source.thumbnail(displayScale: displayScale)
  }

  nonisolated struct Source {
    private let image: CGImageSource
    let natural: CGSize

    init?(_ data: Data) {
      guard !Task.isCancelled, let source = CGImageSourceCreateWithData(data as CFData, nil),
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
        let width = properties[kCGImagePropertyPixelWidth] as? CGFloat,
        let height = properties[kCGImagePropertyPixelHeight] as? CGFloat, width > 0, height > 0
      else { return nil }
      let rotated = (5...8).contains(properties[kCGImagePropertyOrientation] as? Int ?? 1)
      natural =
        rotated ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
      image = source
    }

    func thumbnail(displayScale: CGFloat) -> ChatImageThumbnail? {
      guard !Task.isCancelled else { return nil }
      let fitted = ChatImageZoom.fitted(natural, in: CGSize(width: 560, height: 256))
      let maxPixels = min(
        max(natural.width, natural.height), max(1, displayScale) * max(fitted.width, fitted.height))
      let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceShouldCacheImmediately: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: max(1, ceil(maxPixels)),
      ]
      guard let pixels = CGImageSourceCreateThumbnailAtIndex(image, 0, options as CFDictionary)
      else { return nil }
      return ChatImageThumbnail(pixels: pixels, natural: natural)
    }
  }
}
