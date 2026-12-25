import Foundation
import OmnigentGhosttyKit
import OmnigentPlatform

/// Keys the on-screen accessory row and commands send through Ghostty's key encoder.
public enum TerminalKey: String, CaseIterable, Sendable, Identifiable {
  case escape
  case tab
  case enter
  case backspace
  case delete
  case arrowUp
  case arrowDown
  case arrowLeft
  case arrowRight
  case home
  case end
  case pageUp
  case pageDown
  case character
  /// The stable identity.
  public var id: String { rawValue }
  private static let keyCodes: [Self: UInt32] = [
    .escape: 0x35, .tab: 0x30, .enter: 0x24, .backspace: 0x33, .delete: 0x75, .arrowUp: 0x7E,
    .arrowDown: 0x7D, .arrowLeft: 0x7B, .arrowRight: 0x7C, .home: 0x73, .end: 0x77,
    .pageUp: 0x74, .pageDown: 0x79,
  ]
  private static let codepoints: [Self: UInt32] = [
    .escape: 0x1B, .tab: 0x09, .enter: 0x0D, .backspace: 0x7F,
  ]
  var macKeyCode: UInt32 { Self.keyCodes[self] ?? 0 }
  var unshiftedCodepoint: UInt32 { Self.codepoints[self] ?? 0 }
}

/// Modifier keys.
public struct TerminalModifiers: OptionSet, Hashable, Sendable {
  /// The raw bits.
  public let rawValue: UInt32
  /// Creates modifier flags from raw bits.
  public init(rawValue: UInt32) { self.rawValue = rawValue }
  /// Shift.
  public static let shift = Self(rawValue: 1 << 0)
  /// Control.
  public static let control = Self(rawValue: 1 << 1)
  /// Option / Alt.
  public static let option = Self(rawValue: 1 << 2)
  /// Command / Super.
  public static let command = Self(rawValue: 1 << 3)
  var ghostty: ghostty_input_mods_e { ghostty_input_mods_e(rawValue: rawValue) }
}

enum TerminalPasteboard {
  static func read() -> String? { Pasteboard.string }
  static func write(_ text: String) { Pasteboard.copy(text) }
}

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
  static func openSystemURL(_ url: URL) -> Bool { ExternalURLOpener.openImmediately(url) }
}

func lossyUTF8(_ bytes: some Sequence<UInt8>) -> String {
  // swiftlint:disable:next optional_data_string_conversion
  String(decoding: Array(bytes), as: UTF8.self)
}

func packGhosttyMods<Flags: OptionSet>(
  _ flags: Flags, _ pairs: [(Flags.Element, ghostty_input_mods_e)]
) -> UInt32 {
  var mods = GHOSTTY_MODS_NONE.rawValue
  for (flag, bit) in pairs where flags.contains(flag) { mods |= bit.rawValue }
  return mods
}

func makeGhosttyKey(
  action: ghostty_input_action_e = GHOSTTY_ACTION_PRESS, keycode: UInt32,
  mods: ghostty_input_mods_e, consumed: ghostty_input_mods_e = GHOSTTY_MODS_NONE,
  codepoint: UInt32 = 0
) -> ghostty_input_key_s {
  var key = unsafe ghostty_input_key_s()
  unsafe key.action = action
  unsafe key.keycode = keycode
  unsafe key.mods = mods
  unsafe key.consumed_mods = consumed
  unsafe key.unshifted_codepoint = codepoint
  unsafe key.composing = false
  unsafe key.text = nil
  return unsafe key
}

// HID usage to macOS virtual keycode for libghostty. Derived from Ghostty keycodes.zig (MIT)
// and Chromium dom_code_data.inc (BSD-3-Clause). See THIRD_PARTY_NOTICES.md.
enum HIDKeyCodes {
  static let macKeyCode: [Int: UInt32] = [
    0x04: 0x00, 0x05: 0x0B, 0x06: 0x08, 0x07: 0x02, 0x08: 0x0E, 0x09: 0x03, 0x0A: 0x05, 0x0B: 0x04,
    0x0C: 0x22, 0x0D: 0x26, 0x0E: 0x28, 0x0F: 0x25, 0x10: 0x2E, 0x11: 0x2D, 0x12: 0x1F, 0x13: 0x23,
    0x14: 0x0C, 0x15: 0x0F, 0x16: 0x01, 0x17: 0x11, 0x18: 0x20, 0x19: 0x09, 0x1A: 0x0D, 0x1B: 0x07,
    0x1C: 0x10, 0x1D: 0x06, 0x1E: 0x12, 0x1F: 0x13, 0x20: 0x14, 0x21: 0x15, 0x22: 0x17, 0x23: 0x16,
    0x24: 0x1A, 0x25: 0x1C, 0x26: 0x19, 0x27: 0x1D, 0x28: 0x24, 0x29: 0x35, 0x2A: 0x33, 0x2B: 0x30,
    0x2C: 0x31, 0x2D: 0x1B, 0x2E: 0x18, 0x2F: 0x21, 0x30: 0x1E, 0x31: 0x2A, 0x33: 0x29, 0x34: 0x27,
    0x35: 0x32, 0x36: 0x2B, 0x37: 0x2F, 0x38: 0x2C, 0x39: 0x39, 0x3A: 0x7A, 0x3B: 0x78, 0x3C: 0x63,
    0x3D: 0x76, 0x3E: 0x60, 0x3F: 0x61, 0x40: 0x62, 0x41: 0x64, 0x42: 0x65, 0x43: 0x6D, 0x44: 0x67,
    0x45: 0x6F, 0x49: 0x72, 0x4A: 0x73, 0x4B: 0x74, 0x4C: 0x75, 0x4D: 0x77, 0x4E: 0x79, 0x4F: 0x7C,
    0x50: 0x7B, 0x51: 0x7D, 0x52: 0x7E, 0x53: 0x47, 0x54: 0x4B, 0x55: 0x43, 0x56: 0x4E, 0x57: 0x45,
    0x58: 0x4C, 0x59: 0x53, 0x5A: 0x54, 0x5B: 0x55, 0x5C: 0x56, 0x5D: 0x57, 0x5E: 0x58, 0x5F: 0x59,
    0x60: 0x5B, 0x61: 0x5C, 0x62: 0x52, 0x63: 0x41, 0x64: 0x0A, 0x65: 0x6E, 0x67: 0x51, 0x68: 0x69,
    0x69: 0x6B, 0x6A: 0x71, 0x6B: 0x6A, 0x6C: 0x40, 0x6D: 0x4F, 0x6E: 0x50, 0x6F: 0x5A, 0x7F: 0x4A,
    0x80: 0x48, 0x81: 0x49, 0x85: 0x5F, 0x87: 0x5E, 0x89: 0x5D, 0x90: 0x68, 0x91: 0x66, 0xE0: 0x3B,
    0xE1: 0x38, 0xE2: 0x3A, 0xE3: 0x37, 0xE4: 0x3E, 0xE5: 0x3C, 0xE6: 0x3D, 0xE7: 0x36,
  ]
}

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
      velocity = 0  // Do not replay a fling after app suspension.
      return 0
    }
    guard elapsed > 0, !isFinished else { return 0 }
    previousTarget = target
    let retention: CGFloat = 0.94
    let speed = abs(velocity)
    let remaining = max(20, speed * pow(retention, elapsed * 60))
    let direction: CGFloat = velocity.sign == .minus ? -1 : 1
    velocity = remaining > 20 ? remaining * direction : 0
    return direction * (speed - remaining) * retention / (60 * (1 - retention))
  }
}
