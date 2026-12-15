import CoreImage
import CoreImage.CIFilterBuiltins

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// A scannable QR image for server pairing and mobile links.
public struct QRCodeTile: AuthContent {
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
  public func render(in view: AuthView) { add(to: view) }

  func add(to view: AuthView, limit: CGFloat? = nil) {
    let tile = view.row(
      "qr", make: { QRImage(frame: .zero) },
      height: { _, width in
        min(limit ?? width, width)
      })
    tile.show(image, label: label)
    tile.identify("pairing.qr-code")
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

/// The code's modules stay crisp at any display scale, with a white border in every appearance.
private final class QRImage: AuthSurface {
  private let tile = AuthSurface(frame: .zero)
  private let code = CALayer()
  private let failure = AuthLabel.authText()

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(tile)
    #if os(macOS)
      tile.wantsLayer = true
      tile.layer?.backgroundColor = NSColor.white.cgColor
      tile.layer?.cornerRadius = 12
      tile.layer?.addSublayer(code)
      failure.textColor = .darkGray
      failure.stringValue = "The code could not be drawn."
      failure.alignment = .center
      setAccessibilityElement(true)
      setAccessibilityRole(.image)
    #else
      tile.backgroundColor = .white
      tile.layer.cornerRadius = 12
      tile.layer.addSublayer(code)
      failure.textColor = .darkGray
      failure.text = "The code could not be drawn."
      failure.textAlignment = .center
      isAccessibilityElement = true
      accessibilityTraits = .image
    #endif
    code.magnificationFilter = .nearest
    code.minificationFilter = .nearest
    tile.addSubview(failure)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  func show(_ image: CGImage?, label: String) {
    code.contents = image
    failure.isHidden = image != nil
    let description = image == nil ? "The code could not be drawn." : label
    #if os(macOS)
      setAccessibilityLabel(description)
    #else
      accessibilityLabel = description
    #endif
  }

  #if os(macOS)
    override func layout() {
      super.layout()
      position()
    }
  #else
    override func layoutSubviews() {
      super.layoutSubviews()
      position()
    }
  #endif

  private func position() {
    let size = min(bounds.width, bounds.height)
    tile.frame = CGRect(x: (bounds.width - size) / 2, y: 0, width: size, height: size)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    code.frame = tile.bounds.insetBy(dx: 12, dy: 12)
    CATransaction.commit()
    failure.frame = code.frame
  }
}
