public import Foundation
public import Observation
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// The web's Custom theme (`lib/customTheme.ts`): accent and background tint per mode, contrast
/// and translucent sidebars, based on a preset. Encoded exactly as the web stores it under
/// `omnigent:custom-theme`.
nonisolated public struct CustomTheme: Codable, Hashable, Sendable {
  /// The preset it started from (a web palette id).
  public var basePalette: String
  /// Light accent, `#rrggbb`.
  public var accent: String
  /// Dark accent, `#rrggbb`.
  public var darkAccent: String
  /// Light background tint, `#rrggbb`.
  public var tint: String
  /// Dark background, `#rrggbb`.
  public var darkTint: String
  /// Contrast, 0 to 100.
  public var contrast: Double
  /// Leave the sidebar material untinted.
  public var translucentSidebar: Bool

  /// The web's default custom theme.
  public static let `default` = Self(
    basePalette: "omni", accent: "#df3c85", darkAccent: "#df3c85", tint: "#ffffff",
    darkTint: "#0e0b19", contrast: 50, translucentSidebar: false)

  /// Creates a custom theme.
  /// - Parameters:
  ///   - basePalette: Base preset id.
  ///   - accent: Light accent.
  ///   - darkAccent: Dark accent.
  ///   - tint: Light background tint.
  ///   - darkTint: Dark background.
  ///   - contrast: 0 to 100.
  ///   - translucentSidebar: Untinted sidebar.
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

  /// The theme these settings produce. The canvas and sidebar follow `generateCustomTheme` in
  /// the web (light background `mix(tint, #fffdff, 0.79 - 0.15c)`, dark background `darkTint`,
  /// sidebar a mix of background and card); links come from the base preset.
  /// - Returns: The theme, id `custom`.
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

/// An sRGB color as the web's hex helpers see it.
nonisolated struct RGB: Hashable {
  var red: Double
  var green: Double
  var blue: Double

  init(red: Double, green: Double, blue: Double) {
    self.red = red
    self.green = green
    self.blue = blue
  }

  /// Parses `#rrggbb`; anything else is black, as the web's normalizer rejects it upstream.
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

/// The terminal color scheme: the web's `omnigent:terminal-theme`.
nonisolated public enum TerminalThemePreference: String, Hashable, Sendable, CaseIterable,
  Identifiable
{
  /// "Match app".
  case auto
  /// Always light.
  case light
  /// Always dark.
  case dark

  /// The preference itself.
  public var id: Self { self }

  /// The display title.
  public var title: String {
    switch self {
    case .auto: "Match app"
    case .light: "Light"
    case .dark: "Dark"
    }
  }
}

/// Device-local appearance preferences, stored in `UserDefaults` under the web's
/// `localStorage` keys and value encodings, so a web Settings export imports unchanged.
@Observable
public final class ThemePreferences {
  /// `web-theme`.
  public static let modeKey = "web-theme"
  /// `omnigent:ui-theme-palette`, a JSON string; removed for `omni`.
  public static let paletteKey = "omnigent:ui-theme-palette"
  /// `omnigent:custom-theme`, a JSON object.
  public static let customKey = "omnigent:custom-theme"
  /// `omnigent:terminal-theme`.
  public static let terminalKey = "omnigent:terminal-theme"
  /// The app's own key for Use system accent, a Boolean; the web has no such setting, so it is
  /// not in a settings file.
  public static let systemAccentKey = "omnigent:use-system-accent"

  /// Why a stored value could not be read. Surfaced, never swallowed.
  public enum ReadError: Error, Equatable, CustomStringConvertible {
    /// The value under `key` is not what the web writes.
    case malformed(key: String)

    /// A readable message.
    public var description: String {
      switch self {
      case .malformed(let key):
        "The stored appearance setting \(key) is not valid; using the default."
      }
    }
  }

  /// Light, dark or system.
  public var mode: AppearancePreference {
    didSet { defaults.set(mode.rawValue, forKey: Self.modeKey) }
  }
  /// The palette id: a built-in id or `custom`.
  public var paletteID: String {
    didSet { writePalette() }
  }
  /// The custom theme settings.
  public var custom: CustomTheme {
    didSet { writeCustom() }
  }
  /// The terminal color scheme.
  public var terminal: TerminalThemePreference {
    didSet { defaults.set(terminal.rawValue, forKey: Self.terminalKey) }
  }
  /// Controls and the primary action take the system's accent (the Mac's accent color, iOS's
  /// tint) instead of the theme's. Off by default, so they follow the color theme.
  public var usesSystemAccent: Bool {
    didSet { defaults.set(usesSystemAccent, forKey: Self.systemAccentKey) }
  }
  /// Problems found reading stored values, for Settings to show.
  public private(set) var readErrors: [ReadError] = []
  /// The transcript style, width, output rendering and CLI font size, in the same store.
  public let transcript: TranscriptPreferences

  private let defaults: UserDefaults

  /// Loads preferences.
  /// - Parameter defaults: The store; `standard` by default.
  public init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    transcript = TranscriptPreferences(defaults: defaults)
    var errors: [ReadError] = []
    let storedMode = defaults.string(forKey: Self.modeKey)
    mode = storedMode.flatMap(AppearancePreference.init(rawValue:)) ?? .system
    if storedMode != nil, AppearancePreference(rawValue: storedMode ?? "") == nil {
      errors.append(.malformed(key: Self.modeKey))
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
    let storedTerminal = defaults.string(forKey: Self.terminalKey)
    terminal = storedTerminal.flatMap(TerminalThemePreference.init(rawValue:)) ?? .auto
    if storedTerminal != nil, TerminalThemePreference(rawValue: storedTerminal ?? "") == nil {
      errors.append(.malformed(key: Self.terminalKey))
    }
    switch Self.decodeSystemAccent(defaults.object(forKey: Self.systemAccentKey)) {
    case .success(let uses): usesSystemAccent = uses
    case .failure(let error):
      usesSystemAccent = false
      errors.append(error)
    }
    readErrors = errors
  }

  /// The active theme.
  public var theme: OmnigentTheme {
    paletteID == "custom" ? custom.theme() : OmnigentTheme.named(paletteID)
  }

  /// The stored Use system accent: off when unset, an error for anything but a Boolean.
  static func decodeSystemAccent(_ stored: Any?) -> Result<Bool, ReadError> {
    guard let stored else { return .success(false) }
    guard !(stored is String), let uses = stored as? Bool else {
      return .failure(.malformed(key: systemAccentKey))
    }
    return .success(uses)
  }

  /// Every theme the picker offers: the presets and Custom.
  public var themes: [OmnigentTheme] { OmnigentTheme.builtIn + [custom.theme()] }

  /// Rereads the stored appearance after its keys changed underneath it (an import or reset),
  /// assigning only what changed, and says what the new values got wrong.
  /// - Parameter store: The store the preferences were loaded from.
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
    guard let data = stored.data(using: .utf8) else { return .failure(malformed) }
    do {
      let id = try JSONDecoder().decode(String.self, from: data)
      let known = OmnigentTheme.builtIn.contains { $0.id == id } || id == "custom"
      return known ? .success(id) : .failure(malformed)
    } catch {
      return .failure(malformed)
    }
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
    // A JSON string literal, as the web's `JSON.stringify(id)`.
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

  /// The stored form of `custom`. Contrast is a `Double`, and JSON has no NaN or infinity.
  static func encodeCustom(_ custom: CustomTheme) -> Result<String, ReadError> {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    do {
      return storedJSON(try encoder.encode(custom))
    } catch {
      return .failure(.malformed(key: customKey))
    }
  }

  /// An encoded theme's bytes as the text stored in defaults.
  static func storedJSON(_ data: Data) -> Result<String, ReadError> {
    guard let json = String(bytes: data, encoding: .utf8) else {
      return .failure(.malformed(key: customKey))
    }
    return .success(json)
  }
}

/// Mode, terminal, transcript and interface preferences and a customizable color palette.
public struct ThemeSettingsView: SettingsContent {
  let preferences: ThemePreferences
  private let includesData: Bool

  /// Uses the supplied theme preferences and optionally includes import and export controls.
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
      "Terminal theme",
      detail: "Use a light or dark terminal, or match the app.",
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
    #if os(macOS)
      let controls = macColors(in: context).makeView(in: context)
    #else
      let controls = MobileThemeColors(self, in: context)
    #endif
    let hint = contentLabel("", font: context.font(.caption1), color: .secondaryText)
    let errors = NativeSlot(frame: .zero)
    let group = settingsGroup("Color theme", in: context, rows: [controls])
    group.append(hint)
    group.append(errors)
    column.stack.append(group)
    column.onUpdate { values in
      #if os(macOS)
        controls.apply(macColors(in: values), in: values)
      #else
        controls.update(in: values)
      #endif
      hint.setContent(
        "Accent and Background tint edit the \(values.isDark ? "dark" : "light") variant.")
      values.showSettingsErrors(preferences.readErrors, in: errors)
    }
  }

  #if os(macOS)
    private func macColors(in context: NativeViewContext) -> MacThemeColorControls {
      let options = NativeValue.constant(preferences)
      return MacThemeColorControls(
        theme: preferences.theme, choices: preferences.themes, description: paletteDescription,
        selection: options.paletteID, systemAccent: options.usesSystemAccent,
        accent: colorBinding(accent: true, in: context.colorScheme),
        tint: colorBinding(accent: false, in: context.colorScheme),
        contrast: customBinding(\.contrast), translucent: customBinding(\.translucentSidebar))
    }
  #endif

  /// The preset's blurb, or what Custom is based on, as the web's palette description.
  var paletteDescription: String {
    guard preferences.paletteID == "custom" else { return preferences.theme.blurb }
    return "Based on \(OmnigentTheme.named(preferences.custom.basePalette).name)"
  }

  /// Edits the custom theme, first basing it on the current preset when one is selected.
  func customBinding<Value>(_ keyPath: WritableKeyPath<CustomTheme, Value>) -> NativeValue<
    Value
  > {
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

  /// The web stores three gamma-encoded sRGB bytes.
  nonisolated static func hex(_ color: NativeColor) -> String {
    let channels = color.components
    let digits = [channels.red, channels.green, channels.blue].map { value in
      let hex = String(Int((max(0, min(1, value)) * 255).rounded()), radix: 16)
      return hex.count == 1 ? "0" + hex : hex
    }
    return "#" + digits.joined()
  }
}

/// The three dots show the accent, brand accent and canvas in the current appearance.
struct ThemeSwatch {
  let theme: OmnigentTheme

  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let row = NativeStack(.horizontal, spacing: 2)
    for color in colors(in: context) {
      let dot = NativeView(frame: .zero)
      #if os(macOS)
        dot.wantsLayer = true
        dot.layer?.backgroundColor = color.cgColor
        dot.layer?.cornerRadius = 4.5
        dot.layer?.borderColor = NSColor.separatorColor.cgColor
        dot.layer?.borderWidth = 0.5
      #else
        dot.layer.backgroundColor = color.cgColor
        dot.layer.cornerRadius = 4.5
        dot.layer.borderColor = UIColor.separator.cgColor
        dot.layer.borderWidth = 0.5
      #endif
      row.append(SizedContent(dot, width: 9, height: 9))
    }
    return row
  }

  func colors(in context: NativeViewContext) -> [NativeColor] {
    let palette = theme.palette(for: context.colorScheme)
    return [
      palette.accent, palette.brandAccent, palette.canvas ?? NativeColor(white: 0.5, alpha: 1),
    ]
  }
}
