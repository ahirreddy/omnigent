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
