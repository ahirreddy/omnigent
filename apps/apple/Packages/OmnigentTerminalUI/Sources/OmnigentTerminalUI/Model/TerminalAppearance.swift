import Foundation

/// The terminal's light or dark palette.
public enum TerminalColorScheme: String, Hashable, Sendable, CaseIterable {
  case light
  case dark
}

/// How much history each terminal keeps. Ghostty limits scrollback by memory, not lines.
public enum TerminalScrollback: Int, Hashable, Sendable, CaseIterable, Identifiable {
  case small = 2_000_000
  case standard = 10_000_000
  case large = 50_000_000
  /// The stable identity.
  public var id: Int { rawValue }
  /// The settings label.
  public var label: String { self == .small ? "2 MB" : (self == .standard ? "10 MB" : "50 MB") }
}

/// Font, colors and behavior for every terminal surface.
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
  /// macOS: the Option key sends Alt (Meta) instead of composing characters.
  public var optionAsAlt: Bool
  /// A blinking cursor.
  public var cursorBlink: Bool
  /// Pixel-smooth scrolling on primary screen (snaps to rows when off).
  public var smoothScrolling: Bool
  /// Applies the selected preset’s default cursor behavior.
  public init(
    fontFamily: String? = nil, fontSize: Double? = nil, colorScheme: TerminalColorScheme = .dark,
    scrollback: TerminalScrollback = .standard, optionAsAlt: Bool = true,
    smoothScrolling: Bool = true, preset: TerminalPreset = .iTerm2, customConfig: String = ""
  ) {
    self.init(
      fontFamily: fontFamily, fontSize: fontSize, colorScheme: colorScheme, scrollback: scrollback,
      optionAsAlt: optionAsAlt, cursorBlink: preset != .ghostty, smoothScrolling: smoothScrolling,
      preset: preset, customConfig: customConfig)
  }
  /// An appearance.
  public init(
    fontFamily: String? = nil, fontSize: Double? = nil, colorScheme: TerminalColorScheme = .dark,
    scrollback: TerminalScrollback = .standard, optionAsAlt: Bool = true, cursorBlink: Bool,
    smoothScrolling: Bool = true, preset: TerminalPreset = .iTerm2, customConfig: String = ""
  ) {
    self.fontFamily = fontFamily ?? (preset == .ghostty ? "Monaco" : nil)
    self.fontSize = fontSize ?? (preset == .ghostty ? 12 : 13)
    self.colorScheme = colorScheme
    self.preset = preset
    self.customConfig = customConfig
    self.scrollback = scrollback
    self.optionAsAlt = optionAsAlt
    self.cursorBlink = cursorBlink
    self.smoothScrolling = smoothScrolling
  }
  /// Switch colors without changing typography, except for the complete Ghostty profile.
  public mutating func applyPreset(_ preset: TerminalPreset) {
    self.preset = preset
    guard preset == .ghostty else { return }
    let profile = Self(preset: preset)
    fontFamily = profile.fontFamily
    fontSize = profile.fontSize
    cursorBlink = profile.cursorBlink
  }
  /// The light or dark mode reported to terminal applications.
  public var effectiveColorScheme: TerminalColorScheme {
    preset == .ghostty || preset == .nord ? .dark : colorScheme
  }
  /// The preset colors before local Ghostty overrides.
  public var palette: TerminalPalette { preset.palette(for: effectiveColorScheme) }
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
  fileprivate static func hex(
    _ lead: String, _ bright: String, _ cur: String? = nil, _ sel: String? = nil,
    bold: String? = nil
  ) -> Self {
    let cols = (lead + " " + bright).split(separator: " ").map { "#" + $0 }
    return Self(
      background: cols[0], foreground: cols[1], cursor: cols[2], selection: cols[3],
      ansi: Array(cols[4...]), cursorText: cur.map { "#" + $0 },
      selectionText: sel.map { "#" + $0 }, bold: bold.map { $0 == "bright" ? $0 : "#" + $0 })
  }
  // iTerm2 DefaultBookmark.plist uses the same 16 sRGB colors in both modes.
  private static let iTermNormal = "14191e b43c2a 00c200 c7c400 2744c7 c040be 00c5c7 c7c7c7"
  private static let iTermBright = "686868 dd7975 58e790 ece100 a7abf2 e17ee1 60fdff ffffff"
  /// iTerm2 dark.
  public static let dark = hex(
    "15191f dcdcdc ffffff b3d7ff " + iTermNormal, iTermBright, "000000", "000000", bold: "ffffff")
  /// iTerm2 light.
  public static let light = hex(
    "fafafa 101010 000000 b3d7ff " + iTermNormal, iTermBright, "ffffff", "000000", bold: "101010")
  // Modified Solarized palette using Display P3.
  fileprivate static let ghostty = hex(
    "002b36 829496 829496 003642 003642 e12f33 859a09 b88a0d 038ad1 d73183 15a198 efe8d5",
    "002b36 cf4a1d 576e75 647b83 829496 696fc3 92a1a1 fef6e3", bold: "bright")
}

/// Builds the Ghostty configuration text for an appearance.
public enum GhosttyConfigText {
  private static let fileKeys: Set<String> = ["theme", "config-file", "config-default-files"]
  private static let managedKeys: Set<String> = [
    "command", "initial-command", "input", "env", "working-directory", "shell-integration",
    "clipboard-read", "clipboard-write", "clipboard-paste-protection", "confirm-close-surface",
  ]
  /// The configuration for `appearance`.
  public static func make(_ appearance: TerminalAppearance, systemFontFamily: String?) -> String {
    base(appearance, systemFontFamily: systemFontFamily) + appearance.customConfig
  }
  static func base(_ appearance: TerminalAppearance, systemFontFamily: String?) -> String {
    let palette = appearance.palette
    var lines: [String] = []
    // Ghostty appends repeated font families as fallbacks; an explicit list takes precedence.
    let userFonts = appearance.customConfig.split(whereSeparator: \.isNewline)
      .contains { GhosttySetting(String($0))?.key == "font-family" }
    if !userFonts, let family = appearance.fontFamily ?? systemFontFamily, !family.isEmpty {
      lines.append("font-family = \(quoted(family))")
    }
    if appearance.fontSize.isFinite {
      lines.append("font-size = \(formatted(appearance.fontSize))")
    }
    lines += [
      "background = \(palette.background)", "foreground = \(palette.foreground)",
      "minimum-contrast = \(appearance.preset == .ghostty ? "1" : "4.5")",
      "cursor-color = \(palette.cursor)", "cursor-text = \(palette.cursorText)",
      "selection-background = \(palette.selection)",
      "selection-foreground = \(palette.selectionText)",
    ]
    if let bold = palette.bold { lines.append("bold-color = \(bold)") }
    lines += palette.ansi.enumerated().map { "palette = \($0)=\($1)" }
    if appearance.preset == .ghostty || appearance.preset == .nord {
      lines.append("window-colorspace = display-p3")
    }
    lines +=
      appearance.preset == .ghostty
      ? [
        "font-feature = -calt", "font-feature = -clig", "font-feature = -liga",
        "adjust-cell-height = 1", "adjust-cursor-height = 1", "cursor-style = block",
        "window-padding-x = 5", "window-padding-y = 7,1", "window-padding-balance = false",
      ]
      : ["window-padding-x = 4", "window-padding-y = 4", "window-padding-balance = false"]
    lines +=
      [
        "scrollback-limit = \(appearance.scrollback.rawValue)",
        "macos-option-as-alt = \(appearance.optionAsAlt)",
        "cursor-style-blink = \(appearance.cursorBlink)",
        "mouse-hide-while-typing = true", "copy-on-select = false", "clipboard-read = deny",
        "clipboard-write = deny", "clipboard-paste-protection = true",
        "confirm-close-surface = false", "shell-integration = none", "link-url = true",
      ] + keybindings.map { "keybind = \($0)" }
    return lines.joined(separator: "\n") + "\n"
  }
  static func validateOverrides(_ text: String) throws(GhosttyError) {
    guard !text.isEmpty else { return }
    let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
    for (index, line) in lines.enumerated() {
      let loc = "Line \(index + 1)"
      // Ghostty's LineIterator uses two of its 4096 bytes for the argument prefix.
      guard line.utf8.count <= 4094, !line.utf8.contains(0) else {
        throw .invalidConfiguration(["\(loc) is too long or contains a null character."])
      }
      guard let key = GhosttySetting(String(line))?.key else { continue }
      if fileKeys.contains(key) {
        throw .invalidConfiguration([
          "\(loc): choose a preset or paste the settings here instead of using \(key)."
        ])
      }
      if managedKeys.contains(key) {
        throw .invalidConfiguration(["\(loc): Omnigent manages \(key) for session terminals."])
      }
    }
  }
  private static let keybindings = [
    "clear", "performable:super+c=copy_to_clipboard:mixed", "super+v=paste_from_clipboard",
    "super+a=select_all", "super+f=start_search", "super+e=search_selection",
    "performable:super+g=navigate_search:next",
    "performable:super+shift+g=navigate_search:previous", "performable:escape=end_search",
    "super+equal=increase_font_size:1", "super+shift+equal=increase_font_size:1",
    "super+minus=decrease_font_size:1", "super+digit_0=reset_font_size",
    "ctrl+digit_0=reset_font_size", "super+home=scroll_to_top", "super+end=scroll_to_bottom",
    "super+page_up=scroll_page_up", "super+page_down=scroll_page_down",
    "super+arrow_left=text:\\x01", "super+arrow_right=text:\\x05", "super+backspace=text:\\x15",
    "performable:shift+arrow_left=adjust_selection:left",
    "performable:shift+arrow_right=adjust_selection:right",
    "performable:shift+arrow_up=adjust_selection:up",
    "performable:shift+arrow_down=adjust_selection:down",
    "performable:shift+page_up=adjust_selection:page_up",
    "performable:shift+page_down=adjust_selection:page_down",
    "performable:shift+home=adjust_selection:home", "performable:shift+end=adjust_selection:end",
  ]
  private static func quoted(_ value: String) -> String {
    let refused = CharacterSet.controlCharacters.union(.newlines).union(["\""])
    let kept = value.unicodeScalars.filter { !refused.contains($0) }
    return "\"\(String(String.UnicodeScalarView(kept)))\""
  }
  private static func formatted(_ value: Double) -> String {
    Int(exactly: value).map(String.init) ?? String((value * 10).rounded() / 10)
  }
}

/// A color editable in Settings. Ghostty also accepts extended ANSI slots in the text editor.
public enum TerminalColorSlot: Hashable, Sendable, CaseIterable {
  case foreground
  case background
  case cursor
  case cursorText
  case selection
  case selectionText
  case ansi(Int)
  /// Color wells in display order.
  public static let allCases: [Self] =
    [.foreground, .background, .cursor, .cursorText, .selection, .selectionText]
    + (0..<16).map { .ansi($0) }
  private struct SlotMeta {
    let label: String
    let setting: String
    let color: KeyPath<TerminalPalette, String>
  }
  private var meta: SlotMeta? {
    switch self {
    case .foreground: SlotMeta(label: "Foreground", setting: "foreground", color: \.foreground)
    case .background: SlotMeta(label: "Background", setting: "background", color: \.background)
    case .cursor: SlotMeta(label: "Cursor", setting: "cursor-color", color: \.cursor)
    case .cursorText: SlotMeta(label: "Cursor text", setting: "cursor-text", color: \.cursorText)
    case .selection:
      SlotMeta(label: "Selection", setting: "selection-background", color: \.selection)
    case .selectionText:
      SlotMeta(label: "Selected text", setting: "selection-foreground", color: \.selectionText)
    case .ansi: nil
    }
  }
  /// Display name in Settings.
  public var label: String {
    if let meta { return meta.label }
    guard case .ansi(let index) = self else { return "" }
    let names = ["Black", "Red", "Green", "Yellow", "Blue", "Magenta", "Cyan", "White"]
    guard (0..<16).contains(index) else { return "ANSI \(index)" }
    return index < 8 ? names[index] : "Bright \(names[index - 8].lowercased())"
  }
  fileprivate var setting: String { meta?.setting ?? "palette" }
  fileprivate func color(in palette: TerminalPalette) -> String {
    if let meta { return palette[keyPath: meta.color] }
    guard case .ansi(let idx) = self, palette.ansi.indices.contains(idx) else {
      return palette.foreground
    }
    return palette.ansi[idx]
  }
  fileprivate func value(on line: String) -> String? {
    guard let assignment = GhosttySetting(line), assignment.key == setting else { return nil }
    guard case .ansi(let index) = self else { return assignment.value }
    guard let entry = GhosttySetting(assignment.value), Int(entry.key) == index else { return nil }
    return entry.value
  }
}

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
    value =
      raw.count >= 2 && raw.first == "\"" && raw.last == "\""
      ? String(raw.dropFirst().dropLast()) : raw
  }
}

extension TerminalAppearance {
  /// Returns a hex override or the preset's color for this well.
  public func colorHex(_ slot: TerminalColorSlot) -> String {
    let found = customConfig.split(whereSeparator: \.isNewline).reversed().lazy
      .compactMap { slot.value(on: String($0)) }.first
    return found.flatMap(Self.hex) ?? slot.color(in: palette)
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
    let trailing = lines.last?.isEmpty == true
    if trailing { lines.removeLast() }
    lines.removeAll { slot.value(on: $0) != nil }
    if let hex { lines.append(prefix + hex) }
    if trailing, !customConfig.isEmpty, !lines.isEmpty { lines.append("") }
    customConfig = lines.joined(separator: newline)
  }
  private static func hex(_ text: String) -> String? {
    let digits = text.hasPrefix("#") ? text.dropFirst() : text[...]
    let valid = digits.utf8.count == 6 && digits.allSatisfy { $0.isASCII && $0.isHexDigit }
    return valid ? "#" + digits.lowercased() : nil
  }
}

/// Color schemes for the embedded terminal. Only the Ghostty profile changes the typeface.
public enum TerminalPreset: String, Hashable, Sendable, CaseIterable {
  case iTerm2
  case omnigent
  case nord
  case nordClassic
  case ghostty
  case dracula
  case github
  case catppuccin
  case gruvbox
  case solarized
  private static let customLabels: [Self: String] = [
    .iTerm2: "iTerm2", .nordClassic: "Nord Classic", .ghostty: "Ghostty · Monaco 12",
    .github: "GitHub",
  ]
  /// Display name in Settings.
  public var label: String { Self.customLabels[self] ?? rawValue.capitalized }
  private static let paletteRows = """
    omnigent 0a0a0a e4e4e7 22d3ee 0f3a42 09090b ef4444 22c55e eab308 3b82f6 a855f7 06b6d4 e4e4e7
    d 71717a f87171 4ade80 facc15 60a5fa c084fc 22d3ee fafafa
    omnigent ffffff 18181b 0891b2 cde9f0 18181b dc2626 16a34a ca8a04 2563eb 9333ea 0891b2 3f3f46
    l e4e4e7 ef4444 22c55e eab308 3b82f6 a855f7 06b6d4 18181b
    nordClassic 2e3440 d8dee9 eceff4 eceff4 3b4252 bf616a a3be8c ebcb8b 81a1c1 b48ead 88c0d0 e5e9f0
    d 596377 bf616a a3be8c ebcb8b 81a1c1 b48ead 8fbcbb eceff4 c=282828 s=4c566a
    nordClassic e5e9f0 414858 7bb3c3 d8dee9 3b4252 bf616a 96b17f c5a565 81a1c1 b48ead 7bb3c3 a5abb6
    l 4c566a bf616a 96b17f c5a565 81a1c1 b48ead 82afae eceff4 c=3b4252 s=4c556a
    dracula 282a36 d7d8dc f8f8f2 44475a 21222c ff5555 50fa7b f1fa8c bd93f9 ff79c6 8be9fd f8f8f2
    d 6272a4 ff6e6e 69ff94 ffffa5 d6acff ff92df a4ffff ffffff s=ffffff
    dracula f7f5fd 2a2734 7c3aed e7dcff 2a2734 cb3a2a 14710a 846e15 7c3aed a3144d 036a96 d7d8dc
    l 6c664b ff5555 248d1c a34d14 644ac9 d44180 0d759e ffffff
    github 0d1117 c9d1d9 58a6ff 3b5070 484f58 ff7b72 3fb950 d29922 58a6ff bc8cff 39c5cf b1bac4
    d 6e7681 ffa198 56d364 e3b341 79c0ff d2a8ff 56d4dd ffffff s=ffffff
    github f6f8fa 1f2328 0969da b6d7ff 24292f cf222e 116329 4d2d00 0969da 8250df 1b7c83 6e7781
    l 57606a a40e26 1a7f37 633c01 218bff a475f9 3192aa 8c959f
    catppuccin 1e1e2e bac2de f5e0dc f5e0dc 45475a f38ba8 a6e3a1 f9e2af 89b4fa f5c2e7 94e2d5 bac2de
    d 585b70 f7aec2 c2ecbf fcd682 aeccfc f398da b1eae1 a6adc8 s=1e1e2e
    catppuccin eff1f5 4c4f69 dc8a78 dc8a78 bcc0cc d20f39 40a02b df8e1d 1e66f5 ea76cb 179299 5c5f77
    l acb0be e7103f 46b02f e49931 3878f6 ef95d7 19a1a8 6c6f85 s=eff1f5
    gruvbox 282828 d5c4a1 ebdbb2 665c54 282828 cc241d 98971a d79921 458588 b16286 689d6a a89984
    d 928374 fb4934 b8bb26 fabd2f 83a598 d3869b 8ec07c ebdbb2 s=ebdbb2
    gruvbox fbf1c7 3c3836 3c3836 3c3836 fbf1c7 cc241d 98971a d79921 458588 b16286 689d6a 7c6f64
    l 928374 9d0006 79740e b57614 076678 8f3f71 427b58 3c3836 s=fbf1c7
    solarized 002b36 839496 839496 073642 073642 dc322f 859900 b58900 268bd2 d33682 2aa198 eee8d5
    d 335e69 cb4b16 586e75 657b83 839496 6c71c4 93a1a1 fdf6e3 c=073642 s=93a1a1
    solarized fdf6e3 586e75 657b83 eee8d5 073642 dc322f 859900 b58900 268bd2 d33682 2aa198 bbb5a2
    l 002b36 cb4b16 586e75 657b83 839496 6c71c4 93a1a1 fdf6e3 c=eee8d5
    """
  private static let paletteTable: [String: TerminalPalette] = {
    let rows = paletteRows.split(separator: "\n")
    return stride(from: 0, to: rows.count, by: 2).reduce(into: [:]) { out, idx in
      let head = rows[idx].split(separator: " ")
      let tail = rows[idx + 1].split(separator: " ")
      let cur = tail.first { $0.hasPrefix("c=") }.map { String($0.dropFirst(2)) }
      let sel = tail.first { $0.hasPrefix("s=") }.map { String($0.dropFirst(2)) }
      out["\(head[0])-\(tail[0])"] = .hex(
        head.dropFirst().joined(separator: " "),
        tail.dropFirst().prefix(8).joined(separator: " "), cur, sel)
    }
  }()
  func palette(for scheme: TerminalColorScheme) -> TerminalPalette {
    if self == .nord || self == .ghostty { return .ghostty }
    if self == .iTerm2 { return scheme == .dark ? .dark : .light }
    return Self.paletteTable["\(rawValue)-\(scheme == .dark ? "d" : "l")"] ?? .dark
  }
}
