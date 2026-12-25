public import Foundation
public import Observation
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
    case accent, controlTint, brandAccent, attention, attentionFill, mutedText, link, selection
    case rowSelection, focus, running, success, warning, info, failure, diffAdded, diffRemoved
    case approval, prGreen, prRed, prAmber, prPurple, userBubble, surface, border, hover
    case codeSurface, onAccent, primary, secondary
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
  /// Resolves this theme color in the given view context.
  @MainActor public func resolve(in environment: NativeViewContext) -> NativeColor {
    let base =
      surface(environment) ?? brand(environment) ?? status(environment.colorScheme == .dark)
      ?? fallback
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
    roles(
      Key(
        palette: environment.omnigentTheme.palette(for: environment.colorScheme),
        dark: environment.colorScheme == .dark,
        increased: environment.colorSchemeContrast == .increased))
  }
  static func textMinimum(increased: Bool) -> Double {
    CLIPalette.textMinimum(increased: increased)
  }
  static func surfaces(_ key: Key) -> [SRGB] {
    let palette = key.palette
    let canvas =
      palette.canvas.map { composite($0, over: .white) }
      ?? (key.dark ? SRGB(hex: 0x1E1E1E) : .white)
    let systemSidebar = key.dark ? SRGB(hex: 0x323236) : SRGB(hex: 0xE3E3E8)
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
    let (strongest, headroom): (SRGB, Double) = (
      key.dark ? .white : .black, textMinimum(increased: key.increased) + 1
    )
    var opacity = key.increased ? 0.24 : (key.dark ? 0.14 : 0.08)
    while opacity > 0.06,
      selectedRows(key, opacity: opacity).contains(where: {
        SRGB.contrast(strongest, $0) < headroom
      })
    { opacity -= 0.02 }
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
    (
      shift(accent, toward: .black) { SRGB.contrast(.white, $0) >= minimum }?.color ?? .black,
      .white
    )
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
        let next = brand.ensuringContrast(
          minimum, against: surfaces + [capsule(color, key: key, opacity: opacity)])
        if next == color { break }
        color = next
      }
      if (surfaces + [capsule(color, key: key, opacity: opacity)]).allSatisfy({
        SRGB.contrast(color, $0) >= minimum
      }) {
        return (color, opacity)
      }
    }
    return (color, capsuleOpacities.last ?? 0)
  }
  private static func derive(_ key: Key) -> Roles {
    let (minimum, allSurfaces) = (textMinimum(increased: key.increased), surfaces(key))
    let canvas = allSurfaces[0]
    let accent = composite(key.palette.accent, over: canvas)
    let brand = composite(key.palette.brandAccent, over: canvas)
    let primary = primaryAction(accent, minimum: minimum)
    let muted = SRGB(
      key.dark ? DesignTokens.darkMutedForeground : DesignTokens.lightMutedForeground)
    let selection = rowSelectionOpacity(key)
    let backgrounds = allSurfaces + selectedRows(key, opacity: selection) + glass(key)
    let attention = attention(brand, key: key, minimum: minimum)
    return Roles(
      primaryFill: primary.fill, onPrimary: primary.label,
      controlTint: accent.ensuringContrast(minimum, against: allSurfaces),
      attention: attention.color, capsuleOpacity: attention.capsuleOpacity,
      mutedText: muted.ensuringContrast(minimum, against: backgrounds),
      rowSelectionOpacity: selection)
  }
  static func composite(_ color: NativeColor, over background: SRGB) -> SRGB {
    let resolved = color.components
    return background.mixed(
      with: SRGB(red: resolved.red, green: resolved.green, blue: resolved.blue),
      by: resolved.opacity)
  }
}
nonisolated extension NativeColor {
  /// Creates a color from a 24-bit sRGB hex value.
  public convenience init(hex: UInt32, alpha: Double = 1) {
    let (red, green, blue) = (
      Double((hex >> 16) & 0xFF) / 255, Double((hex >> 8) & 0xFF) / 255, Double(hex & 0xFF) / 255
    )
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
  /// Resolves this dynamic color against the given view context.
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
      return resolvedColor(
        with: UITraitCollection {
          $0.userInterfaceStyle = context.isDark ? .dark : .light
          $0.accessibilityContrast = context.colorSchemeContrast == .increased ? .high : .normal
        })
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
/// User-customized color theme stored under `omnigent:custom-theme` in web JSON format.
nonisolated public struct CustomTheme: Codable, Hashable, Sendable {
  /// Base preset palette ID.
  public var basePalette: String
  /// Light accent (`#rrggbb`).
  public var accent: String
  /// Dark accent (`#rrggbb`).
  public var darkAccent: String
  /// Light background tint (`#rrggbb`).
  public var tint: String
  /// Dark background tint (`#rrggbb`).
  public var darkTint: String
  /// Contrast value from 0 to 100.
  public var contrast: Double
  /// Leaves the sidebar material untinted when true.
  public var translucentSidebar: Bool
  /// Default custom theme matching the web client.
  public static let `default` = Self(
    basePalette: "omni", accent: "#df3c85", darkAccent: "#df3c85", tint: "#ffffff",
    darkTint: "#0e0b19", contrast: 50, translucentSidebar: false)
  /// Creates a custom theme configuration.
  public init(
    basePalette: String, accent: String, darkAccent: String, tint: String, darkTint: String,
    contrast: Double, translucentSidebar: Bool
  ) {
    (self.basePalette, self.accent, self.darkAccent, self.tint) = (
      basePalette, accent, darkAccent, tint
    )
    (self.darkTint, self.contrast, self.translucentSidebar) = (
      darkTint, contrast, translucentSidebar
    )
  }
  /// Generates an ``OmnigentTheme`` (`id == "custom"`) from these settings.
  public func theme() -> OmnigentTheme {
    let base = OmnigentTheme.named(basePalette)
    let contrast = max(0, min(100, contrast)) / 100
    let lightBackground = RGB.mix(RGB(hex: tint), RGB(hex: "#fffdff"), 0.79 - contrast * 0.15)
    let darkBackground = RGB(hex: darkTint)
    let lightCard = RGB.mix(lightBackground, RGB(hex: "#ffffff"), 0.72 + contrast * 0.16)
    let darkCard = RGB.mix(darkBackground, RGB(hex: "#ffffff"), 0.05 + contrast * 0.08)
    let (lightAccent, darkAccentColor) = (RGB(hex: accent).color, RGB(hex: darkAccent).color)
    return OmnigentTheme(
      id: "custom", name: "Custom", blurb: "Your accent, background and contrast.",
      light: ThemePalette(
        accent: lightAccent, link: base.light.link, selection: lightAccent.applyingOpacity(0.12),
        canvas: lightBackground.color,
        sidebarTint: translucentSidebar ? nil : RGB.mix(lightBackground, lightCard, 0.42).color),
      dark: ThemePalette(
        accent: darkAccentColor, link: base.dark.link,
        selection: darkAccentColor.applyingOpacity(0.18), canvas: darkBackground.color,
        canvasGlow: true,
        sidebarTint: translucentSidebar ? nil : RGB.mix(darkBackground, darkCard, 0.34).color))
  }
}
nonisolated struct RGB: Hashable {
  var red: Double
  var green: Double
  var blue: Double
  init(red: Double, green: Double, blue: Double) {
    (self.red, self.green, self.blue) = (red, green, blue)
  }
  init(hex: String) {
    let digits = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
    let value = digits.count == 6 ? UInt32(digits, radix: 16) ?? 0 : 0
    (red, green, blue) = (
      Double((value >> 16) & 0xFF), Double((value >> 8) & 0xFF), Double(value & 0xFF)
    )
  }
  static func mix(_ first: Self, _ second: Self, _ secondWeight: Double) -> Self {
    let weight = max(0, min(1, secondWeight))
    return Self(
      red: (first.red * (1 - weight) + second.red * weight).rounded(),
      green: (first.green * (1 - weight) + second.green * weight).rounded(),
      blue: (first.blue * (1 - weight) + second.blue * weight).rounded())
  }
  var color: NativeColor {
    NativeColor(red: red / 255, green: green / 255, blue: blue / 255, alpha: 1)
  }
}
/// Terminal color scheme preference (`omnigent:terminal-theme`).
nonisolated public enum TerminalThemePreference: String, Hashable, Sendable, CaseIterable,
  Identifiable
{
  case auto, light, dark
  /// Stable identity.
  public var id: Self { self }
  /// Display title.
  public var title: String {
    switch self {
    case .auto: "Match app"
    case .light: "Light"
    case .dark: "Dark"
    }
  }
}
/// Device-local appearance preferences stored in `UserDefaults` under web-compatible keys.
@Observable
public final class ThemePreferences {
  /// Mode preference key (`web-theme`).
  public static let modeKey = "web-theme"
  /// Palette ID key (`omnigent:ui-theme-palette`, JSON string; removed for `omni`).
  public static let paletteKey = "omnigent:ui-theme-palette"
  /// Custom theme key (`omnigent:custom-theme`, JSON object).
  public static let customKey = "omnigent:custom-theme"
  /// Terminal theme key (`omnigent:terminal-theme`).
  public static let terminalKey = "omnigent:terminal-theme"
  /// Native-only Boolean key for using the system accent color.
  public static let systemAccentKey = "omnigent:use-system-accent"
  /// Validation error surfaced when a stored appearance value is malformed.
  public enum ReadError: Error, Equatable, CustomStringConvertible {
    case malformed(key: String)
    /// Human-readable error message.
    public var description: String {
      switch self {
      case .malformed(let key):
        "The stored appearance setting \(key) is not valid; using the default."
      }
    }
  }
  /// Light, dark, or system mode.
  public var mode: AppearancePreference {
    didSet { defaults.set(mode.rawValue, forKey: Self.modeKey) }
  }
  /// Selected palette ID (a built-in ID or `custom`).
  public var paletteID: String { didSet { writePalette() } }
  /// Custom theme settings.
  public var custom: CustomTheme { didSet { writeCustom() } }
  /// Terminal color scheme.
  public var terminal: TerminalThemePreference {
    didSet { defaults.set(terminal.rawValue, forKey: Self.terminalKey) }
  }
  /// Uses the system accent color instead of the active theme's accent.
  public var usesSystemAccent: Bool {
    didSet { defaults.set(usesSystemAccent, forKey: Self.systemAccentKey) }
  }
  /// Validation errors encountered while loading stored preferences.
  public private(set) var readErrors: [ReadError] = []
  /// Transcript appearance preferences in the same `UserDefaults` store.
  public let transcript: TranscriptPreferences
  private let defaults: UserDefaults
  /// Loads preferences from `defaults`.
  public init(defaults: UserDefaults = .standard) {
    (self.defaults, transcript) = (defaults, TranscriptPreferences(defaults: defaults))
    var errors: [ReadError] = []
    func read<Value>(_ result: Result<Value, ReadError>, fallback: Value) -> Value {
      switch result {
      case .success(let value): return value
      case .failure(let error):
        errors.append(error)
        return fallback
      }
    }
    func readEnum<Value: RawRepresentable>(key: String, fallback: Value) -> Value
    where Value.RawValue == String {
      guard let stored = defaults.string(forKey: key) else { return fallback }
      if let parsed = Value(rawValue: stored) { return parsed }
      errors.append(.malformed(key: key))
      return fallback
    }
    mode = readEnum(key: Self.modeKey, fallback: .system)
    paletteID = read(
      Self.decodePalette(defaults.string(forKey: Self.paletteKey)), fallback: OmnigentTheme.omni.id)
    custom = read(Self.decodeCustom(defaults.string(forKey: Self.customKey)), fallback: .default)
    terminal = readEnum(key: Self.terminalKey, fallback: .auto)
    usesSystemAccent = read(
      Self.decodeSystemAccent(defaults.object(forKey: Self.systemAccentKey)), fallback: false)
    readErrors = errors
  }
  /// Active resolved theme.
  public var theme: OmnigentTheme {
    paletteID == "custom" ? custom.theme() : OmnigentTheme.named(paletteID)
  }
  /// All selectable themes: built-in presets plus Custom.
  public var themes: [OmnigentTheme] { OmnigentTheme.builtIn + [custom.theme()] }
  /// Reloads changed preferences from `store` after an import or reset.
  public func reload(from store: UserDefaults = .standard) {
    let stored = ThemePreferences(defaults: store)
    if mode != stored.mode { mode = stored.mode }
    if paletteID != stored.paletteID { paletteID = stored.paletteID }
    if custom != stored.custom { custom = stored.custom }
    if terminal != stored.terminal { terminal = stored.terminal }
    if usesSystemAccent != stored.usesSystemAccent { usesSystemAccent = stored.usesSystemAccent }
    if readErrors != stored.readErrors { readErrors = stored.readErrors }
  }
  static func decodeSystemAccent(_ stored: Any?) -> Result<Bool, ReadError> {
    guard let stored else { return .success(false) }
    guard !(stored is String), let uses = stored as? Bool else {
      return .failure(.malformed(key: systemAccentKey))
    }
    return .success(uses)
  }
  static func decodePalette(_ stored: String?) -> Result<String, ReadError> {
    guard let stored else { return .success(OmnigentTheme.omni.id) }
    guard let data = stored.data(using: .utf8),
      let id = try? JSONDecoder().decode(String.self, from: data),
      OmnigentTheme.builtIn.contains(where: { $0.id == id }) || id == "custom"
    else { return .failure(.malformed(key: paletteKey)) }
    return .success(id)
  }
  static func decodeCustom(_ stored: String?) -> Result<CustomTheme, ReadError> {
    guard let stored else { return .success(.default) }
    do {
      return .success(try JSONDecoder().decode(CustomTheme.self, from: Data(stored.utf8)))
    } catch { return .failure(.malformed(key: customKey)) }
  }
  private func writePalette() {
    guard paletteID != OmnigentTheme.omni.id else {
      defaults.removeObject(forKey: Self.paletteKey)
      return
    }
    let escaped = paletteID.replacingOccurrences(of: "\\", with: "\\\\")
      .replacingOccurrences(of: "\"", with: "\\\"")
    defaults.set("\"\(escaped)\"", forKey: Self.paletteKey)
  }
  private func writeCustom() {
    switch Self.encodeCustom(custom) {
    case .success(let json): defaults.set(json, forKey: Self.customKey)
    case .failure(let error): readErrors.append(error)
    }
  }
  static func encodeCustom(_ custom: CustomTheme) -> Result<String, ReadError> {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    do { return storedJSON(try encoder.encode(custom)) } catch {
      return .failure(.malformed(key: customKey))
    }
  }
  static func storedJSON(_ data: Data) -> Result<String, ReadError> {
    String(bytes: data, encoding: .utf8).map(Result.success) ?? .failure(.malformed(key: customKey))
  }
}
/// Appearance settings column covering mode, terminal, transcript, interface, and color palette.
public struct ThemeSettingsView: SettingsContent {
  let preferences: ThemePreferences
  private let includesData: Bool
  /// Creates the theme settings view, optionally including import/export controls.
  public init(preferences: ThemePreferences, includesData: Bool = false) {
    (self.preferences, self.includesData) = (preferences, includesData)
  }
  /// Builds the appearance and theme settings column.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let column = SettingsColumn(in: context)
    let settings = NativeValue.constant(preferences)
    let mode = column.choice(
      "Mode", detail: "Follow your system, or force light or dark.",
      identifier: "settings.appearance", selection: settings.mode, segmented: true,
      choices: AppearancePreference.allCases, title: \.title)
    let terminal = column.choice(
      "Terminal theme", detail: "Use a light or dark terminal, or match the app.",
      identifier: "settings.terminal-theme", selection: settings.terminal,
      choices: TerminalThemePreference.allCases, title: \.title)
    let smoothScroll = column.toggle(
      "Smooth terminal scrolling",
      detail: "Scroll terminals smoothly pixel by pixel instead of snapping to rows.",
      identifier: "settings.appearance-terminal-smooth-scrolling",
      isOn: context.settingsDefaults.setting(
        InterfacePreferences.terminalSmoothScrollingKey, default: true))
    column.stack.append(settingsGroup("Theme", in: context, rows: [mode, terminal, smoothScroll]))
    let transcript = TranscriptSettingsSection(preferences: preferences.transcript)
    let interface = InterfaceAppearanceSections()
    let transcriptControls = transcript.makeView(in: context)
    let interfaceControls = interface.makeView(in: context)
    column.stack.append(transcriptControls)
    column.stack.append(interfaceControls)
    column.onUpdate { next in
      transcript.update(transcriptControls, in: next)
      interface.update(interfaceControls, in: next)
    }
    addColors(to: column, in: context)
    if includesData {
      column.stack.append(SettingsDataSection(theme: preferences).makeView(in: context))
    }
    column.apply(context)
    return column
  }
  /// Refreshes the mounted column for the current window context.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? SettingsColumn)?.apply(context)
  }
  private func addColors(to column: SettingsColumn, in context: NativeViewContext) {
    let (controls, errors) = (ThemeColorControlsView(self, in: context), NativeSlot())
    let hint = contentLabel("", font: context.font(.caption1), color: .secondaryText)
    let group = settingsGroup("Color theme", in: context, rows: [controls])
    group.append(hint)
    group.append(errors)
    column.stack.append(group)
    column.onUpdate { values in
      controls.update(in: values)
      hint.setContent(
        "Accent and Background tint edit the \(values.isDark ? "dark" : "light") variant.")
      values.showSettingsErrors(preferences.readErrors, in: errors)
    }
  }
  var paletteDescription: String {
    preferences.paletteID == "custom"
      ? "Based on \(OmnigentTheme.named(preferences.custom.basePalette).name)"
      : preferences.theme.blurb
  }
  func customBinding<Value>(_ keyPath: WritableKeyPath<CustomTheme, Value>) -> NativeValue<Value> {
    NativeValue(
      { preferences.custom[keyPath: keyPath] },
      {
        becomeCustom()
        preferences.custom[keyPath: keyPath] = $0
      })
  }
  func colorBinding(accent: Bool, in colorScheme: InterfaceScheme) -> NativeValue<NativeColor> {
    let dark = colorScheme == .dark
    let keyPath: WritableKeyPath<CustomTheme, String> =
      accent ? (dark ? \.darkAccent : \.accent) : (dark ? \.darkTint : \.tint)
    return NativeValue(
      {
        if preferences.paletteID == "custom" {
          return RGB(hex: preferences.custom[keyPath: keyPath]).color
        }
        let palette = preferences.theme.palette(for: colorScheme)
        return accent ? palette.accent : (palette.canvas ?? (dark ? .black : .white))
      },
      {
        becomeCustom()
        preferences.custom[keyPath: keyPath] = Self.hex($0)
      })
  }
  private func becomeCustom() {
    guard preferences.paletteID != "custom" else { return }
    let base = OmnigentTheme.named(preferences.paletteID)
    preferences.custom = CustomTheme(
      basePalette: base.id, accent: Self.hex(base.light.accent),
      darkAccent: Self.hex(base.dark.accent), tint: Self.hex(base.light.canvas ?? .white),
      darkTint: Self.hex(base.dark.canvas ?? .black), contrast: preferences.custom.contrast,
      translucentSidebar: preferences.custom.translucentSidebar)
    preferences.paletteID = "custom"
  }
  nonisolated static func hex(_ color: NativeColor) -> String {
    let channels = color.components
    let digits = [channels.red, channels.green, channels.blue].map { value in
      let hex = String(Int((max(0, min(1, value)) * 255).rounded()), radix: 16)
      return hex.count == 1 ? "0" + hex : hex
    }
    return "#" + digits.joined()
  }
}
final class ThemeColorControlsView: NativeSlot {
  fileprivate let theme: ThemeSettingsView
  fileprivate var context: NativeViewContext
  private var locale: Locale?
  private let paletteTitle: NativeLabel
  private let descriptionLabel: NativeLabel
  private let accentTitle: NativeLabel
  private let tintTitle: NativeLabel
  private let contrastTitle: NativeLabel
  private let contrastDetail: NativeLabel
  private let contrastValue: NativeLabel
  fileprivate let system = SettingsSwitchView(frame: .zero)
  fileprivate let translucent = SettingsSwitchView(frame: .zero)
  #if os(macOS)
    fileprivate let palettePicker = MacThemeMenu(frame: .zero, pullsDown: false)
    fileprivate let (accentWell, tintWell) = (NSColorWell(), NSColorWell())
    fileprivate let contrastSlider = NSSlider(
      value: 0, minValue: 0, maxValue: 100, target: nil, action: nil)
    fileprivate let paletteRow: NativeSlot
    fileprivate lazy var reveal = AppKitSettingsRow(
      "settings.theme", row: paletteRow, control: palettePicker)
  #else
    fileprivate let palettePicker = UIButton(configuration: .plain())
    fileprivate let (accentWell, tintWell) = (UIColorWell(), UIColorWell())
    fileprivate let contrastSlider = UISlider()
    fileprivate var displayedPalette: String?
    fileprivate var menuThemes: [OmnigentTheme] = []
  #endif
  init(_ theme: ThemeSettingsView, in context: NativeViewContext) {
    (self.theme, self.context) = (theme, context)
    let (body, caption) = (context.font(.body), context.font(.caption1))
    paletteTitle = NativeLabel("Theme palette", font: body)
    descriptionLabel = NativeLabel("", font: caption, secondary: true)
    accentTitle = NativeLabel("Accent", font: body)
    tintTitle = NativeLabel("Background tint", font: body)
    contrastTitle = NativeLabel("Contrast", font: body)
    contrastDetail = NativeLabel(
      "Separates text, borders, and surfaces.", font: caption, secondary: true)
    contrastValue = NativeLabel("", font: .monospacedDigit(size: body.pointSize), lines: 1)
    let palettePair = ContentPair(
      NativeStack(spacing: 2, views: [paletteTitle, descriptionLabel]), palettePicker)
    #if os(macOS)
      paletteRow = NativeSlot(content: palettePair)
    #endif
    super.init(frame: .zero)
    contrastValue.identify("settings.theme-contrast-value")
    palettePicker.configureAccessibility(id: "settings.theme", label: "Theme palette")
    contrastSlider.configureAccessibility(label: "Theme contrast")
    let firstRow = configurePlatformControls(palettePair: palettePair)
    let sliderStack = NativeStack(.horizontal, spacing: 8)
    sliderStack.append(contrastSlider, share: 1)
    sliderStack.append(contrastValue)
    let rowViews: [NativeView] = [
      firstRow, system, ContentPair(accentTitle, accentWell), ContentPair(tintTitle, tintWell),
      ContentPair(
        NativeStack(spacing: 2, views: [contrastTitle, contrastDetail]),
        SizedContent(sliderStack, width: 224)), translucent,
    ]
    let rows = NativeStack(spacing: 10)
    for (index, row) in rowViews.enumerated() {
      if index != 0 { rows.append(contentDivider(), fixed: 1) }
      rows.append(row)
    }
    content = rows
    update(in: context)
  }
  func update(in context: NativeViewContext) {
    let schemeChanged = self.context.colorScheme != context.colorScheme
    self.context = context
    let preferences = theme.preferences
    if locale != context.locale {
      locale = context.locale
      func localized(_ key: String.LocalizationValue) -> String {
        String(localized: key, locale: context.locale)
      }
      (paletteTitle.value, accentTitle.value, tintTitle.value, contrastTitle.value) = (
        localized("Theme palette"), localized("Accent"), localized("Background tint"),
        localized("Contrast")
      )
      contrastDetail.value = localized("Separates text, borders, and surfaces.")
      palettePicker.configureAccessibility(label: paletteTitle.value)
      accentWell.configureAccessibility(label: accentTitle.value)
      tintWell.configureAccessibility(label: tintTitle.value)
      contrastSlider.configureAccessibility(
        label: localized("Theme contrast"), help: contrastDetail.value)
    }
    descriptionLabel.value = theme.paletteDescription
    contrastValue.align(context.isRightToLeft ? .left : .right)
    let current = max(0, min(100, preferences.custom.contrast))
    updatePlatformControls(
      preferences: preferences, contrast: current, schemeChanged: schemeChanged, in: context)
    contrastValue.value = String(Int(current.rounded()))
    system.apply(
      SettingsSwitchRow(
        title: "Use system accent",
        detail:
          "Controls and the main button follow your system's accent color instead of the theme's.",
        identifier: "settings.system-accent",
        isOn: NativeValue.constant(preferences).usesSystemAccent), in: context)
    translucent.apply(
      SettingsSwitchRow(
        title: "Translucent sidebars",
        detail: "Lets the canvas show through the conversation and workspace rails.",
        identifier: "settings.translucent-sidebar",
        isOn: theme.customBinding(\.translucentSidebar)), in: context)
    invalidateMeasurement()
  }
}
enum ThemeSwatch {
  static func image(for theme: OmnigentTheme, in context: NativeViewContext) -> NativeImage {
    let palette = theme.palette(for: context.colorScheme)
    let colors = [
      palette.accent, palette.brandAccent, palette.canvas ?? NativeColor(white: 0.5, alpha: 1),
    ]
    let swatches = context.isRightToLeft ? Array(colors.reversed()) : colors
    return renderSwatches { ctx in
      ctx.setLineWidth(0.5)
      for (index, color) in swatches.enumerated() {
        let rect = CGRect(x: CGFloat(index) * 11 + 0.25, y: 0.25, width: 8.5, height: 8.5)
        ctx.setFillColor(color.cgColor)
        ctx.fillEllipse(in: rect)
        ctx.setStrokeColor(NativeColor.separator.cgColor)
        ctx.strokeEllipse(in: rect)
      }
    }
  }
}
#if os(macOS)
  extension ThemeColorControlsView {
    fileprivate func configurePlatformControls(palettePair: NativeView) -> NativeView {
      (system.toggle.controlSize, translucent.toggle.controlSize) = (.mini, .mini)
      for well in [accentWell, tintWell] {
        (well.colorWellStyle, well.supportsAlpha, well.target, well.action) = (
          .minimal, false, self, #selector(colorChanged(_:))
        )
      }
      (contrastSlider.target, contrastSlider.action, contrastSlider.isContinuous) = (
        self, #selector(contrastChanged), true
      )
      paletteRow.attachmentDidChange = { [weak self] attached in
        if attached { self?.reveal.revealIfMounted() }
      }
      return paletteRow
    }
    fileprivate func updatePlatformControls(
      preferences: ThemePreferences, contrast: Double, schemeChanged: Bool,
      in context: NativeViewContext
    ) {
      palettePicker.apply(
        theme: preferences.theme, choices: preferences.themes, selection: preferences.paletteID,
        in: context
      ) { [preferences] id in preferences.paletteID = id }
      paletteRow.setSurface(background: reveal.update(in: context), cornerRadius: 6)
      for well in [accentWell, tintWell] {
        let color = theme.colorBinding(accent: well === accentWell, in: context.colorScheme).value
          .resolved(in: context)
        if well.color != color { well.color = color }
      }
      if contrastSlider.doubleValue != contrast { contrastSlider.doubleValue = contrast }
      for control in [palettePicker as NSControl, accentWell, tintWell, contrastSlider]
      where control.isEnabled != context.isEnabled { control.isEnabled = context.isEnabled }
    }
    @objc private func colorChanged(_ well: NSColorWell) {
      theme.colorBinding(accent: well === accentWell, in: context.colorScheme).value = well.color
    }
    @objc private func contrastChanged() {
      theme.customBinding(\.contrast).value = contrastSlider.doubleValue
    }
  }
  extension ThemeSwatch {
    fileprivate static func renderSwatches(_ draw: @escaping (CGContext) -> Void) -> NativeImage {
      NSImage(size: NSSize(width: 31, height: 9), flipped: false) { _ in
        if let ctx = NSGraphicsContext.current?.cgContext { draw(ctx) }
        return true
      }
    }
  }
  private final class MacThemeMenu: NSPopUpButton {
    private var choices: [OmnigentTheme] = []
    private var selection = ""
    private var scheme: InterfaceScheme = .light
    private var (rtl, needsMenu) = (false, true)
    private var onSelect: ((String) -> Void)?
    override init(frame buttonFrame: NSRect, pullsDown flag: Bool) {
      super.init(frame: buttonFrame, pullsDown: flag)
      lineBreakMode = .byTruncatingTail
      NotificationCenter.default.addObserver(
        self, selector: #selector(prepareMenu), name: NSPopUpButton.willPopUpNotification,
        object: self)
    }
    required init?(coder: NSCoder) { nil }
    func apply(
      theme: OmnigentTheme, choices: [OmnigentTheme], selection: String,
      in environment: NativeViewContext, onSelect: @escaping (String) -> Void
    ) {
      self.onSelect = onSelect
      guard
        self.choices != choices || self.selection != selection
          || scheme != environment.colorScheme || rtl != environment.isRightToLeft
      else { return }
      (self.choices, self.selection, scheme, rtl, needsMenu) = (
        choices, selection, environment.colorScheme, environment.isRightToLeft, true
      )
      menu?.removeAllItems()
      let current = option(theme)
      menu?.addItem(current)
      select(current)
    }
    @objc private func prepareMenu() {
      guard needsMenu else { return }
      let expanded = NSMenu()
      for choice in choices { expanded.addItem(option(choice)) }
      menu = expanded
      select(expanded.items.first { ($0.representedObject as? String) == selection })
      needsMenu = false
    }
    private func option(_ theme: OmnigentTheme) -> NSMenuItem {
      let item = NSMenuItem(title: theme.name, action: #selector(pick(_:)), keyEquivalent: "")
      (item.target, item.representedObject) = (self, theme.id)
      var swatchContext = NativeViewContext()
      (swatchContext.colorScheme, swatchContext.isRightToLeft) = (scheme, rtl)
      item.image = ThemeSwatch.image(for: theme, in: swatchContext)
      return item
    }
    @objc private func pick(_ item: NSMenuItem) {
      guard isEnabled, (menu?.index(of: item) ?? -1) >= 0,
        let id = item.representedObject as? String
      else { return }
      onSelect?(id)
    }
  }
#else
  extension ThemeColorControlsView {
    fileprivate func configurePlatformControls(palettePair: NativeView) -> NativeView {
      palettePicker.showsMenuAsPrimaryAction = true
      for (label, well) in [("Accent", accentWell), ("Background tint", tintWell)] {
        (well.supportsAlpha, well.title) = (false, label)
        well.configureAccessibility(label: label)
        well.addTarget(self, action: #selector(colorChanged(_:)), for: .valueChanged)
      }
      contrastSlider.maximumValue = 100
      contrastSlider.addTarget(self, action: #selector(contrastChanged), for: .valueChanged)
      return palettePair
    }
    fileprivate func updatePlatformControls(
      preferences: ThemePreferences, contrast: Double, schemeChanged: Bool,
      in context: NativeViewContext
    ) {
      let palette = preferences.paletteID
      if schemeChanged || displayedPalette != palette || menuThemes != preferences.themes {
        (displayedPalette, menuThemes) = (palette, preferences.themes)
        palettePicker.configuration?.title = preferences.theme.name
        palettePicker.configuration?.image = ThemeSwatch.image(for: preferences.theme, in: context)
        palettePicker.configuration?.imagePadding = 8
        palettePicker.configureAccessibility(value: preferences.theme.name)
        palettePicker.menu = UIMenu(
          children: menuThemes.map { entry in
            UIAction(
              title: entry.name, image: ThemeSwatch.image(for: entry, in: context),
              state: entry.id == palette ? .on : .off
            ) { [preferences] _ in preferences.paletteID = entry.id }
          })
      }
      for well in [accentWell, tintWell] {
        let color = theme.colorBinding(accent: well === accentWell, in: context.colorScheme).value
        if well.selectedColor != color { well.selectedColor = color }
      }
      if !contrastSlider.isTracking { contrastSlider.value = Float(contrast) }
      for control in [palettePicker, accentWell, tintWell, contrastSlider] as [UIControl] {
        control.isEnabled = context.isEnabled
      }
    }
    @objc private func colorChanged(_ well: UIColorWell) {
      if let color = well.selectedColor {
        theme.colorBinding(accent: well === accentWell, in: context.colorScheme).value = color
      }
    }
    @objc private func contrastChanged() {
      theme.customBinding(\.contrast).value = Double(contrastSlider.value)
    }
  }
  extension ThemeSwatch {
    fileprivate static func renderSwatches(_ draw: (CGContext) -> Void) -> NativeImage {
      UIGraphicsImageRenderer(size: CGSize(width: 31, height: 9)).image { draw($0.cgContext) }
        .withRenderingMode(.alwaysOriginal)
    }
  }
#endif
