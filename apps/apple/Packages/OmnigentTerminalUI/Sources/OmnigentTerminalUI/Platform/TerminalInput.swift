import Foundation
import OmnigentGhosttyKit

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Keys the on-screen accessory row and commands send through Ghostty's key encoder.
public enum TerminalKey: String, CaseIterable, Sendable, Identifiable {
  case escape, tab, enter, backspace, delete
  case arrowUp, arrowDown, arrowLeft, arrowRight
  case home, end, pageUp, pageDown
  case character

  /// The stable identity.
  public var id: String { rawValue }

  /// The macOS virtual keycode, which libghostty uses as the native keycode on macOS and iOS.
  var macKeyCode: UInt32 {
    switch self {
    case .escape: 0x35
    case .tab: 0x30
    case .enter: 0x24
    case .backspace: 0x33
    case .delete: 0x75
    case .arrowUp: 0x7E
    case .arrowDown: 0x7D
    case .arrowLeft: 0x7B
    case .arrowRight: 0x7C
    case .home: 0x73
    case .end: 0x77
    case .pageUp: 0x74
    case .pageDown: 0x79
    case .character: 0
    }
  }

  var unshiftedCodepoint: UInt32 {
    switch self {
    case .escape: 0x1B
    case .tab: 0x09
    case .enter: 0x0D
    case .backspace: 0x7F
    default: 0
    }
  }
}

/// Modifier keys.
public struct TerminalModifiers: OptionSet, Hashable, Sendable {
  /// The raw bits.
  public let rawValue: UInt32
  /// See the protocol requirement.
  public init(rawValue: UInt32) { self.rawValue = rawValue }

  /// Shift.
  public static let shift = Self(rawValue: 1 << 0)
  /// Control.
  public static let control = Self(rawValue: 1 << 1)
  /// Option / Alt.
  public static let option = Self(rawValue: 1 << 2)
  /// Command / Super.
  public static let command = Self(rawValue: 1 << 3)

  var ghostty: ghostty_input_mods_e {
    ghostty_input_mods_e(rawValue: rawValue)
  }
}

/// The system clipboard.
enum TerminalPasteboard {
  static func read() -> String? {
    #if os(macOS)
      NSPasteboard.general.string(forType: .string)
    #else
      UIPasteboard.general.string
    #endif
  }

  static func write(_ text: String) {
    #if os(macOS)
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(text, forType: .string)
    #else
      UIPasteboard.general.string = text
    #endif
  }
}

/// Opens links the terminal detected. Only web and mail links open; a remote program must not
/// be able to launch local apps through custom URL schemes or `file:` URLs.
enum TerminalLinks {
  static let allowedSchemes: Set<String> = ["http", "https", "mailto"]

  @discardableResult
  static func open(_ text: String, using openURL: @MainActor (URL) -> Bool = openSystemURL) -> Bool
  {
    guard let url = URL(string: text), let scheme = url.scheme?.lowercased(),
      allowedSchemes.contains(scheme)
    else { return false }
    return openURL(url)
  }

  static func openSystemURL(_ url: URL) -> Bool {
    #if os(macOS)
      return NSWorkspace.shared.open(url)
    #else
      UIApplication.shared.open(url)
      return true
    #endif
  }
}

/// Decodes terminal bytes as UTF-8, replacing invalid sequences with U+FFFD. Terminal text
/// (titles, screen contents) is not guaranteed to be valid UTF-8, and showing a replacement
/// character is the intended behavior rather than dropping the whole string.
func lossyUTF8(_ bytes: some Sequence<UInt8>) -> String {
  // swiftlint:disable:next optional_data_string_conversion
  String(decoding: Array(bytes), as: UTF8.self)
}

// MARK: - HID keycodes

// HID keyboard usage (UIKeyboardHIDUsage) to macOS virtual keycode, the native keycode
// libghostty expects on both macOS and iOS.
//
// Generated from Ghostty's `src/input/keycodes.zig` (MIT License, Copyright (c) 2024 Mitchell
// Hashimoto, Ghostty contributors), which is based on Chromium's `dom_code_data.inc`
// (BSD-3-Clause, Copyright 2013 The Chromium Authors). See THIRD_PARTY_NOTICES.md.
enum HIDKeyCodes {
  /// HID usage → macOS virtual keycode.
  static let macKeyCode: [Int: UInt32] = [
    0x0004: 0x00,  // KeyA
    0x0005: 0x0B,  // KeyB
    0x0006: 0x08,  // KeyC
    0x0007: 0x02,  // KeyD
    0x0008: 0x0E,  // KeyE
    0x0009: 0x03,  // KeyF
    0x000A: 0x05,  // KeyG
    0x000B: 0x04,  // KeyH
    0x000C: 0x22,  // KeyI
    0x000D: 0x26,  // KeyJ
    0x000E: 0x28,  // KeyK
    0x000F: 0x25,  // KeyL
    0x0010: 0x2E,  // KeyM
    0x0011: 0x2D,  // KeyN
    0x0012: 0x1F,  // KeyO
    0x0013: 0x23,  // KeyP
    0x0014: 0x0C,  // KeyQ
    0x0015: 0x0F,  // KeyR
    0x0016: 0x01,  // KeyS
    0x0017: 0x11,  // KeyT
    0x0018: 0x20,  // KeyU
    0x0019: 0x09,  // KeyV
    0x001A: 0x0D,  // KeyW
    0x001B: 0x07,  // KeyX
    0x001C: 0x10,  // KeyY
    0x001D: 0x06,  // KeyZ
    0x001E: 0x12,  // Digit1
    0x001F: 0x13,  // Digit2
    0x0020: 0x14,  // Digit3
    0x0021: 0x15,  // Digit4
    0x0022: 0x17,  // Digit5
    0x0023: 0x16,  // Digit6
    0x0024: 0x1A,  // Digit7
    0x0025: 0x1C,  // Digit8
    0x0026: 0x19,  // Digit9
    0x0027: 0x1D,  // Digit0
    0x0028: 0x24,  // Enter
    0x0029: 0x35,  // Escape
    0x002A: 0x33,  // Backspace
    0x002B: 0x30,  // Tab
    0x002C: 0x31,  // Space
    0x002D: 0x1B,  // Minus
    0x002E: 0x18,  // Equal
    0x002F: 0x21,  // BracketLeft
    0x0030: 0x1E,  // BracketRight
    0x0031: 0x2A,  // Backslash
    0x0033: 0x29,  // Semicolon
    0x0034: 0x27,  // Quote
    0x0035: 0x32,  // Backquote
    0x0036: 0x2B,  // Comma
    0x0037: 0x2F,  // Period
    0x0038: 0x2C,  // Slash
    0x0039: 0x39,  // CapsLock
    0x003A: 0x7A,  // F1
    0x003B: 0x78,  // F2
    0x003C: 0x63,  // F3
    0x003D: 0x76,  // F4
    0x003E: 0x60,  // F5
    0x003F: 0x61,  // F6
    0x0040: 0x62,  // F7
    0x0041: 0x64,  // F8
    0x0042: 0x65,  // F9
    0x0043: 0x6D,  // F10
    0x0044: 0x67,  // F11
    0x0045: 0x6F,  // F12
    0x0049: 0x72,  // Insert
    0x004A: 0x73,  // Home
    0x004B: 0x74,  // PageUp
    0x004C: 0x75,  // Delete
    0x004D: 0x77,  // End
    0x004E: 0x79,  // PageDown
    0x004F: 0x7C,  // ArrowRight
    0x0050: 0x7B,  // ArrowLeft
    0x0051: 0x7D,  // ArrowDown
    0x0052: 0x7E,  // ArrowUp
    0x0053: 0x47,  // NumLock
    0x0054: 0x4B,  // NumpadDivide
    0x0055: 0x43,  // NumpadMultiply
    0x0056: 0x4E,  // NumpadSubtract
    0x0057: 0x45,  // NumpadAdd
    0x0058: 0x4C,  // NumpadEnter
    0x0059: 0x53,  // Numpad1
    0x005A: 0x54,  // Numpad2
    0x005B: 0x55,  // Numpad3
    0x005C: 0x56,  // Numpad4
    0x005D: 0x57,  // Numpad5
    0x005E: 0x58,  // Numpad6
    0x005F: 0x59,  // Numpad7
    0x0060: 0x5B,  // Numpad8
    0x0061: 0x5C,  // Numpad9
    0x0062: 0x52,  // Numpad0
    0x0063: 0x41,  // NumpadDecimal
    0x0064: 0x0A,  // IntlBackslash
    0x0065: 0x6E,  // ContextMenu
    0x0067: 0x51,  // NumpadEqual
    0x0068: 0x69,  // F13
    0x0069: 0x6B,  // F14
    0x006A: 0x71,  // F15
    0x006B: 0x6A,  // F16
    0x006C: 0x40,  // F17
    0x006D: 0x4F,  // F18
    0x006E: 0x50,  // F19
    0x006F: 0x5A,  // F20
    0x007F: 0x4A,  // AudioVolumeMute
    0x0080: 0x48,  // AudioVolumeUp
    0x0081: 0x49,  // AudioVolumeDown
    0x0085: 0x5F,  // NumpadComma
    0x0087: 0x5E,  // IntlRo
    0x0089: 0x5D,  // IntlYen
    0x0090: 0x68,  // Lang1
    0x0091: 0x66,  // Lang2
    0x00E0: 0x3B,  // ControlLeft
    0x00E1: 0x38,  // ShiftLeft
    0x00E2: 0x3A,  // AltLeft
    0x00E3: 0x37,  // MetaLeft
    0x00E4: 0x3E,  // ControlRight
    0x00E5: 0x3C,  // ShiftRight
    0x00E6: 0x3D,  // AltRight
    0x00E7: 0x36,  // MetaRight
  ]
}

// MARK: - Touch momentum

/// Vertical touch momentum in points per second, integrated between presentation times.
struct TerminalMomentum {
  private var velocity: CGFloat
  private var previousTarget: TimeInterval?

  init(velocity: CGFloat) {
    self.velocity = velocity.isFinite && abs(velocity) > 60 ? velocity : 0
  }

  var isFinished: Bool { velocity == 0 }

  mutating func step(timestamp: TimeInterval, target: TimeInterval) -> CGFloat {
    let elapsed = target - (previousTarget ?? timestamp)
    guard elapsed.isFinite, elapsed <= 0.1 else {
      // Do not replay a fling when the app resumes after being suspended.
      velocity = 0
      return 0
    }
    guard elapsed > 0, !isFinished else { return 0 }
    previousTarget = target
    // The sum of the 60 Hz steps, including fractional steps at other refresh rates.
    let retention: CGFloat = 0.94
    let speed = abs(velocity)
    let remaining = max(20, speed * pow(retention, elapsed * 60))
    let direction: CGFloat = velocity.sign == .minus ? -1 : 1
    velocity = remaining > 20 ? remaining * direction : 0
    return direction * (speed - remaining) * retention / (60 * (1 - retention))
  }
}
