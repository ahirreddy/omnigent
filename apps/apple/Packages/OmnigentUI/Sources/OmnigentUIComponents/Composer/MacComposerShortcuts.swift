#if os(macOS)
  import AppKit
  import SwiftUI

  /// Routes the first key-down for a composer command and consumes its subsequent repeats.
  struct MacComposerShortcuts {
    private static let keys: [UInt16: KeyEquivalent] = [
      36: .return, 76: .return, 48: .tab, 51: .delete, 53: .escape,
      125: .downArrow, 126: .upArrow,
    ]
    private var handledKey: UInt16?

    mutating func handle(
      code: UInt16, flags: NSEvent.ModifierFlags, isRepeat: Bool, acceptsCommands: Bool,
      perform: (KeyEquivalent, EventModifiers) -> KeyPress.Result
    ) -> Bool {
      guard acceptsCommands else {
        handledKey = nil
        return false
      }
      if isRepeat { return handledKey == code }
      handledKey = nil
      guard let key = Self.keys[code] else { return false }
      var modifiers: EventModifiers = []
      if flags.contains(.shift) { modifiers.insert(.shift) }
      if flags.contains(.option) { modifiers.insert(.option) }
      if flags.contains(.command) { modifiers.insert(.command) }
      if flags.contains(.control) { modifiers.insert(.control) }
      guard perform(key, modifiers) == .handled else { return false }
      handledKey = code
      return true
    }
  }
#endif
