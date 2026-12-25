public import CoreGraphics

/// Modifier and button state matching CEF `cef_event_flags_t`.
nonisolated public struct InputModifiers: OptionSet, Hashable, Sendable {
  /// Raw bitmask.
  public let rawValue: UInt64
  /// Creates modifiers from CEF bits.
  public init(rawValue: UInt64) { self.rawValue = rawValue }
  /// Caps Lock.
  public static let capsLock = Self(rawValue: 1 << 0)
  /// Shift.
  public static let shift = Self(rawValue: 1 << 1)
  /// Control.
  public static let control = Self(rawValue: 1 << 2)
  /// Option.
  public static let alt = Self(rawValue: 1 << 3)
  /// Left mouse button.
  public static let leftMouse = Self(rawValue: 1 << 4)
  /// Middle mouse button.
  public static let middleMouse = Self(rawValue: 1 << 5)
  /// Right mouse button.
  public static let rightMouse = Self(rawValue: 1 << 6)
  /// Command.
  public static let command = Self(rawValue: 1 << 7)
  /// Numeric keypad.
  public static let isKeyPad = Self(rawValue: 1 << 9)
  /// Auto-repeating key.
  public static let isRepeat = Self(rawValue: 1 << 13)
}

/// Pointer event kind matching the OWL wire protocol.
nonisolated public enum PointerEventKind: UInt64, Hashable, Sendable {
  case move = 1
  case press = 2
  case release = 3
  case wheel = 4
  case leave = 5
}

/// Mouse button matching `cef_mouse_button_type_t`.
nonisolated public enum PointerButton: UInt64, Hashable, Sendable {
  case left = 0
  case middle = 1
  case right = 2
}

/// Key event kind matching `cef_key_event_type_t`.
nonisolated public enum KeyEventKind: UInt64, Hashable, Sendable {
  case rawKeyDown = 0
  case keyDown = 1
  case keyUp = 2
  case char = 3
}

/// Pointer event in view coordinates (points, top-left origin).
nonisolated public struct PointerInput: Equatable, Sendable {
  /// Event kind.
  public var kind: PointerEventKind
  /// View location in top-left coordinates.
  public var location: CGPoint
  /// Mouse button for press/release.
  public var button: PointerButton
  /// Click count for press/release.
  public var clickCount: Int
  /// Active modifiers and held buttons.
  public var modifiers: InputModifiers
  /// Horizontal scroll delta in points.
  public var deltaX: Double
  /// Vertical scroll delta in points.
  public var deltaY: Double

  /// Creates a pointer event.
  public init(
    kind: PointerEventKind, location: CGPoint, button: PointerButton = .left, clickCount: Int = 1,
    modifiers: InputModifiers = [], deltaX: Double = 0, deltaY: Double = 0
  ) {
    (
      self.kind, self.location, self.button, self.clickCount, self.modifiers, self.deltaX,
      self.deltaY
    ) = (kind, location, button, clickCount, modifiers, deltaX, deltaY)
  }
}

/// Key event formatted for CEF on macOS.
nonisolated public struct NativeKeyInput: Equatable, Sendable {
  /// Event kind.
  public var kind: KeyEventKind
  /// macOS virtual key code.
  public var nativeKeyCode: UInt16
  /// Active modifiers.
  public var modifiers: InputModifiers
  /// First produced UTF-16 unit, or inserted unit for `char`.
  public var character: UInt16
  /// First unmodified UTF-16 unit.
  public var unmodifiedCharacter: UInt16

  /// Creates a key event.
  public init(
    kind: KeyEventKind, nativeKeyCode: UInt16, modifiers: InputModifiers = [],
    character: UInt16 = 0, unmodifiedCharacter: UInt16 = 0
  ) {
    (self.kind, self.nativeKeyCode, self.modifiers, self.character, self.unmodifiedCharacter) = (
      kind, nativeKeyCode, modifiers, character, unmodifiedCharacter
    )
  }
}

/// Cursor shape requested by a web page.
nonisolated public enum PageCursor: String, Hashable, Sendable, CaseIterable {
  case pointer, hand, iBeam, crosshair, wait, help, resizeLeftRight, resizeUpDown, notAllowed, grab,
    grabbing, none
}
