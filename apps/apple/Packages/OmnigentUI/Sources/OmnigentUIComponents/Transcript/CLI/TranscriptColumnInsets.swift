import Foundation

/// The CLI's hanging markers and turn ticks occupy only the leading edge.
struct TranscriptColumnInsets {
  let leading: CGFloat
  let trailing: CGFloat

  init(layoutWidth: LayoutWidth, hasHinge: Bool, cliPoints: CGFloat? = nil) {
    let gutter: CGFloat
    if let cliPoints {
      gutter = CLIMetrics.gutter(points: cliPoints, layoutWidth: layoutWidth)
      leading = gutter + (layoutWidth == .regular ? TurnRail.restingEdge : 0)
    } else {
      gutter = Theme.Spacing.chatGutter(layoutWidth, hasHinge: hasHinge)
      leading = gutter
    }
    trailing = hasHinge ? Theme.Spacing.small : gutter
  }
}

/// CLI layout metrics, in points.
nonisolated enum CLIMetrics {
  @MainActor static func gutter(points: CGFloat, layoutWidth: LayoutWidth) -> CGFloat {
    let markers = points * CLIFontSize.characterRatio * CGFloat(markerColumns)
    return max(layoutWidth == .compact ? compactGutter : gutter, markers + Theme.Spacing.extraSmall)
  }

  /// Horizontal padding at regular width.
  static let gutter: CGFloat = 16
  /// Horizontal padding at compact width.
  static let compactGutter: CGFloat = 10
  /// The vertical gap between blocks: one blank terminal line.
  static let blockGap: CGFloat = 14
  /// The user band's vertical padding.
  static let bandPadding: CGFloat = 14
  /// The width of the `•` / `›` marker column, in character widths.
  static let markerColumns = 2
}

/// The native CLI text column, including space for turn markers and the regular-width rail.
struct TranscriptTableCLIColumn: Equatable {
  let leading: CGFloat
  let width: CGFloat

  init(
    rowWidth: CGFloat, points: CGFloat, layoutWidth: LayoutWidth, maxWidth: CGFloat,
    scale: CGFloat, snap: CGFloat? = nil, contentCeiling: CGFloat? = nil, hasHinge: Bool = false
  ) {
    let sides = TranscriptColumnInsets(
      layoutWidth: layoutWidth, hasHinge: hasHinge, cliPoints: points)
    let limit = layoutWidth == .compact ? CGFloat.infinity : maxWidth
    var content = max(0, min(limit, rowWidth - sides.leading - sides.trailing))
    var placed = content
    if let snap {
      if let contentCeiling, content >= contentCeiling {
        content = contentCeiling
      } else if content < limit {
        content = (content / snap).rounded(.down) * snap
        placed = content
      }
    }
    let padded = placed + sides.leading + sides.trailing
    let origin = max(0, (rowWidth - padded) / 2) + sides.leading
    let scale = max(1, scale)
    leading = (origin * scale).rounded() / scale
    width = content
  }
}
