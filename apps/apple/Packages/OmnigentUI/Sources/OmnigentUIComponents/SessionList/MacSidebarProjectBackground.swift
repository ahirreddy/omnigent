#if os(macOS)
  import AppKit
  import OmnigentPlatform

  extension SidebarProjectSource {
    func drawBackground(
      in bounds: CGRect, environment: NativeViewContext, hovered: Bool, targeted: Bool
    ) {
      guard let context = NSGraphicsContext.current?.cgContext else { return }
      box.draw(in: bounds, context: context)
      let inset = SidebarBoxMetrics.rowInset
      let top = SidebarBoxMetrics.gap + SidebarBoxMetrics.padding
      let bottom = box.closes ? top : 1
      let rect = CGRect(
        x: inset, y: top, width: max(0, bounds.width - 2 * inset),
        height: max(0, bounds.height - top - bottom))
      let shape = NSBezierPath(
        roundedRect: rect, xRadius: Theme.Radius.small, yRadius: Theme.Radius.small)
      let selected = opensBoard && pages.isBoardShown
      if selected {
        let fill = environment.appearsActive ? Theme.selection : ThemeColor.primary.opacity(0.08)
        fill.resolve(in: environment).setFill()
        shape.fill()
      }
      if hovered && opensBoard {
        ThemeColor.hover.resolve(in: environment).setFill()
        shape.fill()
      }
      if targeted || (selected && environment.colorSchemeContrast == .increased) {
        ThemeColor.border.resolve(in: environment).setStroke()
        shape.lineWidth = targeted ? 1.5 : 1
        shape.stroke()
      }
    }
  }
#endif
