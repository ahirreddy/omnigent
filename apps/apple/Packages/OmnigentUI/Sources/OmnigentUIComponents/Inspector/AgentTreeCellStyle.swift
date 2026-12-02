import SwiftUI

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct AgentTreeCellStyle: Equatable {
  let scheme: ColorScheme
  let scale: CGFloat
  let failure: Color
  let attention: Color
  let success: Color

  init(environment: EnvironmentValues) {
    scheme = environment.colorScheme
    scale = environment.displayScale
    failure = Theme.failure.resolve(in: environment)
    attention = Theme.attention.resolve(in: environment)
    success = Theme.success.resolve(in: environment)
  }

  func tint(_ activity: AgentTreeActivity) -> PlatformColor {
    switch activity {
    case .needsYou: PlatformColor(attention)
    case .failed: PlatformColor(failure)
    case .done: PlatformColor(success)
    default:
      #if os(macOS)
        .secondaryLabelColor
      #else
        .secondaryLabel
      #endif
    }
  }
}

struct AgentHarnessImageKey: Hashable {
  let identifier: String?
  var style: HarnessIconStyle = .color
  let scheme: ColorScheme
  let scale: CGFloat

  private static var images: [Self: PlatformImage] = [:]

  func image() -> PlatformImage? {
    if let image = Self.images[self] { return image }
    #if os(macOS)
      let image = MacHarnessMarkBitmap.image(for: self) ?? renderedImage()
    #else
      let image = renderedImage()
    #endif
    guard let image else { return nil }
    if Self.images.count >= 64 { Self.images.removeAll(keepingCapacity: true) }
    Self.images[self] = image
    return image
  }

  private func renderedImage() -> PlatformImage? {
    let renderer = ImageRenderer(
      content: HarnessIcon(harness: identifier, style: style)
        .environment(\.colorScheme, scheme))
    renderer.scale = scale
    guard let rendered = renderer.cgImage else { return nil }
    #if os(macOS)
      return NSImage(cgImage: rendered, size: NSSize(width: 16, height: 16))
    #else
      return UIImage(cgImage: rendered, scale: scale, orientation: .up)
    #endif
  }
}

struct AgentGraphCardStyle: Equatable {
  let cell: AgentTreeCellStyle
  let running: Color
  let border: Color

  init(_ environment: EnvironmentValues) {
    cell = AgentTreeCellStyle(environment: environment)
    running = Theme.running.resolve(in: environment)
    border = ThemeColor.border.resolve(in: environment)
  }

  func outline(_ activity: AgentTreeActivity) -> PlatformColor {
    switch activity {
    case .needsYou, .failed: cell.tint(activity)
    case .working: PlatformColor(running)
    default: PlatformColor(border)
    }
  }
}
