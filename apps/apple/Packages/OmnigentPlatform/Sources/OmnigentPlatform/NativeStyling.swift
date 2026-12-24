#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Platform font weight used by shared typography and SF Symbol helpers.
public typealias NativeFontWeight = NativeFont.Weight

// MARK: - NativeColor Semantic Tokens

extension NativeColor {
  /// Primary text foreground color.
  public static var primaryLabel: NativeColor {
    #if os(macOS)
      .labelColor
    #else
      .label
    #endif
  }

  #if os(macOS)
    /// Secondary text foreground color.
    public static var secondaryLabel: NativeColor { .secondaryLabelColor }
    /// Tertiary text foreground color.
    public static var tertiaryLabel: NativeColor { .tertiaryLabelColor }
    /// Hairline divider and rule color.
    public static var separator: NativeColor { .separatorColor }
  #endif

  /// Elevated control or card surface fill color.
  public static var surfaceFill: NativeColor {
    #if os(macOS)
      .controlBackgroundColor
    #else
      .secondarySystemBackground
    #endif
  }

  /// Primary window or canvas background color.
  public static var windowBackground: NativeColor {
    #if os(macOS)
      .windowBackgroundColor
    #else
      .systemBackground
    #endif
  }

  /// Grouped settings row surface fill color.
  public static var groupedSurfaceFill: NativeColor {
    #if os(macOS)
      .controlBackgroundColor
    #else
      .secondarySystemGroupedBackground
    #endif
  }

  /// Creates a color in the sRGB color space across AppKit and UIKit.
  public static func sRGB(
    red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat = 1
  ) -> NativeColor {
    #if os(macOS)
      NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
    #else
      UIColor(red: red, green: green, blue: blue, alpha: alpha)
    #endif
  }

  /// Subtle quaternary fill for hover and badge backdrops.
  public static var quaternaryFill: NativeColor { .quaternarySystemFill }

  /// System accent tint color.
  public static var controlAccent: NativeColor {
    #if os(macOS)
      .controlAccentColor
    #else
      .tintColor
    #endif
  }
}

// MARK: - NativeImage Symbols

extension NativeImage {
  /// Loads an SF Symbol configured at `pointSize`, `weight`, and optional monochrome `tint`.
  public static func symbol(
    _ name: String, pointSize: CGFloat, weight: NativeFontWeight = .regular,
    tint: NativeColor? = nil
  ) -> NativeImage? {
    #if os(macOS)
      guard let base = NSImage(systemSymbolName: name, accessibilityDescription: nil) else {
        return nil
      }
      var config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
      if let tint { config = config.applying(.init(paletteColors: [tint])) }
      return base.withSymbolConfiguration(config) ?? base
    #else
      let config = UIImage.SymbolConfiguration(pointSize: pointSize, weight: weight.symbolWeight)
      guard let image = UIImage(systemName: name, withConfiguration: config) else { return nil }
      return tint.map { image.withTintColor($0, renderingMode: .alwaysOriginal) } ?? image
    #endif
  }
}

#if os(iOS)
  extension UIFont.Weight {
    fileprivate var symbolWeight: UIImage.SymbolWeight {
      switch self {
      case .ultraLight: .ultraLight
      case .thin: .thin
      case .light: .light
      case .regular: .regular
      case .medium: .medium
      case .semibold: .semibold
      case .bold: .bold
      case .heavy: .heavy
      case .black: .black
      default: .regular
      }
    }
  }
#endif

// MARK: - NativeFont Helpers

extension NativeFont {
  /// System monospaced font at `size` and `weight`.
  public static func monospaced(size: CGFloat, weight: NativeFontWeight = .regular) -> NativeFont {
    monospacedSystemFont(ofSize: size, weight: weight)
  }

  /// System proportional font with tabular monospaced digits at `size` and `weight`.
  public static func monospacedDigit(
    size: CGFloat, weight: NativeFontWeight = .regular
  ) -> NativeFont {
    monospacedDigitSystemFont(ofSize: size, weight: weight)
  }

  #if os(macOS)
    /// Single-line height derived from the font's ascender, descender, and leading metrics.
    public var lineHeight: CGFloat { ceil(ascender - descender + leading) }
  #endif

  /// Returns a bold variant of this font, preserving its family and point size when possible.
  public func boldVariant() -> NativeFont {
    #if os(macOS)
      let descriptor = fontDescriptor.withSymbolicTraits(fontDescriptor.symbolicTraits.union(.bold))
      return NSFont(descriptor: descriptor, size: pointSize) ?? .boldSystemFont(ofSize: pointSize)
    #else
      guard
        let descriptor = fontDescriptor.withSymbolicTraits(
          fontDescriptor.symbolicTraits.union(.traitBold))
      else { return .boldSystemFont(ofSize: pointSize) }
      return UIFont(descriptor: descriptor, size: pointSize)
    #endif
  }
}
