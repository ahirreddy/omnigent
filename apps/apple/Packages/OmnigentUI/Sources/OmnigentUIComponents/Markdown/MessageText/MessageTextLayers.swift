import OmnigentPlatform
import QuartzCore

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

// The shapes and how they are collected are in `MessageTextLayout.swift`, shared with drawn runs.

extension MessageTextShape {
  /// The shape as a Core Animation layer, in a flipped parent's coordinates.
  func layer(palette: MessageTextPalette) -> CALayer {
    let layer = CALayer()
    switch self {
    case .codeBlock(let rect):
      layer.frame = rect
      layer.backgroundColor = palette.codeSurface.cgColor
      layer.cornerRadius = Theme.Radius.large
      layer.cornerCurve = .continuous
      layer.masksToBounds = true
      layer.borderWidth = 1
      layer.borderColor = palette.border.cgColor
      let header = CALayer()
      header.frame = CGRect(
        x: 0, y: 0, width: rect.width, height: MessageTextBuilder.codeHeaderHeight)
      header.backgroundColor = palette.hover.cgColor
      let rule = CALayer()
      rule.frame = CGRect(
        x: 0, y: MessageTextBuilder.codeHeaderHeight, width: rect.width, height: 1)
      rule.backgroundColor = palette.separator.cgColor
      layer.sublayers = [header, rule]
    case .table(let table):
      return table.layer()
    case .image(let image, let rect):
      layer.frame = rect
      layer.contents = image
    case .fill(let rect, let fill):
      layer.frame = rect
      switch fill {
      case .separator: layer.backgroundColor = palette.separator.cgColor
      case .border: layer.backgroundColor = palette.border.cgColor
      case .hover: layer.backgroundColor = palette.hover.cgColor
      case .quoteBar:
        layer.backgroundColor = palette.tertiary.cgColor
        layer.cornerRadius = 1.5
      }
    }
    return layer
  }
}

extension MessageTableBackdrop {
  fileprivate func layer() -> CALayer {
    let layer = CALayer()
    layer.frame = self.frame
    layer.cornerRadius = MessageTextMetrics.tableCardRadius
    layer.backgroundColor = self.colors.card.cgColor
    layer.borderColor = self.colors.border.cgColor
    layer.borderWidth = 1
    let grid = CALayer()
    grid.frame = self.grid.offsetBy(dx: -self.frame.minX, dy: -self.frame.minY)
    grid.cornerRadius = MessageTextMetrics.tableGridRadius
    grid.masksToBounds = true
    grid.borderWidth = 1
    grid.borderColor = self.colors.border.cgColor
    grid.backgroundColor = self.colors.grid.cgColor
    let header = CALayer()
    header.frame = CGRect(
      x: 0, y: 0, width: grid.bounds.width, height: self.headerBottom - self.gridTop)
    header.backgroundColor = self.colors.header.cgColor
    grid.addSublayer(header)
    layer.addSublayer(grid)
    return layer
  }
}

/// The surfaces behind a message share the text container’s coordinates.
final class MessageTextLayersView: NativeView {
  #if os(macOS)
    private let root = CALayer()
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  #else
    private var root: CALayer { layer }
  #endif

  init() {
    super.init(frame: .zero)
    #if os(macOS)
      root.isGeometryFlipped = true
      layer = root
      wantsLayer = true
    #else
      isUserInteractionEnabled = false
      accessibilityElementsHidden = true
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) is not supported")
  }

  private var style: MessageTextStyle?
  /// The shapes drawn now, for tests.
  private(set) var shapes: [MessageTextShape] = []

  func show(_ shapes: [MessageTextShape], palette: MessageTextPalette) {
    guard shapes != self.shapes || palette.style != style else { return }
    style = palette.style
    self.shapes = shapes
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    root.sublayers = shapes.map { $0.layer(palette: palette) }
    CATransaction.commit()
  }
}
