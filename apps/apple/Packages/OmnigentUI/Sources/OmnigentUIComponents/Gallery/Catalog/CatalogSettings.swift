import Foundation
import Observation
import OmnigentPlatform

#if os(iOS)
  import UIKit
#endif

/// Which appearances the canvas shows.
enum CatalogAppearance: String, CaseIterable, Identifiable, Sendable {
  case light
  case dark
  case both

  var id: Self { self }

  var title: String {
    switch self {
    case .light: "Light"
    case .dark: "Dark"
    case .both: "Both"
    }
  }

  var schemes: [InterfaceScheme] {
    switch self {
    case .light: [.light]
    case .dark: [.dark]
    case .both: [.light, .dark]
    }
  }
}

/// Everything that decides how one render looks. The live canvas and the snapshot exporter
/// apply the same traits.
struct CatalogTraits: Hashable {
  var theme: OmnigentTheme
  var scheme: InterfaceScheme
  var screen: CatalogScreen
  var dynamicType: CatalogTextSize = .large
  var increaseContrast = false
  var reduceTransparency = false
  var reduceMotion = false
  var rightToLeft = false

  /// A file-name-safe suffix naming the non-default traits.
  var fileSuffix: String {
    var parts = [theme.id, scheme == .dark ? "dark" : "light"]
    if dynamicType != .large { parts.append("type-\(Self.name(dynamicType))") }
    if increaseContrast { parts.append("contrast") }
    if reduceTransparency { parts.append("reduced-transparency") }
    if reduceMotion { parts.append("reduced-motion") }
    if rightToLeft { parts.append("rtl") }
    return parts.joined(separator: "-")
  }

  static func name(_ size: CatalogTextSize) -> String {
    names[size] ?? "unknown"
  }

  private static let names: [CatalogTextSize: String] = [
    .xSmall: "xs", .small: "s", .medium: "m", .large: "l", .xLarge: "xl", .xxLarge: "xxl",
    .xxxLarge: "xxxl", .accessibility1: "ax1", .accessibility2: "ax2", .accessibility3: "ax3",
    .accessibility4: "ax4", .accessibility5: "ax5",
  ]

}

enum CatalogTextSize: Int, CaseIterable, Sendable {
  case xSmall, small, medium, large, xLarge, xxLarge, xxxLarge
  case accessibility1, accessibility2, accessibility3, accessibility4, accessibility5

  var native: InterfaceTextSize {
    #if os(macOS)
      let points: [CGFloat] = [14, 15, 16, 17, 19, 21, 23, 28, 33, 40, 47, 53]
      return InterfaceTextSize(scale: points[rawValue] / 17)
    #else
      return InterfaceTextSize(category)
    #endif
  }

  #if os(iOS)
    var category: UIContentSizeCategory {
      let sizes: [UIContentSizeCategory] = [
        .extraSmall, .small, .medium, .large, .extraLarge, .extraExtraLarge, .extraExtraExtraLarge,
        .accessibilityMedium, .accessibilityLarge, .accessibilityExtraLarge,
        .accessibilityExtraExtraLarge, .accessibilityExtraExtraExtraLarge,
      ]
      return sizes[rawValue]
    }
  #endif
}

extension CatalogTraits {
  func applying(to context: NativeViewContext) -> NativeViewContext {
    var result = context
    result.omnigentTheme = theme
    result.colorScheme = scheme
    result.dynamicTypeSize = dynamicType.native
    result.colorSchemeContrast = increaseContrast ? .increased : .standard
    result.accessibilityReduceTransparency = reduceTransparency
    result.accessibilityReduceMotion = reduceMotion
    result.isRightToLeft = rightToLeft
    result.layoutWidth = screen.layoutWidth
    result.displayScale = screen.displayScale
    result.composerLayoutStyle = screen.composerStyle
    result.hingePosture = screen.hingePosture
    return result
  }
}

/// The inspector's global controls, shared by every canvas in a catalog window.
@Observable
final class CatalogSettings {
  var appearance: CatalogAppearance = .light
  var device = CatalogDevice.platformDefault
  var isLandscape = false
  var isUnfolded = false
  /// Draw iPhone, iPad and fold pages in their device frame, with the hardware's safe areas.
  var showsFrame = true
  var dynamicType: CatalogTextSize = .large
  var increaseContrast = false
  var reduceTransparency = false
  var reduceMotion = false
  var rightToLeft = false
  /// Scale whole pages down to fit the window instead of scrolling at actual size.
  var fitsPages = true
  /// Show a component's states side by side instead of one at a time.
  var showsAllStates = true
  /// The palette, in a scratch defaults suite so the gallery never changes the app's theme.
  let preferences: ThemePreferences

  init(preferences: ThemePreferences = ThemePreferences(defaults: CatalogSettings.scratchDefaults))
  {
    self.preferences = preferences
    // The catalog decides the color scheme per canvas; the stored mode must not override it.
    preferences.mode = .system
  }

  /// The scratch suite. `UserDefaults(suiteName:)` fails only for the app's own bundle id or
  /// the global domain, and this is neither.
  static var scratchDefaults: UserDefaults {
    UserDefaults(suiteName: "ai.omnigent.gallery") ?? UserDefaults()
  }

  /// The chosen device in the chosen posture.
  var screen: CatalogScreen {
    CatalogScreen(device, landscape: isLandscape, unfolded: isUnfolded)
  }

  func context(_ screen: CatalogScreen, in environment: NativeViewContext = .init())
    -> CatalogContext
  {
    CatalogContext(screen: screen, preferences: preferences, environment: environment)
  }

  func traits(_ scheme: InterfaceScheme, screen: CatalogScreen) -> CatalogTraits {
    CatalogTraits(
      theme: preferences.theme, scheme: scheme, screen: screen, dynamicType: dynamicType,
      increaseContrast: increaseContrast, reduceTransparency: reduceTransparency,
      reduceMotion: reduceMotion, rightToLeft: rightToLeft)
  }

  /// The screen a canvas uses: the chosen device when the entry supports it, else the entry's
  /// first, in the chosen posture where that device has it.
  func screen(for canvas: CatalogCanvas) -> CatalogScreen {
    let devices = canvas.devices
    let device = devices.isEmpty || devices.contains(device) ? device : devices[0]
    return CatalogScreen(device, landscape: isLandscape, unfolded: isUnfolded)
  }
}
