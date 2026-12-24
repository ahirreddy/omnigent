import Foundation

/// The terminal's light or dark palette.
public enum TerminalColorScheme: String, Hashable, Sendable, CaseIterable {
  /// Light background.
  case light
  /// Dark background.
  case dark
}

/// How much history each terminal keeps. Ghostty limits scrollback by memory, not lines.
public enum TerminalScrollback: Int, Hashable, Sendable, CaseIterable, Identifiable {
  /// About 2 MB (a few thousand lines of typical output).
  case small = 2_000_000
  /// About 10 MB.
  case standard = 10_000_000
  /// About 50 MB, Ghostty's default.
  case large = 50_000_000

  /// The stable identity.
  public var id: Int { rawValue }

  /// The settings label.
  public var label: String {
    switch self {
    case .small: "2 MB"
    case .standard: "10 MB"
    case .large: "50 MB"
    }
  }
}

/// Font, colors and behavior for every terminal surface. Built from the system appearance by
/// default; the settings screen edits it.
public struct TerminalAppearance: Hashable, Sendable {
  /// A font family name, or `nil` for the system monospaced font.
  public var fontFamily: String?
  /// Points.
  public var fontSize: Double
  /// Light or dark.
  public var colorScheme: TerminalColorScheme
  /// The colors and optional typography preset for the terminal.
  public var preset: TerminalPreset
  /// Local Ghostty settings layered over the preset.
  public var customConfig: String
  /// History kept per terminal.
  public var scrollback: TerminalScrollback
  /// macOS: the Option key sends Alt (Meta) instead of composing characters. TUIs and readline
  /// word motions want this; it costs typing characters such as `ø` with Option.
  public var optionAsAlt: Bool
  /// A blinking cursor.
  public var cursorBlink: Bool

  /// Applies the selected preset’s default cursor behavior.
  public init(
    fontFamily: String? = nil,
    fontSize: Double? = nil,
    colorScheme: TerminalColorScheme = .dark,
    scrollback: TerminalScrollback = .standard,
    optionAsAlt: Bool = true,
    preset: TerminalPreset = .iTerm2,
    customConfig: String = ""
  ) {
    self.init(
      fontFamily: fontFamily, fontSize: fontSize, colorScheme: colorScheme,
      scrollback: scrollback, optionAsAlt: optionAsAlt, cursorBlink: preset != .ghostty,
      preset: preset, customConfig: customConfig)
  }

  /// An appearance.
  public init(
    fontFamily: String? = nil,
    fontSize: Double? = nil,
    colorScheme: TerminalColorScheme = .dark,
    scrollback: TerminalScrollback = .standard,
    optionAsAlt: Bool = true,
    cursorBlink: Bool,
    preset: TerminalPreset = .iTerm2,
    customConfig: String = ""
  ) {
    self.fontFamily = fontFamily ?? (preset == .ghostty ? "Monaco" : nil)
    self.fontSize = fontSize ?? (preset == .ghostty ? 12 : 13)
    self.colorScheme = colorScheme
    self.preset = preset
    self.customConfig = customConfig
    self.scrollback = scrollback
    self.optionAsAlt = optionAsAlt
    self.cursorBlink = cursorBlink
  }

  /// Switch colors without changing typography, except for the complete Ghostty profile.
  public mutating func applyPreset(_ preset: TerminalPreset) {
    self.preset = preset
    if preset == .ghostty {
      let profile = Self(preset: preset)
      fontFamily = profile.fontFamily
      fontSize = profile.fontSize
      cursorBlink = profile.cursorBlink
    }
  }

  /// The light or dark mode reported to terminal applications.
  public var effectiveColorScheme: TerminalColorScheme {
    preset == .ghostty || preset == .nord ? .dark : colorScheme
  }

  /// The preset colors before local Ghostty overrides.
  public var palette: TerminalPalette {
    preset.palette(for: effectiveColorScheme)
  }
}

/// Terminal colors stored as six-digit RGB hex strings.
public struct TerminalPalette: Hashable, Sendable {
  /// Background, `#rrggbb`.
  public let background: String
  /// Default text.
  public let foreground: String
  /// Cursor.
  public let cursor: String
  /// Selection background (opaque: Ghostty colors carry no alpha).
  public let selection: String
  /// The 16 ANSI colors, black through bright white.
  public let ansi: [String]
  /// Text beneath the cursor.
  public let cursorText: String
  /// Text highlighted by the selection.
  public let selectionText: String
  /// The default bold foreground, or Ghostty's bright ANSI mapping.
  let bold: String?

  init(
    background: String, foreground: String, cursor: String, selection: String, ansi: [String],
    cursorText: String? = nil, selectionText: String? = nil, bold: String? = nil
  ) {
    self.background = background
    self.foreground = foreground
    self.cursor = cursor
    self.selection = selection
    self.ansi = ansi
    self.cursorText = cursorText ?? background
    self.selectionText = selectionText ?? foreground
    self.bold = bold
  }

  // Web client's terminalPalette.ts and TerminalSession.ts.
  static let omnigentDark = Self(
    background: "#0a0a0a",
    foreground: "#e4e4e7",
    cursor: "#22d3ee",
    selection: "#0f3a42",
    ansi: [
      "#09090b", "#ef4444", "#22c55e", "#eab308", "#3b82f6", "#a855f7", "#06b6d4", "#e4e4e7",
      "#71717a", "#f87171", "#4ade80", "#facc15", "#60a5fa", "#c084fc", "#22d3ee", "#fafafa",
    ]
  )

  static let omnigentLight = Self(
    background: "#ffffff",
    foreground: "#18181b",
    cursor: "#0891b2",
    selection: "#cde9f0",
    ansi: [
      "#18181b", "#dc2626", "#16a34a", "#ca8a04", "#2563eb", "#9333ea", "#0891b2", "#3f3f46",
      "#e4e4e7", "#ef4444", "#22c55e", "#eab308", "#3b82f6", "#a855f7", "#06b6d4", "#18181b",
    ]
  )
}

/// Builds the Ghostty configuration text for an appearance.
///
/// Remote terminals never touch a local shell, so shell integration, close confirmation and
/// OSC 52 clipboard access are off: remote clipboard writes arrive as tmux `clipboard-write`
/// frames and need the user's consent (``TerminalOutput/clipboardWrite(_:)``).
public enum GhosttyConfigText {
  /// The configuration for `appearance`. `systemFontFamily` is the platform's monospaced
  /// family, used when the appearance names none.
  public static func make(_ appearance: TerminalAppearance, systemFontFamily: String?) -> String {
    base(appearance, systemFontFamily: systemFontFamily) + appearance.customConfig
  }

  static func base(_ appearance: TerminalAppearance, systemFontFamily: String?) -> String {
    let palette = appearance.palette
    var lines: [String] = []
    // Ghostty appends repeated font families as fallbacks. An explicit list takes precedence.
    let userFonts = appearance.customConfig.split(whereSeparator: \.isNewline)
      .contains { GhosttySetting(String($0))?.key == "font-family" }
    if !userFonts, let family = appearance.fontFamily ?? systemFontFamily, !family.isEmpty {
      lines.append("font-family = \(quoted(family))")
    }
    if appearance.fontSize.isFinite {
      lines.append("font-size = \(formatted(appearance.fontSize))")
    }
    lines.append("background = \(palette.background)")
    lines.append("foreground = \(palette.foreground)")
    // The full Ghostty profile preserves faint text. Color-only presets keep the web contrast floor.
    lines.append(appearance.preset == .ghostty ? "minimum-contrast = 1" : "minimum-contrast = 4.5")
    lines.append("cursor-color = \(palette.cursor)")
    lines.append("cursor-text = \(palette.cursorText)")
    lines.append("selection-background = \(palette.selection)")
    lines.append("selection-foreground = \(palette.selectionText)")
    if let bold = palette.bold { lines.append("bold-color = \(bold)") }
    for (index, color) in palette.ansi.enumerated() {
      lines.append("palette = \(index)=\(color)")
    }
    if appearance.preset == .ghostty || appearance.preset == .nord {
      lines.append("window-colorspace = display-p3")
    }
    if appearance.preset == .ghostty {
      lines += [
        "font-feature = -calt", "font-feature = -clig", "font-feature = -liga",
        "adjust-cell-height = 1", "adjust-cursor-height = 1", "cursor-style = block",
        "window-padding-x = 5", "window-padding-y = 7,1", "window-padding-balance = false",
      ]
    } else {
      lines += ["window-padding-x = 8", "window-padding-y = 6", "window-padding-balance = true"]
    }
    lines += [
      "scrollback-limit = \(appearance.scrollback.rawValue)",
      "macos-option-as-alt = \(appearance.optionAsAlt)",
      "cursor-style-blink = \(appearance.cursorBlink)",
      "mouse-hide-while-typing = true",
      "copy-on-select = false",
      "clipboard-read = deny",
      "clipboard-write = deny",
      "clipboard-paste-protection = true",
      "confirm-close-surface = false",
      "shell-integration = none",
      "link-url = true",
    ]
    lines += keybindings.map { "keybind = \($0)" }
    return lines.joined(separator: "\n") + "\n"
  }

  /// Remote output and session properties never become configuration or start a local process.
  static func validateOverrides(_ text: String) throws(GhosttyError) {
    guard !text.isEmpty else { return }
    let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
    for (index, line) in lines.enumerated() {
      let location = "Line \(index + 1)"
      // Ghostty's LineIterator uses two of its 4096 bytes for the argument prefix.
      guard line.utf8.count <= 4094, !line.utf8.contains(0) else {
        throw .invalidConfiguration(["\(location) is too long or contains a null character."])
      }
      guard let key = GhosttySetting(String(line))?.key else { continue }
      switch key {
      case "theme", "config-file", "config-default-files":
        throw .invalidConfiguration([
          "\(location): choose a preset or paste the settings here instead of using \(key)."
        ])
      case "command", "initial-command", "input", "env", "working-directory",
        "shell-integration", "clipboard-read", "clipboard-write", "clipboard-paste-protection",
        "confirm-close-surface":
        throw .invalidConfiguration(["\(location): Omnigent manages \(key) for session terminals."])
      default: continue
      }
    }
  }

  /// Only chords the terminal itself acts on. Ghostty's defaults also bind quit, new tab, close,
  /// splits and more, for an app of its own, which would take them from the app's menus.
  private static let keybindings = [
    "clear",
    "performable:super+c=copy_to_clipboard:mixed",
    "super+v=paste_from_clipboard",
    "super+a=select_all",
    "super+f=start_search",
    "super+e=search_selection",
    "performable:super+g=navigate_search:next",
    "performable:super+shift+g=navigate_search:previous",
    "performable:escape=end_search",
    "super+equal=increase_font_size:1",
    "super+shift+equal=increase_font_size:1",
    "super+minus=decrease_font_size:1",
    "super+digit_0=reset_font_size",
    "ctrl+digit_0=reset_font_size",
    "super+home=scroll_to_top",
    "super+end=scroll_to_bottom",
    "super+page_up=scroll_page_up",
    "super+page_down=scroll_page_down",
    "super+arrow_left=text:\\x01",
    "super+arrow_right=text:\\x05",
    "super+backspace=text:\\x15",
    "performable:shift+arrow_left=adjust_selection:left",
    "performable:shift+arrow_right=adjust_selection:right",
    "performable:shift+arrow_up=adjust_selection:up",
    "performable:shift+arrow_down=adjust_selection:down",
    "performable:shift+page_up=adjust_selection:page_up",
    "performable:shift+page_down=adjust_selection:page_down",
    "performable:shift+home=adjust_selection:home",
    "performable:shift+end=adjust_selection:end",
  ]

  private static func quoted(_ value: String) -> String {
    // One line in quotes, so a family cannot end its string or add a line.
    let refused = CharacterSet.controlCharacters.union(.newlines).union(["\""])
    let kept = value.unicodeScalars.filter { !refused.contains($0) }
    return "\"" + String(String.UnicodeScalarView(kept)) + "\""
  }

  private static func formatted(_ value: Double) -> String {
    if let whole = Int(exactly: value) { return String(whole) }
    return String((value * 10).rounded() / 10)
  }
}

// MARK: - TerminalColorSlot

/// A color editable in Settings. Ghostty also accepts extended ANSI slots in the text editor.
public enum TerminalColorSlot: Hashable, Sendable, CaseIterable {
  /// Default text.
  case foreground
  /// Default background.
  case background
  /// Cursor fill.
  case cursor
  /// Text beneath the cursor.
  case cursorText
  /// Selection fill.
  case selection
  /// Selected text.
  case selectionText
  /// One of the sixteen basic and bright ANSI colors.
  case ansi(Int)

  /// Color wells in display order.
  public static let allCases: [Self] =
    [.foreground, .background, .cursor, .cursorText, .selection, .selectionText]
    + (0..<16).map { .ansi($0) }

  /// Display name in Settings.
  public var label: String {
    switch self {
    case .foreground: return "Foreground"
    case .background: return "Background"
    case .cursor: return "Cursor"
    case .cursorText: return "Cursor text"
    case .selection: return "Selection"
    case .selectionText: return "Selected text"
    case .ansi(let index):
      let names = ["Black", "Red", "Green", "Yellow", "Blue", "Magenta", "Cyan", "White"]
      guard (0..<16).contains(index) else { return "ANSI \(index)" }
      return index < 8 ? names[index] : "Bright \(names[index - 8].lowercased())"
    }
  }

  fileprivate var setting: String {
    switch self {
    case .foreground: "foreground"
    case .background: "background"
    case .cursor: "cursor-color"
    case .cursorText: "cursor-text"
    case .selection: "selection-background"
    case .selectionText: "selection-foreground"
    case .ansi: "palette"
    }
  }

  fileprivate func color(in palette: TerminalPalette) -> String {
    switch self {
    case .foreground: palette.foreground
    case .background: palette.background
    case .cursor: palette.cursor
    case .cursorText: palette.cursorText
    case .selection: palette.selection
    case .selectionText: palette.selectionText
    case .ansi(let index):
      palette.ansi.indices.contains(index) ? palette.ansi[index] : palette.foreground
    }
  }

  fileprivate func value(on line: String) -> String? {
    guard let assignment = GhosttySetting(line), assignment.key == setting else { return nil }
    guard case .ansi(let index) = self else { return assignment.value }
    guard let entry = GhosttySetting(assignment.value), Int(entry.key) == index else { return nil }
    return entry.value
  }
}

/// Reads one Ghostty assignment for editing. libghostty still parses and validates its value.
struct GhosttySetting {
  let key: String
  let value: String

  init?(_ line: String) {
    let trimmed = line.drop(while: { $0 == "\u{feff}" })
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { return nil }
    let pair = trimmed.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
    key = pair[0].trimmingCharacters(in: .whitespaces)
    let raw = pair.count == 2 ? pair[1].trimmingCharacters(in: .whitespaces) : ""
    if raw.count >= 2, raw.first == "\"", raw.last == "\"" {
      value = String(raw.dropFirst().dropLast())
    } else {
      value = raw
    }
  }
}

extension TerminalAppearance {
  /// Returns a hex override or the preset's color for this well.
  public func colorHex(_ slot: TerminalColorSlot) -> String {
    if !customConfig.isEmpty {
      for line in customConfig.split(whereSeparator: \.isNewline).reversed() {
        if let value = slot.value(on: String(line)) {
          return Self.hex(value) ?? slot.color(in: palette)
        }
      }
    }
    return slot.color(in: palette)
  }

  /// Changes just this well in the local Ghostty configuration. Pass nil to restore the preset.
  public mutating func setColorHex(_ value: String?, for slot: TerminalColorSlot) {
    let hex = value.flatMap(Self.hex)
    guard value == nil || hex != nil else { return }
    let prefix: String
    if case .ansi(let index) = slot {
      guard palette.ansi.indices.contains(index) else { return }
      prefix = "palette = \(index)="
    } else {
      prefix = "\(slot.setting) = "
    }
    let newline = customConfig.contains("\r\n") ? "\r\n" : "\n"
    var lines = customConfig.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
      .map(String.init)
    let trailingNewline = lines.last?.isEmpty == true
    if trailingNewline { lines.removeLast() }
    lines.removeAll { slot.value(on: $0) != nil }
    if let hex { lines.append(prefix + hex) }
    if trailingNewline, !customConfig.isEmpty, !lines.isEmpty { lines.append("") }
    customConfig = lines.joined(separator: newline)
  }

  private static func hex(_ text: String) -> String? {
    let digits = text.hasPrefix("#") ? text.dropFirst() : text[...]
    guard digits.utf8.count == 6, digits.allSatisfy({ $0.isASCII && $0.isHexDigit }) else {
      return nil
    }
    return "#" + digits.lowercased()
  }
}

// MARK: - TerminalPreset

/// Color schemes for the embedded terminal. Only the Ghostty profile changes the typeface.
public enum TerminalPreset: String, Hashable, Sendable, CaseIterable {
  /// The upstream iTerm2 Regular palette.
  case iTerm2
  /// The original web terminal colors.
  case omnigent
  /// Omnigent Nord, matching the dark Ghostty reference.
  case nord
  /// Ghostty's stock Nord and Nord Light themes.
  case nordClassic
  /// The complete Ghostty reference, including Monaco at 12 points.
  case ghostty
  /// Dracula.
  case dracula
  /// GitHub.
  case github
  /// Catppuccin.
  case catppuccin
  /// Gruvbox.
  case gruvbox
  /// Solarized.
  case solarized

  /// Display name in Settings.
  public var label: String {
    switch self {
    case .iTerm2: "iTerm2"
    case .omnigent: "Omnigent"
    case .nord: "Nord"
    case .nordClassic: "Nord Classic"
    case .ghostty: "Ghostty · Monaco 12"
    case .dracula: "Dracula"
    case .github: "GitHub"
    case .catppuccin: "Catppuccin"
    case .gruvbox: "Gruvbox"
    case .solarized: "Solarized"
    }
  }

  func palette(for scheme: TerminalColorScheme) -> TerminalPalette {
    let dark = scheme == .dark
    switch self {
    case .iTerm2: return dark ? .dark : .light
    case .omnigent: return dark ? .omnigentDark : .omnigentLight
    case .nord, .ghostty: return .ghostty
    case .nordClassic: return dark ? .nord : .nordLight
    case .dracula: return dark ? .dracula : .draculaLight
    case .github: return dark ? .github : .githubLight
    case .catppuccin: return dark ? .catppuccin : .catppuccinLight
    case .gruvbox: return dark ? .gruvbox : .gruvboxLight
    case .solarized: return dark ? .solarized : .solarizedLight
    }
  }
}

extension TerminalPalette {
  // iTerm2 plists/DefaultBookmark.plist uses the same sixteen sRGB colors in both modes.
  private static let iTermANSI = [
    "#14191e", "#b43c2a", "#00c200", "#c7c400", "#2744c7", "#c040be", "#00c5c7", "#c7c7c7",
    "#686868", "#dd7975", "#58e790", "#ece100", "#a7abf2", "#e17ee1", "#60fdff", "#ffffff",
  ]

  /// iTerm2 dark.
  public static let dark = Self(
    background: "#15191f", foreground: "#dcdcdc", cursor: "#ffffff", selection: "#b3d7ff",
    ansi: iTermANSI, cursorText: "#000000", selectionText: "#000000", bold: "#ffffff")

  /// iTerm2 light.
  public static let light = Self(
    background: "#fafafa", foreground: "#101010", cursor: "#000000", selection: "#b3d7ff",
    ansi: iTermANSI, cursorText: "#ffffff", selectionText: "#000000", bold: "#101010")

  // The reference is a modified Solarized palette using Display P3.
  fileprivate static let ghostty = Self(
    background: "#002b36", foreground: "#829496", cursor: "#829496", selection: "#003642",
    ansi: [
      "#003642", "#e12f33", "#859a09", "#b88a0d", "#038ad1", "#d73183", "#15a198", "#efe8d5",
      "#002b36", "#cf4a1d", "#576e75", "#647b83", "#829496", "#696fc3", "#92a1a1", "#fef6e3",
    ], bold: "bright")

  fileprivate static let nord = Self(
    background: "#2e3440", foreground: "#d8dee9", cursor: "#eceff4", selection: "#eceff4",
    ansi: [
      "#3b4252", "#bf616a", "#a3be8c", "#ebcb8b", "#81a1c1", "#b48ead", "#88c0d0", "#e5e9f0",
      "#596377", "#bf616a", "#a3be8c", "#ebcb8b", "#81a1c1", "#b48ead", "#8fbcbb", "#eceff4",
    ], cursorText: "#282828", selectionText: "#4c566a")

  fileprivate static let nordLight = Self(
    background: "#e5e9f0", foreground: "#414858", cursor: "#7bb3c3", selection: "#d8dee9",
    ansi: [
      "#3b4252", "#bf616a", "#96b17f", "#c5a565", "#81a1c1", "#b48ead", "#7bb3c3", "#a5abb6",
      "#4c566a", "#bf616a", "#96b17f", "#c5a565", "#81a1c1", "#b48ead", "#82afae", "#eceff4",
    ], cursorText: "#3b4252", selectionText: "#4c556a")

  // Match OmnigentUIComponents' CLI canvases and text, with Ghostty's ANSI ramps.
  fileprivate static let dracula = Self(
    background: "#282a36", foreground: "#d7d8dc", cursor: "#f8f8f2", selection: "#44475a",
    ansi: [
      "#21222c", "#ff5555", "#50fa7b", "#f1fa8c", "#bd93f9", "#ff79c6", "#8be9fd", "#f8f8f2",
      "#6272a4", "#ff6e6e", "#69ff94", "#ffffa5", "#d6acff", "#ff92df", "#a4ffff", "#ffffff",
    ], selectionText: "#ffffff")

  fileprivate static let draculaLight = Self(
    background: "#f7f5fd", foreground: "#2a2734", cursor: "#7c3aed", selection: "#e7dcff",
    ansi: [
      "#2a2734", "#cb3a2a", "#14710a", "#846e15", "#7c3aed", "#a3144d", "#036a96", "#d7d8dc",
      "#6c664b", "#ff5555", "#248d1c", "#a34d14", "#644ac9", "#d44180", "#0d759e", "#ffffff",
    ])

  fileprivate static let github = Self(
    background: "#0d1117", foreground: "#c9d1d9", cursor: "#58a6ff", selection: "#3b5070",
    ansi: [
      "#484f58", "#ff7b72", "#3fb950", "#d29922", "#58a6ff", "#bc8cff", "#39c5cf", "#b1bac4",
      "#6e7681", "#ffa198", "#56d364", "#e3b341", "#79c0ff", "#d2a8ff", "#56d4dd", "#ffffff",
    ], selectionText: "#ffffff")

  fileprivate static let githubLight = Self(
    background: "#f6f8fa", foreground: "#1f2328", cursor: "#0969da", selection: "#b6d7ff",
    ansi: [
      "#24292f", "#cf222e", "#116329", "#4d2d00", "#0969da", "#8250df", "#1b7c83", "#6e7781",
      "#57606a", "#a40e26", "#1a7f37", "#633c01", "#218bff", "#a475f9", "#3192aa", "#8c959f",
    ])

  fileprivate static let catppuccin = Self(
    background: "#1e1e2e", foreground: "#bac2de", cursor: "#f5e0dc", selection: "#f5e0dc",
    ansi: [
      "#45475a", "#f38ba8", "#a6e3a1", "#f9e2af", "#89b4fa", "#f5c2e7", "#94e2d5", "#bac2de",
      "#585b70", "#f7aec2", "#c2ecbf", "#fcd682", "#aeccfc", "#f398da", "#b1eae1", "#a6adc8",
    ], selectionText: "#1e1e2e")

  fileprivate static let catppuccinLight = Self(
    background: "#eff1f5", foreground: "#4c4f69", cursor: "#dc8a78", selection: "#dc8a78",
    ansi: [
      "#bcc0cc", "#d20f39", "#40a02b", "#df8e1d", "#1e66f5", "#ea76cb", "#179299", "#5c5f77",
      "#acb0be", "#e7103f", "#46b02f", "#e49931", "#3878f6", "#ef95d7", "#19a1a8", "#6c6f85",
    ], selectionText: "#eff1f5")

  fileprivate static let gruvbox = Self(
    background: "#282828", foreground: "#d5c4a1", cursor: "#ebdbb2", selection: "#665c54",
    ansi: [
      "#282828", "#cc241d", "#98971a", "#d79921", "#458588", "#b16286", "#689d6a", "#a89984",
      "#928374", "#fb4934", "#b8bb26", "#fabd2f", "#83a598", "#d3869b", "#8ec07c", "#ebdbb2",
    ], selectionText: "#ebdbb2")

  fileprivate static let gruvboxLight = Self(
    background: "#fbf1c7", foreground: "#3c3836", cursor: "#3c3836", selection: "#3c3836",
    ansi: [
      "#fbf1c7", "#cc241d", "#98971a", "#d79921", "#458588", "#b16286", "#689d6a", "#7c6f64",
      "#928374", "#9d0006", "#79740e", "#b57614", "#076678", "#8f3f71", "#427b58", "#3c3836",
    ], selectionText: "#fbf1c7")

  fileprivate static let solarized = Self(
    background: "#002b36", foreground: "#839496", cursor: "#839496", selection: "#073642",
    ansi: [
      "#073642", "#dc322f", "#859900", "#b58900", "#268bd2", "#d33682", "#2aa198", "#eee8d5",
      "#335e69", "#cb4b16", "#586e75", "#657b83", "#839496", "#6c71c4", "#93a1a1", "#fdf6e3",
    ], cursorText: "#073642", selectionText: "#93a1a1")

  fileprivate static let solarizedLight = Self(
    background: "#fdf6e3", foreground: "#586e75", cursor: "#657b83", selection: "#eee8d5",
    ansi: [
      "#073642", "#dc322f", "#859900", "#b58900", "#268bd2", "#d33682", "#2aa198", "#bbb5a2",
      "#002b36", "#cb4b16", "#586e75", "#657b83", "#839496", "#6c71c4", "#93a1a1", "#fdf6e3",
    ], cursorText: "#eee8d5")
}
