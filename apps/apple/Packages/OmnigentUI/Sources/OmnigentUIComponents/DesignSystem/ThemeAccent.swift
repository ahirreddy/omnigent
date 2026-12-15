public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

nonisolated extension OmnigentTheme {
  /// The system's accent: the Mac's accent color, or iOS's tint.
  public static var systemAccent: NativeColor {
    .systemAccent
  }

  /// This theme with the system's accent in place of its own, for Use system accent: the
  /// primary action, control tint, selection and selected rows follow it. "Needs you", links
  /// and the canvas keep the theme's colors.
  /// - Returns: The theme with the system accent.
  public func withSystemAccent() -> Self {
    var theme = self
    theme.light.accent = Self.systemAccent
    theme.light.selection = Self.systemAccent.applyingOpacity(0.12)
    theme.dark.accent = Self.systemAccent
    theme.dark.selection = Self.systemAccent.applyingOpacity(0.18)
    return theme
  }
}

extension NativeViewContext {
  /// The current window's control tint.
  public var controlAccent: NativeColor { ThemeColor.controlTint.resolve(in: self) }

  /// Applies the stored palette and appearance after resolving the window's system traits.
  public mutating func apply(_ preferences: ThemePreferences) {
    omnigentTheme =
      preferences.usesSystemAccent ? preferences.theme.withSystemAccent() : preferences.theme
    if let scheme = preferences.mode.colorScheme { colorScheme = scheme }
  }
}
