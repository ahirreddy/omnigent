import Foundation
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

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
