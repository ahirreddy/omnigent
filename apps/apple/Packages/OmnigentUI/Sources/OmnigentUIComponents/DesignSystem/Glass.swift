public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// The glass the components use, from the environment's theme and accessibility settings.
nonisolated enum GlassStyle {
  /// Tint for material fallbacks and Increase Contrast. Standard glass uses the system tint.
  static func tintOpacity(increased: Bool) -> Double {
    increased ? 0.85 : 0.4
  }

  /// What text on tinted glass sits on: the tint over the bare canvas, and over dense content
  /// (glass blurs text beneath into about a quarter of its color over the canvas).
  static func contrastBackgrounds(
    canvas: SRGB, surface: SRGB, foreground: SRGB, increased: Bool
  ) -> [SRGB] {
    let opacity = tintOpacity(increased: increased)
    return [canvas, canvas.mixed(with: foreground, by: denseContent)].map {
      $0.mixed(with: surface, by: opacity)
    }
  }

  /// How much of the text color a blurred, densely written transcript averages to.
  static let denseContent = 0.25
}

extension NativeViewContext {
  private enum FlatGlass: NativeContextKey {
    static let defaultValue = false
  }

  /// Draw a material when rendering without a window server.
  public var flattensGlass: Bool {
    get { self[FlatGlass.self] }
    set { self[FlatGlass.self] = newValue }
  }
}

/// A non-intercepting surface behind a native control or workspace.
public final class ThemeBackdrop: NativeView {
  /// The surface's role determines its material and placement of the theme gradient.
  public enum Style: Equatable {
    case canvas
    case bar
    case sidebar
    case card(tint: ThemeColor? = nil, stroke: ThemeColor? = nil)
    case glass(interactive: Bool = false)
  }

  private struct Appearance: Equatable {
    let style: Style
    let palette: ThemePalette
    let dark: Bool
    let contrast: Bool
    let solid: Bool
    let flat: Bool
    let radius: CGFloat
  }

  private var last: Appearance?
  private var gradient: CAGradientLayer?
  private var material: NativeView?
  private var background: CALayer {
    #if os(macOS)
      guard let layer else { preconditionFailure("A backdrop must be layer-backed") }
    #endif
    return layer
  }

  /// Creates a backdrop ready to size with its parent.
  public init(_ style: Style, in context: NativeViewContext, radius: CGFloat = 0) {
    super.init(frame: .zero)
    #if os(macOS)
      wantsLayer = true
      setAccessibilityElement(false)
      autoresizingMask = [.width, .height]
    #else
      isUserInteractionEnabled = false
      autoresizingMask = [.flexibleWidth, .flexibleHeight]
    #endif
    configure(style, in: context, radius: radius)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  #if os(macOS)
    public override var isFlipped: Bool { true }
    public override func hitTest(_ point: NSPoint) -> NSView? { nil }
    public override func layout() {
      super.layout()
      resize()
    }
  #else
    public override func layoutSubviews() {
      super.layoutSubviews()
      resize()
    }
  #endif

  private func configureBackground(_ next: Appearance, in context: NativeViewContext) {
    let palette = next.palette
    if next.style == .sidebar {
      let canvas = next.solid ? palette.canvas ?? ThemeColor.surface.resolve(in: context) : nil
      var tint = palette.sidebarTint ?? canvas
      #if os(macOS)
        // NSSplitViewItem supplies the sidebar's material beneath the theme.
        if !next.solid && !next.contrast && !next.flat {
          tint = tint?.applyingOpacity(0.24)
        }
      #endif
      background.backgroundColor = tint?.cgColor
      if let wash = palette.sidebarWash {
        let tint = CAGradientLayer()
        tint.colors = [NativeColor.clear.cgColor, wash.cgColor]
        tint.locations = [0.35, 1]
        gradient = tint
        background.addSublayer(tint)
      }
    } else {
      #if os(macOS)
        let fallback = NSColor.windowBackgroundColor
      #else
        let fallback = UIColor.systemBackground
      #endif
      background.backgroundColor = (palette.canvas ?? fallback).resolved(in: context).cgColor
      if next.style == .canvas && palette.canvasGlow && next.dark && !next.contrast && !next.solid {
        let glow = CAGradientLayer()
        glow.type = .radial
        glow.colors = [
          NativeColor.white.withAlphaComponent(0.06).cgColor,
          NativeColor.white.withAlphaComponent(0).cgColor,
        ]
        glow.startPoint = CGPoint(x: 0.5, y: 0.5)
        glow.endPoint = CGPoint(x: 1, y: 1)
        gradient = glow
        background.addSublayer(glow)
      }
    }
  }

  /// Updates only on changes to the visible appearance.
  public func configure(_ style: Style, in context: NativeViewContext, radius: CGFloat = 0) {
    let next = Appearance(
      style: style, palette: context.omnigentTheme.palette(for: context.colorScheme),
      dark: context.isDark, contrast: context.colorSchemeContrast == .increased,
      solid: context.accessibilityReduceTransparency, flat: context.flattensGlass, radius: radius)
    guard next != last else { return }
    last = next
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    material?.removeFromSuperview()
    material = nil
    gradient?.removeFromSuperlayer()
    gradient = nil
    background.cornerRadius = radius
    background.cornerCurve = .continuous
    background.masksToBounds = true
    background.borderWidth = 0
    background.backgroundColor = nil
    switch style {
    case .bar, .canvas, .sidebar:
      configureBackground(next, in: context)
    case .card(let tint, let stroke):
      let color = ThemeColor.surface.resolve(in: context)
      if let tint {
        background.backgroundColor =
          SRGB(color).mixed(
            with: SRGB(tint.resolve(in: context)), by: next.solid ? 0.04 : 0.05
          ).color.cgColor
      } else {
        background.backgroundColor = color.cgColor
      }
      background.borderColor = (stroke ?? .border).resolve(in: context).cgColor
      background.borderWidth = next.contrast ? 1.5 : 0.5
    case .glass(let interactive):
      let color = ThemeColor.surface.resolve(in: context)
      if next.solid {
        background.backgroundColor = color.cgColor
      } else {
        installGlass(next, color: color, interactive: interactive)
      }
      if next.contrast || next.flat || next.solid {
        background.borderColor = ThemeColor.border.resolve(in: context).cgColor
        background.borderWidth = next.contrast ? 1.5 : 0.5
      }
    }
    resize()
  }

  private func installGlass(_ appearance: Appearance, color: NativeColor, interactive: Bool) {
    let tint = color.applyingOpacity(GlassStyle.tintOpacity(increased: appearance.contrast))
    #if os(macOS)
      if appearance.flat {
        let effect = NSVisualEffectView()
        effect.material = .popover
        effect.blendingMode = .withinWindow
        effect.wantsLayer = true
        effect.layer?.backgroundColor = tint.cgColor
        material = effect
      } else {
        let effect = NSGlassEffectView()
        effect.cornerRadius = appearance.radius
        if appearance.contrast { effect.tintColor = tint }
        if #available(macOS 27, *) { effect.effectIsInteractive = interactive }
        material = effect
      }
    #else
      if appearance.flat {
        let effect = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
        effect.contentView.backgroundColor = tint
        material = effect
      } else {
        let glass = UIGlassEffect(style: .regular)
        if appearance.contrast { glass.tintColor = tint }
        glass.isInteractive = interactive
        let effect = UIVisualEffectView(effect: glass)
        effect.cornerConfiguration = .corners(radius: .fixed(appearance.radius))
        material = effect
      }
    #endif
    background.masksToBounds = appearance.flat
    if let material { addSubview(material) }
  }

  private func resize() {
    material?.frame = bounds
    guard let gradient else { return }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    if gradient.type == .radial {
      let radius = max(bounds.width, bounds.height) * 0.56
      gradient.frame = CGRect(
        x: bounds.midX - radius, y: bounds.height * 0.46 - radius,
        width: 2 * radius, height: 2 * radius)
    } else {
      gradient.frame = bounds
    }
    CATransaction.commit()
  }
}
