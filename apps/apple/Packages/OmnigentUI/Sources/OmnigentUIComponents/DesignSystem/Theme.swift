public import CoreGraphics
public import Foundation
public import OmnigentPlatform
import OmnigentWorkspaceUI
import QuartzCore
import Synchronization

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
  /// Compact layout (iPhone, folded dual-screen, slide-over, narrow Mac windows).
  case compact
  /// Regular layout (iPad, unfolded dual-screen, standard Mac windows).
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
      layoutWidth == .compact ? (hasHinge ? small : compactGutter) : (hasHinge ? large : gutter)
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
    static let proseSize: CGFloat = platformValue(mac: 15, ios: 17)
    static var code: NativeFont { Theme.codeFont }
    static let leading: CGFloat = 5
    static let editorLineHeight = proseSize + leading
    private static func style(_ style: NativeFont.TextStyle, _ weight: NativeFont.Weight)
      -> NativeFont
    { .systemFont(ofSize: NativeFont.preferredFont(forTextStyle: style).pointSize, weight: weight) }
    static let title = style(.title2, .semibold)
    static let label = style(.callout, .medium)
    static let section = style(.caption1, .medium)
  }
  enum Control {
    static let target: CGFloat = platformValue(mac: 28, ios: 44)
    static let send: CGFloat = platformValue(mac: 34, ios: 44)
    static let sidebarRow: CGFloat = platformValue(mac: 32, ios: 44)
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
        NotificationCenter.default.post(
          name: pauseBegan, object: nil,
          userInfo: [secondsKey: Double(seconds) + Double(attoseconds) / 1e18])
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
    (formatter.calendar, formatter.timeZone) = (calendar, calendar.timeZone)
    let days = calendar.dateComponents([.day], from: date, to: now).day
    formatter.setLocalizedDateFormatFromTemplate(
      days.map { (0..<7).contains($0) } == true ? "EEE" : "MMMd")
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
    (self.accent, self.brandAccent, self.link, self.selection) = (
      accent, brandAccent ?? accent, link, selection
    )
    (self.canvas, self.canvasGlow, self.sidebarTint, self.sidebarWash) = (
      canvas, canvasGlow, sidebarTint, sidebarWash
    )
  }
  fileprivate static func make(
    accent: UInt32, brand: UInt32? = nil, link: UInt32? = nil, selection: UInt32? = nil,
    selectionAlpha: Double, canvas: UInt32? = nil, glow: Bool = false, sidebar: UInt32? = nil,
    sidebarAlpha: Double = 1, wash: NativeColor? = nil
  ) -> Self {
    Self(
      accent: NativeColor(hex: accent), brandAccent: brand.map { NativeColor(hex: $0) },
      link: NativeColor(hex: link ?? accent),
      selection: NativeColor(hex: selection ?? accent, alpha: selectionAlpha),
      canvas: canvas.map { NativeColor(hex: $0) }, canvasGlow: glow,
      sidebarTint: sidebar.map { NativeColor(hex: $0, alpha: sidebarAlpha) }, sidebarWash: wash)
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
  { (self.id, self.name, self.blurb, self.light, self.dark) = (id, name, blurb, light, dark) }
  /// Returns the palette matching `scheme`.
  public func palette(for scheme: InterfaceScheme) -> ThemePalette {
    scheme == .dark ? dark : light
  }
  /// Built-in presets in web order.
  public static let builtIn: [Self] = [
    .omni, .dracula, .github, .catppuccin, .gruvbox, .solarized, .nord, .graphite,
  ]
  /// Returns the built-in theme with `id`, falling back to ``omni``.
  public static func named(_ id: String) -> Self { builtIn.first { $0.id == id } ?? .omni }
}
nonisolated extension OmnigentTheme {
  /// Default signature pink Omnigent theme.
  public static let omni = Self(
    id: "omni", name: "Omnigent", blurb: "The signature pink brand look.",
    light: .make(accent: 0xDF3C85, link: 0x1967B5, selectionAlpha: 0.10),
    dark: .make(
      accent: 0xDF3C85, link: 0x72B7F5, selectionAlpha: 0.15, canvas: 0x0E0B19, glow: true,
      sidebar: 0x0E0B19, wash: NativeColor(hex: 0x5C306C, alpha: 0.2)))
  /// Moody purple Dracula theme with pink accents.
  public static let dracula = Self(
    id: "dracula", name: "Dracula", blurb: "Moody purple with a pink pop.",
    light: .make(
      accent: 0x7C3AED, brand: 0xD6409F, selectionAlpha: 0.15, canvas: 0xF7F5FD, sidebar: 0xF3F0FA),
    dark: .make(
      accent: 0xBD93F9, brand: 0xFF79C6, link: 0xBE95F9, selectionAlpha: 0.33, canvas: 0x282A36,
      glow: true, sidebar: 0x21222C, sidebarAlpha: 0.8))
  /// Neutral GitHub theme with signal blue accents.
  public static let github = Self(
    id: "github", name: "GitHub", blurb: "Clean neutrals with a signal blue.",
    light: .make(
      accent: 0x0969DA, link: 0x0968D9, selectionAlpha: 0.15, canvas: 0xF6F8FA, sidebar: 0xF6F8FA),
    dark: .make(
      accent: 0x58A6FF, selectionAlpha: 0.39, canvas: 0x0D1117, glow: true, sidebar: 0x0D1117,
      sidebarAlpha: 0.75))
  /// Soft pastel Catppuccin Latte & Mocha theme.
  public static let catppuccin = Self(
    id: "catppuccin", name: "Catppuccin", blurb: "Soft pastels \u{2014} Latte & Mocha.",
    light: .make(
      accent: 0x8839EF, brand: 0xEA76CB, link: 0x8739EC, selectionAlpha: 0.15, canvas: 0xEFF1F5,
      sidebar: 0xE6E9EF),
    dark: .make(
      accent: 0xCBA6F7, selectionAlpha: 0.26, canvas: 0x1E1E2E, glow: true, sidebar: 0x181825,
      sidebarAlpha: 0.8))
  /// Warm retro Gruvbox theme.
  public static let gruvbox = Self(
    id: "gruvbox", name: "Gruvbox", blurb: "Warm retro earth tones.",
    light: .make(
      accent: 0xD65D0E, link: 0x9D360A, selectionAlpha: 0.18, canvas: 0xFBF1C7, sidebar: 0xF4E8BC),
    dark: .make(
      accent: 0xFE8019, selectionAlpha: 0.34, canvas: 0x282828, glow: true, sidebar: 0x1D2021,
      sidebarAlpha: 0.8))
  /// Solarized Light & Dark theme.
  public static let solarized = Self(
    id: "solarized", name: "Solarized", blurb: "Precision colors in Solarized Light & Dark.",
    light: .make(
      accent: 0x268BD2, brand: 0x6C71C4, link: 0x026287, selectionAlpha: 0.15, canvas: 0xFDF6E3,
      sidebar: 0xEEE8D5),
    dark: .make(
      accent: 0x268BD2, brand: 0x6C71C4, link: 0x6AB8D0, selectionAlpha: 0.42, canvas: 0x002B36,
      glow: true, sidebar: 0x073642))
  /// Arctic frost Nord theme.
  public static let nord = Self(
    id: "nord", name: "Nord", blurb: "Arctic frost blues over polar-night neutrals.",
    light: .make(
      accent: 0x5E81AC, link: 0x355E86, selectionAlpha: 0.25, canvas: 0xECEFF4, sidebar: 0xE5E9F0),
    dark: .make(
      accent: 0x88C0D0, link: 0x8FC4D3, selectionAlpha: 0.25, canvas: 0x2E3440, glow: true,
      sidebar: 0x2E3440, sidebarAlpha: 0.8))
  /// Native-only flat neutral grey Graphite theme.
  public static let graphite = Self(
    id: "graphite", name: "Graphite", blurb: "Flat neutral greys with a quiet blue link.",
    light: .make(
      accent: 0x171717, brand: 0xC2410C, link: 0x2563C4, selection: 0x2563C4, selectionAlpha: 0.18,
      sidebar: 0xF9F9F9),
    dark: .make(
      accent: 0xECECEC, brand: 0xE8762D, link: 0x6585CC, selection: 0x6585CC, selectionAlpha: 0.35,
      canvas: 0x181818, sidebar: 0x1D1D1D))
}
/// Theme-invariant status colors keyed only by light or dark scheme.
nonisolated public enum StatusColors {
  private static func pair(_ light: UInt32, _ dark: UInt32? = nil) -> (
    light: NativeColor, dark: NativeColor
  ) { (NativeColor(hex: light), NativeColor(hex: dark ?? light)) }
  /// Success token (`--success`).
  public static let success = pair(0x2EA65C)
  /// Warning token (`--warning`).
  public static let warning = pair(0xD4972A)
  /// Info token (`--info`).
  public static let info = pair(0x3B8FF5)
  /// Destructive token (`--destructive`).
  public static let destructive = pair(0xC8324C, 0xE65B77)
  /// Active session token (`--session-active`).
  public static let sessionActive = pair(0x2F7FD4, 0x5CA4F5)
  /// Diff added lines.
  public static let diffAdded = pair(0x16A34A, 0x4ADE80)
  /// Diff removed lines.
  public static let diffRemoved = pair(0xDC2626, 0xF87171)
  /// Approval card icon.
  public static let approval = pair(0xCA8A04, 0xFACC15)
  /// Pull request open or ready.
  public static let prGreen = pair(0x15803D, 0x4ADE80)
  /// Pull request conflicts, failing, or closed.
  public static let prRed = pair(0xB91C1C, 0xF87171)
  /// Pull request checks running.
  public static let prAmber = pair(0xB45309, 0xFBBF24)
  /// Pull request merged.
  public static let prPurple = pair(0x7E22CE, 0xC084FC)
}
/// Appearance mode preference (`web-theme`).
nonisolated public enum AppearancePreference: String, Hashable, Sendable, CaseIterable, Identifiable
{
  case system, light, dark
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
    (theme.light.accent, theme.light.selection, theme.dark.accent, theme.dark.selection) = (
      Self.systemAccent, Self.systemAccent.applyingOpacity(0.12), Self.systemAccent,
      Self.systemAccent.applyingOpacity(0.18)
    )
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
  static let grid: CGFloat = platformValue(mac: 2, ios: 4)
  static let defaultBody: CGFloat = platformValue(mac: 14, ios: 17)
  private static let codeLeading: CGFloat = platformValue(mac: 1.6, ios: 1.5)
  func heading(_ level: Int) -> CGFloat {
    body * Self.headingScales[min(max(level, 1), Self.headingScales.count) - 1]
  }
  var code: CGFloat { body * Self.codeScale }
  var bodyLineHeight: CGFloat { body * (usesCompactLeading ? 1.4 : 1.6) }
  func headingLineHeight(_ level: Int) -> CGFloat { heading(level) * 1.35 }
  var codeLineHeight: CGFloat { Self.snapped(code * Self.codeLeading) }
  static func snapped(_ value: CGFloat) -> CGFloat { max(grid, (value / grid).rounded() * grid) }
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
    (self.appName, self.logo, self.poweredBy) = (appName, logo, poweredBy)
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
    let mark = OttoView().makeView(in: context)
    mark.configureAccessibility(isElement: false)
    return NativeStack(
      .horizontal, spacing: Theme.Spacing.extraSmall, alignment: .center,
      views: [
        context.formDetail("Powered by"), SizedContent(mark, width: 16, height: 16),
        contentLabel(
          AppBranding.defaultAppName, font: context.font(.caption1, weight: .medium),
          color: .secondaryText),
      ]
    ).named("new-session-powered-by")
  }
}
nonisolated enum GlassStyle {
  static let denseContent = 0.25
  static func tintOpacity(increased: Bool) -> Double { increased ? 0.85 : 0.4 }
  static func contrastBackgrounds(
    canvas: SRGB, surface: SRGB, foreground: SRGB, increased: Bool
  ) -> [SRGB] {
    let opacity = tintOpacity(increased: increased)
    return [canvas, canvas.mixed(with: foreground, by: denseContent)].map {
      $0.mixed(with: surface, by: opacity)
    }
  }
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
public final class ThemeBackdrop: NativeLayoutView {
  /// Visual role determining the surface's material and theme gradient.
  public enum Style: Equatable {
    case canvas, bar, sidebar
    case card(tint: ThemeColor? = nil, stroke: ThemeColor? = nil)
    case glass(interactive: Bool = false)
  }
  fileprivate struct Appearance: Equatable {
    let style: Style
    let palette: ThemePalette
    let dark: Bool
    let contrast: Bool
    let solid: Bool
    let flat: Bool
    let radius: CGFloat
  }
  private var (last, gradient): (Appearance?, CAGradientLayer?) = (nil, nil)
  private var material: NativeView?
  private var background: CALayer {
    guard let layer = backingLayer else { preconditionFailure("A backdrop must be layer-backed") }
    return layer
  }
  /// Creates a backdrop ready to resize with its parent.
  public init(_ style: Style, in context: NativeViewContext, radius: CGFloat = 0) {
    super.init(frame: .zero)
    hitTestBehavior = .ignoreAll
    configureFlexibleSizing()
    configure(style, in: context, radius: radius)
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
  public override func arrange(in rect: CGRect) { resize() }
  private func configureBackground(_ next: Appearance, in context: NativeViewContext) {
    let palette = next.palette
    if next.style == .sidebar {
      let canvas = next.solid ? palette.canvas ?? ThemeColor.surface.resolve(in: context) : nil
      background.backgroundColor =
        Self.sidebarTintColor(palette.sidebarTint ?? canvas, appearance: next)?.cgColor
      if let wash = palette.sidebarWash {
        let layer = CAGradientLayer()
        (layer.colors, layer.locations) = ([NativeColor.clear.cgColor, wash.cgColor], [0.35, 1])
        gradient = layer
        background.addSublayer(layer)
      }
      return
    }
    background.backgroundColor =
      (palette.canvas ?? NativeColor.windowBackground).resolved(in: context).cgColor
    if next.style == .canvas && palette.canvasGlow && next.dark && !next.contrast && !next.solid {
      let glow = CAGradientLayer()
      (glow.type, glow.startPoint, glow.endPoint) = (
        .radial, CGPoint(x: 0.5, y: 0.5), CGPoint(x: 1, y: 1)
      )
      glow.colors = [
        NativeColor.white.withAlphaComponent(0.06).cgColor,
        NativeColor.white.withAlphaComponent(0).cgColor,
      ]
      gradient = glow
      background.addSublayer(glow)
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
    gradient?.removeFromSuperlayer()
    (material, gradient) = (nil, nil)
    (
      background.cornerRadius, background.cornerCurve, background.masksToBounds,
      background.borderWidth, background.backgroundColor
    ) = (radius, .continuous, true, 0, nil)
    switch style {
    case .bar, .canvas, .sidebar: configureBackground(next, in: context)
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
        let tint = color.applyingOpacity(GlassStyle.tintOpacity(increased: next.contrast))
        let view = Self.makeGlassView(next, tint: tint, interactive: interactive)
        (background.masksToBounds, material) = (next.flat, view)
        addSubview(view)
      }
      if next.contrast || next.flat || next.solid {
        background.borderColor = ThemeColor.border.resolve(in: context).cgColor
        background.borderWidth = next.contrast ? 1.5 : 0.5
      }
    }
    resize()
  }
  private func resize() {
    material?.frame = bounds
    guard let gradient else { return }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    if gradient.type == .radial {
      let radius = max(bounds.width, bounds.height) * 0.56
      gradient.frame = CGRect(
        x: bounds.midX - radius, y: bounds.height * 0.46 - radius,
        width: 2 * radius, height: 2 * radius)
    } else {
      gradient.frame = bounds
    }
  }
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
    return CGSize(
      width: width,
      height: ceil(natural.height)
        + Self.legacyScrollerHeight(overflows: natural.width > width + 0.5))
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
      document.place(
        x: isLayoutRightToLeft ? rect.maxX - size.width : rect.minX, y: rect.minY,
        width: size.width, height: size.height)
      return
    }
    if pane == nil {
      document.removeFromSuperview()
      let content = Self.makeHorizontalScrollPane(document)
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
    static func count(_ name: String) { if isRecording { counts[name, default: 0] += 1 } }
    static func recordingAsync(_ update: @MainActor () async throws -> Void) async rethrows
      -> [String: Int]
    {
      (counts, isRecording) = ([:], true)
      defer { isRecording = false }
      try await update()
      return counts
    }
    static func recording(_ update: () -> Void) -> [String: Int] {
      (counts, isRecording) = ([:], true)
      defer { isRecording = false }
      update()
      return counts
    }
  }
#endif
nonisolated enum LayoutTally {
  static func count(_ name: String) {
    #if DEBUG
      recorded.withLock { if $0.isRecording { $0.counts[name, default: 0] += 1 } }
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
  func boundedScrollView(_ content: NativeView, maxHeight: CGFloat) -> NativeScrollPane {
    NativeScrollPane(
      content: content, maximumHeight: maxHeight, scrollView: InnerScrollView(frame: .zero))
  }
  extension ThemeBackdrop {
    fileprivate func configureFlexibleSizing() {
      (wantsLayer, autoresizingMask) = (true, [.width, .height])
    }
    fileprivate static func sidebarTintColor(_ tint: NativeColor?, appearance: Appearance)
      -> NativeColor?
    {
      !appearance.solid && !appearance.contrast && !appearance.flat
        ? tint?.applyingOpacity(0.24) : tint
    }
    fileprivate static func makeGlassView(
      _ appearance: Appearance, tint: NativeColor, interactive: Bool
    ) -> NativeView {
      if appearance.flat {
        let effect = NSVisualEffectView()
        (effect.material, effect.blendingMode) = (.popover, .withinWindow)
        effect.setSurface(background: tint)
        return effect
      }
      let effect = NSGlassEffectView()
      effect.cornerRadius = appearance.radius
      if appearance.contrast { effect.tintColor = tint }
      if #available(macOS 27, *) { effect.effectIsInteractive = interactive }
      return effect
    }
  }
  extension SidewaysScrollView {
    fileprivate static func legacyScrollerHeight(overflows: Bool) -> CGFloat {
      overflows && NSScroller.preferredScrollerStyle == .legacy
        ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
    }
    fileprivate static func makeHorizontalScrollPane(_ document: NativeView) -> NativeScrollPane {
      NativeScrollPane(
        content: document, axis: .horizontal, scrollView: InnerScrollView(frame: .zero))
    }
  }
#else
  func boundedScrollView(_ content: NativeView, maxHeight: CGFloat) -> NativeScrollPane {
    NativeScrollPane(content: content, maximumHeight: maxHeight)
  }
  extension ThemeBackdrop {
    fileprivate func configureFlexibleSizing() {
      autoresizingMask = [.flexibleWidth, .flexibleHeight]
    }
    fileprivate static func sidebarTintColor(_ tint: NativeColor?, appearance: Appearance)
      -> NativeColor?
    { tint }
    fileprivate static func makeGlassView(
      _ appearance: Appearance, tint: NativeColor, interactive: Bool
    ) -> NativeView {
      if appearance.flat {
        let effect = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
        effect.contentView.backgroundColor = tint
        return effect
      }
      let glass = UIGlassEffect(style: .regular)
      if appearance.contrast { glass.tintColor = tint }
      glass.isInteractive = interactive
      let effect = UIVisualEffectView(effect: glass)
      effect.cornerConfiguration = .corners(radius: .fixed(appearance.radius))
      return effect
    }
  }
  extension SidewaysScrollView {
    fileprivate static func legacyScrollerHeight(overflows: Bool) -> CGFloat { 0 }
    fileprivate static func makeHorizontalScrollPane(_ document: NativeView) -> NativeScrollPane {
      NativeScrollPane(
        content: document, axis: .horizontal, scrollView: UIScrollView(frame: .zero))
    }
  }
#endif
