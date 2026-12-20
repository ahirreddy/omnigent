import Foundation

/// A color editable in Settings. Ghostty also accepts extended ANSI slots in the text editor.
public enum TerminalColorSlot: Hashable, Sendable, CaseIterable {
  /// Default text.
  case foreground
  /// Default background.
  case background
  /// Cursor fill.
  case cursor
  /// Text beneath the cursor.
  case cursorText
  /// Selection fill.
  case selection
  /// Selected text.
  case selectionText
  /// One of the sixteen basic and bright ANSI colors.
  case ansi(Int)

  /// Color wells in display order.
  public static let allCases: [Self] =
    [.foreground, .background, .cursor, .cursorText, .selection, .selectionText]
    + (0..<16).map { .ansi($0) }

  /// Display name in Settings.
  public var label: String {
    switch self {
    case .foreground: return "Foreground"
    case .background: return "Background"
    case .cursor: return "Cursor"
    case .cursorText: return "Cursor text"
    case .selection: return "Selection"
    case .selectionText: return "Selected text"
    case .ansi(let index):
      let names = ["Black", "Red", "Green", "Yellow", "Blue", "Magenta", "Cyan", "White"]
      guard (0..<16).contains(index) else { return "ANSI \(index)" }
      return index < 8 ? names[index] : "Bright \(names[index - 8].lowercased())"
    }
  }

  fileprivate var setting: String {
    switch self {
    case .foreground: "foreground"
    case .background: "background"
    case .cursor: "cursor-color"
    case .cursorText: "cursor-text"
    case .selection: "selection-background"
    case .selectionText: "selection-foreground"
    case .ansi: "palette"
    }
  }

  fileprivate func color(in palette: TerminalPalette) -> String {
    switch self {
    case .foreground: palette.foreground
    case .background: palette.background
    case .cursor: palette.cursor
    case .cursorText: palette.cursorText
    case .selection: palette.selection
    case .selectionText: palette.selectionText
    case .ansi(let index):
      palette.ansi.indices.contains(index) ? palette.ansi[index] : palette.foreground
    }
  }

  fileprivate func value(on line: String) -> String? {
    guard let assignment = GhosttySetting(line), assignment.key == setting else { return nil }
    guard case .ansi(let index) = self else { return assignment.value }
    guard let entry = GhosttySetting(assignment.value), Int(entry.key) == index else { return nil }
    return entry.value
  }
}

/// Reads one Ghostty assignment for editing. libghostty still parses and validates its value.
struct GhosttySetting {
  let key: String
  let value: String

  init?(_ line: String) {
    let trimmed = line.drop(while: { $0 == "\u{feff}" })
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { return nil }
    let pair = trimmed.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
    key = pair[0].trimmingCharacters(in: .whitespaces)
    let raw = pair.count == 2 ? pair[1].trimmingCharacters(in: .whitespaces) : ""
    if raw.count >= 2, raw.first == "\"", raw.last == "\"" {
      value = String(raw.dropFirst().dropLast())
    } else {
      value = raw
    }
  }
}

extension TerminalAppearance {
  /// Returns a hex override or the preset's color for this well.
  public func colorHex(_ slot: TerminalColorSlot) -> String {
    if !customConfig.isEmpty {
      for line in customConfig.split(whereSeparator: \.isNewline).reversed() {
        if let value = slot.value(on: String(line)) {
          return Self.hex(value) ?? slot.color(in: palette)
        }
      }
    }
    return slot.color(in: palette)
  }

  /// Changes just this well in the local Ghostty configuration. Pass nil to restore the preset.
  public mutating func setColorHex(_ value: String?, for slot: TerminalColorSlot) {
    let hex = value.flatMap(Self.hex)
    guard value == nil || hex != nil else { return }
    let prefix: String
    if case .ansi(let index) = slot {
      guard palette.ansi.indices.contains(index) else { return }
      prefix = "palette = \(index)="
    } else {
      prefix = "\(slot.setting) = "
    }
    let newline = customConfig.contains("\r\n") ? "\r\n" : "\n"
    var lines = customConfig.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
      .map(String.init)
    let trailingNewline = lines.last?.isEmpty == true
    if trailingNewline { lines.removeLast() }
    lines.removeAll { slot.value(on: $0) != nil }
    if let hex { lines.append(prefix + hex) }
    if trailingNewline, !customConfig.isEmpty, !lines.isEmpty { lines.append("") }
    customConfig = lines.joined(separator: newline)
  }

  private static func hex(_ text: String) -> String? {
    let digits = text.hasPrefix("#") ? text.dropFirst() : text[...]
    guard digits.utf8.count == 6, digits.allSatisfy({ $0.isASCII && $0.isHexDigit }) else {
      return nil
    }
    return "#" + digits.lowercased()
  }
}
