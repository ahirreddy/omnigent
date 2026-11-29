import Foundation

/// A large plain-text paste offered as an attachment. Unaccepted pastes stay in the editor.
nonisolated struct PastedTextAttachment: Equatable {
  let filename: String
  let data: Data

  init?(_ original: String, names: [String]) {
    let text = original.replacingOccurrences(of: "\r\n", with: "\n")
      .replacingOccurrences(of: "\r", with: "\n")
    if text.utf16.count < 4_000 {
      let counted = text.last == "\n" ? text.dropLast() : text[...]
      guard counted.lazy.filter({ $0 == "\n" }).prefix(39).count == 39 else { return nil }
    }
    var name = "pasted-text.txt"
    var suffix = 2
    while names.contains(name) {
      name = "pasted-text (\(suffix)).txt"
      suffix += 1
    }
    filename = name
    data = Data(text.utf8)
  }
}
