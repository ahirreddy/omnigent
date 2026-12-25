import AppKit

// Joins newlines and caps paste length in single-line fields to avoid AppKit/CoreText stalls.
enum SingleLinePasteGuard {
  private static var isInstalled = false
  nonisolated static let maximumLength = 4000

  @MainActor @discardableResult
  static func install() -> Bool {
    AppKitSwizzle.exchange(
      NSTextView.self,
      [
        (
          #selector(NSTextView.readSelection(from:type:)),
          #selector(NSTextView.singleLineGuardReadSelection(from:type:))
        )
      ],
      installed: &isInstalled)
  }
  nonisolated static func joined(_ text: String) -> String {
    text.split(whereSeparator: \.isNewline).joined(separator: " ")
  }
  nonisolated static func pasted(_ text: String, room: Int) -> String {
    var (result, length) = ("", 0)
    for character in joined(text) {
      length += character.utf16.count
      guard length <= room else { break }
      result.append(character)
    }
    return result
  }
}

extension NSTextView {
  @objc nonisolated fileprivate func singleLineGuardReadSelection(
    from pasteboard: NSPasteboard, type: NSPasteboard.PasteboardType
  ) -> Bool {
    guard value(forKey: "fieldEditor") as? Bool == true,
      let field = value(forKey: "delegate") as? NSTextField,
      let cell = field.value(forKey: "cell") as? NSObject,
      cell.value(forKey: "usesSingleLineMode") as? Bool == true
        || cell.value(forKey: "scrollable") as? Bool == true,
      let text = pasteboard.string(forType: .string),
      let current = value(forKey: "string") as? String,
      let selection = (value(forKey: "selectedRange") as? NSValue)?.rangeValue
    else { return singleLineGuardReadSelection(from: pasteboard, type: type) }
    let room = max(0, SingleLinePasteGuard.maximumLength - (current.utf16.count - selection.length))
    guard text.contains(where: \.isNewline) || text.utf16.count > room else {
      return singleLineGuardReadSelection(from: pasteboard, type: type)
    }
    _ = unsafe perform(
      #selector(NSResponder.insertText(_:)), with: SingleLinePasteGuard.pasted(text, room: room))
    return true
  }
}
