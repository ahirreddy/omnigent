import Foundation
import OmnigentPlatform

/// The CLI font size after Dynamic Type, for metrics that follow the text (marker columns).
struct CLIFontSize {
  let points: CGFloat

  init(_ context: NativeViewContext) {
    points = context.transcriptAppearance.fontSize * context.bodyScale
  }

  /// The space the CLI font adds between a text's lines, as a share of its size.
  nonisolated static let lineSpacingRatio: CGFloat = 0.22
  /// One monospaced character's advance, as a share of the size.
  nonisolated static let characterRatio: CGFloat = 0.602
  /// One line's own height, as a share of the size.
  nonisolated static let lineHeightRatio: CGFloat = 1.22

  /// One monospaced character's advance.
  var character: CGFloat { points * Self.characterRatio }
  /// The space between two lines of one text.
  var lineSpacing: CGFloat { points * Self.lineSpacingRatio }
  /// One line's own height, without the spacing.
  var lineHeight: CGFloat { points * Self.lineHeightRatio }
  /// One line, with the CLI line spacing.
  var line: CGFloat { lineHeight + lineSpacing }
  /// The gap that leaves exactly one empty line between two texts.
  var blankLine: CGFloat { line + lineSpacing }
}
