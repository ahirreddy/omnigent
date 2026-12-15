import Foundation

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// What CLI text is built with as TextKit text: the monospaced font's size, the pixels per point
/// a text's height rounds up to, and the CLI's colors. Equal styles build equal text.
nonisolated struct CLITextStyle: Hashable, Sendable {
  var points: CGFloat
  var scale: CGFloat
  var palette: CLIPalette
  /// The session's commands and skills, whose leading one a prompt tints.
  var promptCommands: [SlashCommand] = []
  /// The composer's tint, which a prompt's leading command takes; `nil` tints none.
  var commandTint: SRGB?

  var metrics: CLITextMetrics { CLITextMetrics(points: points, scale: scale) }
}

/// Maps monospaced CLI line and column metrics to TextKit's line height and spacing.
nonisolated struct CLITextMetrics: Equatable, Sendable {
  let points: CGFloat
  let scale: CGFloat
  /// A CLI line uses rounded ascent and the ceiling of the descent.
  let lineHeight: CGFloat
  /// The same line as TextKit sets it: its ascent and descent rounded.
  let textKitLineHeight: CGFloat

  init(points: CGFloat, scale: CGFloat) {
    self.points = points
    self.scale = max(scale, 1)
    let font = PlatformFont.monospacedSystemFont(ofSize: points, weight: .regular)
    let ascent = font.ascender.rounded()
    lineHeight = ascent + (-font.descender).rounded(.up)
    textKitLineHeight = ascent + (-font.descender).rounded()
  }

  /// One monospaced character, as the CLI's columns count it.
  var character: CGFloat { points * CLIFontSize.characterRatio }
  /// The space between two lines of one text.
  var lineSpacing: CGFloat { points * CLIFontSize.lineSpacingRatio }
  /// The line height the CLI views estimate (``CLIFontSize/lineHeight``).
  var estimatedLineHeight: CGFloat { points * CLIFontSize.lineHeightRatio }
  /// The gap between two blocks: one line (``CLIFontSize/line``).
  var line: CGFloat { estimatedLineHeight + lineSpacing }
  /// The gap that leaves one empty line between two texts (``CLIFontSize/blankLine``).
  var blankLine: CGFloat { line + lineSpacing }
  /// From one line's top to the next's.
  var pitch: CGFloat { lineHeight + lineSpacing }
  /// Extra spacing to keep TextKit lines on the CLI pitch.
  var textKitSpacing: CGFloat { pitch - textKitLineHeight }

  /// `value` rounded up to a display pixel.
  func ceiled(_ value: CGFloat) -> CGFloat {
    (value * scale - 0.001).rounded(.up) / scale
  }

  /// `value` on the nearest pixel.
  func rounded(_ value: CGFloat) -> CGFloat {
    (value * scale).rounded() / scale
  }

  /// The height of the lines and the gaps between them.
  func textHeight(lines: Int) -> CGFloat {
    let count = CGFloat(max(1, lines))
    return ceiled(count * lineHeight + (count - 1) * lineSpacing)
  }

  /// The CLI font with `weight`, italic when `italic`.
  func font(weight: PlatformFont.Weight = .regular, italic: Bool = false) -> PlatformFont {
    let base = PlatformFont.monospacedSystemFont(ofSize: points, weight: weight)
    return italic ? MessageTextPlatform.italic(base) : base
  }
}

nonisolated extension SRGB {
  /// The color as the platform's text draws it.
  var platformColor: PlatformColor {
    #if os(macOS)
      if isDisplayP3 { return NSColor(displayP3Red: red, green: green, blue: blue, alpha: 1) }
      return NSColor(srgbRed: red, green: green, blue: blue, alpha: 1)
    #else
      if isDisplayP3 { return UIColor(displayP3Red: red, green: green, blue: blue, alpha: 1) }
      return UIColor(red: red, green: green, blue: blue, alpha: 1)
    #endif
  }
}
