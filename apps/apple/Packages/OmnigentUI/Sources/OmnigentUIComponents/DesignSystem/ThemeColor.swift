public import OmnigentPlatform
import Synchronization

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Theme color resolved at render time from the active theme and color scheme.
nonisolated public struct ThemeColor: Hashable, Sendable {
  enum Role: Hashable, Sendable {
    case accent
    case controlTint
    case brandAccent
    case attention
    case attentionFill
    case mutedText
    case link
    case selection
    case rowSelection
    case focus
    case running
    case success
    case warning
    case info
    case failure
    case diffAdded
    case diffRemoved
    case approval
    case prGreen
    case prRed
    case prAmber
    case prPurple
    case userBubble
    case surface
    case border
    case hover
    case codeSurface
    case onAccent
    case primary
    case secondary
    case fixed(NativeColor)
  }

  let role: Role
  var alpha: Double = 1

  /// Primary action fill darkened as needed so ``onAccent`` meets WCAG AA/AAA.
  public static let accent = Self(role: .accent)
  /// Theme accent adjusted to read as text on the canvas and sidebar for system controls.
  public static let controlTint = Self(role: .controlTint)
  /// Unmodified brand accent from the palette, for swatches.
  public static let brandAccent = Self(role: .brandAccent)
  /// Contrast-adjusted brand accent for "needs you" text and glyphs.
  public static let attention = Self(role: .attention)
  /// Translucent fill behind ``attention`` text on a capsule.
  public static let attentionFill = Self(role: .attentionFill)
  /// Secondary text guaranteed to meet WCAG AA across canvas, sidebar, and selected rows.
  public static let mutedText = Self(role: .mutedText)
  /// Link color.
  public static let link = Self(role: .link)
  /// Text selection highlight.
  public static let selection = Self(role: .selection)
  /// Softened theme hue for selected rows.
  public static let rowSelection = Self(role: .rowSelection)
  /// Neutral border color for focused or drop-targeted fields.
  public static let focus = Self(role: .focus)
  /// Muted tint for running indicators.
  public static let running = Self(role: .running)
  /// Success status color.
  public static let success = Self(role: .success)
  /// Warning status color.
  public static let warning = Self(role: .warning)
  /// Informational status color.
  public static let info = Self(role: .info)
  /// Destructive / error status color.
  public static let failure = Self(role: .failure)
  /// Diff added lines.
  public static let diffAdded = Self(role: .diffAdded)
  /// Diff removed lines.
  public static let diffRemoved = Self(role: .diffRemoved)
  /// Approval card icon.
  public static let approval = Self(role: .approval)
  /// Pull request open or ready.
  public static let prGreen = Self(role: .prGreen)
  /// Pull request conflicts, failing, or closed.
  public static let prRed = Self(role: .prRed)
  /// Pull request checks running.
  public static let prAmber = Self(role: .prAmber)
  /// Pull request merged.
  public static let prPurple = Self(role: .prPurple)
  /// Neutral fill for user message bubbles.
  public static let userBubble = Self(role: .userBubble)
  /// System primary label color.
  public static let primary = Self(role: .primary)
  /// System secondary label color.
  public static let secondary = Self(role: .secondary)

  static let surface = Self(role: .surface)
  static let border = Self(role: .border)
  static let hover = Self(role: .hover)
  static let codeSurface = Self(role: .codeSurface)
  static let onAccent = Self(role: .onAccent)

  /// Wraps a fixed system color that does not change with the theme.
  public static func system(_ color: NativeColor) -> Self { Self(role: .fixed(color)) }

  /// Returns the color with its alpha scaled by `opacity`.
  public func opacity(_ opacity: Double) -> Self {
    var copy = self
    copy.alpha *= opacity
    return copy
  }

  /// Resolves against the environment's theme, scheme, and contrast setting.
  @MainActor public func resolve(in environment: NativeViewContext) -> NativeColor {
    let base =
      surface(environment) ?? brand(environment)
      ?? status(environment.colorScheme == .dark) ?? fallback
    let resolved = base.resolved(in: environment)
    return alpha == 1 ? resolved : resolved.applyingOpacity(alpha)
  }

  @MainActor private func surface(_ environment: NativeViewContext) -> NativeColor? {
    let dark = environment.colorScheme == .dark
    let increased = environment.colorSchemeContrast == .increased
    let palette = environment.omnigentTheme.palette(for: environment.colorScheme)
    switch role {
    case .surface:
      let canvas = palette.canvas ?? (dark ? NativeColor(white: 0.08, alpha: 1) : .white)
      return SRGB(canvas).mixed(with: dark ? .white : .black, by: dark ? 0.06 : 0.025).color
    case .border: return NativeColor.primaryText.applyingOpacity(increased ? 0.5 : 0.14)
    case .hover: return NativeColor.primaryText.applyingOpacity(increased ? 0.12 : 0.05)
    case .focus: return NativeColor.primaryText.applyingOpacity(increased ? 0.6 : 0.3)
    case .rowSelection:
      return palette.accent.applyingOpacity(
        ThemeContrast.roles(in: environment).rowSelectionOpacity)
    case .codeSurface:
      let canvas = palette.canvas ?? (dark ? NativeColor(white: 0.08, alpha: 1) : .white)
      return SRGB(canvas).mixed(with: .black, by: dark ? 0.18 : 0.035).color
    case .onAccent: return ThemeContrast.roles(in: environment).onPrimary.color
    case .mutedText: return ThemeContrast.roles(in: environment).mutedText.color
    default: return nil
    }
  }

  @MainActor private func brand(_ environment: NativeViewContext) -> NativeColor? {
    let palette = environment.omnigentTheme.palette(for: environment.colorScheme)
    switch role {
    case .accent: return ThemeContrast.roles(in: environment).primaryFill.color
    case .controlTint: return ThemeContrast.roles(in: environment).controlTint.color
    case .brandAccent: return palette.brandAccent
    case .attention: return ThemeContrast.roles(in: environment).attention.color
    case .attentionFill:
      let roles = ThemeContrast.roles(in: environment)
      return roles.attention.color.applyingOpacity(roles.capsuleOpacity)
    case .link: return palette.link
    case .selection: return palette.selection
    case .userBubble:
      return NativeColor.primaryText.applyingOpacity(environment.colorScheme == .dark ? 0.1 : 0.06)
    default: return nil
    }
  }

  private static let statusPairs: [Role: (light: NativeColor, dark: NativeColor)] = [
    .success: StatusColors.success, .warning: StatusColors.warning, .info: StatusColors.info,
    .failure: StatusColors.destructive, .diffAdded: StatusColors.diffAdded,
    .diffRemoved: StatusColors.diffRemoved, .approval: StatusColors.approval,
    .prGreen: StatusColors.prGreen, .prRed: StatusColors.prRed, .prAmber: StatusColors.prAmber,
    .prPurple: StatusColors.prPurple,
  ]

  private func status(_ dark: Bool) -> NativeColor? {
    Self.statusPairs[role].map { dark ? $0.dark : $0.light }
  }

  private var fallback: NativeColor {
    switch role {
    case .primary: .primaryText
    case .fixed(let color): color
    default: .secondaryText
    }
  }
}

/// Contrast-safe brand colors shifted in lightness until they meet WCAG AA/AAA on all surfaces.
nonisolated enum ThemeContrast {
  struct Key: Hashable, Sendable {
    let palette: ThemePalette
    let dark: Bool
    let increased: Bool
  }

  struct Roles: Hashable, Sendable {
    let primaryFill: SRGB
    let onPrimary: SRGB
    let controlTint: SRGB
    let attention: SRGB
    let capsuleOpacity: Double
    let mutedText: SRGB
    let rowSelectionOpacity: Double
  }

  static let capsuleOpacities = [0.15, 0.12, 0.09, 0.06]
  private static let cache = Mutex<[Key: Roles]>([:])

  static func roles(_ key: Key) -> Roles {
    if let cached = cache.withLock({ $0[key] }) { return cached }
    let roles = derive(key)
    cache.withLock { entries in
      if entries.count > 64 { entries.removeAll() }
      entries[key] = roles
    }
    return roles
  }

  @MainActor static func roles(in environment: NativeViewContext) -> Roles {
    let dark = environment.colorScheme == .dark
    return roles(
      Key(
        palette: environment.omnigentTheme.palette(for: environment.colorScheme), dark: dark,
        increased: environment.colorSchemeContrast == .increased))
  }

  static func textMinimum(increased: Bool) -> Double {
    CLIPalette.textMinimum(increased: increased)
  }

  static func surfaces(_ key: Key) -> [SRGB] {
    let palette = key.palette
    let canvas = palette.canvas.map { composite($0, over: .white) } ?? defaultCanvas(key.dark)
    let systemSidebar = defaultSidebar(key.dark)
    let sidebar = palette.sidebarTint.map { composite($0, over: systemSidebar) } ?? systemSidebar
    return [canvas, surface(canvas, dark: key.dark), systemSidebar, sidebar]
  }

  static func selectedRows(_ key: Key) -> [SRGB] {
    selectedRows(key, opacity: roles(key).rowSelectionOpacity)
  }

  private static func selectedRows(_ key: Key, opacity: Double) -> [SRGB] {
    surfaces(key)[2...].map { sidebar in
      sidebar.mixed(with: composite(key.palette.accent, over: sidebar), by: opacity)
    }
  }

  static func rowSelectionOpacity(_ key: Key) -> Double {
    let strongest: SRGB = key.dark ? .white : .black
    let headroom = textMinimum(increased: key.increased) + 1
    var opacity = key.increased ? 0.24 : (key.dark ? 0.14 : 0.08)
    while opacity > 0.06,
      selectedRows(key, opacity: opacity).contains(where: {
        SRGB.contrast(strongest, $0) < headroom
      })
    {
      opacity -= 0.02
    }
    return opacity
  }

  static func glass(_ key: Key) -> [SRGB] {
    let canvas = surfaces(key)[0]
    return GlassStyle.contrastBackgrounds(
      canvas: canvas, surface: surface(canvas, dark: key.dark),
      foreground: key.dark ? .white : .black, increased: key.increased)
  }

  static func surface(_ canvas: SRGB, dark: Bool) -> SRGB {
    canvas.mixed(with: dark ? .white : .black, by: dark ? 0.06 : 0.025)
  }

  static func capsule(_ text: SRGB, key: Key, opacity: Double) -> SRGB {
    surface(surfaces(key)[0], dark: key.dark).mixed(with: text, by: opacity)
  }

  static func primaryAction(_ accent: SRGB, minimum: Double) -> (fill: SRGB, label: SRGB) {
    let fill = shift(accent, toward: .black, until: { SRGB.contrast(.white, $0) >= minimum })
    return (fill?.color ?? .black, .white)
  }

  static func shift(_ color: SRGB, toward target: SRGB, until passes: (SRGB) -> Bool) -> (
    color: SRGB, amount: Double
  )? {
    var amount = 0.0
    while amount <= 1 {
      let candidate = color.mixed(with: target, by: amount)
      if passes(candidate) { return (candidate, amount) }
      amount += 0.02
    }
    return nil
  }

  static func attention(_ brand: SRGB, key: Key, minimum: Double) -> (
    color: SRGB, capsuleOpacity: Double
  ) {
    let surfaces = surfaces(key)
    var color = brand
    for opacity in capsuleOpacities {
      color = brand
      for _ in 0..<6 {
        let backgrounds = surfaces + [capsule(color, key: key, opacity: opacity)]
        let next = brand.ensuringContrast(minimum, against: backgrounds)
        if next == color { break }
        color = next
      }
      let backgrounds = surfaces + [capsule(color, key: key, opacity: opacity)]
      if backgrounds.allSatisfy({ SRGB.contrast(color, $0) >= minimum }) {
        return (color, opacity)
      }
    }
    return (color, capsuleOpacities.last ?? 0)
  }

  private static func derive(_ key: Key) -> Roles {
    let minimum = textMinimum(increased: key.increased)
    let canvas = surfaces(key)[0]
    let accent = composite(key.palette.accent, over: canvas)
    let primary = primaryAction(accent, minimum: minimum)
    let brand = composite(key.palette.brandAccent, over: canvas)
    let muted = SRGB(
      key.dark ? DesignTokens.darkMutedForeground : DesignTokens.lightMutedForeground)
    let selection = rowSelectionOpacity(key)
    let backgrounds = surfaces(key) + selectedRows(key, opacity: selection) + glass(key)
    let attention = attention(brand, key: key, minimum: minimum)
    return Roles(
      primaryFill: primary.fill, onPrimary: primary.label,
      controlTint: accent.ensuringContrast(minimum, against: surfaces(key)),
      attention: attention.color, capsuleOpacity: attention.capsuleOpacity,
      mutedText: muted.ensuringContrast(minimum, against: backgrounds),
      rowSelectionOpacity: selection)
  }

  private static func defaultCanvas(_ dark: Bool) -> SRGB { dark ? SRGB(hex: 0x1E1E1E) : .white }
  private static func defaultSidebar(_ dark: Bool) -> SRGB {
    dark ? SRGB(hex: 0x323236) : SRGB(hex: 0xE3E3E8)
  }

  static func composite(_ color: NativeColor, over background: SRGB) -> SRGB {
    let resolved = color.components
    let opaque = SRGB(
      red: Double(resolved.red), green: Double(resolved.green), blue: Double(resolved.blue))
    return background.mixed(with: opaque, by: Double(resolved.opacity))
  }
}

nonisolated extension NativeColor {
  /// Creates a color from a 24-bit sRGB hex value.
  public convenience init(hex: UInt32, alpha: Double = 1) {
    let red = Double((hex >> 16) & 0xFF) / 255
    let green = Double((hex >> 8) & 0xFF) / 255
    let blue = Double(hex & 0xFF) / 255
    #if os(macOS)
      self.init(srgbRed: red, green: green, blue: blue, alpha: alpha)
    #else
      self.init(red: red, green: green, blue: blue, alpha: alpha)
    #endif
  }

  /// Platform primary text color.
  public static var primaryText: NativeColor { .primaryLabel }

  /// Platform supplementary text color.
  public static var secondaryText: NativeColor { .secondaryLabel }

  /// Platform system accent color.
  public static var systemAccent: NativeColor { .controlAccent }

  /// Captures a dynamic system color for fixed drawing, text layout, and cache keys.
  @MainActor public func resolved(in context: NativeViewContext) -> NativeColor {
    #if os(macOS)
      let appearance: NSAppearance.Name =
        switch (context.colorScheme, context.colorSchemeContrast) {
        case (.light, .standard): .aqua
        case (.dark, .standard): .darkAqua
        case (.light, .increased): .accessibilityHighContrastAqua
        case (.dark, .increased): .accessibilityHighContrastDarkAqua
        }
      var result = self
      NSAppearance(named: appearance)?.performAsCurrentDrawingAppearance {
        result = self.usingColorSpace(.extendedSRGB) ?? self
      }
      return result
    #else
      let traits = UITraitCollection {
        $0.userInterfaceStyle = context.isDark ? .dark : .light
        $0.accessibilityContrast = context.colorSchemeContrast == .increased ? .high : .normal
      }
      return resolvedColor(with: traits)
    #endif
  }

  /// Composes an additional opacity multiplier with the existing alpha channel.
  public func applyingOpacity(_ amount: Double) -> NativeColor {
    withAlphaComponent(cgColor.alpha * amount)
  }

  struct Components: Equatable {
    let red: Double
    let green: Double
    let blue: Double
    let opacity: Double
  }

  var components: Components {
    #if os(macOS)
      guard let value = usingColorSpace(.sRGB) else {
        return Components(red: 0, green: 0, blue: 0, opacity: cgColor.alpha)
      }
      return Components(
        red: value.redComponent, green: value.greenComponent, blue: value.blueComponent,
        opacity: value.alphaComponent)
    #else
      var red: CGFloat = 0
      var green: CGFloat = 0
      var blue: CGFloat = 0
      var alpha: CGFloat = 0
      guard unsafe getRed(&red, green: &green, blue: &blue, alpha: &alpha) else {
        return Components(red: 0, green: 0, blue: 0, opacity: cgColor.alpha)
      }
      return Components(red: red, green: green, blue: blue, opacity: alpha)
    #endif
  }
}
