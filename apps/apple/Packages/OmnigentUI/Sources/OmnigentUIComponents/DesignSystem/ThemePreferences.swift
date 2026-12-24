public import Foundation
public import Observation
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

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
    self.basePalette = basePalette
    self.accent = accent
    self.darkAccent = darkAccent
    self.tint = tint
    self.darkTint = darkTint
    self.contrast = contrast
    self.translucentSidebar = translucentSidebar
  }

  /// Generates an ``OmnigentTheme`` (`id == "custom"`) from these settings.
  public func theme() -> OmnigentTheme {
    let base = OmnigentTheme.named(basePalette)
    let contrast = max(0, min(100, contrast)) / 100
    let lightBackground = RGB.mix(RGB(hex: tint), RGB(hex: "#fffdff"), 0.79 - contrast * 0.15)
    let darkBackground = RGB(hex: darkTint)
    let lightCard = RGB.mix(lightBackground, RGB(hex: "#ffffff"), 0.72 + contrast * 0.16)
    let darkCard = RGB.mix(darkBackground, RGB(hex: "#ffffff"), 0.05 + contrast * 0.08)
    let lightAccent = RGB(hex: accent).color
    let darkAccentColor = RGB(hex: darkAccent).color
    return OmnigentTheme(
      id: "custom", name: "Custom", blurb: "Your accent, background and contrast.",
      light: ThemePalette(
        accent: lightAccent, link: base.light.link, selection: lightAccent.applyingOpacity(0.12),
        canvas: lightBackground.color,
        sidebarTint: translucentSidebar ? nil : RGB.mix(lightBackground, lightCard, 0.42).color),
      dark: ThemePalette(
        accent: darkAccentColor, link: base.dark.link,
        selection: darkAccentColor.applyingOpacity(0.18),
        canvas: darkBackground.color, canvasGlow: true,
        sidebarTint: translucentSidebar ? nil : RGB.mix(darkBackground, darkCard, 0.34).color))
  }
}

nonisolated struct RGB: Hashable {
  var red: Double
  var green: Double
  var blue: Double

  init(red: Double, green: Double, blue: Double) {
    self.red = red
    self.green = green
    self.blue = blue
  }

  init(hex: String) {
    let digits = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
    let value = digits.count == 6 ? UInt32(digits, radix: 16) ?? 0 : 0
    red = Double((value >> 16) & 0xFF)
    green = Double((value >> 8) & 0xFF)
    blue = Double(value & 0xFF)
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
  /// Match app appearance.
  case auto
  /// Always light.
  case light
  /// Always dark.
  case dark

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
    /// Stored value under `key` failed validation.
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
    self.defaults = defaults
    transcript = TranscriptPreferences(defaults: defaults)
    var errors: [ReadError] = []
    if let stored = defaults.string(forKey: Self.modeKey) {
      if let parsed = AppearancePreference(rawValue: stored) {
        mode = parsed
      } else {
        mode = .system
        errors.append(.malformed(key: Self.modeKey))
      }
    } else {
      mode = .system
    }
    switch Self.decodePalette(defaults.string(forKey: Self.paletteKey)) {
    case .success(let id): paletteID = id
    case .failure(let error):
      paletteID = OmnigentTheme.omni.id
      errors.append(error)
    }
    switch Self.decodeCustom(defaults.string(forKey: Self.customKey)) {
    case .success(let theme): custom = theme
    case .failure(let error):
      custom = .default
      errors.append(error)
    }
    if let stored = defaults.string(forKey: Self.terminalKey) {
      if let parsed = TerminalThemePreference(rawValue: stored) {
        terminal = parsed
      } else {
        terminal = .auto
        errors.append(.malformed(key: Self.terminalKey))
      }
    } else {
      terminal = .auto
    }
    switch Self.decodeSystemAccent(defaults.object(forKey: Self.systemAccentKey)) {
    case .success(let uses): usesSystemAccent = uses
    case .failure(let error):
      usesSystemAccent = false
      errors.append(error)
    }
    readErrors = errors
  }

  /// Active resolved theme.
  public var theme: OmnigentTheme {
    paletteID == "custom" ? custom.theme() : OmnigentTheme.named(paletteID)
  }

  static func decodeSystemAccent(_ stored: Any?) -> Result<Bool, ReadError> {
    guard let stored else { return .success(false) }
    guard !(stored is String), let uses = stored as? Bool else {
      return .failure(.malformed(key: systemAccentKey))
    }
    return .success(uses)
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

  static func decodePalette(_ stored: String?) -> Result<String, ReadError> {
    guard let stored else { return .success(OmnigentTheme.omni.id) }
    let malformed = ReadError.malformed(key: paletteKey)
    guard let data = stored.data(using: .utf8),
      let id = try? JSONDecoder().decode(String.self, from: data),
      OmnigentTheme.builtIn.contains(where: { $0.id == id }) || id == "custom"
    else { return .failure(malformed) }
    return .success(id)
  }

  static func decodeCustom(_ stored: String?) -> Result<CustomTheme, ReadError> {
    guard let stored else { return .success(.default) }
    do {
      return .success(try JSONDecoder().decode(CustomTheme.self, from: Data(stored.utf8)))
    } catch {
      return .failure(.malformed(key: customKey))
    }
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
    do {
      return storedJSON(try encoder.encode(custom))
    } catch {
      return .failure(.malformed(key: customKey))
    }
  }

  static func storedJSON(_ data: Data) -> Result<String, ReadError> {
    guard let json = String(bytes: data, encoding: .utf8) else {
      return .failure(.malformed(key: customKey))
    }
    return .success(json)
  }
}

/// Appearance settings column covering mode, terminal, transcript, interface, and color palette.
public struct ThemeSettingsView: SettingsContent {
  let preferences: ThemePreferences
  private let includesData: Bool

  /// Creates the theme settings view, optionally including import/export controls.
  public init(preferences: ThemePreferences, includesData: Bool = false) {
    self.preferences = preferences
    self.includesData = includesData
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
    column.stack.append(settingsGroup("Theme", in: context, rows: [mode, terminal]))

    let transcript = TranscriptSettingsSection(preferences: preferences.transcript)
    let transcriptControls = transcript.makeView(in: context)
    let interface = InterfaceAppearanceSections()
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
    let controls = ThemeColorControlsView(self, in: context)
    let hint = contentLabel("", font: context.font(.caption1), color: .secondaryText)
    let errors = NativeSlot(frame: .zero)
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
    guard preferences.paletteID == "custom" else { return preferences.theme.blurb }
    return "Based on \(OmnigentTheme.named(preferences.custom.basePalette).name)"
  }

  func customBinding<Value>(_ keyPath: WritableKeyPath<CustomTheme, Value>) -> NativeValue<Value> {
    NativeValue(
      get: { preferences.custom[keyPath: keyPath] },
      set: { value in
        becomeCustom()
        preferences.custom[keyPath: keyPath] = value
      })
  }

  func colorBinding(accent: Bool, in colorScheme: InterfaceScheme) -> NativeValue<NativeColor> {
    let dark = colorScheme == .dark
    let keyPath: WritableKeyPath<CustomTheme, String> =
      accent ? (dark ? \.darkAccent : \.accent) : (dark ? \.darkTint : \.tint)
    return NativeValue(
      get: {
        if preferences.paletteID == "custom" {
          return RGB(hex: preferences.custom[keyPath: keyPath]).color
        }
        let palette = preferences.theme.palette(for: colorScheme)
        return accent ? palette.accent : (palette.canvas ?? (dark ? .black : .white))
      },
      set: { color in
        becomeCustom()
        preferences.custom[keyPath: keyPath] = Self.hex(color)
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
