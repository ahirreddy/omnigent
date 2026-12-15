public import Foundation
import Observation

#if os(macOS)
  public import AppKit
  /// The view a shared component inserts in its platform's control hierarchy.
  public typealias NativeView = NSView
  /// The controller that presents a shared component.
  public typealias NativeViewController = NSViewController
  /// The system color used to draw text and backgrounds.
  public typealias NativeColor = NSColor
  /// The current typeface for a native text control.
  public typealias NativeFont = NSFont
  /// An image suitable for a platform image view.
  public typealias NativeImage = NSImage
#else
  public import UIKit
  /// The view a shared component inserts in its platform's control hierarchy.
  public typealias NativeView = UIView
  /// The controller that presents a shared component.
  public typealias NativeViewController = UIViewController
  /// The system color used to draw text and backgrounds.
  public typealias NativeColor = UIColor
  /// The current typeface for a native text control.
  public typealias NativeFont = UIFont
  /// An image suitable for a platform image view.
  public typealias NativeImage = UIImage
#endif

/// A connection between a native control and its owner's state.
@MainActor @propertyWrapper @dynamicMemberLookup
public struct NativeValue<Value> {
  private let read: () -> Value
  private let write: (Value) -> Void

  /// Reads the latest value on refresh and writes changes from the control's action.
  public init(get: @escaping @MainActor () -> Value, set: @escaping @MainActor (Value) -> Void) {
    read = get
    write = set
  }

  /// The owner's current value.
  public var value: Value {
    get { read() }
    nonmutating set { write(newValue) }
  }

  /// Access through a stored control property.
  public var wrappedValue: Value {
    get { value }
    nonmutating set { value = newValue }
  }

  /// Passes the same connection to a child editor.
  public var projectedValue: Self { self }

  /// Allows child editors to update one field of the owning form.
  public subscript<Field>(dynamicMember path: WritableKeyPath<Value, Field>) -> NativeValue<Field> {
    field(path)
  }

  /// A read-only value for control previews and disabled fields.
  public static func constant(_ value: Value) -> Self { Self(get: { value }, set: { _ in }) }

  /// Connects a subfield while preserving changes made to the rest of the record.
  public func field<Field>(_ path: WritableKeyPath<Value, Field>) -> NativeValue<Field> {
    NativeValue<Field>(get: { value[keyPath: path] }, set: { value[keyPath: path] = $0 })
  }
}

@MainActor @Observable
private final class LocalControlValue<Value> {
  var value: Value
  init(_ value: Value) { self.value = value }
}

extension NativeValue {
  /// Shared, observable storage for an edit or selection local to a group of controls.
  public static func local(_ initial: Value) -> Self {
    let storage = LocalControlValue(initial)
    return Self(get: { storage.value }, set: { storage.value = $0 })
  }
}

/// A typed option supplied by a parent when it configures native controls.
@MainActor
public protocol NativeContextKey {
  associatedtype Value
  /// Used for standalone views.
  static var defaultValue: Value { get }
}

/// Appearance and actions resolved for a particular window or subtree.
@MainActor
public struct NativeViewContext {
  private var options: [ObjectIdentifier: Any] = [:]

  /// The root view of this window or presentation. Never retains the hierarchy.
  public weak var presentationAnchor: NativeView?

  /// Closes the innermost presentation, when there is one.
  public var dismiss: @MainActor () -> Void = {}

  /// Whether the parent allows interaction.
  public var isEnabled = true
  #if os(macOS)
    /// AppKit control sizing for compact toolbars and settings panels.
    public var controlSize: NSControl.ControlSize = .regular
  #endif
  /// Whether to use the dark palette for custom drawing.
  public var isDark = false
  /// Pixels per point on the containing display.
  public var displayScale: CGFloat = 1
  /// Whether inline controls are arranged from right to left.
  public var isRightToLeft = false
  /// Locale for date, count and label formatting.
  public var locale = Locale.autoupdatingCurrent
  /// Contrast of the current drawing surface.
  public var colorSchemeContrast: InterfaceContrast = .standard
  /// The category used by controls that support Dynamic Type.
  public var dynamicTypeSize: InterfaceTextSize = .large
  /// Preferred text weight.
  public var legibilityWeight: InterfaceTextWeight?
  /// Respect the system's request for reduced animation.
  public var accessibilityReduceMotion = false
  /// Whether controls should use opaque backgrounds.
  public var accessibilityReduceTransparency = false
  /// Whether to expose the full accessible history.
  public var accessibilityVoiceOverEnabled = false
  /// Whether Switch Control is navigating this window.
  public var accessibilitySwitchControlEnabled = false
  /// Whether the control's window currently accepts input.
  public var windowIsActive = true
  /// Whether to show the active appearance while another window is key.
  public var appearsActive = true
  /// The control that should receive focus after a Settings search.
  public var requestedSettingsRow: SettingsRowRequest?
  /// The control currently highlighted in Settings.
  public var markedSettingsRow: SettingsRowRequest?
  /// Reports the first mounted matching control.
  public var foundSettingsRow: NativeValue<SettingsRowRequest?>?
  #if os(macOS)
    /// The fill for the selected Settings search result.
    public var settingsMarkColor = NSColor.controlAccentColor.withAlphaComponent(0.18)
  #else
    /// The fill for the selected Settings search result.
    public var settingsMarkColor = UIColor.tintColor.withAlphaComponent(0.18)
  #endif
  /// The URL handler for the enclosing tab.
  public var openURL: @MainActor (URL) -> Void = { url in
    #if os(macOS)
      NSWorkspace.shared.open(url)
    #else
      UIApplication.shared.open(url)
    #endif
  }

  /// Creates a standalone context or reads the traits of an attached view.
  public init(view: NativeView? = nil) {
    presentationAnchor = view
    if let view { resolveAppearance(of: view) }
  }

  /// Refreshes traits when moving between screens or changing system appearance.
  public mutating func resolveAppearance(of view: NativeView) {
    #if os(macOS)
      isDark = view.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
      displayScale =
        unsafe view.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 1
      isRightToLeft = view.userInterfaceLayoutDirection == .rightToLeft
      let workspace = NSWorkspace.shared
      colorSchemeContrast =
        workspace.accessibilityDisplayShouldIncreaseContrast ? .increased : .standard
      accessibilityReduceMotion = workspace.accessibilityDisplayShouldReduceMotion
      accessibilityReduceTransparency = workspace.accessibilityDisplayShouldReduceTransparency
      accessibilityVoiceOverEnabled = workspace.isVoiceOverEnabled
      windowIsActive = unsafe view.window?.isKeyWindow ?? true
    #else
      isDark = view.traitCollection.userInterfaceStyle == .dark
      displayScale = view.traitCollection.displayScale
      isRightToLeft = view.effectiveUserInterfaceLayoutDirection == .rightToLeft
      let traits = view.traitCollection
      colorSchemeContrast = traits.accessibilityContrast == .high ? .increased : .standard
      dynamicTypeSize = InterfaceTextSize(traits.preferredContentSizeCategory)
      legibilityWeight = traits.legibilityWeight == .bold ? .bold : .regular
      accessibilityReduceMotion = unsafe UIAccessibility.isReduceMotionEnabled
      accessibilityReduceTransparency = unsafe UIAccessibility.isReduceTransparencyEnabled
      accessibilityVoiceOverEnabled = unsafe UIAccessibility.isVoiceOverRunning
      accessibilitySwitchControlEnabled = unsafe UIAccessibility.isSwitchControlRunning
      windowIsActive = view.window?.windowScene?.activationState == .foregroundActive
    #endif
  }

  /// Returns a copy scoped to one child control.
  public func setting<Value>(_ key: WritableKeyPath<Self, Value>, _ value: Value) -> Self {
    var context = self
    context[keyPath: key] = value
    return context
  }

  /// Accesses a package-specific setting without a dependency on the owning package.
  public subscript<Key: NativeContextKey>(_ key: Key.Type) -> Key.Value {
    get { options[ObjectIdentifier(key)] as? Key.Value ?? Key.defaultValue }
    set { options[ObjectIdentifier(key)] = newValue as Any }
  }
}
