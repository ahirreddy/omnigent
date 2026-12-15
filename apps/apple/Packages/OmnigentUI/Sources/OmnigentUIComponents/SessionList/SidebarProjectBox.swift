#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Where a row sits in its project's box: the folder's row opens it, the folder's last row
/// closes it, and a collapsed folder's row is the whole box.
enum SidebarBoxPart: Hashable {
  case top
  case middle
  case bottom
  case single

  /// The box starts at this row's top.
  var opens: Bool { self == .top || self == .single }
  /// The box ends at this row's bottom.
  var closes: Bool { self == .bottom || self == .single }
}

/// A project's box around its folder's row and everything listed in it, so a project reads as a
/// group without indenting its sessions: a source list's grouping on the Mac, an inset-grouped
/// section on iPhone and iPad.
enum SidebarBoxMetrics {
  /// Between a box's edge and a selected or hovered row inside it.
  static let padding = Theme.Spacing.extraSmall
  /// Between a box and the rows above and below it.
  static let gap = Theme.Spacing.tiny
  #if os(macOS)
    /// From the list's row edges to the box: a selection's own inset, less the padding.
    static let rowInset = Theme.Spacing.medium
    static let inset = rowInset - padding
    static let contentInset = rowInset + padding
    /// The box's corners, around a selection's.
    static let radius = Theme.Radius.small + padding
  #else
    static let radius = Theme.Radius.large
  #endif
}

#if os(macOS)
  extension SidebarBoxPart {
    func draw(in bounds: CGRect, context: CGContext) {
      let inset = SidebarBoxMetrics.inset
      let top = opens ? SidebarBoxMetrics.gap : 0
      let bottom = closes ? SidebarBoxMetrics.gap : 0
      let fill = CGRect(
        x: inset, y: top, width: bounds.width - 2 * inset, height: bounds.height - top - bottom)
      guard !fill.isEmpty else { return }
      context.saveGState()
      defer { context.restoreGState() }
      context.clip(to: fill)
      // Extend open ends beyond the clip so adjacent cells share straight edges.
      let radius = SidebarBoxMetrics.radius
      let start: CGFloat = opens ? 0 : radius
      let end: CGFloat = closes ? 0 : radius
      let box = CGRect(
        x: fill.minX, y: fill.minY - start, width: fill.width, height: fill.height + start + end)
      // A cell can inherit copy mode, which replaces the sidebar instead of tinting it.
      context.setBlendMode(.normal)
      let primary = NSColor.primaryText
      context.setFillColor(primary.withAlphaComponent(0.04).cgColor)
      context.addPath(NSBezierPath(roundedRect: box, xRadius: radius, yRadius: radius).cgPath)
      context.fillPath()
      context.setStrokeColor(primary.withAlphaComponent(0.10).cgColor)
      context.setLineWidth(1)
      context.addPath(
        NSBezierPath(
          roundedRect: box.insetBy(dx: 0.5, dy: 0.5),
          xRadius: radius - 0.5, yRadius: radius - 0.5
        ).cgPath)
      context.strokePath()
    }
  }
#endif
