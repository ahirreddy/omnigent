public import OmnigentPlatform
import Synchronization

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// A theme color resolved at render time from the environment's theme and color scheme, so a
/// theme switch restyles everything live.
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

  /// `--primary`: the single primary action on a screen (Send, Approve, Submit), and nothing
  /// else. Toolbar items, chips, links, selection and decoration use the other roles. Darkened
  /// where needed so its label (``onAccent``) reads at WCAG AA, or AAA under Increase Contrast.
  public static let accent = Self(role: .accent)
  /// `--primary` as the tint of system controls on iOS (links, pickers, sheet and alert
  /// actions), as the web draws its controls: the theme accent, its lightness moved until it
  /// reads as text on the canvas and the sidebar.
  public static let controlTint = Self(role: .controlTint)
  /// `--brand-accent` exactly as the palette defines it, for swatches. Draw "needs you" with
  /// ``attention``.
  public static let brandAccent = Self(role: .brandAccent)
  /// "Needs you" text and glyphs: the brand accent, with its lightness moved until it reads at
  /// WCAG AA (AAA under Increase Contrast) on the canvas, the sidebar, a selected row and its
  /// own 15% capsule.
  public static let attention = Self(role: .attention)
  /// The "needs you" capsule's tint behind ``attention`` text, laid over ``surface``.
  public static let attentionFill = Self(role: .attentionFill)
  /// Secondary text (section headers, metadata) that reads at WCAG AA on the canvas, the
  /// sidebar and a selected row, where the system's secondary label can fall below it.
  public static let mutedText = Self(role: .mutedText)
  /// `--link`.
  public static let link = Self(role: .link)
  /// `--selection-background`: the text selection highlight.
  public static let selection = Self(role: .selection)
  /// A selected row or item: the theme's hue, softened (the web's `--sidebar-active`).
  public static let rowSelection = Self(role: .rowSelection)
  /// A focused or drop-targeted field's border: neutral, so focus never reads as an action.
  public static let focus = Self(role: .focus)
  /// Running: muted, as the web's running spinner.
  public static let running = Self(role: .running)
  /// `--success`.
  public static let success = Self(role: .success)
  /// `--warning`.
  public static let warning = Self(role: .warning)
  /// `--info`.
  public static let info = Self(role: .info)
  /// `--destructive`.
  public static let failure = Self(role: .failure)
  /// Diff added lines.
  public static let diffAdded = Self(role: .diffAdded)
  /// Diff removed lines.
  public static let diffRemoved = Self(role: .diffRemoved)
  /// The approval card icon.
  public static let approval = Self(role: .approval)
  /// Pull request open or ready.
  public static let prGreen = Self(role: .prGreen)
  /// Pull request conflicts, failing or closed.
  public static let prRed = Self(role: .prRed)
  /// Pull request checks running.
  public static let prAmber = Self(role: .prAmber)
  /// Pull request merged.
  public static let prPurple = Self(role: .prPurple)
  /// The user bubble fill: neutral, as the web's `bg-muted`.
  public static let userBubble = Self(role: .userBubble)
  /// The system primary color.
  public static let primary = Self(role: .primary)
  /// The system secondary color.
  public static let secondary = Self(role: .secondary)

  static let surface = Self(role: .surface)
  static let border = Self(role: .border)
  static let hover = Self(role: .hover)
  static let codeSurface = Self(role: .codeSurface)
  static let onAccent = Self(role: .onAccent)

  /// A fixed system color that does not change with the theme.
  /// - Parameter color: The color.
  /// - Returns: The style.
  public static func system(_ color: NativeColor) -> Self { Self(role: .fixed(color)) }

  /// The same color at `opacity` times its alpha.
  /// - Parameter opacity: 0 to 1.
  /// - Returns: The style.
  public func opacity(_ opacity: Double) -> Self {
    var copy = self
    copy.alpha *= opacity
    return copy
  }

  /// Resolves against the environment's theme and scheme.
  /// - Parameter environment: The environment.
  /// - Returns: The color.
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
    case .primary: NativeColor.primaryText
    case .fixed(let color): color
    default: NativeColor.secondaryText
    }
  }
}

/// Contrast-safe forms of the theme's brand colors. Each starts from the palette's color and
/// moves only its lightness until it reaches WCAG AA (AAA under Increase Contrast) on every
/// surface it is drawn on, so no palette, light or dark, yields unreadable text or labels.
nonisolated enum ThemeContrast {
  /// What a role is computed for: one palette in one scheme and contrast setting.
  struct Key: Hashable, Sendable {
    let palette: ThemePalette
    let dark: Bool
    let increased: Bool
  }

  /// The derived colors for one ``Key``.
  struct Roles: Hashable, Sendable {
    /// The primary action's fill and its label.
    let primaryFill: SRGB
    let onPrimary: SRGB
    /// The accent as a control tint (toggles, bar buttons, alert actions), legible as text on
    /// the canvas and the sidebar.
    let controlTint: SRGB
    /// "Needs you" text and glyphs, legible on the canvas, the sidebar and their own capsule.
    let attention: SRGB
    /// How much of ``attention`` tints its capsule.
    let capsuleOpacity: Double
    /// Secondary text, legible on the canvas, the sidebar, a selected row and the composer's
    /// glass.
    let mutedText: SRGB
    /// How much of the accent tints a selected row.
    let rowSelectionOpacity: Double
  }

  /// The tints a "needs you" capsule may lay under its text, strongest first. Light text on a
  /// dark theme lightens its own capsule, so a fainter tint keeps it legible.
  static let capsuleOpacities = [0.15, 0.12, 0.09, 0.06]

  private static let cache = Mutex<[Key: Roles]>([:])

  /// The roles for `key`, computed once per palette, scheme and contrast setting.
  static func roles(_ key: Key) -> Roles {
    if let cached = cache.withLock({ $0[key] }) { return cached }
    let roles = derive(key)
    cache.withLock { entries in
      // Only an edited Custom theme adds keys; start over rather than grow without bound.
      if entries.count > 64 { entries.removeAll() }
      entries[key] = roles
    }
    return roles
  }

  /// The roles for the environment's theme, scheme and contrast setting.
  @MainActor static func roles(in environment: NativeViewContext) -> Roles {
    let dark = environment.colorScheme == .dark
    return roles(
      Key(
        palette: environment.omnigentTheme.palette(for: environment.colorScheme), dark: dark,
        increased: environment.colorSchemeContrast == .increased))
  }

  /// Minimum contrast for text: WCAG AA, or AAA under Increase Contrast.
  static func textMinimum(increased: Bool) -> Double {
    CLIPalette.textMinimum(increased: increased)
  }

  /// The surfaces text is drawn on: the canvas, a card, the sidebar (themed and system).
  static func surfaces(_ key: Key) -> [SRGB] {
    let palette = key.palette
    let canvas = palette.canvas.map { composite($0, over: .white) } ?? defaultCanvas(key.dark)
    let systemSidebar = defaultSidebar(key.dark)
    let sidebar = palette.sidebarTint.map { composite($0, over: systemSidebar) } ?? systemSidebar
    return [canvas, surface(canvas, dark: key.dark), systemSidebar, sidebar]
  }

  /// A selected sidebar row: the softened accent over the sidebar (``ThemeColor/rowSelection``).
  static func selectedRows(_ key: Key) -> [SRGB] {
    selectedRows(key, opacity: roles(key).rowSelectionOpacity)
  }

  private static func selectedRows(_ key: Key, opacity: Double) -> [SRGB] {
    surfaces(key)[2...].map { sidebar in
      sidebar.mixed(with: composite(key.palette.accent, over: sidebar), by: opacity)
    }
  }

  /// The selected row's tint: stronger under Increase Contrast, but never so strong that the
  /// row's text loses its minimum (with room for secondary text) on a light accent.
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

  /// The composer's tinted glass, over the bare canvas and over dense transcript text.
  static func glass(_ key: Key) -> [SRGB] {
    let canvas = surfaces(key)[0]
    return GlassStyle.contrastBackgrounds(
      canvas: canvas, surface: surface(canvas, dark: key.dark),
      foreground: key.dark ? .white : .black, increased: key.increased)
  }

  /// The card surface over `canvas`, as ``ThemeColor/surface``.
  static func surface(_ canvas: SRGB, dark: Bool) -> SRGB {
    canvas.mixed(with: dark ? .white : .black, by: dark ? 0.06 : 0.025)
  }

  /// The "needs you" capsule's fill: the text color's tint over the opaque card surface.
  static func capsule(_ text: SRGB, key: Key, opacity: Double) -> SRGB {
    surface(surfaces(key)[0], dark: key.dark).mixed(with: text, by: opacity)
  }

  /// A fill for the primary action and its label that read at `minimum`: the accent, darkened
  /// as far as a white label needs. The Mac draws a prominent button's label white whatever its
  /// foreground style, so the fill, not the label, adapts.
  static func primaryAction(_ accent: SRGB, minimum: Double) -> (fill: SRGB, label: SRGB) {
    let fill = shift(accent, toward: .black, until: { SRGB.contrast(.white, $0) >= minimum })
    return (fill?.color ?? .black, .white)
  }

  /// `color` moved toward `target` in 2% steps until `passes`, with how far it moved.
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

  /// The brand accent as "needs you" text, legible on every surface and on its own capsule,
  /// with the strongest capsule tint that allows it.
  static func attention(_ brand: SRGB, key: Key, minimum: Double) -> (
    color: SRGB, capsuleOpacity: Double
  ) {
    let surfaces = surfaces(key)
    var color = brand
    for opacity in capsuleOpacities {
      // The capsule's tint is the color itself, so settle the two together.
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

  /// The canvas when the theme keeps the system background.
  private static func defaultCanvas(_ dark: Bool) -> SRGB {
    dark ? SRGB(hex: 0x1E1E1E) : .white
  }

  /// The system sidebar: the lighter of the dark materials, the darker of the light ones.
  private static func defaultSidebar(_ dark: Bool) -> SRGB {
    dark ? SRGB(hex: 0x323236) : SRGB(hex: 0xE3E3E8)
  }

  /// `color` (which may be translucent) composited over `background`.
  static func composite(_ color: NativeColor, over background: SRGB) -> SRGB {
    let resolved = color.components
    let opaque = SRGB(
      red: Double(resolved.red), green: Double(resolved.green), blue: Double(resolved.blue))
    return background.mixed(with: opaque, by: Double(resolved.opacity))
  }
}

nonisolated extension NativeColor {
  /// A color from a 24-bit sRGB value.
  public convenience init(hex: UInt32, alpha: Double = 1) {
    #if os(macOS)
      self.init(
        srgbRed: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
        blue: Double(hex & 0xFF) / 255, alpha: alpha)
    #else
      self.init(
        red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
        blue: Double(hex & 0xFF) / 255, alpha: alpha)
    #endif
  }

  /// Platform label color, including light, dark and increased contrast variants.
  public static var primaryText: NativeColor {
    #if os(macOS)
      .labelColor
    #else
      .label
    #endif
  }

  /// Platform color for supplementary text.
  public static var secondaryText: NativeColor {
    #if os(macOS)
      .secondaryLabelColor
    #else
      .secondaryLabel
    #endif
  }

  /// Platform accent chosen in system settings.
  public static var systemAccent: NativeColor {
    #if os(macOS)
      .controlAccentColor
    #else
      .tintColor
    #endif
  }

  /// Captures a dynamic system color for fixed drawing, text layout and cache keys.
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

  /// Composes an additional opacity with the palette's existing alpha channel.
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
