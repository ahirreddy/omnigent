import CoreGraphics
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// How a session row shows the harness that runs it.
nonisolated public enum HarnessIconStyle: String, Hashable, Sendable, CaseIterable, Codable {
  /// Brand colors while the session or its sandbox is alive, the text color otherwise.
  case colorWhileActive = "color-while-active"
  /// The harness's mark in its brand colors, where it has them.
  case color
  /// The mark in the text color.
  case monochrome
  /// No mark.
  case hidden

  /// The style until one is chosen.
  public static let `default` = Self.colorWhileActive

  /// The menu title.
  public var title: String {
    switch self {
    case .colorWhileActive: "Color while active"
    case .color: "Always color"
    case .monochrome: "Always monochrome"
    case .hidden: "No icon"
    }
  }

  /// The style to draw for a mark whose session is alive or not: Color while active picks color
  /// or monochrome, and every other style stays as it is.
  /// - Parameter isActive: The session or its sandbox is alive.
  /// - Returns: Color, monochrome or hidden.
  public func resolved(isActive: Bool) -> Self {
    guard self == .colorWhileActive else { return self }
    return isActive ? .color : .monochrome
  }
}

/// A harness's mark as vector parts in a 24-unit square: the one-color glyph, and the brand's
/// colored one where it has one.
nonisolated struct HarnessMark: Sendable {
  enum Paint: Sendable {
    /// The text color around the mark.
    case foreground
    case color(UInt32)
    /// Top to bottom.
    case gradient([UInt32])
    /// Leading to trailing.
    case sweep([UInt32], opacity: Double)
  }

  struct Part: Sendable {
    let path: String
    let paint: Paint
    var evenOdd = true
    /// The line width of a part that is drawn as a line rather than filled.
    var stroke: CGFloat?
    /// The blur of a soft color field, in the mark's units.
    var blur: CGFloat?
  }

  static let side: CGFloat = 24

  let mono: [Part]
  /// The brand's colored parts; empty for a mark that has none.
  var color: [Part] = []
  /// The outline the colored parts are cut to.
  var clip: String?

  /// The parts to draw for `style`: the colored ones when the mark has them and color is on.
  func parts(_ style: HarnessIconStyle) -> [Part] {
    style == .color && !color.isEmpty ? color : mono
  }
}

/// Parsed harness marks, built once each.
@MainActor
final class HarnessMarkPaths {
  static let shared = HarnessMarkPaths()

  struct Drawing {
    let parts: [(part: HarnessMark.Part, path: CGPath)]
    let clip: CGPath?
  }

  private struct Key: Hashable {
    let identifier: String
    let style: HarnessIconStyle
  }

  private var drawings: [Key: Drawing] = [:]

  func drawing(_ identifier: String, _ style: HarnessIconStyle) -> Drawing? {
    let key = Key(identifier: identifier, style: style)
    if let known = drawings[key] { return known }
    guard let mark = HarnessMark.marks[identifier] else { return nil }
    let isColored = style == .color && !mark.color.isEmpty
    let drawing = Drawing(
      parts: mark.parts(style).map { ($0, SVGPath.parse($0.path)) },
      clip: isColored ? mark.clip.map(SVGPath.parse) : nil)
    drawings[key] = drawing
    return drawing
  }
}

/// A cached, display-scale bitmap of the brand mark or an unknown harness's monogram.
struct HarnessIcon {
  let harness: String?
  var style = HarnessIconStyle.color
  var size: CGFloat = 16
  var foreground: NativeColor?

  func makeView(in context: NativeViewContext, monogram: Bool = false) -> NativeView {
    let image = AgentHarnessImageKey(
      identifier: harness, style: style, scheme: context.colorScheme,
      scale: context.displayScale, side: size, monogram: monogram,
      rightToLeft: context.isRightToLeft, foreground: foreground
    ).image()
    let title = HarnessAppearance(harness: harness).label
    #if os(macOS)
      let view = NSImageView()
      view.setAccessibilityLabel(title)
      view.imageScaling = .scaleProportionallyUpOrDown
    #else
      let view = UIImageView()
      view.contentMode = .scaleAspectFit
      view.isAccessibilityElement = true
      view.accessibilityLabel = title
    #endif
    view.image = image
    view.isHidden = style == .hidden
    return view
  }
}
