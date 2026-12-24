import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// A theme's terminal colors: the background, foreground and accent slots a terminal theme
/// defines. The CLI roles map onto these slots, as terminal UIs map onto ANSI colors.
nonisolated struct TerminalScheme: Hashable, Sendable {
  var background: SRGB
  /// The default text color.
  var foreground: SRGB
  /// Metadata and markers (a terminal's "bright black").
  var dim: SRGB
  /// Headings (orange or yellow).
  var heading: SRGB
  /// Bold and italic (magenta or pink).
  var emphasis: SRGB
  /// Inline code (green).
  var code: SRGB
  /// Links (blue).
  var link: SRGB
  /// Paths and tool subjects (a deeper blue).
  var path: SRGB
  /// Block quotes (a light violet).
  var quote: SRGB
  /// Table headers and third-level headings (a light yellow).
  var strong: SRGB
  /// List markers (cyan).
  var marker: SRGB
  /// Failure (red).
  var failure: SRGB

  init(
    _ background: UInt32, _ foreground: UInt32, dim: UInt32, heading: UInt32, emphasis: UInt32,
    code: UInt32, link: UInt32, path: UInt32, quote: UInt32, strong: UInt32, marker: UInt32,
    failure: UInt32, isDisplayP3: Bool = false
  ) {
    func color(_ hex: UInt32) -> SRGB { SRGB(hex: hex, isDisplayP3: isDisplayP3) }
    self.background = color(background)
    self.foreground = color(foreground)
    self.dim = color(dim)
    self.heading = color(heading)
    self.emphasis = color(emphasis)
    self.code = color(code)
    self.link = color(link)
    self.path = color(path)
    self.quote = color(quote)
    self.strong = color(strong)
    self.marker = color(marker)
    self.failure = color(failure)
  }

  /// The terminal scheme for a theme and scheme. Built-in palettes use their own terminal
  /// colors (Nord matches the reference Codex screenshots); Custom starts from its base preset
  /// and takes its background, accent and link.
  static func scheme(for theme: OmnigentTheme, dark: Bool) -> Self {
    if theme.id == "custom" {
      let palette = dark ? theme.dark : theme.light
      let base = scheme(id: customBase(theme), dark: dark)
      var scheme = base
      scheme.background = palette.canvas.map(SRGB.init) ?? (dark ? base.background : .white)
      scheme.emphasis = SRGB(palette.accent)
      scheme.link = SRGB(palette.link)
      return scheme
    }
    return scheme(id: theme.id, dark: dark)
  }

  /// Custom themes carry their base preset's link; find the preset that matches.
  private static func customBase(_ theme: OmnigentTheme) -> String {
    OmnigentTheme.builtIn.first {
      $0.dark.link == theme.dark.link && $0.light.link == theme.light.link
    }?.id ?? OmnigentTheme.omni.id
  }

  // The slot tables are data; one entry per palette and scheme.
  // swiftlint:disable:next function_body_length cyclomatic_complexity
  private static func scheme(id: String, dark: Bool) -> Self {
    switch (id, dark) {
    case ("nord", true):
      // Measured from the reference Codex CLI screenshots, which are Display P3.
      Self(
        0x0E2A35, 0x869496, dim: 0x616B6D, heading: 0xEFB68E, emphasis: 0xE590A8,
        code: 0xB3E1A7, link: 0x92B3F4, path: 0x73A6F2, quote: 0xEDC4E5, strong: 0xF5E3B5,
        marker: 0xA5E0D5, failure: 0xE5737F, isDisplayP3: true)
    case ("nord", false):
      Self(
        0xECEFF4, 0x4C566A, dim: 0x7B8394, heading: 0xB4602F, emphasis: 0xA3497A,
        code: 0x4E7A3A, link: 0x355E86, path: 0x2F5F8F, quote: 0x7D5F8E, strong: 0x8A6A1E,
        marker: 0x3A7C80, failure: 0xBF616A)
    case ("dracula", true):
      Self(
        0x282A36, 0xD7D8DC, dim: 0x6272A4, heading: 0xFFB86C, emphasis: 0xFF79C6,
        code: 0x50FA7B, link: 0xBE95F9, path: 0x8BE9FD, quote: 0xD6BCFA, strong: 0xF1FA8C,
        marker: 0x8BE9FD, failure: 0xFF5555)
    case ("dracula", false):
      Self(
        0xF7F5FD, 0x2A2734, dim: 0x6C664B, heading: 0xA34D14, emphasis: 0xA3144D,
        code: 0x14710A, link: 0x7C3AED, path: 0x036A96, quote: 0x644AC9, strong: 0x846E15,
        marker: 0x036A96, failure: 0xCB3A2A)
    case ("github", true):
      Self(
        0x0D1117, 0xC9D1D9, dim: 0x8B949E, heading: 0xFFA657, emphasis: 0xD2A8FF,
        code: 0x7EE787, link: 0x58A6FF, path: 0x79C0FF, quote: 0xD2A8FF, strong: 0xE3B341,
        marker: 0x39C5CF, failure: 0xFF7B72)
    case ("github", false):
      Self(
        0xF6F8FA, 0x1F2328, dim: 0x59636E, heading: 0x953800, emphasis: 0x8250DF,
        code: 0x116329, link: 0x0969DA, path: 0x0550AE, quote: 0x6639BA, strong: 0x7D4E00,
        marker: 0x1B7C83, failure: 0xCF222E)
    case ("catppuccin", true):
      Self(
        0x1E1E2E, 0xBAC2DE, dim: 0x7F849C, heading: 0xFAB387, emphasis: 0xF5C2E7,
        code: 0xA6E3A1, link: 0x89B4FA, path: 0x74C7EC, quote: 0xB4BEFE, strong: 0xF9E2AF,
        marker: 0x94E2D5, failure: 0xF38BA8)
    case ("catppuccin", false):
      Self(
        0xEFF1F5, 0x4C4F69, dim: 0x7C7F93, heading: 0xFE640B, emphasis: 0xEA76CB,
        code: 0x40A02B, link: 0x1E66F5, path: 0x209FB5, quote: 0x8839EF, strong: 0xDF8E1D,
        marker: 0x179299, failure: 0xD20F39)
    case ("gruvbox", true):
      Self(
        0x282828, 0xD5C4A1, dim: 0x928374, heading: 0xFE8019, emphasis: 0xD3869B,
        code: 0xB8BB26, link: 0x83A598, path: 0x83A598, quote: 0xD3869B, strong: 0xFABD2F,
        marker: 0x8EC07C, failure: 0xFB4934)
    case ("gruvbox", false):
      Self(
        0xFBF1C7, 0x3C3836, dim: 0x7C6F64, heading: 0xAF3A03, emphasis: 0x8F3F71,
        code: 0x79740E, link: 0x076678, path: 0x076678, quote: 0x8F3F71, strong: 0xB57614,
        marker: 0x427B58, failure: 0x9D0006)
    case ("solarized", true):
      Self(
        0x002B36, 0x839496, dim: 0x586E75, heading: 0xCB4B16, emphasis: 0xD33682,
        code: 0x859900, link: 0x268BD2, path: 0x268BD2, quote: 0x6C71C4, strong: 0xB58900,
        marker: 0x2AA198, failure: 0xDC322F)
    case ("solarized", false):
      Self(
        0xFDF6E3, 0x586E75, dim: 0x839496, heading: 0xCB4B16, emphasis: 0xD33682,
        code: 0x859900, link: 0x268BD2, path: 0x268BD2, quote: 0x6C71C4, strong: 0xB58900,
        marker: 0x2AA198, failure: 0xDC322F)
    case (_, true):
      // Omnigent: the brand pink for emphasis over the deep violet canvas.
      Self(
        0x0E0B19, 0xC4BFD3, dim: 0x6F6884, heading: 0xF5A97F, emphasis: 0xF07AB0,
        code: 0x9EE6A8, link: 0x72B7F5, path: 0x8AB4F8, quote: 0xC9A7F0, strong: 0xF3E3B5,
        marker: 0x8FE3D6, failure: 0xE65B77)
    case (_, false):
      Self(
        0xFFFFFF, 0x2B2838, dim: 0x6E6A7C, heading: 0xB4501A, emphasis: 0xC42C72,
        code: 0x1E7A3A, link: 0x1967B5, path: 0x1D5FA8, quote: 0x7A3FB0, strong: 0x7A5A00,
        marker: 0x0F7C74, failure: 0xC8324C)
    }
  }
}

/// The CLI's semantic colors, derived from a theme's ``TerminalScheme`` and adjusted so every
/// text role reaches WCAG AA (4.5:1) on the surface it sits on, or 7:1 for body text under
/// Increase Contrast. Markers and rules are graphics and need 3:1 only when they carry meaning.
nonisolated public struct CLIPalette: Hashable, Sendable {
  /// The transcript canvas.
  var canvas: SRGB
  /// The user input band.
  var band: SRGB
  /// The composer band.
  var composerBand: SRGB
  /// Assistant body text.
  var body: SRGB
  /// User input text in the band.
  var userText: SRGB
  /// The `›` prompt glyph.
  var prompt: SRGB
  /// The `•` block bullet.
  var bullet: SRGB
  /// `##` headings.
  var heading: SRGB
  /// Bold.
  var bold: SRGB
  /// Italic.
  var italic: SRGB
  /// Inline code.
  var code: SRGB
  /// Links.
  var link: SRGB
  /// Paths and tool subjects.
  var path: SRGB
  /// Block quotes.
  var quote: SRGB
  /// Table headers and minor headings.
  var strong: SRGB
  /// List markers.
  var marker: SRGB
  /// Table rules and hairlines.
  var rule: SRGB
  /// "Worked for", timestamps and the status line.
  var dim: SRGB
  /// The composer placeholder.
  var placeholder: SRGB
  /// Failures.
  var failure: SRGB
  /// Added lines and counts.
  var added: SRGB
  /// "Needs you": the theme's brand accent.
  var needsYou: SRGB
  /// The selection highlight.
  var selection: SRGB

  /// Minimum contrast for text: WCAG AA, or AAA under Increase Contrast.
  static func textMinimum(increased: Bool) -> Double { increased ? 7 : 4.5 }
  /// Minimum contrast for body text: a step above the dim text, so footers stay quieter.
  static func bodyMinimum(increased: Bool) -> Double { increased ? 8.5 : 5.5 }

  /// Derives the palette.
  /// - Parameters:
  ///   - theme: The active theme.
  ///   - dark: The dark variant.
  ///   - increasedContrast: Increase Contrast is on.
  init(theme: OmnigentTheme, dark: Bool, increasedContrast: Bool) {
    let scheme = TerminalScheme.scheme(for: theme, dark: dark)
    let text = Self.textMinimum(increased: increasedContrast)
    let graphic = increasedContrast ? 4.5 : 3
    let isDark = scheme.background.isDark
    let lift: SRGB = isDark ? .white : .black
    // A mid-tone Custom background is pushed away from the text until body text can reach its
    // minimum with room to spare; the built-in palettes already have that room.
    let canvas = Self.withHeadroom(
      scheme.background, toward: isDark ? .black : .white, text: lift,
      minimum: Self.bodyMinimum(increased: increasedContrast) + 1.5)
    let band = Self.band(
      canvas, lift: lift, amount: isDark ? (increasedContrast ? 0.22 : 0.15) : 0.07, text: text)
    let composerBand = Self.band(
      canvas, lift: lift, amount: isDark ? (increasedContrast ? 0.18 : 0.11) : 0.05, text: text)
    func onCanvas(_ color: SRGB, _ minimum: Double) -> SRGB {
      color.ensuringContrast(minimum, against: [canvas])
    }
    self.canvas = canvas
    self.band = band
    self.composerBand = composerBand
    body = onCanvas(scheme.foreground, Self.bodyMinimum(increased: increasedContrast))
    userText = scheme.foreground.ensuringContrast(text, against: [band, composerBand])
    prompt = scheme.dim.ensuringContrast(graphic, against: [band, composerBand])
    bullet = onCanvas(scheme.dim, graphic)
    heading = onCanvas(scheme.heading, text)
    bold = onCanvas(scheme.emphasis, text)
    italic = onCanvas(scheme.emphasis, text)
    code = onCanvas(scheme.code, text)
    link = onCanvas(scheme.link, text)
    path = onCanvas(scheme.path, text)
    quote = onCanvas(scheme.quote, text)
    strong = onCanvas(scheme.strong, text)
    marker = onCanvas(scheme.marker, graphic)
    rule = canvas.mixed(with: scheme.foreground, by: increasedContrast ? 0.45 : 0.16)
    dim = onCanvas(scheme.dim, text)
    placeholder = scheme.dim.ensuringContrast(text, against: [composerBand])
    failure = onCanvas(scheme.failure, text)
    added = onCanvas(SRGB(dark ? StatusColors.diffAdded.dark : StatusColors.diffAdded.light), text)
    needsYou = onCanvas(SRGB((dark ? theme.dark : theme.light).brandAccent), text)
    selection = scheme.link.mixed(with: canvas, by: 0.6)
  }

  /// `background` moved toward `away` until `text` reaches `minimum` contrast on it.
  static func withHeadroom(_ background: SRGB, toward away: SRGB, text: SRGB, minimum: Double)
    -> SRGB
  {
    var color = background
    var step = 0
    while SRGB.contrast(text, color) < minimum, step < 50 {
      color = color.mixed(with: away, by: 0.05)
      step += 1
    }
    return color
  }

  /// The canvas lifted by `amount`, but never so far that the strongest text color loses the
  /// text minimum (with a margin) on it.
  static func band(_ canvas: SRGB, lift: SRGB, amount: Double, text: Double) -> SRGB {
    var amount = amount
    var band = canvas.mixed(with: lift, by: amount)
    let strongest: SRGB = lift == .white ? .white : .black
    while SRGB.contrast(strongest, band) < text + 0.5, amount > 0.02 {
      amount -= 0.02
      band = canvas.mixed(with: lift, by: amount)
    }
    return band
  }

  /// A text role and the surfaces it must read on.
  struct TextRole {
    let name: String
    let color: SRGB
    let backgrounds: [SRGB]

    init(_ name: String, _ color: SRGB, _ backgrounds: [SRGB]) {
      self.name = name
      self.color = color
      self.backgrounds = backgrounds
    }
  }

  /// Every text role, for the contrast check.
  var textRoles: [TextRole] {
    [
      TextRole("body", body, [canvas]), TextRole("userText", userText, [band, composerBand]),
      TextRole("heading", heading, [canvas]), TextRole("bold", bold, [canvas]),
      TextRole("italic", italic, [canvas]), TextRole("code", code, [canvas]),
      TextRole("link", link, [canvas]), TextRole("path", path, [canvas]),
      TextRole("quote", quote, [canvas]), TextRole("strong", strong, [canvas]),
      TextRole("dim", dim, [canvas]), TextRole("placeholder", placeholder, [composerBand]),
      TextRole("failure", failure, [canvas]), TextRole("added", added, [canvas]),
      TextRole("needsYou", needsYou, [canvas]),
    ]
  }
}

extension NativeViewContext {
  private enum CLIKey: NativeContextKey {
    static let defaultValue = CLIPalette.fallback
  }

  var cliPalette: CLIPalette {
    get { self[CLIKey.self] }
    set { self[CLIKey.self] = newValue }
  }

  mutating func applyCLIPalette() {
    cliPalette = CLIPaletteCache.palette(
      theme: omnigentTheme, dark: isDark, increasedContrast: colorSchemeContrast == .increased)
    omnigentTheme = CLIPaletteCache.canvasTheme(omnigentTheme, palette: cliPalette, dark: isDark)
  }
}

/// Derived palettes and CLI-canvas themes, computed once per theme, scheme and contrast. Each
/// view update then gets the same values back, so nothing downstream sees a change.
@MainActor
enum CLIPaletteCache {
  private struct Key: Hashable {
    let theme: OmnigentTheme
    let dark: Bool
    let increasedContrast: Bool
  }

  private static var palettes: [Key: CLIPalette] = [:]
  private static var themes: [Key: OmnigentTheme] = [:]

  static func palette(theme: OmnigentTheme, dark: Bool, increasedContrast: Bool) -> CLIPalette {
    let key = Key(theme: theme, dark: dark, increasedContrast: increasedContrast)
    if let cached = palettes[key] { return cached }
    let palette = CLIPalette(theme: theme, dark: dark, increasedContrast: increasedContrast)
    palettes[key] = palette
    return palette
  }

  static func canvasTheme(_ theme: OmnigentTheme, palette: CLIPalette, dark: Bool)
    -> OmnigentTheme
  {
    let key = Key(theme: theme, dark: dark, increasedContrast: false)
    if let cached = themes[key],
      cached.palette(for: dark ? .dark : .light).canvas
        == palette.canvas.color
    {
      return cached
    }
    let canvasTheme = palette.canvasTheme(theme, dark: dark)
    themes[key] = canvasTheme
    return canvasTheme
  }
}

extension CLIPalette {
  /// `theme` with the CLI canvas in the active scheme, so native surfaces sit on the terminal
  /// background. The other scheme is untouched (code cards always derive from the dark one).
  func canvasTheme(_ theme: OmnigentTheme, dark: Bool) -> OmnigentTheme {
    var copy = theme
    let keyPath = dark ? \OmnigentTheme.dark : \OmnigentTheme.light
    copy[keyPath: keyPath].canvas = canvas.color
    copy[keyPath: keyPath].canvasGlow = false
    return copy
  }
}

// MARK: - CLIColorMath

/// A gamma-encoded sRGB (or Display P3) color with WCAG luminance and contrast, for deriving
/// CLI colors that keep their contrast on every theme.
nonisolated struct SRGB: Hashable, Sendable, CustomStringConvertible {
  var red: Double
  var green: Double
  var blue: Double
  /// 1 for Display P3, 0 for sRGB; a `Double` rather than a `Bool` to keep the layout dense.
  private var displayP3: Double = 0

  /// The components are Display P3 (terminal colors measured from a P3 screenshot).
  var isDisplayP3: Bool {
    get { displayP3 != 0 }
    set { displayP3 = newValue ? 1 : 0 }
  }

  static let white = Self(red: 1, green: 1, blue: 1)
  static let black = Self(red: 0, green: 0, blue: 0)

  init(red: Double, green: Double, blue: Double, isDisplayP3: Bool = false) {
    self.red = min(max(red, 0), 1)
    self.green = min(max(green, 0), 1)
    self.blue = min(max(blue, 0), 1)
    self.isDisplayP3 = isDisplayP3
  }

  /// A 24-bit `0xRRGGBB` value.
  init(hex: UInt32, isDisplayP3: Bool = false) {
    self.init(
      red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
      blue: Double(hex & 0xFF) / 255, isDisplayP3: isDisplayP3)
  }

  /// Components of a fixed palette color.
  init(_ color: NativeColor) {
    let resolved = color.components
    self.init(
      red: Double(resolved.red), green: Double(resolved.green), blue: Double(resolved.blue))
  }

  var color: NativeColor {
    if isDisplayP3 {
      return NativeColor(displayP3Red: red, green: green, blue: blue, alpha: 1)
    }
    return NativeColor(red: red, green: green, blue: blue, alpha: 1)
  }

  /// `#rrggbb`.
  var description: String {
    let channels = [red, green, blue].map { Int(($0 * 255).rounded()) }
    return "#"
      + channels.map { value in
        let digits = String(value, radix: 16)
        return digits.count == 1 ? "0" + digits : digits
      }.joined()
  }

  /// WCAG relative luminance.
  var luminance: Double {
    func linear(_ channel: Double) -> Double {
      channel <= 0.040_45 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
    }
    // Display P3 shares the sRGB transfer curve; only the primaries' weights differ.
    if isDisplayP3 {
      return 0.2290 * linear(red) + 0.6917 * linear(green) + 0.0793 * linear(blue)
    }
    return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
  }

  var isDark: Bool { luminance < 0.18 }

  /// The WCAG contrast ratio between two colors, 1 to 21.
  static func contrast(_ first: Self, _ second: Self) -> Double {
    let lighter = max(first.luminance, second.luminance)
    let darker = min(first.luminance, second.luminance)
    return (lighter + 0.05) / (darker + 0.05)
  }

  /// This color moved `amount` (0 to 1) of the way to `other`.
  func mixed(with other: Self, by amount: Double) -> Self {
    let weight = min(max(amount, 0), 1)
    return Self(
      red: red + (other.red - red) * weight, green: green + (other.green - green) * weight,
      blue: blue + (other.blue - blue) * weight, isDisplayP3: isDisplayP3)
  }

  /// The closest color to this one, moving its lightness away from `backgrounds`, that reaches
  /// `minimum` contrast against every one of them. The hue stays; only lightness changes.
  func ensuringContrast(_ minimum: Double, against backgrounds: [Self]) -> Self {
    func passes(_ color: Self) -> Bool {
      backgrounds.allSatisfy { Self.contrast(color, $0) >= minimum }
    }
    guard !passes(self) else { return self }
    let brightest = backgrounds.map(\.luminance).max() ?? 0
    // Lighten on dark backgrounds and darken on light ones; try the other way if that fails.
    let preferred: Self = brightest < 0.18 ? .white : .black
    for target in [preferred, preferred == .white ? Self.black : .white] {
      var step = 0.02
      while step <= 1 {
        let candidate = mixed(with: target, by: step)
        if passes(candidate) { return candidate }
        step += 0.02
      }
    }
    return preferred
  }
}

extension CLIPalette {
  /// Reuse the default palette when a context has no override.
  static let fallback = Self(theme: .omni, dark: true, increasedContrast: false)
}

// MARK: - CLIFontSize

/// The CLI font size after Dynamic Type, for metrics that follow the text (marker columns).
struct CLIFontSize {
  let points: CGFloat

  init(_ context: NativeViewContext) {
    points = context.transcriptAppearance.fontSize * context.bodyScale
  }

  /// The space the CLI font adds between a text's lines, as a share of its size.
  nonisolated static let lineSpacingRatio: CGFloat = 0.22
  /// One monospaced character's advance, as a share of the size.
  nonisolated static let characterRatio: CGFloat = 0.602
  /// One line's own height, as a share of the size.
  nonisolated static let lineHeightRatio: CGFloat = 1.22

  /// One monospaced character's advance.
  var character: CGFloat { points * Self.characterRatio }
  /// The space between two lines of one text.
  var lineSpacing: CGFloat { points * Self.lineSpacingRatio }
  /// One line's own height, without the spacing.
  var lineHeight: CGFloat { points * Self.lineHeightRatio }
  /// One line, with the CLI line spacing.
  var line: CGFloat { lineHeight + lineSpacing }
  /// The gap that leaves exactly one empty line between two texts.
  var blankLine: CGFloat { line + lineSpacing }
}

// MARK: - TranscriptColumnInsets

/// The CLI's hanging markers and turn ticks occupy only the leading edge.
struct TranscriptColumnInsets {
  let leading: CGFloat
  let trailing: CGFloat

  init(layoutWidth: LayoutWidth, hasHinge: Bool, cliPoints: CGFloat? = nil) {
    let gutter: CGFloat
    if let cliPoints {
      gutter = CLIMetrics.gutter(points: cliPoints, layoutWidth: layoutWidth)
      leading = gutter + (layoutWidth == .regular ? TurnRail.restingEdge : 0)
    } else {
      gutter = Theme.Spacing.chatGutter(layoutWidth, hasHinge: hasHinge)
      leading = gutter
    }
    trailing = hasHinge ? Theme.Spacing.small : gutter
  }
}

/// CLI layout metrics, in points.
nonisolated enum CLIMetrics {
  @MainActor static func gutter(points: CGFloat, layoutWidth: LayoutWidth) -> CGFloat {
    let markers = points * CLIFontSize.characterRatio * CGFloat(markerColumns)
    return max(layoutWidth == .compact ? compactGutter : gutter, markers + Theme.Spacing.extraSmall)
  }

  /// Horizontal padding at regular width.
  static let gutter: CGFloat = 16
  /// Horizontal padding at compact width.
  static let compactGutter: CGFloat = 10
  /// The vertical gap between blocks: one blank terminal line.
  static let blockGap: CGFloat = 14
  /// The user band's vertical padding.
  static let bandPadding: CGFloat = 14
  /// The width of the `•` / `›` marker column, in character widths.
  static let markerColumns = 2
}

/// The native CLI text column, including space for turn markers and the regular-width rail.
struct TranscriptTableCLIColumn: Equatable {
  let leading: CGFloat
  let width: CGFloat

  init(
    rowWidth: CGFloat, points: CGFloat, layoutWidth: LayoutWidth, maxWidth: CGFloat,
    scale: CGFloat, snap: CGFloat? = nil, contentCeiling: CGFloat? = nil, hasHinge: Bool = false
  ) {
    let sides = TranscriptColumnInsets(
      layoutWidth: layoutWidth, hasHinge: hasHinge, cliPoints: points)
    let limit = layoutWidth == .compact ? CGFloat.infinity : maxWidth
    var content = max(0, min(limit, rowWidth - sides.leading - sides.trailing))
    var placed = content
    if let snap {
      if let contentCeiling, content >= contentCeiling {
        content = contentCeiling
      } else if content < limit {
        content = (content / snap).rounded(.down) * snap
        placed = content
      }
    }
    let padded = placed + sides.leading + sides.trailing
    let origin = max(0, (rowWidth - padded) / 2) + sides.leading
    let scale = max(1, scale)
    leading = (origin * scale).rounded() / scale
    width = content
  }
}

// MARK: - CLITextStyle

/// What CLI text is built with as TextKit text: the monospaced font's size, the pixels per point
/// a text's height rounds up to, and the CLI's colors. Equal styles build equal text.
nonisolated struct CLITextStyle: Hashable, Sendable {
  var points: CGFloat
  var scale: CGFloat
  var palette: CLIPalette
  /// The session's commands and skills, whose leading one a prompt tints.
  var promptCommands: [SlashCommand] = []
  /// The composer's tint, which a prompt's leading command takes; `nil` tints none.
  var commandTint: SRGB?

  var metrics: CLITextMetrics { CLITextMetrics(points: points, scale: scale) }
}

/// Maps monospaced CLI line and column metrics to TextKit's line height and spacing.
nonisolated struct CLITextMetrics: Equatable, Sendable {
  let points: CGFloat
  let scale: CGFloat
  /// A CLI line uses rounded ascent and the ceiling of the descent.
  let lineHeight: CGFloat
  /// The same line as TextKit sets it: its ascent and descent rounded.
  let textKitLineHeight: CGFloat

  init(points: CGFloat, scale: CGFloat) {
    self.points = points
    self.scale = max(scale, 1)
    let font = PlatformFont.monospacedSystemFont(ofSize: points, weight: .regular)
    let ascent = font.ascender.rounded()
    lineHeight = ascent + (-font.descender).rounded(.up)
    textKitLineHeight = ascent + (-font.descender).rounded()
  }

  /// One monospaced character, as the CLI's columns count it.
  var character: CGFloat { points * CLIFontSize.characterRatio }
  /// The space between two lines of one text.
  var lineSpacing: CGFloat { points * CLIFontSize.lineSpacingRatio }
  /// The line height the CLI views estimate (``CLIFontSize/lineHeight``).
  var estimatedLineHeight: CGFloat { points * CLIFontSize.lineHeightRatio }
  /// The gap between two blocks: one line (``CLIFontSize/line``).
  var line: CGFloat { estimatedLineHeight + lineSpacing }
  /// The gap that leaves one empty line between two texts (``CLIFontSize/blankLine``).
  var blankLine: CGFloat { line + lineSpacing }
  /// From one line's top to the next's.
  var pitch: CGFloat { lineHeight + lineSpacing }
  /// Extra spacing to keep TextKit lines on the CLI pitch.
  var textKitSpacing: CGFloat { pitch - textKitLineHeight }

  /// `value` rounded up to a display pixel.
  func ceiled(_ value: CGFloat) -> CGFloat {
    (value * scale - 0.001).rounded(.up) / scale
  }

  /// `value` on the nearest pixel.
  func rounded(_ value: CGFloat) -> CGFloat {
    (value * scale).rounded() / scale
  }

  /// The height of the lines and the gaps between them.
  func textHeight(lines: Int) -> CGFloat {
    let count = CGFloat(max(1, lines))
    return ceiled(count * lineHeight + (count - 1) * lineSpacing)
  }

  /// The CLI font with `weight`, italic when `italic`.
  func font(weight: PlatformFont.Weight = .regular, italic: Bool = false) -> PlatformFont {
    let base = PlatformFont.monospacedSystemFont(ofSize: points, weight: weight)
    return italic ? MessageTextPlatform.italic(base) : base
  }
}

nonisolated extension SRGB {
  /// The color as the platform's text draws it.
  var platformColor: PlatformColor {
    #if os(macOS)
      if isDisplayP3 { return NSColor(displayP3Red: red, green: green, blue: blue, alpha: 1) }
      return NSColor(srgbRed: red, green: green, blue: blue, alpha: 1)
    #else
      if isDisplayP3 { return UIColor(displayP3Red: red, green: green, blue: blue, alpha: 1) }
      return UIColor(red: red, green: green, blue: blue, alpha: 1)
    #endif
  }
}
