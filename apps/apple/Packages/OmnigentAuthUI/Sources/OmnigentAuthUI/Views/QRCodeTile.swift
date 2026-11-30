import CoreImage
import CoreImage.CIFilterBuiltins
public import SwiftUI

/// A scannable QR image for server pairing and mobile links.
public struct QRCodeTile: View {
  private let label: String
  private let image: CGImage?

  /// Creates a white QR tile.
  /// - Parameters:
  ///   - text: The payload to encode.
  ///   - label: The purpose announced by VoiceOver.
  public init(text: String, label: String) {
    self.label = label
    image = Self.render(text)
  }

  /// The QR code on a white tile, so it scans in dark mode too.
  public var body: some View {
    Group {
      if let image {
        Image(decorative: image, scale: 1)
          .interpolation(.none)
          .resizable()
          .scaledToFit()
      } else {
        Label("The code could not be drawn.", systemImage: "exclamationmark.triangle")
          .foregroundStyle(.secondary)
      }
    }
    .padding(12)
    .background(.white, in: RoundedRectangle(cornerRadius: 12))
    .accessibilityElement()
    .accessibilityLabel(image == nil ? "The code could not be drawn." : label)
  }

  /// The QR image for `text`, at one pixel per module; `nil` when Core Image can't encode it.
  /// - Parameter text: The text.
  /// - Returns: The image.
  static func render(_ text: String) -> CGImage? {
    let filter = CIFilter.qrCodeGenerator()
    filter.message = Data(text.utf8)
    filter.correctionLevel = "M"
    guard let output = filter.outputImage else { return nil }
    return CIContext().createCGImage(output, from: output.extent)
  }
}
