#if os(macOS) || os(iOS)
  #if os(macOS)
    import AppKit
  #else
    import UIKit
  #endif

  enum ComposerTextTint {
    /// Changes only mismatched color runs, preserving text, selection and typing attributes.
    static func apply(
      _ tokens: [ComposerTokens.Token], to storage: NSMutableAttributedString,
      accent: PlatformColor, base: PlatformColor
    ) {
      let draft = storage.string
      var cursor = draft.startIndex
      var offset = 0
      storage.beginEditing()
      defer { storage.endEditing() }
      for token in tokens {
        let start = draft.index(cursor, offsetBy: token.range.lowerBound - offset)
        let end = draft.index(start, offsetBy: token.range.count)
        color(storage, NSRange(cursor..<start, in: draft), base, nil)
        color(
          storage, NSRange(start..<end, in: draft), accent,
          token.kind == .mention ? accent.withAlphaComponent(0.12) : nil)
        cursor = end
        offset = token.range.upperBound
      }
      color(storage, NSRange(cursor..<draft.endIndex, in: draft), base, nil)
    }

    private static func color(
      _ storage: NSMutableAttributedString, _ range: NSRange, _ foreground: PlatformColor,
      _ background: PlatformColor?
    ) {
      guard range.length > 0 else { return }
      unsafe storage.enumerateAttributes(in: range) { attributes, run, _ in
        if attributes[.foregroundColor] as? PlatformColor != foreground {
          storage.addAttribute(.foregroundColor, value: foreground, range: run)
        }
        if attributes[.backgroundColor] as? PlatformColor != background {
          if let background {
            storage.addAttribute(.backgroundColor, value: background, range: run)
          } else {
            storage.removeAttribute(.backgroundColor, range: run)
          }
        }
      }
    }
  }
#endif
