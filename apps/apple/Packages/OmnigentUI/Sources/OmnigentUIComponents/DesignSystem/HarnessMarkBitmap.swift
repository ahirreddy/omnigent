import CoreGraphics
import CoreText
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct AgentHarnessImageKey: Hashable {
  let identifier: String?
  var style: HarnessIconStyle = .color
  let scheme: InterfaceScheme
  let scale: CGFloat
  var side: CGFloat = 16
  var monogram = false
  var rightToLeft = false
  var foreground: NativeColor?

  private static var images: [Self: NativeImage] = [:]

  func image() -> NativeImage? {
    guard style != .hidden else { return nil }
    if let image = Self.images[self] { return image }
    guard let rendered = HarnessMarkBitmap.image(for: self) else { return nil }
    #if os(macOS)
      let image = NSImage(cgImage: rendered, size: NSSize(width: side, height: side))
    #else
      let image = UIImage(cgImage: rendered, scale: scale, orientation: .up)
    #endif
    if Self.images.count >= 64 { Self.images.removeAll(keepingCapacity: true) }
    Self.images[self] = image
    return image
  }
}

/// Rasterizes each style once per scale and scheme, including clipped multicolor marks.
@MainActor
enum HarnessMarkBitmap {
  static func image(for key: AgentHarnessImageKey) -> CGImage? {
    let appearance = HarnessAppearance(harness: key.identifier)
    let side = key.side
    guard key.style != .hidden, side.isFinite, key.scale.isFinite, side > 0,
      key.scale > 0, side * key.scale <= 4096
    else { return nil }
    let pixels = Int((side * key.scale).rounded(.up))
    guard pixels > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
      let context = unsafe CGContext(
        data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
        space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }

    let factor = side * key.scale / HarnessMark.side
    context.translateBy(x: 0, y: CGFloat(pixels))
    context.scaleBy(x: factor, y: -factor)
    context.setFlatness(1)
    var environment = NativeViewContext()
    environment.colorScheme = key.scheme
    environment.isRightToLeft = key.rightToLeft
    guard !key.monogram,
      let drawing = HarnessMarkPaths.shared.drawing(appearance.identifier, key.style)
    else {
      monogram(appearance, style: key.style, context: context, environment: environment)
      return context.makeImage()
    }
    return render(drawing, in: context, environment: environment, key: key, factor: factor)
  }

  private static func render(
    _ drawing: HarnessMarkPaths.Drawing, in context: CGContext,
    environment: NativeViewContext, key: AgentHarnessImageKey, factor: CGFloat
  ) -> CGImage? {
    if let clip = drawing.clip {
      context.addPath(clip)
      context.clip()
    }
    for (part, path) in drawing.parts {
      context.saveGState()
      defer { context.restoreGState() }
      if let blur = part.blur, case .color(let hex) = part.paint {
        // Place the solid path off the bitmap and draw only its soft shadow into the clip.
        let offset = CGFloat(context.width * 4)
        context.setShadow(
          offset: CGSize(width: offset, height: 0), blur: blur * factor,
          color: NativeColor(hex: hex).cgColor)
        context.translateBy(x: -offset / factor, y: 0)
        context.addPath(path)
        context.setFillColor(NativeColor.black.cgColor)
        context.fillPath()
        continue
      }
      context.addPath(path)
      if let stroke = part.stroke {
        context.setLineWidth(stroke)
        context.setLineJoin(.round)
        context.setLineCap(.round)
        context.replacePathWithStrokedPath()
      }
      let rule: CGPathFillRule = part.evenOdd ? .evenOdd : .winding
      switch part.paint {
      case .foreground:
        context.setFillColor((key.foreground ?? .primaryText).resolved(in: environment).cgColor)
        context.fillPath(using: rule)
      case .color(let hex):
        context.setFillColor(NativeColor(hex: hex).resolved(in: environment).cgColor)
        context.fillPath(using: rule)
      case .gradient(let stops):
        guard fill(stops, end: CGPoint(x: 0, y: HarnessMark.side), in: context, rule: rule)
        else { return nil }
      case .sweep(let stops, let opacity):
        let trailing = CGPoint(x: HarnessMark.side, y: 0)
        let reversed = environment.layoutDirection == .rightToLeft
        guard
          fill(
            stops, opacity: opacity, start: reversed ? trailing : .zero,
            end: reversed ? .zero : trailing, in: context, rule: rule)
        else { return nil }
      }
    }
    return context.makeImage()
  }

  private static func monogram(
    _ appearance: HarnessAppearance, style: HarnessIconStyle, context: CGContext,
    environment: NativeViewContext
  ) {
    let side = HarnessMark.side
    let bounds = CGRect(x: 0, y: 0, width: side, height: side)
    let path = unsafe CGPath(
      roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), cornerWidth: side * 0.28,
      cornerHeight: side * 0.28, transform: nil)
    let plain = style != .color || (appearance.tint == nil && !appearance.usesCodexGradient)
    context.addPath(path)
    if plain {
      context.setStrokeColor(
        NativeColor.secondaryText.resolved(in: environment).applyingOpacity(0.6).cgColor)
      context.strokePath()
    } else if appearance.usesCodexGradient {
      _ = fill(
        [0xB1A7FF, 0x7A9DFF, 0x3941FF], end: CGPoint(x: 0, y: side), in: context, rule: .winding)
    } else if let tint = appearance.tint {
      context.setFillColor(tint.cgColor)
      context.fillPath()
    }
    let text = NSAttributedString(
      string: appearance.monogram,
      attributes: [
        .font: NativeFont.systemFont(ofSize: side * 0.5, weight: .bold),
        .foregroundColor: plain ? NativeColor.primaryText.resolved(in: environment) : .white,
      ])
    let line = CTLineCreateWithAttributedString(text)
    let box = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
    context.translateBy(x: 0, y: side)
    context.scaleBy(x: 1, y: -1)
    context.textPosition = CGPoint(x: side / 2 - box.midX, y: side / 2 - box.midY)
    CTLineDraw(line, context)
  }

  private static func fill(
    _ stops: [UInt32], opacity: Double = 1, start: CGPoint = .zero, end: CGPoint,
    in context: CGContext, rule: CGPathFillRule
  ) -> Bool {
    let colors = stops.map { NativeColor(hex: $0, alpha: opacity).cgColor }
    guard colors.count == stops.count,
      let gradient = unsafe CGGradient(
        colorsSpace: context.colorSpace, colors: colors as CFArray, locations: nil)
    else { return false }
    context.saveGState()
    context.clip(using: rule)
    context.drawLinearGradient(gradient, start: start, end: end, options: [])
    context.restoreGState()
    return true
  }
}
