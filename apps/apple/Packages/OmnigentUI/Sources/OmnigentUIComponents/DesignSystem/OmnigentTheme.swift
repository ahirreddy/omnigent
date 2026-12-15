public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// The brand layer of one theme in one color scheme (web `--primary`, `--brand-accent`,
/// `--link`, `--selection-background`, `--background`, `--sidebar`). Text, separators, menus,
/// controls and materials stay system; status colors are constant across themes
/// (``StatusColors``).
nonisolated public struct ThemePalette: Hashable, Sendable {
  /// `--primary`: the single primary action on a screen (Send, Approve, Submit). Selection
  /// uses it softened, and a window's controls take it as their tint (the web's
  /// `accent-color: var(--primary)`).
  public var accent: NativeColor
  /// `--brand-accent`: "needs you" only: the Needs you badge and count, pending requests.
  public var brandAccent: NativeColor
  /// `--link`: links in markdown.
  public var link: NativeColor
  /// `--selection-background`: text selection highlight.
  public var selection: NativeColor
  /// `--background`: the detail canvas behind the transcript; `nil` keeps the system background.
  public var canvas: NativeColor?
  /// Draw the web's center glow over the canvas (dark mode).
  public var canvasGlow: Bool
  /// `--sidebar` laid over the system sidebar material; `nil` leaves the material untinted.
  public var sidebarTint: NativeColor?
  /// A wash at the bottom of the sidebar (the Omnigent dark sidebar's purple), if any.
  public var sidebarWash: NativeColor?

  /// Creates a palette.
  /// - Parameters:
  ///   - accent: `--primary`.
  ///   - brandAccent: `--brand-accent`; defaults to the accent.
  ///   - link: `--link`.
  ///   - selection: `--selection-background`.
  ///   - canvas: `--background`, or `nil` for the system background.
  ///   - canvasGlow: Draw the center glow.
  ///   - sidebarTint: Sidebar tint, or `nil`.
  ///   - sidebarWash: Sidebar bottom wash, or `nil`.
  public init(
    accent: NativeColor, brandAccent: NativeColor? = nil, link: NativeColor, selection: NativeColor,
    canvas: NativeColor?,
    canvasGlow: Bool = false, sidebarTint: NativeColor? = nil, sidebarWash: NativeColor? = nil
  ) {
    self.accent = accent
    self.brandAccent = brandAccent ?? accent
    self.link = link
    self.selection = selection
    self.canvas = canvas
    self.canvasGlow = canvasGlow
    self.sidebarTint = sidebarTint
    self.sidebarWash = sidebarWash
  }
}

/// A selectable color theme with light and dark variants, applied on top of native components.
/// Ids are the web's palette ids, so the stored preference is the same on web and native.
nonisolated public struct OmnigentTheme: Hashable, Sendable, Identifiable {
  /// The web palette id (`omni`, `dracula`, ..., `custom`).
  public var id: String
  /// The display name.
  public var name: String
  /// The web's one-line description.
  public var blurb: String
  /// The light variant.
  public var light: ThemePalette
  /// The dark variant.
  public var dark: ThemePalette

  /// Creates a theme.
  /// - Parameters:
  ///   - id: Web palette id.
  ///   - name: Display name.
  ///   - blurb: Description.
  ///   - light: Light palette.
  ///   - dark: Dark palette.
  public init(id: String, name: String, blurb: String = "", light: ThemePalette, dark: ThemePalette)
  {
    self.id = id
    self.name = name
    self.blurb = blurb
    self.light = light
    self.dark = dark
  }

  /// The palette for `scheme`.
  /// - Parameter scheme: The active color scheme.
  /// - Returns: The palette.
  public func palette(for scheme: InterfaceScheme) -> ThemePalette {
    scheme == .dark ? dark : light
  }

  /// The built-in themes, in the web's order. Custom is built from a ``CustomTheme``.
  public static let builtIn: [Self] = [
    .omni, .dracula, .github, .catppuccin, .gruvbox, .solarized, .nord, .graphite,
  ]

  /// The built-in theme with `id`, or ``omni``.
  /// - Parameter id: A stored palette id.
  /// - Returns: The theme.
  public static func named(_ id: String) -> Self {
    builtIn.first { $0.id == id } ?? .omni
  }
}

nonisolated extension OmnigentTheme {
  /// "Omnigent": the signature pink brand look (the default).
  public static let omni = Self(
    id: "omni", name: "Omnigent", blurb: "The signature pink brand look.",
    light: ThemePalette(
      accent: NativeColor(hex: 0xDF3C85), link: NativeColor(hex: 0x1967B5),
      selection: NativeColor(hex: 0xDF3C85, alpha: 0.10), canvas: nil),
    dark: ThemePalette(
      accent: NativeColor(hex: 0xDF3C85), link: NativeColor(hex: 0x72B7F5),
      selection: NativeColor(hex: 0xDF3C85, alpha: 0.15), canvas: NativeColor(hex: 0x0E0B19),
      canvasGlow: true, sidebarTint: NativeColor(hex: 0x0E0B19),
      sidebarWash: NativeColor(red: 92 / 255, green: 48 / 255, blue: 108 / 255, alpha: 0.2)))

  /// "Dracula": moody purple with a pink pop.
  public static let dracula = Self(
    id: "dracula", name: "Dracula", blurb: "Moody purple with a pink pop.",
    light: ThemePalette(
      accent: NativeColor(hex: 0x7C3AED), brandAccent: NativeColor(hex: 0xD6409F),
      link: NativeColor(hex: 0x7C3AED),
      selection: NativeColor(hex: 0x7C3AED, alpha: 0.15), canvas: NativeColor(hex: 0xF7F5FD),
      sidebarTint: NativeColor(hex: 0xF3F0FA)),
    dark: ThemePalette(
      accent: NativeColor(hex: 0xBD93F9), brandAccent: NativeColor(hex: 0xFF79C6),
      link: NativeColor(hex: 0xBE95F9),
      selection: NativeColor(hex: 0xBD93F9, alpha: 0.33), canvas: NativeColor(hex: 0x282A36),
      canvasGlow: true,
      sidebarTint: NativeColor(hex: 0x21222C, alpha: 0.8)))

  /// "GitHub": clean neutrals with a signal blue.
  public static let github = Self(
    id: "github", name: "GitHub", blurb: "Clean neutrals with a signal blue.",
    light: ThemePalette(
      accent: NativeColor(hex: 0x0969DA), link: NativeColor(hex: 0x0968D9),
      selection: NativeColor(hex: 0x0969DA, alpha: 0.15), canvas: NativeColor(hex: 0xF6F8FA),
      sidebarTint: NativeColor(hex: 0xF6F8FA)),
    dark: ThemePalette(
      accent: NativeColor(hex: 0x58A6FF), link: NativeColor(hex: 0x58A6FF),
      selection: NativeColor(hex: 0x58A6FF, alpha: 0.39), canvas: NativeColor(hex: 0x0D1117),
      canvasGlow: true,
      sidebarTint: NativeColor(hex: 0x0D1117, alpha: 0.75)))

  /// "Catppuccin": soft pastels, Latte and Mocha.
  public static let catppuccin = Self(
    id: "catppuccin", name: "Catppuccin", blurb: "Soft pastels \u{2014} Latte & Mocha.",
    light: ThemePalette(
      accent: NativeColor(hex: 0x8839EF), brandAccent: NativeColor(hex: 0xEA76CB),
      link: NativeColor(hex: 0x8739EC),
      selection: NativeColor(hex: 0x8839EF, alpha: 0.15), canvas: NativeColor(hex: 0xEFF1F5),
      sidebarTint: NativeColor(hex: 0xE6E9EF)),
    dark: ThemePalette(
      accent: NativeColor(hex: 0xCBA6F7), link: NativeColor(hex: 0xCBA6F7),
      selection: NativeColor(hex: 0xCBA6F7, alpha: 0.26), canvas: NativeColor(hex: 0x1E1E2E),
      canvasGlow: true,
      sidebarTint: NativeColor(hex: 0x181825, alpha: 0.8)))

  /// "Gruvbox": warm retro earth tones.
  public static let gruvbox = Self(
    id: "gruvbox", name: "Gruvbox", blurb: "Warm retro earth tones.",
    light: ThemePalette(
      accent: NativeColor(hex: 0xD65D0E), link: NativeColor(hex: 0x9D360A),
      selection: NativeColor(hex: 0xD65D0E, alpha: 0.18), canvas: NativeColor(hex: 0xFBF1C7),
      sidebarTint: NativeColor(hex: 0xF4E8BC)),
    dark: ThemePalette(
      accent: NativeColor(hex: 0xFE8019), link: NativeColor(hex: 0xFE8019),
      selection: NativeColor(hex: 0xFE8019, alpha: 0.34), canvas: NativeColor(hex: 0x282828),
      canvasGlow: true,
      sidebarTint: NativeColor(hex: 0x1D2021, alpha: 0.8)))

  /// "Solarized": precision colors in Solarized Light and Dark.
  public static let solarized = Self(
    id: "solarized", name: "Solarized", blurb: "Precision colors in Solarized Light & Dark.",
    light: ThemePalette(
      accent: NativeColor(hex: 0x268BD2), brandAccent: NativeColor(hex: 0x6C71C4),
      link: NativeColor(hex: 0x026287),
      selection: NativeColor(hex: 0x268BD2, alpha: 0.15), canvas: NativeColor(hex: 0xFDF6E3),
      sidebarTint: NativeColor(hex: 0xEEE8D5)),
    dark: ThemePalette(
      accent: NativeColor(hex: 0x268BD2), brandAccent: NativeColor(hex: 0x6C71C4),
      link: NativeColor(hex: 0x6AB8D0),
      selection: NativeColor(hex: 0x268BD2, alpha: 0.42), canvas: NativeColor(hex: 0x002B36),
      canvasGlow: true,
      sidebarTint: NativeColor(hex: 0x073642)))

  /// "Nord": arctic frost blues over polar-night neutrals.
  public static let nord = Self(
    id: "nord", name: "Nord", blurb: "Arctic frost blues over polar-night neutrals.",
    light: ThemePalette(
      accent: NativeColor(hex: 0x5E81AC), link: NativeColor(hex: 0x355E86),
      selection: NativeColor(hex: 0x5E81AC, alpha: 0.25), canvas: NativeColor(hex: 0xECEFF4),
      sidebarTint: NativeColor(hex: 0xE5E9F0)),
    dark: ThemePalette(
      accent: NativeColor(hex: 0x88C0D0), link: NativeColor(hex: 0x8FC4D3),
      selection: NativeColor(hex: 0x88C0D0, alpha: 0.25), canvas: NativeColor(hex: 0x2E3440),
      canvasGlow: true,
      sidebarTint: NativeColor(hex: 0x2E3440, alpha: 0.8)))
}

nonisolated extension OmnigentTheme {
  /// "Graphite": flat neutral greys with no glow, a white primary action and a quiet blue link.
  /// Native only: the web has no palette with this id.
  public static let graphite = Self(
    id: "graphite", name: "Graphite", blurb: "Flat neutral greys with a quiet blue link.",
    light: ThemePalette(
      accent: NativeColor(hex: 0x171717), brandAccent: NativeColor(hex: 0xC2410C),
      link: NativeColor(hex: 0x2563C4),
      selection: NativeColor(hex: 0x2563C4, alpha: 0.18), canvas: nil,
      sidebarTint: NativeColor(hex: 0xF9F9F9)),
    dark: ThemePalette(
      accent: NativeColor(hex: 0xECECEC), brandAccent: NativeColor(hex: 0xE8762D),
      link: NativeColor(hex: 0x6585CC),
      selection: NativeColor(hex: 0x6585CC, alpha: 0.35), canvas: NativeColor(hex: 0x181818),
      sidebarTint: NativeColor(hex: 0x1D1D1D)))
}

/// Status colors from the web's `index.css`. They do not change with the color theme, only with
/// the color scheme.
nonisolated public enum StatusColors {
  /// `--success`.
  public static let success = (light: NativeColor(hex: 0x2EA65C), dark: NativeColor(hex: 0x2EA65C))
  /// `--warning`.
  public static let warning = (light: NativeColor(hex: 0xD4972A), dark: NativeColor(hex: 0xD4972A))
  /// `--info`.
  public static let info = (light: NativeColor(hex: 0x3B8FF5), dark: NativeColor(hex: 0x3B8FF5))
  /// `--destructive`.
  public static let destructive = (
    light: NativeColor(hex: 0xC8324C), dark: NativeColor(hex: 0xE65B77)
  )
  /// `--session-active`.
  public static let sessionActive = (
    light: NativeColor(hex: 0x2F7FD4), dark: NativeColor(hex: 0x5CA4F5)
  )
  /// Diff added lines.
  public static let diffAdded = (
    light: NativeColor(hex: 0x16A34A), dark: NativeColor(hex: 0x4ADE80)
  )
  /// Diff removed lines.
  public static let diffRemoved = (
    light: NativeColor(hex: 0xDC2626), dark: NativeColor(hex: 0xF87171)
  )
  /// Approval card icon.
  public static let approval = (light: NativeColor(hex: 0xCA8A04), dark: NativeColor(hex: 0xFACC15))
  /// Pull request open or ready.
  public static let prGreen = (light: NativeColor(hex: 0x15803D), dark: NativeColor(hex: 0x4ADE80))
  /// Pull request conflicts, failing or closed.
  public static let prRed = (light: NativeColor(hex: 0xB91C1C), dark: NativeColor(hex: 0xF87171))
  /// Pull request checks running.
  public static let prAmber = (light: NativeColor(hex: 0xB45309), dark: NativeColor(hex: 0xFBBF24))
  /// Pull request merged.
  public static let prPurple = (light: NativeColor(hex: 0x7E22CE), dark: NativeColor(hex: 0xC084FC))
}

/// Light, dark, or following the system: the web's `web-theme` values.
nonisolated public enum AppearancePreference: String, Hashable, Sendable, CaseIterable,
  Identifiable
{
  /// Follow the system.
  case system
  /// Always light.
  case light
  /// Always dark.
  case dark

  /// The preference itself.
  public var id: Self { self }

  /// The display title.
  public var title: String {
    switch self {
    case .system: "System"
    case .light: "Light"
    case .dark: "Dark"
    }
  }

  /// The scheme to force, or `nil` to follow the system.
  public var colorScheme: InterfaceScheme? {
    switch self {
    case .system: nil
    case .light: .light
    case .dark: .dark
    }
  }
}

extension NativeViewContext {
  private enum ThemeKey: NativeContextKey {
    static let defaultValue = OmnigentTheme.omni
  }

  /// A separate palette can be applied to a sheet, preview or CLI transcript.
  public var omnigentTheme: OmnigentTheme {
    get { self[ThemeKey.self] }
    set { self[ThemeKey.self] = newValue }
  }
}
