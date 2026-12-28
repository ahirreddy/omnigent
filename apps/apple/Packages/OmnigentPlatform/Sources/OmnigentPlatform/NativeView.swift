public import Foundation
import Observation
#if os(macOS)
  public import AppKit
  /// Platform view inserted into native control hierarchies.
  public typealias NativeView = NSView
  /// Platform view controller hosting a shared component.
  public typealias NativeViewController = NSViewController
  /// Platform color for semantic text and surface drawing.
  public typealias NativeColor = NSColor
  /// Platform font for native text controls.
  public typealias NativeFont = NSFont
  /// Platform image for native image views and menus.
  public typealias NativeImage = NSImage
  /// Platform text layout direction.
  public typealias InterfaceDirection = NSUserInterfaceLayoutDirection
#else
  public import UIKit
  /// Platform view inserted into native control hierarchies.
  public typealias NativeView = UIView
  /// Platform view controller hosting a shared component.
  public typealias NativeViewController = UIViewController
  /// Platform color for semantic text and surface drawing.
  public typealias NativeColor = UIColor
  /// Platform font for native text controls.
  public typealias NativeFont = UIFont
  /// Platform image for native image views and menus.
  public typealias NativeImage = UIImage
  /// Platform text layout direction.
  public typealias InterfaceDirection = UIUserInterfaceLayoutDirection
#endif
/// Window appearance scheme for palette selection.
public enum InterfaceScheme: String, Sendable, Hashable, CaseIterable { case light, dark }
/// System contrast preference.
public enum InterfaceContrast: Sendable, Hashable { case standard, increased }
/// Preferred text legibility weight.
public enum InterfaceTextWeight: Sendable, Hashable { case regular, bold }
/// Dynamic Type text scale across macOS and iOS.
public struct InterfaceTextSize: Sendable, Hashable, Comparable {
  #if os(iOS)
    /// Controlling window's content size category.
    public let category: UIContentSizeCategory
    /// Captures a UIKit content size category.
    public init(_ category: UIContentSizeCategory) { self.category = category }
    /// Default text size.
    public static let large = Self(.large)
    /// Whether the category is in the accessibility range.
    public var isAccessibilitySize: Bool { category.isAccessibilityCategory }
    /// Compares content size categories in scaling order.
    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.category < rhs.category }
  #else
    /// Relative scale multiplier for desktop text previews.
    public let scale: CGFloat
    /// Creates a desktop text scale, falling back to `1` for invalid values.
    public init(scale: CGFloat = 1) { self.scale = scale > 0 && scale.isFinite ? scale : 1 }
    /// Default desktop text scale.
    public static let large = Self()
    /// Whether the effective desktop text scale is in the accessibility range.
    public var isAccessibilitySize: Bool { scale >= 28.0 / 17.0 }
    /// Compares desktop text scales.
    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.scale < rhs.scale }
  #endif
}
/// Two-way binding between a native control and its owner's state.
@MainActor @propertyWrapper @dynamicMemberLookup
public struct NativeValue<Value> {
  private let read: () -> Value
  private let write: (Value) -> Void
  /// Creates a binding from getter and setter closures.
  public init(get: @escaping @MainActor () -> Value, set: @escaping @MainActor (Value) -> Void) { (read, write) = (get, set) }
  /// Current underlying value.
  public var value: Value { get { read() } nonmutating set { write(newValue) } }
  /// Wrapped value for property-wrapper usage.
  public var wrappedValue: Value { get { value } nonmutating set { value = newValue } }
  /// Projects this binding to pass to child controls.
  public var projectedValue: Self { self }
  /// Projects a child binding for a writable field.
  public subscript<Field>(dynamicMember path: WritableKeyPath<Value, Field>) -> NativeValue<Field> { field(path) }
  /// Creates a read-only constant binding.
  public static func constant(_ value: Value) -> Self { Self(get: { value }, set: { _ in }) }
  /// Creates a child binding addressing `path`.
  public func field<Field>(_ path: WritableKeyPath<Value, Field>) -> NativeValue<Field> {
    NativeValue<Field>(get: { value[keyPath: path] }, set: { value[keyPath: path] = $0 })
  }
  /// Creates an observable local binding initialized to `initial`.
  public static func local(_ initial: Value) -> Self {
    let storage = LocalControlValue(initial)
    return Self(get: { storage.value }, set: { storage.value = $0 })
  }
}
@MainActor @Observable
private final class LocalControlValue<Value> {
  var value: Value
  init(_ value: Value) { self.value = value }
}
/// Typed key stored in ``NativeViewContext``.
@MainActor
public protocol NativeContextKey {
  /// Value type stored for this key.
  associatedtype Value
  /// Fallback value returned when unset.
  static var defaultValue: Value { get }
}
/// Appearance traits, environment options, and actions resolved for a view subtree.
@MainActor
public struct NativeViewContext {
  private var options: [ObjectIdentifier: Any] = [:]
  /// Root view anchoring presentations; held weakly.
  public weak var presentationAnchor: NativeView?
  /// Dismisses the innermost active presentation, if any.
  public var dismiss: @MainActor () -> Void = {}
  /// Whether user interaction is enabled.
  public var isEnabled = true
  #if os(macOS)
    /// AppKit control sizing for compact toolbars and panels.
    public var controlSize: NSControl.ControlSize = .regular
  #endif
  /// Whether the current appearance is dark.
  public var isDark = false
  /// Display scale factor in pixels per point.
  public var displayScale: CGFloat = 1
  /// Whether layout direction is right-to-left.
  public var isRightToLeft = false
  /// Locale for formatting dates, counts, and labels.
  public var locale = Locale.autoupdatingCurrent
  /// System contrast setting.
  public var colorSchemeContrast: InterfaceContrast = .standard
  /// Dynamic Type size category or desktop scale.
  public var dynamicTypeSize: InterfaceTextSize = .large
  /// Preferred text legibility weight.
  public var legibilityWeight: InterfaceTextWeight?
  /// Whether reduced motion is enabled.
  public var accessibilityReduceMotion = false
  /// Whether reduced transparency is enabled.
  public var accessibilityReduceTransparency = false
  /// Whether VoiceOver is active.
  public var accessibilityVoiceOverEnabled = false
  /// Whether Switch Control is active.
  public var accessibilitySwitchControlEnabled = false
  /// Whether the owning window is currently active.
  public var windowIsActive = true
  /// Whether controls should render in active appearance.
  public var appearsActive = true
  /// Settings search row currently requested for focus/reveal.
  public var requestedSettingsRow: SettingsRowRequest?
  /// Settings search row currently highlighted.
  public var markedSettingsRow: SettingsRowRequest?
  /// Reports the first mounted control matching a Settings search request.
  public var foundSettingsRow: NativeValue<SettingsRowRequest?>?
  private static let defaultSettingsMarkColor = NativeColor.controlAccent.withAlphaComponent(0.18)
  /// Highlight fill color for a matched Settings search row.
  public var settingsMarkColor = Self.defaultSettingsMarkColor
  /// Handler invoked to open external URLs.
  public var openURL: @MainActor (URL) -> Void = { url in ExternalURLOpener.openImmediately(url) }
  /// Creates a standalone context or resolves traits from `view`.
  public init(view: NativeView? = nil) {
    presentationAnchor = view
    if let view { resolveAppearance(of: view) }
  }
  /// Updates traits from `view` and its current window/environment.
  public mutating func resolveAppearance(of view: NativeView) {
    (displayScale, isRightToLeft) = (view.displayScale, view.isLayoutRightToLeft)
    #if os(macOS)
      let accessibility = MacAccessibilityTraits.shared
      (isDark, colorSchemeContrast, accessibilityReduceMotion, accessibilityReduceTransparency, accessibilityVoiceOverEnabled, windowIsActive) = (
        view.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua,
        accessibility.contrast, accessibility.reduceMotion, accessibility.reduceTransparency,
        accessibility.voiceOver, unsafe view.window?.isKeyWindow ?? true)
    #else
      let traits = view.traitCollection
      (isDark, colorSchemeContrast, dynamicTypeSize, legibilityWeight) = (
        traits.userInterfaceStyle == .dark, traits.accessibilityContrast == .high ? .increased : .standard,
        InterfaceTextSize(traits.preferredContentSizeCategory), traits.legibilityWeight == .bold ? .bold : .regular)
      (accessibilityReduceMotion, accessibilityReduceTransparency, accessibilityVoiceOverEnabled, accessibilitySwitchControlEnabled, windowIsActive) = (
        unsafe UIAccessibility.isReduceMotionEnabled, unsafe UIAccessibility.isReduceTransparencyEnabled,
        unsafe UIAccessibility.isVoiceOverRunning, unsafe UIAccessibility.isSwitchControlRunning,
        view.window?.windowScene?.activationState == .foregroundActive)
    #endif
  }
  /// Returns a copy with `key` set to `value`.
  public func setting<Value>(_ key: WritableKeyPath<Self, Value>, _ value: Value) -> Self {
    var context = self
    context[keyPath: key] = value
    return context
  }
  /// Accesses a typed extension value keyed by `key`.
  public subscript<Key: NativeContextKey>(_ key: Key.Type) -> Key.Value {
    get { options[ObjectIdentifier(key)] as? Key.Value ?? Key.defaultValue }
    set { options[ObjectIdentifier(key)] = newValue as Any }
  }
  /// Light or dark color scheme derived from ``isDark``.
  public var colorScheme: InterfaceScheme { get { isDark ? .dark : .light } set { isDark = newValue == .dark } }
  /// Reading direction derived from ``isRightToLeft``.
  public var layoutDirection: InterfaceDirection { get { isRightToLeft ? .rightToLeft : .leftToRight } set { isRightToLeft = newValue == .rightToLeft } }
  /// Resolves a preferred system font for `style` and optional `weight`.
  public func font(_ style: NativeFont.TextStyle, weight: NativeFont.Weight? = nil) -> NativeFont {
    #if os(macOS)
      let preferred = NSFont.preferredFont(forTextStyle: style)
      let base = dynamicTypeSize == .large ? preferred : NSFontManager.shared.convert(preferred, toSize: preferred.pointSize * dynamicTypeSize.scale)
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
  private enum WorkspaceCommands: NativeContextKey { static let defaultValue: (@MainActor (NativeViewContext?) -> Void)? = nil }
  /// Callback publishing the selected workspace's command values.
  public var workspaceCommands: (@MainActor (Self?) -> Void)? {
    get { self[WorkspaceCommands.self] }
    set { self[WorkspaceCommands.self] = newValue }
  }
}
#if os(macOS)
  /// Window controller providing command values for the active workspace pane.
  @MainActor public protocol MacWorkspaceCommandProvider: AnyObject {
    /// Current command values published by the focused workspace pane.
    var workspaceCommandValues: NativeViewContext? { get }
  }
  extension NativeViewContext {
    /// Active key workspace context when no sheet or panel is covering the window.
    public static var activeWorkspace: NativeViewContext? {
      guard let window = NSApp?.keyWindow, window.attachedSheet == nil, window.sheetParent == nil,
        let owner = window.windowController as? any MacWorkspaceCommandProvider else { return nil }
      return owner.workspaceCommandValues
    }
  }
  /// Property wrapper reading a command value dynamically from ``NativeViewContext/activeWorkspace``.
  @propertyWrapper @MainActor public struct WindowCommandValue<Value> {
    private let key: KeyPath<NativeViewContext, Value?>
    /// Selects a command key path on ``NativeViewContext``.
    public init(_ key: KeyPath<NativeViewContext, Value?>) { self.key = key }
    /// Current value for the focused workspace pane, if available.
    public var wrappedValue: Value? { NativeViewContext.activeWorkspace?[keyPath: key] }
  }
  @MainActor
  private final class MacAccessibilityTraits {
    static let shared = MacAccessibilityTraits()
    var contrast: InterfaceContrast = .standard
    var reduceMotion = false
    var reduceTransparency = false
    var voiceOver = false
    private var voiceOverWatch: NSKeyValueObservation?
    private init() {
      refresh()
      NSWorkspace.shared.notificationCenter.addObserver(
        forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
        object: NSWorkspace.shared, queue: .main
      ) { _ in MainActor.assumeIsolated { MacAccessibilityTraits.shared.refresh() } }
      voiceOverWatch = NSWorkspace.shared.observe(\.isVoiceOverEnabled) { _, _ in
        MainActor.assumeIsolated {
          MacAccessibilityTraits.shared.voiceOver = NSWorkspace.shared.isVoiceOverEnabled
        }
      }
    }
    private func refresh() {
      let workspace = NSWorkspace.shared
      contrast = workspace.accessibilityDisplayShouldIncreaseContrast ? .increased : .standard
      reduceMotion = workspace.accessibilityDisplayShouldReduceMotion
      reduceTransparency = workspace.accessibilityDisplayShouldReduceTransparency
      voiceOver = workspace.isVoiceOverEnabled
    }
  }
#endif
