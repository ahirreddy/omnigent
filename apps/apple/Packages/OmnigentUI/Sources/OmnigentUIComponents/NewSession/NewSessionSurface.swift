#if os(macOS)
  import AppKit
  import OmnigentPlatform

  /// The workspace tray and prompt share a single border where they meet.
  final class NewSessionSurface: NSView {
    enum Part { case workspace, prompt }

    private let part: Part
    private var contrast: ThemeContrast.Key?
    private var focused = false
    private var fill = NSColor.clear
    private var stroke = NSColor.clear
    private var lineWidth: CGFloat = 1
    private var edge: NSGradient?
    private var pixel: CGFloat = 1

    init(_ part: Part, in context: NativeViewContext, focused: Bool = false) {
      self.part = part
      super.init(frame: .zero)
      setAccessibilityElement(false)
      configure(in: context, focused: focused)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func configure(in context: NativeViewContext, focused: Bool = false) {
      let palette = context.omnigentTheme.palette(for: context.colorScheme)
      let dark = context.isDark
      let increased = context.colorSchemeContrast == .increased
      let next = ThemeContrast.Key(palette: palette, dark: dark, increased: increased)
      let pixel = 1 / max(1, context.displayScale)
      guard contrast != next || self.focused != focused || self.pixel != pixel else { return }
      contrast = next
      self.focused = focused
      self.pixel = pixel
      let canvas = (palette.canvas ?? NSColor.windowBackgroundColor).resolved(in: context)
      let foreground = NSColor.primaryText.resolved(in: context)
      let tint = part == .workspace ? (dark ? 0.03 : 0.04) : (dark ? 0.05 : 0)
      let opacity: CGFloat = increased ? 0.5 : (dark ? 0.08 : 0.12) + (focused ? 0.04 : 0)
      fill = SRGB(canvas).mixed(with: SRGB(foreground), by: tint).color
      stroke = foreground.withAlphaComponent(opacity)
      lineWidth = increased ? 1.5 : 1
      if part == .prompt {
        let accent = ThemeContrast.roles(next).primaryFill.color
        let fade = accent.withAlphaComponent(0)
        let color = accent.withAlphaComponent(focused ? (dark ? 0.65 : 0.72) : (dark ? 0.25 : 0.6))
        edge = NSGradient(colors: [fade, color, color, color, color, color, fade])
      }
      needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
      let radius = Theme.Radius.large
      var frame = bounds.insetBy(dx: lineWidth / 2, dy: lineWidth / 2)
      guard !frame.isEmpty else { return }
      if part == .workspace {
        // Clip the lower corners and let the prompt draw the seam.
        NSBezierPath(rect: bounds).addClip()
        frame.size.height += radius + lineWidth
      }
      let shape = NSBezierPath(roundedRect: frame, xRadius: radius, yRadius: radius)
      fill.setFill()
      shape.fill()
      stroke.setStroke()
      shape.lineWidth = lineWidth
      shape.stroke()
      if let edge, bounds.width > 2 * radius {
        edge.draw(
          in: NSRect(
            x: radius, y: bounds.maxY - pixel, width: bounds.width - 2 * radius, height: pixel),
          angle: 0)
      }
    }
  }
#endif
