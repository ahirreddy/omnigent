#if os(macOS)
  public import AppKit
  /// Text direction used by the containing AppKit view.
  public typealias InterfaceDirection = NSUserInterfaceLayoutDirection
#else
  public import UIKit
  /// Text direction used by the containing UIKit view.
  public typealias InterfaceDirection = UIUserInterfaceLayoutDirection
#endif

/// Window appearance used for selecting a palette, including offscreen rendering.
public enum InterfaceScheme: String, Sendable, Hashable, CaseIterable {
  case light, dark
}

/// System contrast preference.
public enum InterfaceContrast: Sendable, Hashable {
  case standard, increased
}

/// The user's preference for heavier type.
public enum InterfaceTextWeight: Sendable, Hashable {
  case regular, bold
}

/// The text scale of a view. Desktop controls use preferred fonts directly.
public struct InterfaceTextSize: Sendable, Hashable, Comparable {
  #if os(iOS)
    /// The category of the controlling window, which may differ from the application's.
    public let category: UIContentSizeCategory

    /// Captures the size for reuse decisions when a cell changes its parent.
    public init(_ category: UIContentSizeCategory) { self.category = category }

    /// Default text size.
    public static let large = Self(.large)
    /// Whether the reader uses an accessibility size.
    public var isAccessibilitySize: Bool { category.isAccessibilityCategory }
    /// Compare the system text categories in scaling order.
    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.category < rhs.category }
  #else
    /// Relative size for desktop text previews.
    public let scale: CGFloat

    /// Uses the preferred desktop font size at unit scale.
    public init(scale: CGFloat = 1) { self.scale = scale > 0 && scale.isFinite ? scale : 1 }

    /// Desktop text styles track preferred fonts without a size category.
    public static let large = Self()
    /// A preview enters the accessibility range at a 28-point body size (17 at standard scale).
    public var isAccessibilitySize: Bool { scale >= 28.0 / 17.0 }
    /// Compare the effective desktop text scales.
    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.scale < rhs.scale }
  #endif
}

extension NativeViewContext {
  /// The palette variant selected for this view.
  public var colorScheme: InterfaceScheme {
    get { isDark ? .dark : .light }
    set { isDark = newValue == .dark }
  }

  /// The direction used to arrange the control's children.
  public var layoutDirection: InterfaceDirection {
    get { isRightToLeft ? .rightToLeft : .leftToRight }
    set { isRightToLeft = newValue == .rightToLeft }
  }

  /// Returns the preferred font for this control's window.
  public func font(_ style: NativeFont.TextStyle, weight: NativeFont.Weight? = nil) -> NativeFont {
    #if os(macOS)
      let preferred = NSFont.preferredFont(forTextStyle: style)
      let base =
        dynamicTypeSize == .large
        ? preferred
        : NSFontManager.shared.convert(
          preferred, toSize: preferred.pointSize * dynamicTypeSize.scale)
    #else
      let traits = UITraitCollection { traits in
        traits.preferredContentSizeCategory = dynamicTypeSize.category
        traits.legibilityWeight = legibilityWeight == .bold ? .bold : .regular
      }
      let base = UIFont.preferredFont(forTextStyle: style, compatibleWith: traits)
    #endif
    guard var weight else { return base }
    if legibilityWeight == .bold {
      switch weight {
      case .regular: weight = .semibold
      case .medium, .semibold: weight = .bold
      default: break
      }
    }
    return .systemFont(ofSize: base.pointSize, weight: weight)
  }
}
