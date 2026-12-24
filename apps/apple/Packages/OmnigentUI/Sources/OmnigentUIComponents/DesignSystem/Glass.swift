public import CoreGraphics
public import OmnigentPlatform
import Synchronization

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

nonisolated enum GlassStyle {
  static func tintOpacity(increased: Bool) -> Double { increased ? 0.85 : 0.4 }

  static func contrastBackgrounds(
    canvas: SRGB, surface: SRGB, foreground: SRGB, increased: Bool
  ) -> [SRGB] {
    let opacity = tintOpacity(increased: increased)
    return [canvas, canvas.mixed(with: foreground, by: denseContent)].map {
      $0.mixed(with: surface, by: opacity)
    }
  }

  static let denseContent = 0.25
}

extension NativeViewContext {
  private enum FlatGlass: NativeContextKey { static let defaultValue = false }

  /// Draws a flat material fallback when rendering without a window server.
  public var flattensGlass: Bool {
    get { self[FlatGlass.self] }
    set { self[FlatGlass.self] = newValue }
  }
}

/// Non-intercepting themed surface behind a native control or workspace.
public final class ThemeBackdrop: NativeView {
  /// Visual role determining the surface's material and theme gradient.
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

  /// Creates a backdrop ready to resize with its parent.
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
        if !next.solid && !next.contrast && !next.flat { tint = tint?.applyingOpacity(0.24) }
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

  /// Updates the backdrop only when its resolved appearance changes.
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
      background.backgroundColor =
        tint.map {
          SRGB(color).mixed(with: SRGB($0.resolve(in: context)), by: next.solid ? 0.04 : 0.05).color
            .cgColor
        } ?? color.cgColor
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

func boundedScrollView(_ content: NativeView, maxHeight: CGFloat) -> NativeScrollPane {
  #if os(macOS)
    NativeScrollPane(
      content: content, maximumHeight: maxHeight, scrollView: InnerScrollView(frame: .zero))
  #else
    NativeScrollPane(content: content, maximumHeight: maxHeight)
  #endif
}

final class SidewaysScrollView: NativeLayoutView {
  private let document: NativeView
  private var pane: NativeScrollPane?

  init(content: NativeView) {
    document = content
    super.init(frame: .zero)
    addSubview(content)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let natural = document.contentSizeThatFits()
    let width = limit.width ?? natural.width
    var height = ceil(natural.height)
    #if os(macOS)
      if natural.width > width + 0.5 && NSScroller.preferredScrollerStyle == .legacy {
        height += NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)
      }
    #endif
    return CGSize(width: width, height: height)
  }

  override func arrange(in rect: CGRect) {
    let size = document.contentSizeThatFits()
    guard size.width > rect.width + 0.5 else {
      if let pane {
        document.removeFromSuperview()
        pane.removeFromSuperview()
        self.pane = nil
        addSubview(document)
      }
      let left = isLayoutRightToLeft ? rect.maxX - size.width : rect.minX
      document.place(x: left, y: rect.minY, width: size.width, height: size.height)
      return
    }
    if pane == nil {
      document.removeFromSuperview()
      #if os(macOS)
        let scroll = InnerScrollView(frame: .zero)
      #else
        let scroll = UIScrollView(frame: .zero)
      #endif
      let content = NativeScrollPane(content: document, axis: .horizontal, scrollView: scroll)
      addSubview(content)
      pane = content
    }
    pane?.place(in: rect)
  }
}

extension NativeView {
  /// Counts a body evaluation under `name` for the Debug frame monitor; no-op in Release.
  public func countsRenders(_ name: String) -> Self {
    #if DEBUG
      FrameMonitor.count(name)
      RenderTally.count(name)
    #endif
    return self
  }
}

#if DEBUG
  @MainActor
  enum RenderTally {
    private static var isRecording = false
    private static var counts: [String: Int] = [:]

    static func count(_ name: String) {
      if isRecording { counts[name, default: 0] += 1 }
    }

    static func recordingAsync(_ update: @MainActor () async throws -> Void) async rethrows
      -> [String: Int]
    {
      counts = [:]
      isRecording = true
      defer { isRecording = false }
      try await update()
      return counts
    }

    static func recording(_ update: () -> Void) -> [String: Int] {
      counts = [:]
      isRecording = true
      defer { isRecording = false }
      update()
      return counts
    }
  }
#endif

nonisolated enum LayoutTally {
  static func count(_ name: String) {
    #if DEBUG
      recorded.withLock { tally in
        if tally.isRecording { tally.counts[name, default: 0] += 1 }
      }
    #endif
  }

  #if DEBUG
    private static let recorded = Mutex<(isRecording: Bool, counts: [String: Int])>((false, [:]))

    static func recording(_ update: () throws -> Void) rethrows -> [String: Int] {
      recorded.withLock { $0 = (true, [:]) }
      defer { recorded.withLock { $0.isRecording = false } }
      try update()
      return recorded.withLock { $0.counts }
    }
  #endif
}

#if os(macOS)
  typealias InnerScrollView = NativeInnerScrollView
#endif
