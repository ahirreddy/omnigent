public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Matches a visible tab to its pane in the workspace.
public struct PaneNumberBadge {
  let number: Int

  /// Creates a badge for the given pane number.
  public init(_ number: Int) { self.number = number }

  /// Displays the pane number with a VoiceOver label.
  public func makeView(in context: NativeViewContext) -> NativeView {
    let font = NativeFont.monospacedDigitSystemFont(
      ofSize: context.font(.caption2).pointSize, weight: .semibold)
    let label = contentLabel(String(number), font: font, lines: 1)
    label.describeContent("Pane \(number)")
    let stack = NativeStack(.vertical, alignment: .center, views: [label])
    let fit = label.contentSizeThatFits()
    let tint = NativeColor.primaryText.applyingOpacity(0.1)
    stack.backdrop = ThemeBackdrop(.card(tint: .system(tint)), in: context, radius: 3)
    return SizedContent(stack, width: max(fit.width + 6, 14), height: max(fit.height, 15))
  }
}
