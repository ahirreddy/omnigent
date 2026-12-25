public import Foundation

/// The terminal's light or dark choice.
public enum TerminalThemeMode: String, Hashable, Sendable, CaseIterable {
  case auto
  case light
  case dark
  /// The device-local key, shared with Settings › Appearance.
  public static let key = "omnigent:terminal-theme"
  /// The stored mode; anything the web would not write is `auto`, as on the web.
  public init(stored: String?) { self = stored.flatMap(Self.init(rawValue:)) ?? .auto }
  /// The palette for the app's current appearance.
  public func resolved(app: TerminalColorScheme) -> TerminalColorScheme {
    self == .auto ? app : (self == .light ? .light : .dark)
  }
}

/// What happens when a terminal program copies text to the clipboard.
public enum TerminalClipboardPolicy: String, CaseIterable, Identifiable, Sendable {
  case ask
  case allow
  case block
  /// The `UserDefaults` key.
  public static let key = "omnigent:terminal-clipboard"
  /// The stored policy; ``ask`` when unset or unreadable.
  public static func current(_ defaults: UserDefaults = .standard) -> Self {
    defaults.string(forKey: key).flatMap(Self.init(rawValue:)) ?? .ask
  }
  /// The policy itself.
  public var id: Self { self }
  /// The menu title.
  public var title: String {
    switch self {
    case .ask: "Ask before copying"
    case .allow: "Allow copying"
    case .block: "Block copying"
    }
  }
}

/// Device-local terminal settings. The light/dark preference is shared with Appearance.
public enum TerminalPreferences {
  /// The selected color scheme or complete profile.
  public static let presetKey = "omnigent.terminal.preset"
  /// Local overrides using Ghostty syntax.
  public static let customConfigKey = "omnigent.terminal.customConfig"
  /// Font size in points.
  public static let fontSizeKey = "omnigent.terminal.fontSize"
  /// Font family; absent for the system monospaced font.
  public static let fontFamilyKey = "omnigent.terminal.fontFamily"
  /// Scrollback, a ``TerminalScrollback`` raw value.
  public static let scrollbackKey = "omnigent.terminal.scrollback"
  /// Option sends Alt (macOS).
  public static let optionAsAltKey = "omnigent.terminal.optionAsAlt"
  /// Blinking cursor.
  public static let cursorBlinkKey = "omnigent.terminal.cursorBlink"
  /// Smooth pixel-level terminal scrolling (shared with Settings › Appearance).
  public static let smoothScrollingKey = "omnigent.terminal.smoothScrolling"
  /// The font sizes Settings offers.
  public static let fontSizes: ClosedRange<Double> = 8...48

  /// Whether smooth terminal scrolling is currently enabled (defaults to `true`).
  public static func smoothScrollingEnabled(in defaults: UserDefaults = .standard) -> Bool {
    defaults.object(forKey: smoothScrollingKey) as? Bool ?? true
  }

  /// `base` with the stored settings and terminal theme applied.
  public static func load(
    over base: TerminalAppearance, defaults: UserDefaults = .standard
  ) -> TerminalAppearance {
    var appearance = base
    // Complete profile seeds controls on selection; saved control values restore separately.
    if let raw = defaults.string(forKey: presetKey) {
      appearance.preset = TerminalPreset(rawValue: raw) ?? .iTerm2
    }
    if let val = defaults.string(forKey: customConfigKey) { appearance.customConfig = val }
    if let val = defaults.object(forKey: fontSizeKey) as? Double, fontSizes.contains(val) {
      appearance.fontSize = val
    }
    if let val = defaults.string(forKey: fontFamilyKey), !val.isEmpty {
      appearance.fontFamily = val
    }
    if let raw = defaults.object(forKey: scrollbackKey) as? Int,
      let scrollback = TerminalScrollback(rawValue: raw)
    {
      appearance.scrollback = scrollback
    }
    if let val = defaults.object(forKey: optionAsAltKey) as? Bool { appearance.optionAsAlt = val }
    if let val = defaults.object(forKey: cursorBlinkKey) as? Bool { appearance.cursorBlink = val }
    appearance.smoothScrolling = smoothScrollingEnabled(in: defaults)
    let mode = TerminalThemeMode(stored: defaults.string(forKey: TerminalThemeMode.key))
    appearance.colorScheme = mode.resolved(app: base.colorScheme)
    return appearance
  }

  /// Stores the settings of `appearance` that differ from what is stored.
  public static func save(_ appearance: TerminalAppearance, defaults: UserDefaults = .standard) {
    store(appearance.preset.rawValue, presetKey, defaults)
    store(appearance.customConfig, customConfigKey, defaults)
    store(appearance.fontSize, fontSizeKey, defaults)
    if let family = appearance.fontFamily {
      store(family, fontFamilyKey, defaults)
    } else if defaults.object(forKey: fontFamilyKey) != nil {
      defaults.removeObject(forKey: fontFamilyKey)
    }
    store(appearance.scrollback.rawValue, scrollbackKey, defaults)
    store(appearance.optionAsAlt, optionAsAltKey, defaults)
    store(appearance.cursorBlink, cursorBlinkKey, defaults)
    store(appearance.smoothScrolling, smoothScrollingKey, defaults)
  }

  private static func store<Value: Equatable>(
    _ value: Value, _ key: String, _ defaults: UserDefaults
  ) {
    if defaults.object(forKey: key) as? Value != value { defaults.set(value, forKey: key) }
  }

  /// Keep the runtime's current light/dark mode when an open settings pane edits a preset.
  public static func merge(_ edited: TerminalAppearance, into current: TerminalAppearance)
    -> TerminalAppearance
  {
    var next = edited
    next.colorScheme = current.colorScheme
    return next
  }
}
