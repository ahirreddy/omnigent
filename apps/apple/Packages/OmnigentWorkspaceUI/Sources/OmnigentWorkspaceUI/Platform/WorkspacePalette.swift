public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

extension WorkspaceTheme {
  /// Background of added lines.
  /// - Parameter scheme: The color scheme.
  /// - Returns: The color.
  public static func addedBackground(_ scheme: InterfaceScheme) -> NativeColor {
    scheme == .dark
      ? rgb(red: 0.16, green: 0.33, blue: 0.20).withAlphaComponent(0.55)
      : rgb(red: 0.86, green: 0.97, blue: 0.88)
  }

  /// Background of removed lines.
  /// - Parameter scheme: The color scheme.
  /// - Returns: The color.
  public static func removedBackground(_ scheme: InterfaceScheme) -> NativeColor {
    scheme == .dark
      ? rgb(red: 0.42, green: 0.16, blue: 0.18).withAlphaComponent(0.55)
      : rgb(red: 1.0, green: 0.90, blue: 0.90)
  }

  static func lineBackground(_ kind: DiffLineKind?, _ scheme: InterfaceScheme) -> NativeColor {
    switch kind {
    case .added: addedBackground(scheme)
    case .removed: removedBackground(scheme)
    case .context: .clear
    case nil: secondary.withAlphaComponent(0.06)
    }
  }

  /// The stronger tint marking the changed span of a paired line.
  /// - Parameters:
  ///   - kind: Added or removed.
  ///   - scheme: The color scheme.
  /// - Returns: The color.
  public static func spanBackground(_ kind: DiffLineKind, _ scheme: InterfaceScheme) -> NativeColor
  {
    switch kind {
    case .added: NativeColor.systemGreen.withAlphaComponent(scheme == .dark ? 0.45 : 0.30)
    case .removed: NativeColor.systemRed.withAlphaComponent(scheme == .dark ? 0.45 : 0.25)
    case .context: .clear
    }
  }

  /// Background of hunk headers.
  /// - Parameter scheme: The color scheme.
  /// - Returns: The color.
  public static func hunkBackground(_ scheme: InterfaceScheme) -> NativeColor {
    scheme == .dark
      ? rgb(red: 0.17, green: 0.20, blue: 0.30) : rgb(red: 0.93, green: 0.95, blue: 1.0)
  }

  /// Gutter background.
  /// - Parameter scheme: The color scheme.
  /// - Returns: The color.
  public static func gutterBackground(_ scheme: InterfaceScheme) -> NativeColor {
    scheme == .dark
      ? NativeColor.white.withAlphaComponent(0.03) : NativeColor.black.withAlphaComponent(0.025)
  }

  /// The badge color for each changed file.
  public static func statusColor(_ status: ChangeStatus) -> NativeColor {
    switch status {
    case .created: .systemGreen
    case .modified: .systemOrange
    case .deleted: .systemRed
    case .unknown: secondary
    }
  }

  private static var secondary: NativeColor {
    #if os(macOS)
      .secondaryLabelColor
    #else
      .secondaryLabel
    #endif
  }

  /// The highlight of a search match.
  public static func matchBackground(_ scheme: InterfaceScheme) -> NativeColor {
    NativeColor.systemYellow.withAlphaComponent(scheme == .dark ? 0.35 : 0.45)
  }

  /// The color of a syntax token.
  /// - Parameters:
  ///   - token: The token class.
  ///   - scheme: The color scheme.
  /// - Returns: The color.
  public static func tokenColor(_ token: SyntaxToken, _ scheme: InterfaceScheme) -> NativeColor {
    let (dark, light): (NativeColor, NativeColor) =
      switch token {
      case .keyword:
        (rgb(red: 0.99, green: 0.47, blue: 0.66), rgb(red: 0.61, green: 0.14, blue: 0.58))
      case .string:
        (rgb(red: 0.99, green: 0.55, blue: 0.40), rgb(red: 0.77, green: 0.10, blue: 0.09))
      case .comment:
        (rgb(red: 0.50, green: 0.55, blue: 0.60), rgb(red: 0.36, green: 0.42, blue: 0.47))
      case .number:
        (rgb(red: 0.82, green: 0.75, blue: 0.47), rgb(red: 0.11, green: 0.00, blue: 0.81))
      case .type:
        (rgb(red: 0.36, green: 0.85, blue: 1.0), rgb(red: 0.04, green: 0.31, blue: 0.47))
      }
    return scheme == .dark ? dark : light
  }

  private static func rgb(red: CGFloat, green: CGFloat, blue: CGFloat) -> NativeColor {
    NativeColor(red: red, green: green, blue: blue, alpha: 1)
  }
}
