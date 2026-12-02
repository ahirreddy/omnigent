#if os(macOS)
  import AppKit
  import SwiftUI

  /// Rasterizes the filled harness marks at sidebar size. Soft fields, strokes and monograms
  /// use the harness view's renderer.
  @MainActor
  enum MacHarnessMarkBitmap {
    static func image(for key: AgentHarnessImageKey) -> NSImage? {
      let identifier = HarnessAppearance(harness: key.identifier).identifier
      guard let drawing = HarnessMarkPaths.shared.drawing(identifier, key.style),
        drawing.clip == nil,
        drawing.parts.allSatisfy({ $0.part.blur == nil && $0.part.stroke == nil })
      else { return nil }

      let side: CGFloat = 16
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
      var environment = EnvironmentValues()
      environment.colorScheme = key.scheme
      for (part, path) in drawing.parts {
        context.addPath(path.cgPath)
        let rule: CGPathFillRule = part.evenOdd ? .evenOdd : .winding
        switch part.paint {
        case .foreground:
          context.setFillColor(Color.primary.resolve(in: environment).cgColor)
          context.fillPath(using: rule)
        case .color(let hex):
          context.setFillColor(Color(hex: hex).resolve(in: environment).cgColor)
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
      guard let image = context.makeImage() else { return nil }
      return NSImage(cgImage: image, size: NSSize(width: side, height: side))
    }

    private static func fill(
      _ stops: [UInt32], opacity: Double = 1, start: CGPoint = .zero, end: CGPoint,
      in context: CGContext, rule: CGPathFillRule
    ) -> Bool {
      let colors = stops.compactMap { Color(hex: $0, alpha: opacity).cgColor }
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
#endif
