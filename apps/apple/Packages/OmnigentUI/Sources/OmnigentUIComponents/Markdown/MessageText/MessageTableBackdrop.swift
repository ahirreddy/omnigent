import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Theme roles used by the chat table's toolbar, grid, and shaded header.
nonisolated struct MessageTableColors: Hashable, Sendable {
  let card: NativeColor
  let grid: NativeColor
  let header: NativeColor
  let border: NativeColor

  @MainActor init(environment: NativeViewContext) {
    let palette = environment.omnigentTheme.palette(for: environment.colorScheme)
    let dark = environment.colorScheme == .dark
    let canvas = palette.canvas ?? (dark ? NativeColor(white: 0.08, alpha: 1) : .white)
    grid = canvas.resolved(in: environment)
    card = (palette.sidebarTint ?? ThemeColor.surface.resolve(in: environment))
      .resolved(in: environment)
    header = ThemeColor.userBubble.opacity(0.8).resolve(in: environment)
    border = ThemeColor.border.resolve(in: environment)
  }
}

/// Shared geometry for the live text layer and the cached transcript drawing.
nonisolated struct MessageTableBackdrop: Equatable {
  var frame: CGRect
  let gridTop: CGFloat
  var headerBottom: CGFloat
  let colors: MessageTableColors

  var grid: CGRect {
    let padding = MessageTextMetrics.small
    return CGRect(
      x: frame.minX + padding, y: gridTop, width: max(0, frame.width - 2 * padding),
      height: max(0, frame.maxY - padding - gridTop))
  }

  func draw(in context: CGContext) {
    func panel(_ rect: CGRect, radius: CGFloat, fill: NativeColor, header: Bool) {
      guard rect.width > 1, rect.height > 1 else { return }
      let outline = unsafe CGPath(
        roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), cornerWidth: radius - 0.5,
        cornerHeight: radius - 0.5, transform: nil)
      context.saveGState()
      context.addPath(outline)
      context.clip()
      context.setFillColor(fill.cgColor)
      context.fill(rect)
      if header {
        context.setFillColor(colors.header.cgColor)
        context.fill(
          CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: headerBottom - rect.minY))
      }
      context.restoreGState()
      context.setStrokeColor(colors.border.cgColor)
      context.setLineWidth(1)
      context.addPath(outline)
      context.strokePath()
    }
    panel(frame, radius: MessageTextMetrics.tableCardRadius, fill: colors.card, header: false)
    panel(grid, radius: MessageTextMetrics.tableGridRadius, fill: colors.grid, header: true)
  }
}
