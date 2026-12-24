public import Foundation
public import OmnigentPlatform
import OmnigentWorkspaceUI

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Colors and metrics shared with the Omnigent web UI.
nonisolated public enum DesignTokens {
  /// Corner radius for cards and controls.
  public static let radius: CGFloat = 8

  /// Light-mode page background.
  public static let lightBackground = NativeColor.white
  /// Light-mode primary text.
  public static let lightForeground = NativeColor(red: 0.067, green: 0.090, blue: 0.110, alpha: 1)
  /// Light-mode secondary text.
  public static let lightMutedForeground = NativeColor(
    red: 0.435, green: 0.435, blue: 0.435, alpha: 1)
  /// Light-mode hairline borders.
  public static let lightBorder = NativeColor(red: 0.910, green: 0.925, blue: 0.941, alpha: 1)

  /// Dark-mode page background.
  public static let darkBackground = NativeColor(red: 0.118, green: 0.098, blue: 0.153, alpha: 1)
  /// Dark-mode primary text.
  public static let darkForeground = NativeColor(red: 0.910, green: 0.925, blue: 0.941, alpha: 1)
  /// Dark-mode secondary text.
  public static let darkMutedForeground = NativeColor(
    red: 0.572, green: 0.643, blue: 0.702, alpha: 1)
  /// Dark-mode hairline borders.
  public static let darkBorder = NativeColor(red: 0.215, green: 0.219, blue: 0.230, alpha: 1)

  /// Page background for the active color scheme.
  public static func background(_ scheme: InterfaceScheme) -> NativeColor {
    scheme == .dark ? darkBackground : lightBackground
  }

  /// Primary text color for the active color scheme.
  public static func foreground(_ scheme: InterfaceScheme) -> NativeColor {
    scheme == .dark ? darkForeground : lightForeground
  }

  /// Secondary text color for the active color scheme.
  public static func mutedForeground(_ scheme: InterfaceScheme) -> NativeColor {
    scheme == .dark ? darkMutedForeground : lightMutedForeground
  }

  /// Hairline border color for the active color scheme.
  public static func border(_ scheme: InterfaceScheme) -> NativeColor {
    scheme == .dark ? darkBorder : lightBorder
  }
}

extension NativeViewContext {
  /// Keeps controls active in appearance while animations follow real window state.
  public func keepingActiveLook() -> Self { setting(\.appearsActive, true) }
}

/// Layout width class derived from horizontal size class (iOS) or container width (macOS).
nonisolated public enum LayoutWidth: Hashable, Sendable {
  /// iPhone, folded dual-screen, slide-over, and narrow Mac windows.
  case compact
  /// iPad, unfolded dual-screen, and standard Mac windows.
  case regular
}

enum Theme {
  enum Spacing {
    static let tiny: CGFloat = 2
    static let extraSmall: CGFloat = 4
    static let small: CGFloat = 8
    static let medium: CGFloat = 12
    static let large: CGFloat = 16
    static let extraLarge: CGFloat = 24
    static let section: CGFloat = 32
    static let paragraph = large
    static let row = extraLarge
    static let card = large
    static let gutter = extraLarge
    static let compactGutter = medium
    static let bubbleVertical: CGFloat = 10

    static func chatGutter(_ layoutWidth: LayoutWidth, hasHinge: Bool) -> CGFloat {
      if layoutWidth == .compact { return hasHinge ? small : compactGutter }
      return hasHinge ? large : gutter
    }

    static func bubbleHorizontal(hasHinge: Bool) -> CGFloat { hasHinge ? medium : large }
  }

  enum Radius {
    static let small: CGFloat = 8
    static let medium: CGFloat = DesignTokens.radius
    static let large: CGFloat = 16
    static let bubble: CGFloat = 20
    static let composer: CGFloat = 24
  }

  static let transcriptWidth: CGFloat = 736
  static let inboxWidth: CGFloat = 880
  static let userMessageWidth: CGFloat = 516

  enum Typography {
    #if os(macOS)
      static let proseSize: CGFloat = 15
    #else
      static let proseSize: CGFloat = 17
    #endif
    static var code: NativeFont { Theme.codeFont }
    static let leading: CGFloat = 5
    static let editorLineHeight = proseSize + leading
    static let title = NativeFont.systemFont(
      ofSize: NativeFont.preferredFont(forTextStyle: .title2).pointSize, weight: .semibold)
    static let label = NativeFont.systemFont(
      ofSize: NativeFont.preferredFont(forTextStyle: .callout).pointSize, weight: .medium)
    static let section = NativeFont.systemFont(
      ofSize: NativeFont.preferredFont(forTextStyle: .caption1).pointSize, weight: .medium)
  }

  enum Control {
    #if os(macOS)
      static let target: CGFloat = 28
      static let send: CGFloat = 34
      static let sidebarRow: CGFloat = 32
    #else
      static let target: CGFloat = 44
      static let send: CGFloat = 44
      static let sidebarRow: CGFloat = 44
    #endif
    static let compactModelWidth: CGFloat = 130
    static let modelWidth: CGFloat = 220
    static let serverNameWidth: CGFloat = 130
    static let icon: CGFloat = 16
    static let mascot: CGFloat = 44
    static let dockHeight: CGFloat = 320
    static let compactDockHeight: CGFloat = 240
  }

  enum Motion {
    static let disabledKey = "OmnigentDisableAnimations"
    static var isEnabled = !UserDefaults.standard.bool(forKey: disabledKey)
    static var feedback: TimeInterval { isEnabled ? 0.16 : 0 }
    static var disclosure: TimeInterval { isEnabled ? 0.2 : 0 }
  }

  enum Timing {
    static var scale: Double = 1
    static let pauseBegan = Notification.Name("OmnigentPauseBegan")
    static let secondsKey = "seconds"
    private static let reportsPauses = UserDefaults.standard.bool(forKey: "OmnigentReportsPauses")

    static func pause(_ duration: Duration) -> Duration {
      let scaled = scale == 1 ? duration : duration * max(0, scale)
      if reportsPauses {
        let (seconds, attoseconds) = scaled.components
        let length = Double(seconds) + Double(attoseconds) / 1e18
        NotificationCenter.default.post(
          name: pauseBegan, object: nil, userInfo: [secondsKey: length])
      }
      return scaled
    }
  }

  static var codeFont: NativeFont { CodeTypography.shared.nativeFont(size: 12) }
  static var codeBackground: NativeColor { NativeColor.secondaryText.applyingOpacity(0.1) }

  static let accent = ThemeColor.accent
  static let brandAccent = ThemeColor.attention
  static let userBubble = ThemeColor.userBubble
  static let running = ThemeColor.running
  static let attention = ThemeColor.attention
  static let warning = ThemeColor.warning
  static let success = ThemeColor.success
  static let info = ThemeColor.info
  static let failure = ThemeColor.failure
  static let unread = ThemeColor.info
  static let selection = ThemeColor.rowSelection
  static let focus = ThemeColor.focus
  static let link = ThemeColor.link
  static let secondary = ThemeColor.secondary
  static let mutedText = ThemeColor.mutedText

  static func lineCount(_ text: String, upTo limit: Int = .max) -> Int {
    guard limit > 1 else { return 1 }
    var count = 1
    for byte in text.utf8 where byte == UInt8(ascii: "\n") {
      count += 1
      if count == limit { break }
    }
    return count
  }

  static func relativeDate(_ date: Date, now: Date) -> String {
    let calendar = Calendar.current
    if calendar.isDate(date, inSameDayAs: now) {
      return date.formatted(date: .omitted, time: .shortened)
    }
    let formatter = DateFormatter()
    formatter.calendar = calendar
    formatter.timeZone = calendar.timeZone
    if let days = calendar.dateComponents([.day], from: date, to: now).day, (0..<7).contains(days) {
      formatter.setLocalizedDateFormatFromTemplate("EEE")
    } else {
      formatter.setLocalizedDateFormatFromTemplate("MMMd")
    }
    return formatter.string(from: date)
  }
}

/// Brand color layer of one theme in one color scheme.
nonisolated public struct ThemePalette: Hashable, Sendable {
  /// Primary action accent (`--primary`).
  public var accent: NativeColor
  /// Attention / "needs you" accent (`--brand-accent`).
  public var brandAccent: NativeColor
  /// Link color (`--link`).
  public var link: NativeColor
  /// Text selection highlight (`--selection-background`).
  public var selection: NativeColor
  /// Optional detail canvas background; `nil` keeps the system background.
  public var canvas: NativeColor?
  /// Draws the subtle radial center glow over a dark canvas.
  public var canvasGlow: Bool
  /// Optional tint laid over the system sidebar material.
  public var sidebarTint: NativeColor?
  /// Optional gradient wash at the bottom of the sidebar.
  public var sidebarWash: NativeColor?

  /// Creates a theme palette.
  public init(
    accent: NativeColor, brandAccent: NativeColor? = nil, link: NativeColor, selection: NativeColor,
    canvas: NativeColor?, canvasGlow: Bool = false, sidebarTint: NativeColor? = nil,
    sidebarWash: NativeColor? = nil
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

/// Selectable color theme with light and dark variants sharing web palette IDs.
nonisolated public struct OmnigentTheme: Hashable, Sendable, Identifiable {
  /// Stored palette identifier (`omni`, `dracula`, ..., `custom`).
  public var id: String
  /// Display name.
  public var name: String
  /// One-line description.
  public var blurb: String
  /// Light palette variant.
  public var light: ThemePalette
  /// Dark palette variant.
  public var dark: ThemePalette

  /// Creates a theme with light and dark palettes.
  public init(id: String, name: String, blurb: String = "", light: ThemePalette, dark: ThemePalette)
  {
    self.id = id
    self.name = name
    self.blurb = blurb
    self.light = light
    self.dark = dark
  }

  /// Returns the palette matching `scheme`.
  public func palette(for scheme: InterfaceScheme) -> ThemePalette {
    scheme == .dark ? dark : light
  }

  /// Built-in presets in web order.
  public static let builtIn: [Self] = [
    .omni, .dracula, .github, .catppuccin, .gruvbox, .solarized, .nord, .graphite,
  ]

  /// Returns the built-in theme with `id`, falling back to ``omni``.
  public static func named(_ id: String) -> Self {
    builtIn.first { $0.id == id } ?? .omni
  }
}

nonisolated extension OmnigentTheme {
  /// Default signature pink Omnigent theme.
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

  /// Moody purple Dracula theme with pink accents.
  public static let dracula = Self(
    id: "dracula", name: "Dracula", blurb: "Moody purple with a pink pop.",
    light: ThemePalette(
      accent: NativeColor(hex: 0x7C3AED), brandAccent: NativeColor(hex: 0xD6409F),
      link: NativeColor(hex: 0x7C3AED), selection: NativeColor(hex: 0x7C3AED, alpha: 0.15),
      canvas: NativeColor(hex: 0xF7F5FD), sidebarTint: NativeColor(hex: 0xF3F0FA)),
    dark: ThemePalette(
      accent: NativeColor(hex: 0xBD93F9), brandAccent: NativeColor(hex: 0xFF79C6),
      link: NativeColor(hex: 0xBE95F9), selection: NativeColor(hex: 0xBD93F9, alpha: 0.33),
      canvas: NativeColor(hex: 0x282A36), canvasGlow: true,
      sidebarTint: NativeColor(hex: 0x21222C, alpha: 0.8)))

  /// Neutral GitHub theme with signal blue accents.
  public static let github = Self(
    id: "github", name: "GitHub", blurb: "Clean neutrals with a signal blue.",
    light: ThemePalette(
      accent: NativeColor(hex: 0x0969DA), link: NativeColor(hex: 0x0968D9),
      selection: NativeColor(hex: 0x0969DA, alpha: 0.15), canvas: NativeColor(hex: 0xF6F8FA),
      sidebarTint: NativeColor(hex: 0xF6F8FA)),
    dark: ThemePalette(
      accent: NativeColor(hex: 0x58A6FF), link: NativeColor(hex: 0x58A6FF),
      selection: NativeColor(hex: 0x58A6FF, alpha: 0.39), canvas: NativeColor(hex: 0x0D1117),
      canvasGlow: true, sidebarTint: NativeColor(hex: 0x0D1117, alpha: 0.75)))

  /// Soft pastel Catppuccin Latte & Mocha theme.
  public static let catppuccin = Self(
    id: "catppuccin", name: "Catppuccin", blurb: "Soft pastels \u{2014} Latte & Mocha.",
    light: ThemePalette(
      accent: NativeColor(hex: 0x8839EF), brandAccent: NativeColor(hex: 0xEA76CB),
      link: NativeColor(hex: 0x8739EC), selection: NativeColor(hex: 0x8839EF, alpha: 0.15),
      canvas: NativeColor(hex: 0xEFF1F5), sidebarTint: NativeColor(hex: 0xE6E9EF)),
    dark: ThemePalette(
      accent: NativeColor(hex: 0xCBA6F7), link: NativeColor(hex: 0xCBA6F7),
      selection: NativeColor(hex: 0xCBA6F7, alpha: 0.26), canvas: NativeColor(hex: 0x1E1E2E),
      canvasGlow: true, sidebarTint: NativeColor(hex: 0x181825, alpha: 0.8)))

  /// Warm retro Gruvbox theme.
  public static let gruvbox = Self(
    id: "gruvbox", name: "Gruvbox", blurb: "Warm retro earth tones.",
    light: ThemePalette(
      accent: NativeColor(hex: 0xD65D0E), link: NativeColor(hex: 0x9D360A),
      selection: NativeColor(hex: 0xD65D0E, alpha: 0.18), canvas: NativeColor(hex: 0xFBF1C7),
      sidebarTint: NativeColor(hex: 0xF4E8BC)),
    dark: ThemePalette(
      accent: NativeColor(hex: 0xFE8019), link: NativeColor(hex: 0xFE8019),
      selection: NativeColor(hex: 0xFE8019, alpha: 0.34), canvas: NativeColor(hex: 0x282828),
      canvasGlow: true, sidebarTint: NativeColor(hex: 0x1D2021, alpha: 0.8)))

  /// Solarized Light & Dark theme.
  public static let solarized = Self(
    id: "solarized", name: "Solarized", blurb: "Precision colors in Solarized Light & Dark.",
    light: ThemePalette(
      accent: NativeColor(hex: 0x268BD2), brandAccent: NativeColor(hex: 0x6C71C4),
      link: NativeColor(hex: 0x026287), selection: NativeColor(hex: 0x268BD2, alpha: 0.15),
      canvas: NativeColor(hex: 0xFDF6E3), sidebarTint: NativeColor(hex: 0xEEE8D5)),
    dark: ThemePalette(
      accent: NativeColor(hex: 0x268BD2), brandAccent: NativeColor(hex: 0x6C71C4),
      link: NativeColor(hex: 0x6AB8D0), selection: NativeColor(hex: 0x268BD2, alpha: 0.42),
      canvas: NativeColor(hex: 0x002B36), canvasGlow: true,
      sidebarTint: NativeColor(hex: 0x073642)))

  /// Arctic frost Nord theme.
  public static let nord = Self(
    id: "nord", name: "Nord", blurb: "Arctic frost blues over polar-night neutrals.",
    light: ThemePalette(
      accent: NativeColor(hex: 0x5E81AC), link: NativeColor(hex: 0x355E86),
      selection: NativeColor(hex: 0x5E81AC, alpha: 0.25), canvas: NativeColor(hex: 0xECEFF4),
      sidebarTint: NativeColor(hex: 0xE5E9F0)),
    dark: ThemePalette(
      accent: NativeColor(hex: 0x88C0D0), link: NativeColor(hex: 0x8FC4D3),
      selection: NativeColor(hex: 0x88C0D0, alpha: 0.25), canvas: NativeColor(hex: 0x2E3440),
      canvasGlow: true, sidebarTint: NativeColor(hex: 0x2E3440, alpha: 0.8)))

  /// Native-only flat neutral grey Graphite theme.
  public static let graphite = Self(
    id: "graphite", name: "Graphite", blurb: "Flat neutral greys with a quiet blue link.",
    light: ThemePalette(
      accent: NativeColor(hex: 0x171717), brandAccent: NativeColor(hex: 0xC2410C),
      link: NativeColor(hex: 0x2563C4), selection: NativeColor(hex: 0x2563C4, alpha: 0.18),
      canvas: nil, sidebarTint: NativeColor(hex: 0xF9F9F9)),
    dark: ThemePalette(
      accent: NativeColor(hex: 0xECECEC), brandAccent: NativeColor(hex: 0xE8762D),
      link: NativeColor(hex: 0x6585CC), selection: NativeColor(hex: 0x6585CC, alpha: 0.35),
      canvas: NativeColor(hex: 0x181818), sidebarTint: NativeColor(hex: 0x1D1D1D)))
}

/// Theme-invariant status colors keyed only by light or dark scheme.
nonisolated public enum StatusColors {
  /// Success token (`--success`).
  public static let success = (light: NativeColor(hex: 0x2EA65C), dark: NativeColor(hex: 0x2EA65C))
  /// Warning token (`--warning`).
  public static let warning = (light: NativeColor(hex: 0xD4972A), dark: NativeColor(hex: 0xD4972A))
  /// Info token (`--info`).
  public static let info = (light: NativeColor(hex: 0x3B8FF5), dark: NativeColor(hex: 0x3B8FF5))
  /// Destructive token (`--destructive`).
  public static let destructive = (
    light: NativeColor(hex: 0xC8324C), dark: NativeColor(hex: 0xE65B77)
  )
  /// Active session token (`--session-active`).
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
  /// Pull request conflicts, failing, or closed.
  public static let prRed = (light: NativeColor(hex: 0xB91C1C), dark: NativeColor(hex: 0xF87171))
  /// Pull request checks running.
  public static let prAmber = (light: NativeColor(hex: 0xB45309), dark: NativeColor(hex: 0xFBBF24))
  /// Pull request merged.
  public static let prPurple = (light: NativeColor(hex: 0x7E22CE), dark: NativeColor(hex: 0xC084FC))
}

/// Appearance mode preference (`web-theme`).
nonisolated public enum AppearancePreference: String, Hashable, Sendable, CaseIterable,
  Identifiable
{
  /// Follow system appearance.
  case system
  /// Always light.
  case light
  /// Always dark.
  case dark

  /// Stable identity.
  public var id: Self { self }

  /// Display title.
  public var title: String {
    switch self {
    case .system: "System"
    case .light: "Light"
    case .dark: "Dark"
    }
  }

  /// Forced color scheme, or `nil` to follow the system.
  public var colorScheme: InterfaceScheme? {
    switch self {
    case .system: nil
    case .light: .light
    case .dark: .dark
    }
  }
}

extension NativeViewContext {
  private enum ThemeKey: NativeContextKey { static let defaultValue = OmnigentTheme.omni }

  /// Active theme applied to this view hierarchy.
  public var omnigentTheme: OmnigentTheme {
    get { self[ThemeKey.self] }
    set { self[ThemeKey.self] = newValue }
  }

  /// Current window's contrast-adjusted control tint.
  public var controlAccent: NativeColor { ThemeColor.controlTint.resolve(in: self) }

  /// Applies stored palette and appearance overrides after resolving window traits.
  public mutating func apply(_ preferences: ThemePreferences) {
    omnigentTheme =
      preferences.usesSystemAccent ? preferences.theme.withSystemAccent() : preferences.theme
    if let scheme = preferences.mode.colorScheme { colorScheme = scheme }
  }
}

nonisolated extension OmnigentTheme {
  /// System accent color on macOS or tint color on iOS.
  public static var systemAccent: NativeColor { .systemAccent }

  /// Returns a copy whose accent and selection follow the system accent color.
  public func withSystemAccent() -> Self {
    var theme = self
    theme.light.accent = Self.systemAccent
    theme.light.selection = Self.systemAccent.applyingOpacity(0.12)
    theme.dark.accent = Self.systemAccent
    theme.dark.selection = Self.systemAccent.applyingOpacity(0.18)
    return theme
  }
}

nonisolated struct TypeRamp: Hashable, Sendable {
  var body: CGFloat
  var usesBoldText = false
  var usesCompactLeading = false

  private static let headingScales: [CGFloat] = [1.65, 1.4, 1.2, 1.05, 1, 1]
  static let codeScale: CGFloat = 0.875
  static let paragraphSpacing: CGFloat = 16
  static let listSpacing: CGFloat = 4
  #if os(macOS)
    static let grid: CGFloat = 2
    static let defaultBody: CGFloat = 14
  #else
    static let grid: CGFloat = 4
    static let defaultBody: CGFloat = 17
  #endif

  func heading(_ level: Int) -> CGFloat {
    let scale = Self.headingScales[min(max(level, 1), Self.headingScales.count) - 1]
    return body * scale
  }

  var code: CGFloat { body * Self.codeScale }
  var bodyLineHeight: CGFloat { body * (usesCompactLeading ? 1.4 : 1.6) }
  func headingLineHeight(_ level: Int) -> CGFloat { heading(level) * 1.35 }

  var codeLineHeight: CGFloat {
    #if os(macOS)
      Self.snapped(code * 1.6)
    #else
      Self.snapped(code * 1.5)
    #endif
  }

  static func snapped(_ value: CGFloat) -> CGFloat {
    max(grid, (value / grid).rounded() * grid)
  }
}

extension NativeViewContext {
  private enum RampKey: NativeContextKey {
    static let defaultValue = TypeRamp(body: TypeRamp.defaultBody)
  }

  var typeRamp: TypeRamp {
    get { self[RampKey.self] }
    set { self[RampKey.self] = newValue }
  }

  var bodyScale: CGFloat {
    #if os(macOS)
      1
    #else
      let traits = UITraitCollection(preferredContentSizeCategory: dynamicTypeSize.category)
      return UIFontMetrics(forTextStyle: .body).scaledValue(for: 100, compatibleWith: traits) / 100
    #endif
  }

  mutating func applyReadingStyle(_ appearance: TranscriptAppearance, hasHinge: Bool) {
    transcriptAppearance = appearance
    typeRamp = TypeRamp(
      body: appearance.chatFontSize * bodyScale, usesBoldText: legibilityWeight == .bold,
      usesCompactLeading: hasHinge)
    if appearance.isCLI { applyCLIPalette() }
  }
}

/// Server operator branding overriding the app name, logo, and footer attribution.
nonisolated public struct AppBranding: Hashable, Sendable {
  /// Default product name when unbranded.
  public static let defaultAppName = "Omnigent"

  /// Operator-supplied app name, if configured.
  public var appName: String?
  /// Operator-supplied logo image bytes.
  public var logo: Data?
  /// Shows "Powered by Omnigent" beneath a branded new-session page.
  public var poweredBy: Bool

  /// Creates operator branding settings.
  public init(appName: String? = nil, logo: Data? = nil, poweredBy: Bool = false) {
    self.appName = appName
    self.logo = logo
    self.poweredBy = poweredBy
  }

  /// Display name, defaulting to ``defaultAppName``.
  public var name: String { appName ?? Self.defaultAppName }

  /// Decoded operator logo image, or `nil` when absent or undecodable.
  public var logoImage: NativeImage? { logo.flatMap(NativeImage.init(data:)) }
}

extension NativeViewContext {
  /// Connected server's branding, or `nil` for the default look.
  public var appBranding: AppBranding? {
    get { self[AppBrandingOption.self] }
    set { self[AppBrandingOption.self] = newValue }
  }

  private enum AppBrandingOption: NativeContextKey { static let defaultValue: AppBranding? = nil }
}

struct PoweredByFooter {
  func makeView(in context: NativeViewContext) -> NativeView {
    let footer = NativeStack(.horizontal, spacing: Theme.Spacing.extraSmall, alignment: .center)
    footer.append(context.formDetail("Powered by"))
    let mark = OttoView().makeView(in: context)
    mark.configureAccessibility(isElement: false)
    footer.append(SizedContent(mark, width: 16, height: 16))
    footer.append(
      contentLabel(
        AppBranding.defaultAppName, font: context.font(.caption1, weight: .medium),
        color: .secondaryText))
    return footer.named("new-session-powered-by")
  }
}
