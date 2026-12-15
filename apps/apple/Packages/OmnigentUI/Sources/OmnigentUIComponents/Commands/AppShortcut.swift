#if os(macOS)
  public import AppKit
  /// Event flags used by AppKit for menu key equivalents.
  public typealias ShortcutModifiers = NSEvent.ModifierFlags
#else
  public import UIKit
  /// Modifier flags used by UIKit keyboard commands.
  public typealias ShortcutModifiers = UIKeyModifierFlags

  extension UIKeyModifierFlags {
    /// The Option key, named Alt on some keyboards.
    public static var option: Self { .alternate }
  }
#endif

/// Result returned by a native responder before falling back to system editing.
nonisolated public enum ShortcutResult: Sendable {
  case handled, ignored
}

/// Shared direction passed by the platform accessibility actions.
nonisolated enum AdjustmentStep { case increment, decrement }

/// A physical navigation key or a printable menu key.
nonisolated public struct ShortcutKey: Hashable, Sendable,
  ExpressibleByExtendedGraphemeClusterLiteral
{
  /// The character or special key represented by this value.
  public let character: Character
  /// Creates a shortcut key from a single character.
  public init(_ character: Character) { self.character = character }
  /// Accepts a single grapheme as a shortcut key literal.
  public init(extendedGraphemeClusterLiteral value: Character) { self.init(value) }

  /// Return, represented by a carriage return.
  public static let `return`: Self = "\r"
  /// The Tab key.
  public static let tab: Self = "\t"
  /// The Escape key.
  public static let escape: Self = "\u{1b}"
  /// The space bar.
  public static let space: Self = " "
  /// The backward Delete key.
  public static let delete: Self = "\u{7f}"
  /// The Up Arrow key.
  public static let upArrow: Self = "\u{f700}"
  /// The Down Arrow key.
  public static let downArrow: Self = "\u{f701}"
  /// The Left Arrow key.
  public static let leftArrow: Self = "\u{f702}"
  /// The Right Arrow key.
  public static let rightArrow: Self = "\u{f703}"

  /// Input string for NSMenuItem or UIKeyCommand.
  @MainActor public var input: String {
    #if os(iOS)
      switch self {
      case .upArrow: return UIKeyCommand.inputUpArrow
      case .downArrow: return UIKeyCommand.inputDownArrow
      case .leftArrow: return UIKeyCommand.inputLeftArrow
      case .rightArrow: return UIKeyCommand.inputRightArrow
      case .escape: return UIKeyCommand.inputEscape
      case .delete: return UIKeyCommand.inputDelete
      default: break
      }
    #endif
    return String(character)
  }
}

/// The same chord drives validation, displayed shortcut hints and the system menu.
nonisolated public struct AppShortcut: Hashable, Sendable {
  /// The printable or navigation key that triggers the command.
  public let key: ShortcutKey
  /// Modifier keys that must be held with the shortcut key.
  public let modifiers: ShortcutModifiers

  /// Creates a shortcut with Command as the default modifier.
  public init(_ key: ShortcutKey, modifiers: ShortcutModifiers = .command) {
    self.key = key
    self.modifiers = modifiers
  }

  /// Includes the key and the platform's modifier bit mask.
  public func hash(into hasher: inout Hasher) {
    hasher.combine(key)
    hasher.combine(modifiers.rawValue)
  }

  #if os(macOS)
    /// Assigns the key equivalent and modifiers to a menu item.
    @MainActor public func apply(to item: NSMenuItem) {
      item.keyEquivalent = key.input
      item.keyEquivalentModifierMask = modifiers
    }
  #else
    /// Builds a keyboard command delivered through the responder chain.
    @MainActor public func command(_ title: String, action: Selector) -> UIKeyCommand {
      UIKeyCommand(title: title, action: action, input: key.input, modifierFlags: modifiers)
    }
  #endif
}
