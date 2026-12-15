public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Colors and metrics shared with the Omnigent web UI.
nonisolated public enum DesignTokens {
  /// Corner radius for cards and controls.
  public static let radius: CGFloat = 8

  /// Light-mode page background.
  public static let lightBackground = NativeColor.white
  /// Light-mode primary text.
  public static let lightForeground = NativeColor(red: 0.067, green: 0.090, blue: 0.110, alpha: 1)
  /// Light-mode secondary text.
  public static let lightMutedForeground = NativeColor(
    red: 0.435, green: 0.435, blue: 0.435, alpha: 1)
  /// Light-mode hairline borders.
  public static let lightBorder = NativeColor(red: 0.910, green: 0.925, blue: 0.941, alpha: 1)

  /// Dark-mode page background.
  public static let darkBackground = NativeColor(red: 0.118, green: 0.098, blue: 0.153, alpha: 1)
  /// Dark-mode primary text.
  public static let darkForeground = NativeColor(red: 0.910, green: 0.925, blue: 0.941, alpha: 1)
  /// Dark-mode secondary text.
  public static let darkMutedForeground = NativeColor(
    red: 0.572, green: 0.643, blue: 0.702, alpha: 1)
  /// Dark-mode hairline borders.
  public static let darkBorder = NativeColor(red: 0.215, green: 0.219, blue: 0.230, alpha: 1)

  /// Page background for `scheme`.
  /// - Parameter scheme: The active color scheme.
  /// - Returns: The background color.
  public static func background(_ scheme: InterfaceScheme) -> NativeColor {
    scheme == .dark ? darkBackground : lightBackground
  }

  /// Primary text color for `scheme`.
  /// - Parameter scheme: The active color scheme.
  /// - Returns: The text color.
  public static func foreground(_ scheme: InterfaceScheme) -> NativeColor {
    scheme == .dark ? darkForeground : lightForeground
  }

  /// Secondary text color for `scheme`.
  /// - Parameter scheme: The active color scheme.
  /// - Returns: The text color.
  public static func mutedForeground(_ scheme: InterfaceScheme) -> NativeColor {
    scheme == .dark ? darkMutedForeground : lightMutedForeground
  }

  /// Border color for `scheme`.
  /// - Parameter scheme: The active color scheme.
  /// - Returns: The border color.
  public static func border(_ scheme: InterfaceScheme) -> NativeColor {
    scheme == .dark ? darkBorder : lightBorder
  }
}
