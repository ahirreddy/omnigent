import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct ImagePreview: WorkspaceScreen {
  let format: ImageFormat
  let data: Data
  let byteCount: UInt64

  func makeView() -> NativeView {
    let pane = ImagePreviewPane(frame: .zero)
    update(pane)
    return pane
  }

  func update(_ view: NativeView, context: NativeViewContext?) {
    guard let pane = view as? ImagePreviewPane else { return }
    pane.bind(context) { [weak pane] in pane?.show(self) }
  }
}

private final class ImagePreviewPane: WorkspaceSurface {
  private let canvas = Checkerboard(frame: .zero)
  private let size = WorkspaceLabel(style: .caption, secondary: true)
  private let failure = WorkspaceStatus(frame: .zero)
  private var decoded: (image: NativeImage, size: CGSize)?
  private var bytes: Data?

  override init(frame: CGRect) {
    super.init(frame: frame)
    canvas.identify(nil, label: "Image preview")
    size.align(.center)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func show(_ preview: ImagePreview) {
    if bytes != preview.data {
      bytes = preview.data
      decoded = WorkspacePlatform.image(from: preview.data)
    }
    display(failure, when: decoded == nil)
    display(size, when: decoded != nil)
    display(canvas, when: decoded != nil)
    canvas.image = decoded?.image
    if let decoded {
      size.value =
        "\(Int(decoded.size.width)) x \(Int(decoded.size.height)) \(preview.format.rawValue)"
    } else {
      failure.show(
        "Cannot Display Image", symbol: "photo.badge.exclamationmark",
        detail: "This \(preview.format.rawValue) image could not be decoded.")
    }
  }

  override func placeContents() {
    guard let decoded else {
      failure.place(in: bounds)
      return
    }
    let available = max(1, bounds.width - 48)
    let captionHeight = size.height(for: available)
    let maxWidth = min(available, max(decoded.size.width, 64) * 4)
    let maxHeight = min(max(1, bounds.height - captionHeight - 56), 420)
    let scale = min(maxWidth / max(1, decoded.size.width), maxHeight / max(1, decoded.size.height))
    let width = floor(decoded.size.width * scale)
    let height = floor(decoded.size.height * scale)
    let top = floor((bounds.height - height - 8 - captionHeight) / 2)
    canvas.place(x: floor((bounds.width - width) / 2), y: top, width: width, height: height)
    size.place(x: 24, y: top + height + 8, width: available, height: captionHeight)
  }
}

private final class Checkerboard: NativeView {
  var image: NativeImage? {
    didSet {
      #if os(macOS)
        needsDisplay = true
      #else
        setNeedsDisplay()
      #endif
    }
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(macOS)
      setAccessibilityElement(true)
      setAccessibilityRole(.image)
    #else
      isOpaque = false
      contentMode = .redraw
      isAccessibilityElement = true
      accessibilityTraits = .image
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  override func draw(_ rect: CGRect) {
    #if os(macOS)
      guard let context = NSGraphicsContext.current?.cgContext else { return }
      let separator = NSColor.separatorColor
    #else
      guard let context = UIGraphicsGetCurrentContext() else { return }
      let separator = UIColor.separator
    #endif
    context.setFillColor(NativeColor.gray.withAlphaComponent(0.18).cgColor)
    let tile: CGFloat = 8
    for row in 0...Int(bounds.height / tile) {
      for column in 0...Int(bounds.width / tile) where (row + column).isMultiple(of: 2) {
        context.fill(
          CGRect(x: CGFloat(column) * tile, y: CGFloat(row) * tile, width: tile, height: tile))
      }
    }
    context.interpolationQuality = .none
    image?.draw(in: bounds)
    context.setStrokeColor(separator.cgColor)
    context.stroke(bounds.insetBy(dx: 0.5, dy: 0.5))
  }
}
