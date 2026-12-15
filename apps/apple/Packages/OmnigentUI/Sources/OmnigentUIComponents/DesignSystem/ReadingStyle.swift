import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The transcript's Markdown typography, scaled from the user's reading size.
nonisolated struct TypeRamp: Hashable, Sendable {
  /// Body prose, in points.
  var body: CGFloat
  /// Native text measurement and drawing use the same accessibility weight.
  var usesBoldText = false
  var usesCompactLeading = false

  /// The chat heading sizes in body ems, H1 through H6.
  private static let headingScales: [CGFloat] = [1.65, 1.4, 1.2, 1.05, 1, 1]
  /// Code, inline and in blocks, as a multiple of the body.
  static let codeScale: CGFloat = 0.875
  /// The gap between paragraphs and other blocks.
  static let paragraphSpacing: CGFloat = 16
  /// The gap between list items: a list reads as one block, tighter than paragraphs.
  static let listSpacing: CGFloat = 4
  /// Code and quoted-question line heights snap to the platform's grid.
  #if os(macOS)
    static let grid: CGFloat = 2
  #else
    static let grid: CGFloat = 4
  #endif

  /// The platform's body size before Dynamic Type.
  #if os(macOS)
    static let defaultBody: CGFloat = 14
  #else
    static let defaultBody: CGFloat = 17
  #endif

  /// A heading's size for `level` (1 is the largest).
  func heading(_ level: Int) -> CGFloat {
    let scale = Self.headingScales[min(max(level, 1), Self.headingScales.count) - 1]
    return body * scale
  }

  /// Code size: smaller than prose, so inline code never outgrows its line or a code block.
  var code: CGFloat { body * Self.codeScale }

  /// Chat body line height, including wrapped lines.
  var bodyLineHeight: CGFloat { body * (usesCompactLeading ? 1.4 : 1.6) }

  func headingLineHeight(_ level: Int) -> CGFloat { heading(level) * 1.35 }

  /// Code blocks keep their own platform rhythm.
  var codeLineHeight: CGFloat {
    #if os(macOS)
      Self.snapped(code * 1.6)
    #else
      Self.snapped(code * 1.5)
    #endif
  }

  /// `value` on the nearest grid line, at least one grid step.
  static func snapped(_ value: CGFloat) -> CGFloat {
    max(grid, (value / grid).rounded() * grid)
  }
}

extension NativeViewContext {
  private enum RampKey: NativeContextKey {
    static let defaultValue = TypeRamp(body: TypeRamp.defaultBody)
  }

  var typeRamp: TypeRamp {
    get { self[RampKey.self] }
    set { self[RampKey.self] = newValue }
  }

  var bodyScale: CGFloat {
    #if os(macOS)
      1
    #else
      let traits = UITraitCollection(preferredContentSizeCategory: dynamicTypeSize.category)
      return UIFontMetrics(forTextStyle: .body).scaledValue(for: 100, compatibleWith: traits) / 100
    #endif
  }

  mutating func applyReadingStyle(_ appearance: TranscriptAppearance, hasHinge: Bool) {
    transcriptAppearance = appearance
    typeRamp = TypeRamp(
      body: appearance.chatFontSize * bodyScale, usesBoldText: legibilityWeight == .bold,
      usesCompactLeading: hasHinge)
    if appearance.isCLI { applyCLIPalette() }
  }
}
