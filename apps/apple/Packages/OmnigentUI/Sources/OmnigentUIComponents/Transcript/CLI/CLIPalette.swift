import CoreGraphics
import Foundation
import Markdown
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentWorkspaceUI

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

nonisolated struct TerminalScheme: Hashable, Sendable {
  var background: SRGB
  var foreground: SRGB
  var dim: SRGB
  var heading: SRGB
  var emphasis: SRGB
  var code: SRGB
  var link: SRGB
  var path: SRGB
  var quote: SRGB
  var strong: SRGB
  var marker: SRGB
  var failure: SRGB
  init(
    _ background: UInt32, _ foreground: UInt32, dim: UInt32, heading: UInt32, emphasis: UInt32,
    code: UInt32, link: UInt32, path: UInt32, quote: UInt32, strong: UInt32, marker: UInt32,
    failure: UInt32, isDisplayP3: Bool = false
  ) {
    func hex(_ value: UInt32) -> SRGB { SRGB(hex: value, isDisplayP3: isDisplayP3) }
    (self.background, self.foreground, self.dim, self.heading) = (
      hex(background), hex(foreground), hex(dim), hex(heading)
    )
    (self.emphasis, self.code, self.link, self.path) = (
      hex(emphasis), hex(code), hex(link), hex(path)
    )
    (self.quote, self.strong, self.marker, self.failure) = (
      hex(quote), hex(strong), hex(marker), hex(failure)
    )
  }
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
  private static func customBase(_ theme: OmnigentTheme) -> String {
    OmnigentTheme.builtIn.first {
      $0.dark.link == theme.dark.link && $0.light.link == theme.light.link
    }?.id ?? OmnigentTheme.omni.id
  }

  // swiftlint:disable:next function_body_length cyclomatic_complexity
  private static func scheme(id: String, dark: Bool) -> Self {
    switch (id, dark) {
    case ("nord", true):
      Self(
        0x0E2A35, 0x869496, dim: 0x616B6D, heading: 0xEFB68E, emphasis: 0xE590A8, code: 0xB3E1A7,
        link: 0x92B3F4, path: 0x73A6F2, quote: 0xEDC4E5, strong: 0xF5E3B5, marker: 0xA5E0D5,
        failure: 0xE5737F, isDisplayP3: true)
    case ("nord", false):
      Self(
        0xECEFF4, 0x4C566A, dim: 0x7B8394, heading: 0xB4602F, emphasis: 0xA3497A, code: 0x4E7A3A,
        link: 0x355E86, path: 0x2F5F8F, quote: 0x7D5F8E, strong: 0x8A6A1E, marker: 0x3A7C80,
        failure: 0xBF616A)
    case ("dracula", true):
      Self(
        0x282A36, 0xD7D8DC, dim: 0x6272A4, heading: 0xFFB86C, emphasis: 0xFF79C6, code: 0x50FA7B,
        link: 0xBE95F9, path: 0x8BE9FD, quote: 0xD6BCFA, strong: 0xF1FA8C, marker: 0x8BE9FD,
        failure: 0xFF5555)
    case ("dracula", false):
      Self(
        0xF7F5FD, 0x2A2734, dim: 0x6C664B, heading: 0xA34D14, emphasis: 0xA3144D, code: 0x14710A,
        link: 0x7C3AED, path: 0x036A96, quote: 0x644AC9, strong: 0x846E15, marker: 0x036A96,
        failure: 0xCB3A2A)
    case ("github", true):
      Self(
        0x0D1117, 0xC9D1D9, dim: 0x8B949E, heading: 0xFFA657, emphasis: 0xD2A8FF, code: 0x7EE787,
        link: 0x58A6FF, path: 0x79C0FF, quote: 0xD2A8FF, strong: 0xE3B341, marker: 0x39C5CF,
        failure: 0xFF7B72)
    case ("github", false):
      Self(
        0xF6F8FA, 0x1F2328, dim: 0x59636E, heading: 0x953800, emphasis: 0x8250DF, code: 0x116329,
        link: 0x0969DA, path: 0x0550AE, quote: 0x6639BA, strong: 0x7D4E00, marker: 0x1B7C83,
        failure: 0xCF222E)
    case ("catppuccin", true):
      Self(
        0x1E1E2E, 0xBAC2DE, dim: 0x7F849C, heading: 0xFAB387, emphasis: 0xF5C2E7, code: 0xA6E3A1,
        link: 0x89B4FA, path: 0x74C7EC, quote: 0xB4BEFE, strong: 0xF9E2AF, marker: 0x94E2D5,
        failure: 0xF38BA8)
    case ("catppuccin", false):
      Self(
        0xEFF1F5, 0x4C4F69, dim: 0x7C7F93, heading: 0xFE640B, emphasis: 0xEA76CB, code: 0x40A02B,
        link: 0x1E66F5, path: 0x209FB5, quote: 0x8839EF, strong: 0xDF8E1D, marker: 0x179299,
        failure: 0xD20F39)
    case ("gruvbox", true):
      Self(
        0x282828, 0xD5C4A1, dim: 0x928374, heading: 0xFE8019, emphasis: 0xD3869B, code: 0xB8BB26,
        link: 0x83A598, path: 0x83A598, quote: 0xD3869B, strong: 0xFABD2F, marker: 0x8EC07C,
        failure: 0xFB4934)
    case ("gruvbox", false):
      Self(
        0xFBF1C7, 0x3C3836, dim: 0x7C6F64, heading: 0xAF3A03, emphasis: 0x8F3F71, code: 0x79740E,
        link: 0x076678, path: 0x076678, quote: 0x8F3F71, strong: 0xB57614, marker: 0x427B58,
        failure: 0x9D0006)
    case ("solarized", true):
      Self(
        0x002B36, 0x839496, dim: 0x586E75, heading: 0xCB4B16, emphasis: 0xD33682, code: 0x859900,
        link: 0x268BD2, path: 0x268BD2, quote: 0x6C71C4, strong: 0xB58900, marker: 0x2AA198,
        failure: 0xDC322F)
    case ("solarized", false):
      Self(
        0xFDF6E3, 0x586E75, dim: 0x839496, heading: 0xCB4B16, emphasis: 0xD33682, code: 0x859900,
        link: 0x268BD2, path: 0x268BD2, quote: 0x6C71C4, strong: 0xB58900, marker: 0x2AA198,
        failure: 0xDC322F)
    case (_, true):
      Self(
        0x0E0B19, 0xC4BFD3, dim: 0x6F6884, heading: 0xF5A97F, emphasis: 0xF07AB0, code: 0x9EE6A8,
        link: 0x72B7F5, path: 0x8AB4F8, quote: 0xC9A7F0, strong: 0xF3E3B5, marker: 0x8FE3D6,
        failure: 0xE65B77)
    case (_, false):
      Self(
        0xFFFFFF, 0x2B2838, dim: 0x6E6A7C, heading: 0xB4501A, emphasis: 0xC42C72, code: 0x1E7A3A,
        link: 0x1967B5, path: 0x1D5FA8, quote: 0x7A3FB0, strong: 0x7A5A00, marker: 0x0F7C74,
        failure: 0xC8324C)
    }
  }
}

/// Color palette for the CLI transcript appearance.
nonisolated public struct CLIPalette: Hashable, Sendable {
  var canvas: SRGB
  var band: SRGB
  var composerBand: SRGB
  var body: SRGB
  var userText: SRGB
  var prompt: SRGB
  var bullet: SRGB
  var heading: SRGB
  var bold: SRGB
  var italic: SRGB
  var code: SRGB
  var link: SRGB
  var path: SRGB
  var quote: SRGB
  var strong: SRGB
  var marker: SRGB
  var rule: SRGB
  var dim: SRGB
  var placeholder: SRGB
  var failure: SRGB
  var added: SRGB
  var needsYou: SRGB
  var selection: SRGB
  static func textMinimum(increased: Bool) -> Double { increased ? 7 : 4.5 }
  static func bodyMinimum(increased: Bool) -> Double { increased ? 8.5 : 5.5 }
  init(theme: OmnigentTheme, dark: Bool, increasedContrast: Bool) {
    let scheme = TerminalScheme.scheme(for: theme, dark: dark)
    let text = Self.textMinimum(increased: increasedContrast)
    let graphic = increasedContrast ? 4.5 : 3
    let isDark = scheme.background.isDark
    let lift: SRGB = isDark ? .white : .black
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
    (self.canvas, self.band, self.composerBand) = (canvas, band, composerBand)
    body = onCanvas(scheme.foreground, Self.bodyMinimum(increased: increasedContrast))
    userText = scheme.foreground.ensuringContrast(text, against: [band, composerBand])
    prompt = scheme.dim.ensuringContrast(graphic, against: [band, composerBand])
    (bullet, marker) = (onCanvas(scheme.dim, graphic), onCanvas(scheme.marker, graphic))
    (heading, bold, italic) = (
      onCanvas(scheme.heading, text), onCanvas(scheme.emphasis, text),
      onCanvas(scheme.emphasis, text)
    )
    (code, link, path, quote) = (
      onCanvas(scheme.code, text), onCanvas(scheme.link, text), onCanvas(scheme.path, text),
      onCanvas(scheme.quote, text)
    )
    (strong, dim, failure) = (
      onCanvas(scheme.strong, text), onCanvas(scheme.dim, text), onCanvas(scheme.failure, text)
    )
    rule = canvas.mixed(with: scheme.foreground, by: increasedContrast ? 0.45 : 0.16)
    placeholder = scheme.dim.ensuringContrast(text, against: [composerBand])
    added = onCanvas(SRGB(dark ? StatusColors.diffAdded.dark : StatusColors.diffAdded.light), text)
    needsYou = onCanvas(SRGB((dark ? theme.dark : theme.light).brandAccent), text)
    selection = scheme.link.mixed(with: canvas, by: 0.6)
  }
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
}

extension NativeViewContext {
  private enum CLIKey: NativeContextKey { static let defaultValue = CLIPalette.fallback }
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

@MainActor enum CLIPaletteCache {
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
  static func canvasTheme(_ theme: OmnigentTheme, palette: CLIPalette, dark: Bool) -> OmnigentTheme
  {
    let key = Key(theme: theme, dark: dark, increasedContrast: false)
    if let cached = themes[key],
      cached.palette(for: dark ? .dark : .light).canvas == palette.canvas.color
    {
      return cached
    }
    let canvasTheme = palette.canvasTheme(theme, dark: dark)
    themes[key] = canvasTheme
    return canvasTheme
  }
}

extension CLIPalette {
  func canvasTheme(_ theme: OmnigentTheme, dark: Bool) -> OmnigentTheme {
    var copy = theme
    let keyPath = dark ? \OmnigentTheme.dark : \OmnigentTheme.light
    copy[keyPath: keyPath].canvas = canvas.color
    copy[keyPath: keyPath].canvasGlow = false
    return copy
  }
}

nonisolated struct SRGB: Hashable, Sendable, CustomStringConvertible {
  var red: Double
  var green: Double
  var blue: Double
  private var displayP3: Double = 0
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
  init(hex: UInt32, isDisplayP3: Bool = false) {
    self.init(
      red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
      blue: Double(hex & 0xFF) / 255, isDisplayP3: isDisplayP3)
  }
  init(_ color: NativeColor) {
    let resolved = color.components
    self.init(red: Double(resolved.red), green: Double(resolved.green), blue: Double(resolved.blue))
  }
  var color: NativeColor {
    if isDisplayP3 { return NativeColor(displayP3Red: red, green: green, blue: blue, alpha: 1) }
    return NativeColor(red: red, green: green, blue: blue, alpha: 1)
  }
  var description: String {
    let channels = [red, green, blue].map { Int(($0 * 255).rounded()) }
    return "#"
      + channels.map { value in
        let digits = String(value, radix: 16)
        return digits.count == 1 ? "0" + digits : digits
      }.joined()
  }
  var luminance: Double {
    func linear(_ channel: Double) -> Double {
      channel <= 0.040_45 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
    }
    if isDisplayP3 { return 0.2290 * linear(red) + 0.6917 * linear(green) + 0.0793 * linear(blue) }
    return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
  }
  var isDark: Bool { luminance < 0.18 }
  static func contrast(_ first: Self, _ second: Self) -> Double {
    let lighter = max(first.luminance, second.luminance)
    let darker = min(first.luminance, second.luminance)
    return (lighter + 0.05) / (darker + 0.05)
  }
  func mixed(with other: Self, by amount: Double) -> Self {
    let weight = min(max(amount, 0), 1)
    return Self(
      red: red + (other.red - red) * weight, green: green + (other.green - green) * weight,
      blue: blue + (other.blue - blue) * weight, isDisplayP3: isDisplayP3)
  }
  func ensuringContrast(_ minimum: Double, against backgrounds: [Self]) -> Self {
    func passes(_ color: Self) -> Bool {
      backgrounds.allSatisfy { Self.contrast(color, $0) >= minimum }
    }
    guard !passes(self) else { return self }
    let brightest = backgrounds.map(\.luminance).max() ?? 0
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
  static let fallback = Self(theme: .omni, dark: true, increasedContrast: false)
}

struct CLIFontSize {
  let points: CGFloat
  init(_ context: NativeViewContext) {
    points = context.transcriptAppearance.fontSize * context.bodyScale
  }
  nonisolated static let lineSpacingRatio: CGFloat = 0.22
  nonisolated static let characterRatio: CGFloat = 0.602
  nonisolated static let lineHeightRatio: CGFloat = 1.22
  var character: CGFloat { points * Self.characterRatio }
  var lineSpacing: CGFloat { points * Self.lineSpacingRatio }
  var lineHeight: CGFloat { points * Self.lineHeightRatio }
  var line: CGFloat { lineHeight + lineSpacing }
  var blankLine: CGFloat { line + lineSpacing }
}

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

nonisolated enum CLIMetrics {
  @MainActor static func gutter(points: CGFloat, layoutWidth: LayoutWidth) -> CGFloat {
    let markers = points * CLIFontSize.characterRatio * CGFloat(markerColumns)
    return max(layoutWidth == .compact ? compactGutter : gutter, markers + Theme.Spacing.extraSmall)
  }
  static let gutter: CGFloat = 16
  static let compactGutter: CGFloat = 10
  static let blockGap: CGFloat = 14
  static let bandPadding: CGFloat = 14
  static let markerColumns = 2
}

struct TranscriptTableCLIColumn: Equatable {
  let leading: CGFloat
  let width: CGFloat
  init(
    rowWidth: CGFloat, points: CGFloat, layoutWidth: LayoutWidth, maxWidth: CGFloat, scale: CGFloat,
    snap: CGFloat? = nil, contentCeiling: CGFloat? = nil, hasHinge: Bool = false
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

nonisolated struct CLITextStyle: Hashable, Sendable {
  var points: CGFloat
  var scale: CGFloat
  var palette: CLIPalette
  var promptCommands: [SlashCommand] = []
  var commandTint: SRGB?
  var metrics: CLITextMetrics { CLITextMetrics(points: points, scale: scale) }
}

extension CLITextStyle {
  init(resolved values: NativeViewContext, points: CGFloat) {
    let accent = values.controlAccent.resolved(in: values).components
    self.init(
      points: points, scale: max(1, values.displayScale), palette: values.cliPalette,
      promptCommands: values.promptCommands,
      commandTint: SRGB(
        red: Double(accent.red), green: Double(accent.green), blue: Double(accent.blue)))
  }
}

nonisolated struct CLITextMetrics: Equatable, Sendable {
  let points: CGFloat
  let scale: CGFloat
  let lineHeight: CGFloat
  let textKitLineHeight: CGFloat
  init(points: CGFloat, scale: CGFloat) {
    self.points = points
    self.scale = max(scale, 1)
    let font = PlatformFont.monospacedSystemFont(ofSize: points, weight: .regular)
    let ascent = font.ascender.rounded()
    lineHeight = ascent + (-font.descender).rounded(.up)
    textKitLineHeight = ascent + (-font.descender).rounded()
  }
  var character: CGFloat { points * CLIFontSize.characterRatio }
  var lineSpacing: CGFloat { points * CLIFontSize.lineSpacingRatio }
  var estimatedLineHeight: CGFloat { points * CLIFontSize.lineHeightRatio }
  var line: CGFloat { estimatedLineHeight + lineSpacing }
  var blankLine: CGFloat { line + lineSpacing }
  var pitch: CGFloat { lineHeight + lineSpacing }
  var textKitSpacing: CGFloat { pitch - textKitLineHeight }
  func ceiled(_ value: CGFloat) -> CGFloat { (value * scale - 0.001).rounded(.up) / scale }
  func rounded(_ value: CGFloat) -> CGFloat { (value * scale).rounded() / scale }
  func textHeight(lines: Int) -> CGFloat {
    let count = CGFloat(max(1, lines))
    return ceiled(count * lineHeight + (count - 1) * lineSpacing)
  }
  func font(weight: PlatformFont.Weight = .regular, italic: Bool = false) -> PlatformFont {
    let base = PlatformFont.monospacedSystemFont(ofSize: points, weight: weight)
    return italic ? MessageTextPlatform.italic(base) : base
  }
}

nonisolated extension SRGB {
  var platformColor: PlatformColor {
    if isDisplayP3 { return PlatformColor(displayP3Red: red, green: green, blue: blue, alpha: 1) }
    #if os(macOS)
      return NSColor(srgbRed: red, green: green, blue: blue, alpha: 1)
    #else
      return UIColor(red: red, green: green, blue: blue, alpha: 1)
    #endif
  }
}

nonisolated enum SourceTint: UInt8, Hashable, Sendable {
  case none
  case heading
  case bold
  case italic
  case code
  case link
  case fence
  func color(in palette: CLIPalette) -> SRGB? {
    switch self {
    case .none: nil
    case .heading: palette.heading
    case .bold: palette.bold
    case .italic: palette.italic
    case .code, .fence: palette.code
    case .link: palette.link
    }
  }
}

nonisolated enum SourceTinting {
  struct Span: Hashable, Sendable {
    var range: Range<Int>
    var tint: SourceTint
    var link: URL?
  }
  static func spans(in text: String) -> [Span] {
    guard !text.isEmpty else { return [] }
    return spans(in: MarkdownStream<Span>.topLevelBlocks(text), source: text[...], base: 0)
  }
  static func spans(in blocks: [any Markup], source: Substring, base: Int) -> [Span] {
    let lineStarts = lineStartOffsets(source)
    let end = base + source.utf8.count
    var spans: [Span] = []
    func offset(_ location: SourceLocation) -> Int? {
      guard location.line >= 1, location.line <= lineStarts.count else { return nil }
      return base + lineStarts[location.line - 1] + location.column - 1
    }
    func visit(_ markup: any Markup) {
      if let tint = tint(for: markup), let range = markup.range,
        let lower = offset(range.lowerBound), let upper = offset(range.upperBound), lower < upper
      {
        let link = MarkdownParser.safeURL((markup as? Markdown.Link)?.destination)
        spans.append(Span(range: lower..<min(upper, end), tint: tint, link: link))
      }
      for child in markup.children { visit(child) }
    }
    blocks.forEach(visit)
    return spans
  }
  private static func tint(for markup: any Markup) -> SourceTint? {
    switch markup {
    case is Heading: .heading
    case is Strong: .bold
    case is Emphasis: .italic
    case is InlineCode: .code
    case is Markdown.Link: .link
    case is CodeBlock: .fence
    default: nil
    }
  }
  static func lineStartOffsets(_ text: Substring) -> [Int] {
    var starts = [0]
    var offset = 0
    for byte in text.utf8 {
      offset += 1
      if byte == UInt8(ascii: "\n") { starts.append(offset) }
    }
    return starts
  }
  static func forEachRun(
    _ text: String, spans: [Span], visit: (Substring, SourceTint, URL?) -> Void
  ) {
    let utf8 = text.utf8
    var tints = [SourceTint](repeating: .none, count: utf8.count)
    var links = SourceLinks(text)
    for span in spans {
      for index in span.range where index < tints.count { tints[index] = span.tint }
      if let link = span.link { links.claim(span.range, for: link) }
    }
    var start = 0
    var startIndex = utf8.startIndex
    while start < tints.count {
      var end = start + 1
      while end < tints.count, tints[end] == tints[start], links.isSame(end, start) { end += 1 }
      let endIndex = utf8.index(startIndex, offsetBy: end - start)
      visit(text[startIndex..<endIndex], tints[start], links.url(at: start))
      (start, startIndex) = (end, endIndex)
    }
  }
  static func attributed(_ text: String, spans: [Span], palette: CLIPalette, cursor: Bool)
    -> AttributedString
  {
    var result = AttributedString()
    forEachRun(text, spans: spans) { slice, tint, link in
      var piece = AttributedString(String(slice))
      if let color = tint.color(in: palette) { piece.foregroundColor = color.color }
      if let link {
        piece.link = link
        if tint == .none { piece.foregroundColor = palette.link.color }
        piece.underlineStyle = .single
      } else if tint == .link {
        piece.underlineStyle = .single
      }
      result.append(piece)
    }
    if cursor { result.append(CLICursor.attributed(palette)) }
    return result
  }
}

nonisolated struct SourceLinks {
  private var urls: [URL] = []
  private var owners: [Int32] = []
  private let count: Int
  init(_ text: String) {
    let utf8 = text.utf8
    count = utf8.count
    var offset = 0
    var index = utf8.startIndex
    for address in MarkdownAutolink.addresses(in: text) {
      offset += utf8.distance(from: index, to: address.range.lowerBound)
      let length = utf8.distance(from: address.range.lowerBound, to: address.range.upperBound)
      claim(offset..<offset + length, for: address.url)
      offset += length
      index = address.range.upperBound
    }
  }
  mutating func claim(_ range: Range<Int>, for url: URL) {
    if owners.isEmpty { owners = [Int32](repeating: -1, count: count) }
    urls.append(url)
    for index in range where index < count { owners[index] = Int32(urls.count - 1) }
  }
  func url(at index: Int) -> URL? {
    guard !owners.isEmpty, owners[index] >= 0 else { return nil }
    return urls[Int(owners[index])]
  }
  func isSame(_ index: Int, _ other: Int) -> Bool {
    owners.isEmpty || owners[index] == owners[other]
  }
}

@MainActor final class SourceTintCache {
  static let shared = SourceTintCache(limit: 512)
  private var entries: BoundedCache<String, [SourceTinting.Span]>
  init(limit: Int) { entries = BoundedCache(limit: limit) }
  func spans(for text: String) -> [SourceTinting.Span] {
    entries.value(for: text) { SourceTinting.spans(in: text) }
  }
}

nonisolated enum CLICursor {
  static let glyph = "\u{2588}"
  static func attributed(_ palette: CLIPalette) -> AttributedString {
    var cursor = AttributedString(glyph)
    cursor.foregroundColor = palette.body.color.applyingOpacity(0.75)
    return cursor
  }
}

struct CLISourceText {
  let text: String
  var isStreaming = false
  var referenceSpans: [SourceTinting.Span] = []
  var tintsMarkdown = true
  var color: KeyPath<CLIPalette, SRGB> = \.body
  var command: Range<Int>?
  func makeView(in context: NativeViewContext) -> NativeCLIText {
    let view = NativeCLIText(frame: .zero)
    view.show(self, in: context)
    return view
  }
}

extension NativeViewContext {
  func cliFont(weight: NativeFont.Weight = .regular) -> NativeFont {
    .monospaced(size: CLIFontSize(self).points, weight: weight)
  }
}

struct CLIStyledMarkdown {
  let text: String
  var isStreaming = false
  func makeView(in context: NativeViewContext) -> NativeCLIText {
    let view = NativeCLIText(frame: .zero)
    update(view, in: context)
    return view
  }
  func update(_ view: NativeCLIText, in context: NativeViewContext) {
    if isStreaming {
      let blocks = view.markdown.blocks(for: text, isStreaming: true)
      view.show(.blocks(Self.withCursor(blocks)), in: context)
    } else {
      view.show(.styled(text), in: context)
    }
  }
  static func withCursor(_ blocks: [MarkdownBlock]) -> [MarkdownBlock] {
    var result = blocks
    let cursor = AttributedString(CLICursor.glyph)
    switch result.last {
    case .paragraph(let text): result[result.count - 1] = .paragraph(text + cursor)
    case .heading(let level, let text):
      result[result.count - 1] = .heading(level: level, text: text + cursor)
    case .code(let language, let code):
      result[result.count - 1] = .code(language: language, code: code + CLICursor.glyph)
    default: result.append(.paragraph(cursor))
    }
    return result
  }
}

nonisolated enum CLIInline {
  static func styled(_ text: AttributedString, palette: CLIPalette) -> AttributedString {
    var result = AttributedString()
    let runs = Array(text.runs)
    for (index, run) in runs.enumerated() {
      var piece = AttributedString(text[run.range])
      piece.backgroundColor = nil
      let intent = run.inlinePresentationIntent ?? []
      if intent.contains(.code) {
        piece.foregroundColor = palette.code.color
      } else if intent.contains(.stronglyEmphasized) {
        piece.foregroundColor = palette.bold.color
      } else if intent.contains(.emphasized) {
        piece.foregroundColor = palette.italic.color
      }
      if let link = run.link {
        piece.foregroundColor = palette.link.color
        piece.underlineStyle = .single
        result.append(piece)
        let next = index + 1 < runs.count ? runs[index + 1].link : nil
        if next != link, String(text[run.range].characters) != link.absoluteString {
          var url = AttributedString(link.absoluteString)
          url.link = link
          url.foregroundColor = palette.link.color
          url.underlineStyle = .single
          result.append(AttributedString(" (") + url + AttributedString(")"))
        }
        continue
      }
      result.append(piece)
    }
    return result
  }
}

@MainActor final class CLICodeHighlightCache {
  static let shared = CLICodeHighlightCache(limit: 128)
  private struct Key: Hashable {
    var code: String
    var language: String?
    var palette: CLIPalette
  }
  private var entries: BoundedCache<Key, AttributedString>
  init(limit: Int) { entries = BoundedCache(limit: limit) }
  func attributed(_ code: String, language: String?, palette: CLIPalette) -> AttributedString {
    entries.value(for: Key(code: code, language: language, palette: palette)) {
      var colored = CodeHighlighting.attributed(
        code, spans: CodeSpanCache.shared.spans(code, language: language)
      ) { Self.color($0, palette).color }
      for run in colored.runs where run.foregroundColor == nil {
        colored[run.range].foregroundColor = palette.body.color
      }
      return colored
    }
  }
  nonisolated static func color(_ token: CodeToken, _ palette: CLIPalette) -> SRGB {
    switch token {
    case .syntax(.keyword): palette.italic
    case .syntax(.string): palette.code
    case .syntax(.comment): palette.dim
    case .syntax(.number): palette.heading
    case .syntax(.type): palette.marker
    case .inserted: palette.added
    case .deleted: palette.failure
    case .header: palette.strong
    }
  }
}

nonisolated enum CLIListMarker {
  static let nestedColumns = 4
  static func glyph(ordered: Bool, task: MarkdownTask) -> String {
    switch task {
    case .checked: "\u{2611}"
    case .unchecked: "\u{2610}"
    case .none: ordered ? "" : "\u{2022}"
    }
  }
  static func label(_ number: Int?, task: MarkdownTask) -> String {
    let state: String? =
      switch task {
      case .checked: "Done"
      case .unchecked: "Not done"
      case .none: nil
      }
    return [number.map(String.init), state].compactMap(\.self).joined(separator: ", ")
  }
}

extension MarkdownBlock {
  nonisolated static let narrowestLine = 16
  nonisolated var lineBound: Int {
    switch self {
    case .paragraph(let text), .heading(_, let text): Self.lineBound(String(text.characters)) + 1
    case .code(_, let code): Self.lineBound(code)
    case .html(let text), .math(let text): Self.lineBound(text)
    case .videos: Self.lineBound(mediaLabel(namingSource: true))
    case .image(let source, let alt): Self.lineBound(source + alt) + 1
    case .quote(let blocks): blocks.reduce(blocks.count) { $0 + $1.lineBound }
    case .list(_, _, let items):
      items.reduce(0) { total, item in
        total + item.blocks.reduce(item.blocks.count + 1) { $0 + $1.lineBound }
      }
    case .table(let table): 2 * (table.rows.count + 2)
    case .rule: 1
    }
  }
  private nonisolated static func lineBound(_ text: String) -> Int {
    text.split(separator: "\n", omittingEmptySubsequences: false).reduce(0) {
      $0 + $1.count / narrowestLine + 1
    }
  }
}

nonisolated extension UserPrompt {
  struct Run: Hashable, Sendable {
    let text: String
    let isQuote: Bool
    var isQuestion = false
    var isNote = false
  }
  static func source(_ row: Row) -> String {
    QuestionReplyMarkdown.text(row.questionReplies) ?? row.text
  }
  static func runs(_ text: String) -> [Run] {
    let replies = QuestionReplyMarkdown.replies(in: text)
    if !replies.isEmpty {
      return replies.flatMap { reply in
        let answer = Run(text: reply.answer, isQuote: false)
        guard let question = reply.question else { return [answer] }
        let quoted = QuestionReplyMarkdown.quotePrefix + question
        return [Run(text: quoted, isQuote: false, isQuestion: true), answer]
      }
    }
    if let design = DesignRequest.parse(text) {
      let note = [design.subject] + (design.noScreenshot ? [DesignRequest.noScreenshotNote] : [])
      let subject = Run(
        text: "\u{21B3} " + note.joined(separator: "\n"), isQuote: false, isNote: true)
      return (design.request.isEmpty ? [] : quoteRuns(design.request)) + [subject]
    }
    return quoteRuns(text)
  }
  private static func quoteRuns(_ text: String) -> [Run] {
    guard text.contains(">") else { return [Run(text: text, isQuote: false)] }
    var runs: [Run] = []
    var lines: [Substring] = []
    var isQuoting = false
    var isInFence = false
    func close() {
      let joined = lines.joined(separator: "\n").trimmingCharacters(in: .newlines)
      if !joined.isEmpty { runs.append(Run(text: joined, isQuote: isQuoting)) }
      lines = []
    }
    for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
      let indented = line.drop { $0 == " " }
      if indented.hasPrefix("```") || indented.hasPrefix("~~~") { isInFence.toggle() }
      let isQuote = !isInFence && indented.hasPrefix(">")
      if isQuote != isQuoting {
        close()
        isQuoting = isQuote
      }
      lines.append(isQuote ? unquoted(indented) : line)
    }
    close()
    return runs
  }
  private static func unquoted(_ line: Substring) -> Substring {
    let rest = line.dropFirst()
    return rest.first == " " ? rest.dropFirst() : rest
  }
}

struct CLIUserText {
  let text: String
  var references: ChatPullRequestReferences?
  var tintsCommand = false
  func makeView(in context: NativeViewContext) -> NativeView {
    let runs = UserPrompt.runs(text)
    if runs.count == 1, let only = runs.first, !only.isQuote, !only.isNote, !only.isQuestion {
      return CLISourceText(
        text: only.text, referenceSpans: references?.resolve(only.text)?.spans ?? [],
        tintsMarkdown: false, color: \.userText,
        command: tintsCommand
          ? PromptCommand.range(in: only.text, commands: context.promptCommands) : nil
      ).makeView(in: context)
    }
    let stack = NativeStack(spacing: Theme.Spacing.small)
    for run in runs {
      let tint: KeyPath<CLIPalette, SRGB> =
        run.isQuestion || run.isNote ? \.dim : (run.isQuote ? \.quote : \.userText)
      let block = CLISourceText(
        text: run.text, referenceSpans: references?.resolve(run.text)?.spans ?? [],
        tintsMarkdown: false, color: tint
      ).makeView(in: context)
      if run.isQuestion {
        stack.append(block.named("question-reply-quote"))
      } else if run.isNote {
        stack.append(block.named("design-request-subject"))
      } else if run.isQuote {
        let row = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .fill)
        row.append(
          ThemeBackdrop(
            .card(tint: .system(context.cliPalette.quote.color.applyingOpacity(0.6))), in: context),
          fixed: 2)
        row.append(block, share: 1)
        row.describeContent("Quote: \(run.text)")
        stack.append(row)
      } else {
        stack.append(block)
      }
    }
    return stack
  }
}
