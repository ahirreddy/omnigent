public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

nonisolated extension NativeColor {
  /// A color from a 24-bit sRGB value.
  public convenience init(hex: UInt32, alpha: Double = 1) {
    #if os(macOS)
      self.init(
        srgbRed: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
        blue: Double(hex & 0xFF) / 255, alpha: alpha)
    #else
      self.init(
        red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
        blue: Double(hex & 0xFF) / 255, alpha: alpha)
    #endif
  }

  /// Platform label color, including light, dark and increased contrast variants.
  public static var primaryText: NativeColor {
    #if os(macOS)
      .labelColor
    #else
      .label
    #endif
  }

  /// Platform color for supplementary text.
  public static var secondaryText: NativeColor {
    #if os(macOS)
      .secondaryLabelColor
    #else
      .secondaryLabel
    #endif
  }

  /// Platform accent chosen in system settings.
  public static var systemAccent: NativeColor {
    #if os(macOS)
      .controlAccentColor
    #else
      .tintColor
    #endif
  }

  /// Captures a dynamic system color for fixed drawing, text layout and cache keys.
  @MainActor public func resolved(in context: NativeViewContext) -> NativeColor {
    #if os(macOS)
      let appearance: NSAppearance.Name =
        switch (context.colorScheme, context.colorSchemeContrast) {
        case (.light, .standard): .aqua
        case (.dark, .standard): .darkAqua
        case (.light, .increased): .accessibilityHighContrastAqua
        case (.dark, .increased): .accessibilityHighContrastDarkAqua
        }
      var result = self
      NSAppearance(named: appearance)?.performAsCurrentDrawingAppearance {
        result = self.usingColorSpace(.extendedSRGB) ?? self
      }
      return result
    #else
      let traits = UITraitCollection {
        $0.userInterfaceStyle = context.isDark ? .dark : .light
        $0.accessibilityContrast = context.colorSchemeContrast == .increased ? .high : .normal
      }
      return resolvedColor(with: traits)
    #endif
  }

  /// Composes an additional opacity with the palette's existing alpha channel.
  public func applyingOpacity(_ amount: Double) -> NativeColor {
    withAlphaComponent(cgColor.alpha * amount)
  }

  struct Components {
    let red: Double
    let green: Double
    let blue: Double
    let opacity: Double
  }

  var components: Components {
    #if os(macOS)
      guard let value = usingColorSpace(.sRGB) else {
        return Components(red: 0, green: 0, blue: 0, opacity: cgColor.alpha)
      }
      return Components(
        red: value.redComponent, green: value.greenComponent, blue: value.blueComponent,
        opacity: value.alphaComponent)
    #else
      var red: CGFloat = 0
      var green: CGFloat = 0
      var blue: CGFloat = 0
      var alpha: CGFloat = 0
      guard unsafe getRed(&red, green: &green, blue: &blue, alpha: &alpha) else {
        return Components(red: 0, green: 0, blue: 0, opacity: cgColor.alpha)
      }
      return Components(red: red, green: green, blue: blue, opacity: alpha)
    #endif
  }
}
