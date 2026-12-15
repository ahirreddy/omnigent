import Foundation
import QuartzCore

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

final class DraftAttachmentIcon: DraftChipBase {
  private let ring = CAShapeLayer()
  #if os(macOS)
    private let image = NSImageView()
    private var spinner: NSProgressIndicator?
  #else
    private let image = UIImageView()
    private var spinner: UIActivityIndicatorView?
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(macOS)
      wantsLayer = true
      image.imageScaling = .scaleProportionallyUpOrDown
      layer?.addSublayer(ring)
      setAccessibilityElement(false)
      image.setAccessibilityElement(false)
      image.cell?.setAccessibilityElement(false)
    #else
      isAccessibilityElement = false
      image.contentMode = .scaleAspectFit
      layer.addSublayer(ring)
    #endif
    ring.fillColor = nil
    ring.lineWidth = 2
    ring.lineCap = .round
    addSubview(image)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  func update(_ file: DraftAttachment, tint: PlatformColor, reduceMotion: Bool) {
    let symbol: String?
    var fraction: Double?
    var spins = false
    switch file.state {
    case .ready, .uploaded: symbol = file.kind == .image ? "photo" : "doc"
    case .failed, .uncertain: symbol = "exclamationmark.triangle.fill"
    case .uploading(let progress):
      fraction = progress
      spins = progress == nil && !reduceMotion
      symbol = progress == nil && reduceMotion ? "arrow.up.circle" : nil
    }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    ring.isHidden = fraction == nil
    ring.strokeColor = tint.cgColor
    ring.strokeEnd = CGFloat(min(1, max(0, fraction ?? 0)))
    CATransaction.commit()
    #if os(macOS)
      image.image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
      image.contentTintColor = tint
      if spins && spinner == nil {
        let progress = NSProgressIndicator(frame: bounds)
        progress.style = .spinning
        progress.controlSize = .small
        progress.setAccessibilityElement(false)
        progress.startAnimation(nil)
        addSubview(progress)
        spinner = progress
      }
    #else
      image.image = symbol.flatMap { UIImage(systemName: $0) }
      image.tintColor = tint
      if spins && spinner == nil {
        let progress = UIActivityIndicatorView(style: .medium)
        progress.isAccessibilityElement = false
        addSubview(progress)
        progress.startAnimating()
        spinner = progress
      }
    #endif
    if !spins {
      spinner?.removeFromSuperview()
      spinner = nil
    }
  }

  private func place() {
    image.frame = bounds
    spinner?.frame = bounds
    let path = CGMutablePath()
    path.addArc(
      center: CGPoint(x: bounds.midX, y: bounds.midY),
      radius: max(0, min(bounds.width, bounds.height) / 2 - 1),
      startAngle: -.pi / 2, endAngle: 3 * .pi / 2, clockwise: false)
    ring.path = path
  }
  #if os(macOS)
    override func layout() {
      super.layout()
      place()
    }
  #else
    override func layoutSubviews() {
      super.layoutSubviews()
      place()
    }
  #endif
}
