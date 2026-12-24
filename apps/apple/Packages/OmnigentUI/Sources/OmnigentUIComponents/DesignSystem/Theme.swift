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

  /// Page background for `scheme`.
  /// - Parameter scheme: The active color scheme.
  /// - Returns: The background color.
  public static func background(_ scheme: InterfaceScheme) -> NativeColor {
    scheme == .dark ? darkBackground : lightBackground
  }

  /// Primary text color for `scheme`.
  /// - Parameter scheme: The active color scheme.
  /// - Returns: The text color.
  public static func foreground(_ scheme: InterfaceScheme) -> NativeColor {
    scheme == .dark ? darkForeground : lightForeground
  }

  /// Secondary text color for `scheme`.
  /// - Parameter scheme: The active color scheme.
  /// - Returns: The text color.
  public static func mutedForeground(_ scheme: InterfaceScheme) -> NativeColor {
    scheme == .dark ? darkMutedForeground : lightMutedForeground
  }

  /// Border color for `scheme`.
  /// - Parameter scheme: The active color scheme.
  /// - Returns: The border color.
  public static func border(_ scheme: InterfaceScheme) -> NativeColor {
    scheme == .dark ? darkBorder : lightBorder
  }
}

extension NativeViewContext {
  /// Keeps controls active in appearance while animations can follow the real window state.
  public func keepingActiveLook() -> Self {
    setting(\.appearsActive, true)
  }
}

/// The layout width class. On iOS it follows the horizontal size class; on macOS, the
/// container width (narrow windows and the compact gallery previews use `.compact`).
nonisolated public enum LayoutWidth: Hashable, Sendable {
  /// iPhone, Duo folded, slide-over and narrow Mac windows.
  case compact
  /// iPad, Duo unfolded and Mac.
  case regular
}

/// Layout metrics and semantic styles for the components. Colors come from the system (so they
/// follow light, dark and increased contrast) or from ``DesignTokens`` where the web UI defines
/// them.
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
    static func chatGutter(_ layoutWidth: LayoutWidth, hasHinge: Bool) -> CGFloat {
      if layoutWidth == .compact { return hasHinge ? small : compactGutter }
      return hasHinge ? large : gutter
    }

    static func bubbleHorizontal(hasHinge: Bool) -> CGFloat { hasHinge ? medium : large }

    /// Above and below a user bubble's text.
    static let bubbleVertical: CGFloat = 10
  }

  enum Radius {
    static let small: CGFloat = 8
    static let medium: CGFloat = DesignTokens.radius
    static let large: CGFloat = 16
    static let bubble: CGFloat = 20
    static let composer: CGFloat = 24
  }

  /// The readable column width of the transcript.
  static let transcriptWidth: CGFloat = 736
  static let inboxWidth: CGFloat = 880
  static let userMessageWidth: CGFloat = 516

  enum Typography {
    /// The composer's text size, its own: the transcript's body comes from ``TypeRamp``.
    #if os(macOS)
      static let proseSize: CGFloat = 15
    #else
      static let proseSize: CGFloat = 17
    #endif
    /// The composer's extra leading; the transcript uses ``TypeRamp`` line heights.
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

  /// Per-control durations are zero when the user or tests disable motion.
  enum Motion {
    static let disabledKey = "OmnigentDisableAnimations"
    static var isEnabled = !UserDefaults.standard.bool(forKey: disabledKey)
    static var feedback: TimeInterval { isEnabled ? 0.16 : 0 }
    static var disclosure: TimeInterval { isEnabled ? 0.2 : 0 }
  }

  /// The views' timed pauses: debounces, settle delays, pacing, how long a flash or a notice
  /// stays. Every one passes through ``pause(_:)``, so a test that waits on one can shorten them
  /// all for its duration.
  enum Timing {
    /// Multiplies every pause; 1 in the app, 0 for none.
    static var scale: Double = 1
    /// Posted as a pause begins, with its length in seconds under ``secondsKey``, when the
    /// process was launched with `-OmnigentReportsPauses YES`: a test's wait then waits it out.
    static let pauseBegan = Notification.Name("OmnigentPauseBegan")
    static let secondsKey = "seconds"
    private static let reportsPauses = UserDefaults.standard.bool(forKey: "OmnigentReportsPauses")

    /// `duration`, scaled.
    /// - Parameter duration: The pause the app takes.
    /// - Returns: The pause to take now.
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

  // Brand colors come from the environment's `OmnigentTheme`; these resolve at render time.
  // Emphasis discipline: the accent is for the one primary action on a screen and the brand
  // accent for "needs you". Everything else is neutral or a labelled status color.
  static let accent = ThemeColor.accent
  /// "Needs you": the brand accent, kept legible on every surface (``ThemeColor/attention``).
  static let brandAccent = ThemeColor.attention
  static let userBubble = ThemeColor.userBubble
  static let running = ThemeColor.running
  /// "Needs response" and other things waiting on the user: the brand accent, as the web.
  static let attention = ThemeColor.attention
  static let warning = ThemeColor.warning
  static let success = ThemeColor.success
  static let info = ThemeColor.info
  static let failure = ThemeColor.failure
  /// Unread is not "needs you": a calm status blue, never the brand accent.
  static let unread = ThemeColor.info
  /// A selected row: the softened theme selection.
  static let selection = ThemeColor.rowSelection
  /// A focused field's border.
  static let focus = ThemeColor.focus
  static let link = ThemeColor.link
  static let secondary = ThemeColor.secondary
  /// Secondary text that keeps WCAG AA on sidebars and selected rows.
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
    // A weekday means the past week; a date ahead of the clock needs its full date.
    if let days = calendar.dateComponents([.day], from: date, to: now).day, (0..<7).contains(days) {
      formatter.setLocalizedDateFormatFromTemplate("EEE")
    } else {
      formatter.setLocalizedDateFormatFromTemplate("MMMd")
    }
    return formatter.string(from: date)
  }
}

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

nonisolated extension OmnigentTheme {
  /// The system's accent: the Mac's accent color, or iOS's tint.
  public static var systemAccent: NativeColor {
    .systemAccent
  }

  /// This theme with the system's accent in place of its own, for Use system accent: the
  /// primary action, control tint, selection and selected rows follow it. "Needs you", links
  /// and the canvas keep the theme's colors.
  /// - Returns: The theme with the system accent.
  public func withSystemAccent() -> Self {
    var theme = self
    theme.light.accent = Self.systemAccent
    theme.light.selection = Self.systemAccent.applyingOpacity(0.12)
    theme.dark.accent = Self.systemAccent
    theme.dark.selection = Self.systemAccent.applyingOpacity(0.18)
    return theme
  }
}

extension NativeViewContext {
  /// The current window's control tint.
  public var controlAccent: NativeColor { ThemeColor.controlTint.resolve(in: self) }

  /// Applies the stored palette and appearance after resolving the window's system traits.
  public mutating func apply(_ preferences: ThemePreferences) {
    omnigentTheme =
      preferences.usesSystemAccent ? preferences.theme.withSystemAccent() : preferences.theme
    if let scheme = preferences.mode.colorScheme { colorScheme = scheme }
  }
}

/// The transcript's Markdown typography, scaled from the user's reading size.
nonisolated struct TypeRamp: Hashable, Sendable {
  /// Body prose, in points.
  var body: CGFloat
  /// Native text measurement and drawing use the same accessibility weight.
  var usesBoldText = false
  var usesCompactLeading = false

  /// The chat heading sizes in body ems, H1 through H6.
  private static let headingScales: [CGFloat] = [1.65, 1.4, 1.2, 1.05, 1, 1]
  /// Code, inline and in blocks, as a multiple of the body.
  static let codeScale: CGFloat = 0.875
  /// The gap between paragraphs and other blocks.
  static let paragraphSpacing: CGFloat = 16
  /// The gap between list items: a list reads as one block, tighter than paragraphs.
  static let listSpacing: CGFloat = 4
  /// Code and quoted-question line heights snap to the platform's grid.
  #if os(macOS)
    static let grid: CGFloat = 2
  #else
    static let grid: CGFloat = 4
  #endif

  /// The platform's body size before Dynamic Type.
  #if os(macOS)
    static let defaultBody: CGFloat = 14
  #else
    static let defaultBody: CGFloat = 17
  #endif

  /// A heading's size for `level` (1 is the largest).
  func heading(_ level: Int) -> CGFloat {
    let scale = Self.headingScales[min(max(level, 1), Self.headingScales.count) - 1]
    return body * scale
  }

  /// Code size: smaller than prose, so inline code never outgrows its line or a code block.
  var code: CGFloat { body * Self.codeScale }

  /// Chat body line height, including wrapped lines.
  var bodyLineHeight: CGFloat { body * (usesCompactLeading ? 1.4 : 1.6) }

  func headingLineHeight(_ level: Int) -> CGFloat { heading(level) * 1.35 }

  /// Code blocks keep their own platform rhythm.
  var codeLineHeight: CGFloat {
    #if os(macOS)
      Self.snapped(code * 1.6)
    #else
      Self.snapped(code * 1.5)
    #endif
  }

  /// `value` on the nearest grid line, at least one grid step.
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

/// The server operator's branding, as the web's `useBranding`: the name the app calls itself, the
/// logo in place of the mascot, and whether "Powered by Omnigent" shows.
nonisolated public struct AppBranding: Hashable, Sendable {
  /// The built-in name.
  public static let defaultAppName = "Omnigent"

  /// The operator's name for the app, when set.
  public var appName: String?
  /// The main logo's image bytes, once read.
  public var logo: Data?
  /// "Powered by Omnigent" shows under the new-session page.
  public var poweredBy: Bool

  /// Creates branding.
  public init(appName: String? = nil, logo: Data? = nil, poweredBy: Bool = false) {
    self.appName = appName
    self.logo = logo
    self.poweredBy = poweredBy
  }

  /// The name to show: the operator's, else "Omnigent".
  public var name: String { appName ?? Self.defaultAppName }

  /// The logo as an image; `nil` when there is none or it doesn't decode, and the mascot shows.
  public var logoImage: NativeImage? {
    guard let logo else { return nil }
    return NativeImage(data: logo)
  }
}

extension NativeViewContext {
  /// The connected server's branding; `nil` for the built-in look.
  public var appBranding: AppBranding? {
    get { self[AppBrandingOption.self] }
    set { self[AppBrandingOption.self] = newValue }
  }

  private enum AppBrandingOption: NativeContextKey {
    static let defaultValue: AppBranding? = nil
  }
}

/// "Powered by [Otto] Omnigent", under a branded new-session page, as the web's footer.
struct PoweredByFooter {
  func makeView(in context: NativeViewContext) -> NativeView {
    let footer = NativeStack(.horizontal, spacing: Theme.Spacing.extraSmall, alignment: .center)
    footer.append(context.formDetail("Powered by"))
    let mark = OttoView().makeView(in: context)
    #if os(macOS)
      mark.setAccessibilityElement(false)
    #else
      mark.isAccessibilityElement = false
    #endif
    footer.append(SizedContent(mark, width: 16, height: 16))
    footer.append(
      contentLabel(
        AppBranding.defaultAppName, font: context.font(.caption1, weight: .medium),
        color: .secondaryText))
    return footer.named("new-session-powered-by")
  }
}
