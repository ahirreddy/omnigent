#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif
/// Platform font weight used by shared typography and SF Symbol helpers.
public typealias NativeFontWeight = NativeFont.Weight
extension NativeColor {
  /// Subtle quaternary fill for hover and badge backdrops.
  public static var quaternaryFill: NativeColor { .quaternarySystemFill }
  /// Primary text foreground color.
  public static var primaryLabel: NativeColor {
    #if os(macOS)
      .labelColor
    #else
      .label
    #endif
  }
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
  /// System accent tint color.
  public static var controlAccent: NativeColor {
    #if os(macOS)
      .controlAccentColor
    #else
      .tintColor
    #endif
  }
  /// Creates an sRGB color across AppKit and UIKit.
  public static func sRGB(red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat = 1) -> NativeColor {
    #if os(macOS)
      NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
    #else
      UIColor(red: red, green: green, blue: blue, alpha: alpha)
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
}
private final class PlainSymbolCache: @unchecked Sendable {
  static let shared = PlainSymbolCache()
  private let cache: NSCache<NSString, NativeImage> = {
    let store = NSCache<NSString, NativeImage>()
    store.countLimit = 256
    return store
  }()
  func image(named name: String) -> NativeImage? {
    let key = name as NSString
    if let cached = cache.object(forKey: key) { return cached }
    #if os(macOS)
      guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil) else { return nil }
    #else
      guard let image = UIImage(systemName: name) else { return nil }
    #endif
    cache.setObject(image, forKey: key)
    return image
  }
}
extension NativeImage {
  static func plainSymbol(_ name: String?) -> NativeImage? {
    name.flatMap { PlainSymbolCache.shared.image(named: $0) }
  }
  /// Loads an SF Symbol configured with `pointSize`, `weight`, and optional `tint`.
  public static func symbol(_ name: String, pointSize: CGFloat, weight: NativeFontWeight = .regular, tint: NativeColor? = nil) -> NativeImage? {
    #if os(macOS)
      guard let base = plainSymbol(name) else { return nil }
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
    var symbolWeight: UIImage.SymbolWeight {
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
extension NativeFont {
  /// System monospaced font at `size` and `weight`.
  public static func monospaced(size: CGFloat, weight: NativeFontWeight = .regular) -> NativeFont {
    monospacedSystemFont(ofSize: size, weight: weight)
  }
  /// System proportional font with tabular monospaced digits.
  public static func monospacedDigit(size: CGFloat, weight: NativeFontWeight = .regular) -> NativeFont {
    monospacedDigitSystemFont(ofSize: size, weight: weight)
  }
  #if os(macOS)
    /// Single-line height derived from ascender, descender, and leading metrics.
    public var lineHeight: CGFloat { ceil(ascender - descender + leading) }
  #endif
  /// Bold variant preserving family and point size when available.
  public func boldVariant() -> NativeFont {
    #if os(macOS)
      NSFont(descriptor: fontDescriptor.withSymbolicTraits(fontDescriptor.symbolicTraits.union(.bold)), size: pointSize) ?? .boldSystemFont(ofSize: pointSize)
    #else
      fontDescriptor.withSymbolicTraits(fontDescriptor.symbolicTraits.union(.traitBold)).map { UIFont(descriptor: $0, size: pointSize) } ?? .boldSystemFont(ofSize: pointSize)
    #endif
  }
}
